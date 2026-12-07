#!/usr/bin/env bash
# The merge gate's two modes (#139): where the full suite runs after a merge.
# The project may choose (#343): merge_gate: local | ci in its
# .artisan-agent/config.yml, read first; left out, the machine chooses:
# host.json in the individual home holds merge_gate: auto | local | ci
# (machine-setup.sh merge-gate writes it); auto,
# the default, is local on macOS and ci on Linux. local runs the plan's suite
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
#       command, passed}. Exit 0 green, 7 red, 1 a bad local_suite_priority
#       (start refuses a local gate with one before it starts).
#   merge-gate.sh find --repo O/N --workflow FILE --branch B --sha SHA
#       the gate workflow's dispatched run on B for SHA, as JSON (any status);
#       exit 1 when there is none, so a gate cut off before its dispatch has
#       no CI run to wait on.
#   merge-gate.sh ci --repo O/N --workflow FILE --branch B --sha SHA --dir D
#                    [--timeout-minutes M | --deadline EPOCH] [--resume] [--remote R]
#                    [--skip-path PATTERN]... [--base SHA] [--reuse-run ID --reuse-sha W]
#                    [--runner-waits "M..."] [--start-minutes S]
#                    [--poll-seconds P] [--rate-threshold N]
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
#       jobs on the same run (gh run rerun --failed), waits up to a fresh M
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
# host.json's declared capabilities. ci is no machine's, and an OS name is
# only ever detected, so both are dropped from what is declared.
capabilities_json() {
  local declared='[]'
  if [ -f "$HOST_FILE" ]; then
    declared=$(jq -ce '.capabilities // [] | if type == "array" and all(type == "string") then . else false end' "$HOST_FILE" 2>/dev/null) \
      || die "capabilities must be a list of names ($HOST_FILE)"
  fi
  jq -nc --arg os "$1" --argjson d "$declared" '[$os] + ($d - ["ci", "macos", "linux", "windows"])'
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

# project_gate: the project's own merge_gate (#343), in PROJECT_GATE and
# PROJECT_GATE_FILE; fails when this directory is in no git checkout, the
# project has no config file or leaves merge_gate out or empty. The file is
# <main checkout>/.artisan-agent/config.yml, as config.sh reads it; one that
# can't be read ends the script, as a bad setting does.
PROJECT_GATE= PROJECT_GATE_FILE=
project_gate() {
  local common="" file="" v=""
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  file="$(dirname "$common")/.artisan-agent/config.yml"
  [ -f "$file" ] || return 1
  v=$("$(cd "$(dirname "$0")" && pwd)/config.sh" show --file "$file") || exit 1
  v=$(jq -r '.merge_gate // empty' <<<"$v")
  [ -n "$v" ] || return 1
  PROJECT_GATE=$v PROJECT_GATE_FILE=$file
}

# mode_choose: how the mode was chosen, in MODE (and MODE_SETTING,
# MODE_SOURCE, MODE_OS); dies on a bad setting.
MODE= MODE_SETTING= MODE_SOURCE= MODE_OS=
mode_choose() {
  local setting="" source="" os="" mode=""
  if [ -n "${ARTISAN_MERGE_GATE:-}" ]; then
    setting=$ARTISAN_MERGE_GATE source=ARTISAN_MERGE_GATE
  elif project_gate; then
    setting=$PROJECT_GATE source=$PROJECT_GATE_FILE
  elif [ -f "$HOST_FILE" ] && setting=$(jq -er '.merge_gate // empty' "$HOST_FILE" 2>/dev/null); then
    source=$HOST_FILE
  else
    setting=auto source=default
  fi
  os=$(host_os)
  case "$setting" in
    local | ci) mode=$setting ;;
    auto) if [ "$os" = macos ]; then mode=local; else mode=ci; fi ;;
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
# The poll interval's start, in seconds (#460; ci_gate.poll_seconds), and the
# remaining API calls below which the gate waits for the reset
# (ci_gate.rate_limit_threshold). RATE_LIMITED holds each wait, for the record;
# RATE_KIND is "rate-limited" once a rate limit decided the gate's outcome.
CI_POLL=60 CI_RATE_MIN=300 RATE_LIMITED='[]' RATE_KIND= RATE_LAST=0
record() { # run-json why
  jq -nc --argjson r "$1" --arg why "$2" --arg wf "$CI_WF" --arg b "$CI_BRANCH" --arg sha "$CI_SHA" \
    --argjson rr "$RUNNER_RERUNS" --argjson rl "$RATE_LIMITED" --arg kind "$RATE_KIND" '
    {mode: "ci", tier: "ci", workflow: $wf, branch: $b, sha: $sha,
     run_id: ($r.databaseId // null), url: ($r.url // null), conclusion: ($r.conclusion // null),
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
  local deadline="$1" force="${2:-}" now="" out="" rem="" reset="" wait=""
  now=$(date +%s)
  [ -n "$force" ] || [ $((now - RATE_LAST)) -ge "${ARTISAN_CI_RATE_CHECK_SECONDS:-60}" ] || return 0
  while :; do
    now=$(date +%s)
    RATE_LAST=$now
    out=$(gh api rate_limit 2>/dev/null | jq -r '.resources.core | "\(.remaining) \(.reset)"' 2>/dev/null) || out=""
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
  git -C "$CI_DIR" push -q "$CI_REMOTE" --delete "$b" >/dev/null 2>&1 \
    || echo "merge-gate.sh: could not delete $b on $CI_REMOTE; the next gate's sweep will" >&2
}

# run_attempt run-id: the run's attempt, from the REST API. `gh run view
# --json attempt` is not a field before gh 2.47, so on the home PC's gh 2.46
# it failed and the gate waited out its deadline on every red run (#437).
run_attempt() {
  local a=""
  a=$(gh api "repos/$CI_REPO/actions/runs/$1" --jq '.run_attempt' 2>/dev/null) || return 1
  case "$a" in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$a"
}

# run_view_json run-id fields: gh run view --json for the fields (never
# `attempt`), as one line of JSON with `attempt` added from the REST API.
run_view_json() {
  local v="" a=""
  v=$(gh run view "$1" -R "$CI_REPO" --json "$2" 2>/dev/null) || return 1
  a=$(run_attempt "$1") || return 1
  jq -c --argjson a "$a" '. + {attempt: $a}' <<<"$v"
}

# run_failed_log run-id: the failed jobs' log, as gh run view --log-failed
# prints it ("<job>\t<step>\t<ts> <text>", the step left empty), read through
# the REST API, which every gh version has. A job's log is its raw lines.
run_failed_log() {
  local id="$1" jobs="" jid="" name="" raw=""
  jobs=$(gh api "repos/$CI_REPO/actions/runs/$id/jobs" --paginate --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out") | "\(.id)\t\(.name)"' 2>/dev/null) || return 1
  while IFS=$'\t' read -r jid name; do
    [ -n "$jid" ] || continue
    raw=$(gh api "repos/$CI_REPO/actions/jobs/$jid/logs" 2>/dev/null) || continue
    printf '%s\n' "$raw" | tr -d '\r' | LC_ALL=C sed $'1s/^\xef\xbb\xbf//' | LC_ALL=C awk -v j="$name" '{ printf "%s\t\t%s\n", j, $0 }'
  done <<<"$jobs"
}

# run_failed_annotations run-id: the failed jobs' check-run annotations, one
# "<job>\t\t<line>" per line of each annotation's message. A project whose
# reporter step ignores Playwright's exit code (|| true) prints its summary
# only there (#457). Annotations it cannot read give no lines.
run_failed_annotations() {
  local id="$1" jobs="" jid="" name="" ann=""
  jobs=$(gh api "repos/$CI_REPO/actions/runs/$id/jobs" --paginate --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out") | "\(.id)\t\(.name)"' 2>/dev/null) || return 0
  while IFS=$'\t' read -r jid name; do
    [ -n "$jid" ] || continue
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" --paginate --jq '.[].message // empty' 2>/dev/null) || continue
    printf '%s\n' "$ann" | tr -d '\r' | LC_ALL=C awk -v j="$name" '{ printf "%s\t\t%s\n", j, $0 }'
  done <<<"$jobs"
}

# The dispatched run for exactly this commit: the newest workflow_dispatch run
# on the branch whose head SHA is ours. Empty while none is listed yet.
find_run() { find_run_on "$CI_BRANCH" "$CI_SHA"; }
find_run_on() { # branch sha
  gh run list -R "$CI_REPO" --workflow "$CI_WF" --branch "$1" --event workflow_dispatch \
    --limit 20 --json databaseId,headSha,status,conclusion,url 2>/dev/null \
    | jq -c --arg sha "$2" '[.[] | select(.headSha == $sha)] | first // empty' 2>/dev/null || true
}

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
  runs=$(gh run list -R "$CI_REPO" --workflow "$CI_WF" --limit 50 \
    --json databaseId,headSha,status,conclusion,url 2>/dev/null) || return 0
  for sha in $(jq -r '.[] | select(.conclusion == "success") | .headSha' <<<"$runs" 2>/dev/null); do
    if git -C "$CI_DIR" merge-base --is-ancestor "$sha" "$CI_SHA" 2>/dev/null; then
      jq -c --arg sha "$sha" '[.[] | select(.conclusion == "success" and .headSha == $sha)] | first' <<<"$runs"
      return 0
    fi
  done
}

# dispatch_defaults: the workflow file on stdin's workflow_dispatch inputs,
# one "name=default" line each (default empty when it gives none). Reads the
# block YAML a workflow file uses: an input is a key one level under inputs:,
# its default the default: key under it, quotes taken off.
dispatch_defaults() {
  awk -v q="'" '
    function flush() { if (have) print name "=" def; have = 0 }
    function unquote(v) {
      sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      if (length(v) >= 2 && ((substr(v, 1, 1) == "\"" && substr(v, length(v)) == "\"") || (substr(v, 1, 1) == q && substr(v, length(v)) == q)))
        v = substr(v, 2, length(v) - 2)
      return v
    }
    /^[ \t]*(#.*)?$/ { next }
    {
      match($0, /^ */); i = RLENGTH; l = substr($0, i + 1); sub(/[ \t]+#.*$/, "", l)
      if (st >= 2 && i <= ii) { flush(); st = 1 }
      if (st >= 1 && i <= wd) st = 0
      if (st == 0) { if (l ~ /^workflow_dispatch:[ \t]*$/) { st = 1; wd = i }; next }
      if (st == 1) { if (l ~ /^inputs:[ \t]*$/) { st = 2; ii = i; ki = -1 }; next }
      if (ki < 0 || i <= ki) {
        if (l ~ /^[A-Za-z_][A-Za-z0-9_-]*:[ \t]*$/) { flush(); ki = i; name = l; sub(/:.*/, "", name); def = ""; have = 1 }
        next
      }
      if (l ~ /^default:/) { def = l; sub(/^default:/, "", def); def = unquote(def) }
    }
    END { flush() }'
}

# reusable_run run-id sha: the run's JSON when the merge gate may count it as
# its own (#194, #212); otherwise why not, and 1. GitHub doesn't show a run's
# inputs, so the gate workflow's run name carries them as key=value: the run
# must be a dispatch of the gate workflow, green for exactly sha, sha's tree
# the candidate's, and its name must show at least one input and every input
# it shows at the default the workflow file declares, as the gate's own
# dispatch (no inputs) runs.
reusable_run() {
  local id="$1" w="$2" t="" run="" title="" wf_file="" src="" defaults="" tokens="" tok="" key="" val="" def=""
  t=$(git -C "$CI_DIR" rev-parse -q --verify "$w^{tree}" 2>/dev/null) || { echo "${w:0:12} is not in $CI_DIR"; return 1; }
  [ "$t" = "$(git -C "$CI_DIR" rev-parse "$CI_SHA^{tree}")" ] || { echo "the merge's tree is not the tree of ${w:0:12}"; return 1; }
  run=$(gh run view "$id" -R "$CI_REPO" --json databaseId,headSha,headBranch,event,displayTitle,status,conclusion,url,jobs 2>/dev/null) \
    || { echo "gh run view could not read it"; return 1; }
  jq -e --arg w "$w" '.headSha == $w and .conclusion == "success"' <<<"$run" >/dev/null 2>&1 \
    || { echo "it is not green for ${w:0:12}"; return 1; }
  [ "$(jq -r '.event // ""' <<<"$run")" = workflow_dispatch ] || { echo "it was not a workflow_dispatch run"; return 1; }
  gh run list -R "$CI_REPO" --workflow "$CI_WF" --branch "$(jq -r '.headBranch // ""' <<<"$run")" --event workflow_dispatch \
      --limit 50 --json databaseId 2>/dev/null \
    | jq -e --argjson id "$id" 'any(.[]; .databaseId == $id)' >/dev/null 2>&1 \
    || { echo "it is not a run of $CI_WF"; return 1; }
  case "$CI_WF" in */*) wf_file=$CI_WF ;; *) wf_file=.github/workflows/$CI_WF ;; esac
  src=$(git -C "$CI_DIR" show "$w:$wf_file" 2>/dev/null) || { echo "${w:0:12} has no $wf_file to read its inputs from"; return 1; }
  defaults=$(printf '%s\n' "$src" | dispatch_defaults)
  title=$(jq -r '.displayTitle // ""' <<<"$run")
  tokens=$(printf '%s\n' "$title" | grep -oE '[A-Za-z_][A-Za-z0-9_-]*=[^ ,;()]*' || true)
  [ -n "$tokens" ] || { echo "its name ($title) carries no inputs, so it can't show the run was in full"; return 1; }
  while IFS= read -r tok; do
    key=${tok%%=*} val=${tok#*=}
    def=$(printf '%s\n' "$defaults" | awk -v k="$key" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); f = 1; exit } END { exit !f }') \
      || { echo "its name shows $key, which $wf_file does not declare as an input"; return 1; }
    [ "$val" = "$def" ] || { echo "its name shows $key=$val, not the default ($def), so it left jobs out"; return 1; }
  done <<<"$tokens"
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
    | jq -c --argjson r "$run" --arg sha "$CI_SHA" '.sha = $sha | . + {reused: $r.databaseId, relied_on: {run_id: $r.databaseId, url: $r.url, sha: $r.headSha}}'
}

# try_skip PATTERN...: when only allowlisted paths changed since the last
# green run, print the green record and return 0; 1 means run CI.
try_skip() {
  local green="" base="" path="" changed="" n=0
  [ $# -gt 0 ] || return 1
  green=$(green_ancestor)
  [ -n "$green" ] || return 1
  base=$(jq -r .headSha <<<"$green")
  changed=$(git -C "$CI_DIR" -c core.quotepath=off diff --name-only --no-renames "$base" "$CI_SHA" 2>/dev/null) || return 1
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    skippable "$path" "$@" || return 1
    n=$((n + 1))
  done <<<"$changed"
  jq -nc --argjson g "$green" --argjson n "$n" --arg wf "$CI_WF" --arg b "$CI_BRANCH" --arg sha "$CI_SHA" '
    {mode: "ci", tier: "ci", workflow: $wf, branch: $b, sha: $sha, run_id: $g.databaseId, url: $g.url,
     conclusion: "success", jobs: [], skipped: true,
     relied_on: {run_id: $g.databaseId, url: $g.url, sha: $g.headSha},
     why: "CI not dispatched: only release paths changed (\($n) file\(if $n == 1 then "" else "s" end)) since \($g.headSha[0:12]), which run \($g.databaseId) passed"}'
}

# no_runner_jobs run-view: the jobs GitHub found no runner for (#258), as a
# JSON list of names, when they are the run's only jobs that did not pass:
# each cancelled with the "not acquired by Runner" annotation, every other
# job success, skipped or neutral. Fails otherwise (a real failure, a cancel
# for any other reason, or annotations it could not read): judged as before.
no_runner_jobs() {
  local view="$1" jid="" ann=""
  jq -e '(.jobs // []) as $j | any($j[]; .conclusion == "cancelled")
      and all($j[]; .conclusion == "cancelled" or .conclusion == "success" or .conclusion == "skipped" or .conclusion == "neutral")' \
    <<<"$view" >/dev/null 2>&1 || return 1
  for jid in $(jq -r '.jobs[] | select(.conclusion == "cancelled") | .databaseId // "none"' <<<"$view"); do
    case "$jid" in '' | *[!0-9]*) return 1 ;; esac
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" 2>/dev/null) || return 1
    jq -e 'any(.[]?; (.message // "") | test("not acquired by runner"; "i"))' <<<"$ann" >/dev/null 2>&1 || return 1
  done
  jq -c '[.jobs[] | select(.conclusion == "cancelled") | .name]' <<<"$view"
}

# runner_retry run-id run-view window: a run short of runners (#258) is
# rerun, its cancelled jobs only, after each of CI_RUNNER_WAITS minutes, and
# each attempt waited on up to `window` seconds. Sets RUNNER_VIEW to the run
# as last seen and RUNNER_RERUNS; returns 0 when the run is to be judged
# (runners were there, or never missing), else prints the no-verdict record
# and returns 19.
RUNNER_VIEW=
runner_retry() {
  local id="$1" view="$2" window="$3" jobs="" wait="" att=0 end=0 rr="" waited="" why="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}
  RUNNER_VIEW=$view
  jobs=$(no_runner_jobs "$view") || return 0
  for wait in $CI_RUNNER_WAITS; do
    sleep $((wait * 60))
    waited="${waited:+$waited, }$wait"
    att=$(jq -r '.attempt // 1' <<<"$view")
    case "$att" in '' | *[!0-9]*) att=1 ;; esac
    if ! gh run rerun "$id" -R "$CI_REPO" --failed >/dev/null 2>&1; then
      why="the rerun did not start (gh run rerun failed)"
      break
    fi
    end=$(($(date +%s) + window))
    while :; do
      rr=$(run_view_json "$id" "databaseId,headSha,status,conclusion,url,jobs") || rr=""
      if [ -n "$rr" ] && jq -e --argjson a "$att" '(.attempt // 0) > $a and .status == "completed"' <<<"$rr" >/dev/null 2>&1; then break; fi
      if [ "$(date +%s)" -ge "$end" ]; then rr=""; break; fi
      sleep "$poll"
    done
    if [ -z "$rr" ]; then
      why="the rerun gave no conclusion in time"
      break
    fi
    RUNNER_RERUNS=$(jq -c --argjson r "$rr" --argjson w "$wait" --argjson j "$jobs" \
      '. + [{attempt: ($r.attempt // null), waited_minutes: $w, jobs: $j, conclusion: ($r.conclusion // null)}]' <<<"$RUNNER_RERUNS")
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
  local view=""
  view=$(gh run view "$(jq -r .databaseId <<<"$1")" -R "$CI_REPO" --json jobs 2>/dev/null) || return 0
  ! jq -e 'all(.jobs[]?; .status | IN("queued", "waiting", "requested", "pending"))' <<<"$view" >/dev/null 2>&1
}

# cancel_queued run-json: cancel a run no runner took, so none starts it
# after the gate has given up on it.
cancel_queued() {
  [ "$1" = '{}' ] || [ -z "$1" ] || gh run cancel "$(jq -r .databaseId <<<"$1")" -R "$CI_REPO" >/dev/null 2>&1 || true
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

# is_rate_limit_error text: gh's error for the API limit (HTTP 403 or 429).
is_rate_limit_error() { printf '%s' "$1" | grep -Eiq 'rate limit|secondary rate|HTTP 429|too many requests'; }

CI_BASE=
cmd_ci() {
  local derr="" timeout=30 run="" id="" view="" deadline=0 poll=0 poll_start=0 conclusion="" resume=0 allowed=""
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
    if ! git -C "$CI_DIR" push -q "$CI_REMOTE" "$CI_SHA:refs/heads/$CI_BRANCH" >/dev/null 2>&1; then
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
    if ! derr=$(gh workflow run "$CI_WF" -R "$CI_REPO" --ref "$CI_BRANCH" 2>&1 >/dev/null); then
      delete_branch
      # A dispatch GitHub refused for the API limit is no verdict because of
      # the limit, never "no runner started" (#460).
      if is_rate_limit_error "$derr"; then
        rate_limited_out "rate limited: could not dispatch $CI_WF on $CI_BRANCH for $CI_SHA (GitHub API rate limit exceeded)"
      else
        no_runner "could not dispatch $CI_WF on $CI_BRANCH for $CI_SHA (gh workflow run failed)"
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
    run=$(find_run)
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
    poll=$((poll + poll / 2))
    [ "$poll" -le $((poll_start * 4)) ] || poll=$((poll_start * 4))
  done
  id=$(jq -r .databaseId <<<"$run")
  # The jobs, and the head SHA once more, from the run itself.
  view=$(run_view_json "$id" "databaseId,headSha,status,conclusion,url,jobs") || view=$run
  jq -e --arg sha "$CI_SHA" '.headSha == $sha' <<<"$view" >/dev/null 2>&1 || view=$run
  conclusion=$(jq -r '.conclusion // ""' <<<"$view")
  # Only a failed or hung suite is red; any other conclusion means CI never
  # judged the commit, which is not the ticket's fault.
  # A resumed gate whose run has a later attempt was cut off mid base check:
  # that attempt is the rerun, so it is not rerun again.
  attempt=$(jq -r '.attempt // 1' <<<"$view")
  case "$attempt" in '' | *[!0-9]*) attempt=1 ;; esac
  [ "$resume" -eq 1 ] && [ "$attempt" -gt 1 ] && [ -n "$CI_BASE" ] || attempt=""
  # Short of runners (#258): no verdict yet; rerun before judging. A resumed
  # gate whose later attempt is still short goes on rerunning, not checking.
  if [ "$conclusion" != success ]; then
    runner_retry "$id" "$view" "$window" || return $?
    if [ "$RUNNER_RERUNS" != '[]' ]; then
      attempt="" view=$RUNNER_VIEW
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
FLAKY_ERR='ECONNRESET|ETIMEDOUT|ECONNREFUSED|EAI_AGAIN|ENOTFOUND|socket hang up|getaddrinfo|could not resolve host|connection (was )?(reset|refused|timed out)|network (is )?(error|unreachable|connection)|healthy network connection|runner.{0,40}(lost communication|shutdown|received a shutdown)|lost communication with the server'
INFRA_STEP='^(set up job|complete job|post )|^(run )?actions/(checkout|cache|upload-artifact|download-artifact|setup-[a-z0-9-]+)|^(set ?up|upload|download|checkout|restore|save|cache)\b'
infra_failure() {
  local view="$1" jid="" ann="" line="" lines=""
  for jid in $(jq -r '.jobs[]? | select(.conclusion == "failure") | .databaseId // "none"' <<<"$view"); do
    case "$jid" in '' | *[!0-9]*) continue ;; esac
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" 2>/dev/null) || ann='[]'
    line=$(jq -c --arg j "$jid" '{j: $j, m: ((map(select(.annotation_level == "failure")) | first // first // null) | .message? // null)}' <<<"$ann" 2>/dev/null) || line=""
    [ -z "$line" ] || lines="$lines$line"$'\n'
  done
  # The view and each job's error go in on stdin: they grow with the run.
  { printf '%s\n' "$view"; printf '%s' "$lines"; } | jq -cs --arg re "$INFRA_STEP" --arg fre "$FLAKY_ERR" '
    .[0] as $v | ((.[1:] | map({(.j): .m}) | add) // {}) as $e
    | [$v.jobs[]? | select(.conclusion == "failure") | . as $j
      | ([($j.steps // [])[] | select(.conclusion == "failure")]) as $f
      | (if $f == [] then [{name: (([($j.steps // [])[] | select(.conclusion != "success" and .conclusion != "skipped")] | first | .name) // null), none: true}] else $f end)[]
      | {job: $j.name, step: .name, error: ($e[($j.databaseId | tostring)] // null),
         flaky: (($e[($j.databaseId | tostring)] // "") | test($fre; "i")),
         infra: (if .none then (($e[($j.databaseId | tostring)] // "") | test("runner"; "i")) else ((.name // "") | test($re; "i")) end)}] as $s
    | {infrastructure: ($s != [] and all($s[]; .infra)), flaky: any($s[]; .flaky),
       failed_steps: [$s[] | {job, step, error}]}'
}

# cmd_infra_failure: merge-gate.sh infra-failure --repo O/N --run-id ID
cmd_infra_failure() {
  local id=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
      --run-id) [ $# -ge 2 ] || usage; id=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$CI_REPO" ] && [ -n "$id" ] || usage
  infra_failure "$(gh run view "$id" -R "$CI_REPO" --json jobs)" || die "could not read run $id's jobs (gh run view)"
}

# failed_step_summary run-id: {failed_steps: [{job, step, error}], flaky} for
# a red run whose log names no test, so its park can say which step failed
# and whether a network or runner error caused it (#458). Flaky also when
# the failed jobs' log shows a network error. {} when the run cannot be read.
failed_step_summary() {
  local view="" inf="" log=""
  view=$(gh run view "$1" -R "$CI_REPO" --json jobs 2>/dev/null) || { echo '{}'; return 0; }
  inf=$(infra_failure "$view") || { echo '{}'; return 0; }
  log=$(run_failed_log "$1" 2>/dev/null) || log=""
  if printf '%s' "$log" | grep -Eiq "$FLAKY_ERR"; then
    jq -c '.flaky = true | {failed_steps, flaky}' <<<"$inf"
  else
    jq -c '{failed_steps, flaky}' <<<"$inf"
  fi
}

# base_runner_retry base-run window: a base run that concluded with only
# runner-less jobs (#261, no_runner_jobs) is rerun once, its cancelled jobs
# only, after the first of CI_RUNNER_WAITS minutes, and waited on up to
# `window` seconds. Sets BASE_RUNNER: "" the run is judged as it stands (no
# runner shortage); rerun, with BASE_RUNNER_VIEW the rerun's run, to judge
# it; unjudged, runners were still missing (or the rerun gave nothing in
# time), so the base is no verdict.
BASE_RUNNER= BASE_RUNNER_VIEW=
base_runner_retry() {
  local brun="$1" window="$2" bid="" view="" rr="" att=1 end=0 wait="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL}
  BASE_RUNNER= BASE_RUNNER_VIEW=
  bid=$(jq -r '.databaseId // empty' <<<"$brun")
  [ -n "$bid" ] || return 0
  view=$(run_view_json "$bid" "databaseId,status,conclusion,url,jobs") || return 0
  jq -e '(.conclusion // "") | IN("failure", "timed_out", "cancelled")' <<<"$view" >/dev/null 2>&1 || return 0
  no_runner_jobs "$view" >/dev/null || return 0
  BASE_RUNNER=unjudged
  for wait in $CI_RUNNER_WAITS; do sleep $((wait * 60)); break; done
  att=$(jq -r '.attempt // 1' <<<"$view")
  case "$att" in '' | *[!0-9]*) att=1 ;; esac
  gh run rerun "$bid" -R "$CI_REPO" --failed >/dev/null 2>&1 || return 0
  end=$(($(date +%s) + window))
  while :; do
    rr=$(run_view_json "$bid" "databaseId,status,conclusion,url,jobs") || rr=""
    if [ -n "$rr" ] && jq -e --argjson a "$att" '(.attempt // 0) > $a and .status == "completed"' <<<"$rr" >/dev/null 2>&1; then break; fi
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
  local id="$1" red="$2" window="$3" att0="" end=0 rr="" brun="" btests='null' bbranch="$CI_BRANCH-base"
  local bsteps='{}' rdone=0 bdone=0 rconc="" bconc="" verdict="" out="" poll=${ARTISAN_CI_POLL_SECONDS:-$CI_POLL} bunjudged=false
  # done: 0 waiting, 1 nothing to wait on (it never started), 2 concluded.
  if [ -n "${4:-}" ]; then
    att0=$(($4 - 1)) rdone=2 rconc=$5
    [ "$rconc" != success ] || bdone=1
  else
    att0=$(run_attempt "$id") || att0=1
    case "$att0" in '' | *[!0-9]*) att0=1 ;; esac
    gh run rerun "$id" -R "$CI_REPO" --failed >/dev/null 2>&1 || rdone=1
  fi
  if [ "$bdone" -ne 0 ]; then :
  elif ! git -C "$CI_DIR" push -q "$CI_REMOTE" "$CI_BASE:refs/heads/$bbranch" >/dev/null 2>&1; then bdone=1
  elif ! gh workflow run "$CI_WF" -R "$CI_REPO" --ref "$bbranch" >/dev/null 2>&1; then bdone=1
  fi
  end=$(($(date +%s) + window))
  while :; do
    if [ "$rdone" -eq 0 ]; then
      rr=$(run_view_json "$id" "databaseId,status,conclusion,url,jobs") || rr=""
      if [ -n "$rr" ] && jq -e --argjson a "$att0" '(.attempt // 0) > $a and .status == "completed"' <<<"$rr" >/dev/null 2>&1; then
        rdone=2 rconc=$(jq -r '.conclusion // ""' <<<"$rr")
      fi
    fi
    if [ "$bdone" -eq 0 ]; then
      brun=$(find_run_on "$bbranch" "$CI_BASE")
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
    base_runner_retry "$brun" "$window"
    case "$BASE_RUNNER" in
      rerun) brun=$BASE_RUNNER_VIEW bconc=$(jq -r '.conclusion // ""' <<<"$brun") ;;
      unjudged) bconc="" bunjudged=true ;;
    esac
  fi
  delete_branch
  delete_branch "$bbranch"
  [ -n "$brun" ] || brun='{}'
  case "$bconc" in
    failure | timed_out)
      btests=$(failed_tests "$(jq -r .databaseId <<<"$brun")" 50)
      # A test named in the log is a real failure, never marked flaky (#458).
      bsteps=$(failed_step_summary "$(jq -r .databaseId <<<"$brun")" | jq -c --argjson bt "$btests" 'if ($bt.total // 0) > 0 then .flaky = false else . end') ;;
  esac
  # The same test: the same job and name (its line may move with the change).
  out=$(jq -c --arg rc "$rconc" --arg bc "$bconc" --argjson ra "$((att0 + 1))" --argjson rr "${rr:-null}" \
      --argjson b "$brun" --argjson bt "$btests" --argjson bs "$bsteps" --argjson bu "$bunjudged" --arg bsha "$CI_BASE" --arg bb "$bbranch" '
    (.failing_tests.tests // []) as $mine | ($bt.tests // []) as $theirs
    | ($bc == "failure" or $bc == "timed_out") as $bred
    | [$mine[] | . as $x | select(any($theirs[]; .job == $x.job and .name == $x.name) | not)] as $new
    | (if $rc == "success" then "flaky"
       elif $bred and ($mine == [] or $theirs == []) then "unchecked"
       elif $bred and $new == [] then "base-red"
       elif $bred or $bc == "success" then "new"
       else "unchecked" end) as $v
    | . + {base_check: {verdict: $v,
            rerun: {attempt: (if $rc == "" then null else $ra end), conclusion: (if $rc == "" then null else $rc end)},
            base: ({sha: $bsha, branch: $bb, run_id: ($b.databaseId // null), url: ($b.url // null),
                   conclusion: (if $bc == "" then null else $bc end), failing_tests: $bt}
                   + $bs
                   + (if $bu then {unjudged: "no runner: its jobs were not acquired by Runner, even on a rerun"} else {} end))}}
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
  (cd "$dir" && priority_run sh -c "$command") >"$log" 2>&1 || { passed=false rc=7; }
  jq -nc --arg c "$command" --argjson p "$passed" '{mode: "local", command: $c, passed: $p}'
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
  for b in $(git -C "$dir" ls-remote --heads "$CI_REMOTE" "$prefix*" 2>/dev/null | awk '{ sub("^refs/heads/", "", $2); print $2 }'); do
    case "$b" in "$prefix"*) ;; *) continue ;; esac
    if git -C "$dir" push -q "$CI_REMOTE" --delete "$b" >/dev/null 2>&1; then echo "deleted $b"; fi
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
      *) usage ;;
    esac
  done
  [ -n "$repo" ] && [ -n "$wf" ] || usage
  runs=$(gh run list -R "$repo" --workflow "$wf" --limit "$limit" --json status,conclusion,createdAt,updatedAt) \
    || die "could not list the runs of $wf on $repo"
  jq -c '
    def secs: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    [.[] | select(.status == "completed" and .createdAt and .updatedAt)
         | (.updatedAt | secs) - (.createdAt | secs)] as $d
    | {runs: ($d | length),
       minutes: (if ($d | length) == 0 then null else (($d | add) / ($d | length) / 60 * 10 | ceil) / 10 end),
       slowest: (if ($d | length) == 0 then null else (($d | max) / 60 * 10 | ceil) / 10 end)}' <<<"$runs"
}

# ----------------------------------------------------------- workflow-check

cmd_workflow_check() {
  local f="${1:-}"
  [ -n "$f" ] || usage
  [ -f "$f" ] || { echo "merge-gate.sh: no gate workflow at $f" >&2; return 1; }
  # A trigger key or a list entry, never a comment.
  if sed 's/#.*//' "$f" | grep -Eq '(^|[^A-Za-z0-9_-])workflow_dispatch([^A-Za-z0-9_-]|$)'; then return 0; fi
  echo "merge-gate.sh: the gate workflow $f has no workflow_dispatch trigger, so the merge gate cannot start it; add workflow_dispatch to its on: triggers" >&2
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
