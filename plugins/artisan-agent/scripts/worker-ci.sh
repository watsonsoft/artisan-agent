#!/usr/bin/env bash
# A worker's CI run on its own branch (#194). A recorded check this machine
# can't run (it needs a capability the machine lacks: checks.sh ci-only) is run
# by the project's gate workflow on the worker's branch instead, whatever the
# merge gate mode (#542). The worker (/artisan-agent:implement) calls
# `run`, fixes and calls it again until it is green, and puts every record in
# its evidence's ci_runs; the verifier calls `check` on the green one. It
# opens no PR. It reaches CI, the branch push and the repo's identity only
# through ci-provider.sh (ADR 0007, #540). Rules: ${CLAUDE_PLUGIN_ROOT}/references/checks.md, "A worker's
# CI run".
#
# Usage:
#   worker-ci.sh run [--dir D] [--branch B] [--repo O/N] [--remote R]
#                    [--timeout-minutes M] [--wait-run ID]
#       push B (default: D's current branch; D defaults to the top of the
#       checkout holding the current directory) at its tip to R (default
#       origin), start the gate workflow (ci_gate.workflow in the project
#       config) there with the inputs in ci_gate.worker_inputs, on the
#       project's CI provider (ci_gate.provider), and wait, in this one call, for that
#       dispatch's run (a run started on B for the tip, newer than any before
#       the dispatch). --wait-run ID waits on run ID, which an
#       earlier call dispatched for the same tip and gave up waiting on (19,
#       no conclusion in time): no push and no new dispatch. Prints the
#       record as JSON:
#         {workflow, branch, sha, tree, run_id, url, conclusion, jobs,
#          inputs, full, checks, started_at, finished_at, minutes}
#       full is true when inputs is empty, a record only: the merge gate
#       reads the run itself before reusing it (merge-gate.sh ci
#       --reuse-run, #212); checks are the CI-only checks it stood
#       for; minutes is the run's own time (created to last updated), what it
#       costs the attempt. A red record also holds failing_tests
#       (merge-gate.sh failed-tests), one with no verdict a why. M defaults to
#       ci_gate.timeout_minutes (30).
#       Run by a run's worker (ARTISAN_RUN_DIR set), the push is noted in
#       the run (pushed.sh note), which deletes B on R once its ticket
#       closes or leaves the run (#211).
#       Exit 0 green (success), 7 red (failure or timed_out), 19 no verdict
#       (push or dispatch failed, none in time, any other conclusion), 16
#       nothing to run on CI: every check runs
#       here (prints {checks: [], why}, dispatches nothing), 1 no gate
#       workflow recorded.
#   worker-ci.sh check --repo O/N --run-id ID --sha SHA [--provider P]
#       whether run ID is green for exactly SHA, read from provider P (default:
#       the project's, from the current directory's config): prints
#       {run_id, url, conclusion, sha, ok, why}. Exit 0 ok, 7 not (red, for
#       another commit, or not found).
#
# Environment: ARTISAN_CI_POLL_SECONDS, the wait between readings (default
# 60); ARTISAN_MERGE_GATE and ARTISAN_HOST_OS as in merge-gate.sh.
#
# Exit status: 0 ok, 1 error, 2 usage, 7 red, 16 nothing to run, 19 no
# verdict (scripts/README.md, "Exit status").
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq and the provider's CLI
# (gh for github-actions).

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'worker-ci.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# ci OPERATION [ARGS]: the operation on the CI provider; the dispatcher reads
# the project's provider when CI_PROVIDER is empty.
CI_PROVIDER= CI_REPO= CI_WF=
ci() { "$SCRIPT_DIR/ci-provider.sh" ${CI_PROVIDER:+--provider "$CI_PROVIDER"} --repo "$CI_REPO" --workflow "$CI_WF" "$@"; }

# The runs started on BRANCH (the newest 20, any commit), as a JSON list; []
# when there are none.
runs_on() { # branch
  ci list-runs --ref "$1" --limit 20 || echo '[]'
}

cmd_run() {
  local dir="" branch="" repo="" remote=origin timeout="" cfg="" wf="" inputs="" ci="" sha="" tree=""
  local before=0 run="" id="" view="" deadline=0 poll=${ARTISAN_CI_POLL_SECONDS:-60} conclusion="" started="" f=""
  local wait_run=""
  local -a params=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) [ $# -ge 2 ] || usage; dir=$2; shift 2 ;;
      --branch) [ $# -ge 2 ] || usage; branch=$2; shift 2 ;;
      --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
      --remote) [ $# -ge 2 ] || usage; remote=$2; shift 2 ;;
      --timeout-minutes) [ $# -ge 2 ] || usage; timeout=$2; shift 2 ;;
      --wait-run) [ $# -ge 2 ] || usage; wait_run=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$dir" ] || dir=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git checkout; pass --dir"
  [ -n "$branch" ] || branch=$(git -C "$dir" symbolic-ref -q --short HEAD) || die "$dir is not on a branch; pass --branch"
  ci=$("$SCRIPT_DIR/checks.sh" ci-only --dir "$dir" | jq -Rsc 'split("\n") | map(select(. != ""))') \
    || die "could not read the recorded checks in $dir"
  if [ "$ci" = '[]' ]; then
    jq -nc '{checks: [], why: "nothing to run on CI: this machine runs every recorded check (checks.sh ci-only)"}'
    return 16
  fi
  cfg=$(cd "$dir" && "$SCRIPT_DIR/config.sh" show) || die "could not read the project config"
  wf=$(jq -r '.ci_gate.workflow // ""' <<<"$cfg")
  [ -n "$wf" ] || die "the project records no gate workflow (ci_gate.workflow in .artisan-agent/config.yml), so $(jq -r 'join(", ")' <<<"$ci") can't run on CI"
  inputs=$(jq -c '.ci_gate.worker_inputs // {}' <<<"$cfg")
  [ -n "$timeout" ] || timeout=$(jq -r '.ci_gate.timeout_minutes // 30' <<<"$cfg")
  case "$timeout" in '' | *[!0-9]*) die "--timeout-minutes must be a whole number" ;; esac
  case "$wait_run" in *[!0-9]*) die "--wait-run must be a run id" ;; esac
  CI_PROVIDER=$(jq -r '.ci_gate.provider // "github-actions"' <<<"$cfg")
  CI_WF=$wf
  ci capabilities >/dev/null || die "could not reach CI provider $CI_PROVIDER"
  if [ -z "$repo" ]; then
    repo=$(ci repo-id "$dir" "$remote") || true
    [ -n "$repo" ] || die "could not tell the repo from $remote; pass --repo"
  fi
  CI_REPO=$repo
  sha=$(git -C "$dir" rev-parse --verify "refs/heads/$branch^{commit}") || die "no branch $branch in $dir"
  tree=$(git -C "$dir" rev-parse "$sha^{tree}")
  while IFS= read -r f; do [ -z "$f" ] || params+=("$f"); done < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' <<<"$inputs")

  # record run-json why: the run's record.
  record() {
    jq -nc --argjson r "$1" --arg why "$2" --arg wf "$wf" --arg b "$branch" --arg sha "$sha" --arg tree "$tree" \
      --argjson in "$inputs" --argjson ci "$ci" --arg s "$started" --arg f "$(now_iso)" '
      def secs: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
      {workflow: $wf, branch: $b, sha: $sha, tree: $tree,
       run_id: ($r.databaseId // null), url: ($r.url // null), conclusion: ($r.conclusion // null),
       jobs: [($r.jobs // [])[] | {name, conclusion}],
       inputs: $in, full: ($in == {}), checks: $ci, started_at: $s, finished_at: $f,
       minutes: (if $r.createdAt and $r.updatedAt
                 then ((($r.updatedAt | secs) - ($r.createdAt | secs)) / 60 * 10 | ceil) / 10 else null end)}
      + (if $why == "" then {} else {why: $why} end)'
  }

  started=$(now_iso)
  if [ -n "$wait_run" ]; then
    # Waiting on a run an earlier call dispatched: no push, no new dispatch.
    before=$((wait_run - 1))
  else
    # The newest run before the dispatch: only a newer one is this dispatch's.
    before=$(runs_on "$branch" | jq '[.[].databaseId] | max // 0')
    if ! ci push-branch "$dir" "$remote" "$sha" "$branch" --force; then
      record '{}' "could not push $branch to $remote"
      return 19
    fi
    # A run's worker notes the push, so the run deletes the branch on the
    # remote once its ticket closes or leaves the run (pushed.sh, #211).
    if [ -n "${ARTISAN_RUN_DIR:-}" ] && [ -f "$ARTISAN_RUN_DIR/state.json" ]; then
      "$SCRIPT_DIR/pushed.sh" note "$ARTISAN_RUN_DIR" "$branch" "$sha" --remote "$remote" --by worker-ci \
        || echo "worker-ci.sh: could not note the push of $branch in $ARTISAN_RUN_DIR; the run will not delete it" >&2
    fi
    if ! ci start "$branch" ${params[@]+"${params[@]}"} >/dev/null 2>&1; then
      record '{}' "could not dispatch $wf on $branch (CI refused the start)"
      return 19
    fi
  fi
  deadline=$(($(date +%s) + timeout * 60))
  while :; do
    run=$(runs_on "$branch" | jq -c --arg sha "$sha" --argjson b "$before" --arg w "$wait_run" '
      [.[] | select(.headSha == $sha and (if $w != "" then .databaseId == ($w | tonumber) else .databaseId > $b end))]
      | sort_by(.databaseId) | first // empty')
    if [ -n "$run" ] && [ "$(jq -r .status <<<"$run")" = completed ]; then break; fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      [ -n "$run" ] || run='{}'
      record "$run" "no conclusion from $wf for $sha within $timeout minutes"
      return 19
    fi
    sleep "$poll"
  done
  id=$(jq -r .databaseId <<<"$run")
  view=$(ci view "$id" databaseId,headSha,status,conclusion,url,jobs,createdAt,updatedAt --no-attempt) || view=$run
  jq -e --arg sha "$sha" '.headSha == $sha' <<<"$view" >/dev/null 2>&1 || view=$run
  conclusion=$(jq -r '.conclusion // ""' <<<"$view")
  case "$conclusion" in
    success) record "$view" "" ;;
    failure | timed_out)
      record "$view" "" | jq -c --argjson f "$( (cd "$dir" && "$SCRIPT_DIR/merge-gate.sh" failed-tests --repo "$repo" --run-id "$id") 2>/dev/null || echo null)" \
        '. + {failing_tests: $f}'
      return 7 ;;
    *)
      record "$view" "$wf concluded ${conclusion:-nothing} for $sha, so CI did not judge it"
      return 19 ;;
  esac
}

cmd_check() {
  local repo="" id="" sha="" view="" why=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
      --run-id) [ $# -ge 2 ] || usage; id=$2; shift 2 ;;
      --sha) [ $# -ge 2 ] || usage; sha=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$repo" ] && [ -n "$id" ] && [ -n "$sha" ] || usage
  CI_REPO=$repo
  view=$(ci view "$id" databaseId,headSha,status,conclusion,url --no-attempt) || view=""
  if [ -z "$view" ]; then
    why="no run $id on $repo"
    view='{}'
  elif [ "$(jq -r .headSha <<<"$view")" != "$sha" ]; then
    why="run $id ran $(jq -r .headSha <<<"$view"), not $sha"
  elif [ "$(jq -r '.conclusion // ""' <<<"$view")" != success ]; then
    why="run $id concluded $(jq -r '.conclusion // "nothing yet"' <<<"$view"), not success"
  fi
  jq -nc --argjson r "$view" --arg id "$id" --arg why "$why" '
    {run_id: ($r.databaseId // ($id | tonumber? // $id)), url: ($r.url // null), conclusion: ($r.conclusion // null),
     sha: ($r.headSha // null), ok: ($why == "")} + (if $why == "" then {} else {why: $why} end)'
  [ -z "$why" ] || return 7
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  run) cmd_run "$@" ;;
  check) cmd_check "$@" ;;
  *) usage ;;
esac
