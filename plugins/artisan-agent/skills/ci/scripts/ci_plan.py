"""The CI plan behind ci.sh (#554). See that script's usage."""

import json
import os
import re
import sys

sys.dont_write_bytecode = True
import ci_sketch  # noqa: E402

SECTION = "## CI plan"
STARTER_SECTION = "## Starter workflows"
HEADERS = ["Component", "Category", "Tool", "Strongest alternative, and why it lost", "Needs",
           "How it's proven", "Gate or scheduled", "Pick from"]
COLUMNS = ["component", "category", "tool", "alternative", "needs", "proof", "when", "source"]
# The testing standards (#518): the level, and the sketch cell it needs filled.
TEST_LEVELS = {"unit tests": None, "integration tests": "io", "e2e tests": "journeys"}
WHOLE_REPO = "whole repo"

PICK = re.compile(r"^- (?P<stack>[^,:`]+), (?P<category>[^:`]+): `(?P<tool>[^`]+)`"
                  r"(?:, over `(?P<alt>[^`]+)`: (?P<why>.*?))?"
                  r"(?P<marks>(?: \((?:needs: [^()]*|scheduled)\))*)\s*$")


class PlanError(Exception):
    pass


def standards(text, where):
    """({category lower: (name, proof)}, [pick]) from a standards file."""
    categories, picks = {}, []
    for heading, lines in ci_sketch.sections(text):
        for line in (l.rstrip() for l in lines):
            if not line.startswith("- "):
                continue
            if heading == "## Check categories":
                name, _, proof = line[2:].partition(":")
                categories[name.strip().lower()] = (name.strip(), proof.strip())
            elif heading == "## Check tools":
                m = PICK.match(line)
                if not m:
                    raise PlanError("unreadable pick line in %s: %s" % (where, line))
                needs = re.search(r"\(needs: ([^()]*)\)", m.group("marks"))
                picks.append({"stack": m.group("stack").strip(), "category": m.group("category").strip().lower(),
                              "tool": m.group("tool"),
                              "alternative": "%s: %s" % (m.group("alt"), m.group("why")) if m.group("alt") else "",
                              "needs": needs.group(1).strip() if needs else "",
                              "when": "scheduled" if "(scheduled)" in m.group("marks") else "gate",
                              "line": line})
    return categories, picks


def stack_groups(cell):
    """The component's stacks, each with its fallbacks. TypeScript is Node.js
    with types, so it takes Node.js's picks where it has none of its own."""
    stacks = [s.strip() for s in cell.split(",") if s.strip()]
    if "TypeScript" in stacks:
        rest = [s for s in stacks if s not in ("TypeScript", "Node.js")]
        return [["TypeScript", "Node.js"]] + [[s] for s in rest]
    return [[s] for s in stacks] or [[]]


def resolve(category, group, team, starter):
    """(source, picks): the team's for the stack, then its `any`, then the starter's."""
    for source, picks in (("team", team), ("starter", starter)):
        for stack in group + ["any"]:
            found = [p for p in picks if p["category"] == category and p["stack"].lower() == stack.lower()]
            if found:
                return source, found
    return "none", []


def row(kind, component, category, **cells):
    out = dict.fromkeys(COLUMNS, "")
    out.update(kind=kind, component=component, category=category, **cells)
    return out


def check_rows(components, categories, team, starter):
    """(rows, drafted pick lines) for every category each component needs."""
    rows, drafts, seen = [], [], set()
    for category, (name, proof) in categories.items():
        for component in components:
            needed = TEST_LEVELS.get(category)
            if needed and not component.get(needed):
                continue
            for group in stack_groups(component.get("stack", "")):
                source, picks = resolve(category, group, team, starter)
                # With no pick, a category no stack has a pick for is the repo's.
                repo_wide = picks[0]["stack"] == "any" if picks else \
                    not any(p["category"] == category for p in team + starter)
                # A test level is each component's own, whatever its tool.
                who = WHOLE_REPO if repo_wide and category not in TEST_LEVELS else component["component"]
                for pick in picks or [{"tool": "", "alternative": "", "needs": "", "when": "gate"}]:
                    r = row("check", who, name, tool=pick["tool"], alternative=pick["alternative"],
                            needs=pick["needs"], proof=proof, when=pick["when"], source=source)
                    key = tuple(r[c] for c in COLUMNS)
                    if key not in seen:
                        seen.add(key)
                        rows.append(r)
                    if source == "starter" and pick["line"] not in drafts:
                        drafts.append(pick["line"])
    order = [c["component"] for c in components] + [WHOLE_REPO]
    rows.sort(key=lambda r: order.index(r["component"]))
    return rows, drafts


def exception_rows(rows, checks):
    """Drop what a waiver skips, and add the waiver and unproven rows."""
    unproven = [(c, "gate") for c in checks.get("checks", []) if c.get("unproven")]
    unproven += [(c, "scheduled") for c in checks.get("scheduled", []) if c.get("unproven")]
    commands = {c["command"] for c, _ in unproven}
    extra = []
    for waiver in checks.get("waivers", []):
        subject = waiver["subject"].strip("`")
        if subject in commands:
            continue  # shown on that check's own row
        low = subject.lower()
        gate_only = low.endswith(" at the gate")
        category = low[:-len(" at the gate")] if gate_only else low
        rows = [r for r in rows
                if not (r["category"].lower() == category and (not gate_only or r["when"] == "gate"))]
        extra.append(row("waiver", WHOLE_REPO, subject, proof="waived: " + waiver["reason"], source="project"))
    for check, when in unproven:
        waiver = "waiver: " + check["waiver"] if check.get("waiver") else "no waiver"
        extra.append(row("unproven", WHOLE_REPO, "unproven check", tool=check["command"],
                         needs=", ".join(check.get("needs") or []),
                         proof="unproven: %s; %s" % (check["unproven"], waiver), when=when, source="project"))
    return rows + extra


def copied_from(repo):
    """(standards repo, commit) the starter was copied from, or None."""
    for heading, lines in ci_sketch.sections(ci_sketch.read_text(ci_sketch.ci_md(repo))):
        if heading == STARTER_SECTION:
            m = re.search(r"Copied from (\S+) at ([0-9a-f]{7,40})\.", "\n".join(lines))
            if m:
                return m.group(1), m.group(2)
    return None


def drift_line(repo, name, commit):
    got = copied_from(repo)
    if not got or got[0] != name or commit.startswith(got[1]):
        return ""
    return ("The Agent standards repo %s has moved since the starter was copied (%s, now %s)."
            % (name, got[1][:7], commit[:7]))


def body(plan):
    lines = [""]
    if plan["drift"]:
        lines += [plan["drift"], ""]
    lines += ["| " + " | ".join(HEADERS) + " |", "|" + "---|" * len(HEADERS)]
    lines += ["| " + " | ".join(ci_sketch.cell(r[c]) for c in COLUMNS) + " |" for r in plan["rows"]]
    if plan["drafts"]:
        lines += ["", "Drafted picks for `## Check tools` in %s:" % plan["standards"], "", "```"]
        lines += plan["drafts"] + ["```"]
    return lines + [""]


def main(cmd, repo, tmp, starter_file, name, commit):
    if cmd == "copied":
        if not name:
            raise PlanError("the project names no Agent standards repo")
        ci_sketch.put_section(repo, STARTER_SECTION, ["", "Copied from %s at %s." % (name, commit), ""])
        return 0
    sketch = ci_sketch.recorded(repo)
    if sketch is None:
        sys.stderr.write("ci.sh plan: no architecture sketch in %s\n" % ci_sketch.ci_md(repo))
        return 3
    starter_categories, starter = standards(ci_sketch.read_text(starter_file), starter_file)
    team_categories, team = standards(ci_sketch.read_text(os.path.join(tmp, "team.md")), name)
    # The team's categories are the plan's; the starter says how to break one
    # the team lists without saying.
    categories = {k: (n, p or starter_categories.get(k, ("", ""))[1])
                  for k, (n, p) in (team_categories or starter_categories).items()}
    for level in TEST_LEVELS:
        categories.setdefault(level, starter_categories[level])
    rows, drafts = check_rows(sketch[0], categories, team, starter)
    with open(os.path.join(tmp, "checks.json"), encoding="utf-8") as f:
        checks = json.load(f)
    plan = {"rows": exception_rows(rows, checks), "drafts": drafts if name else [],
            "drift": drift_line(repo, name, commit), "standards": name}
    ci_sketch.put_section(repo, SECTION, body(plan))
    print(json.dumps(plan))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except PlanError as e:
        sys.stderr.write("ci.sh: %s\n" % e)
        sys.exit(1)
