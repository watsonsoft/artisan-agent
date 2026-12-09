"""The architecture sketch behind ci-sketch.sh (#553). See that script's usage.

A cell is filled only from a file that states it: a build file's name and
dependencies, a Dockerfile's base image, a deploy config or a workflow's
deploy command, a journey file. Anything else stays "" for the Artisan.
"""

import json
import os
import re
import sys

COLUMNS = ["component", "path", "stack", "io", "journeys", "deploy"]
HEADERS = ["Component", "Path", "Stack", "I/O it owns", "User journeys", "Deploy target"]
SECTION = "## Architecture sketch"
BASELINE = "<!-- ci-sketch scan: "
SKIP_DIRS = {"node_modules", "vendor", "target", "dist", "build", "venv", "__pycache__", "fixtures"}
MAX_DEPTH = 3

BUILD_FILES = ["package.json", "go.mod", "Cargo.toml", "pyproject.toml", "requirements.txt",
               "setup.py", "pom.xml", "build.gradle", "build.gradle.kts", "Gemfile", "composer.json"]

# Dependency -> the I/O it shows a component owns, keyed by ecosystem so a
# name means the package it names there and nowhere else. Exact names only.
IO_DEPS = {
    "PostgreSQL": {"npm": ["pg", "postgres"], "go": ["github.com/lib/pq", "github.com/jackc/pgx/v5", "github.com/jackc/pgx/v4"],
                   "pypi": ["psycopg", "psycopg2", "psycopg2-binary", "asyncpg"], "cargo": ["tokio-postgres", "postgres"],
                   "gem": ["pg"]},
    "MySQL": {"npm": ["mysql", "mysql2"], "go": ["github.com/go-sql-driver/mysql"], "pypi": ["pymysql", "mysqlclient"],
              "gem": ["mysql2"]},
    "SQLite": {"npm": ["sqlite3", "better-sqlite3"], "go": ["github.com/mattn/go-sqlite3"], "cargo": ["rusqlite"],
               "gem": ["sqlite3"]},
    "Redis": {"npm": ["redis", "ioredis"], "go": ["github.com/redis/go-redis/v9", "github.com/go-redis/redis/v8"],
              "pypi": ["redis"], "cargo": ["redis"], "gem": ["redis"]},
    "MongoDB": {"npm": ["mongodb", "mongoose"], "go": ["go.mongodb.org/mongo-driver"], "pypi": ["pymongo", "motor"],
                "cargo": ["mongodb"]},
    "HTTP API": {"npm": ["express", "fastify", "koa", "@hapi/hapi", "@nestjs/core"],
                 "pypi": ["flask", "fastapi", "django"],
                 "go": ["github.com/gin-gonic/gin", "github.com/labstack/echo/v4", "github.com/go-chi/chi/v5"],
                 "cargo": ["actix-web", "axum", "rocket"], "gem": ["sinatra", "rails"]},
    "Kafka": {"npm": ["kafkajs"], "go": ["github.com/IBM/sarama", "github.com/Shopify/sarama"],
              "pypi": ["confluent-kafka"], "cargo": ["rdkafka"]},
    "RabbitMQ": {"npm": ["amqplib"], "pypi": ["pika"], "cargo": ["lapin"], "go": ["github.com/rabbitmq/amqp091-go"]},
    "S3": {"npm": ["@aws-sdk/client-s3"], "cargo": ["aws-sdk-s3"]},
}
DEP_IO = {(eco, dep): label for label, ecos in IO_DEPS.items() for eco, deps in ecos.items() for dep in deps}

# docker-compose image (base name) -> I/O.
IMAGE_IO = {"postgres": "PostgreSQL", "mysql": "MySQL", "mariadb": "MySQL", "redis": "Redis",
            "mongo": "MongoDB", "rabbitmq": "RabbitMQ"}

# Dockerfile base image (base name) -> stack, used only when no build file names one.
IMAGE_STACK = {"python": "Python", "node": "Node.js", "golang": "Go", "rust": "Rust", "ruby": "Ruby",
               "php": "PHP", "openjdk": "Java", "eclipse-temurin": "Java", "amazoncorretto": "Java"}

# Deploy config -> target. The file name alone states it for these.
DEPLOY_FILES = {"vercel.json": "Vercel", "netlify.toml": "Netlify", "fly.toml": "Fly.io",
                "wrangler.toml": "Cloudflare Workers", "wrangler.json": "Cloudflare Workers"}

# These names are used for other things too, so the content has to state the
# target: App Engine config has a top-level runtime, a serverless.yml its provider.
DEPLOY_CONTENT = {
    "app.yaml": (r"^runtime:\s*\S", "Google App Engine"),
    "serverless.yml": (r"^provider:\s*(aws\s*$|\n(?:[ \t]+.*\n)*?[ \t]+name:\s*aws\s*$)", "AWS Lambda"),
}

DEPLOY_COMMANDS = [
    (r"\b(flyctl|fly) deploy\b", "Fly.io"),
    (r"\bvercel (deploy|--prod)\b", "Vercel"),
    (r"\bnetlify deploy\b", "Netlify"),
    (r"\bwrangler (deploy|publish)\b", "Cloudflare Workers"),
    (r"actions/deploy-pages@", "GitHub Pages"),
    (r"\bgcloud run deploy\b", "Cloud Run"),
    (r"\bnpm publish\b", "npm registry"),
    (r"\bcargo publish\b", "crates.io"),
    (r"pypa/gh-action-pypi-publish@|\btwine upload\b", "PyPI"),
]


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def joined(values):
    return ", ".join(sorted(set(v for v in values if v)))


# --- scanning ---------------------------------------------------------------

def component_dirs(repo):
    """Directories holding a build file, or only a Dockerfile, relative to repo."""
    found = []
    for dirpath, dirnames, filenames in os.walk(repo):
        rel = os.path.relpath(dirpath, repo)
        depth = 0 if rel == "." else rel.count(os.sep) + 1
        dirnames[:] = sorted(d for d in dirnames
                             if not d.startswith(".") and d not in SKIP_DIRS and depth < MAX_DEPTH)
        files = set(filenames)
        if any(b in files for b in BUILD_FILES) or "Dockerfile" in files \
                or any(f.endswith(".csproj") for f in files):
            found.append(rel)
    return found


def node_facts(d):
    try:
        pkg = json.loads(read_text(os.path.join(d, "package.json")) or "{}")
    except ValueError:
        pkg = {}
    deps = set((pkg.get("dependencies") or {}).keys())
    dev = set((pkg.get("devDependencies") or {}).keys())
    stack = ["Node.js"]
    if "typescript" in deps | dev or os.path.exists(os.path.join(d, "tsconfig.json")):
        stack.append("TypeScript")
    return pkg.get("name") or "", stack, {("npm", dep) for dep in deps}


def go_facts(d):
    text = read_text(os.path.join(d, "go.mod"))
    m = re.search(r"^module\s+(\S+)", text, re.M)
    name = m.group(1).rstrip("/").split("/")[-1] if m else ""
    deps = set()
    for block in re.findall(r"^require\s*\((.*?)^\)", text, re.M | re.S):
        deps.update(line.split()[0] for line in block.splitlines() if line.strip() and not line.strip().startswith("//"))
    deps.update(re.findall(r"^require\s+([^\s(]+)\s", text, re.M))
    return name, ["Go"], {("go", dep) for dep in deps}


def toml_section(text, header):
    m = re.search(r"^\[" + re.escape(header) + r"\]\s*$(.*?)(?=^\[|\Z)", text, re.M | re.S)
    return m.group(1) if m else ""


def toml_name(text, header):
    m = re.search(r'^name\s*=\s*"([^"]+)"', toml_section(text, header), re.M)
    return m.group(1) if m else ""


def cargo_facts(d):
    text = read_text(os.path.join(d, "Cargo.toml"))
    deps = set(re.findall(r"^([A-Za-z0-9_-]+)\s*=", toml_section(text, "dependencies"), re.M))
    return toml_name(text, "package"), ["Rust"], {("cargo", dep) for dep in deps}


def requirement_names(lines):
    names = set()
    for line in lines:
        m = re.match(r"\s*([A-Za-z0-9][A-Za-z0-9_.-]*)", line)
        if m and not line.strip().startswith(("#", "-")):
            names.add(m.group(1).lower())
    return names


def python_facts(d):
    text = read_text(os.path.join(d, "pyproject.toml"))
    name = toml_name(text, "project") or toml_name(text, "tool.poetry")
    deps = requirement_names(read_text(os.path.join(d, "requirements.txt")).splitlines())
    m = re.search(r"^dependencies\s*=\s*\[(.*?)\]", toml_section(text, "project"), re.M | re.S)
    if m:
        deps |= requirement_names(re.findall(r'"([^"]+)"', m.group(1)))
    deps |= set(k.lower() for k in re.findall(r"^([A-Za-z0-9_.-]+)\s*=", toml_section(text, "tool.poetry.dependencies"), re.M))
    return name, ["Python"], {("pypi", dep) for dep in deps}


def maven_facts(d):
    text = re.sub(r"<parent>.*?</parent>", "", read_text(os.path.join(d, "pom.xml")), flags=re.S)
    m = re.search(r"<artifactId>([^<]+)</artifactId>", text)
    return (m.group(1) if m else ""), ["Java (Maven)"], set()


def build_facts(d, files):
    """(name, stack list, {(ecosystem, dependency)}) from the directory's build files."""
    name, stack, deps = "", [], set()
    readers = [("package.json", node_facts), ("go.mod", go_facts), ("Cargo.toml", cargo_facts),
               ("pom.xml", maven_facts)]
    for f, reader in readers:
        if f in files:
            n, s, dp = reader(d)
            name = name or n
            stack += s
            deps |= dp
    if files & {"pyproject.toml", "requirements.txt", "setup.py"}:
        n, s, dp = python_facts(d)
        name, stack, deps = name or n, stack + s, deps | dp
    if files & {"build.gradle", "build.gradle.kts"}:
        stack.append("JVM (Gradle)")
    if "Gemfile" in files:
        stack.append("Ruby")
        deps |= {("gem", g) for g in re.findall(r"^\s*gem\s+['\"]([^'\"]+)", read_text(os.path.join(d, "Gemfile")), re.M)}
    if "composer.json" in files:
        stack.append("PHP")
    if any(f.endswith(".csproj") for f in files):
        stack.append(".NET")
    if not stack and "Dockerfile" in files:
        m = re.search(r"^FROM\s+(?:--\S+\s+)?(\S+)", read_text(os.path.join(d, "Dockerfile")), re.M | re.I)
        if m:
            base = m.group(1).split(":")[0].split("/")[-1]
            if base in IMAGE_STACK:
                stack.append(IMAGE_STACK[base])
    return name, stack, deps


def workflow_texts(repo):
    texts = []
    wf = os.path.join(repo, ".github", "workflows")
    if os.path.isdir(wf):
        texts += [read_text(os.path.join(wf, f)) for f in sorted(os.listdir(wf)) if f.endswith((".yml", ".yaml"))]
    texts.append(read_text(os.path.join(repo, ".gitlab-ci.yml")))
    return texts


def workflow_deploys(text):
    """Deploy targets a workflow's commands state. A comment, a quoted string,
    a step's name and a dry run deploy nothing."""
    found = []
    for line in text.splitlines():
        line = re.sub(r"(^|\s)#.*$", "", line)
        line = re.sub(r"\"[^\"]*\"|'[^']*'", "", line)
        if "--dry-run" in line or re.match(r"\s*(-\s*)?(name|description|if):", line):
            continue
        found += [label for rx, label in DEPLOY_COMMANDS if re.search(rx, line)]
    return found


def config_deploys(d, files):
    found = [label for f, label in DEPLOY_FILES.items() if f in files]
    found += [label for f, (rx, label) in DEPLOY_CONTENT.items()
              if f in files and re.search(rx, read_text(os.path.join(d, f)), re.M)]
    return found


def compose_io(repo):
    labels = []
    for f in ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]:
        for image in re.findall(r"^\s*image:\s*['\"]?([^\s'\"]+)", read_text(os.path.join(repo, f)), re.M):
            labels.append(IMAGE_IO.get(image.split(":")[0].split("/")[-1], ""))
    return labels


def journeys(repo):
    """[(title, text)] from docs/journeys/*.md."""
    jdir = os.path.join(repo, "docs", "journeys")
    found = []
    if os.path.isdir(jdir):
        for f in sorted(os.listdir(jdir)):
            text = read_text(os.path.join(jdir, f)) if f.endswith(".md") else ""
            m = re.search(r"^# Journey:\s*(.+?)\s*$", text, re.M)
            if m:
                found.append((m.group(1), text))
    return found


def names_component(text, word):
    return bool(word) and re.search(r"(?<![\w-])" + re.escape(word) + r"(?![\w-])", text) is not None


def scan(repo):
    repo = os.path.abspath(repo)
    dirs = component_dirs(repo)
    single = len(dirs) == 1
    repo_deploy = [label for text in workflow_texts(repo) for label in workflow_deploys(text)]
    journey_list = journeys(repo)
    rows = []
    for rel in dirs:
        d = os.path.join(repo, rel)
        files = set(os.listdir(d))
        name, stack, deps = build_facts(d, files)
        name = name or os.path.basename(d if rel != "." else repo)
        io = [DEP_IO.get(dep, "") for dep in deps]
        deploy = config_deploys(d, files)
        if single:
            # Repo-wide facts belong to the one component there is.
            io += compose_io(repo)
            deploy += repo_deploy
            served = [title for title, _ in journey_list]
        else:
            served = [title for title, text in journey_list
                      if names_component(text, name) or (rel != "." and names_component(text, rel))]
        rows.append({"component": name, "path": rel, "stack": ", ".join(dict.fromkeys(stack)),
                     "io": joined(io), "journeys": joined(served), "deploy": joined(deploy)})
    return sorted(rows, key=lambda r: r["path"])


# --- .artisan-agent/ci.md ---------------------------------------------------

def ci_md(repo):
    return os.path.join(repo, ".artisan-agent", "ci.md")


def cell(value):
    return str(value).replace("\\", "\\\\").replace("|", "\\|").replace("\n", " ")


def table(rows):
    lines = ["| " + " | ".join(HEADERS) + " |", "|" + "---|" * len(HEADERS)]
    lines += ["| " + " | ".join(cell(r.get(c, "")) for c in COLUMNS) + " |" for r in rows]
    return "\n".join(lines)


def split_row(line):
    cells, cur, i = [], "", 1
    body = line.strip()
    while i < len(body):
        ch = body[i]
        if ch == "\\" and i + 1 < len(body):
            cur += body[i + 1]
            i += 2
            continue
        if ch == "|":
            cells.append(cur.strip())
            cur = ""
        else:
            cur += ch
        i += 1
    return cells


def sections(text):
    """[(heading or None, lines)] split at '## ' headings."""
    parts = [(None, [])]
    for line in text.splitlines():
        if line.startswith("## "):
            parts.append((line.strip(), []))
        else:
            parts[-1][1].append(line)
    return parts


def recorded(repo):
    """(rows, baseline scan or None), or None when ci.md has no sketch."""
    for heading, lines in sections(read_text(ci_md(repo))):
        if heading != SECTION:
            continue
        rows, baseline = [], None
        table_lines = [l for l in lines if l.strip().startswith("|")]
        for line in table_lines[2:]:
            cells = split_row(line)
            cells += [""] * (len(COLUMNS) - len(cells))
            rows.append(dict(zip(COLUMNS, cells[:len(COLUMNS)])))
        for line in lines:
            if line.startswith(BASELINE) and line.rstrip().endswith("-->"):
                baseline = json.loads(line[len(BASELINE):].rstrip()[:-3])
        return rows, baseline
    return None


def write(repo, rows):
    rows = [{c: str(r.get(c, "") or "") for c in COLUMNS} for r in rows]
    # The scan rides in an HTML comment; escaping ">" keeps "-->" out of it.
    baseline = json.dumps(scan(repo), separators=(",", ":")).replace(">", "\\u003e")
    body = ["", table(rows), "", BASELINE + baseline + " -->", ""]
    put_section(repo, SECTION, body, at=1)  # after the title and preamble, before any other section


def put_section(repo, section, body, at=None):
    """Replace ci.md's section, or add it at index at (default: the end)."""
    path = ci_md(repo)
    text = read_text(path)
    if not text:
        text = ("# CI\n\nKept by /artisan-agent:ci: the architecture sketch, then the CI plan. "
                "Correct a cell in the table; a rerun shows what the repo changed since.\n")
    parts = sections(text)
    if any(h == section for h, _ in parts):
        parts = [(h, body if h == section else lines) for h, lines in parts]
    else:
        parts.insert(len(parts) if at is None else at, (section, body))
    out = []
    for heading, lines in parts:
        if heading:
            if out and out[-1] != "":
                out.append("")
            out.append(heading)
        out += lines
    while out and out[-1] == "":
        out.pop()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")


def diff(repo):
    got = recorded(repo)
    if got is None:
        return {"recorded": False, "added": [], "removed": [], "changed": []}
    rows, baseline = got
    before = {r["path"]: r for r in (baseline if baseline is not None else rows)}
    table_rows = {r["path"]: r for r in rows}
    now = {r["path"]: r for r in scan(repo)}
    added = [r for p, r in now.items() if p not in before and p not in table_rows]
    removed = [table_rows.get(p, r) for p, r in before.items() if p not in now]
    changed = []
    for p, r in now.items():
        if p not in before:
            continue
        for c in COLUMNS:
            if c != "path" and r[c] != before[p].get(c, ""):
                changed.append({"path": p, "column": c,
                                "recorded": table_rows.get(p, before[p]).get(c, ""), "scanned": r[c]})
    return {"recorded": True, "added": added, "removed": removed, "changed": changed}


def main(argv):
    if not argv or argv[0] not in ("scan", "write", "read", "diff"):
        sys.stderr.write("usage: ci-sketch.sh scan|write|read|diff [--repo DIR]\n")
        return 2
    cmd, rest, repo = argv[0], argv[1:], "."
    while rest:
        if rest[0] == "--repo" and len(rest) > 1:
            repo, rest = rest[1], rest[2:]
        else:
            sys.stderr.write("ci-sketch.sh: unknown argument: %s\n" % rest[0])
            return 2
    if not os.path.isdir(repo):
        sys.stderr.write("ci-sketch.sh: no such directory: %s\n" % repo)
        return 2
    if cmd == "scan":
        print(json.dumps(scan(repo)))
    elif cmd == "write":
        try:
            rows = json.load(sys.stdin)
        except ValueError:
            rows = None
        if not isinstance(rows, list):
            sys.stderr.write("ci-sketch.sh write: stdin is not a JSON array of rows\n")
            return 2
        write(repo, rows)
    elif cmd == "read":
        got = recorded(repo)
        if got is None:
            sys.stderr.write("ci-sketch.sh read: no architecture sketch in %s\n" % ci_md(repo))
            return 3
        print(json.dumps(got[0]))
    else:
        print(json.dumps(diff(repo)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
