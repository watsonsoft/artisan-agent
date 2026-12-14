# checks.sh: the one reader of CODING_STANDARDS.md `## Checks`, tested on
# what setup really writes (project-setup.sh apply, through
# project-setup.test.sh's throwaway repo and stub gh), and its fallback when
# nothing is recorded.

. "$TESTS_DIR/project-setup.test.sh"
# Only this file's tests run here; project-setup.test.sh's run in their own file.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_c_/ {print $3}'); do unset -f "$_f"; done
unset _f

CHECKS="$PLUGIN_ROOT/scripts/checks.sh"

# A project whose setup proved two checks (./test.sh and ./lint.sh) and was
# merged, plus a Makefile target a discovery would find but nobody recorded.
# It writes ran-make-test when it runs.
setup_with_checks() {
  seed_checks
  printf '#!/bin/sh\necho "lint ok"\ngrep -qx ok value\n' >"$P/lint.sh"
  chmod +x "$P/lint.sh"
  printf 'test:\n\ttouch ran-make-test\n' >"$P/Makefile"
  git -C "$P" add -A && git -C "$P" commit -q -m "lint, make"
  git -C "$P" push -q origin main
  answers '{"checks":[{"command":"./test.sh","break_cmd":"echo broken >value","break":"wrote a wrong value"},
                      {"command":"./lint.sh","break_cmd":"echo broken >value","break":"wrote a wrong value, again"}]}'
  run_setup >/dev/null
  merge_setup_pr
}

test_c_reads_exactly_the_checks_setup_recorded() {
  setup_with_checks
  # setup's own scan finds more than it recorded: make test is a candidate.
  assert_contains "$("$PS" scan "$P")" "check	Makefile	make test"
  local json=
  json=$(cd "$P" && "$CHECKS" json)
  assert_eq true "$(printf '%s' "$json" | jq -r .recorded)"
  assert_eq "./test.sh ./lint.sh" "$(printf '%s' "$json" | jq -r '[.checks[].command] | join(" ")')"
  assert_eq "wrote a wrong value" "$(printf '%s' "$json" | jq -r '.checks[0].break')"
  assert_eq "$(date +%Y-%m-%d)" "$(printf '%s' "$json" | jq -r '.checks[1].proven_on')"
  assert_eq "./test.sh
./lint.sh" "$(cd "$P" && "$CHECKS" list)"
}

test_c_the_suite_runs_every_recorded_check_and_fails_if_one_does() {
  setup_with_checks
  local suite=
  suite=$(cd "$P" && "$CHECKS" suite)
  assert_eq "( ./test.sh ) && ( ./lint.sh )" "$suite"
  (cd "$P" && sh -c "$suite") >/dev/null || fail "the suite is red on a green project"
  echo broken >"$P/value"
  if (cd "$P" && sh -c "$suite") >/dev/null 2>&1; then fail "the suite stayed green with a check red"; fi
}

test_c_run_runs_only_the_recorded_checks_and_reports_each() {
  setup_with_checks
  local out= rc=0
  out=$(cd "$P" && "$CHECKS" run --out "$TEST_TMPDIR/checks.json" -- "make test") || rc=$?
  assert_eq 0 "$rc"
  assert_eq "./test.sh:true ./lint.sh:true" "$(printf '%s' "$out" | jq -r '[.results[] | "\(.command):\(.passed)"] | join(" ")')"
  assert_eq "lint ok" "$(printf '%s' "$out" | jq -r '.results[1].result')"
  assert_eq '["make test"]' "$(printf '%s' "$out" | jq -c .not_run)"
  [ ! -e "$P/ran-make-test" ] || fail "a discovered command that isn't recorded was run"
  cmp -s <(printf '%s\n' "$out") "$TEST_TMPDIR/checks.json" || fail "--out differs from what was printed"
  assert_contains "$(cat "$TEST_TMPDIR/checks.logs/2.log")" "lint ok"
}

# A project that recorded one check, its whole suite (./test.sh).
setup_with_suite_check() {
  seed_checks
  git -C "$P" push -q origin main
  answers '{"checks":[{"command":"./test.sh","break_cmd":"echo broken >value","break":"wrote a wrong value"}]}'
  run_setup >/dev/null
  merge_setup_pr
}

test_c_a_worker_skips_a_recorded_check_that_is_the_suite_and_says_so() {
  setup_with_suite_check
  local out= rc=0
  out=$(cd "$P" && "$CHECKS" run --worker) || rc=$?
  assert_eq 0 "$rc"
  assert_eq "[]" "$(printf '%s' "$out" | jq -c .results)"
  assert_eq "./test.sh: not run here (it is the run's suite command: the merge gate runs it, and a worker runs it through worker-suite.sh)" "$(printf '%s' "$out" | jq -r '.not_run[0]')"
}

test_c_the_verifier_and_the_gate_still_run_the_suite_check() {
  setup_with_suite_check
  local out=
  out=$(cd "$P" && "$CHECKS" run)
  assert_eq "./test.sh:true" "$(printf '%s' "$out" | jq -r '[.results[] | "\(.command):\(.passed)"] | join(" ")')"
  assert_eq "[]" "$(printf '%s' "$out" | jq -c .not_run)"
  [ "$(cd "$P" && "$CHECKS" suite)" = "./test.sh" ] || fail "the gate's suite is not the check"
}

test_c_a_worker_skips_the_check_equal_to_the_plans_suite_command_and_runs_the_rest() {
  setup_with_checks
  local out=
  out=$(cd "$P" && "$CHECKS" run --worker --suite ./test.sh)
  assert_eq "./lint.sh:true" "$(printf '%s' "$out" | jq -r '[.results[] | "\(.command):\(.passed)"] | join(" ")')"
  assert_contains "$(printf '%s' "$out" | jq -r '.not_run[0]')" "./test.sh: not run here (it is the run's suite command"
}

# #873: with several checks the suite is all of them joined, so each is part of
# it and none runs in the worker's foreground.
test_c_a_worker_runs_neither_of_two_checks_the_suite_joins() {
  setup_with_checks
  local out= why=
  why="not run here (it is the run's suite command: the merge gate runs it, and a worker runs it through worker-suite.sh)"
  out=$(cd "$P" && "$CHECKS" run --worker) || fail "worker run failed: $out"
  assert_eq "[]" "$(printf '%s' "$out" | jq -c .results)"
  assert_eq "./test.sh: $why
./lint.sh: $why" "$(printf '%s' "$out" | jq -r '.not_run[]')"
}

test_c_a_worker_given_the_joined_suite_runs_neither_of_its_checks() { # #884
  setup_with_checks
  local out=
  out=$(cd "$P" && "$CHECKS" run --worker --suite "$("$CHECKS" suite)") || fail "worker run failed: $out"
  assert_eq "[]" "$(printf '%s' "$out" | jq -c .results)"
  assert_eq '["./test.sh","./lint.sh"]' "$(printf '%s' "$out" | jq -c '[.not_run[] | split(": ")[0]]')"
}

test_c_a_worker_matches_a_suite_that_is_not_the_joined_one_whole() { # #884
  setup_with_checks
  local out=
  out=$(cd "$P" && "$CHECKS" run --worker --suite "( ./test.sh )")
  assert_eq "./test.sh:true ./lint.sh:true" "$(printf '%s' "$out" | jq -r '[.results[] | "\(.command):\(.passed)"] | join(" ")')"
}

test_c_a_worker_still_runs_every_check_when_none_is_the_suite() {
  setup_with_checks
  local out=
  out=$(cd "$P" && "$CHECKS" run --worker --suite ./other)
  assert_eq "./test.sh:true ./lint.sh:true" "$(printf '%s' "$out" | jq -r '[.results[] | "\(.command):\(.passed)"] | join(" ")')"
}

test_c_a_red_recorded_check_is_reported_red_and_the_rest_still_run() {
  setup_with_checks
  echo broken >"$P/value"
  local out= rc=0
  out=$(cd "$P" && "$CHECKS" run) || rc=$?
  assert_eq 7 "$rc"
  assert_eq "false false" "$(printf '%s' "$out" | jq -r '[.results[].passed] | join(" ")')"
  assert_eq 1 "$(printf '%s' "$out" | jq -r '.results[0].exit_code')"
}

test_c_with_none_recorded_each_command_says_so_and_names_what_was_found() {
  seed_checks
  local rc=0 out=
  (cd "$P" && "$CHECKS" list) 2>"$TEST_TMPDIR/err" || rc=$?
  assert_eq 16 "$rc"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "no recorded checks (no CODING_STANDARDS.md)"
  rc=0; (cd "$P" && "$CHECKS" suite) >/dev/null 2>&1 || rc=$?
  assert_eq 16 "$rc"
  out=$(cd "$P" && "$CHECKS" run -- ./test.sh)
  assert_eq false "$(printf '%s' "$out" | jq -r .recorded)"
  assert_eq 'no recorded checks (no CODING_STANDARDS.md): found `./test.sh`' "$(printf '%s' "$out" | jq -r .fallback)"
  assert_eq true "$(printf '%s' "$out" | jq -r '.results[0].passed')"
  rc=0; out=$(cd "$P" && "$CHECKS" run) || rc=$?
  assert_eq 16 "$rc"
  assert_contains "$(printf '%s' "$out" | jq -r .fallback)" "found nothing"
}

test_c_a_standards_file_without_checks_gives_its_reason() {
  mkdir p
  printf '# Coding standards\n\n## Always ask\n\n- New dependencies\n' >p/CODING_STANDARDS.md
  assert_eq "CODING_STANDARDS.md has no ## Checks section" "$("$CHECKS" json --dir p | jq -r .reason)"
  printf '\n## Checks\n\nNone chosen yet.\n\n## Guardrails\n\n- `pr-boundaries`: one PR per slice\n' >>p/CODING_STANDARDS.md
  assert_eq "## Checks in CODING_STANDARDS.md lists no checks" "$("$CHECKS" json --dir p | jq -r .reason)"
}

test_c_hand_written_lines_count_and_fences_comments_and_repeats_do_not() {
  mkdir p
  cat >p/CODING_STANDARDS.md <<'EOF'
# Coding standards

## Checks

- `npm test`: proven to fail on 2026-11-01, breaking: flipped an assertion
* `make lint`
<!--
- `make old`
-->
```
- `in a fence`
```
- `npm test`: again
- not a check

## Guardrails

- `pr-boundaries`: one PR per slice
EOF
  assert_eq "npm test|make lint" "$("$CHECKS" json --file p/CODING_STANDARDS.md | jq -r '[.checks[].command] | join("|")')"
  assert_eq "npm test" "$("$CHECKS" suite --dir p | sed 's/^( //; s/ ) &&.*//')"
}

test_c_an_out_path_with_quotes_still_writes_valid_json() {
  setup_with_checks
  local out=
  out=$(cd "$P" && "$CHECKS" run --out "$TEST_TMPDIR/a \"q\" \\b/checks.json")
  assert_contains "$(printf '%s' "$out" | jq -r '.results[0].log')" 'a "q" \b/checks.logs/1.log'
}

# What each check needs (#542): "(needs: a, b)" at the end of its line, nothing
# meaning it runs anywhere. Old "(runs_locally: ...)" lines read as needs.
standards_with_needs() {
  mkdir -p p home
  export ARTISAN_HOME="$TEST_TMPDIR/home"
  cat >p/CODING_STANDARDS.md <<'MD'
## Checks

- `./unit.sh`: proven to fail on 2026-11-01, breaking: a wrong sum
- `./ksp-build.sh`: proven to fail on 2026-11-01, breaking: a type error (needs: macos, ksp)
- `./e2e.sh`: proven to fail on 2026-11-01, breaking: a wrong label (needs: ci)
MD
}
needs_of() { "$CHECKS" json --dir p | jq -c '[.checks[].needs]'; }

test_c_each_check_says_what_it_needs_and_a_line_without_it_needs_nothing() {
  standards_with_needs
  assert_eq '[[],["macos","ksp"],["ci"]]' "$(needs_of)"
  assert_eq "a type error" "$("$CHECKS" json --dir p | jq -r '.checks[1].break')"
}

test_c_old_runs_locally_lines_read_as_their_needs() {
  mkdir -p p
  printf '## Checks\n\n- `./a`: x (runs_locally: always)\n- `./m`: x (runs_locally: mac)\n- `./n`: x (runs_locally: never)\n' >p/CODING_STANDARDS.md
  assert_eq '[[],["macos"],["ci"]]' "$(needs_of)"
}

test_c_a_needs_or_runs_locally_value_not_readable_is_refused() {
  mkdir -p p
  local line= rc=
  for line in '(runs_locally: sometimes)' '(needs: )' '(needs: a gpu)'; do
    rc=0
    printf '## Checks\n\n- `./e2e.sh`: x %s\n' "$line" >p/CODING_STANDARDS.md
    "$CHECKS" json --dir p >/dev/null 2>"$TEST_TMPDIR/err" || rc=$?
    assert_eq 1 "$rc" "$line"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "must be"
  done
}

test_c_ci_only_lists_the_checks_whose_needs_this_machine_lacks() {
  standards_with_needs
  local mode=
  for mode in ci local; do
    assert_eq "./ksp-build.sh
./e2e.sh" "$(ARTISAN_MERGE_GATE=$mode ARTISAN_HOST_OS=linux "$CHECKS" ci-only --dir p)" "linux, $mode"
  done
  assert_eq "./ksp-build.sh
./e2e.sh" "$(ARTISAN_HOST_OS=macos "$CHECKS" ci-only --dir p)" "mac without ksp"
  echo '{"capabilities":["ksp","ci"]}' >home/host.json
  assert_eq "./e2e.sh" "$(ARTISAN_HOST_OS=macos "$CHECKS" ci-only --dir p)" "mac with ksp; ci is never met"
  assert_eq "" "$("$CHECKS" ci-only --dir "$TEST_TMPDIR")" "none recorded"
}

test_c_a_worker_leaves_ci_only_checks_to_ci_and_says_why() {
  standards_with_needs
  printf '#!/bin/sh\necho unit ok\n' >p/unit.sh
  chmod +x p/unit.sh
  local out=
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" run --worker --dir p --in p --suite ./other) || fail "worker run failed: $out"
  assert_eq "./unit.sh" "$(printf '%s' "$out" | jq -r '[.results[].command] | join(" ")')"
  assert_eq '["./ksp-build.sh: runs on CI on the branch (needs: macos, ksp; this machine lacks macos, ksp)","./e2e.sh: runs on CI on the branch (needs: ci; this machine lacks ci)"]' \
    "$(printf '%s' "$out" | jq -c .not_run)"
  assert_eq '["./ksp-build.sh","./e2e.sh"]' "$(printf '%s' "$out" | jq -c .ci_only)"
}

test_c_a_worker_given_a_joined_suite_with_a_ci_only_check_runs_none_of_it() { # #884
  mkdir -p p
  printf '## Checks\n\n- `./unit.sh`: x\n- `./e2e.sh`: x (needs: ci)\n' >p/CODING_STANDARDS.md
  local out=
  out=$("$CHECKS" run --worker --dir p --in p --suite "$("$CHECKS" suite --dir p)") || fail "worker run failed: $out"
  assert_eq '[]' "$(printf '%s' "$out" | jq -c .results)"
  assert_eq '["./unit.sh: not run here","./e2e.sh: runs on CI on the branch"]' \
    "$(printf '%s' "$out" | jq -c '[.not_run[] | split(" (")[0]]')"
  assert_eq '["./e2e.sh"]' "$(printf '%s' "$out" | jq -c .ci_only)"
}

test_c_a_worker_gives_each_skipped_check_its_own_reason() {
  mkdir -p p
  printf '## Checks\n\n- `./unit.sh`: x\n- `./e2e.sh`: x (needs: ci)\n' >p/CODING_STANDARDS.md
  local out=
  out=$("$CHECKS" run --worker --dir p --in p) || fail "worker run failed: $out"
  assert_eq '["./unit.sh: not run here (it is the run'"'"'s suite command: the merge gate runs it, and a worker runs it through worker-suite.sh)","./e2e.sh: runs on CI on the branch (needs: ci; this machine lacks ci)"]' \
    "$(printf '%s' "$out" | jq -c .not_run)"
  assert_eq '["./e2e.sh"]' "$(printf '%s' "$out" | jq -c .ci_only)"
}

test_c_a_lone_check_with_unmet_needs_is_listed_as_ci_only_with_the_reason() {
  mkdir -p p
  printf '## Checks\n\n- `./e2e.sh`: x (needs: ci)\n' >p/CODING_STANDARDS.md
  local out=
  out=$("$CHECKS" run --worker --dir p --in p) || fail "worker run failed: $out"
  assert_eq '["./e2e.sh: runs on CI on the branch (needs: ci; this machine lacks ci)"]' \
    "$(printf '%s' "$out" | jq -c .not_run)"
}

test_c_leave_ci_skips_only_the_ci_only_checks_and_still_runs_the_suite() {
  mkdir -p p
  printf '## Checks\n\n- `true`: x\n' >p/CODING_STANDARDS.md
  local out=
  out=$("$CHECKS" run --leave-ci --dir p --in p) || fail "run failed: $out"
  assert_eq "true" "$(printf '%s' "$out" | jq -r '[.results[].command] | join(" ")')" "the suite still runs"
  standards_with_needs
  printf '#!/bin/sh\necho unit ok\n' >p/unit.sh
  chmod +x p/unit.sh
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" run --leave-ci --dir p --in p) || fail "run failed: $out"
  assert_eq '["./ksp-build.sh","./e2e.sh"]' "$(printf '%s' "$out" | jq -c .ci_only)"
}

test_c_setup_records_what_a_check_needs() {
  seed_checks
  git -C "$P" push -q origin main
  answers '{"checks":[{"command":"./test.sh","break_cmd":"echo broken >value","break":"wrote a wrong value","needs":["linux","docker"]}]}'
  run_setup >/dev/null
  merge_setup_pr
  assert_contains "$(cat "$P/CODING_STANDARDS.md")" "breaking: wrote a wrong value (needs: linux, docker)"
}

test_c_setup_writes_an_old_runs_locally_answer_as_needs() {
  seed_checks
  git -C "$P" push -q origin main
  answers '{"checks":[{"command":"./test.sh","break_cmd":"echo broken >value","break":"wrote a wrong value","runs_locally":"never"}]}'
  run_setup >/dev/null
  merge_setup_pr
  assert_contains "$(cat "$P/CODING_STANDARDS.md")" "breaking: wrote a wrong value (needs: ci)"
}

test_c_setup_refuses_a_needs_answer_the_reader_would_reject() {
  seed_checks
  git -C "$P" push -q origin main
  local bad= out= rc=
  for bad in 'a,,b' 'mac os' '-x'; do
    answers '{"checks":[{"command":"./test.sh","break_cmd":"echo broken >value","break":"wrote a wrong value","needs":"'"$bad"'"}]}'
    rc=0
    out=$(run_setup 2>&1) || rc=$?
    assert_contains "$out" "must be capability names" "$bad"
  done
}

# The results ledger (#546, ADR 0006): checks.sh writes an entry per check it
# runs, only from a clean checkout of a committed tree, keyed by tree, command
# and environment (OS plus the check's needs), with its log kept.

test_c_a_check_line_can_mark_itself_non_hermetic_beside_its_needs() {
  mkdir -p p
  printf '## Checks\n\n- `./a`: x\n- `./b`: x (non-hermetic)\n- `./c`: x (needs: macos) (non-hermetic)\n- `./d`: x (non-hermetic) (needs: ksp)\n' >p/CODING_STANDARDS.md
  local json=
  json=$("$CHECKS" json --dir p)
  assert_eq '[true,false,false,false]' "$(printf '%s' "$json" | jq -c '[.checks[].hermetic]')"
  assert_eq '[[],[],["macos"],["ksp"]]' "$(printf '%s' "$json" | jq -c '[.checks[].needs]')"
  assert_eq './a ./b ./c ./d' "$(printf '%s' "$json" | jq -r '[.checks[].command] | join(" ")')"
}

# A committed project p with two checks, one of them non-hermetic.
ledger_project() {
  mkdir -p p
  git -C p init -q
  printf '## Checks\n\n- `echo unit ok`: x\n- `echo e2e ok`: x (non-hermetic)\n' >p/CODING_STANDARDS.md
  git -C p add -A
  git -C p -c user.name=t -c user.email=t@t commit -q -m checks
}

test_c_a_clean_committed_checkout_writes_a_ledger_entry_per_check() {
  ledger_project
  local out= tree=
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led) || fail "run failed: $out"
  assert_eq 2 "$(ls led/*.json | wc -l | tr -d ' ')"
  local entry=
  entry=$(printf '%s' "$out" | jq -r '.results[0].ledger')
  [ -f "$entry" ] || fail "results[0].ledger names no file: $entry"
  assert_eq "$tree" "$(jq -r .tree "$entry")"
  assert_eq "echo unit ok" "$(jq -r .command "$entry")"
  assert_eq '{"os":"linux","needs":[]}' "$(jq -c .environment "$entry")"
  assert_eq true "$(jq -r .passed "$entry")"
  assert_eq "unit ok" "$(cat "$(jq -r .log "$entry")")"
  assert_eq false "$(jq -r .hermetic "$(printf '%s' "$out" | jq -r '.results[1].ledger')")" "the e2e check is non-hermetic"
}

test_c_a_dirty_worktree_writes_no_ledger_entry_and_says_why() {
  ledger_project
  echo scratch >p/untracked
  local out=
  out=$("$CHECKS" run --dir p --in p --ledger led) || fail "run failed: $out"
  [ ! -e led ] || [ -z "$(ls led)" ] || fail "a dirty worktree wrote ledger entries: $(ls led)"
  assert_eq null "$(printf '%s' "$out" | jq -c '.results[0].ledger')"
  assert_contains "$(printf '%s' "$out" | jq -r .ledger.why)" "uncommitted"
}

test_c_a_worker_ledgers_to_the_run_folder_and_runs_each_check_once() {
  ledger_project
  printf '## Checks\n\n- `echo x >>../count; echo ok`: x\n' >p/CODING_STANDARDS.md
  git -C p -c user.name=t -c user.email=t@t commit -qam one
  local out=
  out=$(ARTISAN_RUN_DIR="$TEST_TMPDIR/run" "$CHECKS" run --worker --dir p --in p --suite ./other) || fail "run failed: $out"
  assert_eq 1 "$(wc -l <count | tr -d ' ')" "the check ran once"
  assert_contains "$(printf '%s' "$out" | jq -r '.results[0].ledger')" "$TEST_TMPDIR/run/ledger/"
}

test_c_lookup_offers_a_non_hermetic_entry_only_in_its_own_environment() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local tree=
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  local look=
  look() { ARTISAN_HOST_OS=$1 "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command "$2" | jq length; }
  assert_eq 1 "$(look linux 'echo e2e ok')" "non-hermetic, same environment"
  assert_eq 0 "$(look macos 'echo e2e ok')" "non-hermetic, another environment"
  assert_eq 1 "$(look macos 'echo unit ok')" "hermetic, another environment"
  assert_eq 0 "$(look linux 'echo other')" "another command"
  assert_eq 0 "$(ARTISAN_HOST_OS=linux "$CHECKS" ledger --ledger led --dir p --tree 0000 --command 'echo unit ok' | jq length)" "another tree"
}

# A red then a green entry for one check and tree, from two environments (a
# hermetic check is offered in both), written in the same second (#747).
# The green entry's file is renamed to sort first, so a tie on written_at
# alone would leave the red one last.
test_c_lookup_puts_a_green_entry_written_after_a_red_one_in_the_same_second_last() {
  ledger_project
  printf '## Checks\n\n- `test ! -e ../flaky && echo ok`: x\n' >p/CODING_STANDARDS.md
  git -C p -c user.name=t -c user.email=t@t commit -qam flaky
  touch flaky
  ARTISAN_HOST_OS=macos "$CHECKS" run --dir p --in p --ledger led >/dev/null || true
  mv led/*.json led/z.json
  rm flaky
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local green=
  green=$(grep -l '"passed": true' led/*.json)
  mv "$green" led/0.json
  local at=
  at=$(jq -r .written_at led/0.json)
  jq --arg at "$at" '.written_at = $at' led/z.json >led/z.tmp && mv led/z.tmp led/z.json
  local tree=
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  assert_eq '[false,true]' "$(ARTISAN_HOST_OS=linux "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'test ! -e ../flaky && echo ok' | jq -c 'map(.passed)')" "the green entry is the newest"
}

# A later entry (higher seq) dated earlier, as when a writer's clock is
# behind, still sorts last: seq orders entries that carry it (#747).
test_c_lookup_orders_entries_with_seq_by_seq_over_written_at() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local f= tree=
  f=$(grep -l '"echo unit ok"' led/*.json)
  jq '.written_at = "2026-01-01T00:00:09Z" | .passed = false | .seq = 1' "$f" >led/a.json
  jq '.written_at = "2026-01-01T00:00:01Z" | .passed = true | .environment.os = "macos" | .seq = 2' "$f" >led/b.json
  rm "$f"
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  assert_eq '[false,true]' "$(ARTISAN_HOST_OS=linux "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'echo unit ok' | jq -c 'map(.passed)')"
}

test_c_lookup_names_a_corrupt_entry_that_does_not_sort_last() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  printf 'not json\n' >led/0-bad.json
  : >led/0-empty.json
  printf '[]\n' >led/0-list.json
  cp "$(grep -l '"echo unit ok"' led/*.json)" led/0-unreadable.json && chmod 000 led/0-unreadable.json
  local tree="" out="" rc=0 bad=""
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'echo unit ok' 2>err) || rc=$?
  assert_eq 0 "$rc" "the other entries are still offered: $(cat err)"
  assert_eq 1 "$(printf '%s' "$out" | jq length)"
  for bad in 0-bad 0-empty 0-list 0-unreadable; do
    assert_contains "$(cat err)" "led/$bad.json"
  done
}

test_c_lookup_fails_on_an_unreadable_ledger_folder() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local tree="" out="" rc=0 mode=""
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  for mode in 000 355 644; do
    chmod "$mode" led
    rc=0
    out=$("$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'echo unit ok' 2>err) || rc=$?
    chmod 755 led
    [ "$rc" != 0 ] || fail "mode $mode: exited 0: $out"
    assert_contains "$(cat err)" "checks.sh: cannot read the ledger led"
  done
}

test_c_lookup_fails_when_the_ledger_cannot_be_reached_through_its_parent() {
  ledger_project
  mkdir -p up/led
  local out="" rc=0
  chmod 000 up
  out=$("$CHECKS" ledger --ledger up/led --dir p --tree 0000 --command 'echo unit ok' 2>err) || rc=$?
  chmod 755 up
  [ "$rc" != 0 ] || fail "exited 0: $out"
  assert_contains "$(cat err)" "checks.sh: cannot read the ledger up/led"
  assert_eq '[]' "$("$CHECKS" ledger --ledger no/such/ledger --dir p --tree 0000 --command 'echo unit ok')" "no ledger yet"
}

test_c_reuse_runs_every_check_when_the_ledger_cannot_be_read() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local out="" rc=0
  chmod 355 led
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led --reuse 2>err) || rc=$?
  chmod 755 led
  assert_eq 0 "$rc" "$out $(cat err)"
  assert_eq '[null,null]' "$(printf '%s' "$out" | jq -c '[.results[].reused]')"
  assert_contains "$(cat err)" "checks.sh: cannot read the ledger"
}

# A corrupt entry doesn't stop later ones being written.
test_c_a_write_names_a_corrupt_entry_and_still_ledgers() {
  ledger_project
  mkdir led && printf 'not json\n' >led/zz-bad.json
  local out=""
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led 2>err) || fail "run failed: $out"
  assert_eq '[1,2]' "$(printf '%s' "$out" | jq -r '.results[].ledger' | xargs jq -s -c 'map(.seq)')"
  assert_contains "$(cat err)" "led/zz-bad.json"
}

# An older ledger's entries carry whole-second written_at and no seq: they
# still read, newest written_at last (#747).
test_c_lookup_reads_an_older_ledger_without_seq_newest_last() {
  ledger_project
  ARTISAN_HOST_OS=linux "$CHECKS" run --dir p --in p --ledger led >/dev/null || fail "run failed"
  local f= tree=
  f=$(grep -l '"echo unit ok"' led/*.json)
  jq '.written_at = "2026-01-01T00:00:02Z" | .passed = true | del(.seq)' "$f" >led/a.json
  jq '.written_at = "2026-01-01T00:00:01Z" | .passed = false | .environment.os = "macos" | del(.seq)' "$f" >led/b.json
  rm -f led/*.json.tmp* "$f"
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  assert_eq '[false,true]' "$(ARTISAN_HOST_OS=linux "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'echo unit ok' | jq -c 'map(.passed)')"
}

test_c_a_suite_joining_a_non_hermetic_check_is_offered_only_in_its_own_environment() {
  ledger_project
  local suite= tree= out=
  suite=$("$CHECKS" suite --dir p)
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  echo ok >suite.log
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" record --dir p --in p --ledger led --commit HEAD --command "$suite" \
    --exit-code 0 --seconds 1 --log suite.log) || fail "record failed: $out"
  assert_eq false "$(jq -r .hermetic "$(printf '%s' "$out" | jq -r .ledger)")" "the suite joins a non-hermetic check"
  look() { ARTISAN_HOST_OS=$1 "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command "$suite" | jq length; }
  assert_eq 0 "$(look macos)" "another environment"
  assert_eq 1 "$(look linux)" "its own environment"
}

test_c_a_suite_entry_needs_what_any_check_it_joins_needs() {
  mkdir -p p
  git -C p init -q
  printf '## Checks\n\n- `echo a`: x (needs: ksp)\n- `echo b`: x (needs: gpu)\n- `echo c`: x\n' >p/CODING_STANDARDS.md
  git -C p add -A
  git -C p -c user.name=t -c user.email=t@t commit -q -m checks
  local suite= out=
  suite=$("$CHECKS" suite --dir p)
  echo ok >suite.log
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" record --dir p --in p --ledger led --commit HEAD --command "$suite" \
    --exit-code 0 --seconds 1 --log suite.log) || fail "record failed: $out"
  assert_eq '["ksp","gpu"]' "$(jq -c .environment.needs "$(printf '%s' "$out" | jq -r .ledger)")"
  assert_eq true "$(jq -r .hermetic "$(printf '%s' "$out" | jq -r .ledger)")" "every joined check is hermetic"
}

test_c_a_command_that_is_no_recorded_check_nor_a_join_of_them_is_not_offered_in_another_environment() {
  ledger_project
  local tree= out=
  tree=$(git -C p rev-parse 'HEAD^{tree}')
  echo ok >suite.log
  out=$(ARTISAN_HOST_OS=linux "$CHECKS" record --dir p --in p --ledger led --commit HEAD --command 'echo unit ok && echo e2e ok' \
    --exit-code 0 --seconds 1 --log suite.log) || fail "record failed: $out"
  assert_eq false "$(jq -r .hermetic "$(printf '%s' "$out" | jq -r .ledger)")" "its checks can't be told"
  look() { ARTISAN_HOST_OS=$1 "$CHECKS" ledger --ledger led --dir p --tree "$tree" --command 'echo unit ok && echo e2e ok' | jq length; }
  assert_eq 0 "$(look macos)" "another environment"
  assert_eq 1 "$(look linux)" "its own environment"
}

test_c_record_fails_when_the_ledger_entry_cannot_be_written() {
  ledger_project
  printf 'ok\n' >suite.log
  mkdir led && chmod 555 led
  local out="" rc=0
  out=$("$CHECKS" record --dir p --in p --ledger led --commit HEAD --command 'echo unit ok' \
    --exit-code 0 --seconds 1 --log suite.log 2>err) || rc=$?
  chmod 755 led
  [ "$rc" != 0 ] || fail "record exited 0 with nothing written: $out"
  assert_contains "$(cat err)" "checks.sh: could not write the ledger entry"
}

test_c_run_says_why_when_a_ledger_entry_cannot_be_written() {
  ledger_project
  mkdir led && chmod 555 led
  local out="" rc=0
  out=$("$CHECKS" run --dir p --in p --ledger led 2>err) || rc=$?
  chmod 755 led
  assert_eq 0 "$rc" "the checks passed: $out $(cat err)"
  assert_eq "true true" "$(printf '%s' "$out" | jq -r '[.results[].passed] | join(" ")')"
  assert_eq null "$(printf '%s' "$out" | jq -c '.results[0].ledger')"
  assert_contains "$(printf '%s' "$out" | jq -r '.results[0].ledger_why')" "could not write the ledger entry"
}

test_c_a_check_that_dirties_the_tree_writes_no_ledger_entry() {
  ledger_project
  printf '## Checks\n\n- `echo built >artifact`: x\n- `echo after`: x\n' >p/CODING_STANDARDS.md
  git -C p -c user.name=t -c user.email=t@t commit -qam dirtying
  local out=
  out=$("$CHECKS" run --dir p --in p --ledger led) || fail "run failed: $out"
  assert_eq null "$(printf '%s' "$out" | jq -c '.results[0].ledger')" "the dirtying check"
  assert_contains "$(printf '%s' "$out" | jq -r '.results[0].ledger_why')" "changed the checkout"
  assert_eq null "$(printf '%s' "$out" | jq -c '.results[1].ledger')" "a check after it runs on a dirty tree"
}

# Unproven, waiver and scheduled markers (#550).
standards() { mkdir -p "$TEST_TMPDIR/m" && cat >"$TEST_TMPDIR/m/CODING_STANDARDS.md"; }

test_c_unproven_waiver_and_scheduled_markers_are_read() {
  standards <<'MD'
## Checks

- `./test.sh`: proven to fail on 2026-12-01, breaking: x
- `./sec.sh`: unproven, because: no safe way to plant a leak (needs: docker)
- `./cov.sh`: unproven, because: nothing to measure
- `./audit.sh`: proven to fail on 2026-12-01, breaking: y (scheduled) (non-hermetic)

## Waivers

- `./sec.sh`: the scanner has no test mode
- e2e: no browser surface
- `./cov.sh`:
MD
  local d="$TEST_TMPDIR/m" json=
  json=$("$CHECKS" json --dir "$d")
  assert_eq "./test.sh ./sec.sh ./cov.sh" "$(printf '%s' "$json" | jq -r '[.checks[].command] | join(" ")')"
  assert_eq '[null,"no safe way to plant a leak","nothing to measure"]' "$(printf '%s' "$json" | jq -c '[.checks[].unproven]')"
  assert_eq '[null,"the scanner has no test mode",null]' "$(printf '%s' "$json" | jq -c '[.checks[].waiver]')"
  assert_eq '["docker"]' "$(printf '%s' "$json" | jq -c '.checks[1].needs')"
  assert_eq '[{"subject":"./sec.sh","reason":"the scanner has no test mode"},{"subject":"e2e","reason":"no browser surface"}]' \
    "$(printf '%s' "$json" | jq -c .waivers)"
  assert_eq '["./audit.sh",false]' "$(printf '%s' "$json" | jq -c '[.scheduled[0].command, .scheduled[0].hermetic]')"
  # An unproven check still runs; a scheduled one is no part of the merge suite.
  assert_eq "( ./test.sh ) && ( ./sec.sh ) && ( ./cov.sh )" "$("$CHECKS" suite --dir "$d")"
  assert_eq "./cov.sh" "$("$CHECKS" unwaived --dir "$d")"
}

test_c_a_gate_job_that_runs_no_recorded_check_is_named() {
  standards <<'MD'
## Checks

- `npm test`: proven to fail on 2026-12-01, breaking: x
- `./lint.sh`: unproven, because: z
- `./audit.sh`: proven to fail on 2026-12-01, breaking: y (scheduled)
MD
  local d="$TEST_TMPDIR/m" out= rc=0
  mkdir -p "$d/.github/workflows"
  cat >"$d/.github/workflows/ci.yml" <<'YML'
name: ci
on: [pull_request]
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: npm test -- --shard=1/2
  lint:
    steps:
      - name: Lint
        run: |
          set -e
          ./lint.sh
  e2e:
    name: Browser tests
    steps:
      - run: npm test:e2e
      - run: |
          # npm test runs elsewhere
          npx playwright test
  audit:
    steps:
      - run: "./audit.sh"
  shared:
    uses: org/repo/.github/workflows/x.yml@v1
  advisory:
    continue-on-error: true
    steps:
      - run: ./other.sh
YML
  out=$("$CHECKS" unrecorded-jobs --dir "$d" --workflow ci.yml) || rc=$?
  assert_eq 0 "$rc"
  assert_eq "e2e
audit
shared" "$out"
  out=$("$CHECKS" unrecorded-jobs --dir "$d" --workflow missing.yml 2>&1) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" "missing.yml"
}

test_c_a_scheduled_line_never_hides_the_gate_line_and_unproven_reads_in_any_case() {
  standards <<'MD'
## Checks

- `./audit.sh`: proven to fail on 2026-12-01, breaking: y (scheduled)
- `./audit.sh`: Unproven, because: no feed to break
MD
  local json=
  json=$("$CHECKS" json --dir "$TEST_TMPDIR/m")
  assert_eq '["./audit.sh"]' "$(printf '%s' "$json" | jq -c '[.checks[].command]')"
  assert_eq '["./audit.sh"]' "$(printf '%s' "$json" | jq -c '[.scheduled[].command]')"
  assert_eq '["./audit.sh"]' "$(printf '%s' "$json" | jq -c .unwaived)"
}

test_c_a_check_this_machine_cant_meet_with_no_gate_workflow_is_named_with_its_fixes() {
  standards <<'MD'
## Checks

- `sh test.sh`: proven to fail on 2026-12-01, breaking: x
- `sh gpu.sh`: proven to fail on 2026-12-01, breaking: y (needs: gpu)
- `sh e2e.sh`: proven to fail on 2026-12-01, breaking: z (needs: ci)
MD
  local d="$TEST_TMPDIR/m" out=
  out=$("$CHECKS" unrunnable --dir "$d")
  assert_eq 2 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "one line per such check"
  assert_not_contains "$out" 'sh test.sh'
  assert_contains "$out" '`sh gpu.sh` (needs: gpu; this machine lacks gpu)'
  assert_contains "$out" 'no gate workflow'
  assert_contains "$out" 'record a gate workflow (`ci_gate.workflow`'
  assert_contains "$out" 'unproven with a waiver'
  assert_contains "$out" 'that runs the check'
  assert_contains "$out" 'declare `gpu` on a machine that has it (`machine-setup.sh capabilities`) and run the pipeline there'
  assert_contains "$out" 'No machine can declare `ci`'
  # With a gate workflow the worker's CI run covers them: nothing to name.
  mkdir -p "$d/.artisan-agent"
  printf 'ci_gate:\n  workflow: ci.yml\n' >"$d/.artisan-agent/config.yml"
  assert_eq "" "$("$CHECKS" unrunnable --dir "$d")"
}

test_c_a_command_in_a_trailing_comment_is_not_run() {
  standards <<'MD'
## Checks

- `npm test`: proven to fail on 2026-12-01, breaking: x
MD
  local d="$TEST_TMPDIR/m"
  printf 'jobs:\n  build:\n    steps:\n      - run: |\n          make build # npm test later\n' >"$d/ci.yml"
  assert_eq build "$("$CHECKS" unrecorded-jobs --dir "$d" --workflow ci.yml)"
}
