# worker-suite.sh (#406, #543): a worker's full suite before hand-in, against
# the worker's own commit: on the suite host (suite_host in host.json) when one
# is set, else as a worker CI run on its branch when the project has a gate
# workflow, else nothing runs and the worker runs the guard and covering tests.

WS="$PLUGIN_ROOT/scripts/worker-suite.sh"

# A project whose recorded suite writes the commit it ran on (git HEAD) to
# $TEST_TMPDIR/ran, prints a run.sh-style summary line, and fails when
# FAIL_SUITE is in its tree. A main checkout on main, and a worker's
# worktree on agent/1 one commit ahead of it.
setup_project() {
  P="$TEST_TMPDIR/proj" W="$TEST_TMPDIR/wt"
  mkdir -p "$P"
  git -C "$P" init -q -b main
  cat >"$P/suite.sh" <<SH
#!/bin/sh
git rev-parse HEAD >'$TEST_TMPDIR/ran'
pwd >'$TEST_TMPDIR/ran-in'
if [ -e FAIL_SUITE ]; then echo "FAIL other: test_elsewhere"; echo "9 passed, 1 failed"; exit 1; fi
echo "10 passed, 0 failed"
SH
  chmod +x "$P/suite.sh"
  printf '# Standards\n\n## Checks\n\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: a FAIL_SUITE file\n' >"$P/CODING_STANDARDS.md"
  git -C "$P" add -A && git -C "$P" commit -q -m base
  git -C "$P" worktree add -q -b agent/1 "$W"
  echo change >"$W/feature.txt"
  git -C "$W" add -A && git -C "$W" commit -q -m "the worker's change"
}

# A fake ssh in front of PATH: it answers the probe when $FAKE_SSH_UP is set
# (and logs each call); a remote command runs here, in a shell, as the remote
# would run it.
fake_ssh() {
  mkdir -p "$TEST_TMPDIR/bin"
  cat >"$TEST_TMPDIR/bin/ssh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_SSH_LOG"
[ -n "${FAKE_SSH_UP:-}" ] || { echo "ssh: connect to host suite-box port 22: Operation timed out" >&2; exit 255; }
for last; do :; done
exec sh -c "$last"
SH
  chmod +x "$TEST_TMPDIR/bin/ssh"
  export PATH="$TEST_TMPDIR/bin:$PATH" FAKE_SSH_LOG="$TEST_TMPDIR/ssh.log"
}

OUT= RC=
ws_run() { RC=0; OUT=$(cd "$W" && "$WS" run --host suite-box --log "$TEST_TMPDIR/suite.log" "$@" 2>"$TEST_TMPDIR/ws.err") || RC=$?; }

test_ws_reachable_runs_the_full_suite_there_on_the_workers_commit() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "$(git -C "$W" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/ran")" "the suite ran on the worker's commit"
  [ "$(git -C "$P" rev-parse HEAD)" != "$(cat "$TEST_TMPDIR/ran")" ] || fail "ran on the main checkout's branch"
  case $(cat "$TEST_TMPDIR/ran-in") in "$W"|"$P") fail "ran in a local checkout, not a clone on the host" ;; esac
  assert_contains "$(head -1 "$FAKE_SSH_LOG")" "suite-box true"
  assert_eq "suite-box true true 10 0 ./suite.sh" \
    "$(jq -r '"\(.where) \(.ran) \(.passed) \(.counts.passed) \(.counts.failed) \(.command)"' <<<"$OUT")"
  assert_eq "$(git -C "$W" rev-parse HEAD)" "$(jq -r .commit <<<"$OUT")"
  assert_eq "10 passed, 0 failed" "$(jq -r .summary <<<"$OUT")"
  assert_eq "" "$(git -C "$W" for-each-ref refs/artisan-gate)" "no ref left behind"
}

test_ws_a_failing_full_suite_is_red_with_its_counts() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  touch "$W/FAIL_SUITE"; git -C "$W" add -A; git -C "$W" commit -q -m "breaks a test elsewhere"
  ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq "false 9 1" "$(jq -r '"\(.passed) \(.counts.passed) \(.counts.failed)"' <<<"$OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/suite.log")" "FAIL other: test_elsewhere"
}

test_ws_unreachable_runs_nothing_and_says_to_run_guard_and_covering_tests_here() {
  setup_project; fake_ssh; unset FAKE_SSH_UP
  ws_run
  assert_eq 17 "$RC" "$OUT"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the full suite ran though the PC is unreachable"
  assert_eq "local false" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "suite-box did not answer ssh"
  assert_contains "$(jq -r .instead <<<"$OUT")" "guard tests and the covering tests"
}

test_ws_a_link_that_drops_after_the_probe_falls_back_too() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  # The probe answers; the run's connection fails as ssh does (255).
  cat >"$TEST_TMPDIR/bin/ssh" <<'SH'
#!/bin/sh
case "$*" in *' true') exit 0 ;; esac
exit 255
SH
  ws_run
  assert_eq 17 "$RC" "$OUT"
  assert_eq "local false" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "ran here"
}

test_ws_no_host_configured_falls_back() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  RC=0; OUT=$(cd "$W" && "$WS" run --host "" --log "$TEST_TMPDIR/suite.log" 2>/dev/null) || RC=$?
  assert_eq 17 "$RC" "$OUT"
  assert_contains "$(jq -r .why <<<"$OUT")" "no suite host"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called with no host"
}

test_ws_refuses_uncommitted_work() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  echo more >>"$W/feature.txt"
  ws_run
  assert_eq 1 "$RC"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "commit"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "ran on a dirty tree"
}

test_ws_no_recorded_checks_is_16() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  git -C "$W" rm -q CODING_STANDARDS.md; git -C "$W" commit -q -m "no checks"
  ws_run
  assert_eq 16 "$RC" "$OUT"
  assert_eq false "$(jq -r .ran <<<"$OUT")"
}

# #543: the order. 1: the suite host the machine's host.json names.
suite_host_setting() { # value
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  jq --arg h "$1" '.suite_host = $h' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

ws_default() { RC=0; OUT=$(cd "$W" && "$WS" run --log "$TEST_TMPDIR/suite.log" "$@" 2>"$TEST_TMPDIR/ws.err") || RC=$?; }

# A gate workflow, a bare origin and the fake gh.
gate_workflow() {
  mkdir -p "$P/.artisan-agent"
  printf 'ci_gate:\n  workflow: ci.yml\n' >"$P/.artisan-agent/config.yml"
  git clone -q --bare "$P" "$TEST_TMPDIR/origin.git"
  git -C "$P" remote add origin "$TEST_TMPDIR/origin.git"
  export FAKE_GH_DIR="$TEST_TMPDIR/gh" FAKE_GH_REMOTE="$TEST_TMPDIR/origin.git" ARTISAN_CI_POLL_SECONDS=0
  mkdir -p "$FAKE_GH_DIR"
  export PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
}

test_ws_order_a_suite_host_in_host_json_runs_the_suite_there_even_with_a_gate_workflow() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1; gate_workflow
  suite_host_setting build-box
  ws_default
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "build-box true" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  assert_contains "$(head -1 "$FAKE_SSH_LOG")" "build-box true"
  [ ! -e "$FAKE_GH_DIR/calls" ] || fail "CI was called with a suite host set"
}

test_ws_order_with_no_suite_host_a_gate_workflow_runs_it_as_a_worker_ci_run() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1; gate_workflow
  ws_default --repo local/sample
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "ci true true" "$(jq -r '"\(.where) \(.ran) \(.passed)"' <<<"$OUT")"
  assert_eq "$(git -C "$W" rev-parse HEAD) success ci.yml" "$(jq -r '"\(.commit) \(.ci_run.conclusion) \(.ci_run.workflow)"' <<<"$OUT")"
  assert_eq ci.yml "$(jq -r .command <<<"$OUT")" "the gate workflow ran, not the recorded command"
  assert_eq "$(git -C "$W" rev-parse HEAD)" "$(git -C "$TEST_TMPDIR/origin.git" rev-parse refs/heads/agent/1)" "the branch was pushed"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called with no suite host"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the suite ran here"
}

test_ws_order_with_no_suite_host_and_no_gate_workflow_nothing_runs() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_default
  assert_eq 17 "$RC" "$OUT"
  assert_eq "local false" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "no suite host"
  assert_contains "$(jq -r .instead <<<"$OUT")" "guard tests and the covering tests"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called with no suite host: $(cat "$FAKE_SSH_LOG")"
}

test_ws_the_default_branch_is_never_pushed_for_a_ci_run() {
  setup_project; fake_ssh; gate_workflow
  git -C "$P" add -A && git -C "$P" commit -q -m "gate workflow"
  RC=0; OUT=$(cd "$P" && "$WS" run --repo local/sample --log "$TEST_TMPDIR/suite.log" 2>/dev/null) || RC=$?
  assert_eq 17 "$RC" "$OUT"
  assert_contains "$(jq -r .why <<<"$OUT")" "default branch"
  [ ! -e "$FAKE_GH_DIR/calls" ] || fail "CI was called from the default branch"
}

test_ws_an_old_fallback_host_in_the_project_config_still_works() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  mkdir -p "$P/.artisan-agent"
  printf 'ci_gate:\n  fallback_host: old-box\n' >"$P/.artisan-agent/config.yml"
  ws_default
  assert_eq old-box "$(jq -r .where <<<"$OUT")"
  suite_host_setting ""
  ws_default
  assert_eq 17 "$RC" "the machine's empty suite_host says none: $OUT"
}

test_ws_a_silent_suite_that_exits_1_is_red_not_a_fallback() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_run --command "exit 1"
  assert_eq 7 "$RC" "$OUT"
  assert_eq "suite-box true false" "$(jq -r '"\(.where) \(.ran) \(.passed)"' <<<"$OUT")"
}

# #423: the preflight wave.sh launch runs before it dispatches anyone. The
# recorded suite starts on the host and is given a few seconds: failing in
# them is a host whose build is broken (dotnet not on PATH in a
# non-interactive shell), which would fail every worker the same way.
ws_preflight() { RC=0; OUT=$(cd "$P" && "$WS" preflight --host suite-box --log "$TEST_TMPDIR/pre.log" "$@" 2>"$TEST_TMPDIR/ws.err") || RC=$?; }

test_ws_preflight_a_suite_that_fails_within_seconds_is_a_broken_host() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_preflight --command "echo 'dotnet: command not found' >&2; exit 127"
  assert_eq 7 "$RC" "$OUT"
  assert_eq "suite-box false" "$(jq -r '"\(.where) \(.ok)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "failed within"
  assert_contains "$(jq -r .tail <<<"$OUT")" "dotnet: command not found"
  assert_eq "$(git -C "$P" rev-parse HEAD)" "$(jq -r .commit <<<"$OUT")"
}

test_ws_preflight_a_suite_still_running_after_its_seconds_is_a_working_host() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_preflight --seconds 1 --command "sleep 5; exit 1"
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true" "$(jq -r '"\(.where) \(.ok)"' <<<"$OUT")"
}

test_ws_preflight_runs_the_recorded_suite_on_the_checkouts_commit() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ws_preflight
  assert_eq 0 "$RC" "$OUT"
  assert_eq "$(git -C "$P" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/ran")"
}

test_ws_preflight_an_unreachable_host_is_no_refusal() {
  setup_project; fake_ssh; unset FAKE_SSH_UP
  ws_preflight
  assert_eq 17 "$RC" "$OUT"
  assert_contains "$(jq -r .why <<<"$OUT")" "did not answer ssh"
}

test_ws_preflight_with_no_recorded_checks_is_16_and_calls_no_host() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  git -C "$P" rm -q CODING_STANDARDS.md; git -C "$P" commit -q -m "no checks"
  ws_preflight
  assert_eq 16 "$RC" "$OUT"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called with nothing to run"
}

# A host with no working `timeout` (macOS has none) still gives the suite its
# seconds: the preflight times it itself rather than taking the host as
# working unchecked (#423 attempt 2: macOS CI went green without running it).
no_timeout_on_host() {
  printf '#!/bin/sh\nexit 127\n' >"$TEST_TMPDIR/bin/timeout"
  chmod +x "$TEST_TMPDIR/bin/timeout"
}

test_ws_preflight_without_timeout_a_suite_failing_at_once_is_a_broken_host() {
  setup_project; fake_ssh; no_timeout_on_host; export FAKE_SSH_UP=1
  ws_preflight --command "echo 'dotnet: command not found' >&2; exit 127"
  assert_eq 7 "$RC" "$OUT"
  assert_contains "$(jq -r .tail <<<"$OUT")" "dotnet: command not found"
}

test_ws_preflight_without_timeout_runs_the_recorded_suite() {
  setup_project; fake_ssh; no_timeout_on_host; export FAKE_SSH_UP=1
  ws_preflight
  assert_eq 0 "$RC" "$OUT"
  assert_eq "$(git -C "$P" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/ran")"
}

test_ws_preflight_without_timeout_stops_a_suite_still_running_after_its_seconds() {
  setup_project; fake_ssh; no_timeout_on_host; export FAKE_SSH_UP=1
  local t0=$SECONDS
  ws_preflight --seconds 1 --command "sleep 8; exit 1"
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ $((SECONDS - t0)) -lt 6 ] || fail "the suite was not stopped at its seconds: $((SECONDS - t0))s"
}

# #438: on the suite host itself the suite runs here, in a fresh clone, with no
# ssh. The machine is the host when its hostname is the host's name, or when
# ARTISAN_SUITE_HOST_NAMES (a machine setting) lists the host's name.
test_ws_on_the_suite_host_it_runs_locally_in_a_fresh_clone_with_no_ssh() {
  setup_project; fake_ssh; unset FAKE_SSH_UP
  export ARTISAN_SUITE_HOST_NAMES="other-name suite-box"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true true 10" "$(jq -r '"\(.where) \(.ran) \(.passed) \(.counts.passed)"' <<<"$OUT")"
  assert_eq "$(git -C "$W" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/ran")" "ran on the worker's commit"
  case $(cat "$TEST_TMPDIR/ran-in") in "$W"|"$P") fail "ran in the worktree, not a fresh clone" ;; esac
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called on the suite host: $(cat "$FAKE_SSH_LOG")"
  assert_eq "" "$(git -C "$W" for-each-ref refs/artisan-gate)" "no ref left behind"
  [ ! -e "$(cat "$TEST_TMPDIR/ran-in")" ] || fail "the clone was left behind"
}

test_ws_the_hostname_alone_makes_the_machine_the_suite_host() {
  setup_project; fake_ssh; unset FAKE_SSH_UP ARTISAN_SUITE_HOST_NAMES
  local me=; me=$(hostname -s 2>/dev/null || hostname)
  RC=0; OUT=$(cd "$W" && "$WS" run --host "$me" --log "$TEST_TMPDIR/suite.log" 2>/dev/null) || RC=$?
  assert_eq 0 "$RC" "$OUT"
  assert_eq "$me true" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called"
}

test_ws_on_the_suite_host_a_red_suite_is_red_not_skipped() {
  setup_project; fake_ssh; unset FAKE_SSH_UP
  export ARTISAN_SUITE_HOST_NAMES=suite-box
  touch "$W/FAIL_SUITE"; git -C "$W" add -A; git -C "$W" commit -q -m "breaks a test"
  ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq "true false 1" "$(jq -r '"\(.ran) \(.passed) \(.counts.failed)"' <<<"$OUT")"
}

test_ws_a_different_host_still_goes_over_the_remote_transport() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  export ARTISAN_SUITE_HOST_NAMES="not-suite-box"
  ws_run
  assert_eq 0 "$RC" "$OUT"
  assert_contains "$(head -1 "$FAKE_SSH_LOG")" "suite-box true"
}

# #570: the machine's own names, recorded in host.json at machine setup, make it
# the suite host without the environment variable.
own_names() { # json array: host.json's own_names
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  jq --argjson n "$1" '.own_names = $n' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

test_ws_a_suite_host_among_host_jsons_own_names_runs_locally_with_no_ssh() {
  setup_project; fake_ssh; unset FAKE_SSH_UP ARTISAN_SUITE_HOST_NAMES
  suite_host_setting suite-box; own_names '["pc","suite-box"]'
  ws_default
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true true" "$(jq -r '"\(.where) \(.ran) \(.passed)"' <<<"$OUT")"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called: $(cat "$FAKE_SSH_LOG")"
}

test_ws_a_suite_host_not_among_the_own_names_is_reached_with_plain_ssh() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1; unset ARTISAN_SUITE_HOST_NAMES
  suite_host_setting build-box; own_names '["suite-box","build-box-2"]'
  ws_default
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_contains "$(head -1 "$FAKE_SSH_LOG")" "build-box true"
}

test_ws_preflight_on_the_suite_host_runs_locally() {
  setup_project; fake_ssh; unset FAKE_SSH_UP
  export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_preflight
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true" "$(jq -r '"\(.where) \(.ok)"' <<<"$OUT")"
  assert_eq "$(git -C "$P" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/ran")"
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh was called"
  ws_preflight --command "echo 'dotnet: command not found' >&2; exit 127"
  assert_eq 7 "$RC" "$OUT"
  assert_contains "$(jq -r .tail <<<"$OUT")" "dotnet: command not found"
}

# #479: the clone runs the project's worktree_setup before the suite, so a
# project whose suite needs installed dependencies has them there. A failing
# setup is reported as setup, not as a red suite; a command-not-found refusal
# names the missing tool.
set_setup() {
  mkdir -p "$P/.artisan-agent"
  printf "worktree_setup: '%s'\n" "$1" >"$P/.artisan-agent/config.yml"
  [ -z "${2:-}" ] || printf 'worktree_setup_timeout: %s\n' "$2" >>"$P/.artisan-agent/config.yml"
}

test_ws_the_clone_runs_worktree_setup_before_the_suite() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  set_setup 'echo ready >setup-ran'
  # the suite passes only when setup ran first, in the same clone
  printf '#!/bin/sh\n[ -e setup-ran ] || { echo "vitest: not found"; exit 127; }\necho "3 passed, 0 failed"\n' >"$W/suite.sh"
  git -C "$W" commit -q -am "suite needs setup"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq 3 "$(jq -r .counts.passed <<<"$OUT")"
}

test_ws_on_the_suite_host_the_clone_runs_worktree_setup_too() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup 'echo ready >setup-ran'
  printf '#!/bin/sh\n[ -e setup-ran ] || exit 127\necho "3 passed, 0 failed"\n' >"$W/suite.sh"
  git -C "$W" commit -q -am "suite needs setup"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
}

test_ws_a_failing_setup_is_a_setup_failure_not_a_red_suite() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  set_setup 'echo "npm ERR! network" >&2; exit 3'
  ws_run
  assert_eq 17 "$RC" "$OUT"
  assert_eq "false setup" "$(jq -r '"\(.ran) \(.reason)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "setup"
  assert_contains "$(jq -r .why <<<"$OUT")" "exited 3"
  assert_contains "$(cat "$TEST_TMPDIR/suite.log")" "npm ERR! network"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the suite ran after a failed setup"
}

test_ws_a_setup_past_its_time_limit_is_a_setup_failure() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  set_setup 'sleep 30' 1
  local t0=$SECONDS
  ws_run
  assert_eq 17 "$RC" "$OUT"
  assert_eq setup "$(jq -r .reason <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "timeout after 1s"
  [ $((SECONDS - t0)) -lt 10 ] || fail "setup was not stopped at its limit"
}

test_ws_preflight_a_failing_setup_is_reported_as_setup() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup 'echo "npm ERR! network" >&2; exit 3'
  ws_preflight
  assert_eq 7 "$RC" "$OUT"
  assert_eq "false setup" "$(jq -r '"\(.ok) \(.reason)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "worktree_setup failed"
  assert_contains "$(jq -r .tail <<<"$OUT")" "npm ERR! network"
}

test_ws_preflight_a_command_not_found_names_the_missing_tool() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_preflight --command "echo 'sh: 1: vitest: not found' >&2; exit 127"
  assert_eq 7 "$RC" "$OUT"
  assert_eq "missing-tool" "$(jq -r .reason <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "vitest"
  assert_contains "$(jq -r .why <<<"$OUT")" "PATH"
  ws_preflight --command "echo 'bash: dotnet: command not found' >&2; exit 127"
  assert_contains "$(jq -r .why <<<"$OUT")" "dotnet"
}

test_ws_preflight_a_setup_that_cannot_find_its_tool_names_it() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup 'npm ci'
  mkdir -p "$TEST_TMPDIR/nobin"; printf '#!/bin/sh\necho "sh: 1: npm: not found" >&2; exit 127\n' >"$TEST_TMPDIR/nobin/npm"; chmod +x "$TEST_TMPDIR/nobin/npm"
  PATH="$TEST_TMPDIR/nobin:$PATH" ws_preflight
  assert_eq 7 "$RC" "$OUT"
  assert_eq setup "$(jq -r .reason <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "npm"
  assert_contains "$(jq -r .why <<<"$OUT")" "PATH"
}

test_ws_preflight_not_found_text_in_a_suite_that_did_not_exit_127_is_no_missing_tool() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_preflight --command "echo 'Error: not found' >&2; exit 1"
  assert_eq 7 "$RC" "$OUT"
  assert_eq "" "$(jq -r '.reason // ""' <<<"$OUT")"
}

# A CI run with no verdict still makes a valid tests.full_suite.
test_ws_a_ci_run_with_no_verdict_is_19_and_says_what_ran_instead() {
  setup_project; fake_ssh; gate_workflow
  git -C "$P" remote set-url origin "$TEST_TMPDIR/nowhere.git"
  ws_default --repo local/sample
  assert_eq 19 "$RC" "$OUT"
  assert_eq "ci false" "$(jq -r '"\(.where) \(.ran)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "could not push"
  assert_contains "$(jq -r .instead <<<"$OUT")" "guard tests and the covering tests"
}

# The results ledger (#546, ADR 0006): the suite's result goes into the run's
# ledger, written by checks.sh, and a hand-in runs each recorded check once.
test_ws_the_suites_result_goes_into_the_ledger() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  ARTISAN_RUN_DIR="$TEST_TMPDIR/run" ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  entry=$(jq -r .ledger <<<"$OUT")
  assert_contains "$entry" "$TEST_TMPDIR/run/ledger/"
  [ -f "$entry" ] || fail "the record's ledger names no file: $entry"
  assert_eq "$(git -C "$W" rev-parse 'HEAD^{tree}') ./suite.sh true suite-box" \
    "$(jq -r '"\(.tree) \(.command) \(.passed) \(.environment.host)"' "$entry")"
  assert_contains "$(cat "$(jq -r .log "$entry")")" "10 passed, 0 failed"
  tree=$(git -C "$W" rev-parse 'HEAD^{tree}')
  assert_eq 1 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --ledger "$TEST_TMPDIR/run/ledger" --tree "$tree" --command ./suite.sh | jq length)" "offered for reuse"
}

test_ws_without_a_run_folder_the_suite_still_runs_and_says_why_no_entry() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  unset ARTISAN_RUN_DIR
  ws_run
  assert_eq 0 "$RC" "$OUT"
  assert_eq null "$(jq -c .ledger <<<"$OUT")"
  assert_contains "$(jq -r .ledger_why <<<"$OUT")" "no ledger"
}

test_ws_checks_already_ledgered_for_the_commit_are_not_run_again() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: x\n- `echo lint ok`: proven to fail on 2026-11-22, breaking: y\n' >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two checks"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || fail "checks.sh run failed"
  rm -f "$TEST_TMPDIR/ran"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the suite ran each check a second time"
  assert_eq "ledger true true 2" "$(jq -r '"\(.where) \(.ran) \(.passed) \(.ledger | length)"' <<<"$OUT")"
  for e in $(jq -r '.ledger[]' <<<"$OUT"); do [ -f "$e" ] || fail "no entry at $e"; done
  : >"$FAKE_SSH_LOG"; ws_run
  assert_eq "" "$(cat "$FAKE_SSH_LOG")" "nothing sent to the host"
}

# Only a green entry is reused (#723): a red one runs again, so a flaky
# failure can be rerun on the same tree without a new commit.
test_ws_a_red_ledgered_check_runs_again_and_a_green_one_does_not() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: x\n- `false`: proven to fail on 2026-11-22, breaking: y\n' >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two checks, one red"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || true
  rm -f "$TEST_TMPDIR/ran"
  ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq "suite-box false false 1" "$(jq -r '"\(.where) \(.passed) \(.command) \(.ledger_reused | length)"' <<<"$OUT")"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the green ledgered check ran a second time"
}

test_ws_a_failed_ledger_lookup_says_so_and_runs_the_check() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  mkdir -p "$ARTISAN_RUN_DIR/ledger"
  # a ledger folder that can't be read makes checks.sh ledger fail
  chmod 000 "$ARTISAN_RUN_DIR/ledger"
  ws_run
  chmod 755 "$ARTISAN_RUN_DIR/ledger"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "worker-suite.sh: ledger lookup failed for ./suite.sh"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the check did not run: $OUT $(cat "$TEST_TMPDIR/ws.err")"
}

test_ws_each_failed_lookup_of_several_checks_is_said_a_ci_only_one_included() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: x\n- `echo e2e ok`: proven to fail on 2026-11-22, breaking: y (needs: ci)\n' >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two checks, one for CI"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  mkdir -p "$ARTISAN_RUN_DIR/ledger"
  chmod 000 "$ARTISAN_RUN_DIR/ledger"
  ws_run
  chmod 755 "$ARTISAN_RUN_DIR/ledger"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "ledger lookup failed for ./suite.sh"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "ledger lookup failed for echo e2e ok"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the suite did not run: $OUT $(cat "$TEST_TMPDIR/ws.err")"
}

test_ws_a_flaky_red_suite_runs_again_on_the_same_tree() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `test ! -e %s/flaky && ./suite.sh`: proven to fail on 2026-11-22, breaking: x\n' "$TEST_TMPDIR" >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "a flaky suite"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  touch "$TEST_TMPDIR/flaky"
  ws_run
  assert_eq 7 "$RC" "$OUT"
  rm "$TEST_TMPDIR/flaky"; rm -f "$TEST_TMPDIR/ran"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true" "$(jq -r '"\(.where) \(.passed)"' <<<"$OUT")"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the suite did not run again after a red entry"
  [ -f "$(jq -r .ledger <<<"$OUT")" ] || fail "the green rerun was not ledgered: $OUT"
  : >"$FAKE_SSH_LOG"; ws_run
  assert_eq "ledger true" "$(jq -r '"\(.where) \(.passed)"' <<<"$OUT")" \
    "the green entry is reused: $OUT $(cat "$TEST_TMPDIR/ws.err") ledger: $(cat "$ARTISAN_RUN_DIR"/ledger/*.json)"
  assert_eq "" "$(cat "$FAKE_SSH_LOG")" "nothing sent to the host"
}

# The wall clock steps back (WSL2, about 2s): a run timed across the step
# would count negative seconds, which checks.sh record refuses, and the green
# entry would be lost (#879). From here every `date +%s` reads 2s earlier than
# the one before.
clock_steps_back() {
  cat >"$TEST_TMPDIR/bin/date" <<SH
#!/bin/sh
[ "\$*" = +%s ] || exec $(command -v date) "\$@"
n=\$(cat '$TEST_TMPDIR/clock' 2>/dev/null || echo 2000000000)
echo \$((n - 2)) >'$TEST_TMPDIR/clock'
echo \$n
SH
  chmod +x "$TEST_TMPDIR/bin/date"
}

# stepped_run checks-markdown: a worker's run of those checks while the clock
# steps back.
stepped_run() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n%b' "$1" >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q --allow-empty -am "the checks"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  # seconds come from the monotonic clock (#872): a fixed one times the run at 0
  echo "100.00 0.00" >"$TEST_TMPDIR/uptime"
  export ARTISAN_UPTIME_FILE="$TEST_TMPDIR/uptime"
  clock_steps_back
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq 0 "$(jq -r .seconds <<<"$OUT")" "a run is never timed below zero"
  [ -f "$(jq -r .ledger <<<"$OUT")" ] || fail "the green run was not ledgered: $OUT"
}

# ledgered command: how many green entries the run's tree has for command.
ledgered() {
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$(git rev-parse 'HEAD^{tree}')" --command "$1") | jq length
}

test_ws_a_green_run_is_ledgered_when_the_clock_steps_back_during_it() {
  stepped_run '- `./suite.sh`\n'
  assert_eq 1 "$(ledgered ./suite.sh)"
}

test_ws_a_joined_run_is_ledgered_per_check_when_the_clock_steps_back() {
  stepped_run '- `./suite.sh`\n- `echo lint`\n'
  assert_eq "1 1" "$(ledgered ./suite.sh) $(ledgered 'echo lint')"
}

test_ws_a_run_leaving_out_a_ci_check_is_ledgered_when_the_clock_steps_back() {
  stepped_run '- `./suite.sh`\n- `true` (needs: ci)\n'
  assert_eq 1 "$(jq '.left_out | length' <<<"$OUT")"
  assert_eq 1 "$(ledgered ./suite.sh)"
}

# A green joined rerun is ledgered under each check's own command too (#740),
# so a third run on the same tree finds every check green and runs nothing.
test_ws_a_green_joined_rerun_is_ledgered_under_each_checks_own_command() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `test ! -e %s/flaky && echo a`: proven to fail on 2026-11-22, breaking: x\n- `test ! -e %s/flaky && echo b`: proven to fail on 2026-11-22, breaking: y\n' "$TEST_TMPDIR" "$TEST_TMPDIR" >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two flaky checks"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  touch "$TEST_TMPDIR/flaky"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || true
  rm "$TEST_TMPDIR/flaky"
  # The likely cause of the failure under load (#915): the wall clock stepped
  # back during this run and a green entry was lost (#879).
  clock_steps_back
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true" "$(jq -r '"\(.where) \(.passed)"' <<<"$OUT")" "the red checks ran again, joined"
  : >"$FAKE_SSH_LOG"; ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "ledger true 2" "$(jq -r '"\(.where) \(.passed) \(.ledger | length)"' <<<"$OUT")" "each check's green entry is reused"
  assert_eq "" "$(cat "$FAKE_SSH_LOG")" "nothing sent to the host"
}

# The same when one check is reused and the other two rerun joined (#740).
test_ws_a_green_joined_rerun_beside_a_reused_check_is_ledgered_under_each_command() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `echo ok`: proven to fail on 2026-11-22, breaking: w\n- `test ! -e %s/flaky && echo a`: proven to fail on 2026-11-22, breaking: x\n- `test ! -e %s/flaky && echo b`: proven to fail on 2026-11-22, breaking: y\n' "$TEST_TMPDIR" "$TEST_TMPDIR" >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "one steady check, two flaky"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  touch "$TEST_TMPDIR/flaky"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || true
  rm "$TEST_TMPDIR/flaky"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true 1" "$(jq -r '"\(.where) \(.passed) \(.ledger_reused | length)"' <<<"$OUT")" "two checks rerun joined, one reused"
  : >"$FAKE_SSH_LOG"; ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "ledger true 3" "$(jq -r '"\(.where) \(.passed) \(.ledger | length)"' <<<"$OUT")" "every check's green entry is reused"
  assert_eq "" "$(cat "$FAKE_SSH_LOG")" "nothing sent to the host"
}

# A red joined rerun can't say which check failed, so it adds no entry under a
# check's own command (#740).
test_ws_a_red_joined_rerun_adds_no_entry_under_a_checks_own_command() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `echo a`: proven to fail on 2026-11-22, breaking: x\n- `false`: proven to fail on 2026-11-22, breaking: y\n' >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two checks, one red"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  tree=$(git -C "$W" rev-parse 'HEAD^{tree}')
  ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq 0 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$tree" --command 'echo a' | jq length)"
  assert_eq 0 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$tree" --command false | jq length)"
  : >"$FAKE_SSH_LOG"; ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq "suite-box 0" "$(jq -r '"\(.where) \(.ledger_reused | length)"' <<<"$OUT")" "both checks run again, none reused"
  assert_contains "$(jq -r .command <<<"$OUT")" "echo a"
  assert_contains "$(jq -r .command <<<"$OUT")" "false"
  [ -s "$FAKE_SSH_LOG" ] || fail "nothing sent to the host on the next run"
}

test_ws_only_the_checks_missing_from_the_ledger_run_on_the_host() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: x\n- `echo lint >>%s/lint-ran`: proven to fail on 2026-11-22, breaking: y\n' "$TEST_TMPDIR" >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "two checks"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  tree=$(git -C "$W" rev-parse 'HEAD^{tree}')
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || fail "checks.sh run failed"
  # the suite's own entry is gone (as when it needs what this machine lacks)
  for f in "$TEST_TMPDIR"/run/ledger/*.json; do jq -e '.command == "./suite.sh"' "$f" >/dev/null && rm "$f"; done
  rm -f "$TEST_TMPDIR/ran"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the missing check did not run"
  assert_eq 1 "$(wc -l <"$TEST_TMPDIR/lint-ran" | tr -d ' ')" "the ledgered check ran a second time"
  assert_eq "./suite.sh" "$(jq -r .command <<<"$OUT")"
  assert_eq 1 "$(jq '.ledger_reused | length' <<<"$OUT")"
  [ -f "$(jq -r .ledger <<<"$OUT")" ] || fail "no entry for the check run on the host"
  assert_eq 1 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$tree" --command ./suite.sh | jq length)" "the host's run is ledgered under its own command"
}

# Missing checks are joined as checks.sh suite joins them, each in its own
# subshell, so one check's ; or || can't hide another's failure.
test_ws_a_missing_checks_failure_is_not_hidden_by_the_next_checks_semicolon() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '# Standards\n\n## Checks\n\n- `echo lint ok`: proven to fail on 2026-11-22, breaking: x\n- `false`: proven to fail on 2026-11-22, breaking: y\n- `echo b; true`: proven to fail on 2026-11-22, breaking: z\n' >"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "three checks"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || true
  for f in "$TEST_TMPDIR"/run/ledger/*.json; do jq -e '.command != "echo lint ok"' "$f" >/dev/null && rm "$f"; done
  ws_run
  assert_eq 7 "$RC" "$OUT"
  assert_eq "( false ) && ( echo b; true ) false" "$(jq -r '"\(.command) \(.passed)"' <<<"$OUT")"
}

# A check whose needs the suite's machine lacks is left out of the full suite
# and named (#575). The suite's machine is the host, not the worker's.
needs_project() { # needs of a second check, which fails wherever it runs
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf -- '- `./ksp.sh`: proven to fail on 2026-11-22, breaking: x (needs: %s)\n' "$1" >>"$W/CODING_STANDARDS.md"
  printf '#!/bin/sh\necho ran >%s\nexit 1\n' "'$TEST_TMPDIR/ksp-ran'" >"$W/ksp.sh"
  chmod +x "$W/ksp.sh"
  git -C "$W" add -A && git -C "$W" commit -q -m "a check with needs"
}

test_ws_a_check_the_host_lacks_a_capability_for_is_left_out_and_named() {
  needs_project ksp
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran a check the host can't run"
  assert_eq "true ./suite.sh" "$(jq -r '"\(.passed) \(.command)"' <<<"$OUT")"
  assert_eq '[{"command":"./ksp.sh","needs":["ksp"],"missing":["ksp"]}]' "$(jq -c .left_out <<<"$OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "left out ./ksp.sh (needs: ksp; suite-box lacks ksp)"
}

# A red entry for a check the host can't run stands: nothing can rerun it
# there, so the record stays red (#723).
test_ws_a_red_ledgered_check_the_host_cannot_run_keeps_the_suite_red() {
  needs_project ksp
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  echo "1 failed" >"$TEST_TMPDIR/ksp.log"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" record --dir "$W" --in "$W" --commit "$(git rev-parse HEAD)" \
    --command ./ksp.sh --exit-code 1 --log "$TEST_TMPDIR/ksp.log" --seconds 1 >/dev/null) || fail "could not ledger ./ksp.sh"
  ws_run
  assert_eq 7 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran a check the host can't run"
  assert_eq "false ./ksp.sh 1" "$(jq -r '"\(.passed) \(.left_out[0].command) \(.ledger_reused | length)"' <<<"$OUT")"
}

test_ws_a_green_joined_run_ledgers_no_entry_for_a_check_the_host_left_out() {
  needs_project ksp
  printf -- '- `echo lint ok`: proven to fail on 2026-11-22, breaking: y\n' >>"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "a third check"
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  tree=$(git -C "$W" rev-parse 'HEAD^{tree}')
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  for c in ./suite.sh 'echo lint ok'; do
    assert_eq 1 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$tree" --command "$c" | jq length)" "$c ledgered on its own"
  done
  assert_eq 0 "$(cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" ledger --tree "$tree" --command ./ksp.sh | jq length)" "the left-out check"
}

test_ws_a_check_whose_needs_the_host_meets_still_runs() {
  needs_project ksp
  # the host's own host.json, not the worker's
  mkdir -p "$TEST_TMPDIR/hosthome"
  echo '{"capabilities":["ksp"]}' >"$TEST_TMPDIR/hosthome/host.json"
  sed -i.bak "s|^exec sh -c|export ARTISAN_HOME='$TEST_TMPDIR/hosthome'; exec sh -c|" "$TEST_TMPDIR/bin/ssh"
  ws_run
  assert_eq 7 "$RC" "$OUT"
  [ -e "$TEST_TMPDIR/ksp-ran" ] || fail "did not run a check the host can run"
  assert_eq null "$(jq -c .left_out <<<"$OUT")"
}

test_ws_with_every_check_left_out_nothing_runs() {
  needs_project ksp
  sed -i.bak '/suite\.sh`/d' "$W/CODING_STANDARDS.md"; rm "$W/CODING_STANDARDS.md.bak"
  git -C "$W" commit -q -am "only the check with needs"
  ws_run
  assert_eq 16 "$RC" "$OUT"
  assert_eq "false ./ksp.sh" "$(jq -r '"\(.ran) \(.left_out[0].command)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "lacks"
  [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran it anyway"
}

test_ws_a_ledgered_check_is_not_rerun_and_an_unmet_one_is_still_named() {
  needs_project ksp
  export ARTISAN_RUN_DIR="$TEST_TMPDIR/run"
  (cd "$W" && "$PLUGIN_ROOT/scripts/checks.sh" run --leave-ci >/dev/null) || fail "checks.sh run failed"
  rm "$TEST_TMPDIR/ran"
  ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ ! -e "$TEST_TMPDIR/ran" ] && [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran again, or ran the unmet check"
  assert_eq "ledger ./suite.sh ./ksp.sh" "$(jq -r '"\(.where) \(.command) \(.left_out[0].command)"' <<<"$OUT")"
}

test_ws_preflight_leaves_out_a_check_the_host_cannot_run() {
  needs_project ksp
  git -C "$P" merge -q agent/1
  ws_preflight
  assert_eq 0 "$RC" "$OUT"
  [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran a check the host can't run"
}

test_ws_checks_that_cannot_be_read_run_nothing() {
  needs_project ksp
  printf -- '- `./x.sh`: x (needs: a gpu)\n' >>"$W/CODING_STANDARDS.md"
  git -C "$W" commit -q -am "an unreadable needs"
  ws_run --command ./ksp.sh
  assert_eq 1 "$RC" "$OUT"
  [ ! -e "$TEST_TMPDIR/ksp-ran" ] || fail "ran without knowing the needs"
}

# #763: --timeout-minutes caps a suite-host run as it caps a CI run, counting
# the clone and the setup. ARTISAN_SUITE_TIMEOUT_SECONDS stands in for the
# minutes in a test. A run stopped at the limit is no verdict (19), never passed.
slow_suite() {
  printf '#!/bin/sh\nsleep %s\necho "10 passed, 0 failed"\n' "$1" >"$W/suite.sh"
  git -C "$W" commit -q -am "a slow suite"
}

test_ws_on_the_suite_host_a_suite_past_timeout_minutes_is_stopped_as_a_timeout() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  slow_suite 120
  local t0=$SECONDS
  ARTISAN_SUITE_TIMEOUT_SECONDS=8 ws_run --timeout-minutes 9
  [ $((SECONDS - t0)) -lt 60 ] || fail "the suite was not stopped at its limit"
  assert_eq 19 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true null true" "$(jq -r '"\(.where) \(.ran) \(.passed) \(.timed_out)"' <<<"$OUT")"
  assert_contains "$(jq -r .why <<<"$OUT")" "did not finish within 8 seconds"
  assert_contains "$(jq -r .instead <<<"$OUT")" "guard tests and the covering tests"
}

test_ws_the_timeout_counts_the_setup_too() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup 'sleep 120'
  local t0=$SECONDS
  ARTISAN_SUITE_TIMEOUT_SECONDS=8 ws_run --timeout-minutes 9
  [ $((SECONDS - t0)) -lt 60 ] || fail "the setup was not stopped at the run's limit"
  assert_eq 19 "$RC" "$OUT"
  assert_eq "true null" "$(jq -r '"\(.timed_out) \(.reason)"' <<<"$OUT")"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the suite ran after the limit"
}

test_ws_over_ssh_a_suite_past_timeout_minutes_is_stopped_too() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  slow_suite 30
  local t0=$SECONDS
  ARTISAN_SUITE_TIMEOUT_SECONDS=2 ws_run --timeout-minutes 9
  [ $((SECONDS - t0)) -lt 15 ] || fail "the suite was not stopped at its limit"
  assert_eq 19 "$RC" "$OUT"
  assert_eq true "$(jq -r .timed_out <<<"$OUT")"
}

# #880: the timer counts monotonic seconds, so whether it stopped the run can't
# be read off the wall clock: here the clock steps back 100 s while the suite runs.
test_ws_a_suite_stopped_at_the_limit_is_a_timeout_when_the_clock_stepped_back() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  printf '#!/bin/sh\nif [ "$1" = +%%s ] && [ -e "%s/stepped" ]; then echo $(( $(%s +%%s) - 100 )); else exec %s "$@"; fi\n' \
    "$TEST_TMPDIR" "$(command -v date)" "$(command -v date)" >"$TEST_TMPDIR/bin/date"
  chmod +x "$TEST_TMPDIR/bin/date"
  printf '#!/bin/sh\ntouch "%s/stepped"\nsleep 120\n' "$TEST_TMPDIR" >"$W/suite.sh"
  git -C "$W" commit -q -am "a slow suite"
  ARTISAN_SUITE_TIMEOUT_SECONDS=8 ws_run --timeout-minutes 9
  assert_eq 19 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "null true" "$(jq -r '"\(.passed) \(.timed_out)"' <<<"$OUT")"
}

test_ws_a_slow_clone_does_not_turn_a_timeout_red() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  slow_suite 120
  printf '#!/bin/sh\ncase " $* " in *" fetch -q "*) sleep 6 ;; esac\nexec %s "$@"\n' "$(command -v git)" >"$TEST_TMPDIR/bin/git"
  chmod +x "$TEST_TMPDIR/bin/git"
  ARTISAN_SUITE_TIMEOUT_SECONDS=8 ws_run --timeout-minutes 9
  assert_eq 19 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "null true" "$(jq -r '"\(.passed) \(.timed_out)"' <<<"$OUT")"
}

test_ws_a_setup_that_exits_124_itself_within_the_limit_is_a_setup_failure() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup 'exit 124'
  ARTISAN_SUITE_TIMEOUT_SECONDS=60 ws_run --timeout-minutes 9
  assert_eq 17 "$RC" "$OUT"
  assert_eq "setup null" "$(jq -r '"\(.reason) \(.timed_out)"' <<<"$OUT")"
}

test_ws_without_timeout_the_limit_stops_the_suite_and_its_own_124_stays_red() {
  setup_project; fake_ssh; no_timeout_on_host; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  slow_suite 120
  ARTISAN_SUITE_TIMEOUT_SECONDS=2 ws_run --timeout-minutes 9
  assert_eq 19 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  printf '#!/bin/sh\nexit 124\n' >"$W/suite.sh"
  git -C "$W" commit -q -am "a suite whose own timeout fired"
  ARTISAN_SUITE_TIMEOUT_SECONDS=60 ws_run --timeout-minutes 9
  assert_eq 7 "$RC" "$OUT"
}

test_ws_a_joined_suite_with_a_ci_only_check_is_stopped_at_the_limit_too() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  printf '# Standards\n\n## Checks\n\n- `echo lint ok`: proven to fail on 2026-11-22, breaking: x\n- `./suite.sh`: proven to fail on 2026-11-22, breaking: y\n- `./ci.sh`: proven to fail on 2026-11-22, breaking: z (needs: ci)\n' >"$W/CODING_STANDARDS.md"
  slow_suite 120
  ARTISAN_SUITE_TIMEOUT_SECONDS=4 ws_run --timeout-minutes 9
  assert_eq 19 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "true ./ci.sh" "$(jq -r '"\(.timed_out) \(.left_out[0].command)"' <<<"$OUT")"
}

test_ws_a_suite_that_exits_89_itself_within_the_limit_is_red_not_a_timeout() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  printf '#!/bin/sh\nexit 89\n' >"$W/suite.sh"
  git -C "$W" commit -q -am "a suite that exits 89"
  ARTISAN_SUITE_TIMEOUT_SECONDS=60 ws_run --timeout-minutes 9
  assert_eq 7 "$RC" "$OUT"
  assert_eq "false null" "$(jq -r '"\(.passed) \(.timed_out)"' <<<"$OUT")"
}

test_ws_a_suite_within_timeout_minutes_is_unchanged() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_run --timeout-minutes 9
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "suite-box true true 10 null" "$(jq -r '"\(.where) \(.ran) \(.passed) \(.counts.passed) \(.timed_out)"' <<<"$OUT")"
}

test_ws_a_setup_stopped_at_the_run_limit_does_not_keep_running() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  set_setup "sleep 4; touch '$TEST_TMPDIR/setup-finished'"
  ARTISAN_SUITE_TIMEOUT_SECONDS=1 ws_run --timeout-minutes 9
  assert_eq 19 "$RC" "$OUT"
  sleep 5
  [ ! -e "$TEST_TMPDIR/setup-finished" ] || fail "the setup kept running after the run was stopped"
}

test_ws_a_suite_that_exits_124_itself_within_the_limit_is_red_not_a_timeout() {
  setup_project; fake_ssh; unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  printf '#!/bin/sh\necho "9 passed, 1 failed"\nexit 124\n' >"$W/suite.sh"
  git -C "$W" commit -q -am "a suite whose own timeout fired"
  ARTISAN_SUITE_TIMEOUT_SECONDS=60 ws_run --timeout-minutes 9
  assert_eq 7 "$RC" "$OUT"
  assert_eq "false null" "$(jq -r '"\(.passed) \(.timed_out)"' <<<"$OUT")"
}

# #838: the floor in place of the full suite. A runner that logs the files it
# was given; test files a.test.sh (names feature.txt) and b.test.sh (does not).
selection_project() { # [config lines...]
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"%s/runner-args"\necho "1 passed, 0 failed"\n' "$TEST_TMPDIR" >"$P/runner.sh"
  chmod +x "$P/runner.sh"
  printf '# a\nfeature.txt\n' >"$P/a.test.sh"; printf '# b\nother\n' >"$P/b.test.sh"
  { echo 'selected_tests_command: ./runner.sh {tests}'; printf '%s\n' "$@"; } >"$P/.artisan-agent-config.tmp"
  mkdir -p "$P/.artisan-agent"; mv "$P/.artisan-agent-config.tmp" "$P/.artisan-agent/config.yml"
  git -C "$P" add -A && git -C "$P" commit -q -m "tests and config"
  git -C "$W" merge -q --no-edit main
}

test_ws_selection_on_runs_the_floor_through_the_command_not_the_full_suite() {
  selection_project
  ws_run --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "a.test.sh" "$(cat "$TEST_TMPDIR/runner-args")"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the full suite ran"
  assert_eq '["a.test.sh"]' "$(jq -c .selection.files <<<"$OUT")"
  assert_eq "suite-box true true" "$(jq -r '"\(.where) \(.ran) \(.passed)"' <<<"$OUT")"
}

test_ws_an_empty_selection_never_calls_the_runner() {
  selection_project
  git -C "$W" mv feature.txt thing.txt; git -C "$W" commit -q -m rename
  ws_run --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  [ ! -e "$TEST_TMPDIR/runner-args" ] || fail "the runner was called"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "the full suite ran"
  assert_eq "false true no tests selected" "$(jq -r '"\(.ran) \(.passed) \(.skipped)"' <<<"$OUT")"
}

test_ws_selection_off_runs_the_full_suite() {
  selection_project 'test_selection: off'
  ws_run --base main
  assert_eq 0 "$RC" "$OUT"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the full suite did not run"
  [ ! -e "$TEST_TMPDIR/runner-args" ] || fail "the runner was called"
}

test_ws_no_command_recorded_runs_the_full_suite() {
  selection_project 'test_selection: on'
  sed -i.bak '/selected_tests_command/d' "$P/.artisan-agent/config.yml"; rm "$P/.artisan-agent/config.yml.bak"; git -C "$P" commit -qam nocmd; git -C "$W" merge -q --no-edit main
  ws_run --base main
  assert_eq 0 "$RC" "$OUT"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the full suite did not run"
}

test_ws_the_base_defaults_to_the_run_states_integration_branch() {
  selection_project
  mkdir -p "$TEST_TMPDIR/run"; echo '{"integration":{"branch":"main"}}' >"$TEST_TMPDIR/run/state.json"
  RC=0; OUT=$(cd "$W" && ARTISAN_RUN_DIR="$TEST_TMPDIR/run" "$WS" run --host suite-box --log "$TEST_TMPDIR/suite.log" 2>/dev/null) || RC=$?
  assert_eq 0 "$RC" "$OUT"
  assert_eq "a.test.sh" "$(cat "$TEST_TMPDIR/runner-args")"
}

# #952: with no suite host the floor goes to the gate workflow's tests input.
# ci_selection_project [config lines...]: selection_project with a gate
# workflow that declares tests (or, with NO_TESTS_INPUT set, does not).
ci_selection_project() {
  selection_project "$@"
  cp "$P/.artisan-agent/config.yml" "$TEST_TMPDIR/config.keep"
  gate_workflow
  { cat "$TEST_TMPDIR/config.keep"; printf 'ci_gate:\n  workflow: ci.yml\n'; } >"$P/.artisan-agent/config.yml"
  mkdir -p "$P/.github/workflows"
  if [ -n "${NO_TESTS_INPUT:-}" ]; then printf 'on:\n  workflow_dispatch:\n'
  else printf 'on:\n  workflow_dispatch:\n    inputs:\n      tests:\n        default: %s\n' "''"; fi >"$P/.github/workflows/ci.yml"
  git -C "$P" add -A && git -C "$P" commit -q -m "gate workflow"
  git -C "$W" merge -q --no-edit main
}
dispatched_tests() { jq -r '.inputs.tests // "none"' "$FAKE_GH_DIR/run-9001.json"; }

test_ws_ci_selection_on_dispatches_the_floor_as_the_tests_input() {
  ci_selection_project
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq a.test.sh "$(dispatched_tests)"
  assert_eq 'ci true ["a.test.sh"]' "$(jq -r '"\(.where) \(.ran) \(.selection.files | tojson)"' <<<"$OUT")"
  assert_eq "false a.test.sh" "$(jq -r '"\(.ci_run.full) \(.ci_run.inputs.tests)"' <<<"$OUT")"
  [ ! -e "$TEST_TMPDIR/runner-args" ] || fail "the floor command ran here"
}

test_ws_ci_an_empty_floor_dispatches_nothing() {
  ci_selection_project
  git -C "$W" mv feature.txt thing.txt; git -C "$W" commit -q -m rename
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "selection false true no tests selected" "$(jq -r '"\(.where) \(.ran) \(.passed) \(.skipped)"' <<<"$OUT")"
  [ ! -e "$FAKE_GH_DIR/run-9001.json" ] || fail "a run was dispatched"
}

test_ws_ci_selection_off_dispatches_the_full_suite() {
  ci_selection_project 'test_selection: off'
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "none true" "$(dispatched_tests) $(jq -r .ci_run.full <<<"$OUT")"
}

test_ws_ci_no_command_recorded_dispatches_the_full_suite() {
  ci_selection_project
  sed -i.bak '/selected_tests_command/d' "$P/.artisan-agent/config.yml"; rm "$P/.artisan-agent/config.yml.bak"; git -C "$P" commit -qam nocmd; git -C "$W" merge -q --no-edit main
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq none "$(dispatched_tests)"
}

test_ws_ci_a_workflow_with_no_tests_input_runs_in_full() {
  NO_TESTS_INPUT=1 ci_selection_project
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "none true" "$(dispatched_tests) $(jq -r .ci_run.full <<<"$OUT")"
}

test_ws_without_a_base_runs_the_full_suite() {
  selection_project
  ws_run
  assert_eq 0 "$RC" "$OUT"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the full suite did not run"
}

# #846: shadow mode. The full suite runs as always; the stage compares the
# selection it would have run (a.test.sh) with the JUnit results the suite
# wrote, and a failed test outside it is a miss.
shadow_project() { # [config lines...]: a suite that writes JUnit XML, b.test.sh failing
  selection_project 'test_selection: shadow' "$@"
  cat >"$P/suite.sh" <<SH
#!/bin/sh
git rev-parse HEAD >'$TEST_TMPDIR/ran'
mkdir -p results
printf '<testsuites><testsuite name="s"><testcase name="a" file="a.test.sh" time="0.5"/><testcase name="b" file="b.test.sh" time="1"><failure/></testcase></testsuite></testsuites>' >results/junit.xml
echo "1 passed, 1 failed"
exit 1
SH
  git -C "$P" commit -q -am "a suite that writes JUnit results"
  git -C "$W" merge -q --no-edit main
}

test_ws_shadow_runs_the_full_suite_and_records_a_miss_outside_the_selection() {
  shadow_project 'test_results: results/*.xml'
  unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_run --base main
  assert_eq 7 "$RC" "$OUT"
  [ -e "$TEST_TMPDIR/ran" ] || fail "the full suite did not run"
  [ ! -e "$TEST_TMPDIR/runner-args" ] || fail "the selection ran"
  assert_eq 'true|a.test.sh|[{"test":"b.test.sh","ticket":"1"}]' \
    "$(jq -r '.shadow | [.measured, (.selection | join(" ")), (.misses | tostring)] | join("|")' <<<"$OUT")"
  assert_eq "0.5" "$(jq -r '.shadow.results[0].time' <<<"$OUT")"
}

test_ws_shadow_without_test_results_says_not_measured() {
  shadow_project
  unset FAKE_SSH_UP; export ARTISAN_SUITE_HOST_NAMES=suite-box
  ws_run --base main
  assert_eq 7 "$RC" "$OUT"
  assert_eq 'false' "$(jq -r '.shadow.measured' <<<"$OUT")"
  assert_contains "$(jq -r '.shadow.why' <<<"$OUT")" "not measured"
}

test_ws_shadow_on_a_remote_host_says_the_results_are_not_kept() {
  shadow_project 'test_results: results/*.xml'
  ws_run --base main
  assert_eq 'false' "$(jq -r '.shadow.measured' <<<"$OUT")"
  assert_contains "$(jq -r '.shadow.why' <<<"$OUT")" "not measured"
}

test_ws_with_selection_on_the_record_has_no_shadow() {
  selection_project
  ws_run --base main
  assert_eq "null" "$(jq -c '.shadow' <<<"$OUT")"
}

# #952: a CI-only check needs a run, so an empty floor doesn't skip it.
test_ws_ci_an_empty_floor_with_a_ci_only_check_runs_in_full() {
  ci_selection_project
  printf '## Checks\n\n- `./suite.sh`\n- `true` (needs: ci)\n' >"$P/CODING_STANDARDS.md"
  git -C "$P" add -A && git -C "$P" commit -q -m "a ci-only check"
  git -C "$W" merge -q --no-edit main
  git -C "$W" mv feature.txt thing.txt; git -C "$W" commit -q -m rename
  RC=0; OUT=$(cd "$W" && "${WS%worker-suite.sh}worker-ci.sh" run --full-suite --repo local/sample --base main 2>"$TEST_TMPDIR/ws.err") || RC=$?
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "none true" "$(dispatched_tests) $(jq -r .full <<<"$OUT")"
}

# #952: the floor stands for the joined suite (ADR 0008).
test_ws_ci_several_checks_get_the_floor() {
  ci_selection_project
  printf '## Checks\n\n- `./suite.sh`\n- `true`\n' >"$P/CODING_STANDARDS.md"
  git -C "$P" add -A && git -C "$P" commit -q -m checks
  git -C "$W" merge -q --no-edit main
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq a.test.sh "$(dispatched_tests)"
  assert_eq false "$(jq -r .ci_run.full <<<"$OUT")"
}

# #959: a CI-only check's only evidence is the worker's CI run, so with one
# recorded the hand-in run is the full suite, never a selection.
test_ws_ci_a_ci_only_check_gets_the_full_suite_not_the_floor() {
  ci_selection_project
  printf '## Checks\n\n- `./suite.sh`\n- `true` (needs: ci)\n' >"$P/CODING_STANDARDS.md"
  git -C "$P" add -A && git -C "$P" commit -q -m "a ci-only check"
  git -C "$W" merge -q --no-edit main
  ws_default --repo local/sample --base main
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq "none true null" "$(dispatched_tests) $(jq -r '"\(.ci_run.full) \(.ci_run.selection)"' <<<"$OUT")"
  assert_contains "$(cat "$TEST_TMPDIR/ws.err")" "CI-only"
}

# #872: the run's seconds are read from the monotonic clock, so a wall clock
# stepping back while the suite runs changes nothing.
test_ws_the_suites_seconds_survive_the_clock_stepping_back() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1
  echo "100.00 0.00" >"$TEST_TMPDIR/uptime"
  fake_clock
  printf '#!/bin/sh\necho "107.00 0.00" >"%s/uptime"\n"$FAKE_CLOCK_STEP_BACK"\necho "10 passed, 0 failed"\n' \
    "$TEST_TMPDIR" >"$W/suite.sh"
  git -C "$W" commit -q -am "a suite that moves the clocks"
  ARTISAN_UPTIME_FILE="$TEST_TMPDIR/uptime" ws_run
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq 7 "$(jq -r .seconds <<<"$OUT")" "$OUT"
}

# While a worker's suite runs, the run folder says so (#907): wave.sh status
# lists a run that has gone on too long.
as_worker() {
  export ARTISAN_ROLE=worker ARTISAN_RUN_DIR="$TEST_TMPDIR/run" ARTISAN_RESULT_FILE="$TEST_TMPDIR/run/results/10.2.result.json"
  mkdir -p "$ARTISAN_RUN_DIR"
}
marks() { ls "$TEST_TMPDIR/run/suite-running" 2>/dev/null; }

test_ws_a_workers_suite_run_is_marked_in_the_run_folder_while_it_runs() {
  setup_project; fake_ssh; export FAKE_SSH_UP=1; as_worker
  ws_run --command "cat '$TEST_TMPDIR'/run/suite-running/10.2 >'$TEST_TMPDIR/seen'"
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  grep -Eq '^[0-9]+ [0-9]+$' "$TEST_TMPDIR/seen" || fail "no start and pid in the mark: $(cat "$TEST_TMPDIR/seen")"
  assert_eq "" "$(marks)" "the mark goes with the run"
}

test_ws_a_workers_suite_run_on_ci_is_marked_while_it_runs() {
  setup_project; gate_workflow; as_worker
  git -C "$TEST_TMPDIR/origin.git" branch -q -D agent/1   # so the push runs the hook
  printf '#!/bin/sh\nls %s/run/suite-running >%s/seen\n' "$TEST_TMPDIR" "$TEST_TMPDIR" >"$TEST_TMPDIR/origin.git/hooks/pre-receive"
  chmod +x "$TEST_TMPDIR/origin.git/hooks/pre-receive"
  ws_default --repo local/sample
  assert_eq 0 "$RC" "$OUT $(cat "$TEST_TMPDIR/ws.err")"
  assert_eq 10.2 "$(cat "$TEST_TMPDIR/seen")"
  assert_eq "" "$(marks)" "the mark goes with the run"
}
