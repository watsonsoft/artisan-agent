#!/usr/bin/env bash
# Wave width: which frontier tickets the orchestrator dispatches now. The
# width is the smallest of Max Agents (less what is in flight), the ready
# tickets, and the tickets whose expected file sets overlap no ticket being
# worked. The rules:
# ${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/parallel-waves.md.
#
# Usage:
#   wave-width.sh pick <run-dir>
#       the tickets to dispatch now, one per line, from the frontier the
#       reconciler last stored, in its order. Each ticket held back gets one
#       line on stderr: "held #<t>: <why>". A pending urgent ticket
#       (lever.sh urgent) comes first while the one extra slot above Max
#       Agents is free: it is never on the frontier and takes no Max Agents
#       slot (references/run-levers.md, #205). Another waiting for that slot
#       is held: "held #<t>: the urgent slot is taken by #<u>".
#   wave-width.sh check <run-dir> <ticket>
#       0 when the ticket may be dispatched now; 10, with the reason on
#       stderr, when its expected files overlap a ticket being worked: in
#       flight, or returned and not yet merged. A ticket that merged, is
#       blocked or waits at a gate, or failed and waits to retry, holds
#       nothing (#708). wave.sh dispatch calls it.
#
# A ticket's expected file set is plan.tickets.<t>.expected_files: paths from
# the repo root, a path ending in "/" meaning everything under it. Two sets
# overlap when a path in one equals, or lies under a directory in, the other.
# A ticket with no expected_files is assumed to overlap everything, so it
# runs alone in its wave rather than risk merge rework.
#
# Exit status: 0 ok, 1 error, 2 usage, 10 overlap (check).
#
# Portable to bash 3.2 (macOS) and Linux. Needs jq.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/paths-lib.sh
. "$SCRIPT_DIR/lib/paths-lib.sh"
state_require_jq

usage() { state_usage "$0"; }

# jq: for a candidate ticket, the first ticket in the way: {ticket, why} or
# null.
WIDTH_JQ="$STATE_JQ_DEFS$PATHS_JQ"'
  def files($t): .plan.tickets[$t].expected_files // null;
  # The tickets being worked, which hold the candidate back (#708): in flight,
  # or returned (being verified or merged) and not parked on a red base.
  # One merged, blocked (at a gate), parked, or failed and waiting to retry
  # holds nothing, whatever its wave.
  def peers($t):
    ((.base_park // null) | if . == null then [] else (.tickets // [.ticket]) end) as $parked
    | [.tickets | to_entries[] | select(.key != $t)
       | .key as $k
       | select(.value.status == "in_flight"
                or (.value.status == "returned" and (any($parked[]; . == $k) | not)))
       | .key];
  # Urgent tickets (lever.sh urgent) still to dispatch, and the one holding
  # the extra slot above Max Agents (null while it is free).
  def urgent_pending: [.tickets | to_entries[]
    | select(.value.urgent == true and .value.status == "queued") | .key];
  def urgent_holder: first(.tickets | to_entries[]
    | select(.value.urgent == true and .value.status == "in_flight") | .key) // null;
  def in_the_way($t; $others):
    . as $s
    | first($others[] as $o | paths_overlap($s | files($t); $s | files($o)) as $hit
            | select($hit != null)
            | {ticket: $o,
               why: (if $hit == "unknown"
                     then "#\(if ($s | files($t)) == null then $t else $o end) declares no expected_files"
                     else "both expect \($hit)" end)}) // null;
'

cmd_check() {
  local file="$1" t="$2" hit=
  hit=$(jq -r --arg t "$t" "$WIDTH_JQ"'
    in_the_way($t; peers($t)) | if . == null then "" else "overlaps #\(.ticket): \(.why)" end' "$file")
  [ -z "$hit" ] || state_die 10 "wave-width.sh: #$t can't be dispatched now: it $hit"
}

cmd_pick() {
  local file="$1"
  jq -r "$WIDTH_JQ"'
    . as $s
    | ($s.plan.max_agents // 5) as $max
    | ([$s.tickets[] | select(.status == "in_flight" and ((.urgent // false) | not))] | length) as $busy
    | reduce ($s.frontier // [])[] as $t ({picked: [], held: []};
        if ($s.tickets[$t].status // "") != "queued" then .
        elif ((.picked | length) + $busy) >= $max then
          .held += ["held #\($t): no free slot (Max Agents \($max), \($busy) in flight)"]
        else .picked as $p | ($s | in_the_way($t; peers($t) + $p)) as $hit
          | if $hit == null then .picked += [$t]
            else .held += ["held #\($t): overlaps #\($hit.ticket): \($hit.why)"] end
        end)
    | ($s | urgent_holder) as $holder
    | ($s | urgent_pending) as $urgent
    | (if $holder == null then $urgent[0:1] else [] end) as $go
    | ($urgent[($go | length):] | map("held #\(.): the urgent slot is taken by #\($holder // $go[0])")) as $wait
    | (($go + .picked)[] | "pick " + .), (($wait + .held)[] | "held " + .)' "$file" \
  | while IFS= read -r line; do
      case "$line" in
        "pick "*) printf '%s\n' "${line#pick }" ;;
        "held "*) printf '%s\n' "${line#held }" >&2 ;;
      esac
    done
}

[ $# -ge 2 ] || usage
cmd=$1
state_require_run_dir "$2"
FILE=$(state_file "$2")
state_valid_file "$FILE" || state_die 1 "wave-width.sh: $(state_version_message "$FILE")"
case "$cmd" in
  pick) [ $# -eq 2 ] || usage; cmd_pick "$FILE" ;;
  check) [ $# -eq 3 ] || usage; cmd_check "$FILE" "$3" ;;
  *) usage ;;
esac
