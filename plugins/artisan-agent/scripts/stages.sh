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
#   stages.sh estimate <run-dir> the estimated finish (#996) and what it rests
#                                on, two lines; nothing when no ticket is unmerged
#
# A ticket's stages come from the event log (references/state-file.md, "The
# event log"), in order:
#   queued              from the run's start (its `integration` event) or the
#                       ticket's `work-added` or `urgent-added`, and after a `failed` attempt
#                       that went back to the queue or a failed verdict
#   building            from `dispatch` to `result` (or `failed`)
#   hand_in_checks, worker_ci
#                       carved out of a finished attempt's building time by
#                       #549's seconds per stage (stage_seconds); a running
#                       worker shows as building until its record arrives
#   verifying           from `result` or `verify` to `verified`
#   waiting_for_gate    from a passing `verified` to its `merge-gate` or
#                       `merge-batch`: the merge queue, or behind the tickets in
#                       the gate (#978). A verdict that is neither pass nor fail
#                       stays verifying
#   in_gate             from `merge-gate` or `merge-batch` to `merge` (the CI
#                       wait, or the local suite)
#   waiting_on_review   after a `failed` that blocked the ticket; and an open
#                       ticket `blocked`, or `queued` behind a gate (gate_waits)
#                       is in it now
# A `returned` ticket's stage comes from the state instead (#978): waiting on a
# review at an open urgent gate, in the gate while merge_gate names it, waiting
# for the gate with a passing verdict for this attempt, else verifying.
# A ticket ends at `merge` or `closed`. Time in a stage is the gap to the
# ticket's next stage, or to now for its last.
#
# JSON shape:
#   {now, summary (the "Time by stage:" line), tickets: {<t>: {status, stage, since, minutes, waits_on, behind, tool_failures}},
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
# shellcheck source=lib/paths-lib.sh
. "$SCRIPT_DIR/lib/paths-lib.sh"

usage() { state_usage "$0"; }

# The stage definitions the view and the estimate share.
# shellcheck disable=SC2016
STAGES_DEFS='
  def stage_order: ["queued", "building", "hand_in_checks", "worker_ci", "verifying",
      "waiting_for_gate", "in_gate", "waiting_on_review"];
  def event_stage($t):
    if .event == "dispatch" then "building"
    elif .event == "result" or .event == "verify" then "verifying"
    elif .event == "verified" then
      {pass: "waiting_for_gate", fail: "queued"}[.verdict // "fail"] // "verifying"
    elif .event == "merge-gate" or .event == "merge-batch" then "in_gate"
    elif .event == "merge" or .event == "closed" then "done"
    # Back to the merge queue: a gate that gave no verdict or was abandoned,
    # the run unparked from CI, or a merge batch that left the ticket out.
    elif .event == "ci-wait" then (if .outcome == "infrastructure" or .outcome == "no-verdict" then "waiting_for_gate" else null end)
    elif .event == "merge-gate-abandoned" or .event == "unparked" then "waiting_for_gate"
    elif .event == "merge-batch-ended" then
      (if ((.left_out // []) + (.not_merged // []) | map(tostring) | index($t)) != null then "waiting_for_gate" else null end)
    elif .event == "failed" then (if (.next // "queued") == "queued" then "queued" else "waiting_on_review" end)
    elif .event == "work-added" or .event == "urgent-added" then "queued"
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
  def gate_tickets: [.ticket // empty] + (.tickets // []) | map(tostring) | unique;
  def in_merge_gate($t): (.merge_gate // null) | . != null and (gate_tickets | index($t)) != null;
  # Where the state puts a returned ticket (#978): events miss a red base, a
  # criteria change and a ticket returned by a repair. Null for any other.
  def returned_stage($t; $k):
    if $k.status != "returned" then null
    elif .urgent_gates[$t].status == "open" then "waiting_on_review"
    elif in_merge_gate($t) then "in_gate"
    elif $k.evidence.verdict == "pass" and $k.evidence.attempt == $k.attempts then "waiting_for_gate"
    else "verifying" end;
  # The stage an open ticket is in now, from its timeline and the state.
  def current_stage($t; $k; $last):
    held_stage($k) // returned_stage($t; $k) // (if $last == "done" then "queued" else $last end);
  # The tickets in the gate ahead of one that waits for it.
  def behind($stage):
    if $stage == "waiting_for_gate" and .merge_gate != null
    then .merge_gate | gate_tickets | map("#\(.)") | join(", ") else null end;
  def gate_issue($t):
    [(.review_gates // [])[], (.exception_gates // [])[]
     | select((.tickets // [.ticket]) | map(tostring) | index($t))
     | select(.status == "open" or .status == null or .status == "waiting")]
    + [.urgent_gates[$t] // empty | select(.status == "open")]
    | map(if .issue then "gate issue #\(.issue)" else "gate \(.id)" end) | first;
  def waits_on($t; $k; $stage):
    if $stage == "building" then (if $k.pid then "worker pid \($k.pid)" else "its worker" end)
    elif $stage == "verifying" then "the verifier"
    elif $stage == "waiting_for_gate" then
      (behind($stage) | if . == null then "the merge queue" else "behind \(.)" end)
    elif $stage == "in_gate" then
      ((.merge_gate // null) as $g
       | if in_merge_gate($t) then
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
'
# shellcheck disable=SC2016
STAGES_JQ="$STAGES_DEFS"'
  . as $s
  | ($s.events // []) as $ev
  | (first($ev[] | select(.event == "integration") | .at) // ($ev[0].at // $now)) as $runstart
  | [$s.plan.scope[] | tostring] as $scope
  | [$scope[] as $t | ($s.tickets[$t] // {}) as $k
     | (first($ev[] | select((.event == "work-added" or .event == "urgent-added") and ((.ticket | tostring) == $t)) | .at) // $runstart) as $start
     | ($s | timeline($t; $start; $now)) as $tl
     | ($k.status // "queued" | open_status) as $open
     | (($tl | last) as $l
        | if $open then $l + {stage: ($s | current_stage($t; $k; $l.stage))}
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
        cur: $cur, behind: (if $open then ($s | behind($cur.stage)) else null end), waits: (if $open then ($s | waits_on($t; $k; $cur.stage)) else null end)}] as $rows
  | ([$rows[].parts[] | to_entries[]] | group_by(.key)
     | map({key: .[0].key, value: (map(.value) | add)}) | from_entries) as $tot
  | {now: $now,
     tickets: ([$rows[] | select(.open)
       | {key: .ticket, value: {status, stage: .cur.stage, since: .cur.from,
          minutes: ((($now - .cur.from) / 60) | floor), waits_on: .waits, behind,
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

# The estimated finish (#996). A stage takes the median of its finished times
# in this run; building falls back to the ticket's plan estimate, and verifying
# and the gate, which the plan does not estimate, to nothing. A queued ticket
# starts after those it is held behind: its blockers, and the unmerged tickets
# ahead of it whose expected files it shares (as wave-width.sh holds it). The
# builds in one of Max Agents slots, and reaches the gate no sooner than the
# gate run going on ends; the end is the last ticket's. A ticket waiting on a
# review, and whatever it holds, is not counted.
# shellcheck disable=SC2016
ESTIMATE_JQ='
  def median: sort | if length == 0 then null
    else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 end;
  def mins: ((. + 30) / 60 | floor) | hm;
  # A timeline with the consecutive intervals of one stage joined.
  def joined: reduce .[] as $i ([];
    if length > 0 and last.stage == $i.stage then .[-1].to = $i.to else . + [$i] end);
  . as $s
  | ($s.events // []) as $ev
  | (first($ev[] | select(.event == "integration") | .at) // ($ev[0].at // $now)) as $runstart
  | [$s.plan.scope[] | tostring] as $scope
  | [$scope[] as $t | ($s.tickets[$t] // {}) as $k
     | ($s | timeline($t; $runstart; $now) | joined) as $tl
     | ($k.status // "queued") as $status
     | {t: $t, status: $status, open: ($status | open_status),
        stage: ($s | current_stage($t; $k; $tl | last.stage)),
        since: ($tl | last.from),
        # The last interval is still running, or is the end of the ticket.
        done: [$tl[:-1][] | {stage, seconds: (.to - .from)}],
        planned: ($s.plan.tickets[$t].expected.minutes | if . == null then null else . * 60 end)}] as $rows
  | ([$rows[].done[]] | group_by(.stage)
     | map({key: .[0].stage, value: (map(.seconds) | median)}) | from_entries) as $med
  | [$rows[] | select(.open)] as $open
  | select($open | length > 0)
  | ($med.verifying // 0) as $v | ($med.in_gate // 0) as $g
  # The gate run going on now, which a ticket waiting for the gate sits behind.
  | ([$open[] | select(.stage == "in_gate") | [$g - ($now - .since), 0] | max] | max // 0) as $ahead
  | def build: $med.building // .planned // 0;
    def build_left:
      if .stage == "queued" then build
      elif .stage == "building" then [build - ($now - .since), 0] | max
      else 0 end;
    # When a ticket starting $start seconds from now is merged.
    def merged_at($start):
      if .stage == "waiting_for_gate" then $ahead + $g
      elif .stage == "in_gate" then [$g - ($now - .since), 0] | max
      else (if .stage == "verifying" then [$v - ($now - .since), 0] | max else $v end) as $check
        | ([$start + build_left + $check, $ahead] | max) + $g
      end;
    def files: $s.plan.tickets[.].expected_files // null;
    def needs: . as $t
      | [($s.tickets[$t].blockers_waiting // [] | .[].number | tostring),
         ($s.plan.tickets[$t].blocked_by // [] | .[] | tostring
          | select(. as $b | any($open[]; .t == $b)))] | unique;
    # The tickets that can finish, each after those that hold it: the started
    # ones, then the queued ones as their blockers are placed.
    def held_by($other): . as $t
      | $other | select(. as $o | dispatch_overlap($t | files; $o | files; [$s] | one_entry_files) != null);
    # A started ticket that waits on a review still holds those sharing its files.
    ([$open[] | select(.stage == "waiting_on_review" and .status != "queued" and .status != "blocked") | .t]) as $stuck
  | def order: . as $done
      | ([$open[] | select(.stage == "queued") | .t | select(. as $t | $done | index($t) | not)
          | select(needs - $done == [] and ([held_by($stuck[])] == []))] | first) as $next
      | if $next == null then $done else $done + [$next] | order end;
    ([$open[] | select(.stage != "queued" and .stage != "waiting_on_review") | .t] | order) as $order
  | ($s.plan.max_agents // 5) as $max
  # slots: when each of the Max Agents slots is free, soonest first.
  | (reduce $order[] as $t ({slots: [range($max) | 0], done: {}};
       . as $acc | first($open[] | select(.t == $t)) as $row
       | (if $row.stage != "queued" then []
          else ($t | needs) + [($acc.done | keys_unsorted[]) as $o | $t | held_by($o)]
          end) as $held
       | ([$held[] | $acc.done[.].end] | max // 0) as $ready
       | ([$held[] | $acc.done[.].chain] | max_by(length)) as $chain
       | ($row | build_left) as $b
       | (if $row.stage == "queued" then [$acc.slots[0], $ready] | max else 0 end) as $start
       | .done[$t] = {end: ($row | merged_at($start)), chain: (($chain // []) + [$t])}
       | if $b > 0 then .slots = (.slots[1:] + [$start + $b] | sort) else . end)
     | .done) as $at
  | [$open[] | select(.t as $t | $order | index($t))] as $counted
  | (($open | length) - ($counted | length)) as $waiting
  | [$counted[] | select($med.building == null and .planned == null
       and (.stage == "queued" or .stage == "building")) | "#\(.t)"] as $blind
  | ("\($counted | length) ticket\(if ($counted | length) == 1 then "" else "s" end) left"
       + (if $waiting > 0 then " (\($waiting) more waiting on a review or a blocker, not counted)" else "" end)) as $left
  | if ($counted | length) == 0 then
      "Estimated finish: none while every unmerged ticket waits on a review or a blocker",
      "Based on: \($left); Max Agents \($max)"
    elif ($blind | length) > 0 then
      "Estimated finish: unknown (no build history and no plan estimate for \($blind | join(", ")))",
      "Based on: \($left); Max Agents \($max)"
    else
      ([$at[].end] | max | floor) as $rem
    | ($at | [.[].chain] | max_by(length)) as $chain
    | ($now + $rem) as $end
    | (if ($end | strflocaltime("%F")) == ($now | strflocaltime("%F")) then "%H:%M" else "%a %H:%M" end) as $fmt
    | ([["verify", $med.verifying], ["merge gate", $med.in_gate]]) as $late
    | ([(if $med.building != null then "build \($med.building | mins)" else empty end),
        ($late[] | select(.[1] != null) | "\(.[0]) \(.[1] | mins)")]
       | if length > 0 then "median \(join(", ")) (observed)" else null end) as $seen
    | ([$late[] | select(.[1] == null) | .[0]]) as $none
    | "Estimated finish: \($end | strflocaltime($fmt)) (in \($rem | mins))",
      "Based on: " + ([$seen,
         (if $med.building != null then null
          else "build from the plan\u0027s estimates (no build history)" end),
         (if $none == [] then null else "no \($none | join(" or ")) history, not counted" end),
         $left,
         "Max Agents \($max)",
         (if ($chain | length) > 1 then "longest chain \($chain | map("#\(.)") | join(" → "))"
          else "no ticket held behind another" end)]
        | map(select(. != null)) | join("; "))
    end'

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

# The "Slow" section (#907): why the run is slow, a line per cause; nothing
# when nothing is. Failed attempts with one cause share a line. A worker's
# suite run is listed past SLOW_SUITE_SECONDS, an urgent ticket once queued
# past SLOW_URGENT_SECONDS: the orchestrator's longest wait between two sweeps
# (wait-any.sh --timeout 570).
SLOW_SUITE_SECONDS=600
SLOW_URGENT_SECONDS=570

# shellcheck disable=SC2016
SLOW_JQ='
  def cause:
    (.reason // "no reason recorded") as $r
    | if $r == "past deadline; stopped" then "deadline"
      elif ($r | test("without a result")) then "no result"
      elif .kind == "ci" then
        [.ci.failing_tests.tests[]? | [.where, .name] | map(select(. != null)) | join(" ")] as $n
        | if ($n | length) == 0 then "red suite with 0 failed tests named"
          else "red suite (\($n | unique | join(", ")))" end
      else $r | split("\n")[0] end;
  . as $s
  | [.plan.scope[] | tostring] as $scope
  | ([$scope[] as $t | $s.tickets[$t].failures[]? | {t: $t, attempt, cause: cause}]
     | reduce .[] as $f ([]; (map(.cause) | index($f.cause)) as $i
         | if $i == null then . + [{cause: $f.cause, of: [$f]}] else .[$i].of += [$f] end)
     | .[] | "failed, \(.cause): " + (.of | map("#\(.t) (attempt \(.attempt))") | join(", "))),
    ([$scope[] as $t
      | select(any($s.tickets[$t].verifications[]?;
          .stopped_at_deadline == true or ((.reason // "") | test("failed deadline")))) | "#\($t)"]
     | select(length > 0) | "verifier stopped at its deadline: " + join(", ")),
    ($suites[] | ($s.tickets[.ticket] // {}) as $k
     | select($k.status == "in_flight" and $k.attempts == .attempt and $now - .started > $suite_after)
     | "full suite running: #\(.ticket) for \(($now - .started) / 60 | floor)m"),
    ($scope[] as $t | $view[0].tickets[$t] as $v
     | select($s.tickets[$t].urgent == true and $v.stage == "queued" and $now - $v.since > $urgent_after)
     | "urgent, not dispatched: #\($t) for \($v.minutes)m"),
    ($requests[] | (.ticket | tostring) as $t
     | select(($scope | index($t)) == null and .at != null and $now - .at > $urgent_after)
     | "urgent, not dispatched: #\($t) for \(($now - .at) / 60 | floor)m")'

# The suite runs going on now, from the marks their runs keep in the run folder
# (lib/suite-mark-lib.sh): a {ticket, attempt, started} line each. A mark whose
# process is gone is left out.
running_suites() { # run-dir
  local f= started= pid= name=
  for f in "$1"/suite-running/*.*; do
    [ -f "$f" ] && read -r started pid <"$f" || continue
    kill -0 "$pid" 2>/dev/null || continue
    name=${f##*/}
    jq -nc --arg t "${name%.*}" --argjson n "${name##*.}" --argjson s "$started" \
      '{ticket: $t, attempt: $n, started: $s}'
  done
}

slow_lines() { # run-dir view-json
  local f= files=()
  for f in "$1"/levers/urgent-*.json; do [ -f "$f" ] && files+=("$f"); done
  jq -r --argjson now "$(state_now)" --slurpfile view <(printf '%s' "$2") \
    --slurpfile suites <(running_suites "$1") --slurpfile requests <(cat ${files[@]+"${files[@]}"} </dev/null) \
    --argjson suite_after "$SLOW_SUITE_SECONDS" --argjson urgent_after "$SLOW_URGENT_SECONDS" \
    "$SLOW_JQ" "$1/state.json"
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
  estimate)
    [ -f "$run_dir/state.json" ] || { echo "stages.sh: no state file at $run_dir/state.json" >&2; exit 4; }
    jq -r --argjson now "$(state_now)" "$LABEL_JQ$PATHS_JQ$STAGES_DEFS$ESTIMATE_JQ" "$run_dir/state.json"
    ;;
  status)
    view=$(view_json "$run_dir")
    jq -r .summary <<<"$view"
    jq -r "$LABEL_JQ"'.tickets | to_entries | select(length > 0)
      | "", "| Ticket | Stage | Minutes | Waits on | Tool failures |", "|---|---|---|---|---|",
        (.[] | "| #\(.key) | \(.value.stage | stage_name) | \(.value.minutes) | \(.value.waits_on) | \(.value.tool_failures) |")' <<<"$view"
    slow=$(slow_lines "$run_dir" "$view")
    [ -z "$slow" ] || printf '\nSlow:\n%s\n' "$(sed 's/^/- /' <<<"$slow")"
    ;;
  *) usage ;;
esac
