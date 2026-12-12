# shellcheck shell=bash
# Misses (#843, #844, ADR 0008), shared by end-gate.sh and wave.sh: the full
# suite is red after merges that ran a selection. The run splits the merges
# since the last full green run, as a red merge batch is split (#703): it
# gates the middle merge's commit, keeps the red half and halves it again,
# until one merge turns a green commit red. The miss is recorded with the
# test, the ticket and where it was caught (caught_at end: the end gate's
# suite; merge: a merge gate's base check found the integration tip red);
# the ticket stays merged, and a rework ticket judged high risk joins the
# run. When the named ticket passes on its own branch, the failure needs it
# together with an earlier merge: a second split, merging the ticket's branch
# onto each merge it had not seen, names that merge's ticket, and the miss is
# an interaction miss naming both (#844). Recorded as misses[]:
#   {ticket, test, tests, caught_at, tip, good, merges, merge_commit, log,
#    rework, at} + {interaction: true, with, tickets} for an interaction miss
#
# Needs wave-lib.sh and state-lib.sh (get, apply, integration_at,
# integration_worktree, MAIN, RUN_DIR, RUN_ID, SCRIPT_DIR).

# last_full_green tip: the newest commit on the tip's first-parent history
# that a full suite passed on: the run's base, a ticket's merge gated in
# full, or an earlier end-gate suite.
last_full_green() {
  local greens= c=
  greens=$(get -r '[.integration.base // empty]
    + [.tickets[] | select(.suite.passed? == true and (.suite.scope // "full") == "full") | .merge_commit // empty]
    + [.events[] | select(.event == "end-suite" and .passed == true) | .tip] | .[]')
  while IFS= read -r c; do
    grep -qxF "$c" <<<"$greens" && { echo "$c"; return 0; }
  done < <(git -C "$MAIN" rev-list --first-parent "$1")
  get -r '.integration.base // empty'
}

# miss_tests log: the failing tests a suite log names, one per line, from
# its FAIL or "not ok" lines.
miss_tests() {
  [ -f "$1" ] || return 0
  sed -nE 's/^(FAIL|FAILED|not ok( [0-9]+)?( -)?)[: ]+//p' "$1" | head -20
}

# miss_probe commit name: the suite on commit in the integration worktree, a
# split step recorded as an event (end-split, or merge-split for a merge
# gate's). 0 green.
MISS_SPLIT_EVENT=end-split
# Untracked files the integration worktree held before the split (#853), one
# per line; miss_probe removes every other untracked file a suite run left.
MISS_KEEP=
miss_untracked() { git -C "$(integration_worktree)" ls-files --others --exclude-standard; }
miss_clean() {
  local f=
  while IFS= read -r f; do
    grep -qxF -- "$f" <<<"$MISS_KEEP" || rm -rf -- "$(integration_worktree)/$f"
  done < <(miss_untracked)
}
miss_probe() {
  local c="$1" name="$2" plog= rc=0
  plog="merges/$MISS_SPLIT_EVENT-$name.log"
  "$SCRIPT_DIR/merge-gate.sh" local --dir "$(integration_worktree)" --command "$(get -r '.plan.suite_command')" \
    --log "$RUN_DIR/$plog" >/dev/null || rc=$?
  miss_clean
  apply 'event({event: $e, sha: $c, passed: ($rc == 0), log: $l}; $now)' \
    --arg e "$MISS_SPLIT_EVENT" --arg c "$c" --argjson rc "$rc" --arg l "$plog"
  return "$rc"
}

# find_miss tip caught-at log tests-json: a red full suite on tip (caught_at
# end or merge; log names its log or run) is a miss when a ticket merged on
# its selection since the last full green run. Nothing when it isn't, or a
# miss is already recorded for tip.
find_miss() {
  local tip="$1" at="$2" log="$3" tests="$4" good= tickets= lo=-1 hi= mid= c= wt= t= test= with=
  [ "$(get --arg tip "$tip" 'any((.misses // [])[]; .tip == $tip)')" = false ] || return 0
  good=$(last_full_green "$tip")
  [ -n "$good" ] || return 0
  local merges=()
  while IFS= read -r c; do merges+=("$c"); done < <(git -C "$MAIN" rev-list --first-parent --reverse "$good..$tip")
  [ "${#merges[@]}" -gt 0 ] || return 0
  tickets=$(get -c --argjson cs "$(printf '%s\n' "${merges[@]}" | jq -Rsc 'split("\n")[:-1]')" \
    '. as $s | [$cs[] as $c | $s.tickets | to_entries[] | select(.value.merge_commit? == $c) | .key]')
  # Red after full gates only is a plain red: no selection to have missed it.
  [ "$(get --argjson ts "$tickets" 'any($ts[] as $t | .tickets[$t].suite.scope?; . == "selection")')" = true ] || return 0
  [ "$at" = end ] && MISS_SPLIT_EVENT=end-split || MISS_SPLIT_EVENT=merge-split
  wt=$(integration_worktree)
  MISS_KEEP=$(miss_untracked)
  # A merge gate's red base came from CI: the split runs here, so the tip must
  # fail here too, or no probe can name a ticket and it stays a plain red base.
  if [ "$at" != end ]; then
    integration_at "$wt" "$tip" || return 0
    if miss_probe "$tip" "${tip:0:7}"; then
      echo "the full suite passes here on ${tip:0:7}: the red base is not split as a miss" >&2
      return 0
    fi
  fi
  hi=$((${#merges[@]} - 1))
  while [ $((hi - lo)) -gt 1 ]; do
    mid=$(((lo + hi) / 2)); c=${merges[$mid]}
    # A commit it can't check out ends the split there, the worktree back at the tip.
    integration_at "$wt" "$c" || break
    if miss_probe "$c" "${c:0:7}"; then lo=$mid; else hi=$mid; fi
  done
  integration_at "$wt" "$tip"
  c=${merges[$hi]}
  t=$(get -r --arg c "$c" '[.tickets | to_entries[] | select(.value.merge_commit? == $c) | .key] | first // ""')
  [ -z "$t" ] || with=$(miss_partner "$t" "$c" "$tip")
  test=$(jq -r 'first // ""' <<<"$tests")
  apply '.misses = ((.misses // []) + [{ticket: (if $t == "" then null else $t end),
          test: (if $test == "" then null else $test end), tests: $tests, caught_at: $at,
          tip: $tip, good: $good, merges: $ts, merge_commit: $c, log: $l, rework: null, at: $now}
          + (if $w == "" then {} else {interaction: true, with: $w, tickets: [$t, $w]} end)])
    | event({event: "miss", ticket: (if $t == "" then null else $t end), test: (if $test == "" then null else $test end),
        caught_at: $at, merge_commit: $c} + (if $w == "" then {} else {with: $w} end); $now)' \
    --arg t "$t" --arg test "$test" --argjson tests "$tests" --arg tip "$tip" --arg good "$good" \
    --argjson ts "$tickets" --arg c "$c" --arg l "$log" --arg at "$at" --arg w "$with"
  [ -z "$t" ] || learn_miss "$c" "$tests" "$tip"
  echo "a miss: $([ -n "$t" ] && echo "#$t's merge" || echo "merge ${c:0:7}") (${c:0:7}) fails ${test:-the full suite}$([ -z "$with" ] || echo ", together with #$with's merge")" >&2
  [ -z "$t" ] || file_miss_rework "$tip"
}

# miss_partner ticket merge-commit tip: the ticket an interaction miss needs
# beside ticket (#844), printed; nothing when ticket fails on its own branch
# (a plain miss) or no partner can be named. The suite runs on the ticket's
# branch; green there, the ticket's branch is merged onto each first-parent
# merge between its branch point and its own merge, split by halves, and the
# first merge it fails on names the partner. The worktree ends back at tip.
miss_partner() {
  local t="$1" c="$2" tip="$3" wt= br= mb= lo=-1 hi= mid= m= p=
  br=$(get -r --arg t "$t" '.tickets[$t].branch // ""')
  [ -n "$br" ] && br=$(git -C "$MAIN" rev-parse -q --verify "$br^{commit}") || return 0
  wt=$(integration_worktree)
  integration_at "$wt" "$br" || { integration_at "$wt" "$tip"; return 0; }
  if ! miss_probe "$br" "own-$t"; then integration_at "$wt" "$tip"; return 0; fi
  mb=$(git -C "$MAIN" merge-base "$br" "$c^1") || { integration_at "$wt" "$tip"; return 0; }
  local merges=()
  while IFS= read -r m; do merges+=("$m"); done < <(git -C "$MAIN" rev-list --first-parent --reverse "$mb..$c^1")
  [ "${#merges[@]}" -gt 0 ] || { integration_at "$wt" "$tip"; return 0; }
  # merges[last] with the branch is the ticket's own merge, red.
  hi=$((${#merges[@]} - 1))
  while [ $((hi - lo)) -gt 1 ]; do
    mid=$(((lo + hi) / 2)); m=${merges[$mid]}
    integration_at "$wt" "$m" || break
    if ! git -C "$wt" merge --no-ff --no-edit -m "miss split: #$t on ${m:0:7}" "$br" >/dev/null 2>&1; then
      integration_abort "$wt" "$tip"
      break
    fi
    if miss_probe "$m" "with-$t-${m:0:7}"; then lo=$mid; else hi=$mid; fi
  done
  integration_at "$wt" "$tip"
  m=${merges[$hi]}
  p=$(get -r --arg c "$m" '[.tickets | to_entries[] | select(.value.merge_commit? == $c) | .key] | first // ""')
  [ "$p" = "$t" ] || printf '%s\n' "$p"
}

# learn_miss merge-commit tests-json tip: the missed tests join the learned
# floor (#845, ADR 0008) for each path the ticket's merge changed, as
# "<path> <test file>" lines in the run's learned-floor.txt, which later
# floors read (selection.sh --learned) and the retro PR lands. Only a test
# that is a file in the integration worktree joins. The miss records the
# paths as learned.
learn_miss() {
  local c="$1" tests="$2" tip="$3" wt= paths= test= f= p= file="$RUN_DIR/learned-floor.txt" lines=
  wt=$(integration_worktree)
  paths=$(git -C "$MAIN" diff --name-only --no-renames "$c^1" "$c" 2>/dev/null) || return 0
  while IFS= read -r test; do
    f=${test%% *}; f=${f%:}
    [ -n "$f" ] && [ -f "$wt/$f" ] || continue
    while IFS= read -r p; do
      [ -n "$p" ] && lines="$lines$p $f"$'\n'
    done <<<"$paths"
  done < <(jq -r '.[]' <<<"$tests")
  [ -n "$lines" ] || return 0
  { [ ! -f "$file" ] || cat "$file"; printf '%s' "$lines"; } | sort -u >"$file.tmp" && mv "$file.tmp" "$file"
  apply '(.misses | map(.tip == $tip) | rindex(true)) as $i | .misses[$i].learned = $n' \
    --arg tip "$tip" --argjson n "$(printf '%s' "$lines" | grep -c .)"
}

# file_miss_rework tip: the rework for the miss found on tip, filed in the
# run (plan.tickets.<r>: rework_of the ticket, interaction_with the other
# ticket of an interaction miss, risk_floor high, so its verifier and merge
# gate run the full suite). A call that crashed after filing it reuses the
# open ticket of the same title.
file_miss_rework() {
  local tip="$1" m= t= w= test= title= repo= num= url= waits=
  m=$(get -c --arg tip "$tip" '[(.misses // [])[] | select(.tip == $tip)] | last')
  t=$(jq -r .ticket <<<"$m"); w=$(jq -r '.with // ""' <<<"$m"); test=$(jq -r '.test // "the full suite"' <<<"$m")
  if [ "$(jq -r .caught_at <<<"$m")" = end ]; then
    title="Rework #$t: the end gate's full suite fails $test"; waits="the end gate waits for it"
  else
    title="Rework #$t: the full suite fails $test on the integration branch"; waits="merging waits for it"
  fi
  [ -z "$w" ] || title="Rework #$t with #$w: together they fail $test"
  repo=$(get -r .repo)
  num=$(gh issue list -R "$repo" --state open --limit 10000 --label in-run --json number,title \
          | jq -r --arg t "$title" '[.[] | select(.title == $t)] | first | .number // empty')
  if [ -z "$num" ]; then
    url=$(ARTISAN_WRITER_PID="$(state_writer_pid)" "$SCRIPT_DIR/tracker.sh" new-issue --kind rework --from "$t" --run-dir "$RUN_DIR" -- \
      -R "$repo" --title "$title" --label ready-for-agent --label in-run --body-file - <<<"$(jq -r --arg run "$RUN_ID" '
(if .caught_at == "end" then "the end gate" else "a merge gate'"'"'s base check" end) as $where
| (if .with then "#\(.ticket) together with #\(.with)" else "#\(.ticket)" end) as $who
| "## Parent

A miss at \($where) of run \($run), on \($who).

## What to build

The full suite is red on the integration tip `\(.tip[0:7])`. Splitting the merges since the last full green run (`\(.good[0:7])`) found that #\(.ticket)'"'"'s merge (`\(.merge_commit[0:7])`) turns a green commit red; its gate ran a selection that left the failing test out. \(if .with then "#\(.ticket) passes on its own branch: the failure needs #\(.with)'"'"'s earlier merge too, an interaction miss. " else "" end)\(if .with then "Both stay" else "#\(.ticket) stays" end) merged: fix forward on the integration branch.

Failing: \(if .tests == [] then "see `\(.log)`" else .tests | map("`\(.)`") | join(", ") end)

This rework is judged high risk, so its verifier and its merge gate run the full suite.

## Acceptance criteria

- [ ] \(.test // "The full suite") passes on the integration branch with \(if .with then "the changes of #\(.ticket) and #\(.with)" else "#\(.ticket)'"'"'s change" end) kept
- [ ] The full suite is green
"' <<<"$m")") || { echo "could not file the rework for the miss on #$t; file it by hand" >&2; return 0; }
    num=${url##*/}
  fi
  apply '(.misses | map(.tip == $tip) | rindex(true)) as $i
    | .misses[$i].rework = $r
    | .plan.scope = ((.plan.scope + [$r]) | unique)
    | .plan.tickets[$r] = ((.plan.tickets[$t] // {}) | del(.branch, .slice, .ticket_path)
        + {title: $title, rework_of: $t, gate: $at, miss: true, risk_floor: "high"}
        + (if $w == "" then {} else {interaction_with: $w} end))
    | (if .tickets[$r] == null then .tickets[$r] = new_ticket($r) else . end)
    | event({event: "rework", ticket: $r, from: $t, gate: $at, miss: true} + (if $w == "" then {} else {with: $w} end); $now)' \
    --arg tip "$tip" --arg r "$num" --arg t "$t" --arg w "$w" --arg title "$title" --arg at "$(jq -r .caught_at <<<"$m")"
  echo "rework #$num filed in the run for the miss on #$t$([ -z "$w" ] || echo " and #$w"); $waits" >&2
}

# The reworks filed for misses that haven't merged: "#n, #m".
open_miss_reworks() {
  get -r "$STATE_JQ_DEFS"'. as $s
    | [(.misses // [])[] | .rework // empty | tostring
       | select(. as $t | ($s.tickets[$t].status // "queued") as $st
                | ($st == "merged" or $st == "closed" or (out_of_run | index($st))) | not)]
    | unique | map("#" + .) | join(", ")'
}
