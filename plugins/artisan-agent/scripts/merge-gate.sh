#!/usr/bin/env bash
# The merge gate's two modes (#139): where the full suite runs after a merge.
# The project may choose (#343): merge_gate: local | ci in its
# .artisan-agent/config.yml, read first; left out, the machine may pin one:
# host.json in the individual home holds merge_gate: auto | local | ci
# (machine-setup.sh merge-gate writes it). auto, the default, follows the
# project on every OS (#544): ci when its config records a gate workflow
# (ci_gate.workflow), local when it records none. local runs the plan's suite
# in the integration worktree, as always (wave.sh). ci pushes the merge commit
# to a throwaway ci/* branch, dispatches the project's gate workflow there and
# gates on that run's overall conclusion, for that exact commit; it never runs
# the suite on this machine. This script reads and talks to CI; it never writes
# the run's state file (wave.sh does). Rules: references/checks.md, "The merge
# gate on CI".
#
# Usage:
#   merge-gate.sh mode
#       local or ci: the mode this project's merge gate runs in here: the
#       project's merge_gate, else host.json's, else auto.
#   merge-gate.sh show
#       how it was chosen, as JSON: {mode, setting, source, os, batch,
#       batch_source, priority, priority_source}. priority is the local
#       suite priority, background or normal (lib/priority-lib.sh, #248).
#   merge-gate.sh batch
#       on or off: whether wave.sh merge gates tickets ready together as one
#       merge batch (#167). host.json's merge_batch (on | off), default on.
#   merge-gate.sh start --result FILE --pid-file FILE --log FILE -- local|ci ARGS...
#       run the gate (merge-gate.sh local or ci with ARGS) detached, the way
#       run-ticket.sh starts a worker (lib/detach-lib.sh), so it outlives its
#       caller and no caller's time cap stops it (#142). Prints the gate
#       runner's pid and returns at once. The runner writes its pid to the pid
#       file and, when the gate ends, its outcome to the result file, which
#       wait-any.sh sees under results/: {exit_code, record, finished_at},
#       exit_code and record (its JSON output, or null) as the gate gave them.
#       A runner that is stopped or dies writes no result, so a missing result
#       with no live runner is a gate that never finished. The gate runs in the
#       runner's session: stopping that session's group stops the suite too.
#   merge-gate.sh local --dir D --command CMD --log FILE
#       the gate on this machine: CMD (the plan's suite) in D, its output to
#       FILE, at background priority unless host.json says
#       local_suite_priority: normal (lib/priority-lib.sh, #248; a note on
#       stderr when a priority tool is missing). Prints {mode: "local",
#       command, passed}. A check in CMD this machine lacks a capability for
#       is left out and named in FILE and in left_out: [{command, needs,
#       missing}] (checks.sh runnable, #575); with none left, nothing runs and
#       it passes. Exit 0 green, 7 red, 1 a bad local_suite_priority
#       (start refuses a local gate with one before it starts).
#   ci, find, failed-tests, infra-failure and minutes reach CI through
#   ci-provider.sh (ADR 0007) and take [--provider P]; without it the
#   dispatcher reads ci_gate.provider from the project's config.
#   merge-gate.sh find --repo O/N --workflow FILE --branch B --sha SHA
#       the gate workflow's dispatched run on B for SHA, as JSON (any status);
#       exit 1 when there is none, so a gate cut off before its dispatch has
#       no CI run to wait on.
#   merge-gate.sh ci --repo O/N --workflow FILE --branch B --sha SHA --dir D
#                    [--timeout-minutes M | --deadline EPOCH] [--resume] [--remote R]
#                    [--skip-path PATTERN]... [--base SHA] [--reuse-run ID --reuse-sha W]
#                    [--runner-waits "M..."] [--start-minutes S]
#                    [--poll-seconds P] [--rate-threshold N] [--tests "T..."]
#       push SHA (a commit in the git checkout D) to branch B on remote R
#       (default origin), dispatch FILE there (gh workflow run), wait for the
#       workflow_dispatch run on B whose head SHA is SHA, and delete B, pass
#       or fail. Prints the gate's record as JSON: {mode: "ci", workflow,
#       branch, sha, run_id, url, conclusion, jobs: [{name, conclusion}]}
#       (run_id, url, conclusion null when no run concluded; with a "why"
#       when CI gave no verdict). Exit 0 the run concluded success; 7 red:
#       it concluded failure or timed_out (the suite failed or hung); 19 no
#       verdict: the push or dispatch failed, none concluded within M minutes
#       (default 30), or the run concluded anything else (cancelled, skipped,
#       stale, startup_failure, action_required or a conclusion not known
#       here), so CI never judged the commit. A run for any other SHA never
#       counts. --deadline stops waiting at that epoch second instead of M
#       minutes from now. --resume waits on a run already dispatched on B
#       (a gate whose runner died): no push and no new dispatch.
#       Stays under the GitHub API limit (#460): polls every P seconds
#       (--poll-seconds, default 60), the interval growing by half each poll
#       up to four times P. Before it dispatches, and then at most once a
#       minute (ARTISAN_CI_RATE_CHECK_SECONDS), it reads gh api rate_limit
#       (which costs no call); with fewer than N calls left (--rate-threshold,
#       default 300) it logs a rate-limited line and waits for the reset, and
#       the record gains rate_limited: [{at, remaining, threshold, reset,
#       wait_seconds}]. A reset past the deadline, or a dispatch GitHub
#       refuses for the limit, is 19 with kind "rate-limited" and a why
#       starting "rate limited:": the run parks on ci, never "no runner
#       started".
#       --skip-path (#168, from merge_gate_skip_paths in the config) is the
#       release allowlist: before pushing, find the newest run of FILE that
#       concluded success on a commit that is an ancestor of SHA; when every
#       path SHA changed since that commit matches the allowlist, nothing is
#       pushed or dispatched and the record is green with skipped: true,
#       relied_on {run_id, url, sha} and a why naming that run. Patterns are
#       shell globs ("*" crosses "/"); they are read in order and the last to
#       match a path decides, a leading "!" meaning "never skip on this".
#       With no green ancestor, or any other path changed, CI runs as usual.
#       --reuse-run (#194, wave.sh passes it for a ticket whose worker ran
#       the gate workflow on its branch) is checked first: when run ID is a
#       workflow_dispatch run of FILE that concluded success for exactly
#       commit W, W's tree is SHA's tree (a --no-ff merge over an unmoved
#       base), and the run's name shows it ran in full (#212: at least one
#       key=value input, each at the default FILE declares at W), nothing is
#       pushed or dispatched and the record is green with reused: ID,
#       relied_on {run_id, url, sha: W} and a why naming that run. Otherwise
#       the gate runs, logging "not reusing run ID: <why>" on stderr.
#       A run short of runners (#258) is no verdict yet: when its only jobs
#       that did not pass were cancelled with GitHub's "not acquired by
#       Runner" annotation (read through gh api
#       repos/O/N/check-runs/<job id>/annotations) and every job that ran
#       passed, the gate waits the first of --runner-waits (minutes, default
#       "15 30", ci_gate.runner_wait_minutes in the config), reruns only those
#       jobs on the same run (gh run rerun --failed; a provider that cannot
#       starts a new full run, here and in the base check, #541), waits up to a fresh M
#       minutes for that attempt and judges it again, one rerun per wait. A
#       rerun that passes is green, a real failure is red as below; with the
#       waits used up and runners still missing it is 19, the why naming the
#       runner shortage and the jobs. It uses no base check. The record
#       (green, red or 19) gains runner_reruns: [{attempt, waited_minutes,
#       jobs, conclusion}]. A cancel without the annotation, or beside a real
#       failure, is judged as before.
#       Every record has tier: "ci": a merge on the CI gate needs a CI
#       verdict (#461). A gate CI gave no verdict because no runner took the
#       run (the push or dispatch failed, or the run was still queued after
#       S minutes of --start-minutes; a queued run is cancelled, also at
#       the deadline) is 19, the why naming the commit. It never runs the suite
#       itself. A run a runner started is judged as before.
#       A failed start's why carries the provider's error text. A start that
#       timed out (exit 76) left a run going: the gate looks for it for up to
#       ARTISAN_CI_LATE_RUN_SECONDS (default 90) and cancels it, or names it to
#       cancel by hand; the base check's and a new full run's start too, whose
#       why goes in base.unjudged and rerun.why (#591).
#       A red record (exit 7) also holds failing_tests: what failed-tests
#       read from the run's failed jobs (#176).
#       --base (#195) is the integration tip before the merge (a merge
#       batch's base). With it, a red run is checked before it counts: the
#       failed jobs are rerun on the merge commit (gh run rerun --failed)
#       while FILE runs on the base (pushed to B-base), both within a fresh
#       M minutes (the --deadline's span). The record gains base_check:
#       {verdict, rerun: {attempt, conclusion}, base: {sha, branch, run_id,
#       url, conclusion, failing_tests, failed_steps, flaky}}, and the verdict
#       decides (a red base's failed_steps and flaky are infra-failure's, #458;
#       flaky is also true when the failed log shows a network error):
#         flaky      the rerun passed: exit 0, conclusion success (the first
#                    try's failing_tests kept, to name in a finding)
#         base-red   the base failed too, and every test the merge commit
#                    failed failed there, both sides named: exit 7
#         new        some failures are new against the base: exit 7, with
#                    failing_tests only the new ones when the base was red
#         unchecked  neither gave a verdict in time, or the base failed and
#                    the tests couldn't be named on one side (#436): exit 7,
#                    never base-red; the ticket is charged as for a red gate
#       A base run whose only jobs that did not pass were never acquired by a
#       runner (#261, the same test as above) is rerun once on those jobs; a
#       rerun that passes or fails for real is judged as any base run, and
#       one still short of runners (or silent in time) leaves the base
#       unjudged: the verdict is never base-red, and base gains unjudged: why.
#       Both branches are deleted after (a base run still going when the
#       rerun passed is left to finish). With --resume, a run already at a
#       later attempt was cut off mid check: that attempt is the rerun, so
#       nothing is rerun again (and a green one is flaky).
#   merge-gate.sh failed-tests --repo O/N --run-id ID [--max N]
#       the tests a red run failed, read from its failed jobs' log (the REST
#       API), as JSON: {tests: [{job, name, where, message}],
#       total, truncated} with at most N tests (default 20). where is
#       file:line, or null where the log gives none; message is the first
#       assertion or error line. Reads Playwright's failure headers, the
#       FAIL lines of this plugin's tests/run.sh (never its FLAKY or
#       QUARANTINED ones), pytest's FAILED lines, Go's
#       --- FAIL and TAP's not ok. With no test it can name, excerpt holds
#       the log's last error lines instead; with no log to read, tests is
#       empty and why says so. Never fails a gate: exit 0 whether or not
#       it names a test (2 on bad arguments). A log not served yet is asked
#       for again, three times in all, ARTISAN_CI_POLL_SECONDS apart.
#   merge-gate.sh infra-failure --repo O/N --run-id ID
#       whether a red run failed only in infrastructure steps (#420), as JSON:
#       {infrastructure, flaky, failed_steps: [{job, step, error}]}. flaky is
#       true when a failed job's error is a network drop or a lost runner
#       (#458), which a rerun may clear. step is each
#       failed step (the one a lost runner cut off, when none failed); error
#       is the first failure annotation of its job's check run, else null.
#       infrastructure is true when every failed step is one no test runs in:
#       set up and complete, checkout, cache, setup-* actions, artifact
#       upload and download. ci runs it on a red run that names no failing
#       test: when true the record holds kind: "infrastructure",
#       failed_steps and why, no base check runs (the base is not in
#       question) and the exit is 19, so the run parks on CI and no ticket
#       is charged.
#   merge-gate.sh sweep --prefix P [--dir D] [--remote R]
#       delete every branch on the remote whose name starts with P (a run's
#       ci/<run-id>- leftovers from a crash). Prints one "deleted <branch>"
#       line each. A checkout without the remote has nothing to sweep.
#   merge-gate.sh minutes --repo O/N --workflow FILE [--limit N]
#       expected CI minutes per merge, from the workflow's last N (default 10)
#       completed runs: {runs, minutes (the mean), slowest} (both null with no
#       runs; wave.sh launch sizes a deadline from slowest, #312). For the
#       plan step on a CI machine.
#   merge-gate.sh workflow-check FILE
#       exit 0 when the workflow file has a workflow_dispatch trigger; 1 and a
#       line naming it otherwise (setup refuses such a gate workflow).
#
# Environment: ARTISAN_MERGE_GATE (auto|local|ci, ahead of the project's) and ARTISAN_MERGE_BATCH
# (on|off) and ARTISAN_LOCAL_SUITE_PRIORITY (background|normal) override
# host.json, for tests and trials; ARTISAN_HOST_OS (macos|linux|windows) stands in for uname;
# ARTISAN_HOME, CLAUDE_CONFIG_DIR place host.json (as login-check.sh);
# ARTISAN_CI_POLL_SECONDS, the wait between readings (default 60, from ci_gate.poll_seconds; it grows by half each poll up to four times that).
#
# Exit status: 0 ok, 1 error, 2 usage, 7 CI concluded red (failure or
# timed_out), 19 no CI verdict (scripts/README.md, "Exit status").
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq and, for ci and
# minutes, gh.

set -euo pipefail

# shellcheck source=lib/detach-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/detach-lib.sh"
# shellcheck source=lib/priority-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/priority-lib.sh"

CFG=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
# shellcheck source=lib/capabilities-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/capabilities-lib.sh"
HOST_FILE=${ARTISAN_HOME:-$CFG/artisan-agent}/host.json

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'merge-gate.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

host_os() {
  if [ -n "${ARTISAN_HOST_OS:-}" ]; then printf '%s\n' "$ARTISAN_HOST_OS"
  else
    case "$(uname -s)" in
      Darwin) echo macos ;;
      MINGW* | MSYS* | CYGWIN*) echo windows ;;
      *) echo linux ;;
    esac
  fi
}

# capabilities_json OS: what this machine has (#542): its detected OS, then
# host.json's declared capabilities (lib/capabilities-lib.sh).
capabilities_json() {
  local declared='[]'
  if [ -f "$HOST_FILE" ]; then
    declared=$(jq -ce '.capabilities // [] | if type == "array" and all(type == "string") then . else false end' "$HOST_FILE" 2>/dev/null) \
      || die "capabilities must be a list of names ($HOST_FILE)"
  fi
  capabilities_of "$1" "$declared"
}

# batch_setting: "<on|off> <source>", from ARTISAN_MERGE_BATCH, else
# host.json's merge_batch, else on.
batch_setting() {
  local b="" src=""
  if [ -n "${ARTISAN_MERGE_BATCH:-}" ]; then
    b=$ARTISAN_MERGE_BATCH src=ARTISAN_MERGE_BATCH
  elif [ -f "$HOST_FILE" ] && b=$(jq -er '.merge_batch // empty' "$HOST_FILE" 2>/dev/null); then
    src=$HOST_FILE
  else
    b=on src=default
  fi
  case "$b" in on | off) ;; *) die "merge_batch must be on or off, not \"$b\" ($src)" ;; esac
  printf '%s %s\n' "$b" "$src"
}

cmd_batch() { batch_setting | cut -d' ' -f1; }

# project_config: the project's effective config as JSON, in PROJECT_CFG, read
# once, and its file in PROJECT_CFG_FILE; fails when this directory is in no
# git checkout or the project has no config file. The file is
# <main checkout>/.artisan-agent/config.yml, as config.sh reads it; one that
# can't be read ends the script, as a bad setting does.
PROJECT_CFG= PROJECT_CFG_FILE=
project_config() {
  local common="" file=""
  [ -z "$PROJECT_CFG" ] || return 0
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  file="$(dirname "$common")/.artisan-agent/config.yml"
  [ -f "$file" ] || return 1
  PROJECT_CFG=$("$(cd "$(dirname "$0")" && pwd)/config.sh" show --file "$file") || exit 1
  PROJECT_CFG_FILE=$file
}

# project_value FILTER: that value of the project's config; fails when the
# project has no config or leaves the value out or empty.
project_value() {
  local v=""
  project_config || return 1
  v=$(jq -r "$1 // empty" <<<"$PROJECT_CFG")
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

# mode_choose: how the mode was chosen, in MODE (and MODE_SETTING,
# MODE_SOURCE, MODE_OS); dies on a bad setting.
MODE= MODE_SETTING= MODE_SOURCE= MODE_OS=
mode_choose() {
  local setting="" source="" os="" mode=""
  if [ -n "${ARTISAN_MERGE_GATE:-}" ]; then
    setting=$ARTISAN_MERGE_GATE source=ARTISAN_MERGE_GATE
  elif project_config && setting=$(project_value .merge_gate); then
    source=$PROJECT_CFG_FILE
  elif [ -f "$HOST_FILE" ] && setting=$(jq -er '.merge_gate // empty' "$HOST_FILE" 2>/dev/null); then
    source=$HOST_FILE
  else
    setting=auto source=default
  fi
  os=$(host_os)
  case "$setting" in
    local | ci) mode=$setting ;;
    # project_config first, here: project_value's $(...) would not keep it.
    auto) if project_config && project_value .ci_gate.workflow >/dev/null; then mode=ci; else mode=local; fi ;;
    *) die "merge_gate must be auto, local or ci, not \"$setting\" ($source)" ;;
  esac
  MODE=$mode MODE_SETTING=$setting MODE_SOURCE=$source MODE_OS=$os
}

# mode_json: how the mode was chosen, {mode, setting, source, os}.
mode_json() {
  mode_choose
  jq -nc --arg m "$MODE" --arg s "$MODE_SETTING" --arg src "$MODE_SOURCE" --arg os "$MODE_OS" \
    '{mode: $m, setting: $s, source: $src, os: $os}'
}

cmd_show() {
  local m="" batch="" prio="" caps=""
  m=$(mode_json)
  caps=$(capabilities_json "$(host_os)") || exit 1
  batch=$(batch_setting)
  prio=$(priority_setting) || exit 1
  jq -c --arg b "${batch%% *}" --arg bsrc "${batch#* }" --arg p "${prio%% *}" --arg psrc "${prio#* }" --argjson c "$caps" \
    '. + {capabilities: $c, batch: $b, batch_source: $bsrc, priority: $p, priority_source: $psrc}' <<<"$m"
}

# The mode alone needs no JSON made and read back (#185).
cmd_mode() { mode_choose; printf '%s\n' "$MODE"; }

# ----------------------------------------------------------------------- ci

# record why: the gate's record with no conclusion.
# With runner reruns (#258), it names them.
CI_REPO= CI_WF= CI_BRANCH= CI_SHA= CI_DIR= CI_REMOTE=origin CI_RUNNER_WAITS="15 30" RUNNER_RERUNS='[]'
# An all-low batch's selection for the gate workflow's tests input (#842).
CI_TESTS=
# Every CI call goes through the provider dispatcher (ADR 0007, #539).
# CI_PROVIDER empty lets it read the project's ci_gate.provider.
CI_PROVIDER=
CI_PROVIDER_SH="$(cd "$(dirname "$0")" && pwd)/ci-provider.sh"
ci() { "$CI_PROVIDER_SH" ${CI_PROVIDER:+--provider "$CI_PROVIDER"} --repo "$CI_REPO" --workflow "$CI_WF" "$@"; }
# The poll interval's start, in seconds (#460; ci_gate.poll_seconds), and the
# remaining API calls below which the gate waits for the reset
# (ci_gate.rate_limit_threshold). RATE_LIMITED holds each wait, for the record;
# RATE_KIND is "rate-limited" once a rate limit decided the gate's outcome.
CI_POLL=60 NO_BUDGET= CI_RATE_MIN=300 RATE_LIMITED='[]' RATE_KIND= RATE_LAST=0
record() { # run-json why
  jq -nc --argjson r "$1" --arg why "$2" --arg wf "$CI_WF" --arg b "$CI_BRANCH" --arg sha "$CI_SHA" \
    --argjson rr "$RUNNER_RERUNS" --argjson rl "$RATE_LIMITED" --arg kind "$RATE_KIND" '
    {mode: "ci", tier: "ci", workflow: $wf, branch: $b, sha: $sha,
     run_id: ($r.id // null), url: ($r.url // null), conclusion: ($r.conclusion // null),
     jobs: [($r.jobs // [])[] | {name, conclusion}]}
    + (if $rr == [] then {} else {runner_reruns: $rr} end)
    + (if $rl == [] then {} else {rate_limited: $rl} end)
    + (if $kind == "" then {} else {kind: $kind} end)
    + (if $why == "" then {} else {why: $why} end)'
}

# rate_guard deadline [force]: the GitHub API calls left, read from the
# rate_limit endpoint (which costs none) at most every
# ARTISAN_CI_RATE_CHECK_SECONDS (default 60) unless forced. Below
# CI_RATE_MIN the gate logs a rate-limited entry and sleeps until the reset,
# then reads again. Returns 1, with the park's why in RATE_WHY, when the reset
# lies past the deadline (epoch second) or the limit is still low then.
RATE_WHY=
rate_guard() {
  local deadline="$1" force="${2:-}" now="" out="" rem="" reset="" wait="" rc=0
  now=$(date +%s)
  [ -n "$force" ] || [ $((now - RATE_LAST)) -ge "${ARTISAN_CI_RATE_CHECK_SECONDS:-60}" ] || return 0
  while :; do
    now=$(date +%s)
    RATE_LAST=$now
    rc=0
    out=$(ci api-budget 2>/dev/null) || rc=$?
    # No API budget to read (#541): the gate polls at a fixed interval.
    [ "$rc" -ne 64 ] || NO_BUDGET=1
    [ "$rc" -eq 0 ] || out=""
    case "$out" in [0-9]*" "[0-9]*) ;; *) return 0 ;; esac
    rem=${out% *} reset=${out#* }
    [ "$rem" -lt "$CI_RATE_MIN" ] || return 0
    wait=$((reset - now + 1))
    [ "$wait" -ge 1 ] || wait=1
    RATE_LIMITED=$(jq -c --argjson rem "$rem" --argjson min "$CI_RATE_MIN" --argjson reset "$reset" --argjson at "$now" --argjson w "$wait" \
      '. + [{at: $at, remaining: $rem, threshold: $min, reset: $reset, wait_seconds: $w}]' <<<"$RATE_LIMITED")
    printf 'merge-gate.sh: rate-limited: %s GitHub API calls left (below %s), waiting %ss for the reset\n' "$rem" "$CI_RATE_MIN" "$wait" >&2
    if [ "$deadline" -gt 0 ] && [ $((now + wait)) -gt "$deadline" ]; then
      RATE_WHY="rate limited: $rem GitHub API calls left (below $CI_RATE_MIN) and the limit resets after the gate's deadline"
      return 1
    fi
    sleep "$wait"
  done
}

delete_branch() { # [branch], default the gate's
  local b="${1:-$CI_BRANCH}"
  ci delete-branch "$CI_DIR" "$CI_REMOTE" "$b" >/dev/null 2>&1 \
    || echo "merge-gate.sh: could not delete $b on $CI_REMOTE; the next gate's sweep will" >&2
}

# run_view_json run-id: the run as one line of JSON, with jobs and `attempt`.
run_view_json() { ci view "$1"; }

# run_failed_log run-id: the failed jobs' log, "<job>\t<step>\t<line>".
run_failed_log() { ci log "$1"; }

# run_failed_annotations run-id: the provider's test report for the failed
# jobs, "<job>\t\t<line>" (#457); none where it has no report.
run_failed_annotations() { ci test-report "$1" 2>/dev/null || true; }

# The dispatched run for exactly this commit: the newest run on the branch
# whose head SHA is ours. Empty while none is listed yet.
find_run() { find_run_on "$CI_BRANCH" "$CI_SHA"; }
find_run_on() { ci find-run "$1" "$2" 2>/dev/null || true; }

# skippable PATH PATTERN...: 0 when the allowlist lets a change to PATH go
# without CI: the last pattern to match decides, and "!" denies.
skippable() {
  local path="$1" pat="" neg=0 ok=1
  shift
  for pat in "$@"; do
    neg=0
    case "$pat" in '!'*) neg=1 pat=${pat#!} ;; esac
    # shellcheck disable=SC2254
    case "$path" in $pat) if [ "$neg" -eq 1 ]; then ok=1; else ok=0; fi ;; esac
  done
  return "$ok"
}

# green_ancestor: the newest successful run of the workflow whose head SHA is
# an ancestor of the candidate, as the run's JSON; empty when there is none.
green_ancestor() {
  local runs="" sha=""
  runs=$(ci list-runs --limit 50 2>/dev/null) || return 0
  for sha in $(jq -r '.[] | select(.conclusion == "success") | .sha' <<<"$runs" 2>/dev/null); do
    if git -C "$CI_DIR" merge-base --is-ancestor "$sha" "$CI_SHA" 2>/dev/null; then
      jq -c --arg sha "$sha" '[.[] | select(.conclusion == "success" and .sha == $sha)] | first' <<<"$runs"
      return 0
    fi
  done
}

# reusable_run run-id sha: the run's JSON when the merge gate may count it as
# its own (#194, #212); otherwise why not, and 1. GitHub doesn't show a run's
# inputs, so the gate workflow's run name carries them as key=value: the run
# must be a dispatch of the gate workflow, green for exactly sha, sha's tree
# the candidate's, and its name must show at least one input and every input
# it shows at the default the workflow file declares, as the gate's own
# dispatch (no inputs) runs.
reusable_run() {
  local id="$1" w="$2" t="" run="" params="" defaults="" key="" val="" def=""
  t=$(git -C "$CI_DIR" rev-parse -q --verify "$w^{tree}" 2>/dev/null) || { echo "${w:0:12} is not in $CI_DIR"; return 1; }
  [ "$t" = "$(git -C "$CI_DIR" rev-parse "$CI_SHA^{tree}")" ] || { echo "the merge's tree is not the tree of ${w:0:12}"; return 1; }
  run=$(ci view "$id" 2>/dev/null) \
    || { echo "gh run view could not read it"; return 1; }
  jq -e --arg w "$w" '.sha == $w and .conclusion == "success"' <<<"$run" >/dev/null 2>&1 \
    || { echo "it is not green for ${w:0:12}"; return 1; }
  params=$(ci run-params "$id") || { echo "$params"; return 1; }
  defaults=$(ci param-defaults "$CI_DIR" "$w") || { echo "$defaults"; return 1; }
  while IFS=$'\t' read -r key val; do
    [ -n "$key" ] || continue
    def=$(jq -er --arg k "$key" '.defaults | if has($k) then .[$k] else error end' <<<"$defaults" 2>/dev/null) \
      || { echo "its name shows $key, which $(jq -r .source <<<"$defaults") does not declare as an input"; return 1; }
    [ "$val" = "$def" ] || { echo "its name shows $key=$val, not the default ($def), so it left jobs out"; return 1; }
  done < <(jq -r 'to_entries[] | "\(.key)\t\(.value)"' <<<"$params")
  printf '%s\n' "$run"
}

# try_reuse run-id sha: when reusable_run counts that run, print the green
# record and return 0 (#194); otherwise log why not, and 1: the gate runs.
try_reuse() {
  local id="$1" w="$2" run=""
  [ -n "$id" ] && [ -n "$w" ] || return 1
  if ! run=$(reusable_run "$id" "$w"); then
    echo "merge-gate.sh: not reusing run $id: $run; running CI" >&2
    return 1
  fi
  record "$run" "CI not dispatched: the merge's tree is the tree of ${w:0:12}, which run $id passed" \
    | jq -c --argjson r "$run" --arg sha "$CI_SHA" '.sha = $sha | . + {reused: $r.id, relied_on: {run_id: $r.id, url: $r.url, sha: $r.sha}}'
}

# try_skip PATTERN...: when only allowlisted paths changed since the last
# green run, print the green record and return 0; 1 means run CI.
try_skip() {
  local green="" base="" path="" changed="" n=0
  [ $# -gt 0 ] || return 1
  green=$(green_ancestor)
  [ -n "$green" ] || return 1
  base=$(jq -r .sha <<<"$green")
  changed=$(git -C "$CI_DIR" -c core.quotepath=off diff --name-only --no-renames "$base" "$CI_SHA" 2>/dev/null) || return 1
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    skippable "$path" "$@" || return 1
    n=$((n + 1))
  done <<<"$changed"
  jq -nc --argjson g "$green" --argjson n "$n" --arg wf "$CI_WF" --arg b "$CI_BRANCH" --arg sha "$CI_SHA" '
    {mode: "ci", tier: "ci", workflow: $wf, branch: $b, sha: $sha, run_id: $g.id, url: $g.url,
     conclusion: "success", jobs: [], skipped: true,
     relied_on: {run_id: $g.id, url: $g.url, sha: $g.sha},
     why: "CI not dispatched: only release paths changed (\($n) file\(if $n == 1 then "" else "s" end)) since \($g.sha[0:12]), which run \($g.id) passed"}'
}

# gate_start branch sha deadline: start a run of sha, on branch. Sets START_ID,
# its handle, and returns start's exit; a failed start's error text is in
# START_ERR. A start that timed out (76) left a run going that would spend CI
# minutes for nobody, so it is cancelled once listed (cancel_late, #591).
START_ID= START_ERR= START_RUN='{}' START_LATE=
gate_start() {
  local rc=0 errf="" before=""
  START_ERR= START_RUN='{}' START_LATE=
  # An earlier run of this commit must not pass for the one started here.
  before=$(find_run_on "$1" "$2" | jq -r '.id // empty')
  errf=$(mktemp)
  START_ID=$(ci start "$1" ${CI_TESTS:+"tests=$CI_TESTS"} 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    START_ERR=$(tail -c 500 "$errf" | tr '\n' ' ' | sed 's/ *$//')
    [ -n "$START_ERR" ] || START_ERR="the provider's start gave no error text (exit $rc)"
  fi
  rm -f "$errf"
  [ "$rc" -ne 76 ] || cancel_late "$@" "$before"
  return "$rc"
}

# gate_start_full branch sha deadline: gate_start without the tests input (#842).
# The base check and a new full run run the whole suite: a selected test may not
# exist on the base, and the base is compared with the merge's failures.
gate_start_full() {
  local saved="$CI_TESTS" rc=0
  CI_TESTS=
  gate_start "$@" || rc=$?
  CI_TESTS=$saved
  return "$rc"
}

# cancel_late branch sha deadline before: look for a run of sha on branch other
# than before (the newest listed ahead of the start) for up to ARTISAN_CI_LATE_RUN_SECONDS (default 90, never past a deadline
# other than 0) and cancel it. Sets START_RUN, the run found, and START_LATE,
# what happened, naming what the Artisan must cancel by hand when the gate
# could not.
cancel_late() {
  local branch="$1" sha="$2" deadline="$3" before="$4" secs=${ARTISAN_CI_LATE_RUN_SECONDS:-90} end=0 run="" id=""
  end=$(($(date +%s) + secs))
  if [ "$deadline" -gt 0 ] && [ "$deadline" -lt "$end" ]; then end=$deadline; fi
  while :; do
    run=$(find_run_on "$branch" "$sha")
    if [ -n "$run" ] && [ "$(jq -r .id <<<"$run")" != "$before" ]; then break; fi
    if [ "$(date +%s)" -ge "$end" ]; then
      START_LATE="no new run was listed to cancel: cancel by hand the run of $CI_WF on $branch for $sha if one appears"
      printf 'merge-gate.sh: %s\n' "$START_LATE" >&2
      return 0
    fi
    sleep "${ARTISAN_CI_START_POLL_SECONDS:-3}"
  done
  START_RUN=$run
  id=$(jq -r .id <<<"$run")
  if [ "$(jq -r .status <<<"$run")" = completed ]; then
    START_LATE="run $id had already finished"
  elif ci cancel "$id" >/dev/null 2>&1; then
    START_LATE="cancelled run $id"
  else
    START_LATE="could not cancel run $id ($(jq -r .url <<<"$run")): cancel it by hand"
  fi
  printf 'merge-gate.sh: %s\n' "$START_LATE" >&2
}

# no_runner_jobs run-view: the jobs GitHub found no runner for (#258), as a
# JSON list of names, when they are the run's only jobs that did not pass:
# each cancelled with the "not acquired by Runner" annotation, every other
# job success, skipped or neutral. Fails otherwise (a real failure, a cancel
# for any other reason, or annotations it could not read): judged as before.
no_runner_jobs() { ci runner-shortage <<<"$1" 2>/dev/null; }

# rerun_work run-id branch attempt: run the failed work again. Sets RERUN_ID,
# the run to wait on, and RERUN_AFTER, the attempt its result must be later
# than. A provider that cannot rerun only the failed work (exit 64) starts a
# new full run on the branch instead (#541). Fails, with why in RERUN_WHY,
# when neither started.
RERUN_ID= RERUN_AFTER=0 RERUN_WHY=
rerun_work() {
  local rc=0
  RERUN_ID=$1 RERUN_AFTER=$3 RERUN_WHY=
  ci rerun-failed "$1" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    64) ;;
    *) RERUN_WHY="the rerun did not start (gh run rerun failed)"; return 1 ;;
  esac
  RERUN_AFTER=0
  if gate_start_full "$2" "$CI_SHA" 0 && [ -n "$START_ID" ]; then RERUN_ID=$START_ID; return 0; fi
  RERUN_WHY="the new full run did not start${START_ERR:+: $START_ERR}${START_LATE:+; $START_LATE}"
  return 1
}

# rerun_done run-view after sha: the rerun of sha has concluded.
rerun_done() {
  jq -e --argjson a "$2" --arg sha "$3" '.sha == $sha and (.attempt // 1) > $a and .status == "completed"' <<<"$1" >/dev/null 2>&1
}

# runner_retry run-id run-view window: a run short of runners (#258) is
# rerun, its cancelled jobs only, after each of CI_RUNNER_WAITS minutes, and
# each attempt waited on up to `window` seconds. Sets RUNNER_VIEW to the run
# as last seen and RUNNER_RERUNS; returns 0 when the run is to be judged
# (runners were there, or never missing), else prints the no-verdict record
# and returns 19.
RUNNER_VIEW= RUNNER_ID=
runner_retry() {
  local id="$1" view="$2" window="$3" jobs="" wait="" att=0 end=0 rr="" waited="" why="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}
  RUNNER_VIEW=$view RUNNER_ID=$id
  jobs=$(no_runner_jobs "$view") || return 0
  for wait in $CI_RUNNER_WAITS; do
    sleep $((wait * 60))
    waited="${waited:+$waited, }$wait"
    att=$(jq -r '.attempt // 1' <<<"$view")
    case "$att" in '' | *[!0-9]*) att=1 ;; esac
    if ! rerun_work "$id" "$CI_BRANCH" "$att"; then
      why=$RERUN_WHY
      break
    fi
    end=$(($(date +%s) + window))
    while :; do
      rr=$(run_view_json "$RERUN_ID") || rr=""
      if [ -n "$rr" ] && rerun_done "$rr" "$RERUN_AFTER" "$CI_SHA"; then break; fi
      if [ "$(date +%s)" -ge "$end" ]; then rr=""; break; fi
      sleep "$poll"
    done
    if [ -z "$rr" ]; then
      why="the rerun gave no conclusion in time"
      break
    fi
    RUNNER_RERUNS=$(jq -c --argjson r "$rr" --argjson w "$wait" --argjson j "$jobs" --argjson new "$([ "$RERUN_ID" = "$id" ] && echo false || echo true)" \
      '. + [{attempt: ($r.attempt // null), waited_minutes: $w, jobs: $j, conclusion: ($r.conclusion // null)}
            + (if $new then {run_id: $r.id} else {} end)]' <<<"$RUNNER_RERUNS")
    id=$RERUN_ID RUNNER_ID=$RERUN_ID
    view=$rr
    RUNNER_VIEW=$view
    jobs=$(no_runner_jobs "$view") || return 0
  done
  delete_branch
  record "$view" "no runner: GitHub cancelled $(jq -r 'join(", ")' <<<"$jobs") unrun (not acquired by Runner) on $CI_WF for $CI_SHA$(
    if [ -z "$waited" ]; then printf ', with no rerun (no runner waits set)'
    else printf ' and on %s rerun(s), after waiting %s minutes' "$(jq length <<<"$RUNNER_RERUNS")" "$waited"; fi
    [ -z "$why" ] || printf '; %s' "$why"), so CI did not judge it"
  return 19
}

# ------------------------------------------------ no runner took the run (#461)

# run_started run-json: a runner has taken the run (it is past queued,
# waiting, requested or pending). An empty run (none listed) has not.
run_started() {
  [ -n "$1" ] || return 1
  case "$(jq -r '.status // ""' <<<"$1")" in '' | queued | waiting | requested | pending) return 1 ;; esac
}

# run_taken run-json: a runner has taken the run, by the run's status or by
# any of its jobs being past queued (a run held at an environment reads
# "waiting" while its jobs run, #455). A run whose jobs cannot be read counts
# as taken: the gate never cancels on a failed poll. An empty run (none ever
# listed) has not been taken.
run_taken() {
  run_started "$1" && return 0
  [ -n "$1" ] || return 1
  ci started "$(jq -r .id <<<"$1")" 2>/dev/null
}

# cancel_queued run-json: cancel a run no runner took, so none starts it
# after the gate has given up on it.
cancel_queued() {
  [ "$1" = '{}' ] || [ -z "$1" ] || ci cancel "$(jq -r .id <<<"$1")" >/dev/null 2>&1 || true
}

# no_runner why: CI gave no verdict because no runner took the run: the
# no-verdict record and 19. The suite is never run here instead (#461).
no_runner() {
  record '{}' "$1"
  return 19
}

# rate_limited_out why: no verdict because of GitHub's API limit (#460): the
# record's kind says so, and the gate parks on ci like any other no-verdict.
rate_limited_out() {
  RATE_KIND=rate-limited
  no_runner "$1"
}

CI_BASE=
cmd_ci() {
  local drc=0 timeout=30 run="" id="" view="" deadline=0 poll=0 poll_start=0 conclusion="" resume=0 allowed=""
  local reuse_run="" reuse_sha=""
  local window=0 red="" infra="" attempt="" w="" start_minutes="" start_by=0 seen_run=""
  local -a skip=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
      --workflow) [ $# -ge 2 ] || usage; CI_WF=$2; shift 2 ;;
      --branch) [ $# -ge 2 ] || usage; CI_BRANCH=$2; shift 2 ;;
      --sha) [ $# -ge 2 ] || usage; CI_SHA=$2; shift 2 ;;
      --dir) [ $# -ge 2 ] || usage; CI_DIR=$2; shift 2 ;;
      --remote) [ $# -ge 2 ] || usage; CI_REMOTE=$2; shift 2 ;;
      --timeout-minutes) [ $# -ge 2 ] || usage; timeout=$2; shift 2 ;;
      --deadline) [ $# -ge 2 ] || usage; deadline=$2; shift 2 ;;
      --skip-path) [ $# -ge 2 ] || usage; skip+=("$2"); shift 2 ;;
      --base) [ $# -ge 2 ] || usage; CI_BASE=$2; shift 2 ;;
      --resume) resume=1; shift ;;
      --reuse-run) [ $# -ge 2 ] || usage; reuse_run=$2; shift 2 ;;
      --reuse-sha) [ $# -ge 2 ] || usage; reuse_sha=$2; shift 2 ;;
      --runner-waits) [ $# -ge 2 ] || usage; CI_RUNNER_WAITS=$2; shift 2 ;;
      --start-minutes) [ $# -ge 2 ] || usage; start_minutes=$2; shift 2 ;;
      --poll-seconds) [ $# -ge 2 ] || usage; CI_POLL=$2; shift 2 ;;
      --rate-threshold) [ $# -ge 2 ] || usage; CI_RATE_MIN=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      --tests) [ $# -ge 2 ] || usage; CI_TESTS=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$CI_REPO" ] && [ -n "$CI_WF" ] && [ -n "$CI_BRANCH" ] && [ -n "$CI_SHA" ] && [ -n "$CI_DIR" ] || usage
  case "$CI_BRANCH" in ci/*) ;; *) die "the gate branch must be under ci/, not $CI_BRANCH" ;; esac
  case "$timeout" in '' | *[!0-9]*) die "--timeout-minutes must be a whole number" ;; esac
  case "$deadline" in '' | *[!0-9]*) die "--deadline must be an epoch second" ;; esac
  case "$start_minutes" in *[!0-9]*) die "--start-minutes must be a whole number" ;; esac
  for w in $CI_RUNNER_WAITS; do
    case "$w" in *[!0-9]*) die "--runner-waits must be whole numbers of minutes, not \"$CI_RUNNER_WAITS\"" ;; esac
  done
  case "$CI_POLL" in '' | *[!0-9]*) die "--poll-seconds must be a whole number" ;; esac
  case "$CI_RATE_MIN" in '' | *[!0-9]*) die "--rate-threshold must be a whole number" ;; esac
  # The poll interval grows from this start while the run is in progress.
  poll_start=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}
  poll=$poll_start
  allowed="$timeout minutes"
  if [ "$deadline" -gt 0 ]; then allowed="the gate's deadline"; else deadline=$(($(date +%s) + timeout * 60)); fi

  if [ "$resume" -eq 0 ]; then
    if try_reuse "$reuse_run" "$reuse_sha"; then return 0; fi
    if try_skip ${skip[@]+"${skip[@]}"}; then return 0; fi
    if ! ci push-branch "$CI_DIR" "$CI_REMOTE" "$CI_SHA" "$CI_BRANCH" >/dev/null 2>&1; then
      no_runner "could not push $CI_BRANCH to $CI_REMOTE for $CI_SHA"
      return $?
    fi
    # Near the API limit the gate waits for the reset before it dispatches,
    # or parks when the reset is past its deadline (#460).
    if ! rate_guard "$deadline" force; then
      delete_branch
      rate_limited_out "$RATE_WHY; $CI_WF was not dispatched on $CI_BRANCH for $CI_SHA"
      return $?
    fi
    # start returns the run's handle; a resumed gate finds its run instead.
    drc=0
    gate_start "$CI_BRANCH" "$CI_SHA" "$deadline" || drc=$?
    id=$START_ID
    if [ "$drc" -ne 0 ]; then
      delete_branch
      # A dispatch the provider refused for the API limit (exit 75) is no
      # verdict because of the limit, never "no runner started" (#460).
      if [ "$drc" -eq 75 ]; then
        rate_limited_out "rate limited: could not dispatch $CI_WF on $CI_BRANCH for $CI_SHA (GitHub API rate limit exceeded): $START_ERR"
      elif [ "$drc" -eq 76 ]; then
        record "$START_RUN" "start timed out for $CI_WF on $CI_BRANCH for $CI_SHA: $START_ERR; $START_LATE"
        return 19
      else
        no_runner "could not dispatch $CI_WF on $CI_BRANCH for $CI_SHA: $START_ERR"
      fi
      return $?
    fi
  fi
  # The base check's own span: as long as the gate itself was given.
  window=$((deadline - $(date +%s)))
  [ "$window" -ge 60 ] || window=60
  # A run no runner has started by then never will (#386): the gate stops
  # waiting for it and parks (#461). Off without --start-minutes.
  start_by=$(($(date +%s) + ${start_minutes:-0} * 60))
  while :; do
    # Near the API limit, wait for the reset before reading the run; one that
    # cannot be waited out before the deadline ends the wait as no verdict.
    if ! rate_guard "$deadline"; then
      delete_branch
      [ -n "$seen_run" ] || seen_run='{}'
      run_taken "$seen_run" || cancel_queued "$seen_run"
      RATE_KIND=rate-limited
      record "$seen_run" "$RATE_WHY; no conclusion from $CI_WF for $CI_SHA"
      return 19
    fi
    # A run start handed back counts only for exactly this commit, as
    # find-run's does.
    if [ -n "$id" ]; then
      run=$(ci view "$id" 2>/dev/null || true)
      jq -e --arg sha "$CI_SHA" '.sha == $sha' <<<"$run" >/dev/null 2>&1 || run=""
    else run=$(find_run); fi
    # A run listed before and missing now is a failed or short poll, not a
    # run that vanished: keep the last listing (#455).
    if [ -n "$run" ]; then seen_run=$run; else run=$seen_run; fi
    if [ -n "$run" ] && [ "$(jq -r .status <<<"$run")" = completed ]; then break; fi
    if [ -n "$start_minutes" ] && [ "$(date +%s)" -ge "$start_by" ] && ! run_taken "$run"; then
      cancel_queued "$run"
      delete_branch
      no_runner "no runner started $CI_WF for $CI_SHA within $start_minutes minutes"
      return $?
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      delete_branch
      [ -n "$run" ] || run='{}'
      # A run still queued at the deadline is cancelled, so none starts it later.
      run_taken "$run" || cancel_queued "$run"
      record "$run" "no conclusion from $CI_WF for $CI_SHA within $allowed"
      return 19
    fi
    sleep "$poll"
    # The interval grows by half each poll up to four times its start, so a
    # long run costs few API calls (#460).
    [ -n "$NO_BUDGET" ] || poll=$((poll + poll / 2))
    [ "$poll" -le $((poll_start * 4)) ] || poll=$((poll_start * 4))
  done
  id=$(jq -r .id <<<"$run")
  # The jobs, and the head SHA once more, from the run itself.
  view=$(run_view_json "$id") || view=$run
  jq -e --arg sha "$CI_SHA" '.sha == $sha' <<<"$view" >/dev/null 2>&1 || view=$run
  conclusion=$(jq -r '.conclusion // ""' <<<"$view")
  # Only a failed or hung suite is red; any other conclusion means CI never
  # judged the commit, which is not the ticket's fault.
  # A resumed gate whose run has a later attempt was cut off mid base check:
  # that attempt is the rerun, so it is not rerun again.
  attempt=$(jq -r '.attempt // 1' <<<"$view")
  case "$attempt" in '' | *[!0-9]*) attempt=1 ;; esac
  # With no failed-only rerun the rerun was a new run (#541): another run of
  # this commit stands for the later attempt.
  if [ "$resume" -eq 1 ] && [ "$(ci capabilities 2>/dev/null | jq -r .rerun_failed)" = false ]; then
    w=$(ci list-runs 2>/dev/null | jq --arg sha "$CI_SHA" '[.[] | select(.sha == $sha)] | length') || w=""
    case "$w" in '' | *[!0-9]* | 0) ;; *) attempt=$w ;; esac
  fi
  [ "$resume" -eq 1 ] && [ "$attempt" -gt 1 ] && [ -n "$CI_BASE" ] || attempt=""
  # Short of runners (#258): no verdict yet; rerun before judging. A resumed
  # gate whose later attempt is still short goes on rerunning, not checking.
  if [ "$conclusion" != success ]; then
    runner_retry "$id" "$view" "$window" || return $?
    if [ "$RUNNER_RERUNS" != '[]' ]; then
      attempt="" view=$RUNNER_VIEW id=$RUNNER_ID
      conclusion=$(jq -r '.conclusion // ""' <<<"$view")
    fi
  fi
  case "$conclusion" in
    success)
      if [ -z "$attempt" ]; then delete_branch; record "$view" ""; return 0; fi
      red=$(record "$view" "" | jq -c --argjson f "$(failed_tests "$id" 20)" '. + {failing_tests: $f}')
      base_check "$id" "$red" "$window" "$attempt" success ;;
    failure | timed_out)
      red=$(record "$view" "" | jq -c --argjson f "$(failed_tests "$id" 20)" '. + {failing_tests: $f}')
      # No test failed and every failed step is infrastructure (#420): CI
      # broke, not the code or the base. No base check, no attempt used.
      if [ "$conclusion" = failure ] && [ "$(jq -r '.failing_tests.total // 0' <<<"$red")" = 0 ]; then
        infra=$(infra_failure "$view") || infra=""
        if [ -n "$infra" ] && [ "$(jq -r .infrastructure <<<"$infra")" = true ]; then
          delete_branch
          jq -c --argjson i "$infra" '. + {kind: "infrastructure", failed_steps: $i.failed_steps,
              why: ("infrastructure failure, no test failed: " + ($i.failed_steps | map("\(.job): \(.step // "the job") (\(.error // "no error message"))") | join("; ")))}' <<<"$red"
          return 19
        fi
      fi
      if [ -z "$CI_BASE" ]; then
        delete_branch
        printf '%s\n' "$red"
        return 7
      fi
      if [ -n "$attempt" ]; then base_check "$id" "$red" "$window" "$attempt" "$conclusion"
      else base_check "$id" "$red" "$window"; fi ;;
    *)
      delete_branch
      record "$view" "$CI_WF concluded ${conclusion:-nothing} for $CI_SHA, so CI did not judge it"
      return 19 ;;
  esac
}

# infra_failure view: a red run whose failed steps are infrastructure, not
# tests (#420). Prints {infrastructure, failed_steps: [{job, step, error}]}:
# every step of a failed job that failed (a failed job with no failed step,
# a runner lost mid-step, names the step it was on), with the
# error its check run's annotations give (the first failure-level one, else
# the first). infrastructure is true when there is a failed job and each
# failed step is one no test runs in: GitHub's own set up and complete
# steps, checkout, cache, setup-* actions, artifact upload and download (by
# the step's first word, so a test step that only mentions one is a test). A
# job that failed with no failed step but a step cancelled or never finished
# is infrastructure only when its annotation names the runner (lost,
# shutdown); one with no step to show is not, so a run read without its steps
# is judged as before. Never fails the
# gate: annotations it cannot read leave the error null.
# A network drop or a lost runner: the run may pass when run again (#458).
infra_failure() { ci infra-failure <<<"$1"; }

# cmd_infra_failure: merge-gate.sh infra-failure --repo O/N --run-id ID
cmd_infra_failure() {
  local id=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
      --run-id) [ $# -ge 2 ] || usage; id=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$CI_REPO" ] && [ -n "$id" ] || usage
  local view=""
  view=$(ci view "$id") || die "could not read run $id's jobs (gh run view)"
  infra_failure "$view"
}

# failed_step_summary run-id: {failed_steps: [{job, step, error}], flaky} for
# a red run whose log names no test, so its park can say which step failed
# and whether a network or runner error caused it (#458). Flaky also when
# the failed jobs' log shows a network error. {} when the run cannot be read.
failed_step_summary() { ci step-summary "$1" 2>/dev/null || echo '{}'; }

# base_runner_retry base-run window: a base run that concluded with only
# runner-less jobs (#261, no_runner_jobs) is rerun once, its cancelled jobs
# only, after the first of CI_RUNNER_WAITS minutes, and waited on up to
# `window` seconds. Sets BASE_RUNNER: "" the run is judged as it stands (no
# runner shortage); rerun, with BASE_RUNNER_VIEW the rerun's run, to judge
# it; unjudged, runners were still missing (or the rerun gave nothing in
# time), so the base is no verdict.
BASE_RUNNER= BASE_RUNNER_VIEW=
base_runner_retry() {
  local brun="$1" window="$2" bbranch="$3" bid="" view="" rr="" att=1 end=0 wait="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}
  BASE_RUNNER= BASE_RUNNER_VIEW=
  bid=$(jq -r '.id // empty' <<<"$brun")
  [ -n "$bid" ] || return 0
  view=$(run_view_json "$bid") || return 0
  jq -e '(.conclusion // "") | IN("failure", "timed_out", "cancelled")' <<<"$view" >/dev/null 2>&1 || return 0
  no_runner_jobs "$view" >/dev/null || return 0
  BASE_RUNNER=unjudged
  for wait in $CI_RUNNER_WAITS; do sleep $((wait * 60)); break; done
  att=$(jq -r '.attempt // 1' <<<"$view")
  case "$att" in '' | *[!0-9]*) att=1 ;; esac
  rerun_work "$bid" "$bbranch" "$att" || return 0
  end=$(($(date +%s) + window))
  while :; do
    rr=$(run_view_json "$RERUN_ID") || rr=""
    if [ -n "$rr" ] && rerun_done "$rr" "$RERUN_AFTER" "$CI_BASE"; then break; fi
    if [ "$(date +%s)" -ge "$end" ]; then return 0; fi
    sleep "$poll"
  done
  no_runner_jobs "$rr" >/dev/null && return 0
  BASE_RUNNER=rerun BASE_RUNNER_VIEW=$(jq -c . <<<"$rr")
}

# base_check run-id red-record window [rerun-attempt rerun-conclusion]: a
# red run, checked before it counts (#195). At once: its failed jobs rerun
# on the merge commit, and the gate workflow on the base. Waits up to
# `window` seconds (a green rerun decides at once; a base run still going
# then is left to finish), deletes both branches, and prints the record
# with base_check (above). Returns 0 flaky, 7 otherwise. A resumed gate
# passes the rerun it already has: no second rerun, and no base run when it
# passed.
base_check() {
  local id="$1" red="$2" window="$3" att0="" end=0 rr="" brun="" bid="" btests='null' bbranch="$CI_BRANCH-base"
  local bsteps='{}' rdone=0 bdone=0 rconc="" bconc="" verdict="" out="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL} bunjudged="" rid="$1" newid="" rwhy=""
  # done: 0 waiting, 1 nothing to wait on (it never started), 2 concluded.
  if [ -n "${4:-}" ]; then
    att0=$(($4 - 1)) rdone=2 rconc=$5
    [ "$rconc" != success ] || bdone=1
  else
    att0=$(ci view "$id" 2>/dev/null | jq -r '.attempt // empty') || att0=1
    case "$att0" in '' | *[!0-9]*) att0=1 ;; esac
    if rerun_work "$id" "$CI_BRANCH" "$att0"; then
      rid=$RERUN_ID att0=$RERUN_AFTER
      [ "$rid" = "$id" ] || newid=$rid
    else
      rdone=1
      [ -z "$START_LATE" ] || rwhy=$RERUN_WHY
    fi
  fi
  if [ "$bdone" -ne 0 ]; then :
  elif ! ci push-branch "$CI_DIR" "$CI_REMOTE" "$CI_BASE" "$bbranch" >/dev/null 2>&1; then bdone=1
  elif ! gate_start_full "$bbranch" "$CI_BASE" 0 || [ -z "$START_ID" ]; then
    bdone=1 bunjudged="its run did not start: $START_ERR${START_LATE:+; $START_LATE}"
  else bid=$START_ID
  fi
  end=$(($(date +%s) + window))
  while :; do
    if [ "$rdone" -eq 0 ]; then
      rr=$(run_view_json "$rid") || rr=""
      if [ -n "$rr" ] && rerun_done "$rr" "$att0" "$CI_SHA"; then
        rdone=2 rconc=$(jq -r '.conclusion // ""' <<<"$rr")
      fi
    fi
    if [ "$bdone" -eq 0 ]; then
      brun=$(ci view "$bid" 2>/dev/null || true)
      jq -e --arg sha "$CI_BASE" '.sha == $sha' <<<"$brun" >/dev/null 2>&1 || brun=""
      if [ -n "$brun" ] && [ "$(jq -r .status <<<"$brun")" = completed ]; then
        bdone=2 bconc=$(jq -r '.conclusion // ""' <<<"$brun")
      fi
    fi
    [ "$rconc" != success ] || break
    if [ "$rdone" -ne 0 ] && [ "$bdone" -ne 0 ]; then break; fi
    [ "$(date +%s)" -lt "$end" ] || break
    sleep "$poll"
  done
  # A base run that lost jobs to a runner shortage (#261) is no verdict on
  # the base: rerun those jobs once, and if runners are still missing it is
  # unjudged, never red.
  # (Not when the merge commit's rerun passed: flaky no matter the base.)
  if [ "$bdone" -eq 2 ] && [ "$rconc" != success ]; then
    base_runner_retry "$brun" "$window" "$bbranch"
    case "$BASE_RUNNER" in
      rerun) brun=$BASE_RUNNER_VIEW bconc=$(jq -r '.conclusion // ""' <<<"$brun") ;;
      unjudged) bconc="" bunjudged="no runner: its jobs were not acquired by Runner, even on a rerun" ;;
    esac
  fi
  delete_branch
  delete_branch "$bbranch"
  [ -n "$brun" ] || brun='{}'
  case "$bconc" in
    failure | timed_out)
      btests=$(failed_tests "$(jq -r .id <<<"$brun")" 50)
      # A test named in the log is a real failure, never marked flaky (#458).
      bsteps=$(failed_step_summary "$(jq -r .id <<<"$brun")" | jq -c --argjson bt "$btests" 'if ($bt.total // 0) > 0 then .flaky = false else . end') ;;
  esac
  # The same test: the same job and name (its line may move with the change).
  out=$(jq -c --arg rc "$rconc" --arg bc "$bconc" --argjson ra "$((att0 + 1))" --argjson rr "${rr:-null}" \
      --argjson b "$brun" --argjson bt "$btests" --argjson bs "$bsteps" --arg bu "$bunjudged" --arg rw "$rwhy" --arg rerunid "$newid" --arg bsha "$CI_BASE" --arg bb "$bbranch" '
    (.failing_tests.tests // []) as $mine | ($bt.tests // []) as $theirs
    | ($bc == "failure" or $bc == "timed_out") as $bred
    | [$mine[] | . as $x | select(any($theirs[]; .job == $x.job and .name == $x.name) | not)] as $new
    | (if $rc == "success" then "flaky"
       elif $bred and ($mine == [] or $theirs == []) then "unchecked"
       elif $bred and $new == [] then "base-red"
       elif $bred or $bc == "success" then "new"
       else "unchecked" end) as $v
    | . + {base_check: {verdict: $v,
            rerun: ({attempt: (if $rc == "" then null else $ra end), conclusion: (if $rc == "" then null else $rc end)}
              + (if $rerunid == "" then {} else {run_id: ($rerunid | tonumber? // $rerunid)} end)
              + (if $rw == "" then {} else {why: $rw} end)),
            base: ({sha: $bsha, branch: $bb, run_id: ($b.id // null), url: ($b.url // null),
                   conclusion: (if $bc == "" then null else $bc end), failing_tests: $bt}
                   + $bs
                   + (if $bu == "" then {} else {unjudged: $bu} end))}}
    | if $v == "flaky" then .conclusion = "success" | .jobs = (if $rr == null then .jobs else [($rr.jobs // [])[] | {name, conclusion}] end)
      elif $v == "new" and $bred and $theirs != [] then
        .failing_tests = {tests: $new, total: ($new | length), truncated: false, also_on_base: (($mine | length) - ($new | length))}
      else . end' <<<"$red")
  printf '%s\n' "$out"
  verdict=$(jq -r .base_check.verdict <<<"$out")
  [ "$verdict" = flaky ] || return 7
}

cmd_find() {
  local run=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
      --workflow) [ $# -ge 2 ] || usage; CI_WF=$2; shift 2 ;;
      --branch) [ $# -ge 2 ] || usage; CI_BRANCH=$2; shift 2 ;;
      --sha) [ $# -ge 2 ] || usage; CI_SHA=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$CI_REPO" ] && [ -n "$CI_WF" ] && [ -n "$CI_BRANCH" ] && [ -n "$CI_SHA" ] || usage
  run=$(find_run)
  [ -n "$run" ] || return 1
  printf '%s\n' "$run"
}

# ------------------------------------------------------------ failed tests

# The parser for gh run view --log-failed: each line "<job>\t<step>\t<ts>
# <text>". Prints one "<job>\t<where>\t<name>\t<message>" line per failing
# test, in the log's order, each once; where and message may be empty.
FAILED_TESTS_AWK='
function trim(x) { sub(/^[ \t]+/, "", x); sub(/[ \t]+$/, "", x); return x }
function cut(x, n) { return length(x) > n ? substr(x, 1, n - 3) "..." : x }
function add(w, nm,   k) {
  k = job SUBSEP w SUBSEP nm
  if (k in seen) { cur = 0; return }
  seen[k] = 1; n++; J[n] = job; W[n] = w; N[n] = nm; M[n] = ""; cur = n; kind = ""
}
function noline(w) { sub(/:[0-9]+$/, "", w); return w }
{
  line = $0; job = ""
  if ((i = index(line, "\t")) > 0) {
    job = substr(line, 1, i - 1); line = substr(line, i + 1)
    if ((i = index(line, "\t")) > 0) line = substr(line, i + 1)
  }
  sub(/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z ?/, "", line)
  t = trim(line)
  if (cur && J[cur] != job) cur = 0
  # Playwright: "  1) [project] › file:line:col › title ───"
  # In a check-run annotation (-v ann=1) the same line has no number: "[project] › file:line:col › title".
  isann = (ann == 1 && t ~ /^\[[^]]+\] › /)
  if (t ~ /^[0-9]+\) / || isann) {
    r = isann ? t : substr(t, index(t, ") ") + 2)
    if (substr(r, 1, 1) == "[" && (i = index(r, "] ")) > 0) r = substr(r, i + 2)
    if (index(r, "› ") == 1) r = substr(r, length("› ") + 1)
    if ((i = index(r, " › ")) > 0) {
      w = substr(r, 1, i - 1); nm = substr(r, i + length(" › "))
      if (w ~ /:[0-9]+:[0-9]+$/) w = noline(w)
      if (w ~ /:[0-9]+$/) {
        while (match(nm, /(─| )$/)) nm = substr(nm, 1, RSTART - 1)
        add(w, trim(nm)); kind = "pw"; next
      }
    }
  }
  # This plugin'"'"'s tests/run.sh: "FAIL <file>: <test>", its output indented below.
  if (t ~ /^FAIL [^ ]/ && line ~ /^FAIL /) { add("", substr(t, 6)); kind = "first"; next }
  # Its FLAKY and QUARANTINED lines (#198) never fail a run: nor does their output.
  if (line ~ /^(FLAKY|QUARANTINED) [^ ]/) { cur = 0; next }
  # pytest: "FAILED path::test - message"
  if (t ~ /^FAILED [^ ]+::/) {
    r = substr(t, 8); w = r; nm = r; m = ""
    if ((i = index(r, " - ")) > 0) { m = substr(r, i + 3); w = substr(r, 1, i - 1) }
    nm = w; sub(/::.*/, "", w); sub(/^[^:]*::/, "", nm)
    add(w, nm); if (cur) M[cur] = m; cur = 0; next
  }
  # Go: "--- FAIL: TestName (0.00s)", then "    file.go:12: message"
  if (t ~ /^--- FAIL: /) { nm = substr(t, 11); sub(/ \(.*$/, "", nm); add("", nm); kind = "go"; next }
  # TAP: "not ok 3 - name"
  if (t ~ /^not ok [0-9]+/) { nm = t; sub(/^not ok [0-9]+( - )?/, "", nm); add("", nm); kind = "first"; next }
  if (!cur || M[cur] != "" || t == "") next
  if (kind == "pw" && t ~ /^[A-Za-z]*Error[:]/) M[cur] = t
  else if (kind == "first" && line ~ /^[ \t]/ && t != "---") M[cur] = t
  else if (kind == "go" && t ~ /^[^ ]+\.go:[0-9]+: /) {
    i = index(t, ": "); W[cur] = substr(t, 1, i - 1); M[cur] = substr(t, i + 2)
  }
}
END { for (i = 1; i <= n; i++) printf "%s\t%s\t%s\t%s\n", J[i], W[i], cut(N[i], 200), cut(M[i], 300) }'

# failed_tests run-id max: the failing tests of a red run, as JSON (above).
failed_tests() {
  local id="$1" max="$2" log="" esc="" parsed="" ann="" excerpt='[]' try=0
  esc=$(printf '\033')
  # GitHub can be slow to serve a run's log just after it concludes.
  while [ "$try" -lt 3 ]; do
    try=$((try + 1))
    log=$(run_failed_log "$id") || log=""
    [ -z "$log" ] || break
    [ "$try" -ge 3 ] || sleep "${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}"
  done
  if [ -n "$log" ]; then
    # In the C locale: a log cut mid-character never stops BSD sed or awk.
    log=$(printf '%s\n' "$log" | LC_ALL=C sed "s/${esc}\[[0-9;]*[A-Za-z]//g")
    parsed=$(printf '%s\n' "$log" | LC_ALL=C awk "$FAILED_TESTS_AWK")
  fi
  # A log that names no test: the failed jobs' annotations may (#457).
  if [ -z "$parsed" ]; then
    ann=$(run_failed_annotations "$id") || ann=""
    [ -z "$ann" ] || parsed=$(printf '%s\n' "$ann" | LC_ALL=C awk -v ann=1 "$FAILED_TESTS_AWK")
  fi
  if [ -z "$log" ] && [ -z "$parsed" ]; then
    jq -nc --arg id "$id" '{tests: [], total: 0, truncated: false, why: "could not read the failed jobs'"'"' log of run \($id) (its jobs and their logs, through the REST API)"}'
    return 0
  fi
  if [ -z "$parsed" ]; then
    excerpt=$(printf '%s\n' "$log" | LC_ALL=C awk -F '\t' '{
        l = $0; j = ""
        if (NF >= 3) { j = $1; l = $3; for (i = 4; i <= NF; i++) l = l " " $i }
        sub(/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z ?/, "", l)
        if (l ~ /[Ee][Rr][Rr][Oo][Rr]|[Ff][Aa][Ii][Ll]|[Aa]ssert/) print (j == "" ? "" : j ": ") substr(l, 1, 300)
      }' | tail -n 15 | jq -Rsc 'split("\n") | map(select(. != ""))')
  fi
  jq -Rsc --argjson max "$max" --argjson ex "$excerpt" '
    [split("\n")[] | select(. != "") | split("\t")
     | {job: .[0], name: .[2], where: (if .[1] == "" then null else .[1] end),
        message: (if (.[3] // "") == "" then null else .[3] end)}] as $all
    | {tests: $all[:$max], total: ($all | length), truncated: (($all | length) > $max)}
      + (if $all == [] then {excerpt: $ex} else {} end)' <<<"$parsed"
}

cmd_failed_tests() {
  local id="" max=20
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
      --run-id) [ $# -ge 2 ] || usage; id=$2; shift 2 ;;
      --max) [ $# -ge 2 ] || usage; max=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$CI_REPO" ] && [ -n "$id" ] || usage
  case "$max" in '' | *[!0-9]*) die "--max must be a whole number" ;; esac
  failed_tests "$id" "$max"
}

# -------------------------------------------------------------------- local

cmd_local() {
  local dir="" command="" log="" passed=true rc=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) [ $# -ge 2 ] || usage; dir=$2; shift 2 ;;
      --command) [ $# -ge 2 ] || usage; command=$2; shift 2 ;;
      --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$dir" ] && [ -n "$command" ] && [ -n "$log" ] || usage
  priority_init || exit 1
  # A check this machine lacks a capability for is left out and named (#575).
  local runnable="" run="" left='[]'
  if runnable=$("$(cd "$(dirname "$0")" && pwd)/checks.sh" runnable --dir "$dir" --command "$command" 2>"$log"); then
    run=$(jq -r .command <<<"$runnable")
    left=$(jq -c .left_out <<<"$runnable")
    jq -r '.[] | "left out \(.command) (needs: \(.needs | join(", ")); this machine lacks \(.missing | join(", ")))"' <<<"$left" >"$log"
    if [ -z "$run" ]; then
      echo "nothing run: no check in the suite can run on this machine" >>"$log"
    else
      (cd "$dir" && priority_run sh -c "$run") >>"$log" 2>&1 || { passed=false rc=7; }
    fi
  else
    passed=false rc=7
  fi
  jq -nc --arg c "$command" --argjson p "$passed" --argjson l "$left" \
    '{mode: "local", command: $c, passed: $p} + (if $l == [] then {} else {left_out: $l} end)'
  return "$rc"
}

# -------------------------------------------------------- start (detached)

START_RESULT="" START_PID_FILE="" START_LOG=""
start_args() { # parses --result --pid-file --log up to --; sets START_SHIFT
  START_SHIFT=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --result) [ $# -ge 2 ] || usage; START_RESULT=$2; shift 2; START_SHIFT=$((START_SHIFT + 2)) ;;
      --pid-file) [ $# -ge 2 ] || usage; START_PID_FILE=$2; shift 2; START_SHIFT=$((START_SHIFT + 2)) ;;
      --log) [ $# -ge 2 ] || usage; START_LOG=$2; shift 2; START_SHIFT=$((START_SHIFT + 2)) ;;
      --) START_SHIFT=$((START_SHIFT + 1)); break ;;
      *) usage ;;
    esac
  done
  [ -n "$START_RESULT" ] && [ -n "$START_PID_FILE" ] && [ -n "$START_LOG" ] || usage
}

cmd_start() {
  start_args "$@"
  shift "$START_SHIFT"
  case "${1:-}" in local | ci) ;; *) usage ;; esac
  # A bad local_suite_priority stops a local gate here, before it starts.
  [ "$1" != local ] || priority_setting >/dev/null || exit 1
  [ ! -e "$START_RESULT" ] || die "$START_RESULT already holds a gate's outcome"
  rm -f "$START_PID_FILE"
  mkdir -p "$(dirname "$START_RESULT")" "$(dirname "$START_PID_FILE")" "$(dirname "$START_LOG")"
  detach_start "$START_PID_FILE" "$START_LOG" "$0" run --result "$START_RESULT" \
    --pid-file "$START_PID_FILE" --log "$START_LOG" -- "$@" \
    || die "the gate runner did not start; see $START_LOG"
}

# The detached runner: the gate in the foreground, then its outcome, written
# atomically (a dotfile first, which wait-any.sh skips). Stopped by a signal,
# it writes nothing: the gate did not finish.
cmd_run() {
  local out="" rc=0 tmp=""
  start_args "$@"
  shift "$START_SHIFT"
  detach_write_pid "$START_PID_FILE"
  trap 'exit 143' TERM INT HUP
  out=$("$0" "$@") || rc=$?
  jq -e 'type == "object"' <<<"$out" >/dev/null 2>&1 || out=null
  tmp="$(dirname "$START_RESULT")/.$(basename "$START_RESULT").tmp"
  jq -nc --argjson c "$rc" --argjson r "$out" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{exit_code: $c, record: $r, finished_at: $at}' >"$tmp"
  mv "$tmp" "$START_RESULT"
}

# -------------------------------------------------------------------- sweep

cmd_sweep() {
  local prefix="" dir="" b=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --prefix) [ $# -ge 2 ] || usage; prefix=$2; shift 2 ;;
      --dir) [ $# -ge 2 ] || usage; dir=$2; shift 2 ;;
      --remote) [ $# -ge 2 ] || usage; CI_REMOTE=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$prefix" in ci/?*) ;; *) die "--prefix must start ci/ and name more than ci/ itself" ;; esac
  [ -n "$dir" ] || dir=$PWD
  git -C "$dir" remote get-url "$CI_REMOTE" >/dev/null 2>&1 || return 0
  # The provider is the swept checkout's, whatever directory the call came from.
  cd "$dir" || die "could not enter $dir"
  dir=$PWD
  for b in $(git -C "$dir" ls-remote --heads "$CI_REMOTE" "$prefix*" 2>/dev/null | awk '{ sub("^refs/heads/", "", $2); print $2 }'); do
    case "$b" in "$prefix"*) ;; *) continue ;; esac
    if ci delete-branch "$dir" "$CI_REMOTE" "$b" >/dev/null 2>&1; then echo "deleted $b"; fi
  done
}

# ------------------------------------------------------------------ minutes

cmd_minutes() {
  local repo="" wf="" limit=10 runs=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
      --workflow) [ $# -ge 2 ] || usage; wf=$2; shift 2 ;;
      --limit) [ $# -ge 2 ] || usage; limit=$2; shift 2 ;;
      --provider) [ $# -ge 2 ] || usage; CI_PROVIDER=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$repo" ] && [ -n "$wf" ] || usage
  runs=$(CI_REPO=$repo CI_WF=$wf ci list-runs --limit "$limit") \
    || die "could not list the runs of $wf on $repo"
  jq -c '
    def secs: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    [.[] | select(.status == "completed" and .created_at and .updated_at)
         | (.updated_at | secs) - (.created_at | secs)] as $d
    | {runs: ($d | length),
       minutes: (if ($d | length) == 0 then null else (($d | add) / ($d | length) / 60 * 10 | ceil) / 10 end),
       slowest: (if ($d | length) == 0 then null else (($d | max) / 60 * 10 | ceil) / 10 end)}' <<<"$runs"
}

# ----------------------------------------------------------- workflow-check

cmd_workflow_check() {
  local f="${1:-}" why=""
  [ -n "$f" ] || usage
  # Outside any checkout there is no project to name a provider.
  git rev-parse --git-dir >/dev/null 2>&1 || CI_PROVIDER=github-actions
  why=$(ci manual-start-check "$f") && return 0
  [ -z "$why" ] || echo "merge-gate.sh: $why" >&2
  return 1
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  mode) [ $# -eq 0 ] || usage; cmd_mode ;;
  show) [ $# -eq 0 ] || usage; cmd_show ;;
  batch) [ $# -eq 0 ] || usage; cmd_batch ;;
  ci) cmd_ci "$@" ;;
  find) cmd_find "$@" ;;
  failed-tests) cmd_failed_tests "$@" ;;
  infra-failure) cmd_infra_failure "$@" ;;
  local) cmd_local "$@" ;;
  start) cmd_start "$@" ;;
  run) cmd_run "$@" ;;
  sweep) cmd_sweep "$@" ;;
  minutes) cmd_minutes "$@" ;;
  workflow-check) [ $# -eq 1 ] || usage; cmd_workflow_check "$1" ;;
  *) usage ;;
esac
