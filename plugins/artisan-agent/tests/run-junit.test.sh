# tests/run.sh writes the suite's per-test results as JUnit XML (#849), where a
# project's test_results can name them: shadow mode and setup read file, outcome and time.

RUN="$TESTS_DIR/run.sh"

suite() {
  mkdir -p suite
  printf 'test_a() { :; }\n' >suite/a.test.sh
  printf 'test_b() { false; }\n' >suite/b.test.sh
}

test_junit_env_path_gets_one_testcase_per_test_with_file_outcome_and_time() {
  suite
  TESTS_JUNIT="$PWD/out/junit.xml" "$RUN" suite >/dev/null 2>&1 || true
  [ -f out/junit.xml ] || fail "no JUnit file written"
  local xml=; xml=$(cat out/junit.xml)
  assert_contains "$xml" 'name="test_a"'
  assert_contains "$xml" 'file="'
  assert_contains "$xml" 'a.test.sh"'
  assert_contains "$xml" '<failure'
  python3 -I -c 'import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])' out/junit.xml || fail "not well-formed XML"
  [ "$(grep -c '<failure' out/junit.xml)" -eq 1 ] || fail "only test_b failed"
  case "$xml" in *time=*) ;; *) fail "no time" ;; esac
}

test_junit_a_test_that_passes_its_rerun_is_passed() {
  mkdir -p suite
  printf 'test_flaky() { [ -e "$TESTS_FLAG" ] || { : > "$TESTS_FLAG"; false; }; }\n' >suite/f.test.sh
  TESTS_FLAG="$PWD/flag" TESTS_JUNIT="$PWD/j.xml" "$RUN" --rerun-failed suite >/dev/null 2>&1 || fail "flaky test should pass on rerun"
  ! grep -q '<failure' j.xml || fail "a test that passed its rerun was written as failed"
}

test_junit_the_suite_folder_writes_by_default_and_a_fixture_folder_writes_nothing() {
  suite
  "$RUN" suite >/dev/null 2>&1 || true
  [ -z "$(find . -name '*.xml' | head -n 1)" ] || fail "a fixture suite wrote results without TESTS_JUNIT"
  grep -q 'TESTS_JUNIT' "$RUN" || fail "run.sh does not document TESTS_JUNIT"
  grep -q 'results/junit.xml' "$RUN" || fail "default path is not documented"
}

test_junit_escapes_xml_characters_in_a_file_name() {
  mkdir -p suite
  printf 'test_a() { :; }\n' >'suite/a<b&c.test.sh'
  TESTS_JUNIT="$PWD/j.xml" "$RUN" suite >/dev/null 2>&1 || true
  python3 -I -c 'import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])' j.xml || fail "not well-formed XML"
  assert_contains "$(cat j.xml)" 'a&lt;b&amp;c.test'
}
