# selection.sh shadow (#846, ADR 0008): in shadow mode a stage runs the full
# suite and compares the selection it would have run with the suite's
# per-test results, read from test_results (JUnit XML). A failed test outside
# the selection is a shadow miss; without results the record says "not
# measured". Driven through its command line over a seeded repo.

SEL="$PLUGIN_ROOT/scripts/selection.sh"

# seed_repo: two scripts and their tests, committed as base, then a change to
# src/export.sh committed on top, so the floor of main~1...HEAD is the export test.
seed_repo() {
  mkdir -p repo/src repo/tests repo/.artisan-agent
  cd repo || exit 1
  git init -q -b main
  git config user.email t@example.com
  git config user.name t
  printf 'echo export\n' >src/export.sh
  printf 'echo billing\n' >src/billing.sh
  printf '# export.sh\n. src/export.sh\n' >tests/export.test.sh
  printf '# billing.sh\nbash src/billing.sh\n' >tests/billing.test.sh
  printf '# slow\ntrue\n' >tests/slow.test.sh
  printf 'test_selection: shadow\nselected_tests_command: true {tests}\ntest_results: results/*.xml\n' >.artisan-agent/config.yml
  git add -A
  git commit -qm base
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
}

# junit: writes results/junit.xml with one export test passing, one billing
# test failing (outside the selection), and a skipped one.
junit() {
  mkdir -p results
  cat >results/junit.xml <<'XML'
<?xml version="1.0"?>
<testsuites>
  <testsuite name="export" file="tests/export.test.sh">
    <testcase name="exports" time="1.5"/>
  </testsuite>
  <testsuite name="rest">
    <testcase name="charges" file="tests/billing.test.sh" time="0.25"><failure message="boom"/></testcase>
    <testcase name="errors" file="tests/slow.test.sh" time="2.5"><error message="bad"/></testcase>
    <testcase name="later" file="tests/export.test.sh" time="0.1"><skipped/></testcase>
  </testsuite>
</testsuites>
XML
}

shadow() { "$SEL" shadow --base main~1 --ticket 9 --out "$TEST_TMPDIR/shadow.json" "$@" >/dev/null 2>"$TEST_TMPDIR/shadow.err"; }

test_a_failed_test_outside_the_selection_is_a_shadow_miss_with_its_test_and_ticket() {
  seed_repo
  junit
  shadow || fail "shadow failed: $(cat "$TEST_TMPDIR/shadow.err")"
  assert_eq 'shadow|true|tests/export.test.sh' \
    "$(jq -r '[.mode, .measured, (.selection | join(" "))] | map(tostring) | join("|")' "$TEST_TMPDIR/shadow.json")"
  assert_eq '[{"test":"tests/billing.test.sh","ticket":"9"},{"test":"tests/slow.test.sh","ticket":"9"}]' \
    "$(jq -c .misses "$TEST_TMPDIR/shadow.json")"
}

test_a_failed_test_inside_the_selection_is_no_miss() {
  seed_repo
  junit
  sed -i.bak 's|<testcase name="exports" time="1.5"/>|<testcase name="exports" time="1.5"><failure/></testcase>|' results/junit.xml; rm results/junit.xml.bak
  shadow || fail "shadow failed"
  assert_eq '["tests/billing.test.sh","tests/slow.test.sh"]' "$(jq -c '[.misses[].test]' "$TEST_TMPDIR/shadow.json")"
  assert_eq '["tests/billing.test.sh","tests/export.test.sh","tests/slow.test.sh"]' "$(jq -c .failed "$TEST_TMPDIR/shadow.json")" "the selection's own failure is still a failure"
}

test_junit_gives_each_tests_file_outcome_and_time() {
  seed_repo
  junit
  shadow || fail "shadow failed"
  assert_eq 'tests/export.test.sh|exports|passed|1.5
tests/billing.test.sh|charges|failed|0.25
tests/slow.test.sh|errors|failed|2.5
tests/export.test.sh|later|skipped|0.1' \
    "$(jq -r '.results[] | [.file, .name, .outcome, .time] | map(tostring) | join("|")' "$TEST_TMPDIR/shadow.json")"
}

test_without_results_the_record_says_not_measured_in_place_of_a_comparison() {
  seed_repo
  shadow || fail "shadow failed"
  assert_eq 'false|[]|tests/export.test.sh' \
    "$(jq -r '[.measured, (.misses | tostring), (.selection | join(" "))] | join("|")' "$TEST_TMPDIR/shadow.json")"
  assert_contains "$(jq -r .why "$TEST_TMPDIR/shadow.json")" "not measured: no test results found"
  # No test_results recorded at all.
  printf 'test_selection: shadow\nselected_tests_command: true {tests}\n' >.artisan-agent/config.yml
  git commit -qam "no test_results"
  shadow || fail "shadow failed"
  assert_contains "$(jq -r .why "$TEST_TMPDIR/shadow.json")" "not measured: no test_results is recorded"
}

test_an_unreadable_results_file_is_not_measured_and_a_failure_with_no_file_is_unattributed() {
  seed_repo
  mkdir -p results
  printf 'not xml' >results/junit.xml
  shadow || fail "shadow failed"
  assert_contains "$(jq -r .why "$TEST_TMPDIR/shadow.json")" "not measured: results/junit.xml is not readable"
  printf '<testsuite><testcase name="x"><failure/></testcase></testsuite>' >results/junit.xml
  shadow || fail "shadow failed"
  assert_eq 'true|[]|1' "$(jq -r '[.measured, (.misses | tostring), (.unattributed | length)] | join("|")' "$TEST_TMPDIR/shadow.json")"
}

test_also_adds_to_the_selection_and_root_says_where_the_results_are() {
  seed_repo
  junit
  mkdir -p elsewhere && mv results elsewhere/results
  shadow --root elsewhere --also tests/billing.test.sh --also tests/slow.test.sh || fail "shadow failed: $(cat "$TEST_TMPDIR/shadow.err")"
  assert_eq '[]' "$(jq -c .misses "$TEST_TMPDIR/shadow.json")" "the extra tests were in the selection"
  assert_eq 'tests/billing.test.sh tests/export.test.sh tests/slow.test.sh' "$(jq -r '.selection | join(" ")' "$TEST_TMPDIR/shadow.json")"
}

test_shadow_records_nothing_when_the_mode_is_not_shadow() {
  seed_repo
  junit
  printf 'test_selection: on\nselected_tests_command: true {tests}\ntest_results: results/*.xml\n' >.artisan-agent/config.yml
  git commit -qam "selection on"
  shadow || fail "shadow failed"
  assert_eq 'on|null' "$(jq -r '[.mode, (.measured | tostring)] | join("|")' "$TEST_TMPDIR/shadow.json")"
}
