#!/usr/bin/env bash
# The reconciler: bring the state file into line with git and the tracker,
# then recompute the frontier from them, never from the plan's waves.
# Field meanings: ${CLAUDE_PLUGIN_ROOT}/references/state-file.md
#
# Usage: reconcile.sh <run-dir>
#
# A new orchestrator runs this before anything else. It:
#   1. marks merged every ticket in scope whose branch was merged into the
#      integration branch (with --no-ff, so the merge commit is on its
#      first-parent line), recording that merge commit; git is the fact, the
#      state file only a claim. Never an urgent ticket (end-gate.sh
#      urgent-finish records it merged), nor one whose branch is still at its
#      base (#206);
#   2. runs the sweep (sweep.sh) over in-flight tickets and findings;
#   3. reads each ticket in scope from the tracker (gh api): open or closed,
#      labels, and its native blocked-by list;
#   4. marks closed any queued ticket the tracker has closed without a merge,
#      and records as a Human check (tickets.<t>.human_check.for) every
#      ticket whose body carries the marker (references/human-checks.md);
#   5. writes the frontier: queued tickets, open on the tracker, not labelled
#      ready-for-human, not a Human check and not held for the Artisan
#      (human.sh), whose blockers are all merged into the integration
#      branch (blockers in the run) or closed (blockers outside it), the
#      tracker's native blockers and those set in the state's
#      tickets.<t>.blocked_by alike (#470); a Human
#      check in the run is never waited on as a blocker. Higher
#      plan.tickets.<t>.priority first (a ticket added mid-run, lever.sh add),
#      then by number; an urgent ticket is never on it (it dispatches at once).
# Prints the frontier, one ticket per line. Running it again on the same git
# and tracker state changes nothing. The run folder must sit at
# <checkout>/.artisan-agent/runs/<run-id>.
#
# Exit status: 0 ok, 1 error (including a failed tracker read: git's merges
# and the sweep are kept, the frontier is not recomputed and must not be
# used), 2 usage, 3 the lock is held by another live process.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
state_require_jq

[ $# -eq 1 ] || state_usage "$0"
RUN_DIR=$(cd "$1" && pwd)
state_require_run_dir "$RUN_DIR"
REPO_DIR=$(cd "$RUN_DIR/../../.." && pwd)

# merge_commit_for integration branch: the first commit on the integration
# branch's first-parent line that contains the ticket branch's tip.
merge_commit_for() {
  local integration="$1" tip="$2" c=
  local commits=
  commits=$(git -C "$REPO_DIR" rev-list --first-parent --reverse "$integration")
  for c in $commits; do
    if git -C "$REPO_DIR" merge-base --is-ancestor "$tip" "$c"; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

reconcile() {
  local file= tmp= repo= integration= first_parent= t= branch= tip= sha= issue= blockers= tracker=
  local rows= row= status= urgent= base= merged_here= scope= responses=
  file=$(state_file "$RUN_DIR")
  tmp=$(state_tmp "$RUN_DIR")
  cp "$file" "$tmp"

  step() { state_step "$tmp" "$@"; }

  # Tickets added to the scope after approval get an entry.
  step "$STATE_JQ_DEFS"'reduce .plan.scope[] as $t (.;
          if .tickets[$t] == null then .tickets[$t] = new_ticket($t) else . end)'

  # One read for the loop below (#185): a row per ticket in scope, its
  # fields split by \x1f. A merge step changes only its own ticket, so each
  # ticket's row is what a read just before its turn would give; one in the
  # scope twice is merged once (merged_here), as a re-read would show.
  state_fields "$tmp" repo integration rows -- '[.repo, .integration.branch,
    (. as $s | [$s.plan.scope[] | tostring as $t | $s.tickets[$t] as $k
      | [$t, ($k.status | tostring), ($k.urgent // false | tostring), ($k.branch | tostring), ($k.base // "" | tostring)]
      | join("\u001f") + "\n"] | add // "")]'

  # Git: what is merged into the integration branch.
  if git -C "$REPO_DIR" rev-parse -q --verify "refs/heads/$integration" >/dev/null; then
    first_parent=$(git -C "$REPO_DIR" rev-list --first-parent "$integration")
    while IFS=$'\x1f' read -r t status urgent branch base; do
      [ -n "$t" ] || continue
      [ "$status" = "merged" ] && continue
      case " $merged_here " in *" $t "*) continue ;; esac
      # An urgent ticket branches from main and ships on its own PR to main;
      # end-gate.sh urgent-finish records it merged, never this check (#206).
      [ "$urgent" = "true" ] && continue
      tip=$(git -C "$REPO_DIR" rev-parse -q --verify "refs/heads/$branch" 2>/dev/null) || continue
      # A branch still at the commit it was dispatched from holds no work of
      # the ticket's, wherever the integration branch reaches that commit.
      [ "$tip" = "$base" ] && continue
      # A branch still sitting on the integration line (dispatched, nothing
      # merged yet) is not merged work; a merged ticket comes in through a
      # --no-ff merge commit, so its tip is off the first-parent line.
      case "$first_parent" in *"$tip"*) continue ;; esac
      sha=$(merge_commit_for "$integration" "$tip") || continue
      step "$STATE_JQ_DEFS"'merged($t; $sha)
        | event({event: "merge", ticket: $t, commit: $sha, source: "reconcile"}; $now)' \
        --arg t "$t" --arg sha "$sha" --argjson now "$(state_now)"
      merged_here="$merged_here $t"
    done <<<"$rows"
  fi

  state_commit "$RUN_DIR" "$tmp"

  # The sweep, under this call's lock, after git: a worker whose branch is
  # already merged is not a failed attempt.
  ARTISAN_WRITER_PID=$(state_writer_pid) "$SCRIPT_DIR/sweep.sh" "$RUN_DIR" --no-guard || return $?
  cp "$file" "$tmp"

  # Tracker: state, labels and blockers for every ticket in scope. The
  # responses carry whole issue bodies and the map grows with the scope, so
  # both reach jq on stdin, never as an argument (Linux refuses one over
  # 128 KiB: #208).
  # Every ticket's two responses are read first, then made into the map in
  # one jq call (#185), a line per ticket as before.
  scope=$(jq -r '.plan.scope[]' "$tmp")
  responses=
  for t in $scope; do
    issue=$(gh api "repos/$repo/issues/$t") || { rm -f "$tmp"; state_die 1 "reconcile: could not read #$t from the tracker"; }
    blockers=$(gh api "repos/$repo/issues/$t/dependencies/blocked_by") \
      || { rm -f "$tmp"; state_die 1 "reconcile: could not read blockers of #$t from the tracker"; }
    responses=$responses$(printf '%s\n%s\n' "$issue" "$blockers")$'\n'
  done
  tracker=
  # shellcheck disable=SC2086 # the scope's tickets are words
  [ -z "$scope" ] || tracker=$(printf '%s' "$responses" | jq -cn '
    $ARGS.positional[] as $t | input as $i | input as $b
      | {($t): {
        state: ($i.state | ascii_downcase),
        labels: [$i.labels[]? | (.name? // .)],
        human_check_for: ([($i.body // "") | capture("<!-- artisan-agent:human-check-for #(?<a>[0-9]+) -->")?] | .[0].a // null),
        blocked_by: [$b[]? | {number: (.number | tostring), state: (.state | ascii_downcase)}]
      }}' --args $scope)$'\n'
  # A blocker set in the run state (tickets.<t>.blocked_by, #470) that is
  # outside the run: its tracker state is read once, under the key "ext/<n>".
  for t in $(jq -r '. as $s | [$s.tickets[]? | (.blocked_by // [])[] | tostring] | unique[]
      | select(. as $b | ($s.plan.scope | index($b)) == null)' "$tmp"); do
    issue=$(gh api "repos/$repo/issues/$t") || { rm -f "$tmp"; state_die 1 "reconcile: could not read #$t (a blocker named in the run state) from the tracker"; }
    tracker=$tracker$(printf '%s' "$issue" | jq -c --arg t "$t" '{("ext/" + $t): {state: (.state | ascii_downcase)}}')$'\n'
  done

  # The last step and the commit in one call (state_finish, #185).
  state_finish "$RUN_DIR" "$tmp" "$STATE_JQ_DEFS"'
    (reduce $trs[] as $e ({}; . + $e)) as $tr
    | .tickets |= with_entries(
      if .value.status == "queued" and $tr[.key].state == "closed"
      then .value.status = "closed" else . end)
    # A Human check is known by its body marker (references/human-checks.md).
    | reduce ($tr | to_entries[] | select(.value.human_check_for != null)) as $h (.;
        .tickets[$h.key].human_check = ((.tickets[$h.key].human_check // {state: "open"}) + {for: $h.value.human_check_for}))
    # A queued ticket labelled ready-for-human, for drain.sh handoff, which
    # reads no tracker: it holds the ticket before human.sh setup reaches it (#736).
    # Never a Human check, which is labelled so too but is no hands-on ticket.
    | .tickets |= with_entries(
      if .value.status == "queued" and .value.human_check == null
         and (($tr[.key].labels // []) | index("ready-for-human")) != null
      then .value.ready_for_human = true else .value |= del(.ready_for_human) end)
    # Every blocker of a ticket: the native tracker ones and those set in the
    # run state (tickets.<t>.blocked_by, #470), each once with where it came from.
    | def blockers($s; $t):
        ([$tr[$t].blocked_by[]? | . + {from: "tracker"}]
         + [($s.tickets[$t].blocked_by // [])[] | tostring
            | {number: ., state: ($tr["ext/" + .].state // "open"), from: "state"}])
        | group_by(.number)
        | map({number: .[0].number, state: .[0].state,
               from: (map(.from) | unique | if length == 2 then "tracker and state" else .[0] end)});
      . as $s
    | .frontier = [
        $s.plan.scope[] as $t
        | select($s.tickets[$t].status == "queued")
        | select($tr[$t].state == "open")
        | select(($tr[$t].labels | index("ready-for-human")) == null)
        | select($s.tickets[$t].human == null)
        | select($s | is_human_check($t) | not)
        | select(($s.tickets[$t].urgent // false) | not)
        | select((($s.plan.hands_on.ticket // "") | tostring) != $t)
        | select(all(blockers($s; $t)[] | select(.number as $b | $s | is_human_check($b) | not);
            if $s.tickets[.number] != null
            then $s.tickets[.number].status == "merged"
                 and ($s.tickets[.number].risk_gate.status? // "") != "waiting"
                 and ((.number | tostring) as $b | $s | gate_holds($b; $t) | not)
            else .state == "closed" end))
        | $t
      ] | .frontier |= sort_by([-($s.plan.tickets[.].priority // 0), (tonumber? // .)])
    # The gates a queued ticket waits on through a merged blocker (#170), for
    # wave.sh status: "waiting on slice gate <slice>".
    | .tickets |= with_entries(.key as $t
        | ([blockers($s; $t)[] | .number | select($s.tickets[.].status? == "merged")]) as $bs
        | (if .value.status == "queued" and $bs != [] then $s | gate_waits($t; $bs) else [] end) as $w
        | if $w == [] then .value |= del(.gate_waits) else .value.gate_waits = $w end)
    # The blockers a queued ticket still waits on, and where each edge came
    # from, for wave.sh status (#470). Kept only where a state blocker is among
    # them: a ticket held by tracker edges alone is left as it was.
    | .tickets |= with_entries(.key as $t
        | ([blockers($s; $t)[]
            | select(.number as $b | $s | is_human_check($b) | not)
            | select(if $s.tickets[.number] != null then $s.tickets[.number].status != "merged" else .state != "closed" end)
            | {number, from}]) as $w
        | if .value.status == "queued" and ($w | any(.from != "tracker")) then .value.blockers_waiting = $w else .value |= del(.blockers_waiting) end)' --slurpfile trs <(printf '%s' "$tracker")
}

state_with_lock "$RUN_DIR" reconcile
jq -r '.frontier[]' "$(state_file "$RUN_DIR")"
