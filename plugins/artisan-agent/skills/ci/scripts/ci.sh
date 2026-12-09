#!/usr/bin/env bash
# The CI plan /artisan-agent:ci puts up for approval (#554).
#
# Usage: ci.sh plan   [--repo DIR]   one row per check, from the recorded
#                                    architecture sketch (ci-sketch.sh), the
#                                    Agent standards repo's picks or the
#                                    starter catalogue, and the project's
#                                    waivers and unproven checks. Writes the
#                                    "## CI plan" section of
#                                    .artisan-agent/ci.md and prints
#                                    {rows, drafts, drift, standards}.
#        ci.sh build [--repo DIR] [--floor N]
#                                    install the planned harness on a new repo
#                                    (#555): on branch artisan/ci-harness, the
#                                    test runner and its smoke test, coverage at
#                                    the floor (default 80), linters, type
#                                    checker, scanners, the quarantine list and
#                                    the starter workflow, then prove each check
#                                    fails on a deliberate break and record it
#                                    in CODING_STANDARDS.md (## Checks, with a
#                                    ## Waivers line for each one left unproven).
#                                    Prints {branch, installed, skipped, kept,
#                                    tickets, files, floor}.
#        ci.sh pr [--repo DIR]       push the harness branch and open its PR; run
#                                    alone this skill ends here (setup's own PR
#                                    carries the harness when it calls build).
#        ci.sh copied [--repo DIR]   record in ci.md the Agent standards repo
#                                    commit a starter workflow was copied
#                                    from; a later plan says when it moved.
#
# A row is {kind (check, waiver or unproven), component, category, tool,
# alternative, needs, proof, when (gate or scheduled), source (team, starter,
# project or none)}. drafts are pick lines for the standards repo's
# "## Check tools", for what it hasn't picked. The line formats are described
# in templates/ci/starter-standards.md, the starter catalogue itself.
#
# Exit status: 0 ok, 1 a standards repo, pick line or check line that can't be
# read, 2 bad usage, 3 no architecture sketch. Nothing is built or installed.
set -euo pipefail

SKILL_SCRIPTS=$(cd "$(dirname "$0")" && pwd)
PLUGIN=$(cd "$SKILL_SCRIPTS/../../.." && pwd)
# shellcheck source=../../../scripts/lib/config-lib.sh
. "$PLUGIN/scripts/lib/config-lib.sh"

die() { printf 'ci.sh: %s\n' "$*" >&2; exit 1; }
usage() { printf 'usage: ci.sh plan|build|pr|copied [--repo DIR] [--floor N]\n' >&2; exit 2; }

[ $# -ge 1 ] || usage
cmd=$1 repo=. floor=80
shift
case $cmd in plan | build | pr | copied) ;; *) usage ;; esac
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --repo) repo=$2 ;;
    --floor) [ "$cmd" = build ] || usage; floor=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -d "$repo" ] || die "no such directory: $repo"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ci-plan.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

name=$("$PLUGIN/scripts/config.sh" get agent_standards_repo --file "$repo/.artisan-agent/config.yml" |
  jq -r '. // empty')
commit=
if [ -n "$name" ]; then
  # Policy is read live: planning from the starter while the team's picks
  # can't be read would pass them off as having none.
  standards_clone "$name" || die "could not clone the Agent standards repo $name"
  dir=$(standards_dir "$name")
  GIT_TERMINAL_PROMPT=0 git -C "$dir" fetch -q origin 2>/dev/null ||
    printf 'ci.sh: could not fetch the Agent standards repo %s; using the cached clone\n' "$name" >&2
  ref=$(git -C "$dir" symbolic-ref -q refs/remotes/origin/HEAD) || ref=refs/remotes/origin/main
  commit=$(git -C "$dir" rev-parse --verify -q "$ref^{commit}") ||
    die "the Agent standards repo $name has no commit to read"
  if git -C "$dir" cat-file -e "$commit:CODING_STANDARDS.md" 2>/dev/null; then
    git -C "$dir" show "$commit:CODING_STANDARDS.md" >"$tmp/team.md"
  fi
fi

if [ "$cmd" = pr ]; then
  exec python3 "$SKILL_SCRIPTS/ci_build.py" pr "$repo" "${GH_BIN:-gh}"
fi

if [ "$cmd" = plan ] || [ "$cmd" = build ]; then
  "$PLUGIN/scripts/checks.sh" json --dir "$repo" >"$tmp/checks.json" || die "could not read the recorded checks"
fi

if [ "$cmd" = build ]; then
  # The approved plan is recomputed, so the build never installs from a stale table.
  python3 "$SKILL_SCRIPTS/ci_plan.py" plan "$repo" "$tmp" "$PLUGIN/templates/ci/starter-standards.md" "$name" "$commit" >"$tmp/plan.json" ||
    exit $?
  startdir=
  [ -z "${dir:-}" ] || [ ! -d "$dir/ci/github-actions" ] || startdir=$dir/ci/github-actions
  exec python3 "$SKILL_SCRIPTS/ci_build.py" build "$repo" "$tmp/plan.json" "$PLUGIN" "$floor" "$name" "$commit" "$startdir"
fi

python3 "$SKILL_SCRIPTS/ci_plan.py" "$cmd" "$repo" "$tmp" "$PLUGIN/templates/ci/starter-standards.md" "$name" "$commit"
