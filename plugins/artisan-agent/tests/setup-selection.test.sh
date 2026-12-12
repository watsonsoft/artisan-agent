# Project setup proves the test selection (#848): prove-selection, prove-results and scan

PS="$PLUGIN_ROOT/skills/setup/scripts/project-setup.sh"

# A repo whose "suite" is run.sh: with --files it runs the given test files,
# without it every t_*.sh. A test file passes when it holds no line "BROKEN".
seed_sel() { # [runner body]
  git init -q -b main repo && cd repo
  git config user.email t@e.invalid; git config user.name t
  mkdir -p tests
  cat >run.sh <<'RUN'
#!/bin/bash
# usage: run.sh [--files F...]
files=()
if [ "${1:-}" = --files ]; then shift; files=("$@"); else files=(tests/*.sh); fi
rc=0
for f in "${files[@]}"; do
  if grep -q BROKEN "$f"; then echo "FAIL $f"; rc=1; else echo "ok $f"; fi
done
exit $rc
RUN
  echo ok >tests/a.sh; echo ok >tests/b.sh
  git add -A; git commit -q -m init
}

BRK='echo BROKEN >>"$TEST_FILE"'

test_prove_selection_proves_a_command_that_runs_only_the_selection() {
  seed_sel
  local out=; out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break "$BRK" -- bash run.sh --files {tests})
  assert_contains "$out" "proven	"
}

test_prove_selection_refuses_a_command_that_runs_the_whole_suite() {
  seed_sel
  local rc=0 out=; out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break "$BRK" -- bash run.sh) || rc=$?
  [ "$rc" -eq 6 ] || fail "expected exit 6, got $rc: $out"
  assert_contains "$out" "over-selects"
}

test_prove_selection_reports_a_command_a_broken_test_cannot_fail() {
  seed_sel
  local rc=0 out=; out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break "$BRK" -- true {tests}) || rc=$?
  [ "$rc" -eq 3 ] || [ "$rc" -eq 1 ] || fail "expected 1 or 3, got $rc: $out"
  rc=0; out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break "$BRK" -- bash -c 'exit 0' _ {tests}) || rc=$?
  [ "$rc" -eq 1 ] || fail "expected cannot-fail (1), got $rc: $out"
  assert_contains "$out" "cannot-fail"
}

test_prove_selection_names_the_other_failures() {
  seed_sel
  local rc=0 out=
  out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break 'true' -- bash run.sh --files {tests}) || rc=$?
  [ "$rc" -eq 4 ] || fail "expected no-break (4), got $rc: $out"
  echo BROKEN >tests/a.sh; git commit -qam broken
  rc=0; out=$("$PS" prove-selection --test tests/a.sh --other tests/b.sh --break "$BRK" -- bash run.sh --files {tests}) || rc=$?
  [ "$rc" -eq 3 ] || fail "expected already-failing (3), got $rc: $out"
}

# A suite that writes JUnit results to reports/junit.xml.
seed_results() {
  seed_sel
  cat >suite.sh <<'S'
#!/bin/bash
mkdir -p reports; rc=0; { echo '<testsuites><testsuite name="s">'
for f in tests/*.sh; do
  if grep -q BROKEN "$f"; then echo "<testcase file=\"$f\" name=\"t\"><failure/></testcase>"; rc=1
  else echo "<testcase file=\"$f\" name=\"t\"/>"; fi
done; echo '</testsuite></testsuites>'; } >reports/junit.xml
exit $rc
S
  git add -A; git commit -q -m suite
}

test_prove_results_proves_a_broken_test_shows_as_failed() {
  seed_results
  local out=; out=$("$PS" prove-results --test tests/a.sh --results 'reports/*.xml' --break "$BRK" -- bash suite.sh)
  assert_contains "$out" "proven	"
}

test_prove_results_reports_missing_and_unattributed_results() {
  seed_results
  local rc=0 out=
  out=$("$PS" prove-results --test tests/a.sh --results 'nowhere/*.xml' --break "$BRK" -- bash suite.sh) || rc=$?
  [ "$rc" -eq 7 ] || fail "expected no-results (7), got $rc: $out"
  sed -i.bak 's/file=\\"$f\\" //' suite.sh; rm suite.sh.bak; git commit -qam nofile
  rc=0; out=$("$PS" prove-results --test tests/a.sh --results 'reports/*.xml' --break "$BRK" -- bash suite.sh) || rc=$?
  [ "$rc" -eq 8 ] || fail "expected unattributed (8), got $rc: $out"
}

test_scan_drafts_the_selection_from_the_recorded_suite() {
  seed_sel
  mkdir -p .artisan-agent
  printf '# Standards\n\n## Checks\n\n- `bash plugins/x/tests/run.sh -j 8`: proven to fail on 2026-01-01, breaking: x\n' >CODING_STANDARDS.md
  git add -A; git commit -q -m std
  local out=; out=$("$PS" scan .)
  assert_contains "$out" "selection	selected-tests-command	missing	draft	bash plugins/x/tests/run.sh --files {tests}"
  assert_contains "$out" "selection	test-results	missing"
}

test_scan_reports_the_gate_workflow_without_a_tests_input_and_a_rerun_lists_only_whats_missing() {
  seed_sel
  mkdir -p .github/workflows .artisan-agent
  printf 'on:\n  workflow_dispatch:\njobs: {}\n' >.github/workflows/ci.yml
  printf "ci_gate:\n  workflow: ci.yml\nselected_tests_command: 'bash run.sh --files {tests}'\nareas:\n  billing:\n    paths: [src/billing/]\n    risk: high\n  docs:\n    paths: [docs/]\n" >.artisan-agent/config.yml
  git add -A; git commit -q -m cfg
  local out=; out=$("$PS" scan .)
  assert_contains "$out" "selection	tests-input	ci.yml	missing"
  assert_contains "$out" "selection	selected-tests-command	recorded	bash run.sh --files {tests}"
  assert_contains "$out" "selection	area-risk	billing	recorded	high"
  assert_contains "$out" "selection	area-risk	docs	draft	low"
}

test_prove_selection_keeps_what_prepare_made_and_still_sees_a_break_that_changes_nothing() {
  seed_sel
  local rc=0 out=
  out=$("$PS" prove-selection --prepare 'touch built.o' --test tests/a.sh --other tests/b.sh --break 'true' -- bash run.sh --files {tests}) || rc=$?
  [ "$rc" -eq 4 ] || fail "an untracked file from --prepare hid a no-op break: $rc $out"
  out=$("$PS" prove-selection --prepare 'touch built.o' --test tests/a.sh --other tests/b.sh --break "$BRK" -- bash run.sh --files {tests}) \
    || fail "a break with --prepare should prove: $out"
  assert_contains "$out" "proven	"
}
