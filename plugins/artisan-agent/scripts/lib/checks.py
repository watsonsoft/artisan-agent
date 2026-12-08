"""The one reader of a project's recorded checks: CODING_STANDARDS.md `## Checks`.

Setup (/artisan-agent:setup, project_edit.py section) writes one line per
check it proved can fail:

    - `<command>`: proven to fail on <YYYY-MM-DD>, breaking: <the break>

and, for a check that can't run on every machine (#542), ends the line with
" (needs: a, b)", the capabilities a machine must have to run it; without it a
check runs anywhere. The older "(runs_locally: ...)" lines (#194) still read:
mac as needs macos, never as needs ci, always as nothing. A check whose result
depends on more than the tree, the command and the machine's OS and needs
(the network, a clock, an outside service) marks itself " (non-hermetic)",
before or after its needs; the results ledger never reuses its result in
another environment (#546, ADR 0006).

A check that couldn't be broken on purpose is recorded as unproven, with why
(#550); it still runs and still blocks:

    - `<command>`: unproven, because: <reason>

A scheduled check (GLOSSARY.md) marks itself " (scheduled)"; it runs on a
timer, so it is listed apart from the checks a merge runs. A project's waivers
are the lines of `## Waivers`, "- `<command>`: <reason>" or
"- <standard>: <reason>"; a line with no reason waives nothing.

Usage: python3 -I checks.py <CODING_STANDARDS.md path>

Prints JSON on stdout, always exit 0 for a readable or missing file:
    {"recorded": true,  "file": ..., "checks": [{"command", "proven_on", "break", "needs", "hermetic",
                                                  "unproven", "waiver"}],
     "scheduled": [the same shape], "waivers": [{"subject", "reason"}],
     "unwaived": [each unproven command, scheduled or not, with no waiver]}
    {"recorded": false, "file": ..., "checks": [], ..., "reason": "..."}
A line in the section that isn't a "- `command`" bullet is ignored, as are
lines inside a fenced code block or an HTML comment. A command listed twice
counts once. A capability name that isn't lower-case letters, digits, "-" or
"_", an empty needs, or a runs_locally other than always, mac or never: exit 1.
"""

import json
import os
import re
import sys

SETUP_LINE = re.compile(r"^[-*]\s+`(.+?)`:\s*proven to fail on\s+(\S+?),?\s+breaking:\s*(.*)$")
ANY_LINE = re.compile(r"^[-*]\s+`([^`]+)`(?::\s*(.*))?$")
HEADING = re.compile(r"^#{1,2}\s")
RUNS_LOCALLY = re.compile(r"\s*\(runs_locally:\s*([^)]*?)\s*\)\s*$")
OLD_VALUES = {"always": [], "mac": ["macos"], "never": ["ci"]}
NEEDS = re.compile(r"\s*\(needs:\s*([^)]*?)\s*\)\s*$")
NON_HERMETIC = re.compile(r"\s*\(non-hermetic\)\s*$")
SCHEDULED = re.compile(r"\s*\(scheduled\)\s*$")
UNPROVEN = re.compile(r"^unproven\b[\s,:;]*(?:because:)?\s*(.*)$", re.IGNORECASE)
WAIVER = re.compile(r"^[-*]\s+(?:`([^`]+)`|([^`:]+?))\s*:\s*(\S.*)$")
CAPABILITY = re.compile(r"^[a-z0-9][a-z0-9_-]*$")


def section(lines, heading):
    """The lines under '## heading', up to the next # or ## heading, or None."""
    want = "## " + heading
    for i, line in enumerate(lines):
        if line.strip() == want:
            j = i + 1
            while j < len(lines) and not HEADING.match(lines[j]):
                j += 1
            return lines[i + 1:j]
    return None


def split_mark(line, mark):
    """(the line without a trailing mark, whether it had one)."""
    r = mark.search(line)
    return (line[:r.start()], True) if r else (line, False)


def split_needs(line):
    """(the line without its trailing needs or runs_locally, the needs)."""
    r = NEEDS.search(line)
    if r:
        needs = [n.strip() for n in r.group(1).split(",")]
        if not all(CAPABILITY.match(n) for n in needs):
            raise ValueError("needs must be capability names separated by commas, not %r: %s" % (r.group(1), line))
        return line[:r.start()], needs
    r = RUNS_LOCALLY.search(line)
    if r:
        if r.group(1) not in OLD_VALUES:
            raise ValueError("runs_locally must be always, mac or never, not %r: %s" % (r.group(1), line))
        return line[:r.start()], list(OLD_VALUES[r.group(1)])
    return line, []


def bullets(body):
    """The stripped lines of a section outside fenced blocks and HTML comments."""
    fenced = comment = False
    for raw in body:
        line = raw.strip()
        if line.startswith("```") or line.startswith("~~~"):
            fenced = not fenced
            continue
        if comment:
            comment = "-->" not in line
            continue
        if line.startswith("<!--"):
            comment = "-->" not in line
            continue
        if not fenced:
            yield line


def parse_check(line):
    """(the check a bullet records or None, whether it is scheduled)."""
    scheduled = non_hermetic = False
    needs = []
    while True:  # the trailing marks, in any order
        line, found_scheduled = split_mark(line, SCHEDULED)
        line, found_non_hermetic = split_mark(line, NON_HERMETIC)
        line, found_needs = split_needs(line)
        scheduled = scheduled or found_scheduled
        non_hermetic = non_hermetic or found_non_hermetic
        needs = needs or found_needs
        if not (found_scheduled or found_non_hermetic or found_needs):
            break
    check = {"proven_on": None, "break": None, "unproven": None}
    m = SETUP_LINE.match(line)
    if m:
        check.update({"command": m.group(1), "proven_on": m.group(2), "break": m.group(3)})
    else:
        m = ANY_LINE.match(line)
        if not m:
            return None, False
        check["command"] = m.group(1)
        u = UNPROVEN.match(m.group(2) or "")
        if u:
            check["unproven"] = u.group(1)
    check["needs"] = needs
    check["hermetic"] = not non_hermetic
    return check, scheduled


def read_waivers(lines):
    waivers = []
    for line in bullets(section(lines, "Waivers") or []):
        m = WAIVER.match(line)
        if m:
            waivers.append({"subject": m.group(1) or m.group(2), "reason": m.group(3)})
    return waivers


def read(path):
    out = {"recorded": False, "file": path, "checks": [], "scheduled": [], "waivers": [], "unwaived": []}
    if not os.path.isfile(path):
        out["reason"] = "no %s" % os.path.basename(path)
        return out
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    out["waivers"] = read_waivers(lines)
    reasons = {w["subject"]: w["reason"] for w in out["waivers"]}
    body = section(lines, "Checks")
    if body is None:
        out["reason"] = "%s has no ## Checks section" % os.path.basename(path)
        return out
    seen = set()  # (scheduled, command): a command may be recorded both ways
    for line in bullets(body):
        check, scheduled = parse_check(line)
        if check and check["command"].strip() and (scheduled, check["command"]) not in seen:
            seen.add((scheduled, check["command"]))
            check["waiver"] = reasons.get(check["command"])
            out["scheduled" if scheduled else "checks"].append(check)
            if check["unproven"] is not None and check["waiver"] is None:
                out["unwaived"] += [] if check["command"] in out["unwaived"] else [check["command"]]
    if out["checks"]:
        out["recorded"] = True
    elif out["scheduled"]:
        out["reason"] = "## Checks in %s lists only scheduled checks" % os.path.basename(path)
    else:
        out["reason"] = "## Checks in %s lists no checks" % os.path.basename(path)
    return out


def runs(script, command):
    """Whether a shell script runs command: on a line of its own or beside
    other words, never inside a longer word or a comment."""
    want = r"(?<![^\s;&|(])" + re.escape(" ".join(command.split())) + r"(?![^\s;&|)])"
    lines = script.replace("\\\n", " ").split("\n")
    return any(re.search(want, " ".join(re.sub(r"(?<!\S)#.*", "", l).split())) for l in lines)


def unrecorded(path, jobs):
    """The ids of the jobs that can block a merge and run no recorded check."""
    commands = [c["command"] for c in read(path)["checks"]]
    return [j["id"] for j in jobs
            if j["blocks"] and not any(runs(s, c) for s in j["runs"] for c in commands)]


def main(argv):
    jobs = len(argv) == 3 and argv[2] == "--unrecorded"
    if len(argv) != 2 and not jobs:
        sys.stderr.write("usage: checks.py <CODING_STANDARDS.md> [--unrecorded < gate-jobs.json]\n")
        return 2
    try:
        if jobs:
            for job in unrecorded(argv[1], json.load(sys.stdin)):
                print(job)
            return 0
        out = read(argv[1])
    except ValueError as e:
        sys.stderr.write("checks.py: %s\n" % e)
        return 1
    json.dump(out, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
