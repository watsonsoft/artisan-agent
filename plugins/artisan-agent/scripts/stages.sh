#!/usr/bin/env bash
# The status view (#710): where each ticket of a run is, how long it has been
# there and what it waits on, and the run's time so far by stage. Read-only on
# the state file: it takes no lock.
#
# Usage:
#   stages.sh json <run-dir>     the view as JSON (below)
#   stages.sh status <run-dir>   the view as `wave.sh status` prints it: the
#                                summary line, then a table of the open tickets
#   stages.sh summary <run-dir>  the summary line alone
#
# A ticket's stages come from the event log (references/state-file.md, "The
# event log"), in order:
#   queued              from the run's start (its `integration` event) or the
#                       ticket's `work-added`, and after a `failed` attempt
#                       that went back to the queue or a failed verdict
#   building            from `dispatch` to `result` (or `failed`)
#   hand_in_checks, worker_ci
#                       carved out of a finished attempt's building time by
#                       #549's seconds per stage (stage_seconds); a running
#                       worker shows as building until its record arrives
#   verifying           from `result` or `verify` to `verified`
#   waiting_for_gate    from a passing `verified` to its `merge-gate` or
#                       `merge-batch`: the merge queue
#   in_gate             from `merge-gate` or `merge-batch` to `merge` (the CI
#                       wait, or the local suite)
#   waiting_on_review   after a `failed` that blocked the ticket; and an open
#                       ticket `blocked`, or `queued` behind a gate (gate_waits)
#                       is in it now
# A ticket ends at `merge` or `closed`. Time in a stage is the gap to the
# ticket's next stage, or to now for its last.
#
# JSON shape:
#   {now, summary (the "Time by stage:" line), tickets: {<t>: {status, stage, since, minutes, waits_on, tool_failures}},
#    totals_seconds: {<stage>: seconds}, totals_minutes: {<stage>: minutes},
#    first_attempt: {judged, passed, share}, tool_failures: N,
#    tool_failures_by_ticket: {<t>: N}}
# `tickets` holds the open tickets only (queued, in_flight, returned, blocked);
# totals and tool failures cover every ticket in scope. first_attempt: of the
# tickets whose first attempt a verifier judged, how many it passed (the
# attempt's first verdict). tool_failures: the tool calls a headless worker was
# denied (its exit record's permission_denials, #187) plus each hand-in whose
# suite host did not answer (tests.full_suite ran false, "did not answer"),
# per ticket over its attempts.
#
# ARTISAN_NOW (epoch seconds) stands in for the clock, as in state-lib.sh.
#
# Exit status: 0 ok, 2 usage, 4 no state file.
#
# Portable to bash 3.2 (macOS) and Linux. Needs jq.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"

usage() { state_usage "$0"; }

# shellcheck disable=SC2016
STAGES_JQ='
  def stage_order: ["queued", "building", "hand_in_checks", "worker_ci", "verifying",
      "waiting_for_gate", "in_gate", "waiting_on_review"];
  def event_stage($t):
    if .event == "dispatch" then "building"
    elif .event == "result" or .event == "verify" then "verifying"
    elif .event == "verified" then (if .verdict == "pass" then "waiting_for_gate" else "queued" end)
    elif .event == "merge-gate" or .event == "merge-batch" then "in_gate"
    elif .event == "merge" or .event == "closed" then "done"
    # Back to the merge queue: a gate that gave no verdict or was abandoned,
    # the run unparked from CI, or a merge batch that left the ticket out.
    elif .event == "ci-wait" then (if .outcome == "infrastructure" or .outcome == "no-verdict" then "waiting_for_gate" else null end)
    elif .event == "merge-gate-abandoned" or .event == "unparked" then "waiting_for_gate"
    elif .event == "merge-batch-ended" then
      (if ((.left_out // []) + (.not_merged // []) | map(tostring) | index($t)) != null then "waiting_for_gate" else null end)
    elif .event == "failed" then (if (.next // "queued") == "queued" then "queued" else "waiting_on_review" end)
    elif .event == "work-added" then "queued"
    else null end;
  def concerns($t): (.ticket // null | tostring) == $t or ((.tickets // []) | map(tostring) | index($t)) != null;
  def open_status: . == "queued" or . == "in_flight" or . == "returned" or . == "blocked";
  # The stages a ticket went through: [{stage, from, to, attempt}], the last
  # open to now unless it ended.
  def timeline($t; $start; $now):
    ([.events // [] | .[] | select(concerns($t)) | event_stage($t) as $s | select($s != null)
      | {stage: $s, from: .at, attempt: (.attempt // null)}]
     | (map(.stage) | index("done")) as $d | if $d == null then . else .[:$d + 1] end) as $evs
    | ([{stage: "queued", from: $start, attempt: null}] + $evs
       | if ($evs | length) > 0 and $evs[0].stage == "queued" then .[1:] else . end) as $iv
    | [range(0; $iv | length) as $i | $iv[$i]
       + {to: (if $i + 1 < ($iv | length) then $iv[$i + 1].from
               elif $iv[$i].stage == "done" then $iv[$i].from else $now end)}];
  # What an open ticket is held by now, from the state where the events
  # cannot say: a blocked ticket or one behind a gate waits on a review.
  def held_stage($k):
    if $k.status == "blocked" or ($k.status == "queued" and ($k.gate_waits // []) != []) then "waiting_on_review"
    else null end;
  def gate_issue($t):
    [(.review_gates // [])[], (.exception_gates // [])[]
     | select((.tickets // [.ticket]) | map(tostring) | index($t))
     | select(.status == "open" or .status == null or .status == "waiting")]
    | map(if .issue then "gate issue #\(.issue)" else "gate \(.id)" end) | first;
  def waits_on($t; $k; $stage):
    if $stage == "building" then (if $k.pid then "worker pid \($k.pid)" else "its worker" end)
    elif $stage == "verifying" then "the verifier"
    elif $stage == "waiting_for_gate" then "the merge queue"
    elif $stage == "in_gate" then
      ((.merge_gate // null) as $g
       | if $g != null and ([$g.ticket // empty] + ($g.tickets // []) | map(tostring) | index($t)) then
           # The run URL once the gate has it, else the gate workflow
           # runs on the gate branch: a link to the run before its id is known.
           ($g.url // (if ($g.mode // "") != "ci" then "the local suite"
                       elif $g.workflow and $g.branch and .repo then
                         "https://github.com/\(.repo)/actions/workflows/\($g.workflow)?query=branch%3A\($g.branch | @uri)"
                       else "CI run of \($g.workflow // "the gate workflow") on \($g.branch // "its branch")" end))
         else "the merge gate" end)
    elif $stage == "waiting_on_review" then
      (gate_issue($t)
       // ($k.gate_waits // [] | map("\(.kind) gate \(.slice)") | join(", ") | select(. != ""))
       // ([.decisions[]? | select(.status == "waiting" and ((.ticket // null) | tostring) == $t) | "decision \(.id)"] | first)
       // ($k.blocked_reason // "the Artisan"))
    elif ($k.blockers_waiting // []) != [] then ($k.blockers_waiting | map("#\(.number)") | join(", "))
    else "a free slot" end;
  . as $s
  | ($s.events // []) as $ev
  | (first($ev[] | select(.event == "integration") | .at) // ($ev[0].at // $now)) as $runstart
  | [$s.plan.scope[] | tostring] as $scope
  | [$scope[] as $t | ($s.tickets[$t] // {}) as $k
     | (first($ev[] | select(.event == "work-added" and ((.ticket | tostring) == $t)) | .at) // $runstart) as $start
     | ($s | timeline($t; $start; $now)) as $tl
     | ($k.status // "queued" | open_status) as $open
     | (($tl | last) as $l
        | if $open then $l + {stage: (held_stage($k) // (if $l.stage == "done" then "queued" else $l.stage end))}
          else $l end) as $cur
     | ($tl[:-1] + [$cur]) as $tl
     # Each attempt'\''s build time split by its seconds per stage (#549).
     | [$tl[] | (.to - .from) as $d
        | if .stage == "building" and .attempt != null then
            (($k.stage_seconds // {})[.attempt | tostring] // {}) as $ss
            | ([$ss.hand_in_checks // 0, $d] | min) as $h
            | ([$ss.worker_ci // 0, $d - $h] | min) as $c
            | {building: ($d - $h - $c)}
              + (if $h > 0 then {hand_in_checks: $h} else {} end)
              + (if $c > 0 then {worker_ci: $c} else {} end)
          elif .stage == "done" then {}
          else {(.stage): $d} end] as $parts
     | {ticket: $t, status: ($k.status // "queued"), open: $open, parts: $parts,
        cur: $cur, waits: (if $open then ($s | waits_on($t; $k; $cur.stage)) else null end)}] as $rows
  | ([$rows[].parts[] | to_entries[]] | group_by(.key)
     | map({key: .[0].key, value: (map(.value) | add)}) | from_entries) as $tot
  | {now: $now,
     tickets: ([$rows[] | select(.open)
       | {key: .ticket, value: {status, stage: .cur.stage, since: .cur.from,
          minutes: ((($now - .cur.from) / 60) | floor), waits_on: .waits,
          tool_failures: ($tf[.ticket] // 0)}}] | from_entries),
     totals_seconds: ([stage_order[] as $k | select($tot[$k] != null) | {key: $k, value: $tot[$k]}] | from_entries),
     totals_minutes: ([stage_order[] as $k | select($tot[$k] != null) | {key: $k, value: (($tot[$k] / 60) | floor)}] | from_entries),
     first_attempt: ([$scope[] as $t | first($ev[] | select(.event == "verified" and (.ticket | tostring) == $t and (.attempt // 1) == 1)) | .verdict]
       | {judged: length, passed: (map(select(. == "pass")) | length)}
       | . + {share: (if .judged > 0 then ((.passed / .judged * 100 | round) / 100) else null end)}),
     tool_failures: ([$tf[]] | add // 0),
     tool_failures_by_ticket: ($tf | with_entries(select(.value > 0)))}
  | .summary = "Time by stage: " + ([.totals_minutes | to_entries[] | "\(.key | stage_name) \(.value | hm)"]
      | if length == 0 then "nothing yet" else join(", ") end)'

# Tool failures a worker worked around, per ticket: the exit records'
# permission denials and the hand-ins whose suite host did not answer.
tool_failures() { # run-dir
  local f= files=()
  for f in "$1"/results/*.exit.json "$1"/results/*.result.json; do
    [ -f "$f" ] && files+=("$f")
  done
  [ ${#files[@]} -gt 0 ] || { echo '{}'; return 0; }
  jq -n '[inputs | objects
      | {t: (.ticket // null | tostring),
         n: ((.permission_denials // 0 | if type == "array" then length elif type == "number" then . else 0 end)
             + ([.tests | objects | .full_suite | objects
                 | select(.ran == false and ((.why // "") | test("did not answer")))] | length))}
      | select(.t != "null")]
    | group_by(.t) | map({key: .[0].t, value: (map(.n) | add)}) | from_entries' "${files[@]}" 2>/dev/null || echo '{}'
}

view_json() { # run-dir
  local file="$1/state.json"
  [ -f "$file" ] || { echo "stages.sh: no state file at $file" >&2; exit 4; }
  jq --argjson now "$(state_now)" --argjson tf "$(tool_failures "$1")" "$LABEL_JQ$STAGES_JQ" "$file"
}

# shellcheck disable=SC2016
LABEL_JQ='def stage_name: {queued: "queued", building: "building", hand_in_checks: "hand-in checks",
    worker_ci: "worker CI", verifying: "verifying", waiting_for_gate: "waiting for the gate",
    in_gate: "in the gate", waiting_on_review: "waiting on a review"}[.] // .;
  def hm: if . >= 60 then "\(. / 60 | floor)h\(. % 60)m" else "\(.)m" end;'


[ $# -eq 2 ] || usage
cmd=$1
run_dir=$2
case "$cmd" in
  json) view_json "$run_dir" ;;
  summary) view_json "$run_dir" | jq -r .summary ;;
  status)
    view=$(view_json "$run_dir")
    jq -r .summary <<<"$view"
    jq -r "$LABEL_JQ"'.tickets | to_entries | select(length > 0)
      | "", "| Ticket | Stage | Minutes | Waits on | Tool failures |", "|---|---|---|---|---|",
        (.[] | "| #\(.key) | \(.value.stage | stage_name) | \(.value.minutes) | \(.value.waits_on) | \(.value.tool_failures) |")' <<<"$view"
    ;;
  *) usage ;;
esac
