# Fallbacks when a provider lacks a provider feature (#541, ADR 0007): the
# merge gate on a fake provider that declares fewer provider features gives
# slower or blunter verdicts, never a red one for the missing feature. Built on
# merge-gate.test.sh's run, with the plugin's scripts copied so the fake
# adapter sits beside the real one.

. "$TESTS_DIR/merge-gate.test.sh"
# Only this file's tests run here.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_fb_/ {print $3}'); do unset -f "$_f"; done
unset _f

# setup_weak: setup_ci, on the weak provider.
setup_weak() {
  setup_ci
  weak_plugin
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.config.ci_gate += {provider: "weak", runner_wait_minutes: [0]}'
}

# weak_plugin: a copy of the plugin with the weak adapter beside the real one;
# SCRIPTS points at its scripts.
weak_plugin() {
  local d="$TEST_TMPDIR/plugin" e=""
  mkdir -p "$d"
  for e in "$PLUGIN_ROOT"/* "$PLUGIN_ROOT"/.claude-plugin; do
    case "${e##*/}" in scripts | tests) ;; *) ln -s "$e" "$d/${e##*/}" ;; esac
  done
  cp -R "$PLUGIN_ROOT/scripts" "$d/scripts"
  cp "$TESTS_DIR/fixtures/ci-provider-weak/ci-provider-weak.sh" "$d/scripts/lib/"
  SCRIPTS="$d/scripts"
}

fb_log() { cp "$TESTS_DIR/fixtures/ci-logs/failed.log" "$FAKE_GH_DIR/ci-log-failed"; }
fb_calls() { grep -c "^$1" "$FAKE_GH_DIR/calls" || true; }

test_fb_with_no_failed_only_rerun_a_commit_that_passes_a_new_full_run_is_flaky() {
  setup_weak
  verified_ticket
  fb_log
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  touch "$FAKE_GH_DIR/ci-red-once"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "flaky 9002 success" "$(state_get '.tickets["1"].suite.base_check | "\(.verdict) \(.rerun.run_id) \(.rerun.conclusion)"')"
  assert_eq 0 "$(fb_calls 'run rerun')"
  assert_contains "$(cat "$RUN_DIR"/results/findings/*.jsonl "$RUN_DIR/state.json")" "passed on a new full run (9002)"
}

test_fb_with_no_failed_only_rerun_the_base_check_starts_a_new_full_run_and_judges_the_base() {
  setup_weak
  verified_ticket
  fb_log
  echo check.sh >"$FAKE_GH_DIR/ci-red-if-file"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq 3 "$(fb_calls 'workflow run')" "the merge run, a new full run of it, and the base"
  assert_eq 0 "$(fb_calls 'run rerun')"
  # The log alone names the tests, so the base is red and nobody is charged.
  assert_contains "$(state_get '[.decisions[] | select(.kind == "base-red")][0].question')" "tests/save.spec.ts:48"
  assert_eq "0" "$(state_get '.tickets["1"].failures // [] | length')"
}

test_fb_with_no_failed_only_rerun_a_runner_shortage_is_retried_with_a_new_full_run() {
  setup_weak
  export WEAK_KEEP=runner_signals
  verified_ticket
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  echo 1 >"$FAKE_GH_DIR/ci-no-runner-runs"
  merge_1
  assert_eq 0 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "9002 9002 success" "$(state_get '.tickets["1"].suite | "\(.run_id) \(.runner_reruns[0].run_id) \(.conclusion)"')"
  assert_eq 0 "$(fb_calls 'run rerun')"
}

test_fb_with_no_failed_only_rerun_a_base_short_of_runners_is_retried_with_a_new_full_run() {
  setup_weak
  export WEAK_KEEP=runner_signals
  verified_ticket
  fb_log
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  # Runs: 1 the merge commit, 2 its new full run, 3 the base, 4 the base again.
  echo 3 >"$FAKE_GH_DIR/ci-no-runner-from-run"
  echo 3 >"$FAKE_GH_DIR/ci-no-runner-runs"
  merge_1
  assert_eq 7 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "9004 success" "$(state_get '.tickets["1"].suite.base_check.base | "\(.run_id) \(.conclusion)"')"
  assert_eq 0 "$(fb_calls 'run rerun')"
}

test_fb_with_no_test_report_tests_come_from_the_log_and_an_unnamed_failure_is_unchecked() {
  setup_weak
  verified_ticket
  printf 'bash 5.2\tRun\t2026-01-01T00:00:00Z build step exited 1\n' >"$FAKE_GH_DIR/ci-log-failed"
  echo check.sh >"$FAKE_GH_DIR/ci-red-if-file"
  merge_1
  assert_eq unchecked "$(state_get '.tickets["1"].suite.base_check.verdict')"
  assert_eq 0 "$(fb_calls 'api repos/local/sample/check-runs')" "no annotation is read"
  assert_eq null "$(state_get '.base_park | tojson')"
}

test_fb_with_no_signals_a_cancelled_run_is_no_verdict_and_the_run_parks() {
  setup_weak
  verified_ticket
  echo cancelled >"$FAKE_GH_DIR/ci-outcome"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "1 returned 0" "$(state_get '"\(.ci_park.ticket) \(.tickets["1"].status) \(.tickets["1"].failures // [] | length)"')"
}

# GitHub's shape of a run no runner took: it concludes failure, with jobs
# cancelled and none failed.
test_fb_with_no_runner_signals_a_run_that_never_started_is_no_verdict_though_it_reads_failed() {
  setup_weak
  verified_ticket
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  merge_1
  assert_eq 19 "$MERGE_STATUS" "merge: $(cat "$TEST_TMPDIR/merge.err")"
  assert_eq "1 returned 0" "$(state_get '"\(.ci_park.ticket) \(.tickets["1"].status) \(.tickets["1"].failures // [] | length)"')"
  assert_contains "$(state_get '.ci_park.why')" "concluded cancelled"
  assert_eq 1 "$(fb_calls 'workflow run')" "no base check"
}

test_fb_with_no_runner_signals_a_base_that_never_ran_is_unjudged() {
  setup_weak
  verified_ticket
  fb_log
  echo hello.txt >"$FAKE_GH_DIR/ci-red-if-file"
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  echo 3 >"$FAKE_GH_DIR/ci-no-runner-from-run"
  merge_1
  assert_eq "unchecked cancelled" "$(state_get '.tickets["1"].suite.base_check | "\(.verdict) \(.base.conclusion)"')"

}

# fb_polls: the seconds the gate slept between polls of a run, one line each.
# It runs on weak-files, a provider that, like weak, has no API budget, and
# answers the few operations the gate makes here from files: no fake gh and no
# GitHub adapter to source on each call, so the gate's work costs a fraction of
# a second (#790). A fake sleep returns at once and records
# its argument; its third call concludes the run, so the gate ends after three
# polls. The deadline lies an hour out and never fires, so the wall clock plays
# no part (#761 raced it). A gate still polling at the tenth call is stopped,
# so a broken gate fails fast.
fb_polls() {
  local f="$TEST_TMPDIR/ci"
  mkdir -p "$TEST_TMPDIR/bin" "$f"
  cat >"$SCRIPTS/lib/ci-provider-weak-files.sh" <<EOF
op_capabilities() {
  echo '{"provider":"weak-files","rerun_failed":false,"test_report":false,"infra_signals":false,"runner_signals":false,"api_budget":false}'
}
op_push_branch() { echo "\$3" >"$f/sha"; }
op_delete_branch() { :; }
op_find_run() { :; }
op_start() { echo 9001; }
op_cancel() { :; }
op_view() {
  local s=in_progress c=null
  [ ! -e "$f/concluded" ] || s=completed c='"success"'
  printf '{"id":9001,"sha":"%s","status":"%s","conclusion":%s,"url":"u","jobs":[{"id":1,"name":"test","status":"%s","conclusion":%s}]}\n' \
    "\$(cat "$f/sha")" "\$s" "\$c" "\$s" "\$c"
}
EOF
  cat >"$TEST_TMPDIR/bin/sleep" <<EOF
#!/bin/sh
echo "\$1" >>"$f/sleeps"
n=\$(wc -l <"$f/sleeps")
if [ "\$n" -eq 3 ]; then touch "$f/concluded"
elif [ "\$n" -ge 10 ]; then kill "\$PPID"
fi
EOF
  chmod +x "$TEST_TMPDIR/bin/sleep"
  MG="$SCRIPTS/merge-gate.sh"
  PATH="$TEST_TMPDIR/bin:$PATH" ARTISAN_CI_POLL_SECONDS=4 mg_ci --provider weak-files --deadline "$(($(date +%s) + 3600))"
  tr '\n' ' ' <"$f/sleeps"
}

test_fb_with_no_api_budget_the_gate_polls_at_a_fixed_interval() {
  make_project
  weak_plugin
  local polls=""
  fb_polls >"$TEST_TMPDIR/polls"
  polls=$(cat "$TEST_TMPDIR/polls")
  assert_eq 0 "$MG_STATUS" "the run concludes after the third poll: $MG_OUT $(cat "$TEST_TMPDIR/mg.err")"
  assert_eq "4 4 4 " "$polls" "three polls, each 4 seconds apart"
}


# fb_start: push HEAD as ci/np-1 and start a run of it on the weak provider.
fb_cp() { "$SCRIPTS/ci-provider.sh" --provider weak --repo local/sample --workflow ci.yml "$@"; }
fb_start() {
  git_quiet -C "$PROJECT" push -f origin HEAD:refs/heads/ci/np-1
  fb_cp start ci/np-1
}

# Every reader of a run (the merge gate, a worker's CI run) gets it this way.
test_fb_with_no_runner_signals_every_reader_sees_a_run_that_never_ran_as_cancelled() {
  setup_weak
  echo '["bash 5.2", "macos"]' >"$FAKE_GH_DIR/ci-jobs"
  echo '["macos"]' >"$FAKE_GH_DIR/ci-no-runner"
  local id=""
  id=$(fb_start)
  assert_eq cancelled "$(fb_cp view "$id" --no-attempt | jq -r .conclusion)"
  assert_eq failure "$(WEAK_KEEP=runner_signals fb_cp view "$id" | jq -r .conclusion)" "with signals, the gate judges it"
}

test_fb_with_no_failed_only_rerun_a_resumed_gate_takes_the_second_run_as_its_rerun() {
  setup_weak
  fb_log
  echo check.sh >"$FAKE_GH_DIR/ci-red-if-file"
  touch "$FAKE_GH_DIR/ci-red-once"
  fb_start >/dev/null
  fb_start >/dev/null
  MG="$SCRIPTS/merge-gate.sh" mg_ci --provider weak --resume --base "$(git -C "$PROJECT" rev-parse HEAD)"
  assert_eq 0 "$MG_STATUS" "$MG_OUT"
  assert_eq flaky "$(jq -r .base_check.verdict <<<"$MG_OUT")"
  assert_eq 2 "$(fb_calls 'workflow run')" "nothing is run again"
}
