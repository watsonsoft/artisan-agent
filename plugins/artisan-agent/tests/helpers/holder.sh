# start_holder VAR: start a process a test names as a lock holder or a live
# pid (a worker or session stand-in), and set VAR to its pid. It lives exactly
# as long as the test's shell ($$), with no timer: a loaded runner stretched
# tests past a fixed `sleep 60`, so the lock looked stale partway through
# (#574, #804). It is the caller's own child, so a test that kills it mid-test
# can `wait` for it and leave no zombie that kill -0 still finds; left alone,
# it ends within a second of the test's shell.
# HOLDER_LOOP is the holder's script: `"$BASH" -c "$HOLDER_LOOP" artisan-holder
# <test shell pid>` starts one where start_holder can't, as in a process tree.
HOLDER_LOOP='while kill -0 "$1" 2>/dev/null; do sleep 1; done'
start_holder() {
  # exec, so the pid is the loop's and its command line names it (is_holder).
  ( exec "$BASH" -c "$HOLDER_LOOP" artisan-holder "$$" ) \
    >/dev/null 2>&1 </dev/null &
  eval "$1=\$!"
}

# is_holder PID: PID is a holder this test's shell started. By command line,
# not by number: under a loaded suite pids wrap within minutes, and a process
# that reused an ended holder's pid must not be taken for it (#798).
is_holder() {
  case "$(ps -o args= -p "$1" 2>/dev/null)" in
    *" artisan-holder $$") return 0 ;;
  esac
  return 1
}
