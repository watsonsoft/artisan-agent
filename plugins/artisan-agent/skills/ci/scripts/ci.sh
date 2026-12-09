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
#        ci.sh recommend [--repo DIR]
#                                    on a repo with its own CI (a workflow or a
#                                    recorded check): the approved plan's rows
#                                    its CI doesn't run, as numbered
#                                    recommendations, written to the
#                                    "## Recommendations" section of ci.md and
#                                    printed as {existing, recommendations,
#                                    unpicked}. A workflow file is never
#                                    changed and nothing is filed.
#        ci.sh file N... [--repo DIR] [--tracker-repo OWNER/NAME] [--label L]...
#                                    file the recommendations the Artisan named
#                                    as tickets, through tracker.sh (kind
#                                    recommendation), label ready-for-agent
#                                    unless --label says otherwise; prints
#                                    [{id, ticket, url}]. One already filed is
#                                    skipped; an unknown number files nothing.
#
# A row is {kind (check, waiver or unproven), component, category, tool,
# alternative, needs, proof, when (gate or scheduled), source (team, starter,
# project or none)}. drafts are pick lines for the standards repo's
# "## Check tools", for what it hasn't picked. The line formats are described
# in templates/ci/starter-standards.md, the starter catalogue itself.
#
# Exit status: 0 ok, 1 a standards repo, pick line or check line that can't be
# read (recommend and file: no plan or recommendations recorded, an unknown
# number, a ticket that could not be filed), 2 bad usage, 3 no architecture
# sketch, 4 recommend on a repo with no CI of its own. Nothing is built or
# installed.
set -euo pipefail

SKILL_SCRIPTS=$(cd "$(dirname "$0")" && pwd)
PLUGIN=$(cd "$SKILL_SCRIPTS/../../.." && pwd)
# shellcheck source=../../../scripts/lib/config-lib.sh
. "$PLUGIN/scripts/lib/config-lib.sh"

die() { printf 'ci.sh: %s\n' "$*" >&2; exit 1; }
usage() { printf 'usage: ci.sh plan|build|pr|copied|recommend [--repo DIR] [--floor N] | ci.sh file N... [--repo DIR] [--tracker-repo OWNER/NAME] [--label L]...\n' >&2; exit 2; }

[ $# -ge 1 ] || usage
cmd=$1 repo= tracker_repo= floor=80
labels='[]'
ids=()
shift
case $cmd in plan | build | pr | copied | recommend | file) ;; *) usage ;; esac
while [ $# -gt 0 ]; do
  case $1 in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --floor) [ "$cmd" = build ] && [ $# -ge 2 ] || usage; floor=$2; shift 2 ;;
    --tracker-repo) [ "$cmd" = file ] && [ $# -ge 2 ] || usage; tracker_repo=$2; shift 2 ;;
    --label) [ "$cmd" = file ] && [ $# -ge 2 ] || usage; labels=$(jq -c --arg l "$2" '. + [$l]' <<<"$labels"); shift 2 ;;
    *[!0-9]* | '') usage ;;
    *) [ "$cmd" = file ] || usage; ids+=("$1"); shift ;;
  esac
done
repo=${repo:-.}
[ "$cmd" != file ] || [ ${#ids[@]} -gt 0 ] || die "name the recommendations to file; nothing is filed otherwise"
[ "$labels" != '[]' ] || labels='["ready-for-agent"]'
[ -d "$repo" ] || die "no such directory: $repo"

if [ "$cmd" = file ]; then
  exec python3 "$SKILL_SCRIPTS/ci_recommend.py" file "$repo" "$PLUGIN/scripts/tracker.sh" "$labels" "$tracker_repo" "${ids[@]}"
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ci-plan.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

if [ "$cmd" = recommend ]; then
  "$PLUGIN/scripts/checks.sh" json --dir "$repo" >"$tmp/checks.json" || die "could not read the recorded checks"
  status=0
  python3 "$SKILL_SCRIPTS/ci_recommend.py" recommend "$repo" "$tmp/checks.json" || status=$?
  exit "$status"
fi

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
