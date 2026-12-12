# The merge gate on CI (#139, merge-gate.sh, wave.sh merge): on a machine
# whose merge_gate resolves to ci, a merge runs no suite here; it pushes the
# merge commit to a unique ci/* branch, dispatches the project's gate
# workflow and gates on that run's conclusion for that exact commit. Built on
# wave.test.sh's run (fake `claude`, fake `gh` over a folder tracker, whose
# workflow runs read the test's bare origin).

. "$TESTS_DIR/wave.test.sh"
# Only this file's tests run here; wave.test.sh's run in their own file.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_mg_/ {print $3}'); do unset -f "$_f"; done
unset _f

MG="$PLUGIN_ROOT/scripts/merge-gate.sh"

# A run whose project has a bare origin (where CI reads the ci/* branch), a
# gate workflow recorded in the plan's config, and a suite that leaves a mark
# when it runs here.
setup_ci() { # [timeout-minutes] [scope-json]
  setup_wave "${2:-}"
  ORIGIN="$TEST_TMPDIR/origin.git"
  git_quiet clone --bare "$PROJECT" "$ORIGIN"
  git_quiet -C "$PROJECT" remote add origin "$ORIGIN"
  export FAKE_GH_REMOTE="$ORIGIN" ARTISAN_CI_POLL_SECONDS=0 ARTISAN_MERGE_GATE=ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate = {workflow: "ci.yml", timeout_minutes: $m}
    | .plan.suite_command = ("touch " + $mark + " && sh check.sh")' \
    --argjson m "${1:-30}" --arg mark "$TEST_TMPDIR/suite-ran-here"
}

# Ticket 1 returned and verified (wave.sh merge's preconditions).
verified_ticket() {
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >/dev/null
}

MERGE_STATUS=
merge_1() {
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
}

ci_branches() { git -C "$ORIGIN" for-each-ref --format='%(refname:short)' 'refs/heads/ci/'; }

test_mg_a_green_ci_run_for_the_merge_commit_records_the_merge_and_no_suite_runs_here() {
  setup_ci
  verified_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran on this machine"
  local sha=
  sha=$(git -C "$PROJECT" rev-parse run/r1)
  assert_eq "$sha" "$(state_get '.tickets["1"].merge_commit')"
  # The suite record names the mode and cites the run.
  assert_eq "ci true 9001 success" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed) \(.run_id) \(.conclusion)"')"
  assert_eq "https://github.com/local/sample/actions/runs/9001" "$(state_get '.tickets["1"].suite.url')"
  assert_eq '[{"name":"bash 5.2","conclusion":"success"},{"name":"bash 3.2","conclusion":"success"}]' \
    "$(state_get '.tickets["1"].suite.jobs | tojson')"
  assert_eq "$sha" "$(jq -r .headSha "$FAKE_GH_DIR/run-9001.json")" "CI ran the merge commit itself"
  # A unique ci/* branch was dispatched on, then deleted.
  local branch=
  branch=$(state_get '.tickets["1"].suite.branch')
  case "$branch" in ci/r1-1-1-*) ;; *) fail "branch $branch is not ci/<run>-<ticket>-<attempt>-<ts>" ;; esac
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "workflow run ci.yml -R local/sample --ref $branch"
  assert_eq "" "$(ci_branches)" "the ci branch is gone after a pass"
  assert_eq null "$(state_get '.ci_gate')" "no gate left in progress"
}

test_mg_auto_follows_the_runs_project_when_a_merge_is_called_from_outside_it() {
  setup_ci
  unset ARTISAN_MERGE_GATE
  rm "$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  mkdir -p "$PROJECT/.artisan-agent"
  printf 'ci_gate:\n  workflow: ci.yml\n' >>"$PROJECT/.artisan-agent/config.yml"
  verified_ticket
  cd "$TEST_TMPDIR"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq ci "$(state_get '.tickets["1"].suite.mode')"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran on this machine"
}

# A red CI run whose failed jobs' log is the canned Playwright and run.sh
# output in fixtures/ci-logs (gh run view --log-failed). Red because of the
# ticket's hello.txt, so the base (#195) stays green and the rerun red.
red_ci_with_log() { # conclusion
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo "${1:-failure}" >"$FAKE_GH_DIR/ci-red-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
}

test_mg_failed_tests_reads_the_job_test_place_and_assertion_from_the_failed_log() {
  setup_ci
  red_ci_with_log
  echo '{"databaseId": 9001, "status": "completed", "conclusion": "failure"}' >"$FAKE_GH_DIR/run-9001.json"
  local out=
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq 3 "$(jq '.tests | length' <<<"$out")" "$out"
  assert_eq '{"job":"e2e (chromium)","name":"Save v3 › loads a v2 save","where":"tests/save.spec.ts:48","message":"Error: expect(received).toEqual(expected) // deep equality"}' \
    "$(jq -c '.tests[0]' <<<"$out")"
  assert_eq '{"job":"e2e (chromium)","name":"Comic › shows the third panel","where":"tests/comic.spec.ts:115","message":"Error: Timed out 5000ms waiting for expect(locator).toBeVisible()"}' \
    "$(jq -c '.tests[1]' <<<"$out")"
  assert_eq '{"job":"unit (bash 5.2)","name":"merge-gate: test_mg_a_red_ci_run_requeues_the_ticket","where":null,"message":"assert_eq: expected [queued], got [blocked]"}' \
    "$(jq -c '.tests[2]' <<<"$out")"
  assert_eq "3 false" "$(jq -r '"\(.total) \(.truncated)"' <<<"$out")"
  # Capped: --max keeps the first N and says how many there were.
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001 --max 1)
  assert_eq "1 3 true" "$(jq -r '"\(.tests | length) \(.total) \(.truncated)"' <<<"$out")"
  # A log with no test it can name: the end of the log's error lines instead.
  printf 'build\tRun make\t2026-11-14T10:00:00.0000000Z make: *** [all] Error 2\nbuild\tRun make\t2026-11-14T10:00:01.0000000Z ##[error]Process completed with exit code 2.\n' >"$FAKE_GH_DIR/ci-log-failed"
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq 0 "$(jq '.tests | length' <<<"$out")"
  assert_eq '["build: make: *** [all] Error 2","build: ##[error]Process completed with exit code 2."]' "$(jq -c '.excerpt' <<<"$out")"
  # No log to read: an empty list that says why, never an error.
  rm -f "$FAKE_GH_DIR/ci-log-failed"
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq "0 true" "$(jq -r '"\(.tests | length) \(.why != null)"' <<<"$out")"
}

test_mg_failed_tests_reads_playwright_names_from_the_check_run_annotations_when_the_log_names_none() {
  # A project whose reporter step prints the summary and ignores Playwright's
  # exit code: the log holds no test, the failed job's annotations do (#457).
  setup_ci
  printf 'e2e\tRun\t2026-11-14T10:00:00.0000000Z ##[error]Process completed with exit code 1.\n' >"$FAKE_GH_DIR/ci-log-failed"
  echo '{"databaseId": 9001, "status": "completed", "conclusion": "failure", "jobs": [{"databaseId": 1, "name": "e2e", "conclusion": "failure", "annotations": [{"annotation_level": "failure", "title": "2 failed", "message": "[chromium] › e2e/smoke.spec.ts:101:3 › Smoke › saves version 3 (Riley A)\n[chromium] › e2e/smoke.spec.ts:101:3 › Smoke › saves version 3 (Riley B)"}]}]}' >"$FAKE_GH_DIR/run-9001.json"
  local out=
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq '[{"job":"e2e","name":"Smoke › saves version 3 (Riley A)","where":"e2e/smoke.spec.ts:101","message":null},{"job":"e2e","name":"Smoke › saves version 3 (Riley B)","where":"e2e/smoke.spec.ts:101","message":null}]' \
    "$(jq -c '.tests' <<<"$out")" "$out"
  # A log that names a test is read as before: the annotations are not consulted.
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq 3 "$(jq '.tests | length' <<<"$out")" "$out"
}

test_mg_failed_tests_never_names_a_flaky_or_quarantined_test_or_takes_its_output() {
  # run.sh --rerun-failed and the quarantine (#198): FLAKY and QUARANTINED
  # lines, with output indented below, after a FAIL that printed none.
  setup_ci
  red_ci_with_log
  echo '{"databaseId": 9001, "status": "completed", "conclusion": "failure"}' >"$FAKE_GH_DIR/run-9001.json"
  local ts='2026-11-14T10:00:00.0000000Z' out=
  {
    printf 'unit\tRun\t%s %s\n' "$ts" "FAIL sample: test_real"
    printf 'unit\tRun\t%s %s\n' "$ts" "FLAKY sample: test_flaky"
    printf 'unit\tRun\t%s %s\n' "$ts" "     assert_eq: the flaky one's message"
    printf 'unit\tRun\t%s %s\n' "$ts" "QUARANTINED sample: test_q #190: failed"
    printf 'unit\tRun\t%s %s\n' "$ts" "     assert_eq: the quarantined one's message"
  } >"$FAKE_GH_DIR/ci-log-failed"
  out=$("$MG" failed-tests --provider github-actions --repo local/sample --run-id 9001)
  assert_eq '[{"job":"unit","name":"sample: test_real","where":null,"message":null}]' "$(jq -c '.tests' <<<"$out")"
}

# Saved job responses (fixtures/ci-jobs): what gh run view --json jobs and
# the check-runs annotations served for a run that went red without a test
# failing (#420). The fake serves the run's jobs from the fixture.
saved_jobs() { # fixture: the run 9001 file and its jobs, as the fixture saved them
  jq -c '.' "$TESTS_DIR/fixtures/ci-jobs/$1.json" >"$FAKE_GH_DIR/run-9001.json"
}

# job_details fixture: the fake's ci-jobs and ci-job-details for a dispatched run.
job_details() {
  jq -c '[.jobs[].name]' "$TESTS_DIR/fixtures/ci-jobs/$1.json" >"$FAKE_GH_DIR/ci-jobs"
  jq -c '[.jobs[] | {key: .name, value: {steps, annotations}}] | from_entries' "$TESTS_DIR/fixtures/ci-jobs/$1.json" >"$FAKE_GH_DIR/ci-job-details"
}

test_mg_infra_failure_names_the_failed_step_and_error_when_only_an_upload_step_failed() {
  setup_ci
  saved_jobs artifact-quota
  local out=
  out=$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001)
  assert_eq true "$(jq -r .infrastructure <<<"$out")" "$out"
  assert_eq '[{"job":"e2e (1/2)","step":"Upload test results","error":"Failed to CreateArtifact: Artifact storage quota has been hit. Unable to upload any new artifacts."},{"job":"e2e (2/2)","step":"Upload test results","error":"Failed to CreateArtifact: Artifact storage quota has been hit. Unable to upload any new artifacts."}]'     "$(jq -c .failed_steps <<<"$out")"
}

test_mg_infra_failure_takes_a_job_that_failed_with_no_failed_step_as_a_lost_runner() {
  setup_ci
  saved_jobs runner-lost
  local out=
  out=$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001)
  assert_eq true "$(jq -r .infrastructure <<<"$out")" "$out"
  assert_eq '[{"job":"unit","step":"Run tests","error":"The self-hosted runner lost communication with the server. Verify the machine is running and has a healthy network connection."}]' \
    "$(jq -c .failed_steps <<<"$out")"
}

test_mg_infra_failure_marks_a_network_or_runner_error_flaky_and_an_artifact_quota_not() {
  setup_ci
  local out=
  saved_jobs runner-lost
  out=$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001)
  assert_eq true "$(jq -r .flaky <<<"$out")" "a lost runner is flaky: $out"
  saved_jobs artifact-quota
  out=$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001)
  assert_eq false "$(jq -r .flaky <<<"$out")" "a full artifact quota stays: $out"
  saved_jobs test-failed
  assert_eq false "$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001 | jq -r .flaky)"
}

test_mg_infra_failure_is_false_when_a_test_step_failed_beside_an_upload_step() {
  setup_ci
  saved_jobs test-failed
  local out=
  out=$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001)
  assert_eq false "$(jq -r .infrastructure <<<"$out")" "$out"
  assert_eq '["Run tests","Upload test results"]' "$(jq -c '[.failed_steps[].step]' <<<"$out")" "all the failed steps are still named"
}

test_mg_infra_failure_is_false_for_a_test_step_whose_name_only_mentions_upload_cache_or_checkout() {
  setup_ci
  jq -c '.jobs[0].steps |= map(if .name == "Run e2e tests" then .name = "Run checkout and cache tests" | .conclusion = "failure" else . end)
      | .jobs[0].steps |= map(select(.name != "Upload test results")) | .jobs |= [.[0]]' \
    "$TESTS_DIR/fixtures/ci-jobs/artifact-quota.json" >"$FAKE_GH_DIR/run-9001.json"
  assert_eq false "$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001 | jq -r .infrastructure)"
}

test_mg_infra_failure_is_false_for_a_cancelled_step_whose_job_names_no_lost_runner() {
  setup_ci
  jq -c '.jobs[0].annotations = [{annotation_level: "failure", message: "The job exceeded the maximum execution time of 10 minutes."}]' \
    "$TESTS_DIR/fixtures/ci-jobs/runner-lost.json" | jq -c '.jobs[0] as $j | .jobs[0] = ($j | del(.annotations))' >"$FAKE_GH_DIR/run-9001.json"
  assert_eq false "$("$MG" infra-failure --provider github-actions --repo local/sample --run-id 9001 | jq -r .infrastructure)"
}

test_mg_an_infrastructure_failure_parks_on_ci_naming_the_step_and_error_and_uses_no_attempt() {
  setup_ci
  verified_ticket
  red_ci_with_log
  printf '' >"$FAKE_GH_DIR/ci-log-failed"
  job_details artifact-quota
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq returned "$(state_get '.tickets["1"].status')" "infrastructure is not the ticket's fault"
  assert_eq null "$(state_get '.base_park | tojson')" "not a red base"
  assert_eq 0 "$(grep -c -- '--ref ci/.*-base' "$FAKE_GH_DIR/calls")" "no base check for an infrastructure failure"
  assert_eq "" "$(ci_branches)"
  assert_contains "$(state_get '.ci_park.why')" "infrastructure"
  assert_contains "$(state_get '.ci_park.why')" "Upload test results"
  assert_contains "$(state_get '.ci_park.why')" "Artifact storage quota has been hit"
  local q=
  q=$(state_get '.decisions | last | .question')
  assert_contains "$q" "infrastructure"
  assert_contains "$q" "Upload test results"
  assert_contains "$q" "Artifact storage quota has been hit"
  assert_contains "$q" "no test failed"
  assert_contains "$q" "fix CI"
  assert_eq "infrastructure" "$(state_get '[.events[] | select(.event == "ci-wait")] | last | .outcome')"
  assert_eq "ci infrastructure" "$(state_get '[.events[] | select(.event == "parked")] | last | "\(.reason) \(.kind)"')"
}

test_mg_a_red_ci_run_with_attempts_left_is_a_failed_attempt_requeued_with_the_failing_tests() {
  setup_ci
  verified_ticket
  red_ci_with_log
  merge_1
  assert_eq 7 "$MERGE_STATUS"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "queued for attempt 2"
  assert_eq queued "$(state_get '.tickets["1"].status')" "requeued, not blocked"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  assert_eq "ci false failure" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed) \(.conclusion)"')"
  assert_eq "" "$(ci_branches)" "the ci branch is gone after a fail"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran on this machine"
  # One failed attempt, reason ci, naming the run and its failing tests.
  assert_eq "1 1 ci" "$(state_get '.tickets["1"] | "\(.failures | length) \(.failures[0].attempt) \(.failures[0].kind)"')"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "https://github.com/local/sample/actions/runs/9001"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "tests/save.spec.ts:48"
  assert_eq 3 "$(state_get '.tickets["1"].failures[0].ci.failing_tests.tests | length')"
  assert_eq "ci queued" "$(state_get '[.events[] | select(.event == "failed")] | last | "\(.kind) \(.next)"')"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "exception")] | length')" "no exception gate yet"
  # The fresh worker's notes list each failing test, and it may run them.
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  local prompt=
  prompt=$(cat "$RUN_DIR/prompts/1.2.md")
  assert_contains "$prompt" "attempt 2 of 2"
  assert_contains "$prompt" "CI went red"
  assert_contains "$prompt" "e2e (chromium): tests/save.spec.ts:48 Save v3 › loads a v2 save: Error: expect(received).toEqual(expected)"
  assert_contains "$prompt" "e2e (chromium): tests/comic.spec.ts:115 Comic › shows the third panel"
  assert_contains "$prompt" "unit (bash 5.2): merge-gate: test_mg_a_red_ci_run_requeues_the_ticket: assert_eq: expected [queued], got [blocked]"
  assert_contains "$prompt" "run these failing tests"
  wait_for "$RUN_DIR/results/1.2.exit.json" 30
}

test_mg_a_timed_out_ci_run_on_the_last_attempt_blocks_the_ticket_with_an_exception_gate_listing_the_failing_tests() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.attempts_per_ticket = 1'
  verified_ticket
  red_ci_with_log timed_out
  merge_1
  assert_eq 7 "$MERGE_STATUS"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "blocked"
  assert_contains "$(state_get '.tickets["1"].failures[0].reason')" "timed_out"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  assert_eq null "$(state_get '.ci_park')" "red does not park"
  assert_eq 1 "$(state_get '[.decisions[] | select(.kind == "exception" and .ticket == "1")] | length')"
  # The exception gate lists the failing tests.
  "$SCRIPTS/gate-action.sh" sync "$RUN_DIR" >/dev/null
  local num= body=
  num=$(state_get '.exception_gates[0].issue')
  body=$(jq -r .body "$FAKE_GH_DIR/issue-$num.json")
  assert_contains "$body" "## Failing tests"
  assert_contains "$body" "https://github.com/local/sample/actions/runs/9001"
  assert_contains "$body" "| e2e (chromium) | tests/save.spec.ts:48 | Save v3 › loads a v2 save | Error: expect(received).toEqual(expected) // deep equality |"
  assert_contains "$body" "| unit (bash 5.2) | - | merge-gate: test_mg_a_red_ci_run_requeues_the_ticket |"
}

test_mg_a_cancelled_ci_run_parks_the_run_unblocked_and_clearing_the_park_retries_the_gate() {
  setup_ci 30 '["1","2"]'
  verified_ticket
  echo cancelled >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq returned "$(state_get '.tickets["1"].status')" "CI never judged it: not blocked"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  assert_eq "" "$(ci_branches)" "the ci branch is gone after a park"
  assert_eq "cancelled https://github.com/local/sample/actions/runs/9001" \
    "$(state_get '.ci_park | "\(.conclusion) \(.url)"')"
  local parked_sha= out=
  parked_sha=$(state_get '.ci_park.sha')
  assert_eq "ci 1" "$(state_get '[.events[] | select(.event == "parked")] | last | "\(.reason) \(.ticket)"')"
  assert_eq ci "$(state_get '[.events[] | select(.event == "ci-wait")] | last | .tier')"
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: parked"
  assert_contains "$out" "cancelled"
  assert_contains "$out" "https://github.com/local/sample/actions/runs/9001"
  assert_status 19 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2
  rm -f "$FAKE_GH_DIR/ci-outcome"
  "$SCRIPTS/wave.sh" unpark-ci "$RUN_DIR" >/dev/null
  merge_1
  assert_eq 0 "$MERGE_STATUS" "retry: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "$parked_sha" "$(state_get '.tickets["1"].merge_commit')" "the same merge commit, gated again"
  assert_eq "" "$(ci_branches)"
}

# A runner shortage (#258): the macOS job no runner picked up is cancelled
# with GitHub's "not acquired by Runner" annotation while the job that ran
# passed. The plan's config sets the waits to zero minutes.
runner_short() { # [attempts it lasts]
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  [ -z "${1:-}" ] || echo "$1" >"$FAKE_GH_DIR/ci-no-runner-attempts"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.runner_wait_minutes = [0, 0]'
}

test_mg_a_run_short_of_runners_is_rerun_and_a_green_rerun_merges_with_no_attempt_used() {
  setup_ci
  verified_ticket
  runner_short 1
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq 1 "$(grep -c '^run rerun 9001 -R local/sample --failed' "$FAKE_GH_DIR/calls")" "one rerun of only the cancelled jobs"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "api repos/local/sample/check-runs/900102/annotations"
  assert_eq 0 "$(grep -c -- '--ref ci/.*-base' "$FAKE_GH_DIR/calls")" "no base check"
  assert_eq "[]" "$(state_get '.tickets["1"].failures // [] | tojson')" "no attempt used"
  assert_eq "ci true 9001 success" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed) \(.run_id) \(.conclusion)"')"
  assert_eq '[{"attempt":2,"waited_minutes":0,"jobs":["macos"],"conclusion":"success"}]' \
    "$(state_get '.tickets["1"].suite.runner_reruns | tojson')" "the suite record names the rerun"
  assert_eq null "$(state_get '.tickets["1"].suite.base_check | tojson')" "not flaky: no base check"
  assert_eq "" "$(ci_branches)"
}

test_mg_a_run_still_short_of_runners_after_the_reruns_parks_on_ci_naming_the_shortage_and_the_jobs() {
  setup_ci
  verified_ticket
  runner_short
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq returned "$(state_get '.tickets["1"].status')" "not blocked, no attempt used"
  assert_eq "[]" "$(state_get '.tickets["1"].failures // [] | tojson')"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  assert_eq 2 "$(grep -c '^run rerun 9001 -R local/sample --failed' "$FAKE_GH_DIR/calls")" "two reruns"
  assert_eq 0 "$(grep -c -- '--ref ci/.*-base' "$FAKE_GH_DIR/calls")" "no base check"
  assert_eq "ci 1" "$(state_get '[.events[] | select(.event == "parked")] | last | "\(.reason) \(.ticket)"')"
  local why=
  why=$(state_get '.ci_park.why')
  assert_contains "$why" "no runner"
  assert_contains "$why" "macos"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "no runner"
  assert_eq "" "$(ci_branches)"
}

test_mg_a_runner_rerun_that_fails_for_real_is_judged_red_as_today() {
  setup_ci 30 '["1","2"]'
  verified_ticket
  runner_short 1
  echo 1 >"$FAKE_GH_DIR/ci-no-runner-runs"
  echo failure >"$FAKE_GH_DIR/ci-rerun-outcome"
  cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(state_get '.tickets["1"].failures | length')" "a real failure uses an attempt"
  assert_eq '[{"attempt":2,"waited_minutes":0,"jobs":["macos"],"conclusion":"failure"}]' \
    "$(state_get '.tickets["1"].suite.runner_reruns | tojson')"
  assert_eq new "$(state_get '.tickets["1"].suite.base_check.verdict')" "the base check judged the real failure"
}

test_mg_a_cancel_without_the_runner_annotation_parks_as_today_with_no_rerun() {
  setup_ci
  verified_ticket
  runner_short
  rm -f "$FAKE_GH_DIR/ci-no-runner"
  echo cancelled >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  assert_eq 0 "$(grep -c '^run rerun' "$FAKE_GH_DIR/calls")" "no rerun"
  assert_contains "$(state_get '.ci_park.why')" "concluded cancelled"
}

test_mg_a_green_run_for_another_commit_does_not_count_and_the_run_parks() {
  setup_ci 0
  verified_ticket
  # CI reports green, but for a commit that is not the merge.
  echo 0123456789abcdef0123456789abcdef01234567 >"$FAKE_GH_DIR/ci-sha"
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  assert_eq returned "$(state_get '.tickets["1"].status')" "the ticket is not at fault"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "nothing merged"
  assert_contains "$(state_get '.ci_park.why')" "no conclusion from ci.yml"
  assert_eq "" "$(ci_branches)"
}

test_mg_no_conclusion_in_time_parks_the_run_and_clearing_the_park_retries_the_gate() {
  setup_ci 0 '["1","2"]'
  verified_ticket
  echo never >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  assert_eq returned "$(state_get '.tickets["1"].status')" "not blocked"
  assert_eq "" "$(ci_branches)" "the ci branch is gone after a park"
  local parked_sha= out=
  parked_sha=$(state_get '.ci_park.sha')
  assert_eq "ci 1" "$(state_get '[.events[] | select(.event == "parked")] | last | "\(.reason) \(.ticket)"')"
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: parked"
  assert_contains "$out" "parked ci: #1's merge gate got no verdict from CI"
  assert_contains "$out" "wave.sh unpark-ci"
  # Parked: nothing merges or dispatches.
  merge_1
  assert_eq 19 "$MERGE_STATUS"
  assert_status 19 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2
  # CI is back; the Artisan clears the park, and the next merge gates the same commit again.
  rm -f "$FAKE_GH_DIR/ci-outcome"
  "$SCRIPTS/wave.sh" unpark-ci "$RUN_DIR" >/dev/null
  assert_eq null "$(state_get '.ci_park')"
  assert_eq decided "$(state_get '[.decisions[] | select(.kind == "ci")] | last | .status')"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "retry: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "$parked_sha" "$(state_get '.tickets["1"].merge_commit')" "the same merge commit, gated again"
  assert_eq "$parked_sha" "$(git -C "$PROJECT" rev-parse run/r1)"
  assert_status 6 "$SCRIPTS/wave.sh" unpark-ci "$RUN_DIR"
}

test_mg_a_gate_cut_short_by_a_crash_is_undone_retried_and_its_branch_swept() {
  setup_ci
  verified_ticket
  # A merge whose gate never came back: the merge commit at the integration
  # tip, its branch left on the remote, the gate still recorded in progress.
  local wt= pre= sha=
  wt=$(state_get '.integration.worktree')
  pre=$(git -C "$wt" rev-parse HEAD)
  git_quiet -C "$wt" merge --no-ff -m "Merge #1" agent/1
  sha=$(git -C "$wt" rev-parse HEAD)
  git_quiet -C "$wt" push origin "$sha:refs/heads/ci/r1-1-1-100"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.ci_gate = {ticket: "1", attempt: 1, pre: $p, sha: $s, branch: "ci/r1-1-1-100", at: 100}' \
    --arg p "$pre" --arg s "$sha"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "$sha" "$(state_get '.tickets["1"].merge_commit')" "the cut-short merge commit, gated"
  assert_eq "$sha" "$(git -C "$PROJECT" rev-parse run/r1)"
  assert_eq "" "$(ci_branches)" "the leftover branch is swept"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "ci-gate-abandoned")] | length')"
}

test_mg_with_a_local_gate_the_suite_runs_here_as_before() {
  setup_ci
  export ARTISAN_MERGE_GATE=local
  verified_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite did not run here"
  assert_eq "local true" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed)"')"
  [ ! -e "$FAKE_GH_DIR/calls" ] || assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "workflow run"
}

test_mg_a_ci_machine_without_a_gate_workflow_merges_nothing_and_says_so() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.workflow = null'
  verified_ticket
  merge_1
  assert_eq 1 "$MERGE_STATUS"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "records no gate workflow"
  assert_eq returned "$(state_get '.tickets["1"].status')"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "fell back to the local suite"
}

test_mg_the_verifier_on_a_ci_machine_leaves_the_suite_to_the_merge_gate() {
  setup_ci
  printf '# Coding standards\n\n## Checks\n\n- `sh check.sh`: proven to fail on 2026-11-13, breaking: BROKEN\n- `true`: proven to fail on 2026-11-13, breaking: x\n' >"$PROJECT/CODING_STANDARDS.md"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m standards
  git_quiet -C "$PROJECT" branch -f run/r1 main
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = "sh check.sh"'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  local prompt= cmd= out=
  prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "run --worker --suite"
  assert_contains "$prompt" '- `sh check.sh`: left to the merge gate'
  assert_eq '["true"]' "$(state_get '.tickets["1"].verifications[0].checks.commands | tojson')"
  assert_eq '["sh check.sh"]' "$(state_get '.tickets["1"].verifications[0].checks.left_to_merge_gate | tojson')"
  # The command the verifier is given runs the other check and says the suite was left.
  cmd=$(printf '%s\n' "$prompt" | sed -n 's/^    \$ //p' | head -n 1)
  out=$(cd "$PROJECT" && eval "$cmd")
  assert_eq '["true"]' "$(printf '%s' "$out" | jq -c '[.results[].command]')"
  assert_contains "$(printf '%s' "$out" | jq -r '.not_run[]')" "sh check.sh: not run here (it is the run's suite command"
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
}

test_mg_the_verifier_on_a_local_machine_runs_every_recorded_check() {
  setup_ci
  export ARTISAN_MERGE_GATE=local
  printf '# Coding standards\n\n## Checks\n\n- `sh check.sh`: proven to fail on 2026-11-13, breaking: BROKEN\n' >"$PROJECT/CODING_STANDARDS.md"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m standards
  git_quiet -C "$PROJECT" branch -f run/r1 main
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = "sh check.sh"'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  assert_not_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" "--worker"
  assert_eq '["sh check.sh"]' "$(state_get '.tickets["1"].verifications[0].checks.commands | tojson')"
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
}

# ---- the gate runs detached (#142): no merge call waits on it for long

# A local gate whose suite counts its runs and sleeps for as many seconds as
# the file "slow" says, when there is one.
setup_slow_local() {
  setup_ci
  export ARTISAN_MERGE_GATE=local
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = ("echo run >>" + $d + "/suite-runs && sh check.sh && { [ ! -e " + $d + "/slow ] || sleep $(cat " + $d + "/slow); } && while [ -e " + $d + "/hold ]; do sleep 0.1; done")' \
    --arg d "$TEST_TMPDIR"
}

suite_runs() { wc -l <"$TEST_TMPDIR/suite-runs" 2>/dev/null | tr -d ' ' || echo 0; }
gate_pid() { cat "$RUN_DIR/$(state_get '.merge_gate.pid_file')"; }
gate_result() { printf '%s/%s\n' "$RUN_DIR" "$(state_get '.merge_gate.result')"; }

merge_1_wait() { # seconds
  MERGE_STATUS=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 --wait "$1" >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || MERGE_STATUS=$?
}

test_mg_a_suite_slower_than_the_callers_limit_still_merges_and_runs_once() {
  setup_slow_local
  # The suite holds until the test lets it go, so "slower than the limit" never
  # depends on how fast this machine is.
  touch "$TEST_TMPDIR/hold"
  verified_ticket
  local result=
  merge_1_wait 1
  assert_eq 20 "$MERGE_STATUS" "gate running: $(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "merge gate is running"
  assert_eq "local 1 1" "$(state_get '.merge_gate | "\(.mode) \(.ticket) \(.attempt)"')"
  result=$(gate_result)
  case "$result" in "$RUN_DIR"/results/merge-1.1.g1.json) ;; *) fail "the outcome goes under results/: $result" ;; esac
  # Called again while it runs: still running, nothing started twice.
  merge_1_wait 0
  assert_eq 20 "$MERGE_STATUS"
  assert_eq returned "$(state_get '.tickets["1"].status')"
  [ ! -e "$result" ] || fail "the suite finished while it was held"
  rm "$TEST_TMPDIR/hold"
  wait_for "$result" 30
  merge_1_wait 0
  assert_eq 0 "$MERGE_STATUS" "finish: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(cat "$TEST_TMPDIR/merge.out")"
  assert_eq 1 "$(suite_runs)" "the suite ran once"
  assert_eq "local true" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed)"')"
  assert_eq null "$(state_get '.merge_gate')"
  assert_eq "" "$(pgrep -f "$RUN_DIR/results/merge-" || true)" "no gate process outlives the gate"
}

test_mg_killing_the_caller_mid_gate_then_calling_again_records_the_merge_once() {
  setup_slow_local
  echo 3 >"$TEST_TMPDIR/slow"
  verified_ticket
  local caller= i=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null 2>&1 &
  caller=$!
  until [ "$(state_get '.merge_gate != null')" = true ] && [ -s "$RUN_DIR/$(state_get '.merge_gate.pid_file')" ]; do
    i=$((i + 1)); [ "$i" -le 100 ] || fail "the gate never started"; sleep 0.1
  done
  kill -KILL "$caller"
  wait "$caller" 2>/dev/null || true
  wait_for "$(gate_result)" 30
  merge_1_wait 0
  assert_eq 0 "$MERGE_STATUS" "finish: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq 1 "$(suite_runs)" "the finished suite is not run again"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "merge")] | length')" "recorded once"
}

test_mg_a_local_gate_that_died_without_an_outcome_is_undone_and_retried() {
  setup_slow_local
  echo 60 >"$TEST_TMPDIR/slow"
  verified_ticket
  merge_1_wait 0
  assert_eq 20 "$MERGE_STATUS"
  local sha= i=0
  sha=$(state_get '.merge_gate.sha')
  # Kill it mid-suite, not before the suite starts: at background priority
  # (taskpolicy -b, nice) the suite can start well after the gate does.
  until [ "$(suite_runs)" = 1 ]; do
    i=$((i + 1)); [ "$i" -le 300 ] || fail "the suite never started"; sleep 0.1
  done
  kill -KILL "-$(gate_pid)"
  mv "$TEST_TMPDIR/slow" "$TEST_TMPDIR/slow.gone"
  jq '.merge_gate.at -= 1000' "$RUN_DIR/state.json" >"$TEST_TMPDIR/aged.json" && cp "$TEST_TMPDIR/aged.json" "$RUN_DIR/state.json"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "retry: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "$sha" "$(state_get '.tickets["1"].merge_commit')" "the same merge commit, gated again"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "merge-gate-abandoned")] | length')"
  # The dead gate's time counts too (#549): it was aged 1000 seconds.
  assert_eq true "$(state_get '.tickets["1"].stage_seconds["1"].merge_gate >= 1000')"
  assert_eq 2 "$(suite_runs)"
}

test_mg_a_merge_recorded_just_before_a_crash_is_finished_not_left_in_the_way() {
  setup_slow_local
  echo 1 >"$TEST_TMPDIR/slow"
  verified_ticket
  merge_1_wait 0
  wait_for "$(gate_result)" 30
  # Cut off after recording the merge, before clearing the gate's record.
  "$SCRIPTS/state.sh" merge "$RUN_DIR" 1 "$(state_get '.merge_gate.sha')"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "finish: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq null "$(state_get '.merge_gate')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "merge")] | length')"
}

test_mg_a_red_gate_undone_before_a_crash_still_blocks_the_ticket() {
  setup_slow_local
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.suite_command = "sleep 1; exit 1"'
  verified_ticket
  local wt=
  wt=$(state_get '.integration.worktree')
  merge_1_wait 0
  wait_for "$(gate_result)" 30
  # Cut off after undoing the merge, before clearing the gate's record.
  git_quiet -C "$wt" reset --hard "$(state_get '.merge_gate.pre')"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "red: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)"
  assert_eq null "$(state_get '.merge_gate')"
}

test_mg_cutting_off_a_ci_gate_waits_on_the_same_run_with_no_new_dispatch() {
  setup_ci
  verified_ticket
  echo never >"$FAKE_GH_DIR/ci-outcome"
  merge_1_wait 1
  assert_eq 20 "$MERGE_STATUS" "gate running: $(cat "$TEST_TMPDIR/merge.err")"
  local branch=
  branch=$(state_get '.merge_gate.branch')
  # The caller cut off: calling again finds the gate still going.
  merge_1_wait 0
  assert_eq 20 "$MERGE_STATUS"
  # The gate's own process dies too, while its CI run carries on.
  kill -KILL "-$(gate_pid)"
  sleep 0.2
  jq '.status = "completed" | .conclusion = "success" | .jobs |= map(.status = "completed" | .conclusion = "success")' \
    "$FAKE_GH_DIR/run-9001.json" >"$FAKE_GH_DIR/run.tmp" && mv "$FAKE_GH_DIR/run.tmp" "$FAKE_GH_DIR/run-9001.json"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "resume: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "9001 $branch" "$(state_get '.tickets["1"].suite | "\(.run_id) \(.branch)"')" "the same run on the same branch"
  assert_eq 1 "$(grep -c 'workflow run' "$FAKE_GH_DIR/calls")" "no new dispatch"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "ci-gate-abandoned")] | length')"
  assert_eq "9001" "$(state_get '[.events[] | select(.event == "merge-gate-resumed")] | last | .run_id')"
  assert_eq "" "$(ci_branches)"
}

# ---- merge-gate.sh on its own

test_mg_auto_is_ci_with_a_recorded_gate_workflow_and_local_without_on_every_os() {
  unset ARTISAN_MERGE_GATE
  export ARTISAN_HOME="$TEST_TMPDIR/home"
  git init -q "$TEST_TMPDIR/p" && mkdir -p "$TEST_TMPDIR/p/.artisan-agent" && cd "$TEST_TMPDIR/p"
  local os=
  for os in linux macos; do
    rm -f .artisan-agent/config.yml
    assert_eq local "$(ARTISAN_HOST_OS=$os "$MG" mode)" "$os, no project config"
    printf 'ci_gate:\n  workflow:\n' >.artisan-agent/config.yml
    assert_eq local "$(ARTISAN_HOST_OS=$os "$MG" mode)" "$os, no gate workflow"
    printf 'ci_gate:\n  workflow: ci.yml\n' >.artisan-agent/config.yml
    assert_eq ci "$(ARTISAN_HOST_OS=$os "$MG" mode)" "$os, a gate workflow"
    assert_eq "auto default" "$(ARTISAN_HOST_OS=$os "$MG" show | jq -r '"\(.setting) \(.source)"')"
  done
}

test_mg_a_machine_pin_and_a_project_setting_beat_auto_the_project_first() {
  unset ARTISAN_MERGE_GATE
  export ARTISAN_HOME="$TEST_TMPDIR/home"
  mkdir -p "$ARTISAN_HOME"
  git init -q "$TEST_TMPDIR/p" && mkdir -p "$TEST_TMPDIR/p/.artisan-agent" && cd "$TEST_TMPDIR/p"
  printf 'ci_gate:\n  workflow: ci.yml\n' >.artisan-agent/config.yml
  echo '{"merge_gate": "local"}' >"$ARTISAN_HOME/host.json"
  assert_eq local "$("$MG" mode)" "pinned local beats a gate workflow"
  assert_eq "$ARTISAN_HOME/host.json" "$("$MG" show | jq -r .source)"
  echo '{"merge_gate": "auto"}' >"$ARTISAN_HOME/host.json"
  assert_eq ci "$("$MG" mode)" "pinned auto still follows the project"
  rm .artisan-agent/config.yml
  echo '{"merge_gate": "ci"}' >"$ARTISAN_HOME/host.json"
  assert_eq ci "$("$MG" mode)" "pinned ci with no gate workflow"
  printf 'merge_gate: local\nci_gate:\n  workflow: ci.yml\n' >.artisan-agent/config.yml
  assert_eq local "$("$MG" mode)" "the project beats the pin"
  echo '{"merge_gate": "cloud"}' >"$ARTISAN_HOME/host.json"
  rm .artisan-agent/config.yml
  assert_status 1 "$MG" mode
  assert_eq local "$(ARTISAN_MERGE_GATE=local "$MG" mode)" "the environment wins, for tests and trials"
}

test_mg_workflow_check_wants_a_workflow_dispatch_trigger() {
  local d="$TEST_TMPDIR/wf" err=
  mkdir -p "$d"
  printf 'on:\n  push:\n  workflow_dispatch:\njobs: {}\n' >"$d/ok.yml"
  printf 'on: [push, workflow_dispatch]\n' >"$d/flow.yml"
  printf 'on:\n  push:\n# workflow_dispatch: later\n' >"$d/no.yml"
  assert_status 0 "$MG" workflow-check "$d/ok.yml"
  assert_status 0 "$MG" workflow-check "$d/flow.yml"
  assert_status 1 "$MG" workflow-check "$d/no.yml"
  err=$("$MG" workflow-check "$d/no.yml" 2>&1 || true)
  assert_contains "$err" "$d/no.yml has no workflow_dispatch trigger"
  assert_status 1 "$MG" workflow-check "$d/missing.yml"
}

test_mg_minutes_per_merge_come_from_the_workflows_recent_runs() {
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  jq -n '{databaseId: 1, workflowName: "ci.yml", status: "completed", conclusion: "success",
          createdAt: "2026-11-13T10:00:00Z", updatedAt: "2026-11-13T10:09:12Z"}' >"$FAKE_GH_DIR/run-1.json"
  jq -n '{databaseId: 2, workflowName: "ci.yml", status: "completed", conclusion: "failure",
          createdAt: "2026-11-13T11:00:00Z", updatedAt: "2026-11-13T11:15:30Z"}' >"$FAKE_GH_DIR/run-2.json"
  jq -n '{databaseId: 3, workflowName: "ci.yml", status: "in_progress", conclusion: null,
          createdAt: "2026-11-13T12:00:00Z", updatedAt: "2026-11-13T12:01:00Z"}' >"$FAKE_GH_DIR/run-3.json"
  jq -n '{databaseId: 4, workflowName: "other.yml", status: "completed", conclusion: "success",
          createdAt: "2026-11-13T12:00:00Z", updatedAt: "2026-11-13T14:00:00Z"}' >"$FAKE_GH_DIR/run-4.json"
  # (552 s + 930 s) / 2 = 741 s = 12.35 minutes, rounded up to a tenth.
  assert_eq '{"runs":2,"minutes":12.4,"slowest":15.5}' "$("$MG" minutes --provider github-actions --repo local/sample --workflow ci.yml)"
  assert_eq '{"runs":0,"minutes":null,"slowest":null}' "$("$MG" minutes --provider github-actions --repo local/sample --workflow none.yml)"
}

# ---- the release skip (#168): merge-gate.sh ci --skip-path

SKIP_PATHS=(--skip-path '*.md' --skip-path '!plugins/*' --skip-path CHANGELOG.md
  --skip-path plugins/p/.claude-plugin/plugin.json --skip-path .claude-plugin/marketplace.json)

# A repo whose first commit A passed CI (a run on file), with a bare origin
# for the gate's push. Sets SK_DIR, SK_A.
setup_skip() {
  SK_DIR="$TEST_TMPDIR/skip" ORIGIN="$TEST_TMPDIR/skip-origin.git"
  mkdir -p "$SK_DIR/plugins/p/.claude-plugin" "$SK_DIR/.claude-plugin"
  git_quiet init "$SK_DIR"
  printf '{"version":"1"}\n' >"$SK_DIR/plugins/p/.claude-plugin/plugin.json"
  printf '{"version":"1"}\n' >"$SK_DIR/.claude-plugin/marketplace.json"
  echo "# changes" >"$SK_DIR/CHANGELOG.md"
  echo 'echo hi' >"$SK_DIR/plugins/p/run.sh"
  echo "# plugin doc" >"$SK_DIR/plugins/p/README.md"
  git_quiet -C "$SK_DIR" add -A
  git_quiet -C "$SK_DIR" commit -m A
  SK_A=$(git -C "$SK_DIR" rev-parse HEAD)
  git_quiet clone --bare "$SK_DIR" "$ORIGIN"
  git_quiet -C "$SK_DIR" remote add origin "$ORIGIN"
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" FAKE_GH_REMOTE="$ORIGIN" ARTISAN_CI_POLL_SECONDS=0
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  skip_run 9000 "$SK_A" success
}

skip_run() { # id sha conclusion
  jq -n --argjson id "$1" --arg sha "$2" --arg c "$3" '{databaseId: $id, workflowName: "ci.yml", headBranch: "main",
    headSha: $sha, event: "push", status: "completed", conclusion: $c,
    url: "https://github.com/local/sample/actions/runs/\($id)", jobs: []}' >"$FAKE_GH_DIR/run-$1.json"
}

# skip_commit FILE...: a commit changing each file; sets SK_SHA.
skip_commit() {
  local f=""
  for f in "$@"; do mkdir -p "$(dirname "$SK_DIR/$f")"; echo "$RANDOM" >>"$SK_DIR/$f"; done
  git_quiet -C "$SK_DIR" add -A
  git_quiet -C "$SK_DIR" commit -m change
  SK_SHA=$(git -C "$SK_DIR" rev-parse HEAD)
}

skip_gate() { # [extra args]: SK_OUT, SK_RC
  SK_RC=0
  SK_OUT=$("$MG" ci --provider github-actions --repo local/sample --workflow ci.yml --branch ci/r1-1-1-1 --sha "$SK_SHA" --dir "$SK_DIR" \
    --timeout-minutes 1 "$@" 2>"$TEST_TMPDIR/skip.err") || SK_RC=$?
}

dispatched() { grep -q '^workflow run' "$FAKE_GH_DIR/calls" 2>/dev/null; }

test_mg_skip_a_release_commit_over_a_green_commit_is_green_without_a_dispatch() {
  setup_skip
  skip_commit CHANGELOG.md plugins/p/.claude-plugin/plugin.json .claude-plugin/marketplace.json docs/notes.md
  skip_gate "${SKIP_PATHS[@]}"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  assert_eq "true success 9000 $SK_A" "$(jq -r '"\(.skipped) \(.conclusion) \(.relied_on.run_id) \(.relied_on.sha)"' <<<"$SK_OUT")"
  assert_eq "https://github.com/local/sample/actions/runs/9000" "$(jq -r .relied_on.url <<<"$SK_OUT")"
  assert_contains "$(jq -r .why <<<"$SK_OUT")" "run 9000"
  assert_eq "$SK_SHA" "$(jq -r .sha <<<"$SK_OUT")"
  if dispatched; then fail "CI was dispatched for a release commit"; fi
  assert_eq "" "$(git -C "$ORIGIN" for-each-ref 'refs/heads/ci/')" "nothing was pushed"
}

test_mg_skip_rides_over_a_green_commit_several_release_commits_back() {
  setup_skip
  skip_commit CHANGELOG.md
  skip_commit plugins/p/.claude-plugin/plugin.json
  skip_gate "${SKIP_PATHS[@]}"
  assert_eq "0 true 9000" "$SK_RC $(jq -r '"\(.skipped) \(.relied_on.run_id)"' <<<"$SK_OUT")"
}

test_mg_skip_any_change_to_a_script_a_test_or_a_skill_dispatches_as_before() {
  local f=""
  for f in plugins/p/run.sh tests/a.test.sh plugins/p/skills/x/SKILL.md plugins/p/README.md; do
    setup_skip
    skip_commit CHANGELOG.md "$f"
    skip_gate "${SKIP_PATHS[@]}"
    assert_eq 0 "$SK_RC" "$f: $SK_OUT"
    dispatched || fail "$f: CI was not dispatched"
    assert_eq null "$(jq '.skipped // null' <<<"$SK_OUT")" "$f: ran CI, not skipped"
    assert_eq "9001" "$(jq -r .run_id <<<"$SK_OUT")" "$f: the dispatched run"
    rm -rf "$TEST_TMPDIR/tracker" "$TEST_TMPDIR/skip" "$TEST_TMPDIR/skip-origin.git"
  done
}

test_mg_skip_with_no_green_run_to_compare_against_dispatches() {
  setup_skip
  rm "$FAKE_GH_DIR/run-9000.json"
  skip_commit CHANGELOG.md
  skip_gate "${SKIP_PATHS[@]}"
  assert_eq 0 "$SK_RC"
  dispatched || fail "CI was not dispatched with no green run"
  # A red run, a green run of another workflow, and a green run for a commit
  # the candidate does not descend from are no baseline either.
  rm -rf "$FAKE_GH_DIR"; mkdir -p "$FAKE_GH_DIR"
  skip_run 9000 "$SK_A" failure
  jq '.workflowName = "other.yml" | .databaseId = 9002' "$FAKE_GH_DIR/run-9000.json" | sed 's/failure/success/' >"$FAKE_GH_DIR/run-9002.json"
  local main_branch=""
  main_branch=$(git -C "$SK_DIR" symbolic-ref --short HEAD)
  git_quiet -C "$SK_DIR" checkout -q -b side "$SK_A"
  echo x >"$SK_DIR/side.txt"
  git_quiet -C "$SK_DIR" add side.txt
  git_quiet -C "$SK_DIR" commit -m side
  skip_run 9003 "$(git -C "$SK_DIR" rev-parse HEAD)" success
  git_quiet -C "$SK_DIR" checkout -q "$main_branch"
  skip_gate "${SKIP_PATHS[@]}"
  assert_eq 0 "$SK_RC"
  dispatched || fail "CI was not dispatched without a usable green baseline"
  assert_eq null "$(jq '.skipped // null' <<<"$SK_OUT")"
}

test_mg_skip_with_no_allowlist_every_merge_dispatches() {
  setup_skip
  skip_commit CHANGELOG.md
  skip_gate
  assert_eq 0 "$SK_RC"
  dispatched || fail "CI was not dispatched with no allowlist"
}

test_mg_skip_the_last_matching_pattern_decides_and_bang_denies() {
  setup_skip
  skip_commit plugins/p/README.md
  skip_gate "${SKIP_PATHS[@]}"
  dispatched || fail "plugins/ docs are not on the allowlist"
  rm -rf "$FAKE_GH_DIR"; mkdir -p "$FAKE_GH_DIR"; skip_run 9000 "$SK_A" success
  skip_gate --skip-path '*.md'
  assert_eq "0 true" "$SK_RC $(jq -r .skipped <<<"$SK_OUT")" "without the ! a plugins doc is allowed"
}

# The repo's own list, read through config.sh, against a release like v0.6.1
# (plugin.json and the plugin's CHANGELOG.md) and against a script change.
test_mg_skip_this_repos_allowlist_lets_a_release_like_v0_6_1_go_and_a_script_change_dispatch() {
  local cfg="$PLUGIN_ROOT/../../.artisan-agent/config.yml" args=() p=""
  [ -f "$cfg" ] || fail "no repo config at $cfg"
  while IFS= read -r p; do args+=(--skip-path "$p"); done \
    < <("$PLUGIN_ROOT/scripts/config.sh" get merge_gate_skip_paths --file "$cfg" | jq -r '.[]')
  [ "${#args[@]}" -gt 0 ] || fail "the repo config has no merge_gate_skip_paths"
  local pj=plugins/artisan-agent/.claude-plugin/plugin.json cl=plugins/artisan-agent/CHANGELOG.md
  setup_skip
  skip_commit "$pj" "$cl"
  skip_gate "${args[@]}"
  assert_eq "0 true" "$SK_RC $(jq -r .skipped <<<"$SK_OUT")" "a v0.6.1-style release skips: $SK_OUT"
  if dispatched; then fail "CI was dispatched for a release"; fi
  rm -rf "$TEST_TMPDIR/tracker" "$TEST_TMPDIR/skip" "$TEST_TMPDIR/skip-origin.git"
  setup_skip
  skip_commit "$pj" "$cl" plugins/artisan-agent/scripts/merge-gate.sh
  skip_gate "${args[@]}"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  dispatched || fail "a scripts change was not dispatched"
  assert_eq null "$(jq '.skipped // null' <<<"$SK_OUT")"
}

test_mg_skip_a_merge_that_only_changed_release_files_is_merged_with_the_green_run_named() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.merge_gate_skip_paths = ["hello.txt"]'
  # CI passed on the tree the ticket merges into.
  skip_run 9000 "$MAIN_HEAD" success
  git_quiet -C "$ORIGIN" fetch -q "$PROJECT" "$MAIN_HEAD"
  verified_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  if dispatched; then fail "CI was dispatched"; fi
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran on this machine"
  assert_eq "true 9000 $MAIN_HEAD" "$(state_get '.tickets["1"].suite | "\(.skipped) \(.relied_on.run_id) \(.relied_on.sha)"')"
  assert_eq "9000 https://github.com/local/sample/actions/runs/9000" \
    "$(state_get '[.events[] | select(.event == "merge-gate-skipped")] | last | "\(.run_id) \(.url)"')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "merge-gate-skipped" and .ticket == "1")] | length')"
}

test_mg_skip_a_ticket_that_changes_other_files_runs_ci_even_with_an_allowlist() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.merge_gate_skip_paths = ["CHANGELOG.md"]'
  skip_run 9000 "$MAIN_HEAD" success
  verified_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  dispatched || fail "CI was not dispatched for a ticket"
  assert_eq null "$(state_get '.tickets["1"].suite.skipped // null')"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "merge-gate-skipped")] | length')"
}

# ---- the plan step on a CI machine

ci_draft() {
  jq -n '{run_id: "r1", repo: "local/sample", integration_branch: "run/r1",
    scope: ["10", "11"], waves: [["10", "11"]], gates: [{kind: "end"}],
    tickets: {
      "10": {title: "A", model: "claude-sonnet-5-5", blocked_by: [], expected: {input_tokens: 1000, output_tokens: 100, minutes: 10}},
      "11": {title: "B", model: "claude-sonnet-5-5", blocked_by: [], expected: {input_tokens: 1000, output_tokens: 100, minutes: 10}}}}' >"$1"
}

test_mg_the_plan_step_says_in_one_line_when_the_gate_workflow_has_no_tests_input() {
  make_project
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" ARTISAN_MERGE_GATE=ci
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  printf 'ci_gate:\n  workflow: ci.yml\nselected_tests_command: bash run.sh {tests}\n' >>"$PROJECT/.artisan-agent/config.yml"
  ci_draft "$TEST_TMPDIR/draft.json"
  local out= line="has no \`tests\` input, so its CI gate runs the full suite even for an all-low batch"
  # No workflow file to declare it: the plan says why.
  (cd "$PROJECT" && "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq false "$(jq -c .merge_gate.tests_input "$TEST_TMPDIR/plan.json")"
  out=$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "$line"
  assert_eq 1 "$(grep -c 'has no `tests` input' <<<"$out")" "one line"
  # A workflow that declares it: no line.
  mkdir -p "$PROJECT/.github/workflows"
  printf 'on:\n  workflow_dispatch:\n    inputs:\n      tests:\n' >"$PROJECT/.github/workflows/ci.yml"
  git_quiet -C "$PROJECT" add .github && git_quiet -C "$PROJECT" commit -m wf
  (cd "$PROJECT" && "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan2.json"
  assert_eq true "$(jq -c .merge_gate.tests_input "$TEST_TMPDIR/plan2.json")"
  assert_not_contains "$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan2.json")" "$line"
}

test_mg_on_a_ci_machine_the_plan_step_shows_expected_ci_minutes_per_merge() {
  make_project
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" ARTISAN_MERGE_GATE=ci
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  jq -n '{databaseId: 1, workflowName: "ci.yml", status: "completed", conclusion: "success",
          createdAt: "2026-11-13T10:00:00Z", updatedAt: "2026-11-13T10:09:12Z"}' >"$FAKE_GH_DIR/run-1.json"
  printf 'ci_gate:\n  workflow: ci.yml\n' >>"$PROJECT/.artisan-agent/config.yml"
  ci_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '{"mode":"ci","workflow":"ci.yml","timeout_minutes":30,"minutes_per_merge":9.2,"from_runs":1}' \
    "$(jq -c .merge_gate "$TEST_TMPDIR/plan.json")"
  local out=
  out=$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Merge gate: on CI"
  assert_contains "$out" "about 9.2 minutes per merge (mean of its last 1 completed runs), about 19 minutes for this run's 2 merges"
  # 9.2 minutes is over the default limit, 6: one line with both numbers.
  assert_contains "$out" "**Over the merge gate's time limit:** about 9.2 minutes per merge against a limit of 6 (\`merge_gate_minutes_limit\`)."
  # At or under the limit, no line.
  printf 'merge_gate_minutes_limit: 9.2\n' >>"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan-under.json"
  assert_not_contains "$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan-under.json")" "time limit"
  # No gate workflow recorded: the approval says nothing can merge.
  printf 'max_agents: 5\n' >"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan2.json"
  assert_contains "$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan2.json")" "**No gate workflow recorded.**"
  # On a local machine the plan carries no merge gate and the approval no section.
  (cd "$PROJECT" && ARTISAN_MERGE_GATE=local "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan3.json"
  assert_eq null "$(jq -c .merge_gate "$TEST_TMPDIR/plan3.json")"
  assert_not_contains "$("$SCRIPTS/plan.sh" render "$TEST_TMPDIR/plan3.json")" "Merge gate"
}

# The gate workflow ci.yml in checkout D, as a project has it (#212): a
# dispatch's run name carries its macos input, which defaults to true, and
# the fake gh names a dispatched run the same way.
gate_workflow() { # dir
  mkdir -p "$1/.github/workflows"
  cat >"$1/.github/workflows/ci.yml" <<'YML'
name: CI
run-name: ${{ format('ci (macos={0})', inputs.macos) }}
on:
  workflow_dispatch:
    inputs:
      runner:
        type: choice
        options: [github, ubicloud]
        default: github
      macos:
        description: Run the macOS job  # false leaves it out
        type: boolean
        default: true
jobs: {}
YML
  printf '%s\n' 'ci (macos=${{ inputs.macos }})' >"$FAKE_GH_DIR/ci-run-name"
  printf '{"runner": "github", "macos": true}\n' >"$FAKE_GH_DIR/ci-input-defaults"
}

# Reuse (#194): a worker's green run on its branch, for a commit whose tree
# is the merge commit's tree, is the merge gate's run: nothing is dispatched.
# Sets RU_W (the worker's commit, green in run 9100) and SK_SHA (the --no-ff
# merge of it). With "moved", main gains a commit first, so the trees differ.
# The run's name is [title] (default: the gate workflow's own, in full).
setup_reuse() { # [moved] [conclusion] [title]
  setup_skip
  local main=""
  main=$(git -C "$SK_DIR" symbolic-ref --short HEAD)
  git_quiet -C "$SK_DIR" checkout -b agent/1
  echo work >"$SK_DIR/plugins/p/work.sh"
  gate_workflow "$SK_DIR"
  git_quiet -C "$SK_DIR" add -A
  git_quiet -C "$SK_DIR" commit -m "the ticket"
  RU_W=$(git -C "$SK_DIR" rev-parse HEAD)
  jq -n --arg sha "$RU_W" --arg c "${2:-success}" --arg t "${3:-ci (macos=true)}" '{databaseId: 9100, workflowName: "ci.yml", headBranch: "agent/1",
    displayTitle: $t, headSha: $sha, event: "workflow_dispatch", status: "completed", conclusion: $c,
    url: "https://github.com/local/sample/actions/runs/9100", jobs: [{name: "e2e", conclusion: $c}]}' >"$FAKE_GH_DIR/run-9100.json"
  git_quiet -C "$SK_DIR" checkout "$main"
  if [ "${1:-}" = moved ]; then echo other >"$SK_DIR/plugins/p/other.sh"; git_quiet -C "$SK_DIR" add -A; git_quiet -C "$SK_DIR" commit -m other; fi
  git_quiet -C "$SK_DIR" merge --no-ff --no-edit agent/1
  SK_SHA=$(git -C "$SK_DIR" rev-parse HEAD)
}

test_mg_reuse_a_no_ff_merge_with_the_tree_the_workers_green_run_tested_dispatches_nothing() {
  setup_reuse
  [ "$SK_SHA" != "$RU_W" ] || fail "the merge commit is the worker's commit"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  assert_eq "9100 success $SK_SHA 9100 $RU_W" "$(jq -r '"\(.reused) \(.conclusion) \(.sha) \(.relied_on.run_id) \(.relied_on.sha)"' <<<"$SK_OUT")"
  assert_eq "https://github.com/local/sample/actions/runs/9100" "$(jq -r .url <<<"$SK_OUT")"
  assert_contains "$(jq -r .why <<<"$SK_OUT")" "run 9100"
  if dispatched; then fail "CI was dispatched for a tree the worker's run already tested"; fi
  assert_eq "" "$(git -C "$ORIGIN" for-each-ref 'refs/heads/ci/')" "nothing was pushed"
}

test_mg_reuse_a_merge_whose_tree_differs_runs_the_gate() {
  setup_reuse moved
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  dispatched || fail "CI was not dispatched for a new tree"
  assert_eq "null 9001" "$(jq -r '"\(.reused // null) \(.run_id)"' <<<"$SK_OUT")"
}

test_mg_reuse_never_counts_a_run_that_was_not_green_for_that_commit() {
  setup_reuse "" failure
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  dispatched || fail "a red run was reused"
  assert_eq null "$(jq -r '.reused // null' <<<"$SK_OUT")"
  # A green run for another commit than the one named is not reused either.
  rm -rf "$TEST_TMPDIR/tracker" "$TEST_TMPDIR/skip" "$TEST_TMPDIR/skip-origin.git"
  setup_reuse
  jq --arg a "$SK_A" '.headSha = $a' "$FAKE_GH_DIR/run-9100.json" >"$TEST_TMPDIR/r" && mv "$TEST_TMPDIR/r" "$FAKE_GH_DIR/run-9100.json"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  dispatched || fail "a run for another commit was reused"
}

# The gate reads the run itself, not the worker's word that it ran in full
# (#212): it must be a dispatch of the gate workflow whose name shows every
# input it carries at its default.
test_mg_reuse_a_run_whose_name_shows_macos_false_runs_the_gate() {
  setup_reuse "" success "ci (macos=false)"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  dispatched || fail "a run that left the macOS jobs out was reused"
  assert_eq "null 9001" "$(jq -r '"\(.reused // null) \(.run_id)"' <<<"$SK_OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/skip.err")" "not reusing run 9100: its name shows macos=false"
}

test_mg_reuse_a_green_run_of_another_workflow_runs_the_gate() {
  setup_reuse
  jq '.workflowName = "lint.yml"' "$FAKE_GH_DIR/run-9100.json" >"$TEST_TMPDIR/r" && mv "$TEST_TMPDIR/r" "$FAKE_GH_DIR/run-9100.json"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  dispatched || fail "a run of another workflow was reused"
  assert_eq null "$(jq -r '.reused // null' <<<"$SK_OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/skip.err")" "not reusing run 9100: it is not a run of ci.yml"
}

test_mg_reuse_a_run_whose_name_carries_no_inputs_runs_the_gate() {
  setup_reuse "" success "CI"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  assert_eq 0 "$SK_RC" "$SK_OUT"
  dispatched || fail "a run whose name shows no inputs was reused"
  assert_eq null "$(jq -r '.reused // null' <<<"$SK_OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/skip.err")" "not reusing run 9100: its name (CI) carries no inputs"
}

test_mg_reuse_a_name_showing_an_input_the_workflow_does_not_declare_runs_the_gate() {
  setup_reuse "" success "ci (macos=true, shards=1)"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  dispatched || fail "a run whose name shows an undeclared input was reused"
  assert_contains "$(cat "$TEST_TMPDIR/skip.err")" "shards, which .github/workflows/ci.yml does not declare"
}

test_mg_reuse_a_run_that_was_not_dispatched_runs_the_gate() {
  setup_reuse
  jq '.event = "pull_request"' "$FAKE_GH_DIR/run-9100.json" >"$TEST_TMPDIR/r" && mv "$TEST_TMPDIR/r" "$FAKE_GH_DIR/run-9100.json"
  skip_gate --reuse-run 9100 --reuse-sha "$RU_W"
  dispatched || fail "a pull request's run was reused"
  assert_contains "$(cat "$TEST_TMPDIR/skip.err")" "not reusing run 9100: it was not a workflow_dispatch run"
}

# ---- a worker's CI run on its branch (#194)

# A CI machine whose project has an e2e check that never runs here, a gate
# workflow in the project config the worker reads, and a worker that runs
# CI on its branch (WORKER_CI=1). [config-extra] goes under ci_gate.
setup_worker_ci() { # [config-extra]
  setup_ci
  printf '#!/bin/sh\ntouch %s/e2e-ran-here\n' "$TEST_TMPDIR" >"$PROJECT/e2e.sh"
  gate_workflow "$PROJECT"
  printf '# Coding standards\n\n## Checks\n\n- `true`: proven to fail on 2026-11-13, breaking: x\n- `sh e2e.sh`: proven to fail on 2026-11-13, breaking: y (runs_locally: never)\n' >"$PROJECT/CODING_STANDARDS.md"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m standards
  git_quiet -C "$PROJECT" branch -f run/r1 main
  git_quiet -C "$PROJECT" push -q origin main
  mkdir -p "$PROJECT/.artisan-agent"
  printf 'ci_gate:\n  workflow: ci.yml\n%s' "${1:-}" >"$PROJECT/.artisan-agent/config.yml"
  export WORKER_CI=1 VERIFIER_RUN_CHECKS=1
}

dispatches() { grep -c '^workflow run' "$FAKE_GH_DIR/calls" 2>/dev/null || true; }

# verified_ticket, but judged whatever the verdict (fail exits 6).
judged_ticket() {
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >"$TEST_TMPDIR/judge.out" 2>"$TEST_TMPDIR/judge.err" || true
}

# #542: on a local merge gate the verifier still leaves an unmet check to CI,
# and runs the rest, the suite included.
test_mg_worker_ci_a_local_gate_verifier_leaves_unmet_checks_to_ci_and_runs_the_suite() {
  setup_worker_ci
  export ARTISAN_MERGE_GATE=local
  judged_ticket
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')" "$(cat "$TEST_TMPDIR/judge.out" "$TEST_TMPDIR/judge.err")"
  assert_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" "checks.sh run --leave-ci "
  assert_eq '["true"]' "$(state_get '.tickets["1"].verifications[0].checks.commands | tojson')"
  [ ! -e "$TEST_TMPDIR/e2e-ran-here" ] || fail "the e2e check ran on this machine"
}

test_mg_worker_ci_the_verifier_passes_a_green_branch_run_and_the_merge_gate_reuses_it() {
  setup_worker_ci
  judged_ticket
  local commit=
  commit=$(state_get '.tickets["1"].evidence.commit')
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')" "$(cat "$TEST_TMPDIR/judge.out" "$TEST_TMPDIR/judge.err")"
  assert_eq "9001 $commit true" "$(state_get '.tickets["1"].evidence.checks.ci_run | "\(.run_id) \(.sha) \(.full)"')"
  # The verifier didn't run the e2e check here: it was left to the worker's CI run.
  assert_eq '["true"]' "$(state_get '.tickets["1"].verifications[0].checks.commands | tojson')"
  assert_eq '["sh e2e.sh"]' "$(state_get '.tickets["1"].verifications[0].checks.ci_only | tojson')"
  assert_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" '- `sh e2e.sh`: runs on CI'
  [ ! -e "$TEST_TMPDIR/e2e-ran-here" ] || fail "the e2e check ran on this machine"
  assert_eq 1 "$(dispatches)" "only the worker's run"
  assert_eq 1 "$(state_get '.tickets["1"].evidence.checks.ci_cost.runs')" "the branch run's cost is on the evidence"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "9001 true" "$(state_get '.tickets["1"].suite | "\(.reused) \(.passed)"')"
  assert_eq 1 "$(dispatches)" "the merge gate dispatched nothing"
  assert_eq 9001 "$(state_get '[.events[] | select(.event == "merge-gate-reused")] | last | .run_id')"
}

test_mg_worker_ci_the_verifier_fails_a_commit_with_no_green_run_for_a_ci_only_check() {
  setup_worker_ci
  unset WORKER_CI
  judged_ticket
  assert_eq fail "$(state_get '.tickets["1"].evidence.verdict')"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[0].evidence.why')" "no green CI run"
  assert_contains "$(state_get '[.tickets["1"].evidence.checks.results[] | select(.ci) | .result] | join(" ")')" "worker-ci.sh run"
  assert_eq '["sh e2e.sh:false"]' "$(state_get '[.tickets["1"].evidence.checks.results[] | select(.ci) | "\(.command):\(.passed)"] | tojson')"
}

test_mg_worker_ci_a_red_branch_run_fails_the_verifier_too() {
  setup_worker_ci
  echo failure >"$FAKE_GH_DIR/ci-outcome"
  judged_ticket
  rm "$FAKE_GH_DIR/ci-outcome"
  assert_eq fail "$(state_get '.tickets["1"].evidence.verdict')"
}

test_mg_worker_ci_with_worker_inputs_the_run_passes_them_and_the_merge_gate_runs_in_full() {
  setup_worker_ci '  worker_inputs:
    macos: false
'
  judged_ticket
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "-f macos=false"
  assert_eq false "$(state_get '.tickets["1"].evidence.checks.ci_run.full')"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "null 9002" "$(state_get '.tickets["1"].suite | "\(.reused // null) \(.run_id)"')"
  assert_eq 2 "$(dispatches)" "the merge gate ran CI in full"
}

# The evidence's full is a record only (#212): the gate reads the run.
test_mg_worker_ci_a_run_named_macos_false_is_not_reused_though_its_evidence_says_full() {
  setup_worker_ci
  judged_ticket
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')"
  assert_eq "9001 true" "$(state_get '.tickets["1"].evidence.checks.ci_run | "\(.run_id) \(.full)"')"
  # GitHub names the run as a Linux-only one, whatever the record says.
  jq '.displayTitle = "ci (macos=false)"' "$FAKE_GH_DIR/run-9001.json" >"$TEST_TMPDIR/r" && mv "$TEST_TMPDIR/r" "$FAKE_GH_DIR/run-9001.json"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "null 9002" "$(state_get '.tickets["1"].suite | "\(.reused // null) \(.run_id)"')"
  assert_eq 2 "$(dispatches)" "the merge gate ran CI"
  assert_contains "$(cat "$RUN_DIR"/merges/*.gate.log)" "not reusing run 9001: its name shows macos=false"
}

test_mg_worker_ci_a_run_with_worker_inputs_that_leave_no_job_out_is_reused() {
  setup_worker_ci '  worker_inputs:
    runner: ubicloud
'
  judged_ticket
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')"
  assert_eq false "$(state_get '.tickets["1"].evidence.checks.ci_run.full')"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "9001 true" "$(state_get '.tickets["1"].suite | "\(.reused) \(.passed)"')"
  assert_eq 1 "$(dispatches)" "the merge gate dispatched nothing"
}

test_mg_worker_ci_a_later_red_run_for_the_same_commit_fails_the_verifier() {
  setup_worker_ci
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  local res=
  res="$RUN_DIR/results/1.1.result.json"
  jq '.ci_runs += [.ci_runs[0] + {run_id: 9002, conclusion: "failure"}]' "$res" >"$res.tmp" && mv "$res.tmp" "$res"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >/dev/null 2>&1 || true
  assert_eq fail "$(state_get '.tickets["1"].evidence.verdict')"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[0].evidence.why')" "concluded failure"
  assert_eq "2" "$(state_get '.tickets["1"].evidence.checks.ci_cost.runs')"
}

# ------------------------------------------- no CI verdict parks, never merges (#461)

# mg_ci [extra args]: merge-gate.sh ci on the project's HEAD. Sets MG_OUT and
# MG_STATUS.
MG_OUT= MG_STATUS=
mg_ci() {
  MG_STATUS=0
  MG_OUT=$("$MG" ci --provider github-actions --repo local/sample --workflow ci.yml --branch ci/np-1 \
    --sha "$(git -C "$PROJECT" rev-parse HEAD)" --dir "$PROJECT" --timeout-minutes 1 \
    "$@" 2>"$TEST_TMPDIR/mg.err") || MG_STATUS=$?
}

test_mg_no_verdict_a_failed_dispatch_is_19_naming_the_commit() {
  setup_ci
  touch "$FAKE_GH_DIR/ci-unavailable"
  mg_ci --start-minutes 0
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "could not dispatch ci.yml"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "$(git -C "$PROJECT" rev-parse HEAD)"
  assert_eq "ci" "$(jq -r .tier <<<"$MG_OUT")"
}

# setup_late_run ID: run ID is listed only after the adapter's start has given
# up on it (#591).
setup_late_run() {
  export ARTISAN_CI_START_POLL_SECONDS=0 ARTISAN_CI_START_FIND_SECONDS=0 ARTISAN_CI_LATE_RUN_SECONDS=5
  echo "$1 2" >"$FAKE_GH_DIR/ci-list-late"
}

test_mg_start_timeout_cancels_the_late_listed_run_and_parks_with_the_adapters_error() {
  setup_ci
  verified_ticket
  setup_late_run 9001
  echo never >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "cancelled" "$(jq -r .conclusion "$FAKE_GH_DIR/run-9001.json")"
  assert_contains "$(state_get '.ci_park.why')" "GitHub listed no new run within 0s"
  assert_contains "$(state_get '.ci_park.why')" "cancelled run 9001"
  assert_eq "returned" "$(state_get '.tickets["1"].status')"
  assert_eq "0" "$(state_get '.tickets["1"].failures // [] | length')"
  assert_eq "null" "$(state_get '.tickets["1"].suite')"
  assert_eq "" "$(ci_branches)" "the ci branch is gone"
}

test_mg_start_timeout_cancels_the_late_run_not_an_earlier_one_of_the_commit() {
  setup_ci
  setup_late_run 9002
  echo never >"$FAKE_GH_DIR/ci-outcome"
  git_quiet -C "$PROJECT" push origin HEAD:refs/heads/ci/np-1
  gh workflow run ci.yml -R local/sample --ref ci/np-1
  mg_ci
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_eq "cancelled" "$(jq -r .conclusion "$FAKE_GH_DIR/run-9002.json")" "$MG_OUT"
  assert_eq "null" "$(jq -r .conclusion "$FAKE_GH_DIR/run-9001.json")" "the earlier run is left alone"
}

test_mg_start_timeout_of_a_run_already_finished_says_so_and_cancels_nothing() {
  setup_ci
  setup_late_run 9001
  mg_ci
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "run 9001 had already finished"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_start_timeout_with_no_run_ever_listed_names_it_to_cancel_by_hand() {
  setup_ci
  export ARTISAN_CI_START_POLL_SECONDS=0 ARTISAN_CI_START_FIND_SECONDS=0 ARTISAN_CI_LATE_RUN_SECONDS=1
  echo 0 >"$FAKE_GH_DIR/ci-list-blank-after"
  mg_ci
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "GitHub listed no new run"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "cancel by hand the run of ci.yml on ci/np-1 for $(git -C "$PROJECT" rev-parse HEAD)"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_start_a_refused_dispatch_parks_with_the_adapters_error_and_cancels_nothing() {
  setup_ci
  touch "$FAKE_GH_DIR/ci-unavailable"
  mg_ci
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "HTTP 503: Service Unavailable"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_start_timeout_of_the_base_run_cancels_it_too() {
  setup_ci
  verified_ticket
  setup_late_run 9002
  # The merge commit is red; the base's run never concludes on its own.
  echo never >"$FAKE_GH_DIR/ci-outcome"
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  merge_1
  assert_eq "cancelled" "$(jq -r .conclusion "$FAKE_GH_DIR/run-9002.json")" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(jq -c '[.. | objects | .unjudged? // empty]' "$RUN_DIR/state.json")" "listed no new run within 0s; cancelled run 9002"
}

test_mg_no_verdict_a_run_no_runner_starts_is_19_and_cancelled() {
  setup_ci
  echo queued >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "no runner started ci.yml"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "$(git -C "$PROJECT" rev-parse HEAD)"
  assert_eq "" "$(ci_branches)" "the ci branch is gone"
}

test_mg_started_run_is_never_cancelled_when_a_later_list_comes_back_empty() {
  setup_ci
  echo never >"$FAKE_GH_DIR/ci-outcome"
  echo 3 >"$FAKE_GH_DIR/ci-list-blank-after"
  mg_ci --start-minutes 0 --deadline "$(($(date +%s) + 3))"
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "no conclusion from ci.yml"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_run_with_a_started_job_is_never_cancelled_though_its_status_is_waiting() {
  setup_ci
  echo waiting-started >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0 --deadline "$(($(date +%s) + 3))"
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "no conclusion from ci.yml"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_run_with_a_started_job_is_never_cancelled_though_its_status_is_queued() {
  setup_ci
  echo queued-job-started >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0 --deadline "$(($(date +%s) + 3))"
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "no conclusion from ci.yml"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "run cancel"
}

test_mg_no_verdict_a_run_that_started_and_went_red_is_still_red() {
  setup_ci
  echo failure >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0
  assert_eq 7 "$MG_STATUS" "$MG_OUT"
  assert_eq "ci failure" "$(jq -r '"\(.tier) \(.conclusion)"' <<<"$MG_OUT")"
}

test_mg_no_verdict_wave_merge_on_a_failed_dispatch_parks_and_merges_nothing() {
  setup_ci
  verified_ticket
  touch "$FAKE_GH_DIR/ci-unavailable"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "returned" "$(state_get '.tickets["1"].status')"
  assert_eq "ci" "$(state_get '[.events[] | select(.event == "parked")] | last | .reason')"
  assert_contains "$(state_get '.ci_park.why')" "could not dispatch ci.yml"
  assert_contains "$(state_get '.ci_park.why')" "$(state_get '.ci_park.sha')"
  assert_eq "null" "$(state_get '.tickets["1"].suite')"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran here with no CI verdict"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>&1)" "could not dispatch ci.yml"
}

test_mg_no_verdict_wave_merge_on_a_run_no_runner_starts_parks_and_merges_nothing() {
  setup_ci
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.start_wait_minutes = 0'
  verified_ticket
  echo queued >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "returned" "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.ci_park.why')" "no runner started ci.yml"
  assert_contains "$(state_get '.ci_park.why')" "$(state_get '.ci_park.sha')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>&1)" "no runner started ci.yml"
  assert_not_contains "$(state_get '.tickets["1"].suite.tier')" "local:"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran here with no CI verdict"
}

# ------------------------------------------- stay under the GitHub API limit (#460)

test_mg_rate_limit_low_waits_logs_rate_limited_and_never_dispatches() {
  setup_ci
  # 50 calls left, the reset 2 s away on every read: the gate waits for it,
  # still finds the limit low, and parks before its deadline.
  echo "50 2" >"$FAKE_GH_DIR/rate-limit"
  mg_ci --start-minutes 0 --deadline "$(($(date +%s) + 5))"
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_eq "rate-limited" "$(jq -r .kind <<<"$MG_OUT")"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "rate limited"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "was not dispatched"
  assert_eq 50 "$(jq -r '.rate_limited[0].remaining' <<<"$MG_OUT")"
  assert_eq 300 "$(jq -r '.rate_limited[0].threshold' <<<"$MG_OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/mg.err")" "rate-limited"
  assert_not_contains "$(cat "$FAKE_GH_DIR/calls")" "workflow run"
  assert_eq "" "$(ci_branches)" "the ci branch is gone"
}

test_mg_rate_limit_that_resets_in_time_is_waited_out_then_the_gate_goes_on() {
  setup_ci
  printf '50 1\n5000 3600\n' >"$FAKE_GH_DIR/rate-limit"
  echo success >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0
  assert_eq 0 "$MG_STATUS" "$MG_OUT"
  assert_eq 1 "$(jq -r '.rate_limited | length' <<<"$MG_OUT")"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "workflow run"
}

test_mg_rate_limit_threshold_comes_from_the_flag() {
  setup_ci
  echo "400 1" >"$FAKE_GH_DIR/rate-limit"
  echo success >"$FAKE_GH_DIR/ci-outcome"
  mg_ci --start-minutes 0 --rate-threshold 300
  assert_eq 0 "$MG_STATUS" "$MG_OUT"
  assert_eq "null" "$(jq -c '.rate_limited' <<<"$MG_OUT")" "400 left is above 300"
}

test_mg_dispatch_that_fails_for_rate_limiting_parks_on_ci_with_that_reason() {
  setup_ci
  touch "$FAKE_GH_DIR/ci-rate-limited"
  mg_ci --start-minutes 10
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_eq "rate-limited" "$(jq -r .kind <<<"$MG_OUT")"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "rate limited: could not dispatch ci.yml"
  assert_not_contains "$(jq -r .why <<<"$MG_OUT")" "no runner"
}

test_mg_wave_merge_on_a_rate_limited_dispatch_parks_ci_and_status_shows_it() {
  setup_ci
  verified_ticket
  touch "$FAKE_GH_DIR/ci-rate-limited"
  printf '50 1\n5000 3600\n' >"$FAKE_GH_DIR/rate-limit"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "returned" "$(state_get '.tickets["1"].status')"
  assert_eq "ci" "$(state_get '[.events[] | select(.event == "parked")] | last | .reason')"
  assert_eq "rate-limited" "$(state_get '[.events[] | select(.event == "parked")] | last | .kind')"
  assert_contains "$(state_get '.ci_park.why')" "rate limited: could not dispatch"
  assert_eq "50" "$(state_get '[.events[] | select(.event == "rate-limited")] | last | .remaining')"
  local status_out=
  status_out=$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>&1)
  assert_contains "$status_out" "rate limited: could not dispatch"
  assert_contains "$status_out" "rate-limited: 1 gate wait for the GitHub API limit"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the suite ran here with no CI verdict"
}

test_mg_default_poll_interval_is_longer_than_20_seconds_and_read_from_config() {
  local tpl=
  tpl=$(python3 -I "$SCRIPTS/lib/yaml-subset.py" "$PLUGIN_ROOT/templates/config.yml")
  [ "$(jq -r '.ci_gate.poll_seconds' <<<"$tpl")" -gt 20 ] || fail "the template's ci_gate.poll_seconds is not over 20"
  assert_eq 300 "$(jq -r '.ci_gate.rate_limit_threshold' <<<"$tpl")"
  assert_contains "$(cat "$PLUGIN_ROOT/templates/config.yml")" "poll_seconds (#460)"
}

test_mg_wave_passes_the_plans_rate_limit_threshold_to_the_gate() {
  setup_ci
  # 100 calls left is under the default 300 but over the plan's 60: no wait.
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate.rate_limit_threshold = 60 | .plan.config.ci_gate.poll_seconds = 7'
  verified_ticket
  echo "100 1" >"$FAKE_GH_DIR/rate-limit"
  echo success >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "0" "$(state_get '[.events[] | select(.event == "rate-limited")] | length')"
}

test_mg_rate_limit_hit_while_polling_waits_then_parks_with_the_rate_limited_kind() {
  setup_ci
  # Plenty left for the dispatch, then 50 with the reset 2 s away on every read.
  printf '5000 3600\n50 2\n' >"$FAKE_GH_DIR/rate-limit"
  echo never >"$FAKE_GH_DIR/ci-outcome"
  ARTISAN_CI_RATE_CHECK_SECONDS=0 mg_ci --start-minutes 0 --deadline "$(($(date +%s) + 5))"
  assert_eq 19 "$MG_STATUS" "$MG_OUT"
  assert_eq "rate-limited" "$(jq -r .kind <<<"$MG_OUT")"
  assert_contains "$(jq -r .why <<<"$MG_OUT")" "rate limited"
  assert_contains "$(cat "$FAKE_GH_DIR/calls")" "workflow run"
}

# ---- only a CI-confirmed run stands in for the merge gate (#548, ADR 0006)

# Ticket 1 verified, with a green ledger entry for the suite on the tree the
# merge will have (the base has not moved, so the worker's tree).
ledgered_ticket() {
  verified_ticket
  local commit="" suite=""
  commit=$(state_get '.tickets["1"].evidence.commit')
  suite=$(state_get '.plan.suite_command')
  : >"$TEST_TMPDIR/ledger.log"
  "$SCRIPTS/checks.sh" record --in "$PROJECT" --ledger "$RUN_DIR/ledger" --commit "$commit" \
    --command "$suite" --exit-code 0 --log "$TEST_TMPDIR/ledger.log" >/dev/null
  assert_eq 1 "$("$SCRIPTS/checks.sh" ledger --dir "$PROJECT" --ledger "$RUN_DIR/ledger" \
    --tree "$(git -C "$PROJECT" rev-parse "$commit^{tree}")" --command "$suite" | jq length)" "the entry is on offer"
}

test_mg_a_ledger_entry_for_the_merge_tree_does_not_stand_in_for_the_ci_gate() {
  setup_ci
  ledgered_ticket
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 1 "$(dispatches)" "the gate ran CI"
  assert_eq "null 9001" "$(state_get '.tickets["1"].suite | "\(.reused // null) \(.run_id)"')"
}

test_mg_a_local_gate_runs_the_suite_even_with_a_ledger_entry_for_the_merge_tree() {
  setup_ci
  export ARTISAN_MERGE_GATE=local
  ledgered_ticket
  rm -f "$TEST_TMPDIR/suite-ran-here"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the local gate did not run the suite"
  assert_eq "local true" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed)"')"
}

# A worker with no suite host runs its full suite on CI on its branch (#543):
# that run is in tests.full_suite.ci_run, not in the verifier's checks.
suite_run_on_ci() { # run-conclusion
  setup_ci
  gate_workflow "$PROJECT"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m workflow
  git_quiet -C "$PROJECT" branch -f run/r1 main
  git_quiet -C "$PROJECT" push -q origin main
  verified_ticket
  local commit=""
  commit=$(state_get '.tickets["1"].evidence.commit')
  jq -n --arg sha "$commit" --arg c "$1" '{databaseId: 9100, workflowName: "ci.yml", headBranch: "agent/1",
    displayTitle: "ci (macos=true)", headSha: $sha, event: "workflow_dispatch", status: "completed", conclusion: $c,
    url: "https://github.com/local/sample/actions/runs/9100", jobs: [{name: "e2e", conclusion: $c}]}' >"$FAKE_GH_DIR/run-9100.json"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].evidence.tests.full_suite =
    {where: "ci", ran: true, commit: $sha, passed: true, ci_run: {run_id: 9100, sha: $sha}}' --arg sha "$commit"
}

test_mg_the_workers_full_suite_run_on_ci_is_reused_for_the_same_tree() {
  suite_run_on_ci success
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "9100 true" "$(state_get '.tickets["1"].suite | "\(.reused) \(.passed)"')"
  assert_eq 0 "$(dispatches)" "the merge gate dispatched nothing"
}

test_mg_a_full_suite_run_the_provider_does_not_confirm_green_runs_the_gate() {
  suite_run_on_ci failure
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "null 1" "$(state_get '.tickets["1"].suite.reused // null') $(dispatches)"
}

# The local gate leaves out a check this machine lacks a capability for, and
# names it (#575).
local_needs_gate() { # runs the local gate on the joined suite of $@
  mkdir -p needs home
  { printf '## Checks\n\n'; printf -- '- %s\n' "$@"; } >needs/CODING_STANDARDS.md
  local suite=
  suite=$("$PLUGIN_ROOT/scripts/checks.sh" suite --dir needs)
  RC=0
  OUT=$(ARTISAN_HOME="$PWD/home" ARTISAN_HOST_OS=linux "$PLUGIN_ROOT/scripts/merge-gate.sh" local --dir needs --command "$suite" --log gate.log) || RC=$?
}

test_mg_local_leaves_out_a_check_this_machine_cannot_run_and_names_it() {
  local_needs_gate '`echo unit ran`: x' '`echo ksp ran; false`: x (needs: ksp)' '`echo linux ran`: x (needs: linux)'
  assert_eq 0 "$RC" "$OUT $(cat gate.log)"
  assert_eq "left out echo ksp ran; false (needs: ksp; this machine lacks ksp)
unit ran
linux ran" "$(cat gate.log)"
  assert_eq '["echo ksp ran; false"] ["ksp"]' "$(jq -r '"\([.left_out[].command] | tojson) \(.left_out[0].missing | tojson)"' <<<"$OUT")"
}

test_mg_local_with_every_check_left_out_passes_and_says_nothing_ran() {
  local_needs_gate '`false`: x (needs: ci)'
  assert_eq 0 "$RC" "$OUT"
  assert_contains "$(cat gate.log)" "left out false (needs: ci; this machine lacks ci)"
  assert_contains "$(cat gate.log)" "nothing run"
}

# The merge gate judges a CI run by its overall conclusion alone, never by a
# job name, so a workflow split into shards needs no change here (#166).
test_merge_gate_judges_the_run_by_its_overall_conclusion_only() {
  local mg="$PLUGIN_ROOT/scripts/merge-gate.sh" branch=
  # Job names are recorded, never matched on (failed jobs' logs are read
  # only to name the failing tests, after the verdict).
  grep -q 'select(.name' "$mg" && fail "merge-gate.sh must not select on a job name"
  # The verdict is a case on the run's overall conclusion.
  grep -qF 'conclusion=$(jq -r '"'"'.conclusion // ""'"'"' <<<"$view")' "$mg" \
    || fail "the verdict must come from the run's overall .conclusion"
  grep -qF 'case "$conclusion" in' "$mg" || fail "the verdict must be a case on \$conclusion"
  # Its failure | timed_out branch, up to its ;;, records the run and is red.
  branch=$(awk '/^ *failure \| timed_out\)/ {on=1} on {print} on && /;;/ {exit}' "$mg")
  [ -n "$branch" ] || fail "no failure | timed_out branch in the verdict"
  grep -qF 'record "$view" ""' <<<"$branch" || fail "a failed run must be recorded"
  grep -qF 'return 7' <<<"$branch" || fail "a failed run must be red (exit 7)"
  return 0
}

# A local gate's scope (#841): selection for an all-low batch, full otherwise.
# The selected command leaves the tests it was given in a file.
select_local() { # risk [extra-test]
  export ARTISAN_MERGE_GATE=local
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_selection = "on"
    | .plan.config.selected_tests_command = ("printf \"%s\\n\" > " + $out)' --arg out "$TEST_TMPDIR/selected-args"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].evidence.risk = {risk: $r, tests: $t}' \
    --arg r "$1" --argjson t "$(jq -nc --arg t "${2:-check.sh}" '[$t]')"
}

test_mg_a_local_gate_for_a_low_risk_ticket_runs_its_selection_not_the_suite() {
  setup_ci
  verified_ticket
  select_local low
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ ! -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the full suite ran"
  assert_eq "check.sh" "$(cat "$TEST_TMPDIR/selected-args")" "the selection ran"
  assert_eq "local true selection" "$(state_get '.tickets["1"].suite | "\(.mode) \(.passed) \(.scope)"')"
  assert_eq "selection" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

test_mg_a_local_gate_for_a_medium_risk_ticket_runs_the_full_suite() {
  setup_ci
  verified_ticket
  select_local medium
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the full suite did not run"
  [ ! -e "$TEST_TMPDIR/selected-args" ] || fail "the selection ran"
  assert_eq "full" "$(state_get '.tickets["1"].suite.scope')"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

test_mg_a_local_gate_for_a_ticket_with_a_high_risk_floor_runs_the_full_suite() {
  setup_ci
  verified_ticket
  select_local low
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.tickets["1"].risk_floor = "high"'
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "a miss's rework ran a selection"
  assert_eq "full" "$(state_get '.tickets["1"].suite.scope')"
}

test_mg_a_local_gate_after_a_miss_in_the_run_runs_the_full_suite_for_a_low_risk_ticket() { # #845
  setup_ci
  verified_ticket
  select_local low
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.misses = [{ticket: "9", test: "tests/x.test.sh"}]'
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "the full suite did not run"
  assert_eq "full" "$(state_get '.tickets["1"].suite.scope')"
}

test_mg_a_local_gate_with_selection_off_or_no_judged_risk_runs_the_full_suite() {
  setup_ci
  verified_ticket
  select_local low
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_selection = "shadow"'
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "shadow mode did not run the full suite"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

test_mg_a_red_selection_gate_undoes_the_merge_as_a_red_suite_does() {
  setup_ci
  verified_ticket
  select_local low
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.selected_tests_command = "sh -c \"exit 1\" --"'
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "the merge was undone"
  assert_eq "false selection" "$(state_get '.tickets["1"].suite | "\(.passed) \(.scope)"')"
}

# select_ci [workflow-inputs]: a gate workflow at ci.yml in the project
# declaring those inputs (#842); select_local sets the selection on.
select_ci() {
  local inputs="${1-      tests:}"
  mkdir -p "$PROJECT/.github/workflows"
  printf 'name: gate\non:\n  workflow_dispatch:\n    inputs:\n%s\n' "$inputs" >"$PROJECT/.github/workflows/ci.yml"
  git_quiet -C "$PROJECT" add .github && git_quiet -C "$PROJECT" commit -m "gate workflow" && git_quiet -C "$PROJECT" push origin HEAD
}

ci_gate_inputs() { jq -c '.inputs // {}' "$FAKE_GH_DIR/run-9001.json"; }

test_mg_a_ci_gate_for_an_all_low_batch_dispatches_with_its_selection_in_the_tests_input() {
  setup_ci
  select_ci
  verified_ticket
  select_local low
  export ARTISAN_MERGE_GATE=ci
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq '{"tests":"check.sh"}' "$(ci_gate_inputs)" "the workflow got the selection"
  assert_eq "selection check.sh" "$(state_get '[.events[] | select(.event == "merge-gate")][0] | "\(.scope) \(.tests // "")"')"
  assert_eq "selection" "$(state_get '.tickets["1"].suite.scope')" "the suite record says the gate ran a selection"
}

test_mg_a_ci_gate_for_a_medium_risk_ticket_dispatches_with_no_tests_input() {
  setup_ci
  select_ci
  verified_ticket
  select_local medium
  export ARTISAN_MERGE_GATE=ci
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq '{}' "$(ci_gate_inputs)"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

test_mg_a_ci_gate_whose_workflow_has_no_tests_input_gets_no_input_and_runs_in_full() {
  setup_ci
  select_ci "      other:"
  verified_ticket
  select_local low
  export ARTISAN_MERGE_GATE=ci
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq '{}' "$(ci_gate_inputs)"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

test_mg_a_ci_gate_is_recorded_as_full() {
  setup_ci
  verified_ticket
  select_local low
  export ARTISAN_MERGE_GATE=ci
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "full" "$(state_get '[.events[] | select(.event == "merge-gate")][0].scope')"
}

# Shadow mode at a local gate (#846): the gate runs the full suite; the
# selection it would have run is compared with the JUnit results the suite
# wrote, and a failed test outside it is a shadow miss on the state.
shadow_local() { # [test_results glob]: shadow mode, a suite writing JUnit results
  export ARTISAN_MERGE_GATE=local
  cat >"$TEST_TMPDIR/write-results.sh" <<'SH'
mkdir -p results
cat >results/junit.xml <<'XML'
<testsuite><testcase name="a" file="check.sh" time="0.5"/><testcase name="b" file="other.test.sh" time="1"><failure/></testcase></testsuite>
XML
SH
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_selection = "shadow"
    | .plan.config.selected_tests_command = "true"
    | .plan.suite_command = ("touch " + $mark + " && sh check.sh && sh " + $w)' \
    --arg mark "$TEST_TMPDIR/suite-ran-here" --arg w "$TEST_TMPDIR/write-results.sh"
  [ -z "${1:-}" ] || "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.test_results = $g' --arg g "$1"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].evidence.risk = {risk: "low", tests: ["check.sh"]}'
}

test_mg_a_shadow_gate_records_a_miss_for_a_failed_test_outside_the_selection() {
  setup_ci
  verified_ticket
  shadow_local 'results/*.xml'
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  [ -e "$TEST_TMPDIR/suite-ran-here" ] || fail "shadow mode did not run the full suite"
  assert_eq 'true|true' "$(state_get '.tickets["1"].shadow | [.measured, (.selection | index("check.sh") != null)] | map(tostring) | join("|")')"
  assert_eq '[{"test":"other.test.sh","tickets":["1"]}]' "$(state_get '.shadow_misses | tojson')"
  assert_eq 'other.test.sh' "$(state_get '[.events[] | select(.event == "shadow-miss")][0].tests[0]')"
}

test_mg_a_shadow_gate_without_test_results_says_not_measured() {
  setup_ci
  verified_ticket
  shadow_local
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 'false' "$(state_get '.tickets["1"].shadow.measured')"
  assert_contains "$(state_get '.tickets["1"].shadow.why')" "not measured"
  assert_eq '0' "$(state_get '(.shadow_misses // []) | length')"
}
