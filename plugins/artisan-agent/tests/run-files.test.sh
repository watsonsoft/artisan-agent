# tests/run.sh --files: runs exactly the test files it is given (#848)

RUN="$TESTS_DIR/run.sh"

# suite: a folder with a passing a, a failing b and a passing c, one test each.
suite() {
  mkdir -p suite
  printf 'test_a() { :; }\n' >suite/a.test.sh
  printf 'test_b() { false; }\n' >suite/b.test.sh
  printf 'test_c() { :; }\n' >suite/c.test.sh
}

test_files_runs_only_the_given_files() {
  suite
  local out=; out=$("$RUN" --files suite/a.test.sh suite/c.test.sh 2>&1)
  assert_contains "$out" "ok   a: test_a"
  assert_contains "$out" "ok   c: test_c"
  assert_contains "$out" "2 passed, 0 failed"
  case "$out" in *b:*) fail "b was not given but ran" ;; esac
}

test_files_a_failing_file_in_the_selection_fails_the_run() {
  suite
  local rc=0 out=
  out=$("$RUN" --files suite/a.test.sh suite/b.test.sh 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "expected exit 1, got $rc"
  assert_contains "$out" "FAIL b: test_b"
}


test_files_refuses_a_missing_file_and_an_empty_list() {
  suite
  local rc=0 out=
  out=$("$RUN" --files suite/a.test.sh suite/nope.test.sh 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "a missing file should exit 2, got $rc"
  assert_contains "$out" "no such test file: suite/nope.test.sh"
  rc=0; out=$("$RUN" --files 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "an empty list should exit 2, got $rc"
  assert_contains "$out" "--files needs at least one test file"
}

test_files_a_file_the_selection_names_twice_runs_once() {
  suite
  local out=; out=$("$RUN" --files suite/a.test.sh suite/a.test.sh 2>&1)
  assert_contains "$out" "1 passed, 0 failed"
}
