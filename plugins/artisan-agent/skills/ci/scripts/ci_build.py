"""The harness /artisan-agent:ci builds on a new repo (#555). See ci.sh usage."""

import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import ci_plan  # noqa: E402
import ci_sketch  # noqa: E402

BRANCH = "artisan/ci-harness"
RATCHET = ".artisan-agent/ci/coverage-ratchet.sh"
QUARANTINE = ".artisan-agent/ci/quarantine-check.sh"
AUDIT = ".artisan-agent/ci/dependency-audit.sh"
NO_CODE = "no code yet"
SOURCE_EXT = (".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx")
SKIP_DIRS = {".git", "node_modules", ".artisan-agent", ".github", "test", "tests", "__tests__"}

SMOKE = """const test = require('node:test');
const assert = require('node:assert');

test('the harness runs', () => {
  assert.strictEqual(1 + 1, 2);
});
"""
ESLINT = """module.exports = [
  {
    files: ['**/*.js'],
    languageOptions: {
      sourceType: 'commonjs',
      globals: { require: 'readonly', module: 'writable', exports: 'writable', process: 'readonly', console: 'readonly' },
    },
    rules: { 'no-unused-vars': 'error', 'no-undef': 'error' },
  },
  { ignores: ['node_modules/'] },
];
"""
TSCONFIG = """{
  "compilerOptions": {
    "allowJs": true, "checkJs": true, "noEmit": true, "strict": true,
    "module": "commonjs", "target": "es2022", "skipLibCheck": true, "types": ["node"]
  },
  "include": ["**/*.js"],
  "exclude": ["node_modules", "eslint.config.js"]
}
"""
QUARANTINE_LIST = """# Known-flaky tests: they run but can't fail the gate until their entry expires.
# One entry per line: <test> <owner ticket> expires <YYYY-MM-DD> <why>
"""
GITLEAKS_STEP = """curl -sSfL -o gitleaks.tgz https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks.tgz" | sha256sum -c -
mkdir -p "$RUNNER_TEMP/bin" && tar -xzf gitleaks.tgz -C "$RUNNER_TEMP/bin" gitleaks && rm gitleaks.tgz
echo "$RUNNER_TEMP/bin" >> "$GITHUB_PATH"
"""
COVERAGE_CMD = 'node --test --experimental-test-coverage --test-coverage-lines="$(bash %s floor)"' % RATCHET
FLIP = "sed -i.bak 's/, 2)/, 3)/' test/smoke.test.js && rm test/smoke.test.js.bak"

# (tool, when) -> how to install and prove it. "break" is a shell edit to the
# smoke test (a file the harness owns, so it is there on an empty repo), never
# to a check's own definition. "bin" is a scanner that must be on PATH here.
TOOLS = {
    ("ESLint", "gate"): {
        "category": "lint", "command": "npx --no-install eslint .", "files": {"eslint.config.js": ESLINT},
        "dev": ["eslint"], "break": "printf 'const unusedBreak = 1;\\n' >> test/smoke.test.js",
        "what": "an unused variable added to the smoke test"},
    ("tsc --checkJs", "gate"): {
        "category": "type check", "command": "npx --no-install tsc -p .", "files": {"tsconfig.json": TSCONFIG},
        "dev": ["typescript", "@types/node"],
        "break": "printf '/** @type {number} */\\nconst brokenType = \"x\";\\n' >> test/smoke.test.js",
        "what": "a string assigned to a number in the smoke test"},
    ("node --test", "gate"): {
        "category": "unit tests", "command": "node --test", "files": {}, "break": FLIP,
        "what": "the smoke test's assertion inverted"},
    ("node --test --experimental-test-coverage", "gate"): {
        "category": "coverage", "command": COVERAGE_CMD, "files": {},
        "break": "i=0; while [ $i -lt 400 ]; do echo \"function uncovered$i() { return $i; }\" >> \"$ARTISAN_SOURCE\"; i=$((i+1)); done",
        "what": "400 untested lines added to a source file", "needs_source": True},
    ("Semgrep CE", "gate"): {
        "category": "SAST", "command": "semgrep scan --error --quiet --config p/javascript .", "files": {},
        "break": "printf 'eval(process.argv[2]);\\n' >> test/smoke.test.js", "bin": "semgrep",
        "what": "a call to eval on user input added",
        "step": "python3 -m pip install semgrep==1.188.0"},
    ("gitleaks CLI", "gate"): {
        "category": "secrets", "command": "gitleaks dir . --no-banner", "files": {},
        "break": "printf 'aws_access_key_id = AKIA%s\\n' ZZ7VRSQ2WBGN4HDQP > leaked.env", "bin": "gitleaks",
        "what": "a fake access key committed", "step": GITLEAKS_STEP},
    ("OSV-Scanner", "gate"): {
        "category": "dependency audit", "command": "bash %s gate" % AUDIT, "files": {}, "bin": "osv-scanner",
        "break": "npm install --package-lock-only --no-audit --no-fund minimist@0.0.8",
        "what": "a dependency with a known advisory added"},
}
TOOLS[("tsc", "gate")] = dict(TOOLS[("tsc --checkJs", "gate")])
QUARANTINE_TOOL = {
    "category": "quarantine", "command": "bash %s check" % QUARANTINE, "files": {"quarantine.txt": QUARANTINE_LIST},
    "break": "printf 'flaky.test #1 expires 2000-01-01 an expired entry\\n' >> quarantine.txt",
    "what": "an expired quarantine entry added"}
ORDER = ["lint", "type check", "unit tests", "quarantine", "coverage", "SAST", "secrets", "dependency audit"]


class BuildError(Exception):
    pass


def run(args, cwd, **kw):
    kw.setdefault("capture_output", True)
    kw.setdefault("text", True)
    return subprocess.run(args, cwd=cwd, **kw)


def git(repo, *args, check=True):
    p = run(["git", *args], repo)
    if check and p.returncode:
        raise BuildError("git %s failed: %s" % (" ".join(args), p.stderr.strip()))
    return p.stdout.strip()


def source_files(repo):
    """Code the repo already has: source files that aren't tests or config."""
    found = []
    for root, dirs, files in os.walk(repo):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for f in files:
            rel = os.path.relpath(os.path.join(root, f), repo)
            low = f.lower()
            if (low.endswith(SOURCE_EXT) and ".test." not in low and ".spec." not in low
                    and not low.endswith(".config.js")
                    and not low.endswith(".d.ts")):
                found.append(rel)
    return sorted(found)


def tickets_for(repo, sources):
    out = []
    for rel in sources:
        base, _ = os.path.splitext(rel)
        folder, stem = os.path.split(base)
        tested = False
        for where in {os.path.join(repo, folder), os.path.join(repo, "test"), os.path.join(repo, "tests")}:
            if os.path.isdir(where) and any(f.startswith(stem + ".test.") or f.startswith(stem + ".spec.")
                                            for f in os.listdir(where)):
                tested = True
        if not tested:
            out.append({"title": "Tests for %s" % rel, "label": "ready-for-agent",
                        "body": "%s existed before the CI harness was installed and has no test. Write tests for its "
                                "behaviour through its public interface; coverage is held by the ratchet." % rel})
    return out


def write_file(repo, rel, text, kept):
    path = os.path.join(repo, rel)
    if os.path.exists(path):
        kept.append(rel)
        return
    os.makedirs(os.path.dirname(path) or repo, exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def planned(plan, components):
    """[(tool entry, row)] for every plan row this harness can install, and
    [{category, tool, why}] for the rest."""
    node = any("node.js" in c.get("stack", "").lower() or "typescript" in c.get("stack", "").lower() for c in components)
    chosen, skipped, seen = [], [], set()
    for row in plan["rows"]:
        if row["kind"] != "check" or not row["tool"]:
            continue
        entry = TOOLS.get((row["tool"], row["when"] if row["when"] == "gate" else "scheduled"))
        any_repo = row["component"] == ci_plan.WHOLE_REPO
        scheduled_audit = row["category"] == "dependency audit" and row["when"] == "scheduled"
        if scheduled_audit:
            chosen.append(({"category": "dependency audit", "command": "bash %s full" % AUDIT, "files": {},
                            "bin": "osv-scanner", "scheduled": True}, row))
            continue
        if not entry or (not any_repo and not node):
            skipped.append({"category": row["category"], "tool": row["tool"],
                            "why": "no template for %s on this stack: a recommendation to file" % row["tool"]})
            continue
        if entry["command"] in seen:
            continue
        seen.add(entry["command"])
        chosen.append((entry, row))
    return chosen, skipped


def render_workflow(template, entries):
    steps, installs = [], []
    for e in entries:
        if e.get("step") and e["step"] not in installs:
            installs.append(e["step"])
    for s in installs:
        steps.append("      - run: |\n" + "".join("          %s\n" % l for l in s.strip().splitlines()))
    for e in entries:
        steps.append("      - name: %s\n        run: |\n          %s\n" % (e["category"], e["command"]))
    return template.replace("#ARTISAN-CHECKS\n", "".join(steps))


def prove(repo, plugin, entry, prepare):
    """(status, reason): proven, or unproven with why."""
    if entry.get("bin") and not shutil.which(entry["bin"]):
        return "unproven", "%s isn't installed on the machine that built this" % entry["bin"]
    ps = os.path.join(plugin, "skills", "setup", "scripts", "project-setup.sh")
    brk = entry["break"]
    env = dict(os.environ)
    if entry.get("needs_source"):
        env["ARTISAN_SOURCE"] = entry["source"]
    p = subprocess.run(["bash", ps, "prove-check", "--prepare", prepare, "--break", brk, "--", entry["command"]],
                       cwd=repo, capture_output=True, text=True, env=env)
    first = (p.stdout.strip().splitlines() or ["no outcome"])[0]
    outcome = first.split("\t")[0]
    if outcome == "proven":
        return "proven", ""
    return "unproven", "%s: it %s" % (outcome, {
        "cannot-fail": "still passed after the break", "already-failing": "failed before any break",
        "no-break": "had no break that changed a file", "prepare-failed": "couldn't prepare its dependencies",
    }.get(outcome, "gave no outcome"))


def build(repo, plan_file, plugin, floor, name, commit, startdir):
    repo = os.path.abspath(repo)
    origin_branch = git(repo, "rev-parse", "--abbrev-ref", "HEAD")
    try:
        return build_on_branch(repo, plan_file, plugin, floor, name, commit, startdir)
    except BuildError as e:
        if git(repo, "rev-parse", "--abbrev-ref", "HEAD", check=False) == BRANCH:
            raise BuildError("%s. %s may be half built: to start again, run `git checkout -f %s`, `git branch -D %s` "
                             "and delete the files it wrote (`git status` lists them)" % (e, BRANCH, origin_branch, BRANCH))
        raise


def build_on_branch(repo, plan_file, plugin, floor, name, commit, startdir):
    if not re.match(r"^[0-9]+$", floor) or not 0 <= int(floor) <= 100:
        raise BuildError("--floor is a whole percentage, 0 to 100")
    git(repo, "rev-parse", "--git-dir")
    if git(repo, "branch", "--list", BRANCH):
        raise BuildError("the branch %s already exists: merge or delete it, then rerun" % BRANCH)
    with open(plan_file, encoding="utf-8") as f:
        plan = json.load(f)
    sketch = ci_sketch.recorded(repo)
    chosen, skipped = planned(plan, sketch[0])
    sources = source_files(repo)
    git(repo, "checkout", "-q", "-b", BRANCH)
    kept, today = [], datetime.date.today().isoformat()

    by_cat = {}
    for e in [e for e, _ in chosen if not e.get("scheduled")] + [QUARANTINE_TOOL]:
        by_cat.setdefault(e["category"], []).append(e)
    gate = [e for c in ORDER for e in by_cat.get(c, [])]
    node_checks = any(e.get("dev") or e["command"] == "node --test" or e["category"] == "coverage" for e in gate)
    if node_checks:
        write_file(repo, "test/smoke.test.js", SMOKE, kept)
        if not os.path.exists(os.path.join(repo, "package.json")):
            write_file(repo, "package.json", json.dumps({"name": os.path.basename(repo).lower(), "private": True,
                                                         "version": "0.0.0"}, indent=2) + "\n", kept)
    for e in gate:
        for rel, text in e["files"].items():
            write_file(repo, rel, text, kept)
    # The scripts the checks call, copied so CI runs them without the plugin.
    os.makedirs(os.path.join(repo, ".artisan-agent", "ci"), exist_ok=True)
    wanted = [os.path.basename(RATCHET), os.path.basename(QUARANTINE)]
    if any(e["category"] == "dependency audit" for e, _ in chosen):
        wanted.append(os.path.basename(AUDIT))
    for script in wanted:
        dest = os.path.join(repo, ".artisan-agent", "ci", script)
        if not os.path.exists(dest):
            shutil.copy(os.path.join(plugin, "templates", "ci", script), dest)
    run(["bash", os.path.join(repo, RATCHET), "init", "--percent", floor], repo)
    # Always installed, so package-lock.json exists for the workflow's npm ci.
    dev = sorted({d for e in gate for d in e.get("dev", [])})
    if node_checks:
        p = run(["npm", "install", "--no-audit", "--no-fund"] + (["--save-dev", *dev] if dev else []), repo)
        if p.returncode:
            raise BuildError("npm install failed: %s" % p.stderr.strip()[-300:])

    # The starter workflow, rendered with the checks above, and the scheduled audit.
    paths = []
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "starter")
        os.makedirs(src)
        if startdir:
            for f in os.listdir(startdir):
                shutil.copy(os.path.join(startdir, f), src)
        else:
            shutil.copy(os.path.join(plugin, "templates", "ci", "github-actions", "ci.yml"), src)
        wf = os.path.join(src, "ci.yml")
        if os.path.exists(wf):
            with open(wf, encoding="utf-8") as f:
                text = f.read()
            with open(wf, "w", encoding="utf-8") as f:
                f.write(render_workflow(text, gate))
        origin = commit if name else "plugin-%s" % os.path.basename(plugin)
        p = run([os.path.join(plugin, "scripts", "ci-provider.sh"), "--provider", "github-actions",
                 "install-starter", repo, src, origin or "unknown"], repo)
        if p.returncode:
            raise BuildError("starter workflow not installed: %s" % p.stderr.strip())
        paths = p.stdout.split()
    scheduled = [e for e, _ in chosen if e.get("scheduled")]
    for e in scheduled:
        p = run([os.path.join(plugin, "scripts", "ci-provider.sh"), "--provider", "github-actions",
                 "schedule-check", repo, "dependency-audit", "0 6 * * 1", e["command"]], repo)
        if p.returncode:
            raise BuildError("scheduled audit not set up: %s" % p.stderr.strip())
        paths.append(p.stdout.strip())
    if name:
        ci_plan.main("copied", repo, "", "", name, commit)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "Install the CI harness: test runner, checks, starter workflow")

    # Prove every installed check from the committed tree.
    source = next((s for s in sources if s.endswith((".js", ".cjs"))), None)
    installed, lines, waivers = [], [], []
    for e in gate + scheduled:
        cmd = e["command"]
        if e.get("needs_source"):
            e["source"] = source
        if e.get("needs_source") and not source:
            status, because = "unproven", NO_CODE
        elif e.get("scheduled"):
            status, because = "unproven", "a scheduled audit runs on the CI timer; its first run proves it"
        else:
            status, because = prove(repo, plugin, e, "npm ci" if os.path.exists(os.path.join(repo, "package-lock.json")) else "true")
        mark = " (scheduled)" if e.get("scheduled") else ""
        if status == "proven":
            lines.append("- `%s`: proven to fail on %s, breaking: %s%s" % (cmd, today, e["what"], mark))
        else:
            lines.append("- `%s`: unproven, because: %s%s" % (cmd, because, mark))
            waivers.append("- `%s`: %s" % (cmd, because))
        installed.append({"category": e["category"], "command": cmd, "status": status, "because": because,
                          "scheduled": bool(e.get("scheduled"))})
    edit = os.path.join(plugin, "skills", "setup", "scripts", "project_edit.py")
    target = os.path.join(repo, "CODING_STANDARDS.md")
    for heading, items in (("Checks", lines), ("Waivers", waivers)):
        if items:
            p = run(["python3", "-I", edit, "section", target, heading, *items], repo)
            if p.returncode:
                raise BuildError("could not record %s: %s" % (heading, p.stderr.strip()))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "Record the proven CI checks and their waivers")
    print(json.dumps({"branch": BRANCH, "installed": installed, "skipped": skipped, "kept": kept,
                      "tickets": tickets_for(repo, sources), "files": paths, "floor": int(floor)}))
    return 0


def pr(repo, gh):
    repo = os.path.abspath(repo)
    if git(repo, "rev-parse", "--abbrev-ref", "HEAD") != BRANCH:
        raise BuildError("not on %s: run ci.sh build first" % BRANCH)
    base = (git(repo, "symbolic-ref", "-q", "refs/remotes/origin/HEAD", check=False) or "refs/remotes/origin/main").rsplit("/", 1)[-1]
    # Old config keys are rewritten in this PR (#561); the keys read as before until then.
    migrate = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "setup", "scripts", "project-setup.sh")
    p = run(["bash", migrate, "migrate", repo], repo)
    if p.returncode:
        raise BuildError("migrating the old config keys failed: %s" % p.stderr.strip())
    if git(repo, "status", "--porcelain", "--", ".artisan-agent/config.yml", "CODING_STANDARDS.md"):
        git(repo, "add", "--", ".artisan-agent/config.yml", "CODING_STANDARDS.md")
        git(repo, "commit", "-q", "-m", "Rewrite the old config keys")
    git(repo, "push", "-q", "-u", "origin", BRANCH)
    body = ("The CI harness from /artisan-agent:ci: the test runner and its smoke test, coverage at the floor, "
            "linters, type checker, scanners, the quarantine list and the starter workflow (third-party actions "
            "pinned by commit SHA). Each check was proven to fail on a deliberate break; the ones that couldn't be "
            "have a waiver line in CODING_STANDARDS.md. `.artisan-agent/ci.md` holds the sketch and plan.")
    p = run([gh, "pr", "create", "--head", BRANCH, "--base", base, "--title", "Install the CI harness", "--body", body], repo)
    if p.returncode:
        raise BuildError("gh pr create failed; the branch is pushed: %s" % p.stderr.strip())
    print("pr: %s" % p.stdout.strip())
    return 0


if __name__ == "__main__":
    try:
        if sys.argv[1] == "pr":
            sys.exit(pr(sys.argv[2], sys.argv[3]))
        sys.exit(build(*sys.argv[2:]))
    except (BuildError, ci_plan.PlanError) as e:
        sys.stderr.write("ci.sh: %s\n" % e)
        sys.exit(1)
