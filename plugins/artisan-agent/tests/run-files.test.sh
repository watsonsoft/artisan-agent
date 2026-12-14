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

# A selection split across a matrix (#994): --shard divides the files' tests,
# and a selection smaller than the matrix leaves a shard with nothing to do.
test_shards_of_a_selection_run_each_test_once_and_an_empty_share_is_green() {
  mkdir suite
  printf 'test_one() { echo ran-one >>"%s/log"; }\n' "$PWD" >suite/a.test.sh
  printf 'test_two() { echo ran-two >>"%s/log"; }\n' "$PWD" >suite/c.test.sh
  local i= out= rc=
  for i in 1 2 3; do
    rc=0; out=$("$RUN" --shard "$i/3" --files suite/a.test.sh suite/c.test.sh 2>&1) || rc=$?
    assert_eq 0 "$rc" "shard $i/3 of a two-test selection: $out"
  done
  assert_contains "$out" "0 passed, 0 failed" "the empty shard says it ran nothing"
  assert_eq "ran-one ran-two" "$(sort log | tr '\n' ' ' | sed 's/ $//')" "each test ran exactly once"
}
