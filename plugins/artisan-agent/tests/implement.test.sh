# Tests for the worker skill /artisan-agent:implement: its citations, the
# evidence-record shape and checker, and the sample tickets that live.sh runs
# headless. The headless runs themselves spend money and are run by hand.

SKILL="$PLUGIN_ROOT/skills/implement/SKILL.md"
EVIDENCE="$PLUGIN_ROOT/references/evidence-record.md"
CHECK="$TESTS_DIR/implement/check-evidence-record.sh"
LIVE="$TESTS_DIR/implement/live.sh"

frontmatter() { awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { exit } f' "$1"; }

example_record() { # the JSON block under "## Example" in evidence-record.md
  awk '/^## Example/ { f = 1; next } f && /^```json/ { g = 1; next } g && /^```/ { exit } g' "$EVIDENCE"
}

test_the_skill_is_claude_callable() {
  local fm=
  fm=$(frontmatter "$SKILL")
  assert_contains "$fm" "name: implement"
  case "$fm" in
    *disable-model-invocation*) fail "SKILL.md must not set disable-model-invocation" ;;
  esac
}

test_the_skill_cites_the_shared_references_rather_than_copying_them() {
  local body=
  body=$(cat "$SKILL")
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/ARTISAN.md'
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/references/decision-record.md'
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/references/evidence-record.md'
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/references/controversy-criteria.md'
  case "$body" in
    *'| `guardrail_level`'*) fail "SKILL.md copies decision-record.md's fields" ;;
  esac
}

test_every_plugin_path_the_skill_and_evidence_record_cite_exists() {
  local path=
  for path in $(grep -ho '\${CLAUDE_PLUGIN_ROOT}/[A-Za-z0-9_./-]*[A-Za-z0-9_]' "$SKILL" "$EVIDENCE" | sort -u); do
    [ -f "$PLUGIN_ROOT/${path#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] || fail "cited path does not exist: $path"
  done
}

test_the_evidence_record_extends_the_decision_record_without_redefining_it() {
  local body=
  body=$(cat "$EVIDENCE")
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/references/decision-record.md'
  case "$body" in
    *'| `job` |'* | *'| `guardrail_level` |'* | *'| `redirect` |'*)
      fail "evidence-record.md redefines a decision-record.md field" ;;
  esac
}

test_the_documented_example_is_a_valid_evidence_record() {
  example_record > example.json
  [ -s example.json ] || fail "no example found in evidence-record.md"
  "$CHECK" example.json || fail "the documented example fails the checker"
}

test_the_checker_rejects_a_malformed_record_and_names_each_problem() {
  local out= status=0
  example_record | jq '.status = "done" | del(.base) | .decisions[0].kind = "taste"
    | .review.remarks[0].disposition = "not_acted"' > bad.json
  out=$("$CHECK" bad.json) || status=$?
  assert_eq 1 "$status" "checker exit status"
  assert_contains "$out" "record: missing base"
  assert_contains "$out" 'status: "done" is not one of'
  assert_contains "$out" 'decisions[0].kind: "taste" is not one of'
  assert_contains "$out" "review.remarks[0]: not_acted needs why"
}

test_the_record_says_where_the_full_suite_ran_and_its_counts() {
  local out= status=0 f=
  example_record | jq -e '.tests.files | type == "array" and length > 0' >/dev/null || fail "the example names no test files"
  example_record | jq -e '.tests.full_suite | .where == "build-box" and .ran and .passed and (.counts.passed | type) == "number"' >/dev/null \
    || fail "the example's full_suite is not a worker-suite.sh record of a run on the suite host"
  example_record | jq 'del(.tests.files)' > nofiles.json
  out=$("$CHECK" nofiles.json) || status=$?
  assert_eq 1 "$status" "checker exit status"
  assert_contains "$out" "tests: files must name the test files run"
  example_record | jq '.tests.full_suite = "left to the merge gate"' > badsuite.json
  status=0; out=$("$CHECK" badsuite.json) || status=$?
  assert_eq 1 "$status" "a full_suite left to the merge gate is refused"
  assert_contains "$out" "tests: full_suite must be the worker-suite.sh record"
  # The fallback: not run on the suite host, the guard and covering tests ran here.
  example_record | jq '.tests.full_suite = {where: "local", ran: false, commit: "abc", why: "build-box did not answer ssh within 10 seconds", instead: "the guard tests and the covering tests, here"}' > local.json
  "$CHECK" local.json || fail "a record whose full suite fell back to local tests is valid"
  jq 'del(.tests.full_suite.why)' local.json > nowhy.json
  status=0; out=$("$CHECK" nowhy.json) || status=$?
  assert_eq 1 "$status" "a fallback without why is refused"
  assert_contains "$out" "tests: full_suite did not run, but"
  for f in "$SKILL" "$EVIDENCE" "$PLUGIN_ROOT/references/evidence-contract.md"; do
    case $(cat "$f") in *"left to the merge gate"*) fail "$(basename "$f") still leaves the full suite to the merge gate" ;; esac
    assert_contains "$(cat "$f")" "worker-suite.sh"
  done
  assert_contains "$(cat "$EVIDENCE")" '`tests.files`'
}

# #269: the integration commit the worker merged before hand-in, or null
# when the integration branch had not moved since its base.
test_the_record_names_the_integration_commit_merged_before_hand_in() {
  local out= status=0
  example_record | jq -e '.integration_merge | .branch == "run/p12-1114" and (.commit | test("^[0-9a-f]{7,40}$"))' >/dev/null \
    || fail "the example names no integration commit merged before hand-in"
  example_record | jq '.integration_merge = null' > unmoved.json
  "$CHECK" unmoved.json || fail "a record whose integration branch did not move is valid with null"
  example_record | jq 'del(.integration_merge)' > missing.json
  out=$("$CHECK" missing.json) || status=$?
  assert_eq 1 "$status" "a record that says nothing of the integration branch is refused"
  assert_contains "$out" "record: missing integration_merge"
  example_record | jq '.integration_merge = {branch: "run/p12-1114"}' > nocommit.json
  status=0; out=$("$CHECK" nocommit.json) || status=$?
  assert_eq 1 "$status" "a merge without its commit is refused"
  assert_contains "$out" "integration_merge: must be null or {branch, commit}"
  example_record | jq '.integration_merge.commit = "the tip"' > notsha.json
  status=0; out=$("$CHECK" notsha.json) || status=$?
  assert_eq 1 "$status" "a commit that is not a sha is refused"
  assert_contains "$(cat "$EVIDENCE")" '`integration_merge`'
}

test_the_skill_and_brief_merge_the_integration_branch_before_hand_in() {
  local body=
  body=$(cat "$SKILL")
  assert_contains "$body" "Merge the current integration branch"
  assert_contains "$body" "integration_merge"
  assert_contains "$body" "git merge-base --is-ancestor"
  assert_contains "$(cat "$PLUGIN_ROOT/scripts/wave.sh")" "merge the current integration branch"
}

test_a_record_whose_full_suite_failed_is_not_complete() {
  local out= status=0
  example_record | jq '.tests.full_suite.passed = false | .tests.full_suite.counts = {passed: 9, failed: 1}' > red.json
  out=$("$CHECK" red.json) || status=$?
  assert_eq 1 "$status" "a complete record with a red full suite is refused"
  assert_contains "$out" "tests: the full suite failed"
  jq '.status = "failed"' red.json > red-failed.json
  "$CHECK" red-failed.json || fail "a failed record may carry a red full suite"
}

test_the_skill_runs_the_full_suite_on_the_pc_and_never_ends_a_turn_to_wait() {
  local body=
  body=$(cat "$SKILL")
  case "$body" in *"Don't run the full suite."*)
    fail "SKILL.md still tells a worker never to run the full suite" ;;
  esac
  assert_contains "$body" 'scripts/worker-suite.sh run'
  assert_contains "$body" "Exit 17"
  assert_contains "$body" "tests/run.sh --guard"
  assert_contains "$body" "ends the session"
  assert_contains "$body" "Never end a turn"
}

test_the_skill_runs_worker_suite_as_a_background_task_and_waits_for_it() {
  # The full suite outlasts the 600 s foreground Bash limit on the suite host
  # (882 s on one suite host, #746), so the worker runs it in the background.
  local body=
  body=$(tr '\n' ' ' < "$SKILL")
  assert_contains "$body" 'worker-suite.sh run --timeout-minutes 30` as a background task'
  assert_contains "$body" "completion notice"
}

test_the_skill_says_the_suite_limit_caps_the_suite_host_too() {
  # #763: --timeout-minutes caps a suite-host run too, so the skill's limit
  # sits above the suite's 882 s there and says what a stopped run means.
  local body=
  body=$(tr '\n' ' ' < "$SKILL")
  assert_not_contains "$body" "caps only the CI path"
  assert_contains "$body" "timed_out: true"
}

test_the_checker_rejects_a_file_that_is_not_json() {
  echo "status: complete" > notes.txt
  assert_status 1 "$CHECK" notes.txt
}

test_each_sample_ticket_sets_up_a_repo_whose_suite_passes() {
  local scenario=
  for scenario in named-seam unnamed-seam public-interface review-seeds; do
    "$LIVE" setup "$scenario" "$scenario"
    (cd "$scenario/repo" && python3 -m unittest -q >/dev/null 2>&1) || fail "$scenario: suite fails before the worker starts"
    [ -z "$(git -C "$scenario/repo" status --porcelain)" ] || fail "$scenario: setup left the tree dirty"
  done
}

test_the_review_seeds_are_really_there_before_the_worker_starts() {
  "$LIVE" setup review-seeds wd
  (cd wd/repo && python3 -c 'from shop import shipping; assert shipping(5000) == 499') \
    || fail "the seeded boundary bug is missing"
  grep -q 'print(' wd/repo/shop.py || fail "the seeded print() violation is missing"
  grep -q 'Library modules never call `print()`' wd/repo/CODING_STANDARDS.md || fail "the standard it violates is missing"
}

test_verify_fails_on_every_sample_before_a_worker_has_run() {
  local scenario= out=
  for scenario in named-seam unnamed-seam public-interface review-seeds; do
    "$LIVE" setup "$scenario" "$scenario"
    out=$("$LIVE" verify "$scenario" "$scenario" 2>&1) && fail "$scenario: verify passed with no worker run"
    assert_contains "$out" "FAIL a result file exists"
  done
}

test_the_skill_stops_only_for_something_another_ticket_owns() {
  local body=
  body=$(tr '\n' ' ' < "$SKILL")
  assert_contains "$body" "Stop only when the ticket can't be built without changing the design or interface of something another ticket owns"
  assert_contains "$body" "including when it is a new public interface"
  assert_contains "$body" "**carry on**"
  case "$body" in
    *"If the seam changes an interface another ticket owns, or a schema or stored data"*) fail "SKILL.md still stops for a schema or any hard-to-reverse seam" ;;
    *"Stop and finish with status \`blocked\`, with the question and your recommendation in the record. "*) fail "SKILL.md still stops for every controversial decision" ;;
  esac
}

test_the_checker_wants_the_checks_and_a_said_fallback() {
  local out= status=0
  example_record | jq 'del(.checks)' > a.json
  out=$("$CHECK" a.json) || status=$?
  assert_eq 1 "$status"
  assert_contains "$out" "record: missing checks"
  example_record | jq '.checks = {recorded: false, results: []}' > b.json
  assert_contains "$("$CHECK" b.json || true)" "checks: no recorded checks, but no fallback saying so"
  example_record | jq '.checks = {recorded: false, fallback: "no recorded checks (no CODING_STANDARDS.md): found `make test`", results: []}' > c.json
  "$CHECK" c.json || fail "a said fallback was refused"
}

test_the_checker_accepts_a_record_whose_only_check_is_the_suite() {
  local out=
  example_record | jq '.checks = {recorded: true, results: [], not_run: ["bash tests/run.sh -j 8: left to the merge gate (it is the run'"'"'s suite command)"]}' > only-the-suite.json
  "$CHECK" only-the-suite.json || fail "a record whose only recorded check was left to the merge gate was refused"
  jq 'del(.tests.full_suite)' only-the-suite.json > suite-only-no-result.json
  out=$("$CHECK" suite-only-no-result.json || true)
  assert_contains "$out" "tests: full_suite must be the worker-suite.sh record"
  assert_eq 1 "$("$CHECK" suite-only-no-result.json >/dev/null 2>&1; echo $?)" "a record naming the suite in not_run but with no tests.full_suite is refused"
  example_record | jq '.checks = {recorded: true, results: [], not_run: []}' > nothing-ran.json
  out=$("$CHECK" nothing-ran.json || true)
  assert_contains "$out" "checks: recorded checks, but none ran"
  example_record | jq '.checks = {recorded: true, results: [], not_run: ["make lint: no tool here"]}' > other-not-run.json
  out=$("$CHECK" other-not-run.json || true)
  assert_contains "$out" "checks: recorded checks, but none ran"
}

test_the_checker_accepts_what_checks_sh_writes_when_the_only_recorded_check_is_the_suite() {
  # #769: the record's checks are checks.sh run --worker's own output, not a
  # hand-written not_run line, so a change to its wording shows up here.
  mkdir -p p
  printf '## Checks\n\n- `./test.sh`: the suite\n' >p/CODING_STANDARDS.md
  printf '#!/bin/sh\nexit 1\n' >p/test.sh
  chmod +x p/test.sh
  local checks= out=
  checks=$(ARTISAN_RUN_DIR="$TEST_TMPDIR/run" "$PLUGIN_ROOT/scripts/checks.sh" run --worker --dir p --in p) \
    || fail "checks.sh run --worker failed: $checks"
  assert_eq "[]" "$(printf '%s' "$checks" | jq -c .results)" "the worker skipped the suite check"
  example_record | jq --argjson c "$checks" '.checks = $c' > suite-from-checks-sh.json
  out=$("$CHECK" suite-from-checks-sh.json) || fail "a record whose only recorded check is the suite was refused: $out"
}

test_the_checker_accepts_a_lone_check_left_to_ci_only_with_its_ci_run() {
  # #781: a lone check this machine can't run goes to worker-ci.sh, whose
  # run names it in checks; with no such run it ran nowhere.
  mkdir -p p
  printf '## Checks\n\n- `./e2e.sh`: proven to fail on 2026-11-01, breaking: a wrong label (needs: ci)\n' >p/CODING_STANDARDS.md
  printf '#!/bin/sh\nexit 1\n' >p/e2e.sh
  chmod +x p/e2e.sh
  local checks= out=
  checks=$(ARTISAN_RUN_DIR="$TEST_TMPDIR/run" "$PLUGIN_ROOT/scripts/checks.sh" run --worker --dir p --in p) \
    || fail "checks.sh run --worker failed: $checks"
  assert_eq "[]" "$(printf '%s' "$checks" | jq -c .results)" "the worker left the check to CI"
  example_record | jq --argjson c "$checks" '.checks = $c | .ci_runs[0].checks = ["./e2e.sh"]' > ci-only.json
  out=$("$CHECK" ci-only.json) || fail "a record whose only recorded check ran on CI was refused: $out"
  jq 'del(.ci_runs)' ci-only.json > ci-only-no-run.json
  out=$("$CHECK" ci-only-no-run.json || true)
  assert_contains "$out" "checks: recorded checks, but none ran"
  jq '.ci_runs[0].checks = ["npx playwright test"]' ci-only.json > ci-only-other-run.json
  out=$("$CHECK" ci-only-other-run.json || true)
  assert_contains "$out" "checks: recorded checks, but none ran"
  # A second check left to CI that no run names ran nowhere either.
  jq '.checks.not_run += ["./smoke.sh: runs on CI on the branch (needs: ci; this machine lacks ci)"]' ci-only.json > ci-only-one-unrun.json
  out=$("$CHECK" ci-only-one-unrun.json || true)
  assert_contains "$out" "checks: ./smoke.sh was left to CI, but no ci_runs entry names it"
}

test_the_skill_runs_the_recorded_checks_through_the_one_reader() {
  local body=
  body=$(tr '\n' ' ' < "$SKILL")
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh list'
  assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh run'
  assert_contains "$body" "those, exactly, are your checks"
  case "$body" in *"How the project runs its checks (test suite, typecheck, lint), from the ticket, README or build files."*)
    fail "the skill still discovers checks first" ;; esac
}

test_the_review_seeds_record_a_check_beside_an_unrecorded_one() {
  "$LIVE" setup review-seeds wd
  assert_eq "python3 -m unittest -q" "$(cd wd/repo && "$PLUGIN_ROOT/scripts/checks.sh" list)"
  (cd wd/repo && "$PLUGIN_ROOT/scripts/checks.sh" run >/dev/null) || fail "the recorded check is red before the worker starts"
  grep -q '^lint:' wd/repo/Makefile || fail "the unrecorded make lint is missing"
}

# The worker's CI backstop finding (#562, spec #538 story 79): advisory, filed for triage.
test_the_skill_files_the_ci_backstop_finding_when_the_change_adds_what_the_sketch_lacks() {
  local line=; line=$(grep -F '**CI backstop.**' "$SKILL" || true)
  [ -n "$line" ] || fail "implement has no CI backstop rule"
  assert_contains "$line" '.artisan-agent/ci.md'
  assert_contains "$line" 'architecture sketch'
  assert_contains "$line" '$ARTISAN_FINDINGS_FILE'
  assert_contains "$line" '"blocks": []'
  assert_contains "$line" 'needs-triage'
  assert_contains "$line" 'deploy target'
  assert_contains "$line" 'not into your diff'
  assert_contains "$line" 'holds no architecture sketch'
  assert_contains "$line" 'the why names the sketch row it is missing from, the checks it needs, and that the ticket must update `.artisan-agent/ci.md`'
}
