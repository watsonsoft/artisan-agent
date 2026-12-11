"""A GitHub Actions workflow's jobs against the runner rules (#558).

Run, never imported: python3 -I ga-runner-flags.py <workflow>... Standard
library only, so it reads by indentation what it needs: the triggers under
on:, and per job its runs-on, if:, environment: and whether it deploys. Prints
JSON [{file, job, rule, why, environment?}], one per broken rule:

  fork-prs-on-self-hosted     a pull_request or pull_request_target trigger
                              and a self-hosted job no if: keeps to the
                              repo's own branches
  deploy-on-self-hosted       a deploy job on a self-hosted runner
  deploy-without-environment  a deploy job with no environment:, so no
                              protection rule can hold it

A deploy job's environment is returned as {environment} on a
deploy-environment line for the caller to check for protection rules.
"""

import json
import re
import sys

KEY = re.compile(r"^( *)([A-Za-z0-9_.-]+)\s*:(?:\s+(.*))?$")
DEPLOY = re.compile(r"\bdeploy|\bpublish\b|\brelease\b", re.I)
OWN_REPO = re.compile(r"head\.repo\.(full_name|fork)|github\.repository\b")


def indent(line):
    return len(line) - len(line.lstrip(" "))


def blocks(lines, start, base):
    """The child keys of the block starting after line start, at more than base indent."""
    out, cur, child = {}, None, None
    for line in lines[start:]:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if indent(line) <= base:
            break
        m = KEY.match(line)
        if m and (child is None or len(m.group(1)) == child):
            child = len(m.group(1))
            cur = m.group(2)
            out[cur] = [line]
        elif cur is not None:
            out[cur].append(line)
    return out


def flags(path, name):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    top = blocks(["x:"] + lines, 1, -1)
    on = " ".join(top.get("on", []) + top.get('"on"', []))
    fork_prs = re.search(r"\bpull_request(_target)?\b", on) is not None
    out = []
    for job, body in blocks(top.get("jobs", ["jobs:"]), 1, 0).items():
        text = "\n".join(body)
        m = re.search(r"^\s*runs-on\s*:(.*(?:\n\s+-.*)*)", text, re.M)
        runs_on = m.group(1) if m else ""
        self_hosted = "self-hosted" in runs_on
        # only the job's own if: (at its keys' indent), never a step's
        keys = min((indent(l) for l in body[1:] if l.strip()), default=0)
        guard = re.search(r"^ {%d}if\s*:(.*)$" % keys, text, re.M)
        guarded = guard is not None and OWN_REPO.search(guard.group(1)) is not None
        env = re.search(r"^ {%d}environment\s*:\s*(\S.*)?$" % keys, text, re.M)
        steps = "\n".join(l for l in body if re.match(r"^\s*(-\s*)?(run|uses|name)\s*:", l))
        deploys = DEPLOY.search(job) is not None or DEPLOY.search(steps) is not None
        row = {"file": name, "job": job}
        if fork_prs and self_hosted and not guarded:
            out.append(dict(row, rule="fork-prs-on-self-hosted",
                            why="a fork's pull request can run on a self-hosted runner"))
        if deploys and self_hosted:
            out.append(dict(row, rule="deploy-on-self-hosted",
                            why="a deploy job runs on a self-hosted runner"))
        if deploys and env is None:
            out.append(dict(row, rule="deploy-without-environment",
                            why="a deploy job with no environment, so no protection rule holds it"))
        elif deploys:
            value = (env.group(1) or "").strip().strip("'\"")
            if not value:
                nm = re.search(r"^\s+name\s*:\s*(\S+)", text[env.end():], re.M)
                value = nm.group(1).strip("'\"") if nm else ""
            out.append(dict(row, rule="deploy-environment", environment=value))
    return out


def main(argv):
    out = []
    for arg in argv[1:]:
        path, _, name = arg.partition("=")
        out.extend(flags(path, name or path))
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
