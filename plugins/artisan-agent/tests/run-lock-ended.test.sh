# run-lock.sh check treats the lock of an ended run as stale (#454): the pid in
# it can be a Run chat that stays open long after the run's end gate ended it.

RL="$PLUGIN_ROOT/scripts/run-lock.sh"

gq() { git -c init.defaultBranch=main -c user.name=T -c user.email=t@example.invalid "$@" >/dev/null 2>&1; }

# lock_run id end_gate_json: a run whose lock names a live process ($HOLDER_PID).
lock_run() {
  REPO="$TEST_TMPDIR/repo"
  mkdir -p "$REPO/.artisan-agent/runs/$1"
  gq -C "$REPO" init
  printf '{"end_gate": %s, "tickets": {}}\n' "$2" >"$REPO/.artisan-agent/runs/$1/state.json"
  sleep 60 >/dev/null 2>&1 &
  HOLDER_PID=$!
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
