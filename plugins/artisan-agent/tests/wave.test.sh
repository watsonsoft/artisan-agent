# wave.sh: the two-tier run. The chat starts the integration worktree and
# launches a detached orchestrator; the orchestrator dispatches, waits,
# merges --no-ff, runs the suite and closes the ticket; the chat learns the
# outcome from files alone. Fake `claude` (scripted per role) and fake `gh`
# (a folder tracker) stand in for the real ones, so nothing reaches GitHub.

. "$TESTS_DIR/helpers/run-state.sh"
. "$PLUGIN_ROOT/scripts/lib/state-lib.sh"   # state_pid_alive

# A project whose suite (check.sh) fails when a file named BROKEN exists, a
# fake tracker with tickets 1 and 2 (2 blocked by 1), and a run r1 over SCOPE.
setup_wave() { # scope-json
  make_project
  printf '#!/bin/sh\n[ ! -e BROKEN ] && echo "suite ok"\n' >"$PROJECT/check.sh"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "suite"
  MAIN_HEAD=$(git -C "$PROJECT" rev-parse HEAD)

  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  jq -n '{number: 1, title: "Add hello", state: "open", labels: [],
          body: "## Acceptance criteria\n- [ ] hello.txt exists\n- [ ] It says hi\n\n## Notes\n- [ ] not a criterion"}' >"$FAKE_GH_DIR/issue-1.json"
  jq -n '{number: 2, title: "Add goodbye", state: "open", labels: [], body: "- [ ] goodbye"}' >"$FAKE_GH_DIR/issue-2.json"
  echo '[1]' >"$FAKE_GH_DIR/blocked_by-2.json"

  jq -n --argjson scope "${1:-[\"1\"]}" '{
    run_id: "r1", repo: "local/sample", integration_branch: "run/r1", scope: $scope,
    waves: [["1"], ["2"]], max_agents: 2, attempts_per_ticket: 2, suite_command: "sh check.sh",
    orchestrator: {estimate_usd: 0.25},
    tickets: {
      "1": {title: "Add hello", model: "claude-sonnet-5-5", estimate_usd: 0.25, expected: {minutes: 5},
            caps: {max_budget_usd: 0.5, max_turns: 20, deadline_seconds: 120}},
      "2": {title: "Add goodbye", model: "claude-sonnet-5-5", estimate_usd: 0.25, expected: {minutes: 5},
            caps: {max_budget_usd: 0.5, max_turns: 20, deadline_seconds: 120}}}}' >"$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"

  PATH="$TESTS_DIR/fixtures/fake-claude:$TESTS_DIR/fixtures/fake-gh:$PATH"
  export PATH FAKE_CLAUDE_MODE=script FAKE_CLAUDE_LOG="$TEST_TMPDIR/fake-claude.log"
  write_worker_script
  write_verifier_script
  write_orchestrator_script
  # The chat's long-lived session: a process that outlives every call.
  CHAT=$(start_worker)
  export ARTISAN_WRITER_PID=$CHAT
  trap cleanup EXIT
}

cleanup() {
  kill_test_processes
  kill_workers
}

# The worker: commits hello.txt (or what WORKER_FILE says) and writes its
# evidence record, after WORKER_SLEEP seconds.
write_worker_script() {
  export FAKE_CLAUDE_SCRIPT_WORKER="$TEST_TMPDIR/worker.sh"
  cat >"$FAKE_CLAUDE_SCRIPT_WORKER" <<'EOF'
set -e
# WORKER_SIBLING=1: a sibling ticket lands on the integration branch while
# this worker builds, and its change makes the suite require every top-level
# .txt file to be listed in registry.txt (#269).
if [ -n "${WORKER_SIBLING:-}" ]; then
  iwt=$(jq -r .integration.worktree "$ARTISAN_RUN_DIR/state.json")
  printf '#!/bin/sh\nif [ -e BROKEN ]; then exit 1; fi\nfor f in *.txt; do [ "$f" != registry.txt ] && [ -e "$f" ] || continue; grep -qx "$f" registry.txt 2>/dev/null || exit 1; done\necho "suite ok"\n' >"$iwt/check.sh"
  git -C "$iwt" commit -q -am "sibling: the suite wants a registry"
fi
# WORKER_SEES names a file for what the state says of #1 as the worker starts.
[ -z "${WORKER_SEES:-}" ] || jq -c '.tickets["1"] | {wave, worktree}' "$ARTISAN_RUN_DIR/state.json" >"$WORKER_SEES"
# WORKER_FINDING=1 logs a finding as it starts, as a worker does (#603).
[ -z "${WORKER_FINDING:-}" ] \
  || echo '{"title": "the parser drops tabs", "why": "tabs vanish from the output", "blocks": ["2"]}' >>"$ARTISAN_FINDINGS_FILE"
sleep "${WORKER_SLEEP:-0}"
echo "${WORKER_TEXT:-hi}" >"${WORKER_FILE:-hello.txt}"
git add -A && git commit -q --allow-empty -m "worker"
# WORKER_CARRY names a commit the worker merges, as a worker that merged the
# integration branch while a sibling's merge (since undone) was on it (#573).
[ -z "${WORKER_CARRY:-}" ] || git merge -q --no-edit "$WORKER_CARRY"
# WORKER_MERGE=1 merges the current integration branch before hand-in when it
# moved, reruns the suite and fixes what the merge broke, as
# /artisan-agent:implement does (#269).
merged=null
if [ -n "${WORKER_MERGE:-}" ]; then
  ib=$(jq -r .integration.branch "$ARTISAN_RUN_DIR/state.json")
  if ! git merge-base --is-ancestor "$ib" HEAD; then
    git merge -q --no-edit "$ib"
    merged=$(jq -n --arg b "$ib" --arg c "$(git rev-parse "$ib")" '{branch: $b, commit: $c}')
    if ! sh check.sh >/dev/null; then
      echo "${WORKER_FILE:-hello.txt}" >>registry.txt
      git add -A && git commit -q -m "worker: list hello.txt in the registry"
    fi
  fi
fi
jq -n --arg c "$(git rev-parse HEAD)" '{ticket: "1", status: "complete", commit: $c,
  acceptance: [{criterion: "hello.txt exists", met: true, evidence: {tests: ["check.sh"]}},
               {criterion: "It says hi", met: true, evidence: {diff: "hello.txt +1 -0"}}],
  tests: {suite_passed: true, command: "sh check.sh", summary: "suite ok"},
  unsure: ["Whether hi needs a newline"],
  decisions: [{job: 3, question: "Which file?", choice: "hello.txt", alternative: "HELLO", by: "worker 1",
               kind: "engineering taste", criterion: "4", confidence: "provisional"}],
  review: {ran: true, remarks: []}, findings: []}
  + (if $m == null then {} else {integration_merge: $m} end)' --argjson m "$merged" >"$ARTISAN_RESULT_FILE"
"$TESTS_DIR/helpers/process-record.sh" "$ARTISAN_RESULT_FILE"
# WORKER_BUILT_SCREENSHOT names a journey step the worker captures from its
# build with built-screenshot.sh (capture command in WORKER_CAPTURE_CONFIG)
# into its record's built_screenshots, as /artisan-agent:implement does (#333).
if [ -n "${WORKER_BUILT_SCREENSHOT:-}" ]; then
  shot=$("$PLUGIN_ROOT/scripts/built-screenshot.sh" capture --run-dir "$ARTISAN_RUN_DIR" --ticket 1 --attempt 1 \
    --step "$WORKER_BUILT_SCREENSHOT" --file "$WORKER_CAPTURE_CONFIG")
  jq --argjson e "$shot" '.built_screenshots = [$e]' "$ARTISAN_RESULT_FILE" >"$ARTISAN_RESULT_FILE.tmp"
  mv "$ARTISAN_RESULT_FILE.tmp" "$ARTISAN_RESULT_FILE"
fi
# WORKER_CI=1 runs the CI-only checks on CI on its branch (worker-ci.sh, #194)
# and puts the run in its ci_runs, as /artisan-agent:implement does.
if [ -n "${WORKER_CI:-}" ]; then
  ci=$("$PLUGIN_ROOT/scripts/worker-ci.sh" run --repo local/sample) || true
  jq --argjson r "$ci" '.ci_runs = [$r]' "$ARTISAN_RESULT_FILE" >"$ARTISAN_RESULT_FILE.tmp"
  mv "$ARTISAN_RESULT_FILE.tmp" "$ARTISAN_RESULT_FILE"
fi
# WORKER_PARAPHRASE=1 rewords every criterion.
if [ -n "${WORKER_PARAPHRASE:-}" ]; then
  jq '.acceptance = [{criterion: "The file hello.txt is there", met: true, evidence: {tests: ["check.sh"]}},
                     {criterion: "Greeting says hi", met: true, evidence: {diff: "hello.txt +1 -0"}}]' "$ARTISAN_RESULT_FILE" >"$ARTISAN_RESULT_FILE.tmp"
  mv "$ARTISAN_RESULT_FILE.tmp" "$ARTISAN_RESULT_FILE"
fi
EOF
}

# The verifier: a verdict in the evidence format on the criteria verify.sh
# gave it, after VERIFIER_SLEEP seconds, each met unless VERIFIER_UNMET names
# it (naming VERIFIER_GUARDRAIL on it, if set), or "human" (needs a human
# check) if VERIFIER_HUMAN names it ("|" between names), or "gate" (checked by
# the merge gate) if VERIFIER_GATE names it. VERIFIER_DIFFERENCES (a JSON
# array) is its screenshot_differences (#333). VERIFIER_MODE=garbage writes something that is not a verdict.
write_verifier_script() {
  export FAKE_CLAUDE_SCRIPT_VERIFIER="$TEST_TMPDIR/verifier.sh"
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'EOF'
set -e
sleep "${VERIFIER_SLEEP:-0}"
echo "$PWD" >>"$ARTISAN_RUN_DIR/../verifier-dirs"
key=$(basename "$ARTISAN_RESULT_FILE" .result.json)
# VERIFIER_RUN_CHECKS=1 runs the one checks command its prompt gives it.
if [ -n "${VERIFIER_RUN_CHECKS:-}" ]; then
  eval "$(sed -n 's/^    \$ //p' "$ARTISAN_RUN_DIR/prompts/$key.md" | head -n 1)" >/dev/null || true
fi
if [ "${VERIFIER_MODE:-}" = garbage ]; then echo '{"verdict": "pass"}' >"$ARTISAN_RESULT_FILE"; exit 0; fi
# VERIFIER_HANG=silent hangs with no verdict; any other value hangs once the
# verdict is written. Each leaves hung beside the run folder, for a test to
# bring the verifier's deadline forward.
hang() { : >"$ARTISAN_RUN_DIR/../hung"; sleep 120; }
[ "${VERIFIER_HANG:-}" != silent ] || hang
jq --arg unmet "${VERIFIER_UNMET:-}" --arg g "${VERIFIER_GUARDRAIL:-}" --arg human "${VERIFIER_HUMAN:-}" --arg gate "${VERIFIER_GATE:-}" '{verdict: "pass", acceptance: [.[] | {criterion: .,
    met: (. != $unmet), evidence: (if . == $unmet then {why: "not in the diff"} else {checks: [{command: "sh check.sh", result: "suite ok"}]} end)}
    + (if . == $unmet and $g != "" then {guardrail: $g} else {} end)
    + (if . as $c | $human | split("|") | index($c) then {met: "human", evidence: {why: "only play shows it"}} else {} end)
    + (if . as $c | $gate | split("|") | index($c) then {met: "gate", evidence: {why: "only the merge gate shows it"}} else {} end)],
  unsure: [], notes: "checked by behaviour"}
  + (if $diffs == null then {} else {screenshot_differences: $diffs} end)' --argjson diffs "${VERIFIER_DIFFERENCES:-null}" \
  "$ARTISAN_RUN_DIR/prompts/$key.criteria.json" >"$ARTISAN_RESULT_FILE"
[ -z "${VERIFIER_HANG:-}" ] || hang
EOF
}

# The orchestrator's loop, as references/orchestrator.md tells the real one.
# ORCH_STOP=returned stops once the workers are back (nothing verified);
# ORCH_STOP=verified verifies but merges nothing; ORCH_STOP=fail ends at once,
# without the completion line.
write_orchestrator_script() {
  export FAKE_CLAUDE_SCRIPT_ORCHESTRATOR="$TEST_TMPDIR/orchestrator.sh"
  cat >"$FAKE_CLAUDE_SCRIPT_ORCHESTRATOR" <<EOF
set -euo pipefail
[ "\${ORCH_STOP:-}" != fail ] || exit 1
# ORCH_STOP=mid-dispatch runs the file ORCH_MID_DISPATCH names and ends at once.
if [ "\${ORCH_STOP:-}" = mid-dispatch ]; then . "\$ORCH_MID_DISPATCH"; exit 1; fi
S="$SCRIPTS"
R="\$ARTISAN_RUN_DIR"
inflight() { jq '[.tickets[] | select(.status == "in_flight")] | length' "\$R/state.json"; }
# SNAP_DIR: keep a copy of the run status file after each step (#192).
# With a fake clock (lib.sh), the wall clock steps back after each copy (#872).
snap() {
  [ -z "\${SNAP_DIR:-}" ] || cp "\$R/status.json" "\$SNAP_DIR/\$(ls "\$SNAP_DIR" | wc -l | tr -d ' ').\$1.json"
  [ -z "\${FAKE_CLOCK_STEP_BACK:-}" ] || "\$FAKE_CLOCK_STEP_BACK"
}
# A fresh verifier per returned ticket; only its one-line verdict is read.
verify() {
  local rc=
  "\$S/verify.sh" start "\$R" "\$1" >/dev/null || return 1
  while :; do
    rc=0
    "\$S/verify.sh" judge "\$R" "\$1" >>"\$R/../verdicts" 2>/dev/null || rc=\$?
    case \$rc in
      0) return 0 ;;
      8) sleep 0.2 ;;
      14) "\$S/verify.sh" start "\$R" "\$1" >/dev/null || return 1 ;;
      *) return 1 ;;
    esac
  done
}
# ORCH_BEFORE names a file sourced first; a failed dispatch is then passed over.
[ -z "\${ORCH_BEFORE:-}" ] || . "\$ORCH_BEFORE"
for t in \$("\$S/reconcile.sh" "\$R"); do "\$S/wave.sh" dispatch "\$R" "\$t" >/dev/null || [ -n "\${ORCH_BEFORE:-}" ]; done
snap dispatch
while [ "\$(inflight)" -gt 0 ]; do
  "\$S/wait-any.sh" "\$R" --timeout 5 >/dev/null || true
  "\$S/sweep.sh" "\$R"
done
snap returned
[ -z "\${ORCH_PARK_CI:-}" ] || "\$S/state.sh" update "\$R" '.ci_park = {ticket: "1", why: "test park"}' >/dev/null
if [ "\${ORCH_STOP:-}" = returned ]; then "\$S/wave.sh" report "\$R" >"\$ARTISAN_RESULT_FILE"; exit 0; fi
for t in \$(jq -r '.tickets | to_entries[] | select(.value.status == "returned") | .key' "\$R/state.json"); do
  n=\$(jq -r --arg t "\$t" '.tickets[\$t].attempts' "\$R/state.json")
  while [ "\$("\$S/classify-worker.sh" "\$R" "\$t" "\$n")" = "running -" ]; do sleep 0.2; done
  if [ "\${ORCH_STOP:-}" = verified ]; then verify "\$t" || true; continue; fi
  if verify "\$t" && snap verified && "\$S/wave.sh" merge "\$R" "\$t"; then
    snap merged; "\$S/wave.sh" close "\$R" "\$t"; snap closed
  fi
done
"\$S/wave.sh" report "\$R" >"\$ARTISAN_RESULT_FILE"
EOF
}

wait_for() { # path [seconds]
  local i=0 limit=$((${2:-30} * 10))
  while [ ! -e "$1" ]; do
    i=$((i + 1))
    [ "$i" -le "$limit" ] || fail "timed out waiting for $1"
    sleep 0.1
  done
}

# wait_for_runner_gone <id>.<attempt>: its exit record is written and its
# runner, which judges an orchestrator's exit in its exit hook, has exited.
wait_for_runner_gone() {
  local i=0 pid=""
  wait_for "$RUN_DIR/results/$1.exit.json" 60
  pid=$(cat "$RUN_DIR/workers/$1/runner.pid")
  while state_pid_alive "$pid"; do
    i=$((i + 1))
    [ "$i" -le 300 ] || fail "runner $pid of $1 never exited"
    sleep 0.1
  done
}

ORCH_EXIT=
start_and_launch() {
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >"$TEST_TMPDIR/start.out"
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >"$TEST_TMPDIR/launch.out"
  ORCH_EXIT="$RUN_DIR/results/orchestrator-w1.1.exit.json"
}

# #312: the orchestrator's deadline carries the merge gate's time for every
# merge still to make. Read from the orchestrator's exit record.
orch_deadline() {
  wait_for "$ORCH_EXIT" 60
  jq -r '.deadline_seconds' "$ORCH_EXIT"
}

test_launch_adds_a_stated_default_of_gate_minutes_per_merge_to_the_deadline() {
  setup_wave '["1","2"]'
  start_and_launch
  # Longest worker deadline (120) + 1800 + 10 min x 2 tickets.
  assert_eq $((120 + 1800 + 10 * 60 * 2)) "$(orch_deadline)"
}

test_launch_sizes_the_deadline_from_the_slowest_measured_ci_gate() {
  setup_wave '["1","2","3"]'
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  jq -n '{databaseId: 1, workflowName: "ci.yml", status: "completed", conclusion: "success",
          createdAt: "2026-11-13T10:00:00Z", updatedAt: "2026-11-13T10:04:00Z"}' >"$FAKE_GH_DIR/run-1.json"
  jq -n '{databaseId: 2, workflowName: "ci.yml", status: "completed", conclusion: "success",
          createdAt: "2026-11-13T11:00:00Z", updatedAt: "2026-11-13T11:10:00Z"}' >"$FAKE_GH_DIR/run-2.json"
  printf '{"merge_gate": "ci"}' >"$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate = {workflow: "ci.yml", timeout_minutes: 30}' >/dev/null
  start_and_launch
  assert_eq $((120 + 1800 + 10 * 60 * 3)) "$(orch_deadline)" "slowest measured gate (10 min, not the 7 min mean) x 3 merges"
}

test_launch_leaves_a_deadline_the_plan_sets_alone() {
  setup_wave '["1","2"]'
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.orchestrator.deadline_seconds = 777' >/dev/null
  start_and_launch
  assert_eq 777 "$(orch_deadline)"
}

test_launch_stops_with_its_own_exit_when_the_runs_base_is_not_in_main() {
  setup_wave
  local wt=
  wt=$("$SCRIPTS/wave.sh" start "$RUN_DIR")
  echo only-here >"$wt/only-here.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "only in the run"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.integration.base = $b' --arg b "$(git -C "$wt" rev-parse HEAD)" >/dev/null
  mkdir -p "$PROJECT/.artisan-agent"
  echo '{"id":"p","key":"k","value":"v","strict":1}' >"$PROJECT/.artisan-agent/guardrails.jsonl"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "main changes a guardrail"
  assert_status 21 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
  assert_eq "guardrail-base waiting" "$(jq -r '.decisions[0] | "\(.reason) \(.status)"' "$RUN_DIR/state.json")"
  assert_eq 0 "$(jq '.orchestrators // [] | length' "$RUN_DIR/state.json")"
  "$SCRIPTS/state.sh" decide "$RUN_DIR" 1 halt >/dev/null
  assert_status 12 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
}

# #438: the worker's brief names the machine it runs on, and on the suite host
# says there is no ssh hop for the full suite.
suite_host_is() { # name: this machine's suite_host
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  jq --arg h "$1" '.suite_host = $h' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

test_the_worker_brief_with_no_suite_host_names_none() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  if grep -qiE 'suite host is|suite-box' "$RUN_DIR/prompts/1.1.md"; then fail "the brief names a suite host with none set"; fi
}

test_the_worker_brief_names_the_machine_and_says_no_ssh_on_the_suite_host() {
  setup_wave
  suite_host_is suite-box
  ARTISAN_SUITE_HOST_NAMES=suite-box start_and_launch
  wait_for "$ORCH_EXIT" 60
  local me=
  me=$(hostname -s 2>/dev/null || hostname)
  assert_contains "$(cat "$RUN_DIR/prompts/1.1.md")" "- Machine: you are on $me, which is the suite host (suite-box). There is no ssh hop"
}

test_the_worker_brief_off_the_suite_host_names_the_machine_and_the_host() {
  setup_wave
  suite_host_is suite-box
  ARTISAN_SUITE_HOST_NAMES=not-it start_and_launch
  wait_for "$ORCH_EXIT" 60
  local me=
  me=$(hostname -s 2>/dev/null || hostname)
  assert_contains "$(cat "$RUN_DIR/prompts/1.1.md")" "- Machine: you are on $me; the suite host is suite-box, reached over ssh"
}

# #476: the brief forbids merging and pushing, except worker-ci.sh for a check
# that never runs locally.
test_the_worker_brief_allows_only_worker_ci_to_push() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local brief=
  brief=$(cat "$RUN_DIR/prompts/1.1.md")
  assert_contains "$brief" "Do not close the ticket, edit the tracker or merge."
  assert_contains "$brief" "before hand-in, merge the current integration branch (run/r1) into your branch if it moved since your base"
  assert_contains "$brief" "worker-ci.sh"
  assert_contains "$brief" "needs something your machine lacks"
  assert_contains "$brief" "Make no other push"
}

# #476: a project with a runs_locally: never check gets that check named in the brief.
test_the_worker_brief_names_a_check_that_never_runs_locally() {
  setup_wave
  cat >"$PROJECT/CODING_STANDARDS.md" <<'MD'
# Coding standards

## Checks

- `./unit.sh`: proven to fail on 2026-11-01, breaking: flipped an assertion
- `./e2e.sh`: proven to fail on 2026-11-01, breaking: a wrong label (runs_locally: never)
MD
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "checks"
  export ARTISAN_MERGE_GATE=ci ARTISAN_HOST_OS=linux
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local brief=
  brief=$(cat "$RUN_DIR/prompts/1.1.md")
  assert_contains "$brief" "worker-ci.sh run"
  assert_contains "$brief" "  - ./e2e.sh"
  assert_not_contains "$brief" "  - ./unit.sh"
}

test_a_one_ticket_run_ends_merged_green_and_closed() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local wt= ib= tip=
  wt=$(cat "$TEST_TMPDIR/start.out")
  assert_eq "$TEST_TMPDIR/project-wt/run-r1" "$wt" "the run's own integration worktree"
  # The orchestrator completed and wrote its wave report.
  assert_eq "completed -" "$("$SCRIPTS/classify-worker.sh" "$RUN_DIR" orchestrator-w1 1)"
  assert_eq merged "$(jq -r '.tickets[0].status' "$RUN_DIR/results/orchestrator-w1.1.result.json")"
  # Launching read the guardrail sources: main's commit and the plugin version are recorded.
  assert_eq "$MAIN_HEAD" "$(state_get '.waves[0].guardrails.product')"
  assert_eq "$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")" "$(state_get '.waves[0].plugin_version')"
  assert_contains "$(cat "$RUN_DIR/prompts/1.1.md")" "guardrails.sh resolve --run-dir"
  # Merged --no-ff: the merge commit's second parent is the worker's tip.
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  assert_eq "$(git -C "$PROJECT" rev-parse agent/1)" "$(git -C "$PROJECT" rev-parse "$tip^2")"
  assert_eq "$tip" "$(state_get '.tickets["1"].merge_commit')"
  # The suite is green on the integration branch.
  (cd "$wt" && sh check.sh >/dev/null) || fail "suite red on the integration branch"
  assert_eq true "$(state_get '.tickets["1"].suite.passed')"
  # Closed on the tracker, with the evidence posted and the met criterion ticked.
  assert_eq closed "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-1.md")" "| hello.txt exists | yes | sh check.sh: suite ok |"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [x] hello.txt exists"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [x] It says hi"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [ ] not a criterion"
  # The worker's worktree is gone; the main checkout never moved or changed.
  [ ! -d "$TEST_TMPDIR/project-wt/r1-1.1" ] || fail "worker worktree left behind"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse HEAD)" "main checkout's HEAD"
  assert_eq main "$(git -C "$PROJECT" symbolic-ref --short HEAD)"
  assert_eq "" "$(git -C "$PROJECT" status --porcelain)" "main checkout is clean"
  # Each stage that ran left its seconds on the ticket, and status shows them (#549).
  assert_eq true "$(state_get '.tickets["1"].stage_seconds["1"]
    | [.worker_build, .verifier, .merge_gate] | all(type == "number" and . >= 0)')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "| Ticket | Attempt | Worker build | Hand-in checks | Worker CI | Verifier | Merge gate |"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "| #1 | 1 |"
}

# Every headless session starts with headless_args (#187): dontAsk and its
# allowlist, never acceptEdits, so a tool outside it is denied, never asked.
test_orchestrator_worker_and_verifier_start_in_dont_ask_mode() {
  setup_wave
  export FAKE_CLAUDE_ARGS_DIR="$TEST_TMPDIR/args"
  mkdir -p "$FAKE_CLAUDE_ARGS_DIR"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local role= args=
  for role in orchestrator worker verifier; do
    [ -f "$FAKE_CLAUDE_ARGS_DIR/$role.args" ] || fail "no $role session started"
    args=$(cat "$FAKE_CLAUDE_ARGS_DIR/$role.args")
    assert_contains "$args" "[--permission-mode]
[dontAsk]
[--allowedTools]
["
    case "$args" in *acceptEdits*) fail "the $role still starts in acceptEdits" ;; esac
  done
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/worker.args")" "[Bash,Read,Write,Edit,Glob,Grep,Skill,Agent]"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/verifier.args")" "[Bash,Read,Write,Glob,Grep]"
}

# --- session names (#189) ---

test_sessions_are_named_by_repo_wave_and_plan_and_workers_keep_theirs() {
  setup_wave
  jq '.plan.plans = [{number: 7, title: "Plan: Contract integration"}]' "$RUN_DIR/state.json" >"$TEST_TMPDIR/s" \
    && mv "$TEST_TMPDIR/s" "$RUN_DIR/state.json"
  export FAKE_CLAUDE_ARGS_DIR="$TEST_TMPDIR/args"
  mkdir -p "$FAKE_CLAUDE_ARGS_DIR"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/orchestrator.args")" "[--name]
[sample · Wave 1 · Contract integration]"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/verifier.args")" "[--name]
[Verify #1 · sample · Wave 1]"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/worker.args")" "[--name]
[worker-1]"
  assert_eq "Wave 1 of sample run r1 (Contract integration): you are its orchestrator. Follow" \
    "$(head -1 "$RUN_DIR/prompts/orchestrator-w1.1.md" | sed 's/ Follow .*/ Follow/')"
  assert_eq "sample · Wave 1 · Contract integration" "$(state_get '.orchestrators[0].name')"
  assert_eq "sample · Wave 1 · Contract integration" "$(jq -r .name "$ORCH_EXIT")"
  assert_eq "Verify #1 · sample · Wave 1" "$(state_get '.tickets["1"].verifications[0].name')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" | head -1)" 'as "sample · Wave 1 · Contract integration"'
}

test_a_resumed_orchestrator_is_named_as_resumed() {
  setup_wave
  export FAKE_CLAUDE_ARGS_DIR="$TEST_TMPDIR/args" ORCH_STOP=fail
  mkdir -p "$FAKE_CLAUDE_ARGS_DIR"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" --resume >"$TEST_TMPDIR/launch2.out"
  wait_for "$RUN_DIR/results/orchestrator-w1.2.exit.json" 60
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS_DIR/orchestrator.args")" "[--name]
[sample · Wave 1 · run r1 (resumed)]"
  assert_eq "sample · Wave 1 · run r1 (resumed)" "$(state_get '.orchestrators[1].name')"
}

# The names from the run state alone: lib/wave-lib.sh, on a state file.
session_names() { # state-json wave suffix
  printf '%s' "$1" >"$TEST_TMPDIR/names.json"
  ( . "$PLUGIN_ROOT/scripts/lib/wave-lib.sh"
    FILE="$TEST_TMPDIR/names.json"
    orchestrator_name "$2" "$3"; run_label; verifier_name 5 )
}

test_a_name_falls_back_to_the_spec_then_the_run_and_counts_further_plans() {
  local out=""
  out=$(session_names '{"run_id":"1038","repo":"me/claudia-kerman","plan":{"plans":[{"number":3,"title":"Plan: Contract integration"},{"number":4,"title":"Plan: Later"}],"spec":{"title":"Contracts"}},"tickets":{"5":{"wave":3}}}' 3 "")
  assert_eq "claudia-kerman · Wave 3 · Contract integration +1
claudia-kerman run 1038 (Contract integration +1)
Verify #5 · claudia-kerman · Wave 3" "$out"
  out=$(session_names '{"run_id":"1038","repo":"me/claudia-kerman","plan":{"plans":[],"spec":{"number":9,"title":"Contracts"}}}' 3 "")
  assert_eq "claudia-kerman · Wave 3 · Contracts" "$(head -1 <<<"$out")"
  out=$(session_names '{"run_id":"1038","repo":"me/claudia-kerman","plan":{}}' 2 " (handoff 1)")
  assert_eq "claudia-kerman · Wave 2 · run 1038 (handoff 1)" "$(head -1 <<<"$out")"
  assert_eq "claudia-kerman run 1038" "$(sed -n 2p <<<"$out")" "no title: the prompt names the run once"
}

test_a_long_title_is_cut_at_a_word_boundary_to_sixty_characters() {
  local out="" name=""
  out=$(session_names '{"run_id":"1","repo":"me/claudia-kerman","plan":{"plans":[{"title":"Plan: Contract integration with the career mode and its many reputation rules"},{"title":"B"}]}}' 12 " (resumed)")
  name=$(head -1 <<<"$out")
  assert_eq "claudia-kerman · Wave 12 · Contract integration +1 (resumed)" "$name"
  [ "$(printf '%s' "$name" | jq -Rr length)" -le 60 ] || fail "longer than 60 characters: $name"
  # A repo name that leaves the title no room: the whole name is cut instead.
  out=$(session_names '{"run_id":"1","repo":"me/an-extremely-long-repository-name-for-the-panel","plan":{"plans":[{"title":"Plan: Contracts"}]}}' 3 " (resumed)")
  name=$(head -1 <<<"$out")
  assert_eq "an-extremely-long-repository-name-for-the-panel · Wave 3" "$name"
}

test_a_worker_that_paraphrases_every_criterion_still_closes_the_ticket_ticked() {
  setup_wave
  export WORKER_PARAPHRASE=1
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq closed "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")"
  assert_eq "hello.txt exists|true It says hi|true" \
    "$(state_get '[.tickets["1"].evidence.acceptance[] | "\(.criterion)|\(.claimed)"] | join(" ")')" "claims follow the ticket's wording by position"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [x] hello.txt exists"
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [x] It says hi"
}

# #215: criteria in the triage comment are ticked there; the body is left alone.
test_close_ticks_the_met_criteria_in_the_triage_comment_they_live_in() {
  setup_wave
  jq '.body = "## What\nno checkboxes"' "$FAKE_GH_DIR/issue-1.json" >"$FAKE_GH_DIR/t" && mv "$FAKE_GH_DIR/t" "$FAKE_GH_DIR/issue-1.json"
  printf '%s' $'> *This was generated by AI during triage.*\n\n## Agent Brief\n\n**Acceptance criteria:**\n- [ ] hello.txt exists\n- [ ] It says hi\n\n**Out of scope:**\n- goodbye' \
    >"$FAKE_GH_DIR/comments-1.md"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq closed "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")"
  assert_eq $'> *This was generated by AI during triage.*\n\n## Agent Brief\n\n**Acceptance criteria:**\n- [x] hello.txt exists\n- [x] It says hi\n\n**Out of scope:**\n- goodbye' \
    "$(jq -Rrs 'split("\n---\n")[0]' "$FAKE_GH_DIR/comments-1.md")"
  assert_eq "## What"$'\n'"no checkboxes" "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "the body is untouched"
}

test_the_state_file_logs_each_event_in_order() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq "integration orchestrator dispatch result verify verified merge-gate merge closed" \
    "$(state_get '[.events[].event] | join(" ")')"
  assert_eq "1 2 3 4 5 6 7 8 9" "$(state_get '[.events[].seq | tostring] | join(" ")')"
}

test_the_chat_learns_of_completion_from_the_exit_record_and_sweep_alone() {
  setup_wave
  export WORKER_SLEEP=3
  start_and_launch
  # While the wave runs, the orchestrator's runner holds the state lock.
  local runner=
  runner=$(awk '{print $3}' "$TEST_TMPDIR/launch.out")
  assert_eq "$runner" "$(readlink "$RUN_DIR/state.lock")" "the orchestrator holds the lock"
  local out=
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "orchestrator: running -"
  assert_contains "$out" "next: wait"
  wait_for "$ORCH_EXIT" 60
  # No message, no notification: only the files.
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "orchestrator: completed - (wave 1, attempt 1"
  assert_contains "$out" "next: done"
  assert_contains "$out" "run the end gate: end-gate.sh open $RUN_DIR"
  assert_contains "$out" "| Ticket | Wave | Model | Status |"
  assert_contains "$out" "| #1 (Add hello) | 1 | claude-sonnet-5-5 | merged as "
  assert_eq "$CHAT" "$(readlink "$RUN_DIR/state.lock")" "the chat holds the lock between waves"
}

test_killing_the_launching_process_stops_neither_orchestrator_nor_worker() {
  setup_wave
  export WORKER_SLEEP=3
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  # The chat: a shell in its own process group that launches and lingers.
  set -m
  bash -c '"$1" launch "$2" >"$3"; sleep 60' _ "$SCRIPTS/wave.sh" "$RUN_DIR" "$TEST_TMPDIR/launch.out" &
  local chat=$!
  set +m
  wait_for "$RUN_DIR/workers/1.1/runner.pid" 30
  kill -HUP "-$chat" 2>/dev/null || true
  kill -KILL "-$chat" 2>/dev/null || true
  wait "$chat" 2>/dev/null || true
  local orch=
  orch=$(cat "$RUN_DIR/workers/orchestrator-w1.1/runner.pid")
  state_pid_alive "$orch" || fail "the orchestrator died with the chat"
  wait_for "$RUN_DIR/results/orchestrator-w1.1.exit.json" 60
  assert_eq "completed -" "$("$SCRIPTS/classify-worker.sh" "$RUN_DIR" orchestrator-w1 1)"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  # The orchestrator exited after writing state and judging its exit (#184):
  # its lock is stale, not held.
  wait_for_runner_gone orchestrator-w1.1
  assert_eq true "$(state_get '.orchestrators[0].exit.clean')"
}

test_a_ticket_whose_blocker_is_not_merged_is_refused_at_dispatch() {
  setup_wave '["1","2"]'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export ARTISAN_WRITER_PID=$CHAT
  # 1 reported complete, but nothing is merged.
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].status = "returned"'
  local status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 5 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "blocker #1 is not merged into run/r1"
  [ ! -e "$RUN_DIR/workers/2.1" ] || fail "a worker was launched"
  assert_eq queued "$(state_get '.tickets["2"].status')"
  # A merge commit recorded but not on the integration branch is not merged work.
  "$SCRIPTS/state.sh" merge "$RUN_DIR" 1 "$MAIN_HEAD"
  git_quiet -C "$PROJECT" branch -f side main
  git_quiet -C "$PROJECT" checkout side
  git_quiet -C "$PROJECT" commit --allow-empty -m "elsewhere"
  "$SCRIPTS/state.sh" merge "$RUN_DIR" 1 "$(git -C "$PROJECT" rev-parse side)"
  git_quiet -C "$PROJECT" checkout main
  assert_status 5 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2
}

test_a_blocker_set_in_the_run_state_holds_dispatch_and_status_names_its_source() {
  setup_wave '["1","2"]'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export ARTISAN_WRITER_PID=$CHAT
  # No tracker edge; the run state says 1 blocks 2 (#470).
  echo '[]' >"$FAKE_GH_DIR/blocked_by-2.json"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["2"].blocked_by = ["1"]'
  local status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 5 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "blocker #1 (from the run state) is not merged into run/r1"
  [ ! -e "$RUN_DIR/workers/2.1" ] || fail "a worker was launched"
  assert_eq queued "$(state_get '.tickets["2"].status')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR" 2>&1)" "queued: waiting on #1 (from the run state)"
}

test_a_blocker_outside_the_run_must_be_closed() {
  setup_wave '["2"]'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  assert_status 5 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2
  jq '.state = "closed"' "$FAKE_GH_DIR/issue-1.json" >"$TEST_TMPDIR/i" && mv "$TEST_TMPDIR/i" "$FAKE_GH_DIR/issue-1.json"
  export FAKE_CLAUDE_MODE=complete
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 2 >/dev/null
  assert_eq in_flight "$(state_get '.tickets["2"].status')"
  assert_eq "$(git -C "$PROJECT" rev-parse run/r1)" "$(state_get '.tickets["2"].base')" "branched from the integration tip"
}

test_a_red_suite_after_merging_blocks_the_ticket_and_undoes_the_merge() {
  setup_wave
  export WORKER_FILE=BROKEN
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "suite failed"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "integration branch back where it was"
  assert_eq exception "$(state_get '.decisions[0].kind')"
  assert_eq open "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")" "never closed"
  local out=
  # The red check raises an exception gate, and the run parks on it (#70).
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: parked"
  assert_contains "$out" "check won't go green"
  assert_contains "$out" "| Decision | Ticket | Question |"
}

# #575: the run's record of a local gate names the checks it left out. The
# worker records the checks, so the verifier (which reads the integration
# worktree) has none and only the merge gate meets them.
test_a_local_gate_records_the_checks_it_left_out() {
  setup_wave
  export WORKER_FILE=CODING_STANDARDS.md
  export WORKER_TEXT='## Checks

- `sh check.sh`: x
- `false`: x (needs: ci)'
  jq '.plan.suite_command = "( sh check.sh ) && ( false )"' "$RUN_DIR/state.json" >"$TEST_TMPDIR/state" && cp "$TEST_TMPDIR/state" "$RUN_DIR/state.json"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq '["false"]' "$(state_get '[.tickets["1"].suite.left_out[]?.command] | tojson')" "$(state_get '.tickets["1"] | {status, blocked_reason, suite} | tojson')"
}

# #269: a sibling's change lands on the integration branch mid-ticket. A
# worker that hands in without merging it goes red at the merge gate; one
# that merges it, reruns the suite and fixes the break passes.
test_a_worker_that_did_not_merge_a_siblings_change_goes_red_at_the_merge_gate() {
  setup_wave
  export WORKER_SIBLING=1
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "suite failed"
  assert_eq null "$(jq -c '.integration_merge // null' "$RUN_DIR/results/1.1.result.json")"
}

# #573: the gate merged #2, then undid it; #1's worker had merged the
# integration branch in between, so #1's branch carries #2's merge commit.
# The gate refuses #1 with a decision, and #2's commits stay out.
test_a_branch_carrying_an_undone_merge_is_refused_with_a_decision() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local iwt= undone=
  iwt=$(state_get '.integration.worktree')
  git_quiet -C "$iwt" checkout -q -b side2
  echo bye >"$iwt/goodbye.txt"
  git_quiet -C "$iwt" add -A
  git_quiet -C "$iwt" commit -q -m "worker 2"
  git_quiet -C "$iwt" checkout -q run/r1
  git_quiet -C "$iwt" merge -q --no-ff -m "Merge #2 (Add goodbye) into run/r1" side2
  undone=$(git -C "$iwt" rev-parse HEAD)
  git_quiet -C "$iwt" reset -q --hard HEAD^1
  export WORKER_CARRY=$undone
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >/dev/null
  local pre= status=0
  pre=$(git -C "$PROJECT" rev-parse run/r1)
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || status=$?
  assert_eq 6 "$status" "$(cat "$TEST_TMPDIR/merge.err")"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "#2"
  assert_eq "$pre" "$(git -C "$PROJECT" rev-parse run/r1)" "nothing merged"
  git -C "$PROJECT" merge-base --is-ancestor "$undone" run/r1 && fail "#2's undone merge came back"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "undone merge of #2"
  assert_eq exception "$(state_get '.decisions[-1].kind')"
  assert_eq 1 "$(state_get '.decisions[-1].ticket')"
}

# A merge commit dropped for one remade on the same branch tip (a merge batch
# rebuilt after a red split, a retried gate) undid no work: a branch carrying
# the dropped commit merges.
test_a_branch_carrying_a_merge_commit_since_remade_merges() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local iwt= dropped=
  iwt=$(state_get '.integration.worktree')
  git_quiet -C "$iwt" checkout -q -b side2
  echo bye >"$iwt/goodbye.txt"
  git_quiet -C "$iwt" add -A
  git_quiet -C "$iwt" commit -q -m "worker 2"
  git_quiet -C "$iwt" checkout -q run/r1
  git_quiet -C "$iwt" merge -q --no-ff -m "Merge #2 (Add goodbye) into run/r1" side2
  dropped=$(git -C "$iwt" rev-parse HEAD)
  git_quiet -C "$iwt" reset -q --hard HEAD^1
  git_quiet -C "$iwt" merge -q --no-ff -m "Merge #2 (Add goodbye) into run/r1 again" side2
  export WORKER_CARRY=$dropped
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >/dev/null
  local status=0
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || status=$?
  assert_eq 0 "$status" "$(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
}

test_a_worker_that_merged_a_siblings_change_passes_the_merge_gate() {
  setup_wave
  export WORKER_SIBLING=1 WORKER_MERGE=1
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq true "$(state_get '.tickets["1"].suite.passed')"
  local sibling=
  sibling=$(git -C "$PROJECT" rev-parse "run/r1^1")
  assert_eq "run/r1 $sibling" "$(jq -r '.integration_merge | "\(.branch) \(.commit)"' "$RUN_DIR/results/1.1.result.json")"
  assert_eq "$sibling" "$(state_get '.tickets["1"].evidence.integration.merged')"
  assert_eq true "$(state_get '.tickets["1"].evidence.integration.current')"
}

test_a_second_orchestrator_is_refused_while_one_runs() {
  setup_wave
  export WORKER_SLEEP=3
  start_and_launch
  assert_status 3 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
  wait_for "$ORCH_EXIT" 60
}

test_the_next_orchestrator_takes_the_next_wave() {
  setup_wave '["1","2"]'
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: launch"
  export WORKER_FILE=goodbye.txt
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >"$TEST_TMPDIR/launch2.out"
  assert_eq orchestrator-w2 "$(awk '{print $1}' "$TEST_TMPDIR/launch2.out")"
  wait_for "$RUN_DIR/results/orchestrator-w2.1.exit.json" 60
  assert_eq merged "$(state_get '.tickets["2"].status')"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: done"
  assert_eq "2" "$(state_get '.waves | length')"
}

test_dispatch_never_exceeds_max_agents() {
  setup_wave '["1","2"]'
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.max_agents = 1 | .tickets["2"].status = "in_flight"'
  assert_status 9 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1
}

test_tick_criteria_ticks_only_met_criteria() {
  printf '{"acceptance":[{"criterion":"Adds  a thing","met":true},{"criterion":"Other","met":false}]}' >"$TEST_TMPDIR/r.json"
  local out=
  out=$(printf -- '- [ ] adds a thing\n- [ ] Other\n- [ ] Unrelated' | python3 -I "$PLUGIN_ROOT/scripts/lib/criteria.py" tick "$TEST_TMPDIR/r.json")
  assert_eq "- [x] adds a thing
- [ ] Other
- [ ] Unrelated" "$out"
}

test_costs_come_from_each_session_once_it_has_ended() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  "$SCRIPTS/wave.sh" status "$RUN_DIR" >/dev/null
  # The fake claude reports $0.01 per session: one worker and its verifier
  # (the ticket's cost), one orchestrator.
  assert_eq 0.02 "$(state_get '.tickets["1"].cost_usd')"
  assert_eq 0.01 "$(state_get '.tickets["1"].attempt_costs["verify.1"]')"
  assert_eq 0.01 "$(state_get '.costs.orchestrator_usd')"
  "$SCRIPTS/wave.sh" status "$RUN_DIR" >/dev/null
  assert_eq 0.03 "$(state_get '.costs.total_usd')" "counted once"
}

test_a_repo_that_is_not_owner_and_name_is_refused_at_start() {
  setup_wave
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.repo = "/tmp/sample"'
  local status=0
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "must be owner/name"
}

# #377: with an origin, start fetches the default branch and cuts the
# integration branch from origin/<it>, never a lagging local branch.
# seed_origin_ahead: a bare origin whose main is a commit ahead of local main.
seed_origin_ahead() {
  setup_wave
  O="$TEST_TMPDIR/origin.git"
  git_quiet clone -q --bare "$PROJECT" "$O"
  git -C "$PROJECT" remote add origin "$O"
  git_quiet -C "$PROJECT" fetch -q origin
  local c="$TEST_TMPDIR/pusher"
  git_quiet clone -q "$O" "$c"
  echo prod >"$c/prod.txt"
  git_quiet -C "$c" add -A
  git_quiet -C "$c" -c user.name=t -c user.email=t@t commit -m prod
  git_quiet -C "$c" push -q origin HEAD
  ORIGIN_TIP=$(git -C "$c" rev-parse HEAD)
}

test_start_with_an_origin_cuts_from_the_fetched_default_branch() {
  seed_origin_ahead
  local local_main=
  local_main=$(git -C "$PROJECT" rev-parse HEAD)
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  assert_eq "$ORIGIN_TIP" "$(git -C "$PROJECT" rev-parse run/r1)"
  assert_eq "$ORIGIN_TIP" "$(state_get '.integration.base')"
  assert_eq "$local_main" "$(git -C "$PROJECT" rev-parse HEAD)" "start moved the main checkout"
}

test_start_cuts_from_the_origins_default_branch_not_the_checked_out_one() {
  seed_origin_ahead
  local def=
  def=$(git -C "$PROJECT" rev-parse --abbrev-ref HEAD)
  git_quiet -C "$PROJECT" remote set-head origin "$def"
  git_quiet -C "$PROJECT" checkout -q -b feature-x
  echo wip >"$PROJECT/wip.txt"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m wip
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  assert_eq "$ORIGIN_TIP" "$(git -C "$PROJECT" rev-parse run/r1)"
}

test_start_without_an_origin_cuts_from_the_local_branch() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)"
}

test_start_with_an_explicit_base_ignores_the_origin() {
  seed_origin_ahead
  local explicit=
  explicit=$(git -C "$PROJECT" rev-parse HEAD~1)
  "$SCRIPTS/wave.sh" start "$RUN_DIR" --base "$explicit" >/dev/null
  assert_eq "$explicit" "$(git -C "$PROJECT" rev-parse run/r1)"
}

test_start_refuses_when_the_fetch_fails_naming_the_remote() {
  seed_origin_ahead
  git -C "$PROJECT" remote set-url origin "$TEST_TMPDIR/gone.git"
  local status=0
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "could not fetch origin"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "gone.git"
  git -C "$PROJECT" rev-parse -q --verify refs/heads/run/r1 >/dev/null && fail "a branch was made"
  return 0
}

# A blocked worker's uncommitted work does not block its retry (#982).
test_a_retry_after_a_blocked_worker_commits_its_uncommitted_work() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export WORKER_SLEEP=30
  local wt= status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wt=$(state_get '.tickets["1"].worktree')
  kill_test_processes
  echo half >"$wt/half.txt"
  # A hook that rejects half-finished work must not block the retry either.
  printf '#!/bin/sh\n[ ! -e half.txt ]\n' >"$PROJECT/.git/hooks/pre-commit"
  chmod +x "$PROJECT/.git/hooks/pre-commit"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].status = "returned"'
  "$SCRIPTS/wave.sh" block "$RUN_DIR" 1 "the worker ended blocked"
  "$SCRIPTS/lever.sh" decide "$RUN_DIR" 1 retry --note "Carry on" >/dev/null
  export WORKER_SLEEP=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 0 "$status" "$(cat "$TEST_TMPDIR/err")"
  assert_eq half "$(git -C "$PROJECT" show agent/1:half.txt)"
  assert_eq wip-commit "$(state_get '[.events[] | select(.event == "wip-commit")] | last | .event')"
}

# Off the branch, a WIP commit would go with the worktree (#982).
test_a_retry_leaves_a_detached_worktree_with_uncommitted_work_in_place() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export WORKER_SLEEP=30
  local wt= status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wt=$(state_get '.tickets["1"].worktree')
  kill_test_processes
  git_quiet -C "$wt" checkout --detach
  echo half >"$wt/half.txt"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].status = "queued"'
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>&1 || status=$?
  assert_eq 6 "$status"
  assert_eq half "$(cat "$wt/half.txt")"
}

test_blocking_a_returned_ticket_queues_a_decision_and_logs_it() {
  setup_wave
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].status = "returned"'
  "$SCRIPTS/wave.sh" block "$RUN_DIR" 1 "misses the expected output"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_eq exception "$(state_get '.decisions[0].kind')"
  assert_eq blocked "$(state_get '.events[-1].event')"
}

test_fractional_expected_minutes_still_dispatch_with_a_deadline() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.tickets["1"].expected.minutes = 2.5 | del(.plan.tickets["1"].caps.deadline_seconds)'
  export FAKE_CLAUDE_MODE=complete
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  assert_eq in_flight "$(state_get '.tickets["1"].status')"
  [ "$(state_get '.tickets["1"].deadline_at - .tickets["1"].dispatched_at')" -ge 299 ] || fail "deadline not twice 2.5 minutes"
}

# --- settable merge-gate poll interval (#169) ---

test_a_bad_merge_poll_interval_is_a_usage_error() {
  local out= status=0
  out=$(ARTISAN_MERGE_POLL_SECONDS=soon "$SCRIPTS/wave.sh" status "$TEST_TMPDIR/none" 2>&1) || status=$?
  assert_eq 2 "$status" "a bad ARTISAN_MERGE_POLL_SECONDS: $out"
  assert_contains "$out" "ARTISAN_MERGE_POLL_SECONDS"
}

# ---------------------------------------------- the orchestrator's exit (#171)

# The restart cap (#707), default 0, so an unclean exit opens its decision at once.
set_restart_cap() {
  "$SCRIPTS/state.sh" update "$RUN_DIR" ".plan.config.orchestrator_restarts = ${1:-0}" >/dev/null
}

# Launch wave 1, wait for its orchestrator to end, and run status once. The
# restart cap is RESTARTS, default 0, so the exit opens its decision at once.
exit_wave() {
  set_restart_cap "${RESTARTS:-0}"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
}

assert_one_exit_decision() { # cause
  assert_contains "$STATUS_OUT" "next: decide"
  assert_eq 1 "$(jq --arg c "$1" '[.decisions[] | select(.kind == "orchestrator-exit" and .cause == $c)] | length' "$RUN_DIR/state.json")"
}

# The one orchestrator-exit decision queued, with its cause and tickets, and
# its event; status says decide and names both; launch refuses (23).
assert_exit_decision() { # cause tickets-json detail-fragment
  assert_eq 1 "$(state_get '[.decisions[] | select(.kind == "orchestrator-exit")] | length')"
  assert_eq "$1" "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .cause')"
  assert_eq "$2" "$(jq -c '.decisions[] | select(.kind == "orchestrator-exit") | .tickets' "$RUN_DIR/state.json")"
  assert_eq 1 "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .wave')"
  assert_eq "$1" "$(state_get '[.events[] | select(.event == "orchestrator-exit")] | last | .cause')"
  assert_contains "$STATUS_OUT" "next: decide"
  assert_contains "$STATUS_OUT" "orchestrator-exit: $1 in wave 1"
  assert_contains "$STATUS_OUT" "$3"
  assert_contains "$STATUS_OUT" "(orchestrator-exit)"
  assert_status 23 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
  assert_eq 1 "$(state_get '.orchestrators | length')" "nothing launched"
}

test_a_zero_exit_leaving_a_ticket_without_a_verdict_queues_an_orchestrator_exit_decision() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  assert_contains "$STATUS_OUT" "orchestrator: completed"
  assert_exit_decision no-verdict '["1"]' "#1 returned, no verdict"
  # Judged once: another status queues nothing more and still says decide.
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: decide"
  assert_eq 1 "$(state_get '.decisions | length')"
}

test_a_verified_but_unmerged_ticket_counts_as_unfinished() {
  setup_wave
  export ORCH_STOP=verified
  exit_wave
  assert_eq pass "$(state_get '.tickets["1"].evidence.verdict')"
  assert_exit_decision unmerged '["1"]' "#1 verified, not merged"
}

test_error_max_turns_queues_the_decision_with_that_cause() {
  setup_wave
  export FAKE_CLAUDE_ORCHESTRATOR_END=turns
  exit_wave
  assert_contains "$STATUS_OUT" "orchestrator: failed turns"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_exit_decision error_max_turns '[]' "exit code 1"
}

test_a_budget_limit_queues_the_decision_with_that_cause() {
  setup_wave
  export FAKE_CLAUDE_ORCHESTRATOR_END=budget ORCH_STOP=verified
  exit_wave
  assert_exit_decision budget '["1"]' "#1 verified, not merged"
}

test_a_nonzero_exit_queues_the_decision_with_that_cause() {
  setup_wave
  export FAKE_CLAUDE_ORCHESTRATOR_END=nonzero
  exit_wave
  assert_exit_decision nonzero-exit '[]' "exit code 3"
}

# #707: an unclean exit relaunches the same wave without a decision, up to
# the restart cap (default 2 per wave); the exit after that opens the decision.
test_a_clean_exit_without_a_verdict_restarts_the_wave_up_to_the_cap_then_asks() {
  setup_wave
  export ORCH_STOP=returned
  start_and_launch
  local n=
  for n in 1 2; do
    wait_for_runner_gone "orchestrator-w1.$n"
    STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
    assert_contains "$STATUS_OUT" "next: launch"
    assert_contains "$STATUS_OUT" "orchestrator-restart: no-verdict in wave 1 (#1): restart $n of 2"
    assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "orchestrator-exit")] | length')" "no decision on restart $n"
    assert_eq "$n" "$(state_get '[.events[] | select(.event == "orchestrator-restart" and .wave == 1 and .cause == "no-verdict")] | length')"
    "$SCRIPTS/wave.sh" launch "$RUN_DIR" >/dev/null
    assert_eq "1 $((n + 1))" "$(state_get '.orchestrators | last | "\(.wave) \(.attempt)"')" "relaunched the same wave"
  done
  wait_for_runner_gone orchestrator-w1.3
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$STATUS_OUT" "next: decide"
  assert_contains "$STATUS_OUT" "after 2 automatic restarts"
  assert_eq no-verdict "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .cause')"
  assert_status 23 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
  # The wave report counts the restarts.
  assert_eq 2 "$("$SCRIPTS/wave.sh" report "$RUN_DIR" | jq '.restarts')"
}

test_the_restart_cap_comes_from_the_config() {
  setup_wave
  export FAKE_CLAUDE_ORCHESTRATOR_END=nonzero ORCH_STOP=returned
  RESTARTS=1 exit_wave
  assert_contains "$STATUS_OUT" "orchestrator-restart: nonzero-exit in wave 1 (#1): restart 1 of 1"
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >/dev/null
  wait_for_runner_gone orchestrator-w1.2
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_one_exit_decision nonzero-exit
}

# #909: paused with nothing in flight, the orchestrator dispatches nothing and
# exits cleanly: no restart, no decision, the ticket still queued.
test_an_orchestrator_of_a_paused_run_exits_cleanly_without_a_restart() {
  setup_wave
  printf '"$S/lever.sh" pause "$R" --why release >/dev/null\n' >"$TEST_TMPDIR/pause.sh"
  export ORCH_BEFORE="$TEST_TMPDIR/pause.sh"
  RESTARTS=2 exit_wave
  assert_contains "$STATUS_OUT" "next: parked"
  assert_contains "$STATUS_OUT" "paused: release"
  assert_eq true "$(state_get '.orchestrators | last | .exit.clean')"
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "orchestrator-restart")] | length')"
}

# #823: parked on CI with one returned ticket still without a verifier, the
# orchestrator exits cleanly (naming the park), counts no restart and leaves
# the ticket returned for the next orchestrator.
test_an_orchestrator_parked_on_ci_exits_cleanly_without_a_restart() {
  setup_wave
  export ORCH_STOP=returned ORCH_PARK_CI=1
  RESTARTS=2 exit_wave
  assert_contains "$STATUS_OUT" "next: parked"
  assert_not_contains "$STATUS_OUT" "orchestrator-restart:"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "orchestrator-exit")] | length')"
  assert_eq null "$(state_get '.restart_pending')"
  assert_eq "true ci" "$(state_get '.orchestrators | last | "\(.exit.clean) \(.exit.parked)"')"
  assert_eq returned "$(state_get '.tickets["1"].status')"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "orchestrator-restart")] | length')"
  # Cleared, the returned ticket is picked up by the next launch.
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.ci_park = null' >/dev/null
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: launch"
}

test_park_idle_names_the_returned_tickets_to_verify_once_parked() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  assert_status 1 "$SCRIPTS/wave.sh" park-idle "$RUN_DIR"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.ci_park = {ticket: "1", why: "test park"}' >/dev/null
  local out=
  out=$("$SCRIPTS/wave.sh" park-idle "$RUN_DIR")
  assert_contains "$out" "idle: parked on CI (test park); verify #1"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].status = "in_flight"' >/dev/null
  assert_status 1 "$SCRIPTS/wave.sh" park-idle "$RUN_DIR"
}

# The deadline comes once the orchestrator has reported and hangs: ALRM brings
# its runner's deadline forward, so no clock races the dispatch (#190).
test_a_deadline_queues_the_decision_with_that_cause() {
  setup_wave
  set_restart_cap
  export FAKE_CLAUDE_ORCHESTRATOR_END=hang ORCH_STOP=returned
  start_and_launch
  wait_for "$RUN_DIR/results/orchestrator-w1.1.result.json" 60
  kill -ALRM "$(cat "$RUN_DIR/workers/orchestrator-w1.1/runner.pid")"
  wait_for "$ORCH_EXIT" 60
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$STATUS_OUT" "orchestrator: failed deadline"
  assert_exit_decision deadline '["1"]' "#1 returned, no verdict"
}

# #190: an orchestrator stopped at its deadline while `wave.sh dispatch` was
# between launching a worker and recording the launch left that worker
# running unrecorded: the ticket stayed queued, so the exit decision named no
# ticket. Here the stop lands at exactly that point: the dispatch's first
# write (the ticket's wave, worktree and base) is made and the worker
# launched, and the orchestrator is gone before the launch is recorded.
test_a_worker_launched_by_an_orchestrator_stopped_mid_dispatch_is_still_named() {
  setup_wave
  set_restart_cap
  # The orchestrator's own steps, then it ends: wave.sh dispatch's first write
  # (the ticket's wave, worktree and base) and the worker's launch, and the
  # launch is never recorded.
  # The worker is still running when the orchestrator's runner judges its exit.
  export ORCH_STOP=mid-dispatch ORCH_MID_DISPATCH="$TEST_TMPDIR/mid-dispatch.sh" WORKER_SLEEP=3
  export MID_WT="$TEST_TMPDIR/project-wt/r1-1.1" MID_PROJECT="$PROJECT" MID_SCRIPTS="$SCRIPTS" \
    MID_PROMPT="$TEST_TMPDIR/prompt-1.md"
  printf 'Add hello.\n' >"$MID_PROMPT"
  cat >"$ORCH_MID_DISPATCH" <<'EOF'
base=$(git -C "$MID_PROJECT" rev-parse run/r1)
"$MID_SCRIPTS/state.sh" update "$ARTISAN_RUN_DIR" '.tickets["1"] |= (.worktree = $wt | .base = $b | .wave = 1)' \
  --arg wt "$MID_WT" --arg b "$base" >/dev/null
git -C "$MID_PROJECT" worktree add -q -b agent/1 "$MID_WT" "$base" >/dev/null 2>&1
"$MID_SCRIPTS/run-ticket.sh" --run-dir "$ARTISAN_RUN_DIR" --ticket 1 --attempt 1 --prompt-file "$MID_PROMPT" \
  --workdir "$MID_WT" --estimate-usd 0.25 --expected-minutes 5 >/dev/null
EOF
  start_and_launch
  wait_for_runner_gone orchestrator-w1.1
  # The runner judged its own exit (#184), its sweep first taking the launch in.
  assert_eq in_flight "$(state_get '.tickets["1"].status')" "the exit hook's sweep took the launched attempt in"
  assert_eq true "$(state_get '[.events[] | select(.event == "dispatch" and .ticket == "1")] | length == 1 and .[0].unrecorded')"
  assert_eq 120 "$(state_get '.tickets["1"].deadline_at - .tickets["1"].dispatched_at')" "the plan's deadline cap"
  wait_for "$RUN_DIR/results/1.1.exit.json" 60
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_eq returned "$(state_get '.tickets["1"].status')"
  assert_eq 1 "$(state_get '.tickets["1"].attempts')"
  assert_exit_decision not-completed '["1"]' "#1 in flight, no verdict"
  # Judged once: another status queues nothing more.
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: decide"
  assert_eq 1 "$(state_get '.decisions | length')"
}

# The dispatch's first write names the ticket's wave and worktree before its
# worker starts, so a stop between the launch and its record leaves a ticket
# the sweep can take in (#190).
test_a_worker_starts_with_its_wave_and_worktree_already_recorded() {
  setup_wave
  export WORKER_SEES="$TEST_TMPDIR/worker-sees.json"
  exit_wave
  assert_eq "{\"wave\":1,\"worktree\":\"$TEST_TMPDIR/project-wt/r1-1.1\"}" "$(cat "$WORKER_SEES")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
}

# #210: a dispatch stopped after `git worktree add` but before it recorded the
# worktree and launched the worker leaves this attempt's worktree, and the
# branch it made, with nothing in the state. leftover_dispatch makes that.
LEFTOVER_WT=
leftover_dispatch() {
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  LEFTOVER_WT="$TEST_TMPDIR/project-wt/r1-1.1"
  mkdir -p "$TEST_TMPDIR/project-wt"
  git -C "$PROJECT" worktree add -q -b agent/1 "$LEFTOVER_WT" run/r1 >/dev/null 2>&1
}

test_a_dispatch_picks_up_the_clean_worktree_a_stopped_dispatch_left() {
  setup_wave
  leftover_dispatch
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  assert_eq in_flight "$(state_get '.tickets["1"].status')"
  assert_eq "$LEFTOVER_WT" "$(state_get '.tickets["1"].worktree')"
  wait_for "$RUN_DIR/results/1.1.exit.json" 60
  # The worker ran in the worktree, on the branch the stopped dispatch made.
  assert_eq "hi" "$(git -C "$PROJECT" show agent/1:hello.txt)"
}

test_a_stopped_dispatchs_worktree_with_uncommitted_work_blocks_the_ticket() {
  setup_wave
  leftover_dispatch
  echo draft >"$LEFTOVER_WT/notes.txt"
  local status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 6 "$status"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "$LEFTOVER_WT"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "uncommitted work"
  assert_eq draft "$(cat "$LEFTOVER_WT/notes.txt")"
  [ ! -e "$RUN_DIR/workers/1.1" ] || fail "a worker was launched"
}

test_a_ticket_in_flight_is_refused_and_its_worktree_untouched() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export WORKER_SLEEP=3
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  local wt="" status=0
  wt=$(state_get '.tickets["1"].worktree')
  echo draft >"$wt/notes.txt"
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "in_flight, not queued"
  assert_eq in_flight "$(state_get '.tickets["1"].status')"
  assert_eq draft "$(cat "$wt/notes.txt")"
}

# The worker for this attempt was launched (its runner is alive) though the
# state never recorded it: its worktree is the sweep's to take in, not ours.
test_a_stopped_dispatchs_worktree_with_a_launched_worker_is_untouched() {
  setup_wave
  leftover_dispatch
  mkdir -p "$RUN_DIR/workers/1.1"
  echo "$CHAT" >"$RUN_DIR/workers/1.1/runner.pid"
  assert_status 8 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_eq "refs/heads/agent/1" "$(git -C "$LEFTOVER_WT" symbolic-ref HEAD)"
}

# A path in the way that isn't this ticket's worktree on its branch.
test_a_path_in_the_way_that_is_not_the_tickets_worktree_is_untouched() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local wt="$TEST_TMPDIR/project-wt/r1-1.1"
  mkdir -p "$wt"
  echo mine >"$wt/keep.txt"
  local status=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "not its worktree"
  assert_eq mine "$(cat "$wt/keep.txt")"
  # Nor a worktree of this repo on another branch.
  rm -rf "$wt"
  git -C "$PROJECT" worktree add -q -b other "$wt" run/r1 >/dev/null 2>&1
  assert_status 1 "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1
  assert_eq "refs/heads/other" "$(git -C "$wt" symbolic-ref HEAD)"
  assert_eq queued "$(state_get '.tickets["1"].status')"
}

# #977: an earlier run's agent/<t>, from another base, is moved aside by
# attempt 1. earlier_runs_branch makes it and leaves its tip in OLD_TIP.
OLD_TIP=
earlier_runs_branch() {
  local wt="$TEST_TMPDIR/earlier"
  git -C "$PROJECT" worktree add -q -b agent/1 "$wt" main >/dev/null 2>&1
  echo old >"$wt/old.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "an earlier run's work"
  OLD_TIP=$(git -C "$wt" rev-parse HEAD)
  git -C "$PROJECT" worktree remove "$wt"
}

test_attempt_1_moves_an_earlier_runs_branch_aside_and_starts_from_the_integration_tip() {
  setup_wave
  earlier_runs_branch
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local tip=""
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err"
  wait_for "$RUN_DIR/results/1.1.exit.json" 60
  assert_eq "$tip" "$(git -C "$PROJECT" rev-parse agent/1~1)" "the worker's commit sits on the integration tip"
  assert_eq "$OLD_TIP" "$(git -C "$PROJECT" rev-parse stale/agent-1-r1)"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "moved agent/1 to stale/agent-1-r1"
  assert_eq "agent/1 stale/agent-1-r1 $OLD_TIP" \
    "$(state_get '.events[] | select(.event == "branch-moved" and .ticket == "1") | "\(.from) \(.to) \(.commit)"')"
}

test_attempt_2_reuses_attempt_1s_branch() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for_runner_gone 1.1
  local first=""
  first=$(git -C "$PROJECT" rev-parse agent/1)
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"] |= (.status = "queued" | .pid = null)' >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.2.exit.json" 60
  git -C "$PROJECT" merge-base --is-ancestor "$first" agent/1 || fail "attempt 2 lost attempt 1's commit"
  assert_status 1 git -C "$PROJECT" rev-parse -q --verify refs/heads/stale/agent-1-r1
  assert_eq 0 "$(state_get '[.events[] | select(.event == "branch-moved")] | length')"
}

# #984: Claude Code's plugin commands rewrite .claude/settings.json with its
# keys reordered. The same JSON as HEAD's is not uncommitted work.
commit_settings() {
  mkdir -p "$PROJECT/.claude"
  printf '{\n  "model": "x",\n  "permissions": {"allow": ["a"], "deny": ["b"]}\n}\n' >"$PROJECT/.claude/settings.json"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "settings"
}
REORDERED_SETTINGS='{"permissions": {"deny": ["b"], "allow": ["a"]}, "model": "x"}'

# verified_ticket_1: #1 dispatched, returned and passed by its verifier.
verified_ticket_1() {
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >/dev/null
}

test_a_reordered_settings_file_is_restored_and_the_merge_goes_on() {
  setup_wave
  commit_settings
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local iwt= status=0
  iwt=$(state_get '.integration.worktree')
  verified_ticket_1
  echo "$REORDERED_SETTINGS" >"$iwt/.claude/settings.json"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >"$TEST_TMPDIR/merge.out" 2>"$TEST_TMPDIR/merge.err" || status=$?
  assert_eq 0 "$status" "$(cat "$TEST_TMPDIR/merge.err")"
  assert_eq merged "$(state_get '.tickets["1"].status')"
  assert_eq "" "$(git -C "$iwt" status --porcelain)"
  assert_eq "1 .claude/settings.json $iwt" \
    "$(state_get '.events[] | select(.event == "settings-restored") | "\(.ticket) \(.file) \(.worktree)"')"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "restored .claude/settings.json"
}

test_a_settings_file_with_a_changed_value_still_blocks_the_merge() {
  setup_wave
  commit_settings
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local iwt= status=0 changed='{"model": "y", "permissions": {"allow": ["a"], "deny": ["b"]}}'
  iwt=$(state_get '.integration.worktree')
  verified_ticket_1
  echo "$changed" >"$iwt/.claude/settings.json"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/merge.err" || status=$?
  assert_eq 1 "$status"
  assert_contains "$(cat "$TEST_TMPDIR/merge.err")" "uncommitted changes"
  assert_eq "$changed" "$(cat "$iwt/.claude/settings.json")"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "settings-restored")] | length')"
}

# A changed value staged under a reordered file is a change too.
test_a_staged_settings_change_still_blocks_the_merge() {
  setup_wave
  commit_settings
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local iwt= status=0
  iwt=$(state_get '.integration.worktree')
  verified_ticket_1
  echo '{"model": "y"}' >"$iwt/.claude/settings.json"
  git -C "$iwt" add .claude/settings.json
  echo "$REORDERED_SETTINGS" >"$iwt/.claude/settings.json"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/merge.err" || status=$?
  assert_eq 1 "$status"
  assert_eq '{"model": "y"}' "$(git -C "$iwt" show :.claude/settings.json)"
}

test_a_reordered_settings_file_in_the_last_attempts_worktree_does_not_stop_the_retry() {
  setup_wave
  commit_settings
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for_runner_gone 1.1
  local prev=
  prev=$(state_get '.tickets["1"].worktree')
  echo "$REORDERED_SETTINGS" >"$prev/.claude/settings.json"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"] |= (.status = "queued" | .pid = null)' >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || fail "$(cat "$TEST_TMPDIR/err")"
  [ ! -e "$prev" ] || fail "the last attempt's worktree is still there"
  assert_eq "1 .claude/settings.json $prev" \
    "$(state_get '.events[] | select(.event == "settings-restored") | "\(.ticket) \(.file) \(.worktree)"')"
  wait_for "$RUN_DIR/results/1.2.exit.json" 60
}

test_a_reordered_settings_file_does_not_keep_a_merged_tickets_worktree() {
  setup_wave
  commit_settings
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  verified_ticket_1
  local wt=
  wt=$(state_get '.tickets["1"].worktree')
  echo "$REORDERED_SETTINGS" >"$wt/.claude/settings.json"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || fail "$(cat "$TEST_TMPDIR/err")"
  [ ! -e "$wt" ] || fail "the worker's worktree is still there"
  assert_eq "1 .claude/settings.json $wt" \
    "$(state_get '.events[] | select(.event == "settings-restored") | "\(.ticket) \(.file) \(.worktree)"')"
}

test_a_reordered_settings_file_does_not_block_a_stopped_dispatchs_worktree() {
  setup_wave
  commit_settings
  leftover_dispatch
  echo "$REORDERED_SETTINGS" >"$LEFTOVER_WT/.claude/settings.json"
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null 2>"$TEST_TMPDIR/err" || fail "$(cat "$TEST_TMPDIR/err")"
  assert_eq in_flight "$(state_get '.tickets["1"].status')"
  assert_eq "1 .claude/settings.json $LEFTOVER_WT" \
    "$(state_get '.events[] | select(.event == "settings-restored") | "\(.ticket) \(.file) \(.worktree)"')"
  wait_for "$RUN_DIR/results/1.1.exit.json" 60
}

# #184: the orchestrator's runner judges its exit in its exit hook, so the
# decision and its event never wait on the chat's `wave.sh wait` or status.
assert_one_exit_decision_and_event() { # cause
  assert_eq 1 "$(state_get '[.decisions[] | select(.kind == "orchestrator-exit")] | length')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "orchestrator-exit")] | length')"
  assert_eq "$1" "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .cause')"
  assert_eq "$1" "$(state_get '.orchestrators[0].exit.cause')"
}

test_the_runner_judges_error_max_turns_with_no_wait_or_status_running() {
  setup_wave
  set_restart_cap
  export FAKE_CLAUDE_ORCHESTRATOR_END=turns
  start_and_launch
  wait_for_runner_gone orchestrator-w1.1
  assert_one_exit_decision_and_event error_max_turns
  assert_contains "$(cat "$RUN_DIR/workers/orchestrator-w1.1/runner.log")" "orchestrator-exit: error_max_turns in wave 1"
  # Status finds it judged: still one of each, and it says decide.
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_one_exit_decision_and_event error_max_turns
  assert_contains "$STATUS_OUT" "next: decide"
  assert_contains "$STATUS_OUT" "orchestrator-exit: error_max_turns in wave 1"
}

test_wait_and_status_racing_the_runner_still_leave_one_decision_and_event() {
  setup_wave
  set_restart_cap
  export FAKE_CLAUDE_ORCHESTRATOR_END=turns ARTISAN_WAIT_INTERVAL=1
  start_and_launch
  # Status straight after wait returns, while the runner may still be judging.
  "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 60 >"$TEST_TMPDIR/wait.out"
  STATUS_OUT=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$(cat "$TEST_TMPDIR/wait.out")" "orchestrator: failed turns"
  assert_contains "$STATUS_OUT" "next: decide"
  wait_for_runner_gone orchestrator-w1.1
  "$SCRIPTS/wave.sh" status "$RUN_DIR" >/dev/null
  assert_one_exit_decision_and_event error_max_turns
}

test_the_runner_queues_nothing_for_a_clean_exit() {
  setup_wave
  start_and_launch
  wait_for_runner_gone orchestrator-w1.1
  assert_eq true "$(state_get '.orchestrators[0].exit.clean')"
  assert_eq 0 "$(state_get '.decisions | length')"
  assert_eq 0 "$(state_get '[.events[] | select(.event == "orchestrator-exit")] | length')"
}

test_a_clean_wave_end_queues_nothing() {
  setup_wave
  exit_wave
  assert_contains "$STATUS_OUT" "next: done"
  assert_eq true "$(state_get '.orchestrators[0].exit.clean')"
  assert_eq 0 "$(state_get '.decisions | length')"
  case "$STATUS_OUT" in *orchestrator-exit*) fail "a clean wave named an orchestrator exit" ;; esac
}

test_resume_answers_the_exit_decision_and_carries_the_wave_on() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  unset ORCH_STOP
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" --resume >"$TEST_TMPDIR/launch2.out"
  assert_eq "orchestrator-w1 2" "$(awk '{print $1, $2}' "$TEST_TMPDIR/launch2.out")" "the same wave carries on"
  assert_eq resume "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .choice')"
  assert_eq true "$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .applied')"
  wait_for "$RUN_DIR/results/$(awk '{print $1 "." $2}' "$TEST_TMPDIR/launch2.out").exit.json" 60
  assert_eq merged "$(state_get '.tickets["1"].status')" "the next orchestrator verified and merged it"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: done"
}

test_retry_sends_the_tickets_back_for_fresh_workers() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  local d=""
  d=$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .id')
  "$SCRIPTS/state.sh" decide "$RUN_DIR" "$d" retry >/dev/null
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: launch"
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].steering[-1].note')" "exited (no-verdict)"
  assert_eq 0 "$(state_get '.tickets["1"].failures | length')" "no attempt used"
}

test_halt_halts_the_run_until_the_artisan_resumes() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  local d=""
  d=$(state_get '.decisions[] | select(.kind == "orchestrator-exit") | .id')
  "$SCRIPTS/state.sh" decide "$RUN_DIR" "$d" halt >/dev/null
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "next: halted"
  assert_contains "$(state_get '.halted.reason')" "exited (no-verdict)"
  assert_status 12 "$SCRIPTS/wave.sh" launch "$RUN_DIR"
}

test_wait_returns_once_the_orchestrator_has_ended() {
  setup_wave
  export WORKER_SLEEP=2 ARTISAN_WAIT_INTERVAL=1
  start_and_launch
  assert_status 3 "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 0
  local out=""
  out=$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 60)
  assert_contains "$out" "orchestrator: completed - (wave 1, attempt 1)"
  [ -f "$ORCH_EXIT" ] || fail "wait returned before the orchestrator ended"
}

# wait_for_dispatch: the orchestrator has recorded its worker. It then writes
# nothing while the worker sleeps, so a test can edit state.json without its
# write replacing, or being replaced by, one of the orchestrator's.
wait_for_dispatch() {
  local i=0
  until jq -e 'any(.events[]?; .event == "dispatch")' "$RUN_DIR/state.json" >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -le 600 ] || fail "the orchestrator never dispatched"
    sleep 0.1
  done
}

# #447: a red merge gate wakes the waiter while the orchestrator still runs,
# naming the ticket and the failing test.
test_wait_returns_at_a_red_merge_gate_naming_the_ticket_and_test() {
  setup_wave
  export WORKER_SLEEP=20 ARTISAN_WAIT_INTERVAL=1
  start_and_launch
  "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 60 >"$TEST_TMPDIR/wait.out" &
  local waiter=$!
  wait_for "$RUN_DIR/waiter.pid" 10
  wait_for_dispatch
  jq '.events += [{seq: ((.events | length) + 1), at: 1, event: "gate-red", ticket: "1",
      tests: "merge-gate: test_a_red_one", next: "queued for attempt 2 with the failing tests in its notes"}]' \
    "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  local i=0
  while kill -0 "$waiter" 2>/dev/null && [ "$i" -lt 15 ]; do sleep 1; i=$((i + 1)); done
  ! kill -0 "$waiter" 2>/dev/null || fail "wait did not return at the red gate"
  wait "$waiter" || fail "the waiter failed"
  assert_contains "$(cat "$TEST_TMPDIR/wait.out")" "red merge gate: #1"
  assert_contains "$(cat "$TEST_TMPDIR/wait.out")" "test_a_red_one"
  assert_contains "$(cat "$TEST_TMPDIR/wait.out")" "queued for attempt 2"
}

# #447: an unreadable gate and a parked one wake the waiter too, and a gate
# reported once is not reported again by the next waiter.
test_wait_reports_unreadable_and_parked_gates_once() {
  setup_wave
  export WORKER_SLEEP=20 ARTISAN_WAIT_INTERVAL=1
  start_and_launch
  wait_for_dispatch
  "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 1 >/dev/null 2>&1 || true
  jq '.events += [{seq: ((.events | length) + 1), at: 1, event: "gate-unnamed", ticket: "1",
        run_id: 7, url: "https://ci/7", next: "blocked, with an exception decision"},
      {seq: ((.events | length) + 2), at: 1, event: "parked", reason: "base", ticket: "1",
        detail: "the base is red: test_base"}]' \
    "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  local out=""
  out=$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 30)
  assert_contains "$out" "unreadable merge gate: #1: no failing test named (run 7, https://ci/7); blocked"
  assert_contains "$out" "parked merge gate (base): #1: the base is red: test_base"
  assert_status 3 "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 0
}

# #603: findings and questions the sweep logs while the orchestrator runs wake
# the waiter, all of them on one wake and each only once; the orchestrator
# carries on.
test_wait_relays_findings_logged_mid_wave_batched_and_once_each() {
  setup_wave
  export WORKER_SLEEP=20 ARTISAN_WAIT_INTERVAL=1 ARTISAN_FINDINGS_SETTLE=2
  start_and_launch
  wait_for_dispatch
  "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 1 >/dev/null 2>&1 || true
  jq '.findings += [{from: "1", seq: 1, wave: 1, title: "the parser drops tabs", why: "w", blocks: ["2"]},
      {from: "1", seq: 2, wave: 1, kind: "question", ticket: "88", asked_by: "1", criterion: "3",
       title: "Question #88: which copy?", why: "q", blocks: []}]' \
    "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  local out=""
  out=$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 30)
  assert_contains "$out" "finding from #1: the parser drops tabs (why: w)"
  assert_contains "$out" "question from #1: Question #88: which copy? (why: q)"
  assert_contains "$out" "orchestrator: still running (wave 1"
  [ ! -f "$ORCH_EXIT" ] || fail "the orchestrator stopped at the findings"
  assert_status 3 "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 0
}

# #603: a finding logged before the first waiter started is still relayed once.
test_the_first_wait_relays_findings_logged_before_it() {
  setup_wave
  export WORKER_SLEEP=20 ARTISAN_WAIT_INTERVAL=1 ARTISAN_FINDINGS_SETTLE=1
  start_and_launch
  wait_for_dispatch
  jq '.findings += [{from: "1", seq: 1, wave: 1, title: "an early fact", why: "w", blocks: []}]' \
    "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  assert_contains "$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 30)" "finding from #1: an early fact"
  assert_status 3 "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 0
}

# #603: a worker's finding wakes the wait while the worker still builds; it
# changes no ticket's status and opens no gate or decision, and the wave
# carries on to merge the ticket.
test_a_finding_wakes_the_wait_and_the_wave_still_merges() {
  setup_wave
  export WORKER_FINDING=1 WORKER_SLEEP=15 ARTISAN_WAIT_INTERVAL=1 ARTISAN_FINDINGS_SETTLE=1
  local asked='{statuses: (.tickets | map_values(.status)),
    decisions: [.decisions[]? | select(.status == "waiting")],
    gates: [.review_gates, .exception_gates, .overrun_gates, .end_gate, .halted, .merge_gate, .ci_park]}'
  local out="" before=""
  start_and_launch
  wait_for_dispatch
  before=$(state_get "$asked")
  out=$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 60)
  assert_contains "$out" "finding from #1: the parser drops tabs (why: tabs vanish from the output)"
  assert_contains "$out" "orchestrator: still running (wave 1"
  assert_eq "$before" "$(state_get "$asked")" "the finding changed no status and opened no gate or decision"
  assert_eq in_flight "$(state_get '.tickets["1"].status')"
  out=$("$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 90)
  assert_not_contains "$out" "finding from"
  assert_contains "$out" "orchestrator: completed - (wave 1, attempt 1)"
  assert_eq merged "$(state_get '.tickets["1"].status')" "the wave carried on and merged #1"
}

# #237: the wait step comes from the scripts, not only the skill text a chat holds.
test_launch_names_the_wait_and_status_says_when_no_waiter_runs() {
  setup_wave
  export WORKER_SLEEP=4 ARTISAN_WAIT_INTERVAL=1
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >"$TEST_TMPDIR/launch.out" 2>"$TEST_TMPDIR/launch.err"
  ORCH_EXIT="$RUN_DIR/results/orchestrator-w1.1.exit.json"
  assert_eq 1 "$(wc -l <"$TEST_TMPDIR/launch.out" | tr -d ' ')" "stdout stays the one orchestrator line"
  assert_eq "next: start wave.sh wait $RUN_DIR as a background task, then end the turn" \
    "$(tail -1 "$TEST_TMPDIR/launch.err")"
  local out="" waiter=""
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: wait (no waiter running: start wave.sh wait $RUN_DIR in the background)"
  "$SCRIPTS/wave.sh" wait "$RUN_DIR" --timeout 60 >"$TEST_TMPDIR/wait.out" &
  waiter=$!
  wait_for "$RUN_DIR/waiter.pid" 10
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: wait"
  assert_not_contains "$out" "no waiter"
  wait "$waiter" || fail "the waiter failed"
  assert_contains "$(cat "$TEST_TMPDIR/wait.out")" "orchestrator: completed"
  [ ! -e "$RUN_DIR/waiter.pid" ] || fail "the waiter left its pid file"
}

# A dead waiter's pid file, or one left for an earlier orchestrator, is no waiter.
test_status_counts_only_a_live_waiter_on_the_running_orchestrator() {
  setup_wave
  export WORKER_SLEEP=3
  start_and_launch
  local dead=""
  sh -c 'exit 0' & dead=$!
  wait "$dead"
  printf '%s orchestrator-w1 1\n' "$dead" >"$RUN_DIR/waiter.pid"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "no waiter running"
  printf '%s orchestrator-w1 0\n' "$$" >"$RUN_DIR/waiter.pid"
  assert_contains "$("$SCRIPTS/wave.sh" status "$RUN_DIR")" "no waiter running"
  wait_for "$ORCH_EXIT" 60
}

test_an_orchestrator_ending_without_its_completion_line_queues_the_decision() {
  setup_wave
  export ORCH_STOP=fail
  exit_wave
  assert_contains "$STATUS_OUT" "orchestrator: not-completed"
  assert_exit_decision not-completed '[]' "exit code 0"
}

# A ticket an earlier wave left without a verdict is still unfinished when a
# later wave's orchestrator ends cleanly.
test_an_earlier_waves_unfinished_ticket_is_still_unfinished_later() {
  setup_wave
  export ORCH_STOP=returned
  exit_wave
  "$SCRIPTS/state.sh" decide "$RUN_DIR" 1 resume >/dev/null
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.decisions[0].applied = true
    | .orchestrators += [{id: "orchestrator-w2", wave: 2, attempt: 1, launched_at: 1}]'
  mkdir -p "$RUN_DIR/workers/orchestrator-w2.1"
  cp "$RUN_DIR/workers/orchestrator-w1.1/output.json" "$RUN_DIR/workers/orchestrator-w2.1/"
  cp "$RUN_DIR/results/orchestrator-w1.1.exit.json" "$RUN_DIR/results/orchestrator-w2.1.exit.json"
  cp "$RUN_DIR/results/orchestrator-w1.1.result.json" "$RUN_DIR/results/orchestrator-w2.1.result.json"
  echo 1 >"$RUN_DIR/workers/orchestrator-w2.1/runner.pid"
  local out=""
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  assert_contains "$out" "next: decide"
  assert_contains "$out" "orchestrator-exit: no-verdict in wave 2 (#1)"
}

# The run status file (#192) through a fake-claude run: after each kind of
# state change it says what wave.sh status says, and names its owner.
# assert_status_json_matches label: next, and the ticket table's statuses
# against counts (returned is verifying plus merge_gate).
assert_status_json_matches() {
  local out="" want="" got=""
  out=$("$SCRIPTS/wave.sh" status "$RUN_DIR")
  want=$(printf '%s\n' "$out" | sed -n 's/^next: \([a-z]*\).*/\1/p')
  assert_eq "$want" "$(jq -r .next "$RUN_DIR/status.json")" "$1: next"
  want=$(printf '%s\n' "$out" | awk -F' [|] ' '/^[|] #/ { split($4, w, " "); n[w[1]]++ }
    END { printf "%d %d %d %d %d", n["merged"], n["in_flight"], n["returned"], n["queued"], n["blocked"] }')
  got=$(jq -r '.counts | "\(.merged) \(.in_flight) \(.verifying + .merge_gate) \(.queued) \(.blocked)"' "$RUN_DIR/status.json")
  assert_eq "$want" "$got" "$1: merged, in flight, returned, queued, blocked"
}

test_the_run_status_file_says_what_status_says_through_a_fake_claude_run() {
  setup_wave
  export SNAP_DIR="$TEST_TMPDIR/snaps" CLAUDE_CODE_SESSION_ID=chat-session-1
  mkdir -p "$SNAP_DIR"
  fake_clock
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  assert_status_json_matches "before the wave"
  assert_eq "$CHAT $CHAT" "$(jq -r '"\(.owner.chat_pid) \(.owner.lock_pid)"' "$RUN_DIR/status.json")"
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >/dev/null 2>&1
  wait_for_runner_gone orchestrator-w1.1
  local runner="" f="" at=0 events=""
  runner=$(cat "$RUN_DIR/workers/orchestrator-w1.1/runner.pid")
  # During the wave: the orchestrator's runner holds the lock, the chat that
  # launched it owns the run, and the next step is to wait.
  assert_eq "0.dispatch.json 1.returned.json 2.verified.json 3.merged.json 4.closed.json" "$(ls "$SNAP_DIR" | sort -n | tr '\n' ' ' | sed 's/ $//')"
  for f in $(ls "$SNAP_DIR" | sort -n); do
    assert_eq "wait $runner $CHAT chat-session-1" \
      "$(jq -r '"\(.next) \(.owner.lock_pid) \(.owner.chat_pid) \(.owner.chat_session)"' "$SNAP_DIR/$f")" "$f"
    [ "$(jq -r .last_event_at "$SNAP_DIR/$f")" -ge "$at" ] || fail "$f: last_event_at went back"
    at=$(jq -r .last_event_at "$SNAP_DIR/$f")
    events="$events $(jq -r .last_event "$SNAP_DIR/$f")"
  done
  assert_eq '1 0' "$(jq -r '.counts | "\(.in_flight) \(.merged)"' "$SNAP_DIR/0.dispatch.json")" "dispatched"
  assert_eq '1 0' "$(jq -r '.counts | "\(.verifying) \(.merged)"' "$SNAP_DIR/1.returned.json")" "returned"
  assert_eq '1 0' "$(jq -r '.counts | "\(.verifying) \(.merged)"' "$SNAP_DIR/2.verified.json")" "verdict"
  assert_eq '0 1' "$(jq -r '.counts | "\(.verifying) \(.merged)"' "$SNAP_DIR/3.merged.json")" "merged"
  assert_contains "$events" " dispatch "
  assert_contains "$(jq -r .text "$SNAP_DIR/3.merged.json")" "sample run r1 · Wave 1/2 · 1/1 merged · \$"
  # After it: the chat takes the lock back, and each change the chat makes
  # shows at once.
  assert_status_json_matches "after the wave"
  assert_eq "$CHAT $CHAT" "$(jq -r '"\(.owner.chat_pid) \(.owner.lock_pid)"' "$RUN_DIR/status.json")"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.decisions += [{id: ((.decisions | length) + 1), kind: "design",
    ticket: "1", question: "Which?", status: "waiting", at: 1}]' >/dev/null
  "$SCRIPTS/state.sh" event "$RUN_DIR" '{"event": "decision"}' >/dev/null
  assert_status_json_matches "a decision queued"
  assert_eq "decision 1" "$(jq -r '"\(.last_event) \(.waiting_on_artisan)"' "$RUN_DIR/status.json")"
  "$SCRIPTS/state.sh" decide "$RUN_DIR" "$(jq '.decisions | length' "$RUN_DIR/state.json")" keep >/dev/null
  assert_status_json_matches "the decision answered"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.halted = {wave: 1, tickets: ["1"], reason: "test", at: 1}' >/dev/null
  assert_status_json_matches "halted"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.halted = null | .end_gate = {status: "ended"}' >/dev/null
  assert_status_json_matches "ended"
  assert_eq done "$(jq -r .next "$RUN_DIR/status.json")"
}

# #423: launch starts the recorded suite on the suite host (worker-suite.sh
# preflight) before anything is dispatched. A host whose suite fails within
# seconds would fail every worker the same way: launch refuses and says why.
with_recorded_suite_and_fake_ssh() { # ssh-mode: up|down
  printf '# Standards\n\n## Checks\n\n- `sh check.sh`: proven to fail on 2026-11-22, breaking: a BROKEN file\n' >"$PROJECT/CODING_STANDARDS.md"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "recorded checks"
  mkdir -p "$TEST_TMPDIR/bin"
  if [ "$1" = up ]; then
    printf '#!/bin/sh\nfor last; do :; done\nexec sh -c "$last"\n' >"$TEST_TMPDIR/bin/ssh"
  else
    printf '#!/bin/sh\nexit 255\n' >"$TEST_TMPDIR/bin/ssh"
  fi
  chmod +x "$TEST_TMPDIR/bin/ssh"
  PATH="$TEST_TMPDIR/bin:$PATH"
}

test_launch_with_no_suite_host_skips_the_preflight() {
  setup_wave
  with_recorded_suite_and_fake_ssh up
  printf '#!/bin/sh\ntouch "%s"\nexit 255\n' "$TEST_TMPDIR/ssh-called" >"$TEST_TMPDIR/bin/ssh"
  touch "$PROJECT/BROKEN"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "a suite that would fail a preflight"
  start_and_launch
  assert_eq 1 "$(jq '.orchestrators | length' "$RUN_DIR/state.json")"
  [ ! -e "$TEST_TMPDIR/ssh-called" ] || fail "launch reached a host with none set"
}

test_launch_refuses_when_the_suite_host_fails_its_build_within_seconds() {
  setup_wave
  suite_host_is suite-box
  with_recorded_suite_and_fake_ssh up
  touch "$PROJECT/BROKEN"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "the host's build is broken"
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local rc=0
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >"$TEST_TMPDIR/launch.out" 2>"$TEST_TMPDIR/launch.err" || rc=$?
  assert_eq 24 "$rc" "$(cat "$TEST_TMPDIR/launch.err")"
  assert_contains "$(cat "$TEST_TMPDIR/launch.err")" "failed within 10 seconds on suite-box"
  assert_eq 0 "$(jq '.orchestrators // [] | length' "$RUN_DIR/state.json")" "nothing launched"
  assert_eq "preflight-failed" "$(jq -r '.events[-1].event' "$RUN_DIR/state.json")"
}

test_launch_preflight_prints_the_gh_version() {
  setup_wave
  mkdir -p "$TEST_TMPDIR/ghbin"
  printf '#!/bin/sh\necho "gh version 2.46.0 (2024-02-01)"\n' >"$TEST_TMPDIR/ghbin/gh"
  chmod +x "$TEST_TMPDIR/ghbin/gh"
  PATH="$TEST_TMPDIR/ghbin:$PATH"
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >"$TEST_TMPDIR/launch.out" 2>"$TEST_TMPDIR/launch.err" || true
  assert_contains "$(cat "$TEST_TMPDIR/launch.err")" "preflight: gh version 2.46.0"
}

test_launch_goes_ahead_when_the_suite_host_does_not_answer() {
  setup_wave
  suite_host_is suite-box
  with_recorded_suite_and_fake_ssh down
  start_and_launch
  assert_eq 1 "$(jq '.orchestrators | length' "$RUN_DIR/state.json")"
}

# #543: with no suite host, the full suite's CI run is a push the brief allows,
# said without contradicting "the only push".
test_the_worker_brief_with_no_suite_host_and_a_gate_workflow_allows_the_ci_run() {
  setup_wave
  mkdir -p "$PROJECT/.artisan-agent"
  printf 'ci_gate:\n  workflow: ci.yml\n' >>"$PROJECT/.artisan-agent/config.yml"
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_contains "$(cat "$RUN_DIR/prompts/1.1.md")" "No suite host is set: worker-suite.sh run runs your full suite as a CI run on agent/1, pushing it through worker-ci.sh, so that push is allowed."
}

# #613: the worker's brief names the ADRs that govern the ticket, read from the
# main checkout's docs/adr at dispatch, so one written after the ticket counts.
seed_ci_adr() {
  mkdir -p "$PROJECT/docs/adr"
  printf '# CI goes through a provider seam\n\nbody\n' >"$PROJECT/docs/adr/0007-ci-provider-seam.md"
  printf '# Unrelated\n\nbody\n' >"$PROJECT/docs/adr/0001-unrelated.md"
  printf '{"0007": {"terms": [["merge gate", "CI"]], "paths": []}, "0001": {"terms": ["queue"], "paths": []}}\n' \
    >"$PROJECT/docs/adr/subjects.json"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "ADR 0007"
  jq '.body += "\n\nThe merge gate reads the CI run twice."' "$FAKE_GH_DIR/issue-1.json" >"$FAKE_GH_DIR/i.tmp" \
    && mv "$FAKE_GH_DIR/i.tmp" "$FAKE_GH_DIR/issue-1.json"
}

test_the_worker_brief_names_the_adrs_that_govern_the_ticket() {
  setup_wave
  seed_ci_adr
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  local prompt=; prompt=$(cat "$RUN_DIR/prompts/1.1.md")
  assert_contains "$prompt" "- ADRs that govern this ticket"
  assert_contains "$prompt" "  - $PROJECT/docs/adr/0007-ci-provider-seam.md: CI goes through a provider seam (its subject: merge gate + CI)"
  case "$prompt" in *0001-unrelated*) fail "an ADR the ticket doesn't touch was named" ;; esac
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
}

test_the_worker_brief_names_no_adrs_when_none_govern_the_ticket() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  case "$(cat "$RUN_DIR/prompts/1.1.md")" in *"ADRs that govern"*) fail "named ADRs with none on disk" ;; esac
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
}

# The pipeline's own comments (the run's "in run" note names the Decision
# chat) are not the ticket's subject: only a person's text is matched.
test_the_worker_brief_ignores_the_pipelines_own_comments_on_the_ticket() {
  setup_wave
  seed_ci_adr
  printf '%s\n' "In run r1. Nothing will touch the queue while it is in the run." "" "<!-- artisan-agent:run r1 -->" \
    >"$FAKE_GH_DIR/comments-1.md"
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  case "$(cat "$RUN_DIR/prompts/1.1.md")" in *0001-unrelated*) fail "a pipeline comment matched an ADR" ;; esac
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
}

# A dispatchable ticket whose dispatch failed keeps the wave from ending
# completed (#824): a directory that is not its worktree is in the way.
test_an_orchestrator_that_could_not_dispatch_a_ticket_does_not_end_completed() {
  setup_wave
  export ORCH_STOP=returned ORCH_BEFORE="$TEST_TMPDIR/refused.sh"
  cat >"$ORCH_BEFORE" <<'SH'
mkdir -p "$(dirname "$(jq -r .integration.worktree "$R/state.json")")/r1-1.1"
SH
  exit_wave
  assert_contains "$STATUS_OUT" "orchestrator: completed"
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_exit_decision dispatch-refused '["1"]' "#1 queued, its dispatch refused"
}

# A host restart truncated the attempt's folder (#824).
test_a_truncated_attempt_folder_is_requeued_and_the_ticket_dispatches() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  local dead=
  sleep 0 &
  dead=$!
  wait "$dead"
  mkdir -p "$RUN_DIR/workers/1.1"
  : >"$RUN_DIR/workers/1.1/runner.pid"
  : >"$RUN_DIR/workers/1.1/output.json"
  : >"$RUN_DIR/workers/1.1/session.pgid"
  "$SCRIPTS/state.sh" dispatch "$RUN_DIR" 1 "$dead" 9999999999
  "$SCRIPTS/sweep.sh" "$RUN_DIR" >/dev/null
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_eq 0 "$(state_get '.tickets["1"].failures | length')"
  assert_eq empty-attempt-folder "$(state_get '[.events[] | select(.event == "requeued")] | last | .reason')"
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null || fail "the ticket did not dispatch"
  assert_eq 2 "$(state_get '.tickets["1"].attempts')"
}

# The lost attempt's uncommitted work does not block the next one (#824).
test_a_lost_attempts_uncommitted_work_is_committed_for_the_next() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  export WORKER_SLEEP=30
  local pid= wt=
  pid=$("$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1)
  wt=$(state_get '.tickets["1"].worktree')
  kill_test_processes
  echo half >"$wt/half.txt"
  : >"$RUN_DIR/workers/1.1/runner.pid"
  : >"$RUN_DIR/workers/1.1/session.pgid"
  rm -f "$RUN_DIR/results/1.1.exit.json"
  "$SCRIPTS/sweep.sh" "$RUN_DIR" >/dev/null
  export WORKER_SLEEP=0
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null || fail "the ticket did not dispatch"
  assert_eq half "$(git -C "$PROJECT" show agent/1:half.txt)"
}

# The same folder where the launch was never recorded: the ticket is queued.
test_a_truncated_folder_of_an_unrecorded_launch_is_requeued() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  mkdir -p "$RUN_DIR/workers/1.1"
  : >"$RUN_DIR/workers/1.1/runner.pid"
  jq '.tickets["1"].wave = 1' "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  "$SCRIPTS/sweep.sh" "$RUN_DIR" >/dev/null
  assert_eq "queued 1" "$(state_get '.tickets["1"] | "\(.status) \(.attempts)"')"
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null || fail "the ticket did not dispatch"
}

# A host restart left a branch ref as an empty file (#824).
test_launch_names_and_removes_an_empty_agent_ref() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  git -C "$PROJECT" branch agent/1 HEAD
  : >"$PROJECT/.git/refs/heads/agent/1"
  : >"$PROJECT/.git/refs/heads/agent/2"
  local out=
  out=$("$SCRIPTS/wave.sh" launch "$RUN_DIR" 2>&1) || fail "launch failed: $out"
  assert_contains "$out" "removed the empty ref refs/heads/agent/1 and restored it to $MAIN_HEAD"
  assert_contains "$out" "removed the empty ref refs/heads/agent/2"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse refs/heads/agent/1)"
  [ ! -e "$PROJECT/.git/refs/heads/agent/2" ] || fail "the empty ref agent/2 is still there"
  wait_for "$RUN_DIR/results/orchestrator-w1.1.exit.json" 60
}

# #834: the brief names every skill call the process check requires.
test_the_worker_brief_names_every_skill_the_process_check_requires() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local brief= s= required=
  brief=$(cat "$RUN_DIR/prompts/1.1.md")
  required=$(. "$PLUGIN_ROOT/scripts/lib/process-skills.sh" && printf '%s' "$PROCESS_SKILLS")
  assert_eq "mattpocock-skills:tdd mattpocock-skills:code-review" "$required"
  for s in $required; do
    assert_contains "$brief" "Call each of these through the Skill tool"
    assert_contains "$brief" "  - $s"
  done
}
