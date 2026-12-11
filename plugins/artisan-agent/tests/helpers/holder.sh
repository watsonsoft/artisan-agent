# start_holder VAR: start a process a test names as a lock holder or a live
# pid, and set VAR to its pid. It lives exactly as long as the test's shell
# ($$), with no timer: a loaded runner stretched tests past a fixed `sleep 60`,
# so the lock looked stale partway through (#574, #804). It is the caller's own
# child, so a test that kills it mid-test can `wait` for it and leave no zombie
# that kill -0 still finds; left alone, it ends within a second of the test's
# shell.
start_holder() {
  ( while kill -0 $$ 2>/dev/null; do sleep 1; done ) >/dev/null 2>&1 </dev/null &
  eval "$1=\$!"
}
