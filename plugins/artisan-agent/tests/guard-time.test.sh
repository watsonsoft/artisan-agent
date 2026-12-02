# The guard tests run before every hand-in, so they stay quick. This holds the
# limit for the whole list (tests/guard.txt) run with run.sh --guard -j 4 on a
# worker's machine: GUARD_LIMIT_SECONDS of wall-clock. Over it, speed up the
# slow guard test or move it to an "exclude" line with its reason. It is not a
# guard test itself, because it runs the list.

GUARD_LIMIT_SECONDS=150

# guard_within limit dir: run.sh --guard -j 4 on dir; fails and says
# how long it took when it ran past the limit or a guard test failed.
guard_within() {
  local limit=$1 dir=$2 start= end= out=
  start=$(date +%s)
  out=$("$TESTS_DIR/run.sh" --guard -j 4 "$dir" 2>&1) || fail "the guard tests failed: $out"
  end=$(date +%s)
  [ $((end - start)) -le "$limit" ] || fail "the guard tests took $((end - start))s, over the ${limit}s limit"
}

test_the_guard_tests_run_within_the_limit() {
  guard_within "$GUARD_LIMIT_SECONDS" "$TESTS_DIR"
}

test_a_guard_run_over_the_limit_fails() {
  mkdir slow
  printf 'guard a\n' > slow/guard.txt
  printf 'test_a() { sleep 3; }\n' > slow/a.test.sh
  local rc=0 out=
  out=$( (guard_within 1 slow) 2>&1 ) || rc=$?
  [ "$rc" -ne 0 ] || fail "a 3s guard test passed a 1s limit"
  assert_contains "$out" "over the 1s limit"
}

test_a_guard_run_under_the_limit_passes() {
  mkdir quick
  printf 'guard a\n' > quick/guard.txt
  printf 'test_a() { :; }\n' > quick/a.test.sh
  guard_within 30 quick
}

test_the_limit_is_stated_in_the_coding_standards() {
  assert_contains "$(cat "$PLUGIN_ROOT/../../CODING_STANDARDS.md")" "${GUARD_LIMIT_SECONDS}s" \
    "CODING_STANDARDS.md does not state the guard tests' ${GUARD_LIMIT_SECONDS}s limit"
}
