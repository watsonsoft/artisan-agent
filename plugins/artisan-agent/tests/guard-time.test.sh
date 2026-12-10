# The guard tests run before every hand-in, so they stay quick. This holds the
# limit for the whole list (tests/guard.txt) run with run.sh --guard -j 4: the
# CPU time it uses, user plus system, across run.sh and every process it runs,
# GUARD_LIMIT_SECONDS at most. It measures CPU time, not wall-clock, because a
# loaded runner stretches wall-clock (#724) while the work stays the same; a
# guard test that waits without working (a sleep) is not counted. Over the
# limit, speed up the slow guard test or move it to an "exclude" line with its
# reason. It is not a guard test itself, because it runs the list.

GUARD_LIMIT_SECONDS=600

# cpu_seconds_of cmd...: runs cmd in a subshell and prints the whole seconds of
# CPU time (user plus system) it and its waited-for children used, from bash's
# `times` (portable to bash 3.2). Fails when cmd fails, printing its output.
cpu_seconds_of() {
  local times_out=
  times_out=$( ( "$@" >"$TEST_TMPDIR/.guard-out" 2>&1 || exit 1; times ) ) || return 1
  # The second line of `times` is the children's "XmY.YYYs XmY.YYYs".
  printf '%s\n' "$times_out" | sed -n 2p | awk '{
    s = 0
    for (i = 1; i <= 2; i++) { split($i, p, "m"); sub("s", "", p[2]); s += p[1] * 60 + p[2] }
    printf "%d\n", s
  }'
}

# guard_within limit dir: run.sh --guard -j 4 on dir; fails and says how much
# CPU time it used when it used more than the limit, or a guard test failed.
guard_within() {
  local limit=$1 dir=$2 secs=
  secs=$(cpu_seconds_of "$TESTS_DIR/run.sh" --guard -j 4 "$dir") \
    || fail "the guard tests failed: $(cat "$TEST_TMPDIR/.guard-out")"
  [ "$secs" -le "$limit" ] || fail "the guard tests used ${secs}s of CPU time, over the ${limit}s limit"
}

test_the_guard_tests_run_within_the_limit() {
  guard_within "$GUARD_LIMIT_SECONDS" "$TESTS_DIR"
}

test_a_guard_run_over_the_limit_fails() {
  mkdir slow
  printf 'guard a\n' > slow/guard.txt
  # Works, not waits: 3s of busy loop is 3s of CPU time on any machine.
  printf 'test_a() { local end=$((SECONDS + 3)); while [ "$SECONDS" -lt "$end" ]; do :; done; }\n' > slow/a.test.sh
  local rc=0 out=
  out=$( (guard_within 1 slow) 2>&1 ) || rc=$?
  [ "$rc" -ne 0 ] || fail "a guard test busy for 3s passed a 1s limit"
  assert_contains "$out" "over the 1s limit"
}

test_a_guard_test_that_waits_without_working_passes_the_limit() {
  mkdir waits
  printf 'guard a\n' > waits/guard.txt
  printf 'test_a() { sleep 3; }\n' > waits/a.test.sh
  guard_within 1 waits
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
