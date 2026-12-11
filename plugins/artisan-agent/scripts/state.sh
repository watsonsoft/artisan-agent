#!/usr/bin/env bash
# The run state file: create it, lock it, and record events in it.
# Shape and meaning of every field: ${CLAUDE_PLUGIN_ROOT}/references/state-file.md
#
# Usage:
#   state.sh run-dir <run-id>                 print <main checkout>/.artisan-agent/runs/<run-id>
#   state.sh init <run-dir> <plan.json>       create the state file from an approved plan
#                                             (refused while the plan has open_decision_flags, human_check_flags,
#                                             merge_gate_flags or criteria_missing)
#   state.sh show <run-dir>                   print the state file
#   state.sh lock <run-dir> [pid]             take the writer lock for pid (default: parent)
#   state.sh unlock <run-dir> [pid]           release it
#   state.sh write <run-dir>                  replace the state file with stdin
#   state.sh update <run-dir> <filter> [jq args...]
#   state.sh wave-start <run-dir> <wave> <plugin-version> <team-sha> <product-sha> <individual-sha>
#                                             (- for a guardrail level with no source)
#   state.sh dispatch <run-dir> <ticket> <worker-pid> [deadline-epoch]
#                                             (default: now + the ticket's caps.deadline_seconds;
#                                             refused when there is neither)
#   state.sh evidence <run-dir> <ticket> <evidence.json>
#   state.sh merge <run-dir> <ticket> <merge-commit>
#   state.sh closed <run-dir> <ticket>        the ticket was closed on the tracker
#   state.sh event <run-dir> <event-json>     log any other event (an object with "event")
#   state.sh decision <run-dir> <decision.json>
#   state.sh decide <run-dir> <decision-id> <choice> [--by NAME] [--job N]
#                  [--why W] [--level team|product|individual]
#                  [--reach ticket|area|everywhere] [--area A]
#                  [--confidence firm|provisional] [--redirect self|notes]
#                  [--note TEXT]
#                                             retry on a waiting base-red decision (#457), which needs
#                                             --note: its returned tickets go back to queued with the
#                                             note as steering, no attempt used, and the park clears
#                                             a waiting decision decided, as a
#                                             decision record (by default by
#                                             Artisan); 6 when it is not waiting
#   state.sh cost <run-dir> <orchestrator-usd>  add orchestrator spend
#   state.sh override <run-dir> <key> <value>
#                                             change one config number for this run
#                                             only (never .artisan-agent/config.yml)
#   state.sh set-plan <run-dir> [--by NAME] <ticket> expected_files [path...]
#   state.sh set-plan <run-dir> [--by NAME] gates <gates-json>
#                                             change a running plan's field under
#                                             the lock, logging a plan-set event
#                                             (old, new, by, writer); 2 an unknown
#                                             field or a gate missing its kind's
#                                             fields, 4 a ticket not in the plan
#                                             (#700), 6 a slice or risk gate
#                                             dropped or moved while its review is
#                                             open or a ticket waits on it (#733)
#   state.sh in-scope <run-dir> <ticket>      exit 0 if the ticket is in the
#                                             approved scope, 4 if not
#
# A dispatch of a ticket outside the approved scope (plan.scope) is refused
# with exit status 4.
#
# Every write takes the lock unless ARTISAN_WRITER_PID already holds it, and
# rewrites the file in one step. Exit status: 0 ok, 1 error, 2 usage,
# 3 the lock is held by another live process, 4 the ticket is outside the
# approved scope, 6 refused (decide: no such waiting decision; set-plan: a
# held gate dropped or moved).

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/config-lib.sh
. "$SCRIPT_DIR/lib/config-lib.sh"
# shellcheck source=lib/headless-lib.sh
. "$SCRIPT_DIR/lib/headless-lib.sh"   # headless_check_write_target: no run folder under .claude/ (#249)
state_require_jq

usage() { state_usage "$0"; }

cmd_run_dir() {
  local id="$1" common=
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || state_die 1 "not inside a git repository"
  printf '%s/.artisan-agent/runs/%s\n' "$(dirname "$common")" "$id"
}

cmd_init() {
  local run_dir="$1" plan="$2" why=""
  [ -f "$plan" ] || state_die 1 "no plan file: $plan"
  jq -e 'type == "object" and (.run_id | type == "string") and (.repo | type == "string")
         and (.integration_branch | type == "string") and (.scope | type == "array")' \
    "$plan" >/dev/null 2>&1 \
    || state_die 1 "plan must be an object with run_id, repo, integration_branch and scope"
  jq -e '(.open_decision_flags // []) == []' "$plan" >/dev/null 2>&1 \
    || state_die 1 "the plan is not approvable: an open decision on $(jq -r '[.open_decision_flags[].ticket] | unique | map("#" + .) | join(", ")' "$plan"); file each and drop its ticket with its dependents (plan.sh drop), or keep the ticket with --override-open-decision <ticket> --why (references/open-decisions.md)"
  jq -e '(.human_check_flags // []) == []' "$plan" >/dev/null 2>&1 \
    || state_die 1 "the plan is not approvable: $(jq -r '.human_check_flags | length' "$plan") agent criteria need a person; split each into a Human check or override it (references/human-checks.md)"
  jq -e '(.merge_gate_flags // []) == []' "$plan" >/dev/null 2>&1 \
    || state_die 1 "the plan is not approvable: $(jq -r '.merge_gate_flags | length' "$plan") agent criteria need CI, a PR or the full suite, which the merge gate already checks; drop or reword each, or override it (references/human-checks.md, \"Merge-gate flags\")"
  jq -e '(.criteria_missing // []) == []' "$plan" >/dev/null 2>&1 \
    || state_die 1 "the plan is not approvable: no acceptance criteria (body or triage Agent Brief comment) for $(jq -r '.criteria_missing | map("#" + .) | join(", ")' "$plan"); add a checklist under \"## Acceptance criteria\" to each, then rebuild the plan"
  why=$(headless_check_write_target "$run_dir" 2>&1) || state_die 1 "run folder refused: $why"
  [ ! -e "$(state_file "$run_dir")" ] || state_die 1 "state file already exists in $run_dir"
  mkdir -p "$run_dir/results/findings"
  (cd "$run_dir" && git rev-parse --show-toplevel >/dev/null 2>&1) \
    || state_die 1 "run folder $run_dir is not inside a git repository"
  (cd "$run_dir" && git check-ignore -q state.json) \
    || state_die 1 "run folder $run_dir is not gitignored; add .artisan-agent/runs/ to .gitignore"
  state_with_lock "$run_dir" init_write "$run_dir" "$plan"
}

init_write() {
  local run_dir="$1" plan="$2" tmp=
  tmp=$(state_tmp "$run_dir")
  # chat_session: the Claude session id of the chat starting the run, when its
  # environment gives one (the run status file's owner, #192).
  jq --argjson v "$ARTISAN_STATE_SCHEMA_VERSION" --arg sid "$(state_chat_session)" "$STATE_JQ_DEFS"'
    . as $p
    | {
        schema_version: $v,
        run_id: $p.run_id,
        repo: $p.repo,
        chat_session: (if $sid == "" then null else $sid end),
        plan: {
          scope: ($p.scope | map(tostring)),
          waves: ($p.waves // []),
          tickets: ($p.tickets // {}),
          gates: ($p.gates // []),
          max_agents: ($p.max_agents // 5),
          budget_usd: ($p.budget_usd // null),
          attempts_per_ticket: ($p.attempts_per_ticket // 2),
          estimate_usd: ($p.estimate_usd // null),
          config: ($p.config // {}),
          overrides: ($p.overrides // {}),
          suite_command: ($p.suite_command // null),
          suite_source: ($p.suite_source // null),
          recorded_checks: ($p.recorded_checks // null),
          checks: ($p.checks // []),
          orchestrator: ($p.orchestrator // {}),
          plans: ($p.plans // []),
          spec: ($p.spec // null)
        },
        tickets: {},
        integration: { branch: $p.integration_branch, merges: [] },
        findings: [],
        findings_read: {},
        pushed: {},
        relays: [],
        lessons: [],
        costs: { workers_usd: 0, orchestrator_usd: 0, total_usd: 0 },
        decisions: [],
        waves: [],
        frontier: [],
        orchestrators: [],
        review_gates: [],
        overrun_gates: [],
        usage_park: null, ci_park: null, base_park: null, quarantined: [], restart_pending: null, merge_gate: null, merge_batch: null,
        usage_verdict: null,
        exception_gates: [],
        halted: null,
        events: []
      }
    | reduce .plan.scope[] as $t (.; .tickets[$t] = new_ticket($t))
    # A Human check is known from the plan graph (human_check_for), in the
    # shape reconcile.sh writes from its body marker, so it is one from the
    # first moment of the run (references/human-checks.md). The agent ticket
    # is read as to-plan.py reads it: "#1" is 1, "" is none.
    | reduce (.plan.scope[] as $t | .plan.tickets[$t].human_check_for? // empty
              | tostring | ltrimstr("#") | select(. != "") | {t: $t, for: .}) as $h (.;
        .tickets[$h.t].human_check = {state: "open", for: $h.for})' "$plan" >"$tmp" || { rm -f "$tmp"; return 1; }
  state_commit "$run_dir" "$tmp"
}

# dispatch_ticket run_dir ticket pid deadline-or-empty. Caller holds the lock.
# Every dispatch has a deadline, so a hung worker is always stopped.
dispatch_ticket() {
  local run_dir="$1" t="$2" pid="$3" deadline="$4" now= file=
  file=$(state_file "$run_dir")
  now=$(state_now)
  require_in_scope "$run_dir" "$t"
  jq -e --arg t "$t" '.tickets[$t] != null' "$file" >/dev/null \
    || state_die 1 "ticket $t is not in the run"
  if [ -z "$deadline" ]; then
    deadline=$(jq -r --arg t "$t" --argjson now "$now" \
      '(.plan.tickets[$t].caps.deadline_seconds // null) as $s
       | if $s == null then "" else $now + $s end' "$file")
    [ -n "$deadline" ] \
      || state_die 1 "ticket $t has no deadline: pass one or set plan.tickets[\"$t\"].caps.deadline_seconds"
  fi
  state_apply "$run_dir" "$STATE_JQ_DEFS"'
    .tickets[$t] |= (
      .status = "in_flight" | .attempts += 1 | .pid = $pid
      | .dispatched_at = $now | .deadline_at = $deadline | .result = null)
    | event({event: "dispatch", ticket: $t, attempt: .tickets[$t].attempts, pid: $pid}; $now)' \
    --arg t "$t" --argjson pid "$pid" --argjson now "$now" --argjson deadline "$deadline"
}

# require_in_scope run_dir ticket: exits 4 unless the ticket is in the
# approved scope. The scope is exactly the set approved; everything else waits.
require_in_scope() {
  local file= ok= in= scope=
  file=$(state_file "$1")
  # The check, the answer and the scope in one read (#185); anything else
  # (not JSON, no scope list) goes the long way, as it always did.
  if state_fields "$file" ok in scope -- 'if type == "object" and .schema_version == $v
      then (.plan.scope | map(tostring)) as $s | [true, ($s | index($t) != null), ($s | join(", "))]
      else [false, null, null] end' --arg t "$2" --argjson v "$ARTISAN_STATE_SCHEMA_VERSION" 2>/dev/null \
    && [ "$ok" = true ]; then
    [ "$in" = true ] \
      || state_die 4 "refusing ticket $2: it is not in the approved scope ($scope); add it through a plan step first"
    return 0
  fi
  state_valid_file "$file" || state_die 1 "$(state_version_message "$file")"
  jq -e --arg t "$2" '.plan.scope | map(tostring) | index($t) != null' "$file" >/dev/null \
    || state_die 4 "refusing ticket $2: it is not in the approved scope ($(jq -r '.plan.scope | map(tostring) | join(", ")' "$file")); add it through a plan step first"
}

# cmd_decide run_dir id choice [options]: the general way a waiting decision
# is marked decided (gate actions, exceptions, design questions). The record's
# fields are references/decision-record.md's; the decision keeps its kind.
cmd_decide() {
  local run_dir="$1" id="$2" choice="$3" d=
  shift 3
  state_is_uint "$id" || usage
  [ -n "$choice" ] || usage
  d=$(jq -n --arg c "$choice" '{choice: $c, by: "Artisan"}')
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage
    case "$1:$2" in
      --by:?*) d=$(jq -c --arg v "$2" '.by = $v' <<<"$d") ;;
      --job:?*) d=$(jq -c --arg v "$2" '.job = ($v | tonumber? // $v)' <<<"$d") ;;
      --why:?*) d=$(jq -c --arg v "$2" '.why = $v' <<<"$d") ;;
      --level:team | --level:product | --level:individual) d=$(jq -c --arg v "$2" '.guardrail_level = $v' <<<"$d") ;;
      --reach:ticket | --reach:area | --reach:everywhere) d=$(jq -c --arg v "$2" '.reach = $v' <<<"$d") ;;
      --area:?*) d=$(jq -c --arg v "$2" '.area = $v' <<<"$d") ;;
      --confidence:firm | --confidence:provisional) d=$(jq -c --arg v "$2" '.confidence = $v' <<<"$d") ;;
      --redirect:self | --redirect:notes) d=$(jq -c --arg v "$2" '.redirect = $v' <<<"$d") ;;
      --note:?*) d=$(jq -c --arg v "$2" '.note = $v' <<<"$d") ;;
      *) usage ;;
    esac
    shift 2
  done
  [ "$(jq -r '.reach // ""' <<<"$d")" != area ] || [ "$(jq -r '.area // ""' <<<"$d")" != "" ] \
    || state_die 2 "state.sh: a reach of area needs --area NAME"
  # A retry of a base-red park sends its tickets back to workers, with this note (#457).
  [ "$choice" != retry ] || [ "$(jq -r '.note // ""' <<<"$d")" != "" ] || ! decision_is_base_red "$run_dir" "$id" \
    || state_die 2 "state.sh: retrying a base-red decision needs --note TEXT, the steering note for the new worker"
  state_require_run_dir "$run_dir"
  state_with_lock "$run_dir" decide_write "$run_dir" "$id" "$d"
}

decision_is_base_red() { # run_dir id
  [ -f "$(state_file "$1")" ] || return 1
  jq -e --argjson id "$2" 'any(.decisions[]; .id == $id and .kind == "base-red")' "$(state_file "$1")" >/dev/null 2>&1
}

decide_write() { # run_dir id record. Caller holds the lock.
  jq -e --argjson id "$2" 'any(.decisions[]; .id == $id and .status == "waiting")' "$(state_file "$1")" >/dev/null \
    || state_die 6 "state.sh: decision $2 is not waiting ($(jq -r --argjson id "$2" \
         '[.decisions[] | select(.id == $id) | .status] | first // "no such decision"' "$(state_file "$1")"))"
  # Retry on a base-red park (#457): the parked tickets, still returned, go back
  # to queued with the note, like steering (no attempt used), and the park clears.
  state_apply "$1" "$STATE_JQ_DEFS"'
    . as $s0
    | ($s0.decisions[] | select(.id == $id)) as $dec
    | decide($id; $d; $now)
    | event({event: "decided", decision: $id, kind: $dec.kind,
             choice: $d.choice, by: $d.by}; $now)
    | if $d.choice == "retry" and $dec.kind == "base-red" and $s0.base_park != null then
        reduce ($s0.base_park | (.tickets // [.ticket])[] | select(. as $t | $s0.tickets[$t].status == "returned")) as $t (.;
          steered($t; $d.note; $now))
        | .base_park = null
      else . end' \
    --argjson id "$2" --argjson d "$3" --argjson now "$(state_now)"
}

# cmd_set_plan run_dir [--by NAME] (<ticket> expected_files [path...] | gates <gates-json>)
# (#700): the one way the Run chat changes a running plan's ticket fields, so
# nobody edits state.json by hand. Validates, writes under the run lock and logs
# one plan-set event with the old and new value, who asked (--by, default
# Artisan) and the writer pid that held the lock.
cmd_set_plan() {
  local run_dir="$1" by=Artisan t="" field= value=
  shift
  if [ "${1:-}" = --by ]; then
    [ -n "${2:-}" ] || usage
    by=$2
    shift 2
  fi
  [ $# -ge 1 ] || usage
  case "$1" in
    gates)
      [ $# -eq 2 ] || usage
      field=gates
      value=$(jq -c 'if type == "array" and all(.[]; type == "object" and (.kind == "slice" or .kind == "risk" or .kind == "end"))
                     then . else error("bad") end' <<<"$2" 2>/dev/null) \
        || state_die 2 "state.sh: gates is a JSON array of gate objects, each with kind slice, risk or end (references/state-file.md, plan.gates): $2"
      # The fields gate.sh needs for each kind (#733): a slice gate names its
      # slice or the ticket it comes after, a risk gate both after and tests.
      local missing=
      missing=$(jq -r 'to_entries[] | .key as $k | .value
        | if .kind == "slice" and .slice == null and .after == null then "gate slice-\($k + 1) needs slice or after"
          elif .kind == "risk" and (.after == null or ((.tests // []) | length) == 0) then "gate risk-\($k + 1) needs after and tests"
          else empty end' <<<"$value" | head -n 1)
      [ -z "$missing" ] \
        || state_die 2 "state.sh: $missing (references/state-file.md, plan.gates): $2"
      ;;
    *)
      state_is_uint "$1" \
        || state_die 2 "state.sh: set-plan changes a ticket's expected_files or the plan's gates, not $1"
      t=$1
      [ $# -ge 2 ] || usage
      field=$2
      shift 2
      [ "$field" = expected_files ] \
        || state_die 2 "state.sh: set-plan changes a ticket's expected_files or the plan's gates, not $field"
      value=$(jq -cn '$ARGS.positional' --args "$@")
      ;;
  esac
  state_require_run_dir "$run_dir"
  state_with_lock "$run_dir" set_plan_write "$run_dir" "$t" "$field" "$value" "$by"
}

# refuse_dropping_held_gates run_dir new-gates-json (#733): exits 6 when the new
# list drops a slice or risk gate whose review is open in review_gates, or that
# a queued ticket's gate_waits names. A gate's id is its kind and position
# (slice-<n>, as slice_gates builds it), so a gate kept only at another
# position is dropped too: the open review and the waiting ticket name the old
# id. Caller holds the lock.
refuse_dropping_held_gates() {
  local held=
  held=$(jq -r "$STATE_JQ_DEFS"'
    [. as $s
    | ($s | .plan.gates = $new | slice_gates) as $kept
    | $s | slice_gates[] | . as $g
    | select(any($kept[]; .id == $g.id and .kind == $g.kind and .slice == $g.slice) | not)
    | ([($s.review_gates // [])[] | select(.id == $g.id and .status == "open") | "its review is open"]
       + [$s.tickets | to_entries[] | select(any((.value.gate_waits // [])[]; .id == $g.id))
          | "ticket \(.key) waits on it"]) as $why
    | select($why != [])
    | "\($g.id) (\($g.slice)): \($why | join(", "))"] | join("; ")' \
    --argjson new "$2" "$(state_file "$1")")
  [ -z "$held" ] \
    || state_die 6 "state.sh: refusing to drop or move a gate that is still held; keep it at its place in the list: $held"
}

set_plan_write() { # run_dir ticket-or-empty field value-json by. Caller holds the lock.
  # The scope check under the lock, so a ticket the orchestrator just took out
  # of the plan is refused, not written back in.
  [ -z "$2" ] || require_in_scope "$1" "$2"
  [ "$3" != gates ] || refuse_dropping_held_gates "$1" "$4"
  state_apply "$1" "$STATE_JQ_DEFS"'
    (if $t == "" then [$f] else ["tickets", $t, $f] end) as $path
    | (.plan | getpath($path)) as $old
    | if $old == $new then .
      else .plan |= setpath($path; $new)
        | event({event: "plan-set", field: $f}
                + (if $t == "" then {} else {ticket: $t} end)
                + {old: $old, new: $new, by: $by, writer: $writer}; $now) end' \
    --arg t "$2" --arg f "$3" --argjson new "$4" --arg by "$5" \
    --argjson writer "$(state_writer_pid)" --argjson now "$(state_now)"
}

write_stdin() {
  local run_dir="$1" tmp=
  tmp=$(state_tmp "$run_dir")
  cat >"$tmp"
  state_commit "$run_dir" "$tmp"
}

[ $# -ge 1 ] || usage
cmd="$1"
shift

case "$cmd" in
  run-dir)
    [ $# -eq 1 ] || usage
    cmd_run_dir "$1"
    ;;
  init)
    [ $# -eq 2 ] || usage
    cmd_init "$1" "$2"
    ;;
  show)
    [ $# -eq 1 ] || usage
    state_require_run_dir "$1"
    cat "$(state_file "$1")"
    ;;
  lock)
    [ $# -ge 1 ] || usage
    mkdir -p "$1"
    state_lock "$1" "${2:-$PPID}"
    ;;
  unlock)
    [ $# -ge 1 ] || usage
    state_unlock "$1" "${2:-$PPID}"
    ;;
  write)
    [ $# -eq 1 ] || usage
    mkdir -p "$1"
    state_with_lock "$1" write_stdin "$1"
    ;;
  update)
    [ $# -ge 2 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$@"
    ;;
  wave-start)
    [ $# -eq 6 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$1" '
      .waves |= ((map(select(.wave != $w))) + [{
        wave: $w, started_at: $now, plugin_version: $pv,
        guardrails: {
          team: (if $team == "-" then null else $team end),
          product: (if $product == "-" then null else $product end),
          individual: (if $individual == "-" then null else $individual end)
        }
      }] | sort_by(.wave))' \
      --argjson w "$2" --argjson now "$(state_now)" --arg pv "$3" \
      --arg team "$4" --arg product "$5" --arg individual "$6"
    ;;
  dispatch)
    [ $# -ge 3 ] && [ $# -le 4 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" dispatch_ticket "$1" "$2" "$3" "${4:-}"
    ;;
  evidence)
    [ $# -eq 3 ] || usage
    state_require_run_dir "$1"
    jq -e . "$3" >/dev/null 2>&1 || state_die 1 "evidence is not JSON: $3"
    state_with_lock "$1" state_apply "$1" '
      if .tickets[$t] == null then error("ticket \($t) is not in the run") else . end
      | .tickets[$t].evidence = $ev[0]' \
      --arg t "$2" --slurpfile ev "$3"
    ;;
  merge)
    [ $# -eq 3 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$1" "$STATE_JQ_DEFS"'
      if .tickets[$t] == null then error("ticket \($t) is not in the run") else . end
      | merged($t; $sha)
      | event({event: "merge", ticket: $t, commit: $sha}; $now)' \
      --arg t "$2" --arg sha "$3" --argjson now "$(state_now)"
    ;;
  closed)
    [ $# -eq 2 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$1" "$STATE_JQ_DEFS"'
      if .tickets[$t] == null then error("ticket \($t) is not in the run") else . end
      | if .tickets[$t].tracker_closed == true then .
        else .tickets[$t].tracker_closed = true
             | event({event: "closed", ticket: $t}; $now) end' \
      --arg t "$2" --argjson now "$(state_now)"
    ;;
  event)
    [ $# -eq 2 ] || usage
    state_require_run_dir "$1"
    printf '%s' "$2" | jq -e 'type == "object" and (.event | type == "string")' >/dev/null 2>&1 \
      || state_die 1 "an event is a JSON object with an \"event\" string: $2"
    state_with_lock "$1" state_apply "$1" "$STATE_JQ_DEFS"'event($e; $now)' \
      --argjson e "$2" --argjson now "$(state_now)"
    ;;
  decision)
    [ $# -eq 2 ] || usage
    state_require_run_dir "$1"
    jq -e 'type == "object"' "$2" >/dev/null 2>&1 || state_die 1 "decision must be a JSON object: $2"
    state_with_lock "$1" state_apply "$1" '
      .decisions += [$d[0] + {id: ((.decisions | length) + 1), status: "waiting", at: $now}]' \
      --slurpfile d "$2" --argjson now "$(state_now)"
    ;;
  decide)
    [ $# -ge 3 ] || usage
    cmd_decide "$@"
    ;;
  cost)
    [ $# -eq 2 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$1" '
      .costs.orchestrator_usd += $usd
      | .costs.total_usd = (.costs.workers_usd + .costs.orchestrator_usd)' \
      --argjson usd "$2"
    ;;
  override)
    [ $# -eq 3 ] || usage
    state_require_run_dir "$1"
    state_with_lock "$1" state_apply "$1" "$CONFIG_JQ_DEFS"'
      .plan |= run_override($key; $value | parse_value)' \
      --arg key "$2" --arg value "$3"
    ;;
  set-plan)
    [ $# -ge 2 ] || usage
    cmd_set_plan "$@"
    ;;
  in-scope)
    [ $# -eq 2 ] || usage
    state_require_run_dir "$1"
    require_in_scope "$1" "$2"
    ;;
  -h | --help | help) usage ;;
  *) usage ;;
esac
