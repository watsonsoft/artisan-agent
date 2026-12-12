#!/usr/bin/env bash
# A worker's full suite before hand-in (#406). The covering tests miss what
# cuts across scripts (whole-tree rule checks, one script's output read
# through another), and a red merge gate costs a new attempt, so the worker
# (/artisan-agent:implement) runs the project's recorded suite on its own
# commit before it writes its result. Where, in this order (#543): on the
# suite host (suite_host in the machine's host.json; no default), in a fresh
# clone of the commit sent there as a git bundle (lib/remote-suite-lib.sh);
# with no suite host, as a worker CI run on its branch (worker-ci.sh) when the
# project has a gate workflow; else nothing runs here, and the worker runs the
# guard tests and its covering tests: a full local suite is the slow case #376
# ruled out. The same holds when the suite host doesn't answer. The merge gate
# still runs the suite after the merge. Rules:
# ${CLAUDE_PLUGIN_ROOT}/references/checks.md, "A worker's full suite".
#
# Usage:
#   worker-suite.sh run [--dir D] [--host H] [--command CMD] [--log FILE]
#                       [--repo O/N] [--timeout-minutes M] [--wait-run ID]
#                       [--base REF]
#       run CMD (default: checks.sh suite in D, the recorded checks) on H
#       (default: the suite host; "" for none) against
#       D's HEAD (D defaults to the top of the checkout holding the current
#       directory, which must have nothing uncommitted). Output to FILE
#       (default: a temporary file, named in the record). Prints the record
#       for the evidence record's tests.full_suite, as JSON:
#         ran on H:  {where: H, ran: true, commit, command, passed,
#                     counts: {passed, failed}, summary, log, seconds}
#         not run:   {where: "local", ran: false, commit, command, why,
#                     instead: "the guard tests and the covering tests, here"}
#         ran on CI: {where: "ci", ran: true, commit, command, passed,
#                     counts: {passed: null, failed: null}, summary, ci_run}
#                     (ci_run: worker-ci.sh run's record, with failing_tests
#                     when red; no verdict has ran: false and why). The run
#                     is the project's gate workflow, not CMD, and command names it. --repo,
#                     --timeout-minutes and --wait-run go to worker-ci.sh.
#                     The default branch is never pushed for it.
#         setup failed: not run, with reason: "setup" and the log, and why
#                     "setup: `<command>` exited N: ..." (#479)
#       The clone runs the project's worktree_setup (and its
#       worktree_setup_timeout) before the suite, so a project whose suite
#       needs installed dependencies has them there; a failing setup is
#       reported as setup, never as a red suite.
#       A check needing a capability H lacks (its OS and its own host.json) is
#       left out of CMD (checks.sh runnable, #575) and named on stderr and in
#       left_out: [{command, needs, missing}]. With nothing left, nothing runs:
#       {where: H, ran: false, commit, command, why, left_out}, exit 16 (or the
#       ledger's record, when it has the others). preflight leaves them out too.
#       counts are read from the log's last "N passed" and "N failed" (null
#       when it has none); summary is the log's last line naming either.
#       The results ledger (#546, ADR 0006): a suite that ran on H adds
#       ledger, its entry, written by checks.sh record (or ledger: null and
#       ledger_why without a run folder). Each recorded check runs once at
#       hand-in: when every check the recorded suite joins already has a
#       green entry offered for reuse for D's tree (checks.sh run --worker
#       wrote it), nothing runs again and the record is
#                    {where: "ledger", ran: true, commit, command, passed,
#                     counts: {passed: null, failed: null}, summary, ledger: [entries]}
#       When only some are, CMD becomes the missing checks joined as
#       checks.sh suite joins them ("( a ) && ( b )"),
#       and the record adds ledger_reused: the entries it did not run again.
#       A red entry is never reused: its check runs again, so a flaky
#       failure can be rerun on the same tree without a new commit (#723).
#       A red entry for a check H leaves out stands: it joins ledger_reused
#       and the record is red. A green run of several checks joined is also
#       ledgered under each check's own command (#740), so the next run on
#       the tree finds each one green; a red one can't say which check
#       failed, so it is ledgered only under the joined command.
#       --timeout-minutes M also caps a run on H (#763): the clone, the
#       worktree_setup and CMD together, M minutes (ARTISAN_SUITE_TIMEOUT_SECONDS
#       sets the limit in seconds instead, for tests). A run stopped there is
#       no verdict: {where: H, ran: true, commit, command, passed: null,
#       timed_out: true, counts: {passed: null, failed: null}, why, instead,
#       log, seconds}, exit 19, and no ledger entry. Without it a run on H has
#       no limit.
#       Test selection (ADR 0008, #838): with no --command, test_selection on
#       and a selected_tests_command recorded, the run is the floor of the
#       change REF...HEAD (selection.sh floor) in place of the full suite: the
#       floor's test files, each shell-quoted, replace {tests} in the command
#       (or are appended), and the record adds selection: {base, files}.
#       REF is --base, else the run state's integration.branch (under
#       ARTISAN_RUN_DIR); with neither, or when the floor can't be read, the
#       full suite runs. An empty floor never reaches the runner: nothing runs
#       and the record is {where: "selection", ran: false, commit, command,
#       passed: true, skipped: "no tests selected", selection}, exit 0, with
#       no ledger entry. With selection off, or no command recorded, the full
#       suite runs as above. A floor run is not the recorded checks, so it
#       writes no ledger entry (and a ledger hit for the recorded checks
#       still wins, since that is a full run). It applies
#       to a run on a suite host; a CI run is still the gate workflow.
#       Exit 0 green, 7 red, 17 H did not answer ssh, the link failed, the
#       clone could not be made there, or no suite host and no CI run (the
#       worker runs the guard and covering tests here), 19 no verdict from
#       the CI run or a run on H stopped at --timeout-minutes, 16 no recorded
#       checks and no --command
#       (prints {ran: false, why}), 1 error (uncommitted work), 2 bad usage.
#   worker-suite.sh preflight [--dir D] [--host H] [--command CMD] [--seconds N] [--log FILE]
#       the host check wave.sh launch makes before a wave dispatches anyone
#       (#423): start CMD (as run) on H against D's HEAD and give it N
#       seconds (default 10). Failing within them is a host whose build is
#       broken (a tool not on PATH for a non-interactive ssh shell, an
#       assembly missing), which would fail every worker's suite the same
#       way; still running after them, or done green, is a working host and
#       is stopped there. A host without `timeout` (macOS) is timed by
#       the preflight itself.
#       A suite red at once on HEAD itself (a failing first test) fails it
#       too: every worker would hand in red there as well.
#       Uncommitted work in D is not refused: HEAD is what is checked.
#       Prints {where: H, ok, commit, command, seconds, why?, reason?, tail?, log}
#       (tail: the log's last 10 lines, on a failure; reason: "setup" when the
#       clone's worktree_setup failed, "missing-tool" when the log's tail has
#       a command-not-found line, and why then names the tool and says it is
#       not on PATH for a non-interactive ssh shell, #479). Exit 0 working, 7
#       failed within N seconds, 17 nothing run (as run), 16 no recorded
#       checks and no --command, 2 bad usage.
#
# Portable to bash 3.2 (macOS) and Linux. Needs git and jq.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/remote-suite-lib.sh
. "$SCRIPT_DIR/lib/remote-suite-lib.sh"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'worker-suite.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

# not_run commit command why [reason log]: nothing ran; exit 17.
not_run() {
  echo "worker-suite.sh: full suite not run ($3); run the guard tests and the covering tests here" >&2
  jq -nc --arg s "$1" --arg c "$2" --arg w "$3" --arg r "${4:-}" --arg l "${5:-}" \
    '{where: "local", ran: false, commit: $s, command: $c, why: $w,
      instead: "the guard tests and the covering tests, here"}
      + (if $r == "" then {} else {reason: $r, log: $l} end)'
  return 17
}

# ci_suite commit command [worker-ci args]: the full suite as a worker CI run
# on DIR's branch, for a machine with no suite host (#543).
ci_suite() {
  local sha="$1" cmd="$2" wf="" branch="" main="" rec="" rc=0
  shift 2
  wf=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get ci_gate.workflow 2>/dev/null | jq -r '. // ""') || wf=
  [ -n "$wf" ] || { not_run "$sha" "$cmd" "no suite host is set and the project has no gate workflow"; return; }
  branch=$(git -C "$DIR" symbolic-ref -q --short HEAD) \
    || { not_run "$sha" "$cmd" "no suite host is set and $DIR is on no branch to run on CI"; return; }
  main=$(git -C "$DIR" symbolic-ref -q --short refs/remotes/origin/HEAD) || main=
  case "$branch" in
    main|master|"${main#origin/}")
      not_run "$sha" "$cmd" "no suite host is set, and $branch is the default branch, never pushed for a CI run"; return ;;
  esac
  rec=$("$SCRIPT_DIR/worker-ci.sh" run --full-suite --dir "$DIR" "$@") || rc=$?
  case "$rc" in
    0|7|19) ;;
    *) not_run "$sha" "$cmd" "no suite host is set and the CI run could not start (worker-ci.sh exit $rc)"; return ;;
  esac
  jq -nc --arg s "$sha" --arg c "$wf" --argjson rc "$rc" --argjson r "$rec" '
    {where: "ci", ran: ($rc != 19), commit: $s, command: $c}
    + (if $rc == 19 then {why: $r.why, instead: "the guard tests and the covering tests, here"} else
        {passed: ($rc == 0), counts: {passed: null, failed: null},
         summary: "\($r.workflow) concluded \($r.conclusion): \($r.url)"} end)
    + {ci_run: $r}'
  return "$rc"
}

# leave_out_unmet host command: sets RUN to what of command the host can run
# and LEFT to the checks left out, naming each. 1 when the host's capabilities
# can't be read.
RUN="" LEFT='[]'
leave_out_unmet() {
  local caps="" out="" json=""
  RUN=$2 LEFT='[]'
  json=$(cd "$DIR" && "$SCRIPT_DIR/checks.sh" json) || die "could not read the recorded checks, so what $1 can run is unknown"
  jq -e 'any(.checks[]?; .needs != [])' <<<"$json" >/dev/null || return 0
  caps=$(suite_host_capabilities "$1") || return 1
  out=$(cd "$DIR" && "$SCRIPT_DIR/checks.sh" runnable --command "$2" --capabilities "$caps") || die "could not tell which checks $1 can run"
  RUN=$(jq -r .command <<<"$out")
  LEFT=$(jq -c .left_out <<<"$out")
  jq -r --arg h "$1" '.[] | "worker-suite.sh: left out \(.command) (needs: \(.needs | join(", ")); \($h) lacks \(.missing | join(", ")))"' <<<"$LEFT" >&2
}

# with_left_out: stdin's record, naming the checks left out (LEFT).
with_left_out() { jq -c --argjson l "$LEFT" '. + (if $l == [] then {} else {left_out: $l} end)'; }

# setup_settings: the project's worktree_setup and its time limit (#479), two
# lines (the command, empty when unset; the seconds, 900 when unset), for the
# clone to run before the suite. Read from DIR's project config.
setup_settings() {
  local conf="" c="" t=""
  conf=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" show 2>/dev/null) || conf='{}'
  c=$(jq -r '.worktree_setup // "" | if test("^\\s*$") then "" else . end' <<<"$conf" 2>/dev/null) || c=
  t=$(jq -r '.worktree_setup_timeout // 900' <<<"$conf" 2>/dev/null) || t=900
  printf '%s\n%s\n' "$c" "$t"
}

# missing_tool log: the tool a command-not-found line in log's tail names
# ("sh: 1: vitest: not found", "bash: dotnet: command not found"), or nothing.
missing_tool() {
  tail -10 "$1" | sed -nE 's/^.*[: ]([A-Za-z0-9._+@\/-]+): (command )?not found.*$/\1/p' | tail -1
}

# last_count word log: the number before the last "<n> <word>" in log.
last_count() {
  grep -oE "[0-9]+ $1" "$2" 2>/dev/null | tail -1 | grep -oE '^[0-9]+' || true
}

cmd_run() {
  local host_set=0 host="" cmd="" log="" sha="" rc=0 why="" started=0 passed=true summary="" np="" nf="" setup="" setup_secs="" reason=""
  local -a ci_args=()
  local default_suite=0 entry="" out="" limit="" base="" selected=0
  DIR=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) [ $# -ge 2 ] || usage; DIR=$2; shift 2 ;;
      --host) [ $# -ge 2 ] || usage; host=$2; host_set=1; shift 2 ;;
      --command) [ $# -ge 2 ] || usage; cmd=$2; shift 2 ;;
      --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
      --timeout-minutes) [ $# -ge 2 ] || usage; ci_args+=("$1" "$2")
        case "$2" in ''|*[!0-9]*) die "--timeout-minutes must be a whole number" ;; esac
        limit=$(( $2 * 60 )); shift 2 ;;
      --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
      --repo|--wait-run) [ $# -ge 2 ] || usage; ci_args+=("$1" "$2"); shift 2 ;;
      *) usage ;;
    esac
  done
  if [ -n "$limit" ] && [ -n "${ARTISAN_SUITE_TIMEOUT_SECONDS:-}" ]; then
    case "$ARTISAN_SUITE_TIMEOUT_SECONDS" in *[!0-9]*|0) die "ARTISAN_SUITE_TIMEOUT_SECONDS must be a whole number above 0" ;; esac
    limit=$ARTISAN_SUITE_TIMEOUT_SECONDS
  fi
  [ -n "$DIR" ] || DIR=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git checkout"
  sha=$(git -C "$DIR" rev-parse HEAD) || die "no commit in $DIR"
  [ -z "$(git -C "$DIR" status --porcelain)" ] \
    || die "uncommitted work in $DIR: commit it first, so the suite runs on what you hand in"
  if [ -z "$cmd" ]; then
    if ! cmd=$(cd "$DIR" && "$SCRIPT_DIR/checks.sh" suite 2>/dev/null); then
      jq -nc --arg s "$sha" '{where: "local", ran: false, commit: $s, why: "no recorded checks: nothing to run as the full suite"}'
      return 16
    fi
    default_suite=1
  fi
  if [ "$default_suite" = 1 ] && [ -n "${ARTISAN_RUN_DIR:-}" ]; then
    ledger_lookup "$sha"
    if [ "$REUSED" != '[]' ] && [ "$MISSING" = '[]' ]; then ledgered_suite "$sha" "$cmd"; return; fi
    # run only what the ledger lacks, so no check runs twice, joined as checks.sh suite joins checks
    # (each in a subshell, so one check's ; or || can't hide another's failure)
    [ "$REUSED" = '[]' ] || cmd=$(jq -r 'if length == 1 then .[0] else map("( " + . + " )") | join(" && ") end' <<<"$MISSING")
  fi
  [ "$host_set" = 1 ] || host=$(suite_host_setting "$DIR")
  if [ "$default_suite" = 1 ] && [ "$REUSED" = '[]' ] && [ -n "$host" ]; then
    select_floor "$base" "$cmd"
    case "$SEL_STATE" in
      empty) selected_skip "$sha" "$cmd"; return 0 ;;
      run) cmd=$SEL_CMD; selected=1 ;;
    esac
  fi
  if [ -z "$host" ]; then ci_suite "$sha" "$cmd" ${ci_args[@]+"${ci_args[@]}"}; return; fi
  [ -n "$log" ] || log=$(mktemp "${TMPDIR:-/tmp}/artisan-worker-suite.XXXXXX")
  mkdir -p "$(dirname "$log")"; : >"$log"

  if ! remote_host_up "$host"; then
    why="$host did not answer ssh within 10 seconds"
  elif ! { leave_out_unmet "$host" "$cmd" && keep_red_left_out; }; then
    why="could not read what $host can run (its host.json)"
  elif [ -z "$RUN" ]; then
    if [ "$REUSED" != '[]' ]; then
      # the record's command is what the ledger holds, never a check left out
      cmd=$(jq -r 'map(.command) | if length == 1 then .[0] else map("( " + . + " )") | join(" && ") end' <<<"$REUSED")
      rc=0; out=$(ledgered_suite "$sha" "$cmd") || rc=$?
      with_left_out <<<"$out"; return "$rc"
    fi
    jq -nc --arg h "$host" --arg s "$sha" --arg c "$cmd" \
      '{where: $h, ran: false, commit: $s, command: $c, why: "nothing to run: \($h) lacks a capability every check needs"}' | with_left_out
    return 16
  else
    cmd=$RUN
    started=$(date +%s)
    { read -r setup; read -r setup_secs; } < <(setup_settings)
    [ "$default_suite" = 0 ] || shadow_collect "$host"
    remote_suite "$host" "$DIR" "$sha" "$cmd" "$log" "$setup" "$setup_secs" "$limit" || rc=$?
    unset ARTISAN_COLLECT_DIR ARTISAN_COLLECT_GLOB
    case "$rc" in
      # 124 well before the limit is up is the suite's own exit status (its own timeout fired): red.
      # The timer counts monotonic seconds and this check counts wall-clock seconds, and the two
      # differ by a second or two on a loaded host (#852), so the last 2 seconds count as the limit.
      124) [ -z "$limit" ] || [ $(( $(date +%s) - started + 2 )) -lt "$limit" ] || { [ -z "$SHADOW_DIR" ] || rm -rf "$SHADOW_DIR"; timed_out "$host" "$sha" "$cmd" "$log" "$limit" "$started"; return; } ;;
      "$REMOTE_SETUP_FAILED") why=$(grep '^setup: ' "$log" | tail -1); reason=setup ;;
      255) why="the ssh link to $host failed during the run" ;;
      "$REMOTE_NO_CHECKOUT") why="could not check out $sha on $host" ;;
      "$REMOTE_NO_BUNDLE") why="could not bundle $sha here" ;;
    esac
  fi
  if [ -n "$why" ]; then
    [ -z "$SHADOW_DIR" ] || rm -rf "$SHADOW_DIR"
    not_run "$sha" "$cmd" "$why" "$reason" "${reason:+$log}"; return
  fi

  [ "$rc" -eq 0 ] && jq -e 'all(.passed)' <<<"$REUSED" >/dev/null || passed=false
  [ "$default_suite" = 0 ] || shadow_compare "$base" "$host"
  np=$(last_count passed "$log"); nf=$(last_count failed "$log")
  summary=$(grep -E '[0-9]+ (passed|failed)' "$log" | tail -1 || true)
  echo "worker-suite.sh: $([ "$selected" = 1 ] && echo "floor" || echo "full suite") on $host: $([ "$passed" = true ] && echo passed || echo failed) ($log)" >&2
  if [ "$selected" = 1 ]; then
    entry=$(jq -nc '{ledger: null, ledger_why: "a floor run is not the recorded checks: no ledger entry"}')
  else
    entry=$("$SCRIPT_DIR/checks.sh" record --dir "$DIR" --in "$DIR" --commit "$sha" --command "$cmd" \
      --exit-code "$rc" --log "$log" --host "$host" --seconds "$(( $(date +%s) - started ))") \
      || entry=$(jq -nc '{ledger: null, ledger_why: "checks.sh record failed: no ledger entry"}')
  fi
  [ "$rc" -ne 0 ] || [ "$selected" = 1 ] || ledger_each_joined "$sha" "$rc" "$log" "$host" "$(( $(date +%s) - started ))"
  jq -nc --argjson e "$entry" --argjson reused "$(entry_paths "$REUSED")" --arg h "$host" --arg s "$sha" --arg c "$cmd" --argjson p "$passed" \
    --argjson sel "$([ "$selected" = 1 ] && jq -nc --arg b "$SEL_BASE" --argjson f "$SEL_FILES" '{base: $b, files: $f}' || echo null)" \
    --arg np "$np" --arg nf "$nf" --arg sum "$summary" --arg l "$log" --argjson shadow "$SHADOW" \
    --argjson secs "$(( $(date +%s) - started ))" \
    '{where: $h, ran: true, commit: $s, command: $c, passed: $p,
      counts: {passed: (if $np == "" then null else ($np | tonumber) end),
               failed: (if $nf == "" then null else ($nf | tonumber) end)},
      summary: $sum, log: $l, seconds: $secs} + $e
      + (if $reused == [] then {} else {ledger_reused: $reused} end)
      + (if $sel == null then {} else {selection: $sel} end)
      + (if $shadow == null then {} else {shadow: $shadow} end)' | with_left_out
  [ "$passed" = true ] || return 7
}

# Shadow mode (#846): with test_selection shadow the full suite runs as always,
# and the stage compares the selection it would have run with the suite's
# per-test results (selection.sh shadow). SHADOW is its record, or null with
# another mode.
SHADOW=null SHADOW_DIR=
# shadow_collect host: sets up keeping the suite's results from a clone made on
# this machine, which is removed after the run; a clone on another host keeps
# them there.
shadow_collect() {
  local mode="" glob=""
  SHADOW_DIR=""
  mode=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get test_selection 2>/dev/null | jq -r '. // "on"') || return 0
  [ "$mode" = shadow ] || return 0
  glob=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get test_results 2>/dev/null | jq -r '. // ""') || glob=
  [ -n "$glob" ] && suite_host_is_local "$1" || return 0
  SHADOW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/artisan-shadow.XXXXXX")
  export ARTISAN_COLLECT_DIR=$SHADOW_DIR ARTISAN_COLLECT_GLOB=$glob
}

# shadow_compare base host: sets SHADOW from the finished run: the comparison,
# or "not measured" when the results stay on another host. Base is --base, else
# the run's integration branch, as select_floor reads it. The ticket is the
# worker branch's agent/<n>, else null.
shadow_compare() {
  local base=$1 host=$2 mode="" t="" root="" rc=0
  SHADOW=null
  mode=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get test_selection 2>/dev/null | jq -r '. // "on"') || return 0
  [ "$mode" = shadow ] || return 0
  if [ -z "$base" ] && [ -n "${ARTISAN_RUN_DIR:-}" ] && [ -f "$ARTISAN_RUN_DIR/state.json" ]; then
    base=$(jq -r '.integration.branch // ""' "$ARTISAN_RUN_DIR/state.json" 2>/dev/null) || base=
  fi
  t=$(git -C "$DIR" branch --show-current 2>/dev/null) || t=
  case "$t" in agent/*) t=${t#agent/} ;; *) t=unknown ;; esac
  if [ -z "$base" ]; then
    SHADOW=$(jq -nc --arg t "$t" '{mode: "shadow", ticket: $t, measured: false, why: "not measured: no base to take the selection against"}')
  elif [ -z "$SHADOW_DIR" ]; then
    SHADOW=$(jq -nc --arg t "$t" --arg h "$host" '{mode: "shadow", ticket: $t, measured: false,
      why: "not measured: the results are not kept from a run on \($h), or no test_results is recorded"}')
  else
    SHADOW=$(cd "$DIR" && "$SCRIPT_DIR/selection.sh" shadow --base "$base" --ticket "$t" --root "$SHADOW_DIR" \
      --out "$SHADOW_DIR/shadow.json" 2>/dev/null) || rc=$?
    [ "$rc" -eq 0 ] || SHADOW=$(jq -nc --arg t "$t" '{mode: "shadow", ticket: $t, measured: false, why: "not measured: selection.sh shadow failed"}')
  fi
  [ -z "$SHADOW_DIR" ] || rm -rf "$SHADOW_DIR"
}

# select_floor base command: whether the run is the floor of the change (#838).
# Sets SEL_STATE: "run" (SEL_CMD is selected_tests_command with the floor's
# test files in it, SEL_BASE and SEL_FILES say what it was), "empty" (the floor
# has no test file) or "" (the full suite runs: selection off, no command, no
# base, or a floor that can't be read).
SEL_STATE="" SEL_CMD="" SEL_BASE="" SEL_FILES='[]'
select_floor() {
  local base=$1 mode="" tcmd="" files="" quoted="" f=""
  SEL_STATE=""
  mode=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get test_selection 2>/dev/null | jq -r '. // "on"') || mode=on
  [ "$mode" = on ] || return 0
  tcmd=$(cd "$DIR" && "$SCRIPT_DIR/config.sh" get selected_tests_command 2>/dev/null | jq -r '. // ""') || tcmd=
  [ -n "${tcmd//[[:space:]]/}" ] || return 0
  if [ -z "$base" ] && [ -n "${ARTISAN_RUN_DIR:-}" ] && [ -f "$ARTISAN_RUN_DIR/state.json" ]; then
    base=$(jq -r '.integration.branch // ""' "$ARTISAN_RUN_DIR/state.json" 2>/dev/null) || base=
  fi
  [ -n "$base" ] || return 0
  if ! files=$(cd "$DIR" && "$SCRIPT_DIR/selection.sh" floor --base "$base" 2>/dev/null); then
    echo "worker-suite.sh: could not read the floor against $base; running the full suite" >&2
    return 0
  fi
  SEL_BASE=$base
  SEL_FILES=$(printf '%s' "$files" | jq -Rsc 'split("\n") | map(select(. != ""))')
  if [ -z "$files" ]; then SEL_STATE=empty; return 0; fi
  while IFS= read -r f; do quoted="$quoted$(printf '%q' "$f") "; done <<<"$files"
  quoted=${quoted% }
  case "$tcmd" in
    *'{tests}'*) SEL_CMD=${tcmd//\{tests\}/$quoted} ;;
    *) SEL_CMD="$tcmd $quoted" ;;
  esac
  SEL_STATE=run
}

# selected_skip commit command: the record of an empty floor: nothing ran.
selected_skip() {
  echo "worker-suite.sh: no tests selected: the floor of $SEL_BASE...HEAD is empty, so nothing runs" >&2
  jq -nc --arg s "$1" --arg c "$2" --arg b "$SEL_BASE" \
    '{where: "selection", ran: false, commit: $s, command: $c, passed: true,
      skipped: "no tests selected", counts: {passed: null, failed: null},
      summary: "no tests selected", selection: {base: $b, files: []}}'
}

# timed_out host commit command log limit started: the record of a run on host
# stopped at its limit (#763): no verdict, so exit 19 and no ledger entry.
timed_out() {
  echo "worker-suite.sh: full suite on $1 stopped after $5 seconds (--timeout-minutes) ($4)" >&2
  jq -nc --arg h "$1" --arg s "$2" --arg c "$3" --arg l "$4" --argjson n "$5" \
    --argjson secs "$(( $(date +%s) - $6 ))" --argjson reused "$(entry_paths "$REUSED")" \
    '{where: $h, ran: true, commit: $s, command: $c, passed: null, timed_out: true,
      counts: {passed: null, failed: null},
      why: "the clone, setup and suite did not finish within \($n) seconds (--timeout-minutes), so they were stopped: no verdict",
      instead: "the guard tests and the covering tests, here",
      log: $l, seconds: $secs}
      + (if $reused == [] then {} else {ledger_reused: $reused} end)' | with_left_out
  return 19
}

# ledger_lookup commit: which recorded checks already have a green ledger
# entry offered for reuse for commit's tree. Sets REUSED (a JSON array of the
# newest entry for each: checks.sh ledger lists them oldest first, by
# seq and then written_at, #747) and MISSING (a JSON array of the commands without).
# A check whose newest entry is red counts as missing, so it runs again: a
# flaky failure can be rerun on the same tree (#723). RED keeps those red
# entries, for a check the host then leaves out (keep_red_left_out).
REUSED='[]' MISSING='[]' RED='[]'
ledger_lookup() {
  local tree="" c="" e=""
  tree=$(git -C "$DIR" rev-parse "$1^{tree}")
  while IFS= read -r c; do
    e=$(cd "$DIR" && "$SCRIPT_DIR/checks.sh" ledger --tree "$tree" --command "$c" 2>/dev/null \
      | jq -c 'last // empty') || e=
    if [ -n "$e" ] && jq -e '.passed == true' <<<"$e" >/dev/null; then
      REUSED=$(jq -c --argjson e "$e" '. + [$e]' <<<"$REUSED")
    else
      MISSING=$(jq -c --arg c "$c" '. + [$c]' <<<"$MISSING")
      [ -z "$e" ] || RED=$(jq -c --argjson e "$e" '. + [$e]' <<<"$RED")
    fi
  done < <(cd "$DIR" && "$SCRIPT_DIR/checks.sh" json | jq -r '.checks[].command')
}

# ledger_each_joined commit exit-code log host seconds: after a green run of
# several recorded checks joined, ledgers the run under each check's own
# command too, since ledger_lookup looks a check up by that (#740). The checks
# run are MISSING less those the host left out (LEFT). A red joined run can't
# say which check failed, so the caller calls this only when it is green.
ledger_each_joined() {
  local c=""
  [ "$default_suite" = 1 ] && [ -n "${ARTISAN_RUN_DIR:-}" ] || return 0
  [ "$(jq length <<<"$MISSING")" -gt 1 ] || return 0
  while IFS= read -r c; do
    [ "$c" != "$cmd" ] || continue
    "$SCRIPT_DIR/checks.sh" record --dir "$DIR" --in "$DIR" --commit "$1" --command "$c" \
      --exit-code "$2" --log "$3" --host "$4" --seconds "$5" >/dev/null \
      || echo "worker-suite.sh: could not ledger $c on its own" >&2
  done < <(jq -r --argjson l "$LEFT" '.[] | select(. as $c | all($l[]; .command != $c))' <<<"$MISSING")
}

# keep_red_left_out: a red entry (RED) for a check the host leaves out (LEFT)
# joins REUSED, since nothing can run it again there; the record stays red.
keep_red_left_out() {
  REUSED=$(jq -c --argjson red "$RED" --argjson l "$LEFT" \
    '. + [$red[] | select(.command as $c | any($l[]; .command == $c))]' <<<"$REUSED")
}

# entry_paths entries: the entries' own files (each sits beside its log).
entry_paths() { jq -c '[.[] | (.log | sub("\\.log$"; ".json"))]' <<<"$1"; }

# ledgered_suite commit command: the record when every recorded check is in
# REUSED (exit 0 green, 7 red).
ledgered_suite() {
  local passed=""
  passed=$(jq -r 'all(.passed)' <<<"$REUSED")
  echo "worker-suite.sh: every recorded check is in the ledger for this tree; not run again" >&2
  jq -nc --arg s "$1" --arg c "$2" --argjson es "$REUSED" --argjson paths "$(entry_paths "$REUSED")" --argjson p "$passed" \
    '{where: "ledger", ran: true, commit: $s, command: $c, passed: $p,
      counts: {passed: null, failed: null},
      summary: ([$es[] | "\(.command): \(if .passed then "passed" else "failed (exit \(.exit_code))" end)"] | join("; ")),
      ledger: $paths}'
  [ "$passed" = true ] || return 7
}

# preflight_command cmd seconds: cmd given seconds on the host, exiting 124
# when it is stopped there (suite_timed_command, lib/remote-suite-lib.sh).
preflight_command() { suite_timed_command "$1" "$2"; }

cmd_preflight() {
  local host_set=0 host="" cmd="" log="" sha="" rc=0 why="" secs=10 setup="" setup_secs="" reason="" tool=""
  DIR=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) [ $# -ge 2 ] || usage; DIR=$2; shift 2 ;;
      --host) [ $# -ge 2 ] || usage; host=$2; host_set=1; shift 2 ;;
      --command) [ $# -ge 2 ] || usage; cmd=$2; shift 2 ;;
      --seconds) [ $# -ge 2 ] || usage; secs=$2; shift 2 ;;
      --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$secs" in ''|*[!0-9]*|0) usage ;; esac
  [ -n "$DIR" ] || DIR=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git checkout"
  sha=$(git -C "$DIR" rev-parse HEAD) || die "no commit in $DIR"
  if [ -z "$cmd" ]; then
    if ! cmd=$(cd "$DIR" && "$SCRIPT_DIR/checks.sh" suite 2>/dev/null); then
      jq -nc --arg s "$sha" '{where: "local", ok: null, commit: $s, why: "no recorded checks: no suite to start"}'
      return 16
    fi
  fi
  [ "$host_set" = 1 ] || host=$(suite_host_setting "$DIR")
  [ -n "$log" ] || log=$(mktemp "${TMPDIR:-/tmp}/artisan-preflight.XXXXXX")
  mkdir -p "$(dirname "$log")"; : >"$log"

  if [ -z "$host" ]; then
    why="no suite host is set"
  elif ! remote_host_up "$host"; then
    why="$host did not answer ssh within 10 seconds"
  elif ! leave_out_unmet "$host" "$cmd"; then
    why="could not read what $host can run (its host.json)"
  elif [ -z "$RUN" ]; then
    jq -nc --arg h "$host" --arg s "$sha" --arg c "$cmd" \
      '{where: $h, ok: null, commit: $s, command: $c, why: "nothing to start: \($h) lacks a capability every check needs"}' | with_left_out
    return 16
  else
    cmd=$RUN
    { read -r setup; read -r setup_secs; } < <(setup_settings)
    remote_suite "$host" "$DIR" "$sha" "$(preflight_command "$cmd" "$secs")" "$log" "$setup" "$setup_secs" || rc=$?
    case "$rc" in
      255) why="the ssh link to $host failed during the preflight" ;;
      "$REMOTE_NO_CHECKOUT") why="could not check out $sha on $host" ;;
      "$REMOTE_NO_BUNDLE") why="could not bundle $sha here" ;;
    esac
  fi
  if [ -n "$why" ]; then
    jq -nc --arg s "$sha" --arg c "$cmd" --arg w "$why" '{where: "local", ok: null, commit: $s, command: $c, why: $w}'
    return 17
  fi
  case "$rc" in
    0|124)
      jq -nc --arg h "$host" --arg s "$sha" --arg c "$cmd" --argjson n "$secs" --arg l "$log" \
        '{where: $h, ok: true, commit: $s, command: $c, seconds: $n, log: $l}' ;;
    *)
      why="the suite failed within $secs seconds on $host (exit $rc): its build or setup is broken there, or the checkout is red at once"
      if [ "$rc" -eq "$REMOTE_SETUP_FAILED" ]; then
        reason=setup
        why="the project's worktree_setup failed on $host, so no suite could run there: $(grep '^setup: ' "$log" | tail -1)"
        tool=$(missing_tool "$log") || tool=
        [ -z "$tool" ] || why="$why ($tool is not on PATH there for a non-interactive ssh shell)"
      elif [ "$rc" -eq 127 ] && tool=$(missing_tool "$log") && [ -n "$tool" ]; then
        reason=missing-tool
        why="$tool is not on PATH on $host for a non-interactive ssh shell (exit $rc): install it there, or put it on the PATH before the interactive guard in the host's .bashrc"
      fi
      jq -nc --arg h "$host" --arg s "$sha" --arg c "$cmd" --argjson n "$secs" --arg l "$log" \
        --arg w "$why" --arg r "$reason" \
        --rawfile t <(tail -10 "$log") \
        '{where: $h, ok: false, commit: $s, command: $c, seconds: $n, why: $w, tail: $t, log: $l}
          + (if $r == "" then {} else {reason: $r} end)'
      return 7 ;;
  esac
}

case "${1:-}" in
  run) shift; cmd_run "$@" ;;
  preflight) shift; cmd_preflight "$@" ;;
  *) usage ;;
esac
