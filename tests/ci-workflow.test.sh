# This repo's own gate workflow, script-tests.yml (#166, #563): its shards,
# runner picker, pool forcing and macOS input. These test this repo's CI, not
# the plugin, so they live here at repo level and don't ship in the plugin.
# Run them with the plugin's harness: plugins/artisan-agent/tests/run.sh tests
# (the Linux job's first shard does, and a recorded check in
# CODING_STANDARDS.md). Static checks on the workflow file.
# Bash 3.2-safe: grep and awk only.

REPO_ROOT=$(cd "$PLUGIN_ROOT/../.." && pwd)
WORKFLOW="$REPO_ROOT/.github/workflows/script-tests.yml"

# The macOS job's block: from its key to the next top-level job or end of file.
macos_job() {
  awk '/^  script-tests-macos:/ {on=1; print; next} on && /^  [^ ]/ {on=0} on {print}' "$WORKFLOW"
}

test_macos_job_is_a_matrix_over_three_shards() {
  local job=
  [ -f "$WORKFLOW" ] || fail "no workflow at $WORKFLOW"
  job=$(macos_job)
  grep -q 'shard: \[1, 2, 3\]' <<<"$job" || fail "macOS job has no shard: [1, 2, 3] matrix"
  grep -q 'fail-fast: false' <<<"$job" || fail "macOS matrix must set fail-fast: false"
}

test_each_macos_shard_runs_its_own_slice_under_apple_bash() {
  local job=
  job=$(macos_job)
  grep -q '/bin/bash plugins/artisan-agent/tests/run.sh .*--shard \${{ matrix.shard }}/3' <<<"$job" \
    || fail "macOS job must run run.sh --shard \${{ matrix.shard }}/3 under /bin/bash"
}

test_each_macos_shard_has_its_own_job_name() {
  macos_job | grep -q 'name: Script tests (macOS, Apple bash 3.2, \${{ matrix.shard }}/3)' \
    || fail "macOS job name must include the shard"
}

test_linux_job_is_a_matrix_over_three_shards() {
  local job=
  job=$(linux_job)
  grep -q 'shard: \[1, 2, 3\]' <<<"$job" || fail "Linux job has no shard: [1, 2, 3] matrix"
  grep -q 'fail-fast: false' <<<"$job" || fail "Linux matrix must set fail-fast: false"
  grep -q 'name: Script tests (Linux, \${{ matrix.shard }}/3)' <<<"$job" || fail "Linux job name must include the shard"
}

test_each_linux_shard_runs_its_own_slice_and_the_slices_are_the_whole_suite() {
  local job= n=
  job=$(linux_job)
  grep -q 'tests/run.sh .*--shard \${{ matrix.shard }}/3' <<<"$job" \
    || fail "Linux job must run run.sh --shard \${{ matrix.shard }}/3"
  # Every shard divides by the same n as the matrix is wide, so together they
  # cover each test once (run.sh's own shard tests prove the split).
  n=$(grep -o 'shard: \[[0-9, ]*\]' <<<"$job" | tr -cd ',' | wc -c | tr -d ' ')
  assert_eq 2 "$n" "commas in the shard list (3 shards)"
}

test_workflow_comment_describes_the_shards() {
  head -n 20 "$WORKFLOW" | grep -qi 'shard' || fail "the comment at the top of the workflow must describe the shards"
}

# --- flaky tests and the quarantine (#198) ---

linux_job() {
  awk '/^  script-tests:/ {on=1; print; next} on && /^  [^ ]/ {on=0} on {print}' "$WORKFLOW"
}

test_every_test_job_reruns_failed_tests() {
  linux_job | grep -q 'tests/run.sh .*--rerun-failed' || fail "the Linux job must pass --rerun-failed to run.sh"
  macos_job | grep -q 'tests/run.sh .*--rerun-failed' || fail "the macOS job must pass --rerun-failed to run.sh"
}

test_the_quarantine_is_checked_once_outside_the_matrix() {
  local n=
  n=$(grep -c 'tests/run.sh --check-quarantine' "$WORKFLOW" || true)
  assert_eq 1 "$n" "run.sh --check-quarantine in the workflow"
  assert_not_contains "$(macos_job)" "--check-quarantine" "the quarantine check must not run in the macOS matrix"
  assert_not_contains "$(linux_job)" "--check-quarantine" "the quarantine check runs on its own, with gh, not in the container job"
  grep -q 'issues: read' "$WORKFLOW" || fail "the quarantine check needs issues: read to see an issue's state"
}

test_the_linux_job_writes_its_step_summary_from_outside_the_tester_user() {
  local job=
  job=$(linux_job)
  # The tester user can't write the runner's summary file: run.sh writes a
  # file it can, and a later step (even after a red run) appends it.
  grep -q 'GITHUB_STEP_SUMMARY=/tmp/' <<<"$job" || fail "the Linux job must point run.sh's GITHUB_STEP_SUMMARY at a file the tester can write"
  grep -q 'if: always()' <<<"$job" || fail "the summary step must run after a red run too"
  grep -q '>> *"\$GITHUB_STEP_SUMMARY"' <<<"$job" || fail "the summary step must append to the real step summary"
}

# --- a Linux-only dispatch: the merge gate and a worker's run (#197, #704) ---

# The workflow_dispatch block: from its key to the end of the on: block.
dispatch_block() {
  awk '/^  workflow_dispatch:/ {on=1; print; next} on && /^[^ #]/ {on=0} on {print}' "$WORKFLOW"
}

test_dispatch_has_a_boolean_macos_input_defaulting_to_false() {
  local input=""
  input=$(dispatch_block | awk '/^      macos:/ {on=1; next} on && /^      [^ ]/ {on=0} on {print}')
  [ -n "$input" ] || fail "workflow_dispatch has no macos input"
  grep -q 'type: boolean' <<<"$input" || fail "the macos input must be a boolean"
  # The merge gate dispatches with no inputs (#704): the default decides what
  # every merge waits for, and macOS runners are the scarce ones.
  grep -q 'default: false' <<<"$input" || fail "the macos input must default to false"
}

test_macos_job_runs_unless_a_dispatch_turns_it_off() {
  local cond=""
  cond=$(macos_job | grep '^    if:' || true)
  [ -n "$cond" ] || fail "the macOS job has no if: condition"
  # A pull request has no inputs, and GitHub compares null loosely equal to
  # false, so the condition must only read the input on a dispatch.
  assert_contains "$cond" "github.event_name != 'workflow_dispatch' || inputs.macos" "the macOS job's condition"
  assert_not_contains "$cond" "!= false" "a missing input compares equal to false"
  assert_not_contains "$cond" "github.event.inputs" "github.event.inputs holds strings, so 'false' would be truthy"
}

test_only_the_macos_job_and_the_run_name_read_the_macos_input() {
  local n=""
  n=$(grep -v '^ *#' "$WORKFLOW" | grep -v '^run-name:' | grep -c 'inputs.macos' || true)
  assert_eq 1 "$n" "inputs.macos in the workflow's jobs"
}

# The merge gate reuses a worker's branch run only when the run's name shows
# it ran in full (#212): GitHub doesn't show a run's inputs, so a dispatch's
# name carries the macos input, as key=value.
test_a_dispatch_run_name_carries_the_macos_input() {
  local rn=""
  rn=$(grep '^run-name:' "$WORKFLOW" || true)
  [ -n "$rn" ] || fail "the workflow sets no top-level run-name"
  assert_contains "$rn" "github.event_name == 'workflow_dispatch'" "the run name on a dispatch"
  assert_contains "$rn" "macos={0}, tests={1})', inputs.macos, inputs.tests)" "the run name shows macos=<value> and tests=<value>"
}

test_workflow_comment_says_what_the_macos_input_is_for() {
  head -n 30 "$WORKFLOW" | grep -q '^#.*macos input' || fail "the comment at the top must describe the macos input"
}

# A pull request has no inputs, so the default never reaches it: the macOS
# job's condition lets every event but a dispatch through.
test_a_pull_request_still_runs_the_macos_job() {
  local cond=""
  cond=$(macos_job | grep '^    if:' || true)
  assert_contains "$cond" "github.event_name != 'workflow_dispatch' ||" "the macOS job runs on any event that is not a dispatch"
  grep -q '^  pull_request:' "$WORKFLOW" || fail "the workflow must run on pull requests"
}

# A worker's dispatch matches the default (#704), so this repo passes no
# worker input: a run that names one differently could never be reused.
test_this_repo_passes_no_worker_input_for_macos() {
  local got=""
  got=$(cd "$REPO_ROOT" && "$PLUGIN_ROOT/scripts/config.sh" show --file .artisan-agent/config.yml | jq -c '.ci_gate.worker_inputs // {} | has("macos")')
  assert_eq false "$got" "ci_gate.worker_inputs sets macos in this repo's config"
}

# --- the PC can go offline after the pick (#399) ---

# A named job's block: from its key to the next top-level job or end of file.
wf_job() {
  awk -v k="  $1:" '$0 == k {on=1; print; next} on && /^  [^ ]/ {on=0} on {print}' "$WORKFLOW"
}

test_the_linux_job_runs_where_pick_final_says() {
  local job=""
  job=$(linux_job)
  assert_contains "$job" "needs: pick-final" "the Linux job waits for the confirmed runner"
  assert_contains "$job" 'fromJSON(needs.pick-final.outputs.runner)' "the Linux job's runner"
  assert_not_contains "$job" 'needs.pick-runner.outputs.runner' "the Linux job must not use the unconfirmed pick"
}

test_a_pc_pick_is_probed_and_falls_back_when_the_probe_never_starts() {
  local probe="" final=""
  probe=$(wf_job pc-probe)
  final=$(wf_job pick-final)
  [ -n "$probe" ] || fail "no pc-probe job"
  assert_contains "$probe" "needs.pick.outputs.pool == 'true' && inputs.runner != 'home-wsl'" "the probe runs only for an auto pick of the pool"
  assert_contains "$probe" 'fromJSON(needs.pick.outputs.runner)' "the probe queues for the pool"
  assert_contains "$final" 'WAIT_MINUTES: 10' "the wait before falling back"
  assert_contains "$final" 'actions/runs/$GITHUB_RUN_ID/jobs' "pick-final reads the probe's status"
  assert_contains "$final" 'FALLBACK: ${{ needs.pick.outputs.fallback }}' "pick-final falls back to the picker's fallback"
  assert_contains "$final" 'runner=$FALLBACK' "pick-final falls back to the picker's fallback"
  assert_contains "$final" 'in_progress | completed' "a started probe keeps the pool"
  assert_contains "$final" 'no fallback fired' "the step summary says the fallback did not fire"
  assert_contains "$final" 'fell back to $runner' "the step summary says the fallback fired"
  assert_contains "$final" "inputs.runner != 'home-wsl'" "an explicit home-wsl is not probed and keeps waiting"
}

# The pool pick, its online check and the fork rule live in watsonsoft/ci-shared's runner
# picker, which tests them; this workflow must call it with the status token.
test_the_pool_is_picked_by_the_shared_picker_and_pick_final_never_picks_it_itself() {
  local pick=""
  pick=$(wf_job pick)
  assert_contains "$pick" 'uses: watsonsoft/ci-shared/.github/workflows/runner-picker.yml@v1' "the shared runner picker"
  assert_contains "$pick" 'RUNNER_STATUS_TOKEN: ${{ secrets.RUNNER_STATUS_TOKEN }}' "the picker gets the status token"
  assert_contains "$pick" "inputs.runner == 'home-wsl' && 'pool'" "runner=home-wsl forces the pool"
  assert_not_contains "$(wf_job pick-final)" 'self-hosted' "pick-final never picks the pool itself"
}

# --- this repo's own tests run in CI, outside the plugin (#563) ---

test_the_linux_job_runs_this_repos_own_tests_once() {
  local step=
  # The step's block: from its "- name:" line to the next step.
  step=$(linux_job | awk '/^      - name: Run this repo.s own tests/ {on=1; print; next} on && /^      - / {exit} on {print}')
  [ -n "$step" ] || fail "the Linux job has no step running this repo's own tests"
  grep -q 'plugins/artisan-agent/tests/run.sh tests$' <<<"$step" || fail "the step must run the repo-level tests/ through the plugin's harness"
  # One shard only, and not skipped when that shard's plugin tests failed.
  grep -qF 'if: ${{ !cancelled() && matrix.shard == 1 }}' <<<"$step" || fail "the step runs in shard 1 only, even after a red plugin test"
  assert_not_contains "$(macos_job)" "run.sh tests" "the macOS job need not run the static workflow tests"
}

# --- the tests input (#849) ---

# The merge gate dispatches this workflow with tests=<files> when test selection
# is on (ADR 0008); empty, the full suite runs.
test_the_tests_input_is_declared_empty_by_default_and_runs_the_selection_through_run_sh_files() {
  local decl=""
  decl=$(awk '/^  workflow_dispatch:/ {on=1} on && /^      tests:/ {t=1; next} t && /^      [a-z]/ {exit} t {print}' "$WORKFLOW")
  assert_contains "$decl" "default: ''" "the tests input defaults to empty"
  assert_contains "$decl" "required: false" "the tests input is optional"
  assert_eq 2 "$(grep -c 'TESTS: ${{ inputs.tests }}' "$WORKFLOW")" "the Linux and macOS test steps read the input"
  assert_eq 2 "$(grep -c -F -e '${TESTS:+--files $TESTS}' "$WORKFLOW")" "both run the selection through run.sh --files"
  assert_contains "$(grep '^run-name:' "$WORKFLOW")" "tests={1}" "the run name shows the tests input"
}

# --- the recorded checks run these tests too (#821) ---

# CI alone running them let hand-in and a local merge gate pass a broken one.
# The command is the Linux job's, so checks.sh unrecorded-jobs can match it.
test_a_recorded_check_runs_this_repos_own_tests() {
  local recorded=""
  recorded=$("$PLUGIN_ROOT/scripts/checks.sh" list --dir "$REPO_ROOT")
  grep -qx 'bash plugins/artisan-agent/tests/run.sh tests' <<<"$recorded" \
    || fail "no recorded check runs the repo-level tests/: $recorded"
}

# --- a selection is split across the shards (#994) ---

# run_test_step os shard tests: run that job's own test step, as the workflow
# spells it, for one shard, in a scratch checkout holding the harness and the
# fixture tests. sudo and chown are stubs, and HOME is scratch: the step writes
# git's config. The Linux container runs a step under sh.
run_test_step() {
  local os=$1 shard=$2 tests=$3 cmd= sh=bash job=macos_job
  if [ "$os" = linux ]; then sh=sh job=linux_job; fi
  cmd=$($job | awk '/^      - name: Run the script test harness/ {s=1} s && /^        run: \|/ {on=1; next} on && /^      - / {exit} on && /^$/ {exit} on {print}')
  [ -n "$cmd" ] || fail "no test command in the $os job"
  cmd=${cmd//'${{ matrix.shard }}'/$shard}
  mkdir -p home bin
  printf '#!/bin/sh\nshift 3\nexec "$@"\n' >bin/sudo
  printf '#!/bin/sh\n' >bin/chown
  chmod +x bin/sudo bin/chown
  (cd checkout && PATH="$TEST_TMPDIR/bin:$PATH" HOME="$TEST_TMPDIR/home" GIT_CONFIG_GLOBAL="$TEST_TMPDIR/home/.gitconfig" \
    GITHUB_WORKSPACE=. TESTS="$tests" "$sh" -ec "$cmd" 2>&1)
}

# fixture_checkout: a checkout with the harness, and two test files whose three
# tests each log their own run.
fixture_checkout() {
  local dir=checkout/plugins/artisan-agent/tests
  mkdir -p "$dir"
  cp "$TESTS_DIR/run.sh" "$TESTS_DIR/lib.sh" "$dir/"
  printf 'test_1() { echo a1 >>"%s/log"; }\ntest_2() { echo a2 >>"%s/log"; }\n' "$TEST_TMPDIR" "$TEST_TMPDIR" >"$dir/a.test.sh"
  printf 'test_1() { echo b1 >>"%s/log"; }\n' "$TEST_TMPDIR" >"$dir/b.test.sh"
  printf 'test_1() { echo unselected >>"%s/log"; }\n' "$TEST_TMPDIR" >"$dir/c.test.sh"
}

test_a_selection_runs_each_named_test_once_spread_across_the_shards() {
  local os= i= out= rc= t=plugins/artisan-agent/tests
  fixture_checkout
  for os in linux macos; do
    : >log
    for i in 1 2 3; do
      rc=0; out=$(run_test_step "$os" "$i" "$t/a.test.sh $t/b.test.sh") || rc=$?
      assert_eq 0 "$rc" "$os shard $i/3: $out"
      assert_contains "$out" "1 passed, 0 failed" "$os shard $i/3 runs its share"
    done
    assert_eq "a1 a2 b1" "$(sort log | tr '\n' ' ' | sed 's/ $//')" "$os: each selected test ran once"
  done
}

test_a_selection_smaller_than_the_shard_count_leaves_no_red_shard() {
  local os= i= out= rc=
  fixture_checkout
  for os in linux macos; do
    : >log
    for i in 1 2 3; do
      rc=0; out=$(run_test_step "$os" "$i" plugins/artisan-agent/tests/b.test.sh) || rc=$?
      assert_eq 0 "$rc" "$os shard $i/3: $out"
    done
    assert_eq b1 "$(cat log)" "$os: the one selected test ran once"
  done
}

# On Linux, shard 1 also runs all of tests/ in its own step, so the harness step
# leaves a selection's repo-level files to it.
test_a_selected_repo_level_test_runs_once_on_linux() {
  local i= out= rc= own=
  fixture_checkout
  mkdir checkout/tests
  printf 'test_1() { echo own >>"%s/log"; }\n' "$TEST_TMPDIR" >checkout/tests/own.test.sh
  own=$(linux_job | sed -n 's/^        run: sudo -u tester -H bash \(.*run.sh tests\)$/\1/p')
  [ -n "$own" ] || fail "no command for this repo's own tests"
  for selection in "tests/own.test.sh plugins/artisan-agent/tests/b.test.sh" tests/own.test.sh; do
    : >log
    for i in 1 2 3; do
      rc=0; out=$(run_test_step linux "$i" "$selection") || rc=$?
      assert_eq 0 "$rc" "shard $i/3 of $selection: $out"
    done
    out=$(cd checkout && bash $own 2>&1) || fail "the own-tests step: $out"
    assert_eq 1 "$(grep -c own log)" "the selected repo-level test runs once ($selection)"
    assert_eq 0 "$(grep -c unselected log || true)" "no unselected test runs ($selection)"
  done
}

# The README's paragraph on the gate workflow (#1002).
test_the_readme_describes_the_workflow_as_it_runs() {
  local para=
  para=$(grep -F '[Script tests workflow](.github/workflows/script-tests.yml)' "$REPO_ROOT/README.md")
  assert_contains "$para" 'Linux is three jobs, shards 1, 2 and 3 of 3'
  assert_contains "$para" 'leaves macOS out unless `macos: true`'
  assert_contains "$para" 'A dispatch with `tests`'
}
