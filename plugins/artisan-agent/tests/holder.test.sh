# start_holder (helpers/holder.sh): a live process a test names in a lock or
# as a live pid. It lives exactly as long as the test's shell, with no timer: a
# loaded runner stretched tests past a fixed `sleep 60`, so the lock looked
# stale partway through (#574, #804).

. "$TESTS_DIR/helpers/holder.sh"

# Gone, or a zombie its new parent has not reaped yet.
holder_alive() { case "$(ps -o stat= -p "$1" 2>/dev/null)" in "" | Z*) return 1 ;; esac; }

test_a_holder_lives_while_the_tests_shell_does_and_ends_with_it() {
  local pid="" i=0
  # A stand-in test shell, killed outright (no EXIT trap) after outliving
  # a holder poll (1s). In a subshell, so the "Killed" notice goes to /dev/null.
  ( bash -c 'source "$1"; start_holder p; echo "$p" >"$2"; sleep 1.5
             kill -0 "$p" && echo alive >"$2.alive"; kill -KILL $$' \
    _ "$TESTS_DIR/helpers/holder.sh" "$TEST_TMPDIR/holder" || true ) >/dev/null 2>&1
  pid=$(cat "$TEST_TMPDIR/holder")
  assert_eq alive "$(cat "$TEST_TMPDIR/holder.alive" 2>/dev/null)" "the holder lives while the test's shell does"
  # A generous wait: a loaded runner stretches the holder's 1s poll.
  while holder_alive "$pid" && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
  if holder_alive "$pid"; then
    kill "$pid" 2>/dev/null || true
    fail "the holder outlived the test's shell"
  fi
}

test_start_holder_returns_at_once_with_a_distinct_live_pid_each_call() {
  local a="" b="" t0=$SECONDS
  start_holder a
  start_holder b
  [ $((SECONDS - t0)) -lt 5 ] || fail "start_holder waited on its holder"
  [ "$a" != "$b" ] || fail "two holders share pid $a"
  kill -0 "$a" || fail "holder $a is not alive"
  kill -0 "$b" || fail "holder $b is not alive"
  kill "$a" "$b"
}

# The holder is the test shell's own child, so a test that kills it can wait
# for it: no zombie is left for kill -0 to find alive.
test_a_killed_holder_is_reaped_by_wait_and_its_pid_is_dead() {
  local p=""
  start_holder p
  kill "$p"
  wait "$p" 2>/dev/null || true
  ! kill -0 "$p" 2>/dev/null || fail "holder $p still answers kill -0 after kill and wait"
}

# is_holder tells a holder from any other process, such as one that reused a
# holder's pid after it ended (#798), by its command line alone.
test_is_holder_knows_a_holder_and_no_other_process() {
  local p="" other=""
  start_holder p
  sleep 30 >/dev/null 2>&1 &
  other=$!
  is_holder "$p" || fail "is_holder missed holder $p"
  ! is_holder "$other" || fail "is_holder took sleep $other for a holder"
  kill "$p" "$other"
  wait "$p" "$other" 2>/dev/null || true
  ! is_holder "$p" || fail "is_holder took dead pid $p for a holder"
}
