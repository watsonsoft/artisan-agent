"""The recommendations behind ci.sh recommend and ci.sh file (#556). See that script's usage."""

import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
import ci_plan  # noqa: E402
import ci_sketch  # noqa: E402

SECTION = "## Recommendations"
HEADERS = ["#", "Component", "Category", "Tool", "Strongest alternative, and why it lost",
           "How it's proven", "Gate or scheduled", "Ticket"]
COLUMNS = ["id", "component", "category", "tool", "alternative", "proof", "when", "ticket"]
KEY = ("component", "category", "tool")
# A tool's first word names it only when it names little else.
GENERIC = {"node", "go", "cargo", "python", "python3", "npm", "pnpm", "yarn", "make", "mvn", "gradle", "dotnet"}


class RecommendError(Exception):
    pass


def table_rows(lines, columns):
    rows = []
    for line in [l for l in lines if l.strip().startswith("|")][2:]:
        cells = ci_sketch.split_row(line)
        cells += [""] * (len(columns) - len(cells))
        rows.append(dict(zip(columns, cells[:len(columns)])))
    return rows


def section_lines(repo, heading):
    for h, lines in ci_sketch.sections(ci_sketch.read_text(ci_sketch.ci_md(repo))):
        if h == heading:
            return lines
    return None


def corpus(repo, checks):
    """Lower-cased text of what the repo's own CI runs: its workflows and recorded checks."""
    texts = [t for t in ci_sketch.workflow_texts(repo) if t]
    commands = [c["command"] for c in checks.get("checks", []) + checks.get("scheduled", [])]
    return [t.lower() for t in texts], "\n".join(commands).lower()


def names(tool):
    """What a workflow would say if it ran the tool: the whole pick, or it without flags."""
    tool = tool.lower().strip()
    bare = " ".join(w for w in tool.split() if not w.startswith("-"))
    found = [tool]
    if bare and bare != tool and (len(bare.split()) > 1 or bare not in GENERIC):
        found.append(bare)
    first = (bare or tool).split()[0] if (bare or tool).split() else ""
    if first and first not in found and first not in GENERIC and len(first) >= 5:
        found.append(first)  # "gitleaks CLI" runs as `gitleaks detect`
    return found


def covered(row, texts, commands):
    return any(n in commands or any(n in t for t in texts) for n in names(row["tool"]))


def recommend(repo, checks):
    """(recommendations, unpicked rows), or None when the repo has no CI of its own."""
    texts, commands = corpus(repo, checks)
    if not texts and not commands:
        return None
    lines = section_lines(repo, ci_plan.SECTION)
    if lines is None:
        raise RecommendError("no CI plan in %s: run ci.sh plan first" % ci_sketch.ci_md(repo))
    plan = table_rows(lines, ci_plan.COLUMNS)
    filed = {tuple(r[k] for k in KEY): r["ticket"]
             for r in table_rows(section_lines(repo, SECTION) or [], COLUMNS) if r["ticket"]}
    out, unpicked = [], []
    for r in plan:
        # Waivers and unproven checks are the project's own words about its checks.
        if r["proof"].startswith(("waived:", "unproven:")):
            continue
        if not r["tool"]:
            unpicked.append(r)
        elif not covered(r, texts, commands):
            out.append(r)
    recs = []
    for i, r in enumerate(out, 1):
        rec = {c: r.get(c, "") for c in COLUMNS}
        rec["id"] = str(i)
        rec["ticket"] = filed.get(tuple(rec[k] for k in KEY), "")
        recs.append(rec)
    return recs, unpicked


def write(repo, recs):
    body = ["", "A repo with its own CI is never given a workflow. Name the ones to file as tickets (`ci.sh file`).", "",
            "| " + " | ".join(HEADERS) + " |", "|" + "---|" * len(HEADERS)]
    body += ["| " + " | ".join(ci_sketch.cell(r[c]) for c in COLUMNS) + " |" for r in recs]
    ci_sketch.put_section(repo, SECTION, body + [""])


def ticket_body(r):
    where = "the whole repo" if r["component"] == ci_plan.WHOLE_REPO else "`%s`" % r["component"]
    lines = ["Recommended by `/artisan-agent:ci` for %s, which has no %s check in its CI." % (where, r["category"]), "",
             "## What to build", "",
             "Add %s, run %s, to the repo's own CI. Edit its existing workflow; add no second one." %
             (("`%s`" % r["tool"]), "at the gate" if r["when"] != "scheduled" else "on a schedule"), ""]
    if r["alternative"]:
        lines += ["Picked over %s." % r["alternative"], ""]
    lines += ["## Acceptance criteria", "",
              "- [ ] The check runs in CI.",
              "- [ ] It fails on a deliberate break: %s." % (r["proof"] or "one the check should catch"),
              "- [ ] The break is reverted once shown.", ""]
    return "\n".join(lines)


def cmd_recommend(repo, checks_file):
    with open(checks_file, encoding="utf-8") as f:
        checks = json.load(f)
    got = recommend(repo, checks)
    if got is None:
        print(json.dumps({"existing": False, "recommendations": [], "unpicked": []}))
        return 4
    recs, unpicked = got
    write(repo, recs)
    print(json.dumps({"existing": True, "recommendations": recs, "unpicked": unpicked}))
    return 0


def cmd_file(repo, tracker, labels, tracker_repo, ids):
    lines = section_lines(repo, SECTION)
    if lines is None:
        raise RecommendError("no recommendations in %s: run ci.sh recommend first" % ci_sketch.ci_md(repo))
    recs = table_rows(lines, COLUMNS)
    by_id = {r["id"]: r for r in recs}
    for i in ids:
        if i not in by_id:
            raise RecommendError("no recommendation %s (there are %d)" % (i, len(recs)))
    filed = []
    for i in dict.fromkeys(ids):
        r = by_id[i]
        if r["ticket"]:
            sys.stderr.write("ci.sh: recommendation %s is already filed as %s\n" % (i, r["ticket"]))
            continue
        title = "Add %s (%s) to CI%s" % (r["category"], r["tool"],
                                         "" if r["component"] == ci_plan.WHOLE_REPO else " for " + r["component"])
        cmd = [tracker, "new-issue", "--kind", "recommendation", "--project", repo, "--"]
        if tracker_repo:
            cmd += ["-R", tracker_repo]
        cmd += ["--title", title]
        for label in labels:
            cmd += ["--label", label]
        cmd += ["--body-file", "-"]
        res = subprocess.run(cmd, input=ticket_body(r), capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(res.stderr)
            print(json.dumps(filed))  # what exists in the tracker already
            raise RecommendError("could not file recommendation %s" % i)
        url = res.stdout.strip().splitlines()[-1] if res.stdout.strip() else ""
        m = re.search(r"/(\d+)$", url)
        r["ticket"] = "#" + m.group(1) if m else url
        filed.append({"id": i, "ticket": r["ticket"], "url": url})
        write(repo, recs)  # so a failure on a later one keeps what was filed
    print(json.dumps(filed))
    return 0


if __name__ == "__main__":
    try:
        if sys.argv[1] == "recommend":
            sys.exit(cmd_recommend(sys.argv[2], sys.argv[3]))
        sys.exit(cmd_file(sys.argv[2], sys.argv[3], json.loads(sys.argv[4]), sys.argv[5], sys.argv[6:]))
    except RecommendError as e:
        sys.stderr.write("ci.sh: %s\n" % e)
        sys.exit(1)
