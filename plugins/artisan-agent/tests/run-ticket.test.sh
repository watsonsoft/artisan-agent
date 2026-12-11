# run-ticket.sh launches one capped headless worker detached and always
# leaves an exit record, however the worker ends. A fake `claude` stands in
# for the real one (tests/fixtures/fake-claude/claude).

setup_run() {
  RUN="$TEST_TMPDIR/run"
  WORKTREE="$TEST_TMPDIR/worktree"
  mkdir -p "$RUN" "$WORKTREE"
  # An approved plan with ticket 46 in scope: nothing launches without one.
  jq -n '{schema_version: 1, plan: {scope: ["46"]}}' >"$RUN/state.json"
  printf 'Build ticket 46.\n' >"$TEST_TMPDIR/prompt.md"
  PATH="$TESTS_DIR/fixtures/fake-claude:$PATH"
  export PATH
  export FAKE_CLAUDE_ARGS="$TEST_TMPDIR/claude.args"
  export FAKE_CLAUDE_ENV="$TEST_TMPDIR/claude.env"
  export FAKE_CLAUDE_PID="$TEST_TMPDIR/claude.pid"
  trap cleanup EXIT
}

# Stop anything a test left running: the runner and its worker's group.
cleanup() {
  kill_test_processes
}

run_ticket() {
  "$PLUGIN_ROOT/scripts/run-ticket.sh" --run-dir "$RUN" --ticket 46 \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$WORKTREE" \
    --estimate-usd 1.50 --expected-minutes 30 "$@"
}

EXIT_RECORD=
launch() { # FAKE_CLAUDE_MODE [run-ticket args...]
  export FAKE_CLAUDE_MODE=$1
  shift
  run_ticket "$@" >"$TEST_TMPDIR/launch.out"
  EXIT_RECORD="$RUN/results/46.1.exit.json"
}

wait_for_file() { # path [seconds]
  local i=0 limit=$((${2:-15} * 10))
  while [ ! -f "$1" ]; do
    i=$((i + 1))
    [ "$i" -le "$limit" ] || fail "timed out waiting for $1"
    sleep 0.1
  done
}

field() { jq -r ".$2" "$1"; }

alive() { kill -0 "$1" 2>/dev/null; }

test_clean_exit_leaves_an_exit_record_with_code_zero() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  assert_eq 0 "$(field "$EXIT_RECORD" exit_code)"
  assert_eq exited "$(field "$EXIT_RECORD" reason)"
  assert_eq 46 "$(field "$EXIT_RECORD" ticket)"
  assert_eq 1 "$(field "$EXIT_RECORD" attempt)"
  [ -n "$(field "$EXIT_RECORD" finished_at)" ] || fail "no finish time"
  assert_contains "$(cat "$RUN/workers/46.1/output.json")" '"subtype":"success"'
  [ -f "$RUN/results/46.1.result.json" ] || fail "worker's result file missing"
}

test_non_zero_exit_leaves_an_exit_record_with_its_code() {
  setup_run
  launch nonzero
  wait_for_file "$EXIT_RECORD"
  assert_eq 3 "$(field "$EXIT_RECORD" exit_code)"
  assert_eq exited "$(field "$EXIT_RECORD" reason)"
  assert_contains "$(cat "$RUN/workers/46.1/stderr.log")" "boom"
}

test_crashed_worker_that_writes_nothing_still_leaves_an_exit_record() {
  setup_run
  launch crash
  wait_for_file "$EXIT_RECORD"
  assert_eq 139 "$(field "$EXIT_RECORD" exit_code)" "SIGSEGV is 128+11"
  [ ! -f "$RUN/results/46.1.result.json" ] || fail "a crashed worker wrote a result file"
  [ ! -s "$RUN/workers/46.1/output.json" ] || fail "a crashed worker wrote output"
}

test_killed_worker_leaves_an_exit_record_and_no_stray_processes() {
  setup_run
  launch sleep
  wait_for_file "$FAKE_CLAUDE_PID"
  local worker=
  worker=$(cat "$FAKE_CLAUDE_PID")
  kill -KILL "$worker"
  wait_for_file "$EXIT_RECORD"
  assert_eq 137 "$(field "$EXIT_RECORD" exit_code)" "SIGKILL is 128+9"
  assert_eq exited "$(field "$EXIT_RECORD" reason)"
  sleep 0.5
  ! pgrep -g "$worker" >/dev/null || fail "the worker's stray background sleep survived"
}

test_passes_the_caps_and_stream_json_output_to_claude() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  local args=
  args=$(cat "$FAKE_CLAUDE_ARGS")
  assert_contains "$args" "[-p]"
  assert_contains "$args" "[--output-format]
[stream-json]
[--verbose]"
  assert_contains "$args" "[--max-budget-usd]
[3.00]" "budget is twice the 1.50 estimate"
  assert_contains "$args" "[--max-turns]
[60]" "40 turns per estimated dollar"
  assert_eq 3.00 "$(field "$EXIT_RECORD" max_budget_usd)"
  assert_eq 60 "$(field "$EXIT_RECORD" max_turns)"
  assert_eq 3600 "$(field "$EXIT_RECORD" deadline_seconds)" "deadline is twice the 30 expected minutes"
}

test_worker_usage_is_recorded_with_the_time_it_was_received() {
  setup_run
  export FAKE_CLAUDE_SLEEP=3
  launch stream
  local u="$RUN/workers/46.1/usage.json" i=0 before= after=
  while ! jq -e '.rate_limits.seven_day' "$u" >/dev/null 2>&1; do
    i=$((i + 1)); [ "$i" -lt 100 ] || fail "no usage.json while the worker ran"; sleep 0.1
  done
  before=$(date +%s)
  assert_eq worker "$(jq -r .source "$u")"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$u")" "utilisation 0.29 is 29 percent"
  assert_eq 4102444800 "$(jq -r '.rate_limits.seven_day.resets_at' "$u")"
  [ $((before - $(jq -r .received_at "$u"))) -lt 30 ] || fail "received_at is not the time the runner saw it"
  wait_for_file "$EXIT_RECORD"
  assert_eq 50 "$(jq -r '.rate_limits.five_hour.used_percentage' "$u")" "the second window joins the first"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$u")" "and the first stays"
  after=$(jq -r '.rate_limits.five_hour.at' "$u")
  [ "$after" -ge "$(jq -r '.rate_limits.seven_day.at' "$u")" ] || fail "each window keeps its own time"
}

test_two_events_between_polls_both_count() {
  setup_run
  export FAKE_CLAUDE_SLEEP=0
  launch stream
  wait_for_file "$EXIT_RECORD"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$RUN/workers/46.1/usage.json")"
  assert_eq 50 "$(jq -r '.rate_limits.five_hour.used_percentage' "$RUN/workers/46.1/usage.json")"
}

# #251: an account with no plan windows (overage billing only, or an API key)
# sends rate_limit_events with no five-hour or seven-day window. The runner
# records that as a fresh reading of its own: no plan windows, stamped with
# the time it received each such event.
test_overage_only_events_record_a_reading_with_no_plan_windows() {
  setup_run
  export FAKE_CLAUDE_SLEEP=3
  launch stream-overage
  local u="$RUN/workers/46.1/usage.json" i=0 first= before=
  while ! [ -s "$u" ]; do
    i=$((i + 1)); [ "$i" -lt 100 ] || fail "no usage.json for an overage-only event"; sleep 0.1
  done
  before=$(date +%s)
  assert_eq worker "$(jq -r .source "$u")"
  assert_eq true "$(jq -r .no_plan_windows "$u")" "an overage-only event says the account has no plan windows"
  assert_eq null "$(jq -c .rate_limits "$u")" "and no window is made up"
  first=$(jq -r .received_at "$u")
  [ $((before - first)) -lt 30 ] || fail "received_at is not the time the runner saw it"
  wait_for_file "$EXIT_RECORD"
  assert_eq true "$(jq -r .no_plan_windows "$u")" "an event with no windows at all says the same"
  [ "$(jq -r .received_at "$u")" -gt "$first" ] || fail "the later event is a fresher reading"
}

test_a_worker_that_saw_a_plan_window_never_records_no_plan_windows() {
  setup_run
  export FAKE_CLAUDE_SLEEP=0 FAKE_CLAUDE_PLAN_FIRST=1
  launch stream-overage
  wait_for_file "$EXIT_RECORD"
  local u="$RUN/workers/46.1/usage.json"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$u")"
  assert_eq false "$(jq -r '.no_plan_windows // false' "$u")" "the overage events after it don't hide the plan window"
}

test_output_json_is_the_streams_result_event() {
  setup_run
  export FAKE_CLAUDE_SLEEP=1
  launch stream
  wait_for_file "$EXIT_RECORD"
  assert_eq result "$(jq -r .type "$RUN/workers/46.1/output.json")"
  assert_eq success "$(jq -r .subtype "$RUN/workers/46.1/output.json")"
  assert_eq 4 "$(jq -r .num_turns "$RUN/workers/46.1/output.json")"
  assert_eq 1 "$(wc -l <"$RUN/workers/46.1/output.json" | tr -d ' ')"
  [ "$(wc -l <"$RUN/workers/46.1/stream.jsonl" | tr -d ' ')" -ge 4 ] || fail "the whole stream is kept"
  assert_status 0 "$PLUGIN_ROOT/scripts/classify-worker.sh" "$RUN" 46
  assert_eq "completed -" "$("$PLUGIN_ROOT/scripts/classify-worker.sh" "$RUN" 46)"
}

# #151: current claude writes "type" after other keys. The result event and
# the rate_limit_events are found by their parsed type, a line that is not
# JSON (the fake writes a cut-off one) is skipped, and the cost is kept.
test_events_are_found_by_their_type_not_by_how_the_line_starts() {
  setup_run
  export FAKE_CLAUDE_SLEEP=0
  launch stream
  wait_for_file "$EXIT_RECORD"
  local out="$RUN/workers/46.1/output.json"
  grep -q '^{"duration_api_ms".*"type":"result"' "$RUN/workers/46.1/stream.jsonl" \
    || fail "the fake's result line should put type after other keys"
  assert_eq result "$(jq -r .type "$out")"
  assert_eq 0.01 "$(jq -r .total_cost_usd "$out")" "the session's cost is in output.json"
  assert_eq 1 "$(wc -l <"$out" | tr -d ' ')" "the cut-off line is not taken for the result"
  assert_eq "completed -" "$("$PLUGIN_ROOT/scripts/classify-worker.sh" "$RUN" 46)"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$RUN/workers/46.1/usage.json")"
  assert_eq 50 "$(jq -r '.rate_limits.five_hour.used_percentage' "$RUN/workers/46.1/usage.json")"
}

test_events_with_type_first_are_still_found() {
  setup_run
  export FAKE_CLAUDE_SLEEP=0 FAKE_CLAUDE_TYPE_FIRST=1
  launch stream
  wait_for_file "$EXIT_RECORD"
  grep -q '^{"type":"result"' "$RUN/workers/46.1/stream.jsonl" || fail "the fake should put type first"
  assert_eq 0.01 "$(jq -r .total_cost_usd "$RUN/workers/46.1/output.json")"
  assert_eq "completed -" "$("$PLUGIN_ROOT/scripts/classify-worker.sh" "$RUN" 46)"
  assert_eq 29 "$(jq -r '.rate_limits.seven_day.used_percentage' "$RUN/workers/46.1/usage.json")"
  assert_eq 50 "$(jq -r '.rate_limits.five_hour.used_percentage' "$RUN/workers/46.1/usage.json")"
}

test_small_estimates_get_a_floor_of_twenty_turns() {
  setup_run
  export FAKE_CLAUDE_MODE=complete
  "$PLUGIN_ROOT/scripts/run-ticket.sh" --run-dir "$RUN" --ticket 46 \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$WORKTREE" \
    --estimate-usd 0.25 --expected-minutes 5 >/dev/null
  wait_for_file "$RUN/results/46.1.exit.json"
  assert_eq 0.50 "$(field "$RUN/results/46.1.exit.json" max_budget_usd)"
  assert_eq 20 "$(field "$RUN/results/46.1.exit.json" max_turns)"
}

test_explicit_caps_override_the_computed_ones() {
  setup_run
  launch complete --max-turns 7 --model sonnet
  wait_for_file "$EXIT_RECORD"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--max-turns]
[7]"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--model]
[sonnet]"
}

test_arguments_after_a_double_dash_go_to_claude() {
  setup_run
  launch complete -- --no-session-persistence --model haiku
  wait_for_file "$EXIT_RECORD"
  assert_eq 0 "$(field "$EXIT_RECORD" exit_code)"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--no-session-persistence]
[--model]
[haiku]"
}

test_worker_is_told_its_files_and_not_to_leave_background_commands() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  local args= env=
  args=$(cat "$FAKE_CLAUDE_ARGS")
  env=$(cat "$FAKE_CLAUDE_ENV")
  assert_contains "$args" "Build ticket 46."
  assert_contains "$args" "background"
  assert_contains "$args" "Never end a turn"
  assert_contains "$args" "ends the session"
  assert_contains "$args" "ARTISAN-WORKER: complete"
  # Since #746 the implement skill runs the full suite as a background task it
  # waits for; the brief names that one exception rather than contradict it (#758).
  assert_contains "$args" "except the full suite at hand-in"
  assert_contains "$args" "worker-suite.sh run"
  case "$args" in *"Don't run the whole test suite;"*)
    fail "the brief still tells a worker not to run the whole test suite at all" ;;
  esac
  assert_contains "$env" "PWD=$WORKTREE"
  assert_contains "$env" "ARTISAN_RESULT_FILE=$RUN/results/46.1.result.json"
  assert_contains "$env" "ARTISAN_FINDINGS_FILE=$RUN/results/findings/46.jsonl"
}

test_alrm_brings_the_deadline_forward() {
  setup_run
  launch sleep
  wait_for_file "$FAKE_CLAUDE_PID"
  local worker=""
  worker=$(cat "$FAKE_CLAUDE_PID")
  kill -ALRM "$(cat "$RUN/workers/46.1/runner.pid")"
  wait_for_file "$EXIT_RECORD" 15
  assert_eq deadline "$(field "$EXIT_RECORD" reason)"
  assert_eq 3600 "$(field "$EXIT_RECORD" deadline_seconds)" "the deadline itself is unchanged"
  sleep 0.5
  ! alive "$worker" || fail "worker still running after ALRM"
}

# The sweep reads the session's group from session.pgid (#792), so it can
# tell the session still runs when its runner was killed.
test_the_runner_keeps_the_sessions_process_group_id() {
  setup_run
  launch sleep
  wait_for_file "$FAKE_CLAUDE_PID"
  local worker="" pgid=""
  worker=$(cat "$FAKE_CLAUDE_PID")
  pgid=$(ps -o pgid= -p "$worker" | tr -d ' ')
  assert_eq "$pgid" "$(cat "$RUN/workers/46.1/session.pgid")"
  kill -ALRM "$(cat "$RUN/workers/46.1/runner.pid")"
  wait_for_file "$EXIT_RECORD" 15
}

test_worker_past_its_deadline_is_stopped_and_recorded() {
  setup_run
  launch sleep --deadline-seconds 2
  wait_for_file "$FAKE_CLAUDE_PID"
  local worker=
  worker=$(cat "$FAKE_CLAUDE_PID")
  wait_for_file "$EXIT_RECORD" 15
  assert_eq deadline "$(field "$EXIT_RECORD" reason)"
  sleep 0.5
  ! alive "$worker" || fail "worker still running after its deadline"
  ! pgrep -g "$worker" >/dev/null || fail "the worker's stray background sleep survived"
}

test_stopping_the_runner_stops_the_worker_and_records_it() {
  setup_run
  launch sleep
  wait_for_file "$FAKE_CLAUDE_PID"
  local worker= runner=
  worker=$(cat "$FAKE_CLAUDE_PID")
  runner=$(cat "$TEST_TMPDIR/launch.out")
  kill -TERM "$runner"
  wait_for_file "$EXIT_RECORD"
  assert_eq stopped "$(field "$EXIT_RECORD" reason)"
  sleep 0.5
  ! alive "$worker" || fail "worker still running after the runner was stopped"
}

test_launch_returns_at_once_with_the_detached_runner_pid() {
  setup_run
  local start=$SECONDS runner=
  launch sleep
  [ $((SECONDS - start)) -lt 5 ] || fail "launch blocked on the worker"
  runner=$(cat "$TEST_TMPDIR/launch.out")
  assert_eq "$runner" "$(cat "$RUN/workers/46.1/runner.pid")"
  alive "$runner" || fail "runner not running"
  assert_eq "$runner" "$(ps -o pgid= -p "$runner" | tr -d ' ')" "runner leads its own process group"
  [ "$(ps -o sess= -p "$runner" | tr -d ' ')" != "$(ps -o sess= -p $$ | tr -d ' ')" ] \
    || [ "$(uname)" = Darwin ] || fail "runner shares the launcher's session"
}

test_worker_survives_its_launcher_exiting_and_being_signalled() {
  setup_run
  export FAKE_CLAUDE_MODE=sleep FAKE_CLAUDE_SLEEP=3
  # The launcher is a shell in its own process group that starts the runner
  # and then lingers. Hang up and terminate that whole group, as closing a
  # terminal or ending a tool's background command would.
  set -m
  bash -c '"$1" --run-dir "$2" --ticket 46 --prompt-file "$3" --workdir "$4" \
      --estimate-usd 1.50 --expected-minutes 30 >"$5"; sleep 60' \
    _ "$PLUGIN_ROOT/scripts/run-ticket.sh" "$RUN" "$TEST_TMPDIR/prompt.md" "$WORKTREE" \
    "$TEST_TMPDIR/launch.out" &
  local launcher=$!
  set +m
  wait_for_file "$FAKE_CLAUDE_PID"
  kill -HUP "-$launcher"
  kill -TERM "-$launcher" 2>/dev/null || true
  wait "$launcher" 2>/dev/null || true
  ! alive "$launcher" || fail "launcher still alive"
  alive "$(cat "$FAKE_CLAUDE_PID")" || fail "worker died with its launcher"
  wait_for_file "$RUN/results/46.1.exit.json" 15
  assert_eq 0 "$(field "$RUN/results/46.1.exit.json" exit_code)"
  assert_eq exited "$(field "$RUN/results/46.1.exit.json" reason)"
}

test_refuses_to_overwrite_an_earlier_attempt() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  local status=0
  run_ticket >/dev/null 2>&1 || status=$?
  assert_eq 2 "$status" "a second attempt must pass --attempt"
  launch complete --attempt 2
  wait_for_file "$RUN/results/46.2.exit.json"
  assert_eq 2 "$(field "$RUN/results/46.2.exit.json" attempt)"
}

test_rejects_missing_arguments() {
  assert_status 2 "$PLUGIN_ROOT/scripts/run-ticket.sh" --ticket 46
}

test_an_option_missing_its_value_is_a_usage_error() {
  setup_run
  assert_status 2 run_ticket --attempt
}

test_nothing_launches_into_a_run_folder_with_no_state_file() {
  setup_run
  rm "$RUN/state.json"
  export FAKE_CLAUDE_MODE=complete
  local status=0
  run_ticket >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 4 "$status" "no approved scope"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "no state file"
  [ ! -e "$RUN/workers/46.1" ] || fail "a worker folder was created"
}

test_an_orchestrator_launches_outside_the_ticket_scope_and_owns_the_writer_pid() {
  setup_run
  export FAKE_CLAUDE_MODE=complete
  local runner=
  runner=$("$PLUGIN_ROOT/scripts/run-ticket.sh" --run-dir "$RUN" --ticket orchestrator-w1 --role orchestrator \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$WORKTREE" \
    --estimate-usd 0.25 --expected-minutes 5)
  wait_for_file "$RUN/results/orchestrator-w1.1.exit.json"
  assert_contains "$(cat "$FAKE_CLAUDE_ENV")" "ARTISAN_WRITER_PID=$runner"
  assert_contains "$(cat "$FAKE_CLAUDE_ENV")" "ARTISAN_ROLE=orchestrator"
  assert_contains "$(cat "$RUN/workers/orchestrator-w1.1/prompt.md")" "the wave is done"
}

test_a_worker_gets_its_role_and_no_writer_pid() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  assert_contains "$(cat "$FAKE_CLAUDE_ENV")" "ARTISAN_ROLE=worker"
  assert_contains "$(cat "$FAKE_CLAUDE_ENV")" "ARTISAN_WRITER_PID="$'\n'
}

test_an_orchestrator_id_must_say_so() {
  setup_run
  assert_status 2 run_ticket --role orchestrator
  assert_status 2 run_ticket --role verifier
}

test_a_worker_gets_a_name_and_accepts_messages_from_other_sessions() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--name]
[worker-46]"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" '[{"crossSessionInbound":"accept"}]'
}

test_an_orchestrator_or_verifier_gets_the_name_it_is_given_and_its_exit_record_keeps_it() {
  setup_run
  export FAKE_CLAUDE_MODE=complete
  "$PLUGIN_ROOT/scripts/run-ticket.sh" --run-dir "$RUN" --ticket verify-46 --role verifier \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$WORKTREE" \
    --estimate-usd 0.25 --expected-minutes 5 --name 'Verify #46 · "kerman" · Wave 2' >/dev/null
  wait_for_file "$RUN/results/verify-46.1.exit.json"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--name]
[Verify #46 · \"kerman\" · Wave 2]"
  assert_eq 'Verify #46 · "kerman" · Wave 2' "$(jq -r .name "$RUN/results/verify-46.1.exit.json")"
}

test_a_worker_cannot_be_given_another_name() {
  setup_run
  assert_status 2 run_ticket --name "something else"
  [ ! -e "$RUN/workers/46.1" ] || fail "a worker folder was made"
}

test_an_unnamed_orchestrator_has_no_name_in_its_exit_record() {
  setup_run
  export FAKE_CLAUDE_MODE=complete
  "$PLUGIN_ROOT/scripts/run-ticket.sh" --run-dir "$RUN" --ticket orchestrator-w1 --role orchestrator \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$WORKTREE" \
    --estimate-usd 0.25 --expected-minutes 5 >/dev/null
  wait_for_file "$RUN/results/orchestrator-w1.1.exit.json"
  assert_eq null "$(jq -c .name "$RUN/results/orchestrator-w1.1.exit.json")"
  case "$(cat "$FAKE_CLAUDE_ARGS")" in *"[--name]"*) fail "an unnamed orchestrator was given --name" ;; esac
}

# --- settable poll interval (#169) ---

test_a_bad_runner_poll_interval_is_refused_before_anything_starts() {
  setup_run
  local status=0
  ARTISAN_RUNNER_POLL_SECONDS=soon FAKE_CLAUDE_MODE=complete run_ticket >/dev/null 2>"$TEST_TMPDIR/err" || status=$?
  assert_eq 2 "$status" "a bad ARTISAN_RUNNER_POLL_SECONDS"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "ARTISAN_RUNNER_POLL_SECONDS"
  [ ! -e "$RUN/workers/46.1" ] || fail "a worker folder was made"
}

test_a_short_runner_poll_interval_still_leaves_the_exit_record() {
  setup_run
  ARTISAN_RUNNER_POLL_SECONDS=0.05 launch complete
  wait_for_file "$EXIT_RECORD"
  assert_eq 0 "$(jq -r .exit_code "$EXIT_RECORD")"
}

# --- a denied tool never waits on a prompt (#187) ---

# Under the cmux shim (its PermissionRequest hook first on PATH), a session
# started with the headless arguments every launch site uses is denied the
# tool at once, ends, and its exit record counts the denial.
test_a_denied_tool_under_the_shim_ends_promptly_with_the_denial_recorded() {
  setup_run
  . "$PLUGIN_ROOT/scripts/lib/headless-lib.sh"
  headless_args "Read,Bash(ls:*)"
  export FAKE_SHIM_LOG="$TEST_TMPDIR/shim.log"
  PATH="$TESTS_DIR/fixtures/fake-cmux-shim:$PATH"
  launch deny --deadline-seconds 20 -- "${HEADLESS_ARGS[@]}"
  wait_for_file "$EXIT_RECORD" 15
  assert_eq exited "$(field "$EXIT_RECORD" reason)" "denied at once, not stopped at the deadline"
  assert_eq 1 "$(field "$EXIT_RECORD" permission_denials)"
  assert_eq Bash "$(jq -r '.permission_denials[0].tool_name' "$RUN/workers/46.1/output.json")"
  assert_eq shim "$(cat "$FAKE_SHIM_LOG")" "the shim started the session"
  assert_contains "$(cat "$FAKE_CLAUDE_ARGS")" "[--permission-mode]
[dontAsk]"
}

# The control: the same session under the shim without the headless
# arguments waits on the prompt until its deadline stops it.
test_without_the_headless_arguments_the_shim_makes_a_denied_tool_wait() {
  setup_run
  PATH="$TESTS_DIR/fixtures/fake-cmux-shim:$PATH"
  launch deny --deadline-seconds 2 -- --permission-mode acceptEdits --allowedTools "Read"
  wait_for_file "$EXIT_RECORD" 15
  assert_eq deadline "$(field "$EXIT_RECORD" reason)"
  assert_eq 0 "$(field "$EXIT_RECORD" permission_denials)"
}

test_an_exit_record_counts_no_denials_for_a_session_denied_nothing() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  assert_eq 0 "$(field "$EXIT_RECORD" permission_denials)"
}

test_an_add_dir_target_under_a_claude_folder_is_refused_before_the_session_starts() {
  setup_run
  export FAKE_CLAUDE_MODE=complete
  local out=
  out=$(run_ticket -- --add-dir "$TEST_TMPDIR/repo/.claude/worktrees/w/results" 2>&1) && fail "launched with a write target under .claude/"
  assert_contains "$out" "can't write under a .claude/ folder"
  assert_contains "$out" "$TEST_TMPDIR/repo/.claude"
  [ ! -e "$FAKE_CLAUDE_ARGS" ] || fail "the session started"
  [ ! -d "$RUN/workers" ] || fail "a worker folder was made"
}

test_an_add_dir_target_elsewhere_still_launches() {
  setup_run
  launch complete -- --add-dir "$TEST_TMPDIR/claudette/.claudex/results"
  wait_for_file "$EXIT_RECORD"
  assert_eq 0 "$(field "$EXIT_RECORD" exit_code)"
}

# #738: a worker's brief lists the findings this run already filed for
# triage, so the worker can name one in "same_as" instead of investigating it
# again; a run that filed none adds no list, and an orchestrator gets none.
test_a_worker_brief_lists_the_findings_the_run_filed_for_triage() {
  setup_run
  jq '. + {findings: [
        {from: "40", seq: 1, title: "ssh to itself", script: "worker-suite.sh", error: "ssh refused"},
        {from: "41", seq: 1, title: "Seen again", script: "worker-suite.sh", error: "ssh refused"},
        {from: "41", seq: 2, title: "Gate is slow"}],
      relays: [
        {from: "40", seq: 1, target: "", action: "triage", issue: "https://github.com/o/r/issues/90"},
        {from: "41", seq: 1, target: "", action: "triage", issue: "https://github.com/o/r/issues/90", same_as: "https://github.com/o/r/issues/90"},
        {from: "41", seq: 2, target: "", action: "triage", issue: "https://github.com/o/r/issues/91"}]}' \
    "$RUN/state.json" >"$RUN/state.tmp" && mv "$RUN/state.tmp" "$RUN/state.json"
  launch complete
  wait_for_file "$EXIT_RECORD"
  local brief=
  brief=$(cat "$RUN/workers/46.1/prompt.md")
  assert_contains "$brief" "same_as"
  assert_contains "$brief" "- #90: ssh to itself (worker-suite.sh: ssh refused), found by #40"
  assert_contains "$brief" "- #91: Gate is slow, found by #41"
  assert_eq 1 "$(grep -c '#90' "$RUN/workers/46.1/prompt.md")"
}

test_a_brief_has_no_findings_list_when_the_run_filed_none() {
  setup_run
  launch complete
  wait_for_file "$EXIT_RECORD"
  case "$(cat "$RUN/workers/46.1/prompt.md")" in
    *same_as*) fail "a run with no filed findings listed some" ;;
  esac
}
