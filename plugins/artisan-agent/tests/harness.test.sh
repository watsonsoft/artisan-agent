# Tests for the harness itself, run through its command line.

FIXTURES="$TESTS_DIR/fixtures/harness"

test_a_passing_suite_exits_zero_and_counts_passes() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/passing" 2>&1) || status=$?
  assert_eq 0 "$status" "exit status"
  assert_contains "$out" "1 passed, 0 failed"
}

test_a_failing_test_fails_the_suite_and_is_named_with_its_message() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/failing" 2>&1) || status=$?
  assert_eq 1 "$status" "exit status"
  assert_contains "$out" "FAIL sample: test_fails_an_assertion"
  assert_contains "$out" "the fixture's assertion: expected [expected], got [actual]"
  assert_contains "$out" "1 passed, 2 failed"
}

test_a_failed_command_inside_a_test_fails_it() {
  local out=
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/failing" 2>&1) || true
  assert_contains "$out" "FAIL sample: test_stops_at_first_failed_command"
  case "$out" in
    *"should not be reached"*) fail "test kept running after a failed command" ;;
  esac
}

test_an_empty_suite_is_never_green() {
  assert_status 2 "$TESTS_DIR/run.sh" "$FIXTURES/empty"
}

test_a_missing_directory_is_an_error() {
  assert_status 2 "$TESTS_DIR/run.sh" "$TEST_TMPDIR/does-not-exist"
}

test_each_test_starts_in_its_own_empty_directory() {
  assert_eq "$TEST_TMPDIR" "$(pwd -P)"
  assert_eq "" "$(ls -A)"
}

test_a_test_that_sets_an_exit_trap_then_dies_is_reported_failed() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/exit-trap-dies" 2>&1) || status=$?
  assert_eq 1 "$status" "exit status"
  assert_contains "$out" "FAIL sample: test_trap_then_unbound_variable"
  assert_contains "$out" "0 passed, 1 failed"
}

test_a_test_with_an_exit_trap_that_passes_is_still_ok() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/exit-trap-passes" 2>&1) || status=$?
  assert_eq 0 "$status" "exit status"
  assert_contains "$out" "ok   sample: test_trap_then_passes"
}

# --- -j and --shard ---

# run_all_in dir [args...]: the harness's whole output and exit status, as
# "<status>\n<output>", with a fresh private scratch root so runs don't mix.
run_all_in() {
  local dir=$1 out= status=0
  shift
  out=$("$TESTS_DIR/run.sh" "$@" "$dir" 2>&1) || status=$?
  printf '%s\n%s\n' "$status" "$out"
}

test_parallel_output_and_exit_status_match_a_serial_run() {
  local d= serial= parallel=
  for d in passing failing empty exit-trap-dies exit-trap-passes many slow-first; do
    serial=$(run_all_in "$FIXTURES/$d")
    parallel=$(run_all_in "$FIXTURES/$d" -j 4)
    assert_eq "$serial" "$parallel" "-j 4 on $d"
  done
}

test_parallel_prints_a_slow_test_first_when_it_is_listed_first() {
  local out=
  out=$("$TESTS_DIR/run.sh" -j 3 "$FIXTURES/slow-first" 2>&1) || true
  assert_eq "ok   sample: test_a_slow" "$(printf '%s\n' "$out" | sed -n 1p)"
  assert_eq "ok   sample: test_b_fast" "$(printf '%s\n' "$out" | sed -n 2p)"
  assert_eq "FAIL sample: test_c_fails_fast" "$(printf '%s\n' "$out" | sed -n 3p)"
}

test_parallel_jobs_really_overlap() {
  # Three two-second tests finish well under six seconds with -j 3.
  local start= end=
  start=$(date +%s)
  "$TESTS_DIR/run.sh" -j 3 "$FIXTURES/slow-first" >/dev/null 2>&1 || true
  mkdir "$TEST_TMPDIR/three"
  local n=
  for n in 1 2 3; do
    printf 'test_s%s() { sleep 3; }\n' "$n" >"$TEST_TMPDIR/three/t$n.test.sh"
  done
  start=$(date +%s)
  "$TESTS_DIR/run.sh" -j 3 "$TEST_TMPDIR/three" >/dev/null 2>&1
  end=$(date +%s)
  [ $((end - start)) -lt 8 ] || fail "three 3s tests took $((end - start))s under -j 3"
}

test_every_parallel_job_has_its_own_scratch_directory_and_no_artisan_variables() {
  mkdir "$TEST_TMPDIR/probe"
  local n=
  for n in 1 2 3 4; do
    cat >"$TEST_TMPDIR/probe/p$n.test.sh" <<'PROBE'
test_probe() {
  # lib.sh sets its own (TEST_LIB_ARTISAN_VARS); anything else came from the caller.
  local leaked=
  leaked=$(artisan_vars_from_caller)
  [ -z "$leaked" ] || fail "ARTISAN_ variables reached the test: $leaked"
  [ -z "$(ls -A)" ] || fail "scratch directory was not empty: $(ls -A)"
  : > "$TEST_TMPDIR/mine"
  sleep 1
  [ "$(ls -A)" = mine ] || fail "another job wrote into this scratch directory"
}
PROBE
  done
  local out= status=0
  out=$(ARTISAN_RUN=leak ARTISAN_X=1 "$TESTS_DIR/run.sh" -j 4 "$TEST_TMPDIR/probe" 2>&1) || status=$?
  assert_eq 0 "$status" "exit status: $out"
  assert_contains "$out" "4 passed, 0 failed"
}

test_the_pass_marker_rule_holds_under_parallel_jobs() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" -j 4 "$FIXTURES/exit-trap-dies" 2>&1) || status=$?
  assert_eq 1 "$status" "exit status"
  assert_contains "$out" "FAIL sample: test_trap_then_unbound_variable"
}

test_shards_together_cover_every_test_exactly_once() {
  local n=3 i= all= shard=
  all=$("$TESTS_DIR/run.sh" "$FIXTURES/many" 2>&1 | grep -E '^(ok|FAIL) ')
  assert_eq 7 "$(printf '%s\n' "$all" | wc -l | tr -d ' ')" "tests in the fixture"
  shard=""
  for i in $(seq 1 $n); do
    shard="$shard$("$TESTS_DIR/run.sh" --shard "$i/$n" "$FIXTURES/many" 2>&1 | grep -E '^(ok|FAIL) ')
"
  done
  assert_eq "$(printf '%s\n' "$all" | sort)" "$(printf '%s' "$shard" | sort)" "union of the shards"
}

test_a_shard_takes_every_nth_test_from_the_ith_and_combines_with_j() {
  local out=
  out=$("$TESTS_DIR/run.sh" -j 3 --shard 2/3 "$FIXTURES/many" 2>&1)
  # Full order: other: test_seven, test_six; sample: test_five, test_four, test_one, test_three, test_two.
  assert_eq "ok   other: test_six
ok   sample: test_one

2 passed, 0 failed" "$out"
}

test_bad_j_and_shard_arguments_are_usage_errors() {
  assert_status 2 "$TESTS_DIR/run.sh" -j 0 "$FIXTURES/passing"
  assert_status 2 "$TESTS_DIR/run.sh" -j x "$FIXTURES/passing"
  assert_status 2 "$TESTS_DIR/run.sh" --shard 0/3 "$FIXTURES/passing"
  assert_status 2 "$TESTS_DIR/run.sh" --shard 4/3 "$FIXTURES/passing"
  assert_status 2 "$TESTS_DIR/run.sh" --shard nonsense "$FIXTURES/passing"
  assert_status 2 "$TESTS_DIR/run.sh" --bogus "$FIXTURES/passing"
}

# ------------------------------------------------- negated piped grep -q

# A negated `grep -q` at the end of a pipe passes when it should fail: grep
# exits at the first match, printf takes SIGPIPE, pipefail makes the pipeline
# 141, and `!` turns that into success. Assert with assert_not_contains.
negated_piped_greps() { # file...  -> "file:line:text" for each offender
  # A `!` (leading, or after `if`, `&&`, `||`, `[`) before a pipe that ends in
  # `grep` with -q (also inside -qF style flag groups), --quiet or --silent.
  grep -HnE '(^|[[:space:];&|(])![[:space:]][^|]*\|([^|]*\|)*[[:space:]]*grep[[:space:]][^|]*(-[A-Za-z]*q|--quiet|--silent)' "$@" || true
}

test_assert_not_contains_passes_when_the_needle_is_absent() {
  (assert_not_contains "alpha beta" "gamma") || fail "failed though the needle is absent"
}

test_assert_not_contains_fails_when_the_needle_is_present() {
  local status=0
  (assert_not_contains "alpha beta" "beta" "custom message") >/dev/null 2>&1 || status=$?
  assert_eq 1 "$status" "exit status when the needle is present"
}

test_the_negated_grep_detector_flags_a_negated_piped_grep() {
  # Fixtures are built with $not and $p so no file trips its own guard, nor
  # pipe-grep-q.test.sh's.
  local not='!' p='|'
  printf '%s\n' "  $not printf x $p grep -qF -- x || fail y" >"$TEST_TMPDIR/bad.sh"
  assert_contains "$(negated_piped_greps "$TEST_TMPDIR/bad.sh")" "bad.sh:1:"
  printf '%s\n' "  if $not a $p b $p grep --quiet x; then :; fi" >"$TEST_TMPDIR/bad2.sh"
  assert_contains "$(negated_piped_greps "$TEST_TMPDIR/bad2.sh")" "bad2.sh:1:"
  printf '%s\n' "  printf \"%s\" \"\$out\" $p grep -q x || fail y" >"$TEST_TMPDIR/ok.sh"
  assert_eq "" "$(negated_piped_greps "$TEST_TMPDIR/ok.sh")" "non-negated pipe"
}

test_no_test_file_negates_a_piped_grep_q() {
  local hits=
  hits=$(negated_piped_greps "$TESTS_DIR"/*.test.sh)
  [ -z "$hits" ] || fail "negated piped grep -q (use assert_not_contains): $hits"
}

# --- fake-claude's stray (#145) ---

test_no_fake_claude_stray_outlives_a_test_that_leaves_one() {
  local out= status=0 folder=
  export STRAY_RECORD="$TEST_TMPDIR.stray"
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/stray-sleep" 2>&1) || status=$?
  assert_eq 0 "$status" "the stray was started under the test's folder: $out"
  folder=$(cat "$STRAY_RECORD")
  rm -f "$STRAY_RECORD"
  [ -n "$folder" ] || fail "the inner test never recorded its folder"
  local i=0
  for i in 1 2 3 4 5 6 7 8 9 10; do   # a killed process may take a moment to go
    pgrep -f "fake-claude-stray:$folder" >/dev/null || return 0
    sleep 0.3
  done
  fail "a fake-claude-stray outlived its test"
}

# --- per-test durations (#169) ---

test_tests_times_prints_each_tests_seconds_after_the_summary_slowest_first() {
  local out= times=
  out=$(TESTS_TIMES=1 "$TESTS_DIR/run.sh" "$FIXTURES/slow-first" 2>&1) || true
  assert_contains "$out" "2 passed, 1 failed"
  times=$(printf '%s\n' "$out" | sed -n '/^2 passed, 1 failed$/,$p' | sed 1d)
  assert_eq "Seconds per test, slowest first:" "$(sed -n 1p <<<"$times")"
  sed -n 2p <<<"$times" | grep -Eq '^ *[0-9]+(\.[0-9]+)? +sample: test_a_slow$' \
    || fail "the 1s test is not listed first: $times"
  assert_contains "$times" "sample: test_b_fast"
  assert_contains "$times" "sample: test_c_fails_fast"
  assert_eq 4 "$(printf '%s\n' "$times" | grep -c .)" "one line per test: $times"
}

test_tests_times_lists_the_same_durations_under_parallel_jobs() {
  local out=
  out=$(TESTS_TIMES=1 "$TESTS_DIR/run.sh" -j 3 "$FIXTURES/slow-first" 2>&1) || true
  grep -A1 '^Seconds per test' <<<"$out" | sed -n 2p | grep -q 'sample: test_a_slow$' \
    || fail "the 1s test is not listed first under -j 3: $out"
}

test_without_tests_times_no_durations_are_printed_and_tests_never_see_it() {
  local out= status=0
  out=$("$TESTS_DIR/run.sh" "$FIXTURES/passing" 2>&1) || status=$?
  assert_not_contains "$out" "Seconds per test"
  mkdir "$TEST_TMPDIR/probe"
  printf 'test_p() { [ -z "${TESTS_TIMES:-}" ] || fail "TESTS_TIMES reached the test"; }\n' \
    >"$TEST_TMPDIR/probe/p.test.sh"
  out=$(TESTS_TIMES=1 "$TESTS_DIR/run.sh" "$TEST_TMPDIR/probe" 2>&1) || status=$?
  assert_eq 0 "$status" "$out"
}

test_tests_times_files_prints_each_files_seconds_slowest_first() {
  local out= times=
  out=$(TESTS_TIMES=files "$TESTS_DIR/run.sh" "$FIXTURES/slow-first" 2>&1) || true
  times=$(printf '%s\n' "$out" | sed -n '/^2 passed, 1 failed$/,$p' | sed 1d)
  assert_eq "Seconds per test file, slowest first:" "$(sed -n 1p <<<"$times")"
  sed -n 2p <<<"$times" | grep -Eq '^ *[0-9]+(\.[0-9]+)? +sample$' \
    || fail "the file is not listed once, as its name: $times"
  assert_eq 2 "$(printf '%s\n' "$times" | grep -c .)" "one line per file: $times"
}

test_tests_times_files_sums_a_files_tests_and_orders_files_slowest_first() {
  mkdir "$TEST_TMPDIR/two"
  printf 'test_a() { :; }\ntest_b() { :; }\n' >"$TEST_TMPDIR/two/a.test.sh"
  printf 'test_c() { :; }\n' >"$TEST_TMPDIR/two/b.test.sh"
  # Injected seconds: each of a's tests (0.30) is faster than b's one (0.40),
  # but a's sum (0.60) is not, so a lists first only if the seconds are added up.
  printf 'a: test_a 0.30\na: test_b 0.30\nb: test_c 0.40\n' >"$TEST_TMPDIR/secs"
  local out=
  out=$(TESTS_FAKE_SECS="$TEST_TMPDIR/secs" TESTS_TIMES=files "$TESTS_DIR/run.sh" -j 2 "$TEST_TMPDIR/two" 2>&1)
  grep -A2 '^Seconds per test file' <<<"$out" | sed -n 2p | grep -Eq '^ *0\.60 a$' \
    || fail "the two-test file is not listed first, as 0.60: $out"
  grep -A2 '^Seconds per test file' <<<"$out" | sed -n 3p | grep -Eq '^ *0\.40 b$' \
    || fail "the one-test file is not listed second, as 0.40: $out"
}

test_tests_fake_secs_is_unset_inside_a_test() {
  mkdir "$TEST_TMPDIR/probe2"
  printf 'test_p() { [ -z "${TESTS_FAKE_SECS:-}" ] || fail "TESTS_FAKE_SECS reached the test"; }\n' \
    >"$TEST_TMPDIR/probe2/p.test.sh"
  : >"$TEST_TMPDIR/empty"
  TESTS_FAKE_SECS="$TEST_TMPDIR/empty" "$TESTS_DIR/run.sh" "$TEST_TMPDIR/probe2" >/dev/null 2>&1 \
    || fail "TESTS_FAKE_SECS reached the test"
}

# --- --rerun-failed and the quarantine (#198) ---

test_rerun_failed_reports_a_test_that_passes_on_its_rerun_as_flaky() {
  local out= status=0
  mkdir "$TEST_TMPDIR/once"
  printf 'test_once() {\n  [ -e "$FLAKY_STATE" ] || { : >"$FLAKY_STATE"; fail "first run fails"; }\n}\n' \
    >"$TEST_TMPDIR/once/sample.test.sh"
  out=$(FLAKY_STATE="$TEST_TMPDIR.flaky" "$TESTS_DIR/run.sh" --rerun-failed "$TEST_TMPDIR/once" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 0 "$status" "exit status: $out"
  assert_contains "$out" "FLAKY sample: test_once"
  assert_not_contains "$out" "FAIL "
  assert_contains "$out" "0 passed, 0 failed, 1 flaky"
}

test_rerun_failed_still_fails_a_test_that_fails_twice() {
  local out= status=0
  out=$(FLAKY_STATE="$TEST_TMPDIR.flaky" "$TESTS_DIR/run.sh" --rerun-failed "$FIXTURES/flaky" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 1 "$status" "exit status: $out"
  assert_contains "$out" "ok   sample: test_a_passes"
  assert_contains "$out" "FLAKY sample: test_b_fails_once"
  assert_contains "$out" "FAIL sample: test_c_always_fails"
  assert_contains "$out" "fails every time"
  assert_not_contains "$out" "FAIL sample: test_b_fails_once"
  assert_contains "$out" "1 passed, 1 failed, 1 flaky"
}

test_rerun_failed_works_with_j_and_shard() {
  local out= status=0
  out=$(FLAKY_STATE="$TEST_TMPDIR.flaky" "$TESTS_DIR/run.sh" -j 3 --rerun-failed "$FIXTURES/flaky" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 1 "$status" "-j 3 exit status: $out"
  assert_contains "$out" "FLAKY sample: test_b_fails_once"
  assert_contains "$out" "1 passed, 1 failed, 1 flaky"
  # Shard 2/3 holds only test_b_fails_once.
  status=0
  out=$(FLAKY_STATE="$TEST_TMPDIR.flaky" "$TESTS_DIR/run.sh" -j 2 --shard 2/3 --rerun-failed "$FIXTURES/flaky" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 0 "$status" "--shard 2/3 exit status: $out"
  assert_eq "FLAKY sample: test_b_fails_once" "$(printf '%s\n' "$out" | grep -E '^(ok|FAIL|FLAKY) ')"
}

# quarantine_suite: a copy of the failing fixture with the quarantine.txt given on stdin.
quarantine_suite() {
  mkdir "$TEST_TMPDIR/q"
  cp "$FIXTURES/failing/sample.test.sh" "$TEST_TMPDIR/q/"
  cat >"$TEST_TMPDIR/q/quarantine.txt"
}

test_a_quarantined_test_runs_is_listed_and_cannot_fail_the_suite() {
  local out= status=0
  quarantine_suite <<'Q'
# Known flaky tests.

sample: test_stops_at_first_failed_command #190 dies on a slow runner
sample.test.sh: test_fails_an_assertion #191 the assertion is racy
sample: test_passes #192 sometimes
Q
  out=$("$TESTS_DIR/run.sh" "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 0 "$status" "exit status: $out"
  assert_contains "$out" "QUARANTINED sample: test_stops_at_first_failed_command #190: failed"
  assert_contains "$out" "QUARANTINED sample: test_fails_an_assertion #191: failed"
  assert_contains "$out" "the fixture's assertion: expected [expected], got [actual]"
  assert_contains "$out" "QUARANTINED sample: test_passes #192: passed"
  assert_not_contains "$out" "FAIL "
  assert_contains "$out" "0 passed, 0 failed, 3 quarantined"
}

# #791: the line wave.sh writes when a flaky merge gate quarantines a test.
test_a_line_a_flaky_gate_wrote_keeps_its_failing_test_from_failing_the_suite_and_reports_it() {
  local out= status=0
  quarantine_suite <<'Q'
sample: test_fails_an_assertion #191 flaky in run p1-1210, ticket #7, CI https://github.com/o/r/actions/runs/9
sample: test_stops_at_first_failed_command #192 flaky in run p1-1210, ticket #7, CI https://github.com/o/r/actions/runs/9
Q
  out=$("$TESTS_DIR/run.sh" "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 0 "$status" "exit status: $out"
  assert_contains "$out" "QUARANTINED sample: test_fails_an_assertion #191: failed"
  assert_contains "$out" "the fixture's assertion: expected [expected], got [actual]"
  assert_not_contains "$out" "FAIL "
}

test_a_quarantined_test_is_not_rerun_and_others_still_fail() {
  local out= status=0
  quarantine_suite <<'Q'
sample: test_fails_an_assertion #191 racy
Q
  out=$("$TESTS_DIR/run.sh" -j 2 --rerun-failed "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 1 "$status" "exit status: $out"
  assert_contains "$out" "QUARANTINED sample: test_fails_an_assertion #191: failed"
  assert_contains "$out" "FAIL sample: test_stops_at_first_failed_command"
  assert_contains "$out" "1 passed, 1 failed, 0 flaky, 1 quarantined"
}

test_a_quarantine_entry_that_names_no_test_fails_the_suite() {
  local out= status=0
  quarantine_suite <<'Q'
sample: test_no_such_test #190 gone
sample: test_passes without an issue
Q
  out=$("$TESTS_DIR/run.sh" "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 1 "$status" "exit status: $out"
  assert_contains "$out" "FAIL quarantine.txt: line 1 names no test: sample: test_no_such_test #190 gone"
  assert_contains "$out" "FAIL quarantine.txt: line 2 is not '<file>: <test> #<issue> <why>': sample: test_passes without an issue"
}

test_a_quarantine_entry_for_another_shards_test_is_valid() {
  local out= status=0
  quarantine_suite <<'Q'
sample: test_stops_at_first_failed_command #190 slow runner
Q
  # Full order: test_fails_an_assertion, test_passes, test_stops_at_first_failed_command.
  out=$("$TESTS_DIR/run.sh" --shard 2/3 "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 0 "$status" "--shard 2/3: $out"
  assert_eq "ok   sample: test_passes

1 passed, 0 failed" "$out"
  status=0
  out=$("$TESTS_DIR/run.sh" -j 2 --shard 3/3 "$TEST_TMPDIR/q" 2>&1) || status=$?
  assert_eq 0 "$status" "--shard 3/3: $out"
  assert_contains "$out" "QUARANTINED sample: test_stops_at_first_failed_command #190: failed"
}

test_flaky_and_quarantined_tests_go_to_the_github_step_summary() {
  local out= status=0 summary="$TEST_TMPDIR.summary"
  quarantine_suite <<'Q'
sample: test_fails_an_assertion #191 racy
Q
  printf 'test_once() {\n  [ -e "$FLAKY_STATE" ] || { : >"$FLAKY_STATE"; fail "first run fails"; }\n}\n' \
    >"$TEST_TMPDIR/q/other.test.sh"
  rm -f "$TEST_TMPDIR/q/sample.test.sh"
  sed '/test_stops_at_first_failed_command/,/^}/d' "$FIXTURES/failing/sample.test.sh" >"$TEST_TMPDIR/q/sample.test.sh"
  : >"$summary"
  out=$(GITHUB_STEP_SUMMARY="$summary" FLAKY_STATE="$TEST_TMPDIR.flaky" \
    "$TESTS_DIR/run.sh" --rerun-failed "$TEST_TMPDIR/q" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 0 "$status" "exit status: $out"
  out=$(cat "$summary"); rm -f "$summary"
  assert_contains "$out" "Flaky tests"
  assert_contains "$out" "other: test_once"
  assert_contains "$out" "Quarantined tests"
  assert_contains "$out" "sample: test_fails_an_assertion (#191): failed"
}

test_tests_never_see_github_step_summary() {
  local out= status=0
  mkdir "$TEST_TMPDIR/probe"
  printf 'test_p() { [ -z "${GITHUB_STEP_SUMMARY:-}" ] || fail "GITHUB_STEP_SUMMARY reached the test"; }\n' \
    >"$TEST_TMPDIR/probe/p.test.sh"
  out=$(GITHUB_STEP_SUMMARY="$TEST_TMPDIR.summary" "$TESTS_DIR/run.sh" "$TEST_TMPDIR/probe" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.summary"
  assert_eq 0 "$status" "$out"
}

# fake_tracker n state...: the fake gh on PATH, with issue n in each given state, in turn.
fake_tracker() {
  export FAKE_GH_DIR="$TEST_TMPDIR.tracker"
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  export PATH
  while [ $# -ge 2 ]; do
    printf '{"number": %s, "title": "t", "body": "", "state": "%s", "labels": []}\n' "$1" "$2" \
      >"$FAKE_GH_DIR/issue-$1.json"
    shift 2
  done
}

test_check_quarantine_passes_while_every_issue_is_open() {
  local out= status=0
  fake_tracker 190 open 191 open
  quarantine_suite <<'Q'
sample: test_passes #190 x
sample: test_fails_an_assertion #191 y
Q
  out=$("$TESTS_DIR/run.sh" --check-quarantine "$TEST_TMPDIR/q" 2>&1) || status=$?
  rm -rf "$FAKE_GH_DIR"
  assert_eq 0 "$status" "$out"
  assert_not_contains "$out" "sample: test_passes"   # it checks, it doesn't run tests
}

test_check_quarantine_fails_on_a_closed_issue() {
  local out= status=0
  fake_tracker 190 open 191 closed
  quarantine_suite <<'Q'
sample: test_passes #190 x
sample: test_fails_an_assertion #191 y
Q
  out=$("$TESTS_DIR/run.sh" --check-quarantine "$TEST_TMPDIR/q" 2>&1) || status=$?
  rm -rf "$FAKE_GH_DIR"
  assert_eq 1 "$status" "$out"
  assert_contains "$out" "sample: test_fails_an_assertion #191: the issue is closed"
  assert_not_contains "$out" "#190: the issue is closed"
}

test_check_quarantine_fails_when_an_issue_cannot_be_read() {
  local out= status=0
  fake_tracker 190 open
  quarantine_suite <<'Q'
sample: test_passes #404 x
Q
  out=$("$TESTS_DIR/run.sh" --check-quarantine "$TEST_TMPDIR/q" 2>&1) || status=$?
  rm -rf "$FAKE_GH_DIR"
  assert_eq 1 "$status" "$out"
  assert_contains "$out" "#404: could not read the issue"
}

test_check_quarantine_without_a_quarantine_file_passes() {
  assert_status 0 "$TESTS_DIR/run.sh" --check-quarantine "$FIXTURES/passing"
}

test_a_rerun_test_that_reads_stdin_cannot_swallow_the_other_reruns() {
  local out= status=0
  mkdir "$TEST_TMPDIR/stdin"
  cat >"$TEST_TMPDIR/stdin/sample.test.sh" <<'T'
test_a_reads_stdin_fails_once() {
  cat >/dev/null
  [ -e "$FLAKY_STATE" ] || { : >"$FLAKY_STATE"; fail "first run fails"; }
}
test_b_always_fails() { fail "fails every time"; }
T
  out=$(FLAKY_STATE="$TEST_TMPDIR.flaky" "$TESTS_DIR/run.sh" --rerun-failed "$TEST_TMPDIR/stdin" 2>&1) || status=$?
  rm -f "$TEST_TMPDIR.flaky"
  assert_eq 1 "$status" "exit status: $out"
  assert_contains "$out" "FLAKY sample: test_a_reads_stdin_fails_once"
  assert_contains "$out" "FAIL sample: test_b_always_fails"
  assert_contains "$out" "0 passed, 1 failed, 1 flaky"
}

# kill_workers (helpers/run-state.sh) ends the worker stand-ins a test started,
# and only those. A recorded pid whose process has ended may by now be another
# process's: under a loaded suite pids wrap within minutes, and a kill by number
# then ends some other suite's process, such as a concurrent verify.sh start
# (#798). Here a decoy holds a recorded pid, as a reused pid would.
test_kill_workers_ends_its_workers_and_spares_a_process_that_reused_a_recorded_pid() {
  . "$TESTS_DIR/helpers/run-state.sh"
  local w= decoy=
  w=$(start_worker)
  sleep 346 >/dev/null 2>&1 &
  decoy=$!
  printf '%s\n' "$decoy" >>"$TEST_TMPDIR/.workers"
  kill_workers
  local i=0
  while kill -0 "$w" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  local worker_lived=no decoy_lived=no
  kill -0 "$w" 2>/dev/null && worker_lived=yes
  kill -0 "$decoy" 2>/dev/null && decoy_lived=yes
  # Killed before any assertion, so a failing run leaves no decoy behind: the
  # EXIT kill_workers skips it, as it isn't a stand-in.
  kill -KILL "$decoy" 2>/dev/null || true
  assert_eq no "$worker_lived" "the worker outlived kill_workers"
  assert_eq yes "$decoy_lived" "kill_workers killed a process it never started"
}
