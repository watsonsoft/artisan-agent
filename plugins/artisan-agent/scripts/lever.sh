#!/usr/bin/env bash
# The levers on a running run (#76): steering a worker, adding work, and urgent
# tickets. The rules: ${CLAUDE_PLUGIN_ROOT}/references/run-levers.md. State
# file: references/state-file.md.
#
# Usage, from the Run chat that holds the run:
#   lever.sh steer <run-dir> <ticket> --note TEXT [--wait SECONDS]
#       stop the ticket's worker and send it back to queued with the Artisan's
#       notes, to be dispatched again (wave.sh dispatch puts the notes in the
#       new worker's prompt). It is recorded as steering (tickets.<t>.steering,
#       a "steered" event), never as a failed attempt: it costs none of the
#       ticket's attempts. Work the worker had not committed is committed as
#       WIP on its branch, so the next worker continues from it. 6: the ticket
#       is not in flight. The state file is written by the next sweep (this
#       command runs one; while a wave's orchestrator holds the lock, its own
#       sweep records it from steering/<ticket>.<attempt>.json).
#   lever.sh add <run-dir> <ticket> --model M --estimate-usd N [--title T]
#                [--minutes N] [--expected-files a.sh,b.sh] [--priority N]
#                [--approve] [--by NAME]
#       add a ticket to the running run. Without --approve it records nothing
#       and prints the one-line approval: model, estimate and the new run
#       budget (the scope gate). --approve refuses (6) without
#       --expected-files: a ticket with none overlaps every other ticket in
#       wave-width.sh, so it would run alone in every wave it joins (#660).
#       It refuses (6), approved or not, a directory in --expected-files (a
#       path ending in "/", or naming a directory), and warns on stderr, naming
#       them, when the ticket overlaps more than half the queued tickets (#835).
#       With the approval line it prints each pair the ticket makes with a
#       queued or in-flight one that changes the same behaviour, and what it
#       recommends (same-behaviour.sh, #995): a warning, never a refusal.
#       With --approve the ticket joins the scope at a priority above the plan's (default 1; 0 is a planned ticket), and
#       dispatches in the next wave ahead of lower-priority tickets. Both the
#       estimate and the overrun allowance on it join the run budget.
#   lever.sh urgent <run-dir> <ticket> --model M --estimate-usd N [same options]
#                [--escalation a,b]
#       marking a ticket urgent is its scope approval: it is recorded at once,
#       its estimate joins the run budget, and wave.sh dispatch sends it at
#       once on the one extra slot above Max Agents (a second urgent ticket
#       waits), from main. It keeps its gates and cost cap, and ships through
#       its own end gate and PR (end-gate.sh urgent-*). --escalation names the
#       escalation tests the ticket meets (new-seam, tracer-bullet,
#       vocabulary-adr, judgement-criteria), worked out as for a planned
#       ticket; with --expected-files, the project's area settings add theirs
#       (gate-plan.sh names them all). They are recorded on the ticket and its
#       end gate packet shows them under "Risk". No risk gate is opened: an
#       urgent ticket has no dependents in the run to hold. 2: an unknown test.
#   lever.sh decide <run-dir> <decision-id> <choice> [state.sh decide's options]
#       answer a waiting decision. With no lock holder it is applied at once,
#       as state.sh decide does; while a wave's orchestrator holds the lock it
#       is left in levers/decide-<id>.json and that orchestrator's next sweep
#       applies it. retry on a blocked ticket's exception decision queues the
#       ticket for a fresh worker with --note as steering and one more attempt.
#       Refused, with no lever file: 6, the decision is not waiting, has an
#       open exception gate or is answered by another command; 2, the choice is
#       not one for its kind, or a retry has no --note.
#   lever.sh hold <run-dir> <ticket> [--why W]
#   lever.sh release <run-dir> <ticket> [--why W]
#       keep one ticket back, or let it go: a held ticket is not dispatched or
#       retried (wave-width.sh); a worker already in flight carries on. 6: the
#       ticket is not in the run.
#   lever.sh set <run-dir> <key> <value> [--why W]
#       change one run number, with state.sh override's keys and value checks
#       (exit 1, and nothing queued, on a bad one).
#   lever.sh files <run-dir> <ticket> <path>... [--why W]
#       replace the ticket's expected_files, as state.sh set-plan does. 6: the
#       ticket is not in the run; the refusal is printed and logged.
#   lever.sh pause <run-dir> [--why W] [--by NAME]
#   lever.sh resume <run-dir> [--why W] [--by NAME]
#       stop dispatching, or start again. While paused wave.sh dispatch refuses
#       (25) every ticket but an urgent one; workers in flight carry on. A
#       pause counts from the moment it is asked. 6: resume with no pause.
#       All six queue in levers/req-<n>.json and are applied by a sweep: at
#       once, or the orchestrator's next while it holds the lock.
#   lever.sh fast-track <run-dir> <ticket> --model M --estimate-usd N
#                [urgent's options] [--requeue] [--why W]
#       one approval (#911): pause the run and send the ticket as urgent does,
#       on the urgent slot. --requeue stops every worker in flight and queues
#       its ticket again, as steer does (no attempt charged, work kept as WIP).
#       6: what urgent refuses, or a fast-track still open; nothing is paused.
#   lever.sh fast-track-finish <run-dir> <ticket> [--timeout-minutes N]
#       once its end gate is approved and its PR cut: end-gate.sh urgent-merge
#       and urgent-finish, then resume and relaunch (or launch). A pause made
#       before the fast-track stays. Exits as the step that failed; run again.
#   lever.sh pending <run-dir>
#       the urgent tickets still to dispatch, one per line (the orchestrator
#       reads this after every sweep).
#
# A request made while a wave's orchestrator holds the state lock is left in
# levers/<kind>-<ticket>.json (decide-<id>.json, req-<n>.json) and joins the run at that orchestrator's next
# sweep (sweep.sh); the command says so.
#
# Exit status: 0 ok, 1 error, 2 usage, 3 the state lock is held (the request
# is kept), 6 refused.
#
# Portable to bash 3.2 (macOS) and Linux. Needs git and jq.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/config-lib.sh
. "$SCRIPT_DIR/lib/config-lib.sh"   # run_override (lever.sh set)
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
# shellcheck source=lib/paths-lib.sh
. "$SCRIPT_DIR/lib/paths-lib.sh"
state_require_jq

usage() { state_usage "$0"; }
die() { state_die 1 "lever.sh: $*"; }
refuse() { state_die 6 "lever.sh: $*"; }

# Runs a sweep (which applies requests and records steering); 3 means a wave
# holds the lock and its own sweep will.
run_sweep() {
  local rc=0
  "$SCRIPT_DIR/sweep.sh" "$RUN_DIR" --no-guard >/dev/null || rc=$?
  return "$rc"
}

# ------------------------------------------------------------------- steer

cmd_steer() {
  open_run "${1:-}"
  local t="${2:-}" note= wait_s=60 status= n= pid= wt= runner= wdir= pgid= i= rc=0
  [ -n "$t" ] || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --note) [ $# -ge 2 ] || usage; note=$2; shift 2 ;;
      --wait) [ $# -ge 2 ] || usage; wait_s=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$note" ] || usage
  state_is_uint "$wait_s" || usage
  status=$(get --arg t "$t" '.tickets[$t].status // "none"')
  [ "$status" = in_flight ] || refuse "#$t is $status, not in flight: there is no worker to stop"
  n=$(get --arg t "$t" '.tickets[$t].attempts')
  mkdir -p "$RUN_DIR/steering"
  jq -n --arg t "$t" --argjson n "$n" --arg note "$note" --argjson now "$(state_now)" \
    '{ticket: $t, attempt: $n, note: $note, at: $now}' >"$RUN_DIR/steering/.$t.$n.json.tmp.$$"
  mv "$RUN_DIR/steering/.$t.$n.json.tmp.$$" "$RUN_DIR/steering/$t.$n.json"
  # The runner stops its worker and everything the worker left running, then
  # writes its exit record. A runner that is gone (SIGKILL, the OOM killer)
  # leaves its session's group running with no one to stop it (#805): stop
  # the group here, and the session has ended when nothing of it lives.
  wdir=$RUN_DIR/workers/$t.$n
  runner=$(cat "$wdir/runner.pid" 2>/dev/null || true)
  if state_is_uint "$runner" && state_pid_alive "$runner"; then
    kill -TERM "$runner" 2>/dev/null || true
  elif pgid=$(state_session_group "$wdir") && [ -n "$(state_session_pids "$wdir")" ]; then
    kill -TERM "-$pgid" 2>/dev/null || true
    i=0
    while [ -n "$(state_session_pids "$wdir")" ] && [ "$i" -lt $((${ARTISAN_STOP_GRACE:-5} * 10)) ]; do
      sleep 0.1
      i=$((i + 1))
    done
    [ -z "$(state_session_pids "$wdir")" ] || kill -KILL "-$pgid" 2>/dev/null || true
  fi
  i=0
  while [ ! -f "$RUN_DIR/results/$t.$n.exit.json" ] && state_session_alive "$wdir" && [ "$i" -lt $((wait_s * 10)) ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if [ ! -f "$RUN_DIR/results/$t.$n.exit.json" ] && state_session_alive "$wdir"; then
    die "the worker for #$t did not stop within ${wait_s}s; its steering note is kept, run this again"
  fi
  # What it had not committed stays on its branch, for the next worker.
  wt=$(get --arg t "$t" '.tickets[$t].worktree // ""')
  if [ -n "$wt" ] && [ -d "$wt" ] && [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then
    git -C "$wt" add -A >/dev/null 2>&1 || true
    git -C "$wt" -c user.name="${GIT_AUTHOR_NAME:-Artisan-Agent}" -c user.email="${GIT_AUTHOR_EMAIL:-artisan-agent@localhost}" \
      commit -q -m "WIP: stopped for steering (#$t attempt $n)" >/dev/null 2>&1 || true
  fi
  run_sweep || rc=$?
  case "$rc" in
    0) echo "steered #$t: attempt $n stopped, queued again with your notes; not a failed attempt. Dispatch it again (wave.sh dispatch)." ;;
    3) echo "steered #$t: attempt $n stopped; the orchestrator holds the state lock and records the steering at its next sweep." ;;
    *) exit "$rc" ;;
  esac
}

# --------------------------------------------------------------- add, urgent

# request_line ticket model estimate title: the one-line approval.
approval_line() { # kind ticket model estimate title
  get -r --arg k "$1" --arg t "$2" --arg m "$3" --argjson e "$4" --arg title "$5" '
    def r2: (. * 100 | round) / 100;
    def usd: "$" + (. | tostring);
    ((.plan.config.overrun_allowance_percent // 25) as $pct
     | (($e * (1 + $pct / 100)) | r2) as $inc
     | (.plan.budget_usd) as $b
     | (if $k == "urgent" then "Urgent #" else "Add #" end) + $t
       + (if $title == "" then "" else " (\($title))" end)
       + ": \($m), estimate \($e | usd), run budget "
       + (if $b == null then "unset (no budget to grow)" else "\($b | usd) -> \(($b + $inc) | r2 | usd)" end)
       + " (estimate plus the \($pct)% overrun allowance)")' "$FILE"
}

# escalation_tests ticket tests files: the escalation tests an urgent ticket
# meets, named as the plan step names them. gate-plan.sh propose does the work
# on a one-ticket draft, so the tests, their vocabulary and the area settings
# are the planned ticket's. Prints a JSON list; exit 2 on an unknown test.
escalation_tests() {
  local t="$1" esc="$2" files="$3" draft="" out="" rc=0
  draft=$(mktemp "${TMPDIR:-/tmp}/urgent-draft.XXXXXX")
  jq -n --arg t "$t" --arg esc "$esc" --arg files "$files" '
    {scope: [$t], tickets: {($t): ({escalation: ($esc | split(",") | map(select(. != "")))}
      + (if $files == "" then {} else {expected_files: ($files | split(",") | map(select(. != "")))} end))}}' >"$draft"
  out=$("$SCRIPT_DIR/gate-plan.sh" propose "$draft" 2>&1 >/dev/null) || rc=$?
  if [ "$rc" -ne 0 ]; then rm -f "$draft"; state_die "$rc" "lever.sh: ${out#gate-plan.sh: }"; fi
  jq -c --arg t "$t" '[.gates[]? | select(.kind == "risk" and .after == $t) | .tests[]]' "$draft"
  rm -f "$draft"
}

# refuse_directories ticket files: an expected file is a file. A directory
# entry overlaps every queued ticket touching anything under it, so it holds
# them all back (#835). A path is looked up in the integration worktree and the
# main checkout.
refuse_directories() {
  local t="$1" p=
  while IFS= read -r p; do
    case "$p" in
      "") continue ;;
      */) ;;
      *) [ -d "$MAIN/$p" ] || { [ -n "$RUN_IWT" ] && [ -d "$RUN_IWT/$p" ]; } || continue ;;
    esac
    refuse "#$t: --expected-files $p is a directory, which overlaps every ticket touching anything under it; name the files it will change"
  done <<<"$(printf '%s' "$2" | tr ',' '\n')"
}

# warn_wide_overlap ticket files: to stderr, the queued tickets the wave picker
# will hold while this one runs, when they are more than half the queue (#835).
warn_wide_overlap() {
  get -r --arg t "$1" --arg files "$2" "$PATHS_JQ"'
    . as $s | ($files | split(",") | map(select(. != ""))) as $mine
    | [.tickets | to_entries[] | select(.key != $t and .value.status == "queued") | .key] as $queued
    | [$queued[] | select(. as $k | dispatch_overlap($mine; $s.plan.tickets[$k].expected_files // null; [$s] | one_entry_files) != null)]
    | if length * 2 <= ($queued | length) then empty
      else "lever.sh: warning: #\($t) overlaps \(length) of the \($queued | length) queued tickets, which are held while it runs: "
        + (sort_by(tonumber) | map("#" + .) | join(", ")) end' >&2
}

# same_behaviour_lines ticket title files: the pairs the added ticket makes with
# the run's queued and in-flight tickets (a returned one is still in flight),
# and ones added but not yet swept in, that change the same behaviour (#995), or
# the line saying the check did not run. A warning only: it always returns 0.
same_behaviour_lines() {
  same_behaviour_check "$@" 2>/dev/null \
    || "$SCRIPT_DIR/same-behaviour.sh" lines <<<'{"ran":false,"why":"the run'"'"'s tickets could not be read"}' || true
}

# set -e does not reach inside a function called before ||, so each step
# returns its own failure.
same_behaviour_check() {
  local t="$1" cfg= run_cfg= waiting='[]' f= input= out=
  run_cfg=$(get -c '.plan.config.same_behaviour // {}') || return 1
  cfg=$("$SCRIPT_DIR/config.sh" defaults | jq -c --slurpfile run <(printf '%s' "$run_cfg") '.same_behaviour + $run[0]') || return 1
  for f in "$RUN_DIR"/levers/add-*.json "$RUN_DIR"/levers/urgent-*.json; do
    [ -f "$f" ] || continue
    waiting=$(jq -c --slurpfile r "$f" '. + [$r[0] | {ticket, title, expected_files}]' <<<"$waiting") || return 1
  done
  input=$(get -c --arg t "$t" --arg title "$2" --arg files "$3" --slurpfile waiting <(printf '%s' "$waiting") '
      . as $s
      | [.tickets | to_entries[] | select(.value.status | IN("queued", "in_flight", "returned")) | .key as $k
         | $s.plan.tickets[$k] // {} | {ticket: $k, title, acceptance, expected_files, blocked_by}] as $open
      | {repo: .repo, focus: $t,
         tickets: ([{ticket: $t, title: $title, expected_files: ($files | split(",") | map(select(. != "")))}]
                   + $open + [$waiting[0][] | select(.ticket as $w | $w != $t and ($s.tickets | has($w) | not))])}') || return 1
  out=$("$SCRIPT_DIR/same-behaviour.sh" check --model "$(jq -r .model <<<"$cfg")" \
    --budget-usd "$(jq -r .budget_usd <<<"$cfg")" <<<"$input") || return 1
  "$SCRIPT_DIR/same-behaviour.sh" lines <<<"$out"
}

cmd_add() { # kind run-dir ticket ...
  local kind="$1"
  shift
  open_run "${1:-}"
  local t="${2:-}" model= est= title= minutes= files= priority= approve=0 by=Artisan req= rc=0 esc= tests='[]'
  [ -n "$t" ] || usage
  state_is_uint "$t" || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --model) [ $# -ge 2 ] || usage; model=$2; shift 2 ;;
      --estimate-usd) [ $# -ge 2 ] || usage; est=$2; shift 2 ;;
      --title) [ $# -ge 2 ] || usage; title=$2; shift 2 ;;
      --minutes) [ $# -ge 2 ] || usage; minutes=$2; shift 2 ;;
      --expected-files) [ $# -ge 2 ] || usage; files=$2; shift 2 ;;
      --priority) [ $# -ge 2 ] || usage; priority=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      --escalation) [ $# -ge 2 ] || usage; esc=$2; shift 2 ;;
      --approve) approve=1; shift ;;
      *) usage ;;
    esac
  done
  [ -n "$model" ] && [ -n "$est" ] || usage
  jq -e -n --argjson e "$est" '$e > 0' >/dev/null 2>&1 || usage
  [ -z "$minutes" ] || state_is_uint "$minutes" || usage
  [ -z "$priority" ] || state_is_uint "$priority" || usage
  [ "$(get --arg t "$t" '.plan.scope | map(tostring) | index($t) != null')" != true ] \
    || refuse "#$t is already in the run's scope"
  [ "$(get '.end_gate.status // "" | . == "ended"')" != true ] || refuse "the run has ended"
  [ "$kind" = urgent ] || [ -z "$esc" ] || usage
  [ "$kind" != urgent ] || tests=$(escalation_tests "$t" "$esc" "$files") || exit "$?"
  [ "$kind" != add ] || refuse_directories "$t" "$files"
  [ "$kind" != add ] || [ "$approve" -eq 0 ] || [ -n "${files//,/}" ] \
    || refuse "#$t has no --expected-files: a ticket with none runs alone in every wave it joins; name the paths it will touch (a/x.sh,b.sh)"
  approval_line "$kind" "$t" "$model" "$est" "$title"
  [ "$kind" != add ] || [ -z "${files//,/}" ] || warn_wide_overlap "$t" "$files"
  [ "$kind" != add ] || same_behaviour_lines "$t" "$title" "$files"
  if [ "$kind" = add ] && [ "$approve" -eq 0 ]; then
    echo "Nothing is recorded. Approve with: lever.sh add $RUN_DIR $t --model $model --estimate-usd $est --expected-files ${files:-<paths>} --approve"
    return 0
  fi
  mkdir -p "$RUN_DIR/levers"
  req="$RUN_DIR/levers/$kind-$t.json"
  jq -n --arg t "$t" --arg model "$model" --argjson est "$est" --arg title "$title" --arg minutes "$minutes" \
    --arg files "$files" --arg priority "$priority" --arg by "$by" --arg kind "$kind" --argjson tests "$tests" --argjson at "$(state_now)" '
    {at: $at, ticket: $t, model: $model, estimate_usd: $est, by: $by, urgent: ($kind == "urgent")}
    + (if $title == "" then {} else {title: $title} end)
    + (if $minutes == "" then {} else {minutes: ($minutes | tonumber)} end)
    + (if $files == "" then {} else {expected_files: ($files | split(",") | map(select(. != ""))) } end)
    + (if $priority == "" then {} else {priority: ($priority | tonumber)} end)
    + (if $tests == [] then {} else {escalation: $tests} end)' >"$req.tmp.$$"
  mv "$req.tmp.$$" "$req"
  run_sweep || rc=$?
  case "$rc" in
    0) if [ "$kind" = urgent ]; then
         echo "recorded: #$t is urgent and in scope. Dispatch it now on the extra slot: wave.sh dispatch $RUN_DIR $t"
       else
         echo "recorded: #$t joins the next wave, ahead of lower-priority tickets."
       fi ;;
    3) echo "recorded in levers/: the orchestrator holds the state lock and the ticket joins the run at its next sweep." ;;
    *) exit "$rc" ;;
  esac
}

cmd_decide() {
  open_run "${1:-}"
  local id="${2:-}" choice="${3:-}" no= req= rc=0 err=
  state_is_uint "$id" && [ -n "$choice" ] || usage
  shift 3
  state_decision_record "$choice" "$@"
  no=$(get -r --argjson id "$id" --argjson d "$DECISION_RECORD" \
    "$STATE_JQ_DEFS"'decide_refusal($id; $d) | "\(.code) \(.why)"')
  [ -z "$no" ] || state_die "${no%% *}" "lever.sh: ${no#* }"
  err=$("$SCRIPT_DIR/state.sh" decide "$RUN_DIR" "$id" "$choice" "$@" 2>&1) || rc=$?
  case "$rc" in
    0) echo "decision $id answered: $choice." ;;
    3) mkdir -p "$RUN_DIR/levers"
       req="$RUN_DIR/levers/decide-$id.json"
       jq -n --argjson id "$id" --argjson d "$DECISION_RECORD" --argjson now "$(state_now)" \
         '{decision: $id, record: $d, at: $now}' >"$req.tmp.$$"
       mv "$req.tmp.$$" "$req"
       echo "recorded in levers/: the orchestrator holds the state lock and answers decision $id ($choice) at its next sweep." ;;
    *) printf '%s\n' "$err" >&2; exit "$rc" ;;
  esac
}

# request kind json: queue a hold, release, set, files, pause or resume request
# and sweep.
# The chat is the only writer of these files, so the count orders them.
request() {
  local kind="$1" body="$2" why="$3" id= n=1 req= rc=0 refusal=
  mkdir -p "$RUN_DIR/levers"
  while :; do
    id=$(printf 'req-%06d' "$n")
    req="$RUN_DIR/levers/$id.json"
    [ -e "$req" ] || break
    n=$((n + 1))
  done
  jq -n --arg id "$id" --arg kind "$kind" --arg why "$why" --argjson body "$body" \
    '{id: $id, kind: $kind, by: "Artisan", why: $why} + $body' >"$req.tmp.$$"
  mv "$req.tmp.$$" "$req"
  run_sweep || rc=$?
  case "$rc" in
    0) refusal=$(get -r --arg id "$id" '.events[] | select(.request == $id and .event == "lever-refused") | .why')
       [ -z "$refusal" ] || refuse "$refusal"
       echo "recorded: $kind applied." ;;
    3) echo "recorded in levers/: the orchestrator holds the state lock and applies the $kind at its next sweep." ;;
    *) exit "$rc" ;;
  esac
}

# in_the_run ticket: 0 when the ticket is in the run, or a queued add or
# urgent request brings it in.
in_the_run() {
  [ -f "$RUN_DIR/levers/add-$1.json" ] || [ -f "$RUN_DIR/levers/urgent-$1.json" ] \
    || [ "$(get --arg t "$1" '.plan.scope | map(tostring) | index($t) != null')" = true ]
}

cmd_hold() { # hold|release run-dir ticket [--why W]
  local kind="$1" t= why=
  shift
  open_run "${1:-}"
  t="${2:-}"
  state_is_uint "$t" || usage
  shift 2
  if [ "${1:-}" = --why ]; then [ $# -eq 2 ] || usage; why=$2; shift 2; fi
  [ $# -eq 0 ] || usage
  in_the_run "$t" || refuse "#$t: it is not in the approved scope"
  request "$kind" "$(jq -nc --arg t "$t" '{ticket: $t}')" "$why"
}

cmd_set() {
  open_run "${1:-}"
  local key="${2:-}" value="${3:-}" why= err=
  [ $# -ge 3 ] && [ -n "$key" ] || usage
  shift 3
  if [ "${1:-}" = --why ]; then [ $# -eq 2 ] || usage; why=$2; shift 2; fi
  [ $# -eq 0 ] || usage
  err=$(jq --arg key "$key" --arg value "$value" \
    "$CONFIG_JQ_DEFS"'.plan |= run_override($key; $value | parse_value)' "$FILE" 2>&1 >/dev/null) \
    || die "${err#*): }"
  request set "$(jq -nc --arg k "$key" --arg v "$value" '{key: $k, value: $v}')" "$why"
}

cmd_files() {
  open_run "${1:-}"
  local t="${2:-}" why=
  local -a paths=()
  state_is_uint "$t" || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      *) paths+=("$1"); shift ;;
    esac
  done
  [ "${#paths[@]}" -gt 0 ] || usage
  local body= rc=0
  body=$(jq -nc --arg t "$t" '{ticket: $t, files: $ARGS.positional}' --args "${paths[@]}")
  if in_the_run "$t"; then
    request files "$body" "$why"
  else
    # Queued all the same, so that the refusal is on the record.
    (request files "$body" "$why") >/dev/null 2>&1 || rc=$?
    case "$rc" in 0 | 6) ;; *) exit "$rc" ;; esac
    refuse "#$t: it is not in the approved scope"
  fi
}

cmd_pause() { # pause|resume run-dir [--why W] [--by NAME]
  local kind="$1" why= by=Artisan
  shift
  open_run "${1:-}"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  request "$kind" "$(jq -nc --arg by "$by" --argjson at "$(state_now)" '{by: $by, at: $at}')" "$why"
}

# One approval (#911): the urgent path, with a pause round it. Every check is
# the urgent path's own, made before anything is paused or stopped.
cmd_fast_track() {
  open_run "${1:-}"
  local t="${2:-}" requeue=0 why= by=Artisan open= keep=false rc=0 other= out=
  local -a pass=()
  [ -n "$t" ] || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --requeue) requeue=1; shift ;;
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || usage; by=$2; pass+=("$1" "$2"); shift 2 ;;
      --approve) usage ;;
      *) [ $# -ge 2 ] || usage; pass+=("$1" "$2"); shift 2 ;;
    esac
  done
  [ -n "$why" ] || why="fast-track of #$t"
  fields open keep -- "$STATE_JQ_DEFS"'[(fast_track_now($requests) | .ticket // ""), (pause_now($requests) != null)]' \
    --argjson requests "$(state_lever_requests "$RUN_DIR")"
  [ -z "$open" ] || refuse "#$open is being fast-tracked: finish it first (lever.sh fast-track-finish $RUN_DIR $open)"
  # Refuses, before anything is paused, what lever.sh urgent refuses.
  out=$(cmd_add urgent "$RUN_DIR" "$t" ${pass[@]+"${pass[@]}"}) || exit "$?"
  printf '%s\n' "$out" | sed -n 1p
  request pause "$(jq -nc --arg by "$by" --argjson at "$(state_now)" '{by: $by, at: $at}')" "$why" >/dev/null
  request fast-track "$(jq -nc --arg t "$t" --arg by "$by" --argjson keep "$keep" '{ticket: $t, by: $by, keep_paused: $keep}')" "$why" >/dev/null
  if [ "$requeue" -eq 1 ]; then
    for other in $(get -r '.tickets | to_entries[] | select(.value.status == "in_flight" and .value.urgent != true) | .key'); do
      (cmd_steer "$RUN_DIR" "$other" --note "Stopped so that #$t could be fast-tracked; carry on from the work on your branch.") \
        || echo "lever.sh: warning: #$other was not requeued; steer it yourself (lever.sh steer)" >&2
    done
  fi
  # While an orchestrator holds the lock, dispatching is its job.
  run_sweep || rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "paused: the orchestrator records it and dispatches #$t on the urgent slot at its next sweep."
    return 0
  fi
  [ "$rc" -eq 0 ] || exit "$rc"
  "$SCRIPT_DIR/wave.sh" dispatch "$RUN_DIR" "$t" >/dev/null || rc=$?
  case "$rc" in
    0) echo "paused, and #$t is dispatched on the urgent slot. Next: wave.sh launch $RUN_DIR" ;;
    9) echo "paused; #$t waits for the urgent slot." ;;
    *) echo "lever.sh: paused and #$t recorded, but not dispatched; once fixed: wave.sh dispatch $RUN_DIR $t" >&2; exit "$rc" ;;
  esac
}

# After the urgent end gate and its PR (#911): merge, sync main, resume and
# relaunch. Safe to run again: each step done is skipped.
cmd_fast_track_finish() {
  open_run "${1:-}"
  local t="${2:-}" open= keep= paused= status= rc=0 err=
  [ -n "$t" ] || usage
  shift 2
  fields open keep paused status -- "$STATE_JQ_DEFS"'[(fast_track_now($requests) | .ticket // ""), (.fast_track.keep_paused // false),
    (pause_now($requests) != null), (.tickets[$t].status // "")]' --arg t "$t" \
    --argjson requests "$(state_lever_requests "$RUN_DIR")"
  [ "$open" = "$t" ] || refuse "#$t is not being fast-tracked"
  # Before anything outward: every step after the merge writes the state file.
  run_sweep || { rc=$?; echo "lever.sh: an orchestrator holds the run; run this again once it has exited (idle: paused)" >&2; exit "$rc"; }
  # Also after the sync, so a release that failed is tried again.
  "$SCRIPT_DIR/end-gate.sh" urgent-merge "$RUN_DIR" "$t" "$@" || exit "$?"
  if [ "$status" != merged ]; then
    "$SCRIPT_DIR/end-gate.sh" urgent-finish "$RUN_DIR" "$t" || exit "$?"
  fi
  if [ "$keep" != true ] && [ "$paused" = true ]; then
    request resume "$(jq -nc --argjson at "$(state_now)" '{at: $at}')" "fast-track of #$t shipped" >/dev/null
  fi
  err=$("$SCRIPT_DIR/wave.sh" relaunch "$RUN_DIR" --why "fast-track of #$t shipped" 2>&1) || rc=$?
  # 6: none is running, so there is nothing to stop.
  [ "$rc" -eq 6 ] || printf '%s\n' "$err"
  [ "$rc" -ne 6 ] || { rc=0; "$SCRIPT_DIR/wave.sh" launch "$RUN_DIR" || rc=$?; }
  [ "$rc" -eq 0 ] || exit "$rc"
  request fast-track-done "$(jq -nc --arg t "$t" '{ticket: $t}')" "" >/dev/null
  echo "fast-track of #$t finished$([ "$keep" != true ] || echo "; the run stays paused, as it was before"). Start wave.sh wait again."
}

cmd_pending() {
  open_run "${1:-}"
  get -r '.tickets | to_entries[] | select(.value.urgent == true and .value.status == "queued" and .value.held == null) | .key'
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  steer) cmd_steer "$@" ;;
  add) cmd_add add "$@" ;;
  urgent) cmd_add urgent "$@" ;;
  decide) cmd_decide "$@" ;;
  hold) cmd_hold hold "$@" ;;
  release) cmd_hold release "$@" ;;
  set) cmd_set "$@" ;;
  files) cmd_files "$@" ;;
  pause) cmd_pause pause "$@" ;;
  resume) cmd_pause resume "$@" ;;
  fast-track) cmd_fast_track "$@" ;;
  fast-track-finish) cmd_fast_track_finish "$@" ;;
  pending) [ $# -eq 1 ] || usage; cmd_pending "$@" ;;
  *) usage ;;
esac
