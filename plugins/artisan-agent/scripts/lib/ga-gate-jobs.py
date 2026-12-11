"""A GitHub Actions workflow's jobs, as ci-provider.sh gate-jobs prints them.

Run, never imported: python3 -I ga-gate-jobs.py <workflow>. Standard library
only, so it reads by indentation what it needs and nothing else: each key
under jobs:, its job-level name and continue-on-error, and every run: script in it.
Exit status: 0 ok, 1 no jobs found.
"""

import json
import re
import sys

KEY = re.compile(r"^( *)(- +)?([\"']?)([A-Za-z0-9_.-]+)\3\s*:(?:\s+(.*))?$")


def indent(line):
    return len(line) - len(line.lstrip(" "))


def jobs(lines):
    out, inside, job_indent, key_indent = [], False, None, None
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if indent(line) == 0:
            inside = re.match(r"^jobs\s*:\s*(#.*)?$", line) is not None
            continue
        m = KEY.match(line)
        if not inside or not m:
            continue
        depth = indent(line)
        job_indent = depth if job_indent is None else job_indent
        if depth == job_indent:
            out.append({"id": m.group(4), "blocks": True, "runs": []})
            key_indent = None
            continue
        if not out:
            continue
        key_indent = depth if key_indent is None else key_indent
        key, value = m.group(4), (m.group(5) or "").strip()
        if depth == key_indent and key == "name" and value:
            # the check a branch rule names: the job's name when it has one
            out[-1]["name"] = value.split(" #")[0].strip().strip("\"'")
        if depth == key_indent and key == "continue-on-error":
            out[-1]["blocks"] = value.split("#")[0].strip() != "true"
        if key != "run":
            continue
        # the value's own lines: those indented past the "run" key
        column = depth + len(m.group(2) or "")
        more = []
        while i < len(lines) and (not lines[i].strip() or indent(lines[i]) > column):
            more.append(lines[i].strip())
            i += 1
        if value[:1] == "|":
            script = "\n".join(more)
        elif value[:1] == ">" or not value:
            script = " ".join(more).strip()
        else:
            script = " ".join([value] + more).strip()
            if len(script) > 1 and script[0] == script[-1] and script[0] in "\"'":
                script = script[1:-1]
        out[-1]["runs"].append(script)
    return out


def main(argv):
    with open(argv[1], encoding="utf-8", errors="replace") as f:
        found = jobs(f.read().splitlines())
    if not found:
        sys.stderr.write("ga-gate-jobs.py: no jobs in %s\n" % argv[1])
        return 1
    print(json.dumps(found))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
