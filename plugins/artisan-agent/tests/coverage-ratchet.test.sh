#!/usr/bin/env bash
# templates/ci/coverage-ratchet.sh (#551): the check a project copies to hold
# its coverage at a floor.

RATCHET="$PLUGIN_ROOT/templates/ci/coverage-ratchet.sh"

# A project with a stand-in for a tool with no threshold flag (kcov's shape):
# it only writes a report, one covered line per function a test calls.
toy_project() {
  printf 'add\nsub\nmul\n' >functions
  mkdir tests
  echo add >tests/add; echo sub >tests/sub; echo mul >tests/mul
  cat >coverage-tool <<'TOOL'
total=$(grep -c . functions)
covered=$(cat tests/* | sort -u | grep -c -x -F -f functions)
percent=$(awk -v c="$covered" -v t="$total" 'BEGIN { printf "%.2f", 100 * c / t }')
printf '{"files": [{"file": "x", "percent_covered": "1.00"}], "percent_covered": "%s"}\n' "$percent" >coverage.json
TOOL
}

test_deleting_a_test_drops_coverage_below_the_floor_and_fails() {
  local out=
  toy_project
  bash coverage-tool
  "$RATCHET" init --report coverage.json >/dev/null
  assert_eq 100 "$("$RATCHET" floor)"
  assert_status 0 "$RATCHET" check --report coverage.json
  rm tests/mul
  bash coverage-tool
  assert_status 1 "$RATCHET" check --report coverage.json
  out=$("$RATCHET" check --report coverage.json 2>&1) || true
  assert_contains "$out" "66.67% is below the floor of 100%"
}

test_an_existing_repo_starts_at_its_measured_coverage_rounded_down() {
  "$RATCHET" init --percent 83.97 >/dev/null
  assert_eq 83 "$("$RATCHET" floor)"
  assert_status 0 "$RATCHET" check --percent 83
  assert_status 1 "$RATCHET" check --percent 82.99
}

test_init_never_moves_a_floor_that_is_already_set() {
  "$RATCHET" init --percent 80 >/dev/null
  assert_status 1 "$RATCHET" init --percent 90
  assert_status 1 "$RATCHET" init --percent 10
  assert_status 0 "$RATCHET" check --percent 99
  assert_eq 80 "$("$RATCHET" floor)" "a pass above the floor raises nothing"
}

test_a_unity_summary_report_is_read() {
  printf '<CoverageReport>\n  <Summary>\n    <Linecoverage>71.4</Linecoverage>\n    <Branchcoverage>10</Branchcoverage>\n  </Summary>\n</CoverageReport>\n' >Summary.xml
  "$RATCHET" --floor-file my-floor init --percent 72 >/dev/null
  assert_status 1 "$RATCHET" --floor-file my-floor check --report Summary.xml
  echo 71 >my-floor
  assert_status 0 "$RATCHET" --floor-file my-floor check --report Summary.xml
}

# Nothing to compare is never a pass.
test_a_missing_floor_or_unreadable_coverage_fails() {
  assert_status 2 "$RATCHET" check --percent 100
  "$RATCHET" init --percent 50 >/dev/null
  assert_status 2 "$RATCHET" check --report nowhere.json
  echo '{}' >empty.json
  assert_status 2 "$RATCHET" check --report empty.json
  assert_status 2 "$RATCHET" check --percent ""
  assert_status 2 "$RATCHET" check --percent 1O0
  echo high >.artisan-agent/coverage-floor
  assert_status 2 "$RATCHET" check --percent 100
}

test_a_summary_that_writes_the_percent_sign_is_read() {
  echo '<Linecoverage>71.4%</Linecoverage>' >Summary.xml
  "$RATCHET" init --percent 71 >/dev/null
  assert_status 0 "$RATCHET" check --report Summary.xml
}
