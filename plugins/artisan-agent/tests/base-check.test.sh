# A red merge gate checks the base first (#195): when a gate on CI concludes
# failure or timed_out, merge-gate.sh reruns the failed jobs on the merge
# commit and runs the gate workflow on the base (the integration tip before
# the merge, or the merge batch's base) at the same time. A red base parks
# the run on a base-red decision, a green rerun merges as flaky, and only
# failures new against the base are charged to the ticket (#176's retry).
# Built on merge-batch.test.sh's run (fake `claude`, fake `gh` whose workflow
# runs read the test's bare origin).

. "$TESTS_DIR/merge-batch.test.sh"
# Only this file's tests run here.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_bc_/ {print $3}'); do unset -f "$_f"; done
unset _f

# Red on both the merge commit and the base: check.sh is in every commit.
red_base() {
  echo check.sh >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
}

test_bc_a_red_gate_whose_tests_also_fail_on_the_base_parks_the_run_with_a_base_red_decision() {
  setup_ci
  verified_ticket
  red_base
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "the base is red"
  # The ticket is not charged: still returned and verified, no attempt used.
  assert_eq returned "$(state_get '.tickets["1"].status')"
  assert_eq "1 0" "$(state_get '.tickets["1"] | "\(.attempts) \(.failures // [] | length)"')"
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  # The rerun was on the merge commit's run; the base ran on the commit before the merge.
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "run rerun 9001 -R local/sample --failed"
  assert_eq "$MAIN_HEAD" "$(jq -r .headSha "$FAKE_GH_DIR/run-9002.json")" "the base ran on the integration tip before the merge"
  assert_eq "" "$(ci_branches)" "every ci branch is gone, the base's too"
  # Parked, reason base, with one base-red decision naming the tests and the run.
  assert_eq "1 9002" "$(state_get '.base_park | "\(.ticket) \(.run_id)"')"
  assert_eq null "$(state_get '.ci_park')"
  assert_eq 1 "$(state_get '[.decisions[] | select(.kind == "base-red" and .status == "waiting")] | length')"
  local q=
  q=$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')
  assert_contains "$q" "the base is red: "
  assert_contains "$q" "tests/save.spec.ts:48 Save v3 › loads a v2 save"
  assert_contains "$q" "run 9002"
  assert_eq "base 1" "$(state_get '[.events[] | select(.event == "parked")] | last | "\(.reason) \(.ticket)"')"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "exception")] | length')" "not blocked"
  # Merging waits for the base; status says why.
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "the base is red"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>/dev/null)" "parked base: "
  # Once the base is fixed, the Artisan clears the park and the ticket merges.
  rm "$FAKE_GH_DIR/ci-red-if-file"
  assert_contains "$("$SCRIPTS/wave.sh" unpark-base "$RUN_DIR")" "#1"
  assert_eq null "$(state_get '.base_park')"
  assert_eq decided "$(state_get '[.decisions[] | select(.kind == "base-red")][0].status')"
  assert_eq "base 1" "$(state_get '[.events[] | select(.event == "unparked")] | last | "\(.reason) \(.ticket)"')"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_status 6 "$SCRIPTS/wave.sh" unpark-base "$RUN_DIR"
}

test_bc_state_decide_retry_sends_a_ticket_held_behind_a_base_red_park_back_to_a_worker_with_a_note() {
  setup_ci
  verified_ticket
  red_base
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local id=
  id=$(state_get '[.decisions[] | select(.kind == "base-red")][0].id')
  # A retry needs its note, and only a base-red decision takes one.
  assert_status 2 "$SCRIPTS/state.sh" decide "$RUN_DIR" "$id" retry
  # The ticket goes back to queued with the note kept; no attempt is used, the park is cleared.
  "$SCRIPTS/state.sh" decide "$RUN_DIR" "$id" retry --note "save version is 4 now: update e2e/smoke.spec.ts:101"
  assert_eq "queued 1 0" "$(state_get '.tickets["1"] | "\(.status) \(.attempts) \(.failures // [] | length)"')"
  assert_eq "save version is 4 now: update e2e/smoke.spec.ts:101" "$(state_get '.tickets["1"].steering[-1].note')"
  assert_eq null "$(state_get '.base_park')"
  assert_eq "decided retry" "$(state_get '.decisions[] | select(.id == '"$id"') | "\(.status) \(.choice)"')"
  assert_eq "retry 1" "$(state_get '[.events[] | select(.event == "steered")] | last | "retry \(.ticket)"')"
  assert_status 6 "$SCRIPTS/state.sh" decide "$RUN_DIR" "$id" retry --note again
}

test_bc_state_decide_retry_sends_every_ticket_of_a_parked_merge_batch_back() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  red_base
  merge_batch 1 2
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  "$SCRIPTS/state.sh" decide "$RUN_DIR" "$(state_get '[.decisions[] | select(.kind == "base-red")][0].id')" retry --note "fix the tests"
  assert_eq "queued queued" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq "fix the tests fix the tests" "$(state_get '[.tickets["1","2"].steering[-1].note] | join(" ")')"
  assert_eq null "$(state_get '.base_park')"
}

test_bc_a_red_gate_whose_rerun_passes_merges_files_a_flaky_finding_and_uses_no_attempt() {
  setup_ci
  verified_ticket
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(state_get '.tickets["1"].merge_commit')"
  assert_eq "1 0" "$(state_get '.tickets["1"] | "\(.attempts) \(.failures // [] | length)"')"
  assert_eq "ci true flaky" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed) \(.base_check.verdict)"')"
  assert_eq "" "$(ci_branches)"
  # A flaky-test finding for triage (no ticket in blocks), naming the tests and runs.
  local f=
  f=$(state_get '[.findings[] | select(.title | startswith("Flaky"))] | first | tojson')
  assert_eq 1 "$(state_get '[.findings[] | select(.title | startswith("Flaky"))] | length')"
  assert_eq '[]' "$(jq -c '.blocks' <<<"$f")"
  assert_contains "$(jq -r .title <<<"$f")" "tests/save.spec.ts:48 Save v3 › loads a v2 save"
  assert_contains "$(jq -r .why <<<"$f")" "https://github.com/local/sample/actions/runs/9001"
  assert_contains "$(jq -r .why <<<"$f")" "#1"
  assert_eq "" "$(state_get '.base_park // empty')"
}

# #807: an urgent sync's merge returns through ship_urgent, which used to skip note_flaky.
test_bc_a_flaky_gate_on_an_urgent_sync_still_files_the_flaky_finding() {
  setup_ci
  verified_ticket
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].urgent = true | .tickets["1"].ci_retry = {pre: null, sha: null}'
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged flaky" "$(state_get '.tickets["1"] | "\(.status) \(.suite.base_check.verdict)"')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "urgent-shipped")] | length')" "it took the urgent branch"
  assert_eq 1 "$(state_get '[.findings[] | select(.title | startswith("Flaky"))] | length')"
  assert_contains "$(state_get '[.findings[] | select(.title | startswith("Flaky"))][0].title')" "tests/save.spec.ts:48 Save v3 › loads a v2 save"
}

# #791: with ci_gate.quarantine_file set, a flaky verdict quarantines each
# failing test on the integration branch and files one fix ticket per test.
flaky_with_quarantine() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.quarantine_file = "tests/quarantine.txt"'
  verified_ticket
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
}
RUNSH_TEST="merge-gate: test_mg_a_red_ci_run_requeues_the_ticket"
SAVE_TEST="tests/save.spec.ts:48 Save v3 › loads a v2 save"
CI_URL="https://github.com/local/sample/actions/runs/9001"

test_bc_a_flaky_gate_quarantines_each_failing_test_with_its_run_ticket_and_ci_url() {
  flaky_with_quarantine
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local q= n=
  q=$(git -C "$PROJECT" show run/r1:tests/quarantine.txt)
  # Only the test named in tests/run.sh's form: a Playwright name can't be a line run.sh reads.
  assert_eq 1 "$(grep -c ' #[0-9]* flaky in run r1, ticket #1, CI ' <<<"$q")" "$q"
  n=$(jq -r --arg t "Flaky test: $RUNSH_TEST" 'select(.title == $t) | .number' "$FAKE_GH_DIR"/issue-*.json)
  [ -n "$n" ] || fail "no fix ticket for $RUNSH_TEST"
  assert_contains "$q" "$RUNSH_TEST #$n flaky in run r1, ticket #1, CI $CI_URL"
  assert_not_contains "$q" "expires" "tests/run.sh's format has no expiry (#806)"
  assert_eq '[{"name":"needs-triage"}]' "$(jq -c .labels "$FAKE_GH_DIR/issue-$n.json")"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-$n.json")" "$CI_URL"
  # One fix ticket per quarantined test; the finding names only the others.
  assert_eq 1 "$(jq -s '[.[] | select(.title | startswith("Flaky test: "))] | length' "$FAKE_GH_DIR"/issue-*.json)"
  local f=
  f=$(state_get '[.findings[]? | select(.title | startswith("Flaky"))] | first | .title')
  assert_contains "$f" "$SAVE_TEST"
  assert_not_contains "$f" "$RUNSH_TEST"
  # The run remembers it, for the end gate packet.
  assert_eq 1 "$(state_get '.quarantined | length')"
  assert_eq "$RUNSH_TEST #$n 1 $CI_URL" \
    "$(jq -r --arg t "$RUNSH_TEST" '.quarantined[] | select(.test == $t) | "\(.test) #\(.issue) \(.ticket) \(.url)"' "$RUN_DIR/state.json")"
}

test_bc_a_flaky_gate_on_an_urgent_sync_quarantines_the_failing_test() {
  flaky_with_quarantine
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].urgent = true | .tickets["1"].ci_retry = {pre: null, sha: null}'
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "urgent-shipped")] | length')" "it took the urgent branch"
  assert_contains "$(git -C "$PROJECT" show run/r1:tests/quarantine.txt)" "$RUNSH_TEST #"
  assert_eq 1 "$(state_get '.quarantined | length')"
}

test_bc_a_second_flake_of_a_test_comments_on_its_open_fix_ticket() {
  flaky_with_quarantine
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  jq -n --arg t "Flaky test: $RUNSH_TEST" '{number: 40, title: $t, body: "", state: "open", labels: []}' \
    >"$FAKE_GH_DIR/issue-40.json"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(jq -s --arg t "Flaky test: $RUNSH_TEST" '[.[] | select(.title == $t)] | length' "$FAKE_GH_DIR"/issue-*.json)"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-40.md")" "$CI_URL"
  assert_contains "$(git -C "$PROJECT" show run/r1:tests/quarantine.txt)" "$RUNSH_TEST #40 flaky in run r1"
}

# #806: a quarantine file in templates/ci/quarantine-check.sh's format gets
# lines in that format, with an expiry date, and names with spaces.
TEMPLATE_HEADER="# Known-flaky tests: they run but can't fail the gate until their entry expires.
# One entry per line: <test> <owner ticket> expires <YYYY-MM-DD> <why>"
flaky_with_template_quarantine() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.quarantine_file = "quarantine.txt"'
  verified_ticket
  # The list is on the integration branch, as ci.sh build seeds it.
  local wt=
  wt=$(git -C "$PROJECT" worktree list --porcelain | awk '/^worktree /{w=substr($0, 10)} $0 == "branch refs/heads/run/r1" {print w}')
  printf '%s\n' "$TEMPLATE_HEADER" ${1:+"$1"} >"$wt/quarantine.txt"
  git_quiet -C "$wt" add quarantine.txt
  git_quiet -C "$wt" commit -m "quarantine list"
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
}

test_bc_a_flaky_gate_writes_template_lines_quarantine_check_accepts_with_an_expiry_date() {
  flaky_with_template_quarantine
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local q= n= today= expires= list="$TEST_TMPDIR/quarantine.txt"
  q=$(git -C "$PROJECT" show run/r1:quarantine.txt)
  printf '%s\n' "$q" >"$list"
  today=$(date -u +%Y-%m-%d)
  expires=$(jq -rn 'now + 30 * 86400 | strftime("%Y-%m-%d")')
  # A Playwright name with spaces is quarantined, the template's way.
  n=$(jq -r --arg t "Flaky test: $SAVE_TEST" 'select(.title == $t) | .number' "$FAKE_GH_DIR"/issue-*.json)
  [ -n "$n" ] || fail "no fix ticket for $SAVE_TEST"
  assert_contains "$q" "$SAVE_TEST #$n expires $expires flaky in run r1, ticket #1, CI $CI_URL"
  assert_contains "$q" "$RUNSH_TEST #"
  assert_contains "$q" "$TEMPLATE_HEADER"
  # quarantine-check.sh reads every line, and excuses the test until the date.
  assert_status 0 env QUARANTINE_TODAY="$today" bash "$PLUGIN_ROOT/templates/ci/quarantine-check.sh" --list "$list" check
  assert_contains "$(QUARANTINE_TODAY=$expires N=$SAVE_TEST bash "$PLUGIN_ROOT/templates/ci/quarantine-check.sh" --list "$list" \
    run -- sh -c 'printf "%s\n" "$N" >"$QUARANTINE_FAILED"; exit 1')" "QUARANTINED $SAVE_TEST #$n: failed"
  local after=
  after=$(jq -rn 'now + 31 * 86400 | strftime("%Y-%m-%d")')
  assert_status 1 env QUARANTINE_TODAY="$after" bash "$PLUGIN_ROOT/templates/ci/quarantine-check.sh" --list "$list" check
  # Every failing test was quarantined, so no flaky finding is left.
  assert_eq 0 "$(state_get '[.findings[]? | select(.title | startswith("Flaky"))] | length')"
  assert_eq 3 "$(state_get '.quarantined | length')"
}

test_bc_an_empty_list_beside_the_copied_quarantine_check_gets_template_lines() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.quarantine_file = "quarantine.txt"'
  verified_ticket
  local wt= q=
  wt=$(git -C "$PROJECT" worktree list --porcelain | awk '/^worktree /{w=substr($0, 10)} $0 == "branch refs/heads/run/r1" {print w}')
  # ci.sh build copies the check beside the list; this list has lost its header.
  mkdir -p "$wt/.artisan-agent/ci"
  cp "$PLUGIN_ROOT/templates/ci/quarantine-check.sh" "$wt/.artisan-agent/ci/"
  : >"$wt/quarantine.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "quarantine check"
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  q=$(git -C "$PROJECT" show run/r1:quarantine.txt)
  printf '%s\n' "$q" >"$TEST_TMPDIR/quarantine.txt"
  assert_contains "$q" "$SAVE_TEST #"
  assert_status 0 bash "$PLUGIN_ROOT/templates/ci/quarantine-check.sh" --list "$TEST_TMPDIR/quarantine.txt" check
}

test_bc_a_second_flake_in_template_format_comments_and_adds_no_second_line() {
  flaky_with_template_quarantine "$SAVE_TEST #41 expires 2999-01-01 earlier flake"
  jq -n --arg t "Flaky test: $SAVE_TEST" '{number: 41, title: $t, body: "", state: "open", labels: []}' \
    >"$FAKE_GH_DIR/issue-41.json"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-41.md")" "$CI_URL"
  assert_eq 1 "$(git -C "$PROJECT" show run/r1:quarantine.txt | grep -cF "$SAVE_TEST #")"
}

test_bc_a_test_that_fails_on_both_tries_is_not_quarantined() {
  flaky_with_quarantine
  local tip=
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  merge_1
  [ "$MERGE_STATUS" != 0 ] || fail "a red rerun merged"
  assert_eq "$tip" "$(git -C "$PROJECT" rev-parse run/r1)"
  assert_eq 0 "$(jq -s '[.[] | select(.title | startswith("Flaky test: "))] | length' "$FAKE_GH_DIR"/issue-*.json 2>/dev/null || echo 0)"
  assert_eq 0 "$(state_get '.quarantined // [] | length')"
}

# #458: a base-red park names the failed job and step beside the tests, and
# marks a network or runner error as flaky.
test_bc_a_base_red_park_names_the_failed_step_and_marks_flaky_only_when_no_test_is_named() {
  setup_ci
  verified_ticket
  red_base
  jq -c '[.jobs[].name]' "$TESTS_DIR/fixtures/ci-jobs/runner-lost.json" >"$FAKE_GH_DIR/ci-jobs"
  jq -c '[.jobs[] | {key: .name, value: {steps, annotations}}] | from_entries' "$TESTS_DIR/fixtures/ci-jobs/runner-lost.json" >"$FAKE_GH_DIR/ci-job-details"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "unit Run tests true" "$(state_get '.base_park.failed_steps[0] | "\(.job) \(.step) \(.error | test("lost communication"))"')"
  assert_eq false "$(state_get '.base_park.flaky')" "a named test is a real failure, not flaky"
  local q=
  q=$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')
  assert_contains "$q" "failed step: unit: Run tests"
  assert_not_contains "$q" "looks flaky"
}

# #437: gh 2.46 has no `attempt` JSON field. The gate reads the attempt and
# the failed log through the REST API, so a red run still gets its rerun
# seen, its failing tests named and the base judged, with no wait for the deadline.
test_bc_on_gh_2_46_a_red_gate_sees_its_rerun_names_the_tests_and_judges_the_base() {
  setup_ci
  verified_ticket
  touch "$FAKE_GH_DIR/gh-old"
  red_base
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "the base is red"
  assert_contains "$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')" "tests/save.spec.ts:48 Save v3 › loads a v2 save"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "run rerun 9001 -R local/sample --failed"
}

# A base run that lost a job to a runner shortage (#261): the merge commit
# fails for real (hello.txt), the base's macos job is cancelled "not acquired
# by Runner" while its other job passed. The base run is rerun, its cancelled
# job only, once; the plan's config sets the runner wait to zero minutes.
base_short() { # [attempts the shortage lasts]
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  echo 2 >"$FAKE_GH_DIR/ci-no-runner-from-run"
  [ -z "${1:-}" ] || echo "$1" >"$FAKE_GH_DIR/ci-no-runner-attempts"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.runner_wait_minutes = [0, 0]'
}

test_bc_a_base_run_still_short_of_runners_after_one_rerun_is_unjudged_never_red() {
  setup_ci
  verified_ticket
  base_short
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(grep -c '^run rerun 9002 -R local/sample --failed' "$FAKE_GH_DIR/calls")" "the base run is rerun once"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "api repos/local/sample/check-runs/900202/annotations"
  assert_eq null "$(state_get '.base_park | tojson')" "the base is not called red"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "base-red")] | length')"
  assert_eq "unchecked null" "$(state_get '.tickets["1"].suite.base_check | "\(.verdict) \(.base.conclusion)"')"
  assert_contains "$(state_get '.tickets["1"].suite.base_check.base.unjudged')" "not acquired by Runner"
  assert_eq "" "$(ci_branches)"
}

test_bc_a_flaky_merge_run_does_not_wait_on_or_rerun_a_base_short_of_runners() {
  setup_ci
  verified_ticket
  base_short
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq flaky "$(state_get '.tickets["1"].suite.base_check.verdict')"
  assert_eq 0 "$(grep -c '^run rerun 9002' "$FAKE_GH_DIR/calls")" "the base cannot change a flaky verdict"
}

test_bc_a_base_run_whose_rerun_finds_runners_and_passes_is_judged_green() {
  setup_ci
  verified_ticket
  base_short 1
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(grep -c '^run rerun 9002 -R local/sample --failed' "$FAKE_GH_DIR/calls")"
  assert_eq "new success" "$(state_get '.tickets["1"].suite.base_check | "\(.verdict) \(.base.conclusion)"')"
  assert_eq null "$(state_get '.base_park | tojson')"
}

test_bc_a_base_run_whose_rerun_fails_for_real_stays_red() {
  setup_ci
  verified_ticket
  base_short 1
  echo failure >"$FAKE_GH_DIR/ci-rerun-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(grep -c '^run rerun 9002 -R local/sample --failed' "$FAKE_GH_DIR/calls")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "the base is red"
  assert_eq "1 9002" "$(state_get '.base_park | "\(.ticket) \(.run_id)"')"
}

test_bc_only_failures_new_against_the_base_go_to_the_retry() {
  setup_ci
  verified_ticket
  red_base
  # The base fails only the two e2e tests; the merge fails the unit test too.
  grep '^e2e' "$TESTS_DIR/fixtures/ci-logs/failed.log" >"$FAKE_GH_DIR/ci-log-failed-9002"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq queued "$(state_get '.tickets["1"].status')" "a failed attempt, requeued"
  assert_eq "1 ci" "$(state_get '.tickets["1"] | "\(.failures | length) \(.failures[0].kind)"')"
  assert_eq '["merge-gate: test_mg_a_red_ci_run_requeues_the_ticket"]' \
    "$(state_get '[.tickets["1"].failures[0].ci.failing_tests.tests[].name] | tojson')" "only the new failure"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "test_mg_a_red_ci_run_requeues_the_ticket"
  assert_not_contains "$(state_get '.tickets["1"].failures[0].reason')" "save.spec.ts"
  assert_eq null "$(state_get '.base_park')"
  assert_eq new "$(state_get '.tickets["1"].suite.base_check.verdict')"
  # The retry's notes list only the new failure.
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  assert_contains "$(cat "$RUN_DIR/prompts/1.2.md")" "test_mg_a_red_ci_run_requeues_the_ticket"
  assert_not_contains "$(cat "$RUN_DIR/prompts/1.2.md")" "Save v3"
  wait_for "$RUN_DIR/results/1.2.exit.json" 30
}

test_bc_a_merge_failing_a_test_the_base_does_not_charges_the_ticket_when_the_base_fails_another() {
  setup_ci
  verified_ticket
  red_base
  # The base fails other named tests (a flake): none of the merge's tests are on it.
  sed 's/Save v3/Other/g; s/Comic/Flake/g' "$TESTS_DIR/fixtures/ci-logs/failed.log" >"$FAKE_GH_DIR/ci-log-failed-9002"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq new "$(state_get '.tickets["1"].suite.base_check.verdict')"
  assert_eq "1 ci" "$(state_get '.tickets["1"] | "\(.failures | length) \(.failures[0].kind)"')"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "save.spec.ts"
  assert_eq null "$(state_get '.base_park')"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "base-red")] | length')"
}

test_bc_a_red_merge_whose_tests_cannot_be_named_is_unchecked_never_base_red() {
  setup_ci
  verified_ticket
  red_base
  # No test named in either log (an empty log, as gh run view --log-failed gave in p432-1126).
  printf '' >"$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq unchecked "$(state_get '.tickets["1"].suite.base_check.verdict')"
  assert_eq "1 ci" "$(state_get '.tickets["1"] | "\(.failures | length) \(.failures[0].kind)"')"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "couldn't name the failing tests"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "actions/runs/9001"
  assert_eq null "$(state_get '.base_park')"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "base-red")] | length')"
}

test_bc_a_base_whose_tests_cannot_be_named_is_unchecked_never_base_red() {
  setup_ci
  verified_ticket
  red_base
  printf '' >"$FAKE_GH_DIR/ci-log-failed-9002"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq unchecked "$(state_get '.tickets["1"].suite.base_check.verdict')"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "couldn't name the base's failing tests"
  assert_eq null "$(state_get '.base_park')"
}

test_bc_a_merge_batch_on_a_red_base_parks_with_every_ticket_left_verified() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  red_base
  local pre=
  pre=$(git -C "$PROJECT" rev-parse run/r1)
  merge_batch 1 2
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "returned returned" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq "0 0" "$(state_get '[.tickets["1","2"].failures // [] | length] | join(" ")')"
  assert_eq "$pre" "$(git -C "$PROJECT" rev-parse run/r1)" "nothing merged"
  assert_eq "$pre" "$(jq -r .headSha "$FAKE_GH_DIR/run-9002.json")" "the base is the batch's base"
  assert_eq 1 "$(gates)" "one gate: the base was red, so no split"
  assert_eq '["1","2"]' "$(state_get '.base_park.tickets | tojson')"
  assert_eq null "$(state_get '.merge_batch')"
  assert_contains "$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')" "merge batch 1"
  assert_contains "$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')" "the base is red: "
  assert_eq "" "$(ci_branches)"
  rm "$FAKE_GH_DIR/ci-red-if-file"
  "$SCRIPTS/wave.sh" unpark-base "$RUN_DIR" >/dev/null
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
}

test_bc_a_flaky_gate_in_a_merge_batch_merges_the_batch_without_a_split() {
  setup_batch
  ready 1 a.txt
  ready 2 b.txt
  echo b.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo success >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_batch 1 2
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged merged" "$(state_get '[.tickets["1","2"].status] | join(" ")')"
  assert_eq 1 "$(gates)"
  assert_eq 1 "$(state_get '[.findings[] | select(.title | startswith("Flaky"))] | length')"
  assert_contains "$(state_get '[.findings[] | select(.title | startswith("Flaky"))][0].why')" "merge batch 1"
}

test_bc_each_merge_logs_its_ci_wait_and_the_reports_show_it_per_merge_and_in_total() {
  setup_ci 30 '["1","2"]'   # two tickets: the run is still open for its digest
  verified_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local ev=
  ev=$(state_get '[.events[] | select(.event == "ci-wait")] | last | tojson')
  assert_eq "1 success" "$(jq -r '"\(.ticket) \(.outcome)"' <<<"$ev")"
  jq -e '.minutes | type == "number" and . >= 0' <<<"$ev" >/dev/null || fail "no minutes: $ev"
  local report=
  report=$("$SCRIPTS/wave.sh" report "$RUN_DIR")
  assert_eq '1 ["1"]' "$(jq -c -r '"\(.ci_wait.merges | length) \(.ci_wait.merges[0].tickets | tojson)"' <<<"$report")"
  jq -e '.ci_wait.total_minutes | type == "number"' <<<"$report" >/dev/null || fail "no total: $report"
  local digest=
  digest=$("$SCRIPTS/run-digest.sh" --run-dir "$RUN_DIR" --peek)
  assert_contains "$digest" "CI wait: "
  assert_contains "$digest" "#1 "
}

# A gate runner that died mid base check is resumed (--resume) on its same
# run, whose failed jobs were already rerun (attempt 2): no second rerun, and
# a rerun that passed is still flaky.
resumed_gate() { # conclusion of attempt 2
  local sha=
  sha=$(git -C "$PROJECT" rev-parse HEAD)
  git_quiet -C "$PROJECT" push -q origin "$sha:refs/heads/ci/r1-x"
  jq -n --arg sha "$sha" --arg c "$1" '{databaseId: 9001, attempt: 2, workflowName: "ci.yml", headBranch: "ci/r1-x",
      headSha: $sha, event: "workflow_dispatch", status: "completed", conclusion: $c,
      url: "https://github.com/local/sample/actions/runs/9001", createdAt: "2026-11-14T10:00:00Z",
      updatedAt: "2026-11-14T10:05:00Z", jobs: [{name: "bash 5.2", status: "completed", conclusion: $c}]}' \
    >"$FAKE_GH_DIR/run-9001.json"
  RESUMED_STATUS=0
  RESUMED=$("$MG" ci --provider github-actions --repo local/sample --workflow ci.yml --branch ci/r1-x --sha "$sha" --dir "$PROJECT" \
    --timeout-minutes 1 --resume --base "$sha" 2>/dev/null) || RESUMED_STATUS=$?
}

test_bc_a_resumed_gate_whose_rerun_passed_is_flaky_and_reruns_nothing() {
  setup_ci
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  resumed_gate success
  assert_eq 0 "$RESUMED_STATUS" "$RESUMED"
  assert_eq "flaky 2" "$(jq -r '"\(.base_check.verdict) \(.base_check.rerun.attempt)"' <<<"$RESUMED")"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run rerun"
}

test_bc_a_resumed_gate_whose_rerun_failed_checks_the_base_without_a_second_rerun() {
  setup_ci
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  resumed_gate failure
  assert_eq 7 "$RESUMED_STATUS" "$RESUMED"
  assert_eq "new success" "$(jq -r '"\(.base_check.verdict) \(.base_check.base.conclusion)"' <<<"$RESUMED")"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run rerun"
}

test_bc_a_red_gate_records_a_gate_red_event_naming_ticket_and_tests() {
  setup_ci
  verified_ticket
  red_base
  grep '^e2e' "$TESTS_DIR/fixtures/ci-logs/failed.log" >"$FAKE_GH_DIR/ci-log-failed-9002"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "gate-red")] | length')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "gate-red")][0].ticket')"
  assert_contains "$(state_get '[.events[] | select(.event == "gate-red")][0].tests')" "test_mg_a_red_ci_run_requeues_the_ticket"
  assert_contains "$(state_get '[.events[] | select(.event == "gate-red")][0].next')" "queued for attempt 2"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "gate-unnamed")] | length')"
}

test_bc_a_red_gate_that_cannot_name_tests_records_its_own_event_shown_in_status() {
  setup_ci
  verified_ticket
  red_base
  printf '' >"$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "gate-unnamed")] | length')"
  assert_contains "$(state_get '[.events[] | select(.event == "gate-unnamed")][0].url')" "actions/runs/9001"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>&1)" "unreadable merge gate: #1"
}

# A red base after selection-only merge gates is a miss (#844, ADR 0008): when
# tickets merged on their selection since the last full green run, the base
# check's red base is split to the ticket whose merge turned it red. The
# batch that found it uses no attempt, and its park clears once the miss's
# rework merges. When the named ticket passes on its own branch, the failure
# needs an earlier merge too: an interaction miss names both tickets.

IWT_844=
# earlier_merge ticket file [check.sh-content]: ticket's branch (from the run's
# base) adds file, and check.sh when given; merged into the integration
# branch, recorded merged with a gate that ran a selection.
earlier_merge() {
  local t="$1" f="$2" check="${3:-}" wt="$TEST_TMPDIR/branch-$1" c=
  IWT_844=$(state_get '.integration.worktree')
  [ -f "$FAKE_GH_DIR/issue-$t.json" ] \
    || jq -n --argjson n "$t" '{number: $n, title: "Ticket \($n)", state: "open", labels: [], body: "- [ ] it works"}' >"$FAKE_GH_DIR/issue-$t.json"
  git_quiet -C "$PROJECT" worktree add -b "agent/$t" "$wt" "$MAIN_HEAD"
  echo x >"$wt/$f"
  [ -z "$check" ] || printf '%s\n' "$check" >"$wt/check.sh"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "ticket $t"
  git_quiet -C "$IWT_844" merge --no-ff --no-edit -m "Merge #$t into run/r1" "agent/$t"
  c=$(git -C "$IWT_844" rev-parse HEAD)
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets[$t] = ((.tickets[$t] // {attempts: 1, failures: []})
      + {status: "merged", branch: $b, merge_commit: $c, suite: {passed: true, mode: "ci", scope: "selection"}})
    | .plan.tickets[$t] = ((.plan.tickets[$t] // .plan.tickets["1"]) + {title: "Ticket \($t)"})' \
    --arg t "$t" --arg b "agent/$t" --arg c "$c"
}

# Ticket 1 verified; #2's merge broke the base (BROKEN fails check.sh), #3's
# merge came after; both gated on a selection.
selection_miss_ready() {
  setup_ci
  verified_ticket
  earlier_merge 2 BROKEN
  earlier_merge 3 c.txt
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
}

test_bc_a_red_base_after_selection_merges_is_a_miss_named_to_the_ticket_not_charged_to_the_merge() {
  selection_miss_ready
  local m2= m3=
  m2=$(state_get '.tickets["2"].merge_commit'); m3=$(state_get '.tickets["3"].merge_commit')
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  # Recorded as a miss on #2, caught at #1's merge gate.
  assert_eq 1 "$(state_get '.misses | length')"
  assert_eq "2 merge $m2 $m3 false" "$(state_get '.misses[0] | "\(.ticket) \(.caught_at) \(.merge_commit) \(.tip) \(.interaction // false)"')"
  assert_eq "tests/save.spec.ts:48 Save v3 › loads a v2 save" "$(state_get '.misses[0].test')"
  assert_eq '["2","3"]' "$(state_get '.misses[0].merges | tostring')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "miss" and .caught_at == "merge")] | length')"
  # #1 is not charged: returned, verified, no attempt used.
  assert_eq "returned 1 0 pass" "$(state_get '.tickets["1"] | "\(.status) \(.attempts) \(.failures // [] | length) \(.evidence.verdict)"')"
  # A high-risk rework of #2 joins the run; the park names it.
  local rw=
  rw=$(state_get '.misses[0].rework')
  [ -n "$rw" ] && [ "$rw" != null ] || fail "no rework filed for the miss"
  assert_eq "2 high" "$(state_get ".plan.tickets[\"$rw\"] | \"\(.rework_of) \(.risk_floor)\"")"
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-$rw.json")" "Rework #2"
  assert_eq "$rw" "$(state_get '.base_park.miss.rework')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "#$rw"
  # The integration worktree is back on the branch at its tip.
  assert_eq "refs/heads/run/r1" "$(git -C "$IWT_844" symbolic-ref -q HEAD)"
  assert_eq "$m3" "$(git -C "$IWT_844" rev-parse HEAD)"
}

test_bc_a_red_base_after_full_gates_only_is_a_plain_red_base_with_no_miss() {
  selection_miss_ready
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["2"].suite.scope = "full" | .tickets["3"].suite.scope = "full"'
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 0 "$(state_get '(.misses // []) | length')"
  assert_eq null "$(state_get '.base_park.miss')"
}

test_bc_the_miss_rework_merges_through_the_park_and_its_merge_clears_the_park() {
  selection_miss_ready
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local rw=
  rw=$(state_get '.misses[0].rework')
  # The base is fixed by the rework (CI green from here on).
  rm "$FAKE_GH_DIR/ci-red-if-file"
  WORKER_FILE=fixed.txt WORKER_TEXT=hi "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" "$rw" >/dev/null
  wait_for "$RUN_DIR/results/$rw.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" "$rw" >/dev/null
  wait_for "$RUN_DIR/results/verify-$rw.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" "$rw" >/dev/null
  # #1 still waits; the rework merges through the park.
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" "$rw" >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  assert_eq 0 "$MERGE_STATUS" "rework merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get ".tickets[\"$rw\"].status")"
  # The park is cleared by the rework's merge; a miss's park asked the Artisan nothing.
  assert_eq null "$(state_get '.base_park')"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "base-red")] | length')"
  assert_eq "base #$rw" "$(state_get '[.events[] | select(.event == "unparked")] | last | "\(.reason) #\(.by | ltrimstr("rework #"))"')"
  # #1 then merges without using an attempt.
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "merged 1" "$(state_get '.tickets["1"] | "\(.status) \(.attempts)"')"
}

test_bc_a_miss_split_leaves_no_untracked_suite_output_in_the_integration_worktree() {
  setup_ci
  verified_ticket
  # The suite writes a file the repo's .gitignore does not cover.
  earlier_merge 2 BROKEN
  # The repo excludes a file named x, and #3's suite writes both kinds of file.
  echo x >>"$(git -C "$IWT_844" rev-parse --path-format=absolute --git-path info/exclude)"
  earlier_merge 3 c.txt 'echo junk >suite-output.tmp; echo log >x; [ ! -e BROKEN ] && echo "suite ok"'
  echo BROKEN >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get '.misses | length')"
  assert_eq "" "$(git -C "$IWT_844" status --porcelain)"
  [ ! -e "$IWT_844/suite-output.tmp" ] || fail "the untracked suite output is still there"
  # Ignored files are left alone.
  [ -e "$IWT_844/x" ] || fail "the ignored file was removed"
}

test_bc_a_named_ticket_that_passes_on_its_own_branch_is_an_interaction_miss_naming_both() {
  setup_ci
  verified_ticket
  # #2 adds A.txt, harmless alone; #3's check.sh fails with A.txt, but its own branch has none.
  earlier_merge 2 A.txt
  earlier_merge 3 c.txt 'echo junk >suite-output.tmp; [ ! -e A.txt ] && [ ! -e BROKEN ] && echo "suite ok"'
  echo A.txt >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "3 true 2" "$(state_get '.misses[0] | "\(.ticket) \(.interaction) \(.with)"')"
  assert_eq '["3","2"]' "$(state_get '.misses[0].tickets | tostring')"
  local rw= title=
  rw=$(state_get '.misses[0].rework')
  [ -n "$rw" ] && [ "$rw" != null ] || fail "no rework filed for the interaction miss"
  title=$(jq -r .title "$FAKE_GH_DIR/issue-$rw.json")
  assert_contains "$title" "#3"
  assert_contains "$title" "#2"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-$rw.json")" "#2"
  assert_eq "3 2 high" "$(state_get ".plan.tickets[\"$rw\"] | \"\(.rework_of) \(.interaction_with) \(.risk_floor)\"")"
  # The worktree is back on the branch at its tip, with no suite output left.
  assert_eq "refs/heads/run/r1" "$(git -C "$IWT_844" symbolic-ref -q HEAD)"
  assert_eq "" "$(git -C "$IWT_844" status --porcelain)"
}

test_bc_a_red_base_ci_finds_but_the_local_suite_passes_is_a_plain_red_base_not_a_miss() {
  setup_ci
  verified_ticket
  earlier_merge 2 x.txt
  earlier_merge 3 c.txt
  # CI fails on c.txt; here check.sh passes on every commit, so no split can name a ticket.
  echo c.txt >"$FAKE_GH_DIR/ci-red-if-file"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 0 "$(state_get '(.misses // []) | length')"
  assert_eq 1 "$(state_get '[.decisions[] | select(.kind == "base-red" and .status == "waiting")] | length')"
}

test_bc_a_miss_rework_whose_gate_finds_the_base_still_red_is_charged_and_the_park_holds() {
  selection_miss_ready
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  local rw=
  rw=$(state_get '.misses[0].rework')
  WORKER_FILE=notfixed.txt WORKER_TEXT=hi "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" "$rw" >/dev/null
  wait_for "$RUN_DIR/results/$rw.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" "$rw" >/dev/null
  wait_for "$RUN_DIR/results/verify-$rw.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" "$rw" >/dev/null
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" "$rw" >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
  # The rework didn't fix the base: its gate is red and charged to it, not a free re-park.
  assert_eq 7 "$MERGE_STATUS" "rework merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get ".tickets[\"$rw\"].failures | length")"
  assert_eq "$rw" "$(state_get '.base_park.miss.rework')"
}
