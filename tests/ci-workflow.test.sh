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
  assert_eq 2 "$(grep -c -e '--files \$TESTS' "$WORKFLOW")" "both run the selection through run.sh --files"
  assert_contains "$(grep '^run-name:' "$WORKFLOW")" "tests={1}" "the run name shows the tests input"
}

# A selection runs once, in shard 1; the full suite is unchanged when the input is empty.
test_an_empty_tests_input_runs_the_sharded_suite_and_a_selection_runs_in_shard_one_only() {
  assert_eq 2 "$(grep -c -e '-z "\$TESTS"' "$WORKFLOW")" "both test steps branch on an empty input"
  assert_eq 2 "$(grep -c -e '\${{ matrix.shard }} = 1' "$WORKFLOW")" "both run a selection in shard 1 only"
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
