# run-lock.sh check treats the lock of an ended run as stale (#454): the pid in
# it can be a Run chat that stays open long after the run's end gate ended it.

RL="$PLUGIN_ROOT/scripts/run-lock.sh"

. "$TESTS_DIR/helpers/holder.sh"

gq() { git -c init.defaultBranch=main -c user.name=T -c user.email=t@example.invalid "$@" >/dev/null 2>&1; }

# lock_run id end_gate_json: a run whose lock names a live process ($HOLDER_PID).
lock_run() {
  REPO="$TEST_TMPDIR/repo"
  mkdir -p "$REPO/.artisan-agent/runs/$1"
  gq -C "$REPO" init
  printf '{"end_gate": %s, "tickets": {}}\n' "$2" >"$REPO/.artisan-agent/runs/$1/state.json"
  start_holder HOLDER_PID
  ln -s "$HOLDER_PID" "$REPO/.artisan-agent/runs/$1/state.lock"
  trap 'kill $HOLDER_PID 2>/dev/null || true' EXIT
}

test_a_live_pid_in_the_lock_of_an_ended_run_is_stale() {
  lock_run r1 '{"status": "ended"}'
  local rc=0 out=
  out=$("$RL" check --local "$REPO") || rc=$?
  assert_eq 0 "$rc" "$out"
  assert_eq "" "$out"
}

test_a_live_pid_in_the_lock_of_a_run_still_going_holds_it() {
  lock_run r1 '{"status": "approved"}'
  local rc=0 out=
  out=$("$RL" check --local "$REPO") || rc=$?
  assert_eq 3 "$rc" "$out"
  assert_contains "$out" "r1 $HOLDER_PID"
}

# A run that moved between machines leaves run/<id> and runs/<id> on the
# remote; once it has ended they block no later check (#611).
remote_with_run() { # snapshot-end-gate-json
  gq init --bare -b main "$TEST_TMPDIR/origin.git"
  REPO="$TEST_TMPDIR/repo"
  gq clone "$TEST_TMPDIR/origin.git" "$REPO"
  gq -C "$REPO" commit --allow-empty -m init
  gq -C "$REPO" push origin HEAD:main
  gq -C "$REPO" checkout -b run/r1
  gq -C "$REPO" commit --allow-empty -m work
  gq -C "$REPO" push origin run/r1
  mkdir -p "$REPO/.artisan-agent/runs/r1"
  printf '{"end_gate": %s}\n' "$1" >"$REPO/.artisan-agent/runs/r1/state.json"
  gq -C "$REPO" add -f .artisan-agent/runs/r1/state.json
  gq -C "$REPO" commit -m snapshot
  gq -C "$REPO" push origin run/r1:runs/r1
  gq -C "$REPO" checkout main
  rm -rf "$REPO/.artisan-agent"
  printf '#!/bin/sh\necho "[]"\n' >"$TEST_TMPDIR/gh"
  chmod +x "$TEST_TMPDIR/gh"
  PATH="$TEST_TMPDIR:$PATH"
}

test_a_snapshot_not_ended_still_blocks() {
  remote_with_run '{"status": "approved"}'
  local rc=0 out=
  out=$("$RL" check "$REPO" 2>&1) || rc=$?
  assert_eq 4 "$rc" "$out"
}

test_an_ended_snapshot_frees_its_run_on_any_machine() {
  remote_with_run '{"status": "ended"}'
  local rc=0 out=
  out=$("$RL" check "$REPO" 2>&1) || rc=$?
  assert_eq 0 "$rc" "$out"
}

test_a_stale_snapshot_of_a_run_ended_here_is_named_and_does_not_block() {
  remote_with_run '{"status": "approved"}'
  mkdir -p "$REPO/.artisan-agent/runs/r1"
  echo '{"end_gate": {"status": "ended"}}' >"$REPO/.artisan-agent/runs/r1/state.json"
  local rc=0 out=
  out=$("$RL" check "$REPO" 2>&1) || rc=$?
  assert_eq 0 "$rc" "$out"
  assert_contains "$out" "runs/r1 is stale"
}
