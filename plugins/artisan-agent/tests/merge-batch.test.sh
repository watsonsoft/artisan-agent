# Batch merge gating (#167, wave.sh merge with several tickets): tickets
# ready together are merged in order onto the integration branch and gated
# once; a red gate is split until the red ticket is found, and only it gets
# the red handling. Built on merge-gate.test.sh's run (fake `claude`, fake
# `gh` whose workflow runs read the test's bare origin).

. "$TESTS_DIR/merge-gate.test.sh"
# Only this file's tests run here.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_mb_/ {print $3}'); do unset -f "$_f"; done
unset _f

# A run over tickets 1-4, none blocking another, on a CI machine (setup_ci).
setup_batch() {
  setup_ci 30 '["1","2","3","4"]'
  rm -f "$FAKE_GH_DIR/blocked_by-2.json"
  local t=
  for t in 3 4; do
    jq -n --argjson n "$t" '{number: $n, title: "Ticket \($n)", state: "open", labels: [], body: "- [ ] it works"}' >"$FAKE_GH_DIR/issue-$t.json"
  done
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.max_agents = 4
    | .plan.tickets["3"] = (.plan.tickets["2"] | .title = "Ticket 3")
    | .plan.tickets["4"] = (.plan.tickets["2"] | .title = "Ticket 4")
    | reduce ("1", "2", "3", "4") as $t (.; .plan.tickets[$t].expected_files = ["t\($t)"])'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
}

# ready ticket file [text]: the ticket's worker writes text (default hi) to
# file; it returns and is verified.
ready() {
  WORKER_FILE=$2 WORKER_TEXT=${3:-hi} "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" "$1" >/dev/null
  wait_for "$RUN_DIR/results/$1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" "$1" >/dev/null
  wait_for "$RUN_DIR/results/verify-$1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" "$1" >/dev/null
}

merge_batch() { # tickets...
  MERGE_STATUS=0
  # --wait is a ceiling, not a duration: the call returns when the batch is
  # settled. The default (60s) is shorter than four gates on a loaded machine.
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" "$@" --wait 600 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
}

gates() { state_get '[.events[] | select(.event == "merge-gate")] | length'; }

test_mb_three_green_tickets_ready_together_are_gated_by_one_ci_run_and_all_merge() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  ready 3 c.txt
  merge_batch 1 2 3
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq 1 "$(ls "$FAKE_GH_DIR"/run-*.json | wc -l | tr -d ' ')" "one CI run for the batch"
  assert_eq 1 "$(gates)"
  assert_eq '["1","2","3"]' "$(state_get '[.events[] | select(.event == "merge-gate")][0].tickets | tojson')" \
    "the gate's event names every ticket in it"
  # In order: 3's merge commit is the tip, on 2's, on 1's.
  local tip=
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  assert_eq "$tip" "$(state_get '.tickets["3"].merge_commit')"
  assert_eq "$(state_get '.tickets["2"].merge_commit')" "$(git -C "$PROJECT" rev-parse "$tip^1")"
  assert_eq "$(state_get '.tickets["1"].merge_commit')" "$(git -C "$PROJECT" rev-parse "$tip^1^1")"
  assert_eq "$tip" "$(jq -r .headSha "$FAKE_GH_DIR/run-9001.json")" "CI ran the batch's tip"
  assert_eq "ci true success" "$(state_get '.tickets["2"].suite | "\(.mode) \(.passed) \(.conclusion)"')"
  assert_eq "1 1 1" "$(state_get '[.tickets["1","2","3"].attempts] | join(" ")')" "a batch run counts against no attempt"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#1 merged"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#3 merged $tip"
  assert_eq null "$(state_get '.merge_batch')"
  assert_eq null "$(state_get '.merge_gate')"
  assert_eq "" "$(ci_branches)" "every ci branch is gone"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran on this machine"
}

# #984: a settings file rewritten with the same JSON does not stop a batch.
test_mb_a_reordered_settings_file_is_restored_and_the_batch_merges() {
  setup_batch
  local iwt=
  iwt=$(state_get '.integration.worktree')
  mkdir -p "$iwt/.claude"
  printf '{"a": 1, "b": 2}\n' >"$iwt/.claude/settings.local.json"
  git_quiet -C "$iwt" add -f .claude/settings.local.json
  git_quiet -C "$iwt" commit -q -m "settings"
  ready 1 a.txt
  ready 2 b.txt
  printf '{"b": 2, "a": 1}\n' >"$iwt/.claude/settings.local.json"
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq .claude/settings.local.json "$(state_get '.events[] | select(.event == "settings-restored") | .file')"
}

test_mb_a_reordered_settings_file_does_not_keep_a_batched_tickets_worktree() {
  setup_batch
  local iwt= wt= t=
  iwt=$(state_get '.integration.worktree')
  mkdir -p "$iwt/.claude"
  printf '{"a": 1, "b": 2}\n' >"$iwt/.claude/settings.local.json"
  git_quiet -C "$iwt" add -f .claude/settings.local.json
  git_quiet -C "$iwt" commit -q -m "settings"
  ready 1 a.txt
  ready 2 b.txt
  local wts=
  wts=$(state_get '.tickets["1","2"].worktree')
  while read -r wt; do printf '{"b": 2, "a": 1}\n' >"$wt/.claude/settings.local.json"; done <<<"$wts"
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  while read -r wt; do [ ! -e "$wt" ] || fail "$wt is still there"; done <<<"$wts"
  assert_eq 2 "$(state_get '[.events[] | select(.event == "settings-restored")] | length')"
}

test_mb_one_red_ticket_in_a_batch_of_four_is_found_in_three_more_gates_and_only_it_is_charged_a_failed_attempt() {
  setup_batch
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  ready 1 a.txt
  ready 2 b.txt
  ready 3 BROKEN
  ready 4 d.txt
  merge_batch 1 2 3 4
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged queued merged" "$(state_get '[.tickets["1","2","3","4"].status] | join(" ")')"
  # The whole batch, then [1,2] green, [3] red, and 4 merged afresh without 3.
  assert_eq 4 "$(gates)" "found in at most 3 more gates"
  assert_eq '[["1","2","3","4"],["1","2"],["3"],["4"]]' \
    "$(state_get '[.events[] | select(.event == "merge-gate") | .tickets] | tojson')"
  # Only the red ticket gets the red handling (#176): a failed attempt of
  # kind ci, with attempts left, so queued with the failing tests; no decision.
  assert_eq '[]' "$(state_get '[.decisions[] | select(.kind == "exception") | .ticket] | tojson')"
  assert_eq "0 0 1 0" "$(state_get '[.tickets["1","2","3","4"].failures | length] | join(" ")')" "only the culprit is charged"
  # Every ticket a batch gate judged carries merge gate seconds (#549).
  assert_eq "number number number number" \
    "$(state_get '[.tickets["1","2","3","4"] | .stage_seconds[] | .merge_gate | type] | join(" ")')"
  assert_eq ci "$(state_get '.tickets["3"].failures[0].kind')"
  assert_contains "$(state_get '.tickets["3"].failures[0].reason')" "CI went red after merging (failure on https://github.com/local/sample/actions/runs/"
  assert_contains "$(state_get '.tickets["3"].failures[0].reason')" "merge batch 1"
  assert_eq "tests/save.spec.ts:48" "$(state_get '.tickets["3"].failures[0].ci.failing_tests.tests[0].where')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "#3 (a failed attempt: queued for attempt 2) went red in its merge batch"
  assert_eq "ci false failure" "$(state_get '.tickets["3"].suite | "\(.mode) \(.passed) \(.conclusion)"')"
  assert_eq "1 1 1 1" "$(state_get '[.tickets["1","2","3","4"].attempts] | join(" ")')" "a batch run counts against no attempt"
  # The integration branch holds 1, 2 and 4, never 3.
  local tip=
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  assert_eq "$tip" "$(state_get '.tickets["4"].merge_commit')"
  assert_eq "$(state_get '.tickets["2"].merge_commit')" "$(git -C "$PROJECT" rev-parse "$tip^1")"
  git -C "$PROJECT" cat-file -e "$tip:d.txt" || fail "4 is not on the integration branch"
  ! git -C "$PROJECT" cat-file -e "$tip:BROKEN" 2>/dev/null || fail "the red ticket is on the integration branch"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#3 red"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#4 merged $tip"
  assert_eq null "$(state_get '.merge_batch')"
  assert_eq "" "$(ci_branches)" "every ci branch is gone"
}

test_mb_a_red_ticket_in_a_local_batch_is_found_and_the_rest_merge() {
  setup_batch
  export ARTISAN_MERGE_GATE=local
  ready 1 a.txt
  ready 2 BROKEN
  ready 3 c.txt
  merge_batch 1 2 3
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged blocked merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq "local false" "$(state_get '.tickets["2"].suite | "\(.mode) \(.passed)"')"
  assert_contains "$(state_get '.tickets["2"].blocked_reason')" "the suite failed after merging"
  [ -f "$RUN_DIR/$(state_get '.tickets["2"].suite.log')" ] || fail "no suite log at $(state_get '.tickets["2"].suite.log')"
  assert_eq "local true" "$(state_get '.tickets["3"].suite | "\(.mode) \(.passed)"')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(state_get '.tickets["3"].merge_commit')"
}

test_mb_a_conflict_while_building_leaves_its_ticket_out_for_the_conflict_path() {
  setup_batch
  ready 1 a.txt one
  ready 2 a.txt two
  ready 3 c.txt
  merge_batch 1 2 3
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged returned merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq 1 "$(gates)" "1 and 3 gated together"
  assert_eq '["1","3"]' "$(state_get '[.events[] | select(.event == "merge-gate")][0].tickets | tojson')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#2 left out: conflict in a.txt"
  assert_eq '["2"]' "$(state_get '[.events[] | select(.event == "merge-batch-ended")][0].left_out | tojson')"
  # Merged alone, it takes the existing conflict path: its one resolve try.
  merge_batch 2
  assert_eq 11 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq '["a.txt"]' "$(state_get '.tickets["2"].resolve.paths | tojson')"
}

test_mb_a_batch_of_one_is_a_merge_as_before() {
  setup_batch
  ready 1 a.txt
  merge_batch 1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(cat "$TEST_TMPDIR/merge.out")" "prints the merge commit, as before"
  case "$(state_get '.tickets["1"].suite.branch')" in ci/r1-1-1-*) ;; *) fail "not the single-merge branch" ;; esac
  assert_eq 0 "$(state_get '[.events[] | select(.event == "merge-batch")] | length')" "no batch"
}

test_mb_with_merge_batch_off_only_the_first_ticket_merges_alone() {
  setup_batch
  export ARTISAN_MERGE_BATCH=off
  ready 1 a.txt
  ready 2 b.txt
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged returned" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(cat "$TEST_TMPDIR/merge.out")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "merge batching is off"
  merge_batch 2
  assert_eq 0 "$MERGE_STATUS"
  assert_eq 2 "$(gates)" "one gate each"
}

test_mb_merge_batch_is_a_host_setting_on_by_default() {
  unset ARTISAN_MERGE_BATCH
  export ARTISAN_HOME="$TEST_TMPDIR/home"
  mkdir -p "$ARTISAN_HOME"
  assert_eq on "$("$MG" batch)" "on by default"
  assert_eq "on default" "$(ARTISAN_MERGE_GATE=ci "$MG" show | jq -r '"\(.batch) \(.batch_source)"')"
  echo '{"merge_batch": "off"}' >"$ARTISAN_HOME/host.json"
  assert_eq off "$("$MG" batch)"
  assert_eq "$ARTISAN_HOME/host.json" "$(ARTISAN_MERGE_GATE=ci "$MG" show | jq -r .batch_source)"
  echo '{"merge_batch": "sometimes"}' >"$ARTISAN_HOME/host.json"
  assert_status 1 "$MG" batch
  assert_eq ci "$(ARTISAN_MERGE_GATE=ci "$MG" mode)" "a bad merge_batch never stops the mode"
  assert_eq on "$(ARTISAN_MERGE_BATCH=on "$MG" batch)" "the environment wins, for tests and trials"
}

test_mb_a_batch_gate_still_running_returns_20_and_a_later_call_finishes_the_batch() {
  setup_batch
  export ARTISAN_MERGE_GATE=local
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = ("{ [ ! -e " + $d + "/slow ] || sleep $(cat " + $d + "/slow); } && sh check.sh")' \
    --arg d "$TEST_TMPDIR"
  ready 1 a.txt
  ready 2 BROKEN
  echo 2 >"$TEST_TMPDIR/slow"
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 2 --wait 0 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS" "$(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "merge batch 1's gate is running on #1, #2"
  # New work branches from the batch's green base, never an ungated merge.
  assert_eq "$(state_get '.merge_batch.pre')" "$(state_get '.merge_gate.pre')"
  assert_eq "$(git -C "$PROJECT" rev-parse main)" "$(state_get '.merge_batch.pre')"
  # Another ticket's merge waits for the batch.
  ready 3 c.txt
  merge_batch 3
  assert_eq 20 "$MERGE_STATUS"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "merge batch 1 (#1, #2) is in progress"
  # Naming any ticket of the batch carries it on, to the end.
  local i=0
  MERGE_STATUS=20
  while [ "$MERGE_STATUS" -eq 20 ]; do
    i=$((i + 1)); [ "$i" -le 30 ] || fail "the batch never settled"
    merge_batch 2
  done
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged blocked" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq 2 "$(gates)" "the batch, then [1] green: 2 is red without a gate of its own"
}

test_mb_a_red_gate_overrides_a_merge_the_reconciler_recorded_while_the_gate_ran() {
  setup_batch
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  ready 1 a.txt
  ready 2 BROKEN
  ready 3 c.txt
  # The gate is still running (the CI run, then its base check, takes seconds)
  # when the call returns, as when the PC rebooted mid-gate.
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 2 3 --wait 0 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS" "$(cat "$TEST_TMPDIR/merge.err")"
  # Since #788 the integration branch holds no merge while its gate runs, so
  # reconcile records none; a run from before it could have (#443), as here.
  "$SCRIPTS/reconcile.sh" "$RUN_DIR" >/dev/null
  assert_eq "returned returned returned" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')" "reconcile sees no merge mid-gate"
  local c=
  for c in 0 1 2; do
    "$SCRIPTS/state.sh" merge "$RUN_DIR" "$((c + 1))" "$(state_get ".merge_batch.commits[$c]")" >/dev/null
  done
  assert_eq "merged merged merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  local i=0
  MERGE_STATUS=20
  while [ "$MERGE_STATUS" -eq 20 ]; do
    i=$((i + 1)); [ "$i" -le 30 ] || fail "the batch never settled"
    merge_batch 3
  done
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged queued merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq 1 "$(state_get '.tickets["2"].failures | length')" "the red gate is recorded as a failure"
  assert_eq ci "$(state_get '.tickets["2"].failures[0].kind')"
  assert_eq null "$(state_get '.tickets["2"].merge_commit')" "no merge commit stays on a red ticket"
  assert_eq '["1","3"]' "$(state_get '[.integration.merges[].ticket] | tojson')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(state_get '.tickets["3"].merge_commit')" "a ticket built after the red one is recorded at its rebuilt merge commit"
  ! git -C "$PROJECT" cat-file -e "run/r1:BROKEN" 2>/dev/null || fail "the red ticket is on the integration branch"
}

test_mb_a_red_gate_overrides_a_merge_the_reconciler_recorded_for_a_single_ticket() {
  setup_ci
  verified_ticket
  red_ci_with_log failure
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 --wait 0 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS" "$(cat "$TEST_TMPDIR/merge.err")"
  # Recorded merged mid-gate, as a reconcile before #788 could (#443).
  "$SCRIPTS/state.sh" merge "$RUN_DIR" 1 "$(state_get '.merge_gate.sha')" >/dev/null
  assert_eq merged "$(state_get '.tickets["1"].status')"
  local i=0
  MERGE_STATUS=20
  while [ "$MERGE_STATUS" -eq 20 ]; do
    i=$((i + 1)); [ "$i" -le 30 ] || fail "the gate never settled"
    merge_1
  done
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_eq 1 "$(state_get '.tickets["1"].failures | length')"
  assert_eq null "$(state_get '.tickets["1"].merge_commit')"
  assert_eq '[]' "$(state_get '[.integration.merges[].ticket] | tojson')"
}

test_mb_ci_giving_a_batch_no_verdict_parks_the_run_and_unpark_lets_the_batch_merge_afresh() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  echo cancelled >"$FAKE_GH_DIR/ci-outcome"
  merge_batch 1 2
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "returned returned" "$(state_get '[.tickets["1","2"].status] | join(" ")')" "CI never judged them: not blocked"
  assert_eq '["1","2"]' "$(state_get '.ci_park.tickets | tojson')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>/dev/null || true)" "parked ci: merge batch 1 (#1, #2)"
  assert_eq null "$(state_get '.merge_batch')"
  rm "$FAKE_GH_DIR/ci-outcome"
  assert_contains "$("$SCRIPTS/wave.sh" unpark-ci "$RUN_DIR")" "merge #1, #2 again"
  assert_eq null "$(state_get '.tickets["1"].ci_retry')"
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
}

test_mb_a_ticket_named_beside_a_batch_in_progress_is_reported_not_dropped() {
  setup_batch
  export ARTISAN_MERGE_GATE=local
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = ("{ [ ! -e " + $d + "/slow ] || sleep $(cat " + $d + "/slow); } && sh check.sh")' \
    --arg d "$TEST_TMPDIR"
  ready 1 a.txt
  ready 2 b.txt
  echo 1 >"$TEST_TMPDIR/slow"
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 2 --wait 0 >/dev/null 2>&1 || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS"
  # Verified after the merge batch started, so not in it (#703 takes the queue at its start).
  ready 3 c.txt
  local i=0
  MERGE_STATUS=20
  while [ "$MERGE_STATUS" -eq 20 ]; do
    i=$((i + 1)); [ "$i" -le 30 ] || fail "the batch never settled"
    merge_batch 2 3
  done
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged returned" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#3 not merged: not in merge batch 1; merge it next"
}

test_mb_a_batch_of_release_only_changes_over_a_green_commit_is_gated_without_a_dispatch() {
  setup_batch
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.merge_gate_skip_paths = ["a.txt", "b.txt"]'
  skip_run 9000 "$MAIN_HEAD" success
  ready 1 a.txt
  ready 2 b.txt
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  if dispatched; then fail "CI was dispatched"; fi
  assert_eq "true true" "$(state_get '[.tickets["1","2"].suite.skipped] | map(tostring) | join(" ")')"
  assert_eq '9000 ["1","2"]' "$(state_get '[.events[] | select(.event == "merge-gate-skipped")] | last | "\(.run_id) \(.tickets | tojson)"')" \
    "the event names the green run and the batch's tickets"
}

# The merge gate as a queue (#703): merging one ticket takes every other
# verified ticket waiting into the same merge batch, unasked.
test_mb_merging_one_ticket_takes_every_verified_ticket_waiting_into_one_gate() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  ready 3 c.txt
  merge_batch 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq 1 "$(gates)" "one gate for the queue"
  assert_eq 1 "$(ls "$FAKE_GH_DIR"/run-*.json | wc -l | tr -d ' ')" "one CI run for the queue"
  assert_eq '["2","1","3"]' "$(state_get '[.events[] | select(.event == "merge-gate")][0].tickets | tojson')" \
    "the named ticket first, then the queue in ticket order"
}

test_mb_a_ticket_left_out_for_a_conflict_waits_for_the_next_gate_and_merges_alone() {
  setup_batch
  ready 1 a.txt one
  ready 2 a.txt two
  merge_batch 1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged returned" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.out")" "#2 left out: conflict in a.txt"
  ready 3 c.txt
  # The next gate takes 3 from the queue but never 2 again: 2 merges alone.
  merge_batch 3
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged returned merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq '["3"]' "$(state_get '[.events[] | select(.event == "merge-gate")][-1].tickets | tojson')"
  merge_batch 2
  assert_eq 11 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
}

test_mb_a_gate_on_one_ticket_names_its_tickets_too() {
  setup_batch
  ready 1 a.txt
  merge_batch 1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq '["1"]' "$(state_get '[.events[] | select(.event == "merge-gate")][0].tickets | tojson')"
}

test_mb_a_ticket_whose_gate_is_to_be_retried_merges_alone_and_the_queue_leaves_retries_out() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  ready 3 c.txt
  # 1's gate is to be retried (unpark-ci, or a gate that died): its merge is its own.
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].ci_retry = {pre: "0000000", sha: "0000000", at: "2026-12-09T00:00:00Z"}
    | .tickets["3"].ci_retry = {pre: "0000000", sha: "0000000", at: "2026-12-09T00:00:00Z"}'
  merge_batch 1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged returned returned" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  # Naming 2 takes no ticket whose gate is to be retried.
  merge_batch 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged returned" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "merge-batch")] | length')" "no batch"
}

test_mb_a_red_ticket_the_queue_took_is_the_only_one_charged() {
  setup_batch
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  ready 1 a.txt
  ready 2 BROKEN
  merge_batch 1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged queued" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq "0 1" "$(state_get '[.tickets["1","2"].failures | length] | join(" ")')" "only the culprit is charged"
  # The batch is red and [1] green, so 2 is the red ticket without a gate of its own.
  assert_eq '[["1","2"],["1"]]' "$(state_get '[.events[] | select(.event == "merge-gate") | .tickets] | tojson')"
}

# #573: #2's worker merged the integration branch while #3's merge was on it,
# and that merge was undone since. The batch leaves #2 out, blocked with a
# decision, and merges #1 without #3's commits.
test_mb_a_ticket_carrying_an_undone_merge_is_left_out_of_the_batch_with_a_decision() {
  setup_batch
  local iwt= undone=
  iwt=$(state_get '.integration.worktree')
  git_quiet -C "$iwt" checkout -q -b side3
  echo three >"$iwt/t3.txt"
  git_quiet -C "$iwt" add -A
  git_quiet -C "$iwt" commit -q -m "worker 3"
  git_quiet -C "$iwt" checkout -q run/r1
  git_quiet -C "$iwt" merge -q --no-ff -m "Merge #3 (Ticket 3) into run/r1" side3
  undone=$(git -C "$iwt" rev-parse HEAD)
  git_quiet -C "$iwt" reset -q --hard HEAD^1
  ready 1 a.txt
  WORKER_CARRY=$undone ready 2 b.txt
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged blocked" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_contains "$(state_get '.tickets["2"].blocked_reason')" "undone merge of #3"
  assert_eq "exception 2" "$(state_get '.decisions[-1] | "\(.kind) \(.ticket)"')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "#2 not merged"
  git -C "$PROJECT" merge-base --is-ancestor "$undone" run/r1 && fail "#3's undone merge came back"
  true
}

# #788: a merge being gated lives off the integration branch (detached in the
# integration worktree, on its ci/* branch on CI). The branch fast-forwards
# only to a green commit, so a worker that merges it mid-gate never takes an
# ungated merge, and a red gate leaves it untouched.
ib_held() { # commit: 0 when the integration branch ever pointed at it
  git -C "$PROJECT" reflog show --format=%H run/r1 | grep -qx "$1"
}

settle() { # ticket...: merge again until the gate is no longer running
  local i=0
  MERGE_STATUS=20
  while [ "$MERGE_STATUS" -eq 20 ]; do
    i=$((i + 1)); [ "$i" -le 30 ] || fail "the gate never settled"
    merge_batch "$@"
  done
}

test_mb_a_batch_being_gated_stays_off_the_integration_branch_and_a_red_gate_leaves_it_untouched() {
  setup_batch
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  local pre= tip=
  pre=$(git -C "$PROJECT" rev-parse run/r1)
  ready 1 a.txt
  ready 2 BROKEN
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 2 --wait 0 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS" "$(cat "$TEST_TMPDIR/merge.err")"
  tip=$(state_get '.merge_gate.sha')
  assert_eq "$pre" "$(git -C "$PROJECT" rev-parse run/r1)" "the integration branch holds no merge while its gate runs"
  # A worker that merges the integration branch now takes none of the batch.
  WORKER_CARRY=run/r1 ready 3 c.txt
  git -C "$PROJECT" merge-base --is-ancestor "$tip" agent/3 && fail "#3's branch took the batch's ungated merge"
  settle 1 2
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged queued" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq "$(state_get '.tickets["1"].merge_commit')" "$(git -C "$PROJECT" rev-parse run/r1)" "the green prefix fast-forwarded the branch"
  ib_held "$tip" && fail "the integration branch held the red batch tip"
  # Split-and-retest still finds #2; #3 merges, not blocked for an undone merge.
  merge_batch 3
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["3"].status')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(git -C "$(state_get '.integration.worktree')" rev-parse HEAD)"
  assert_eq "refs/heads/run/r1" "$(git -C "$(state_get '.integration.worktree')" symbolic-ref -q HEAD)" \
    "the integration worktree is back on the branch between gates"
}

test_mb_a_single_merge_red_on_ci_never_moves_the_integration_branch() {
  setup_batch
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  local pre= sha=
  pre=$(git -C "$PROJECT" rev-parse run/r1)
  ready 1 BROKEN
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 --wait 0 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 20 "$MERGE_STATUS" "$(cat "$TEST_TMPDIR/merge.err")"
  sha=$(state_get '.merge_gate.sha')
  assert_eq "$pre" "$(git -C "$PROJECT" rev-parse run/r1)" "the branch holds no merge while its gate runs"
  "$SCRIPTS/reconcile.sh" "$RUN_DIR" >/dev/null
  assert_eq returned "$(state_get '.tickets["1"].status')" "reconcile sees no merge on the branch mid-gate"
  settle 1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "$pre" "$(git -C "$PROJECT" rev-parse run/r1)"
  ib_held "$sha" && fail "the integration branch held the red merge"
  assert_eq "refs/heads/run/r1" "$(git -C "$(state_get '.integration.worktree')" symbolic-ref -q HEAD)"
}

# A conflict whose merge was aborted by hand before `wave.sh resolved`: the
# ticket is blocked with the reason, and the worktree is back on the branch.
test_mb_a_resolution_whose_merge_is_gone_blocks_the_ticket_and_puts_the_worktree_back_on_the_branch() {
  setup_batch
  local iwt=
  iwt=$(state_get '.integration.worktree')
  ready 1 a.txt one
  ready 2 a.txt two
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  merge_batch 2
  assert_eq 11 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  git -C "$iwt" merge --abort
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" resolved "$RUN_DIR" 2 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 6 "$MERGE_STATUS" "resolved: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq blocked "$(state_get '.tickets["2"].status')"
  assert_contains "$(state_get '.tickets["2"].blocked_reason')" "the merge is no longer in progress"
  assert_eq "refs/heads/run/r1" "$(git -C "$iwt" symbolic-ref -q HEAD)"
  assert_eq "$(state_get '.tickets["1"].merge_commit')" "$(git -C "$PROJECT" rev-parse run/r1)"
}

test_mb_a_red_selection_gate_on_an_all_low_local_batch_splits_and_retests() {
  setup_batch
  export ARTISAN_MERGE_GATE=local
  ready 1 a.txt
  ready 2 BROKEN
  ready 3 c.txt
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_selection = "on"
    | .plan.config.selected_tests_command = "sh -c \"[ ! -e BROKEN ]\" --"
    | reduce ("1", "2", "3") as $t (.; .tickets[$t].evidence.risk = {risk: "low", tests: ["check.sh"]})'
  merge_batch 1 2 3
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged blocked merged" "$(state_get '[.tickets["1","2","3"].status] | join(" ")')"
  assert_eq '[["1","2","3"],["1"],["2"],["3"]]' \
    "$(state_get '[.events[] | select(.event == "merge-gate") | .tickets] | tojson')"
  assert_eq "selection" "$(state_get '[.events[] | select(.event == "merge-gate") | .scope] | unique | join(" ")')"
  assert_eq "selection" "$(state_get '.tickets["1"].suite.scope')" "a batch gate's ticket record says what ran"
  assert_eq "selection" "$(state_get '.tickets["2"].suite.scope')"
}

test_mb_a_local_batch_with_a_medium_ticket_runs_the_full_suite() {
  setup_batch
  export ARTISAN_MERGE_GATE=local
  ready 1 a.txt
  ready 2 b.txt
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_selection = "on"
    | .plan.config.selected_tests_command = "sh -c \"exit 1\" --"
    | .tickets["1"].evidence.risk = {risk: "low", tests: ["check.sh"]}
    | .tickets["2"].evidence.risk = {risk: "medium", tests: []}'
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate") | .scope] | unique | join(" ")')"
}
