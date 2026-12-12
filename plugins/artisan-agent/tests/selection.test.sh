# selection.sh (#837, ADR 0008): the floor of a change (the test files that
# name a changed path, the guard tests and the learned floor's entries for the
# changed paths) and the test index (one line per test file, from its header,
# cached until a test file changes). Driven through its command line over a
# seeded repo.

SEL="$PLUGIN_ROOT/scripts/selection.sh"

# seed_repo: a repo in ./repo with two scripts, their tests, a guard test, a
# test that names a look-alike file, and a learned floor; committed as base.
seed_repo() {
  mkdir -p repo/src repo/tests repo/docs repo/.artisan-agent
  cd repo || exit 1
  git init -q -b main
  git config user.email t@example.com
  git config user.name t
  printf 'echo export\n' >src/export.sh
  printf 'echo billing\n' >src/billing.sh
  printf '# Notes\n' >docs/notes.md
  printf '# export.sh: writes the CSV export\n. src/export.sh\n' >tests/export.test.sh
  printf '# billing.sh: charges the card\nbash src/billing.sh\n' >tests/billing.test.sh
  printf '# Every script parses\nfor f in src/*; do bash -n "$f"; done\n' >tests/lint.test.sh
  printf '# The re-export\nbash src/re-export.sh\n' >tests/re-export.test.sh
  printf '# A slow one the learned floor names\ntrue\n' >tests/slow.test.sh
  printf '# Never selected here\ntrue\n' >tests/never.test.sh
  printf '# The guard tests\nguard lint\nexclude never not a scanner\n' >tests/guard.txt
  printf '# Missed tests, by the path whose change missed them\nsrc/export.sh tests/slow.test.sh\nsrc/billing.sh tests/never.test.sh\n' \
    >.artisan-agent/learned-floor.txt
  git add -A
  git commit -qm base
}

test_the_floor_lists_named_tests_guard_tests_and_learned_floor_entries_and_nothing_else() {
  seed_repo
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  assert_eq "tests/export.test.sh
tests/lint.test.sh
tests/slow.test.sh" "$("$SEL" floor --base main~1 2>err.txt)"
  assert_eq "" "$(cat err.txt)" "nothing on stderr"
}

test_a_changed_test_file_and_a_learned_floor_folder_entry_are_in_the_floor() {
  seed_repo
  printf 'docs/ tests/never.test.sh\n' >>.artisan-agent/learned-floor.txt
  printf '# billing.sh: charges the card twice\n' >tests/billing.test.sh
  printf '# More notes\n' >docs/notes.md
  git commit -qam change
  assert_eq "tests/billing.test.sh
tests/lint.test.sh
tests/never.test.sh" "$("$SEL" floor --base main~1)"
}

test_a_change_no_test_names_in_a_repo_without_guard_tests_has_an_empty_floor() {
  seed_repo
  git rm -q tests/guard.txt .artisan-agent/learned-floor.txt
  git commit -qm "no guard tests"
  printf 'docs\n' >README
  git add README
  git commit -qm readme
  assert_eq "" "$("$SEL" floor --base main~1)"
}

test_the_floor_needs_a_base_it_can_diff() {
  seed_repo
  assert_status 2 "$SEL" floor
  assert_status 1 "$SEL" floor --base no-such-ref
}

test_the_index_has_one_line_per_test_file_from_its_header_and_is_rebuilt_when_a_test_changes() {
  seed_repo
  printf '#!/usr/bin/env bash\n\n# whole-tree rule: every script parses\ntrue\n' >tests/lint.test.sh
  printf 'true\n' >tests/never.test.sh
  git commit -qam headers
  "$SEL" index >index.txt 2>err.txt
  assert_eq "tests/billing.test.sh: billing.sh: charges the card
tests/export.test.sh: export.sh: writes the CSV export
tests/lint.test.sh: whole-tree rule: every script parses
tests/never.test.sh: 
tests/re-export.test.sh: The re-export
tests/slow.test.sh: A slow one the learned floor names" "$(cat index.txt)"
  assert_contains "$(cat err.txt)" "built the test index (6 test files)"
  "$SEL" index >again.txt 2>err.txt
  assert_eq "$(cat index.txt)" "$(cat again.txt)" "the cached index"
  assert_eq "" "$(cat err.txt)" "a cached index is not rebuilt"
  printf '# Notes changed\n' >docs/notes.md
  "$SEL" index >/dev/null 2>err.txt
  assert_eq "" "$(cat err.txt)" "a change outside the tests keeps the cache"
  printf '# export.sh: writes the CSV and JSON exports\n' >tests/export.test.sh
  "$SEL" index >changed.txt 2>err.txt
  assert_contains "$(cat err.txt)" "built the test index"
  assert_contains "$(cat changed.txt)" "tests/export.test.sh: export.sh: writes the CSV and JSON exports"
}

test_a_repo_without_guard_tests_still_gets_its_learned_floor() { # review of #837
  seed_repo
  git rm -q tests/guard.txt
  git commit -qm "no guard tests"
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  assert_eq "tests/export.test.sh
tests/slow.test.sh" "$("$SEL" floor --base main~1)"
}

test_a_learned_floor_entry_whose_test_is_gone_is_left_out_without_failing() { # review of #837
  seed_repo
  printf 'src/export.sh tests/zz-gone.test.sh\n' >>.artisan-agent/learned-floor.txt
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  local out=
  out=$("$SEL" floor --base main~1) || fail "floor exited non-zero"
  assert_eq "tests/export.test.sh
tests/lint.test.sh
tests/slow.test.sh" "$out"
}

test_a_test_file_deleted_from_the_working_tree_is_left_out_of_the_floor_and_the_index() { # review of #837
  seed_repo
  printf '# zz\nbash src/export.sh\n' >tests/zz.test.sh
  git add tests/zz.test.sh
  git commit -qm zz
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  rm tests/zz.test.sh
  local out=
  out=$("$SEL" floor --base main~1) || fail "floor exited non-zero"
  assert_eq "tests/export.test.sh
tests/lint.test.sh
tests/slow.test.sh" "$out"
  out=$("$SEL" index 2>/dev/null) || fail "index exited non-zero"
  assert_not_contains "$out" "tests/zz.test.sh"
}

test_a_header_over_several_lines_gives_its_first_sentence_on_one_line() { # review of #837
  seed_repo
  printf '#!/bin/sh\n# selection.sh (#837): the floor of a change (the\n# test files that name it). More detail\n# follows here.\ntrue\n' >tests/never.test.sh
  printf '// Exports the CSV\n// for billing\nok()\n' >tests/billing.test.sh
  git commit -qam headers
  local out=
  out=$("$SEL" index 2>/dev/null)
  assert_contains "$out" "tests/never.test.sh: selection.sh (#837): the floor of a change (the test files that name it).
"
  assert_contains "$out" "tests/billing.test.sh: Exports the CSV for billing
"
}

# ---- risk (#839): the verifier's change-risk step ----

# stub_claude risk-json: a `claude` first on PATH that records its arguments
# in claude.args and its stdin in claude.prompt, and answers the judgment
# risk-json the way `claude -p --output-format json` does.
stub_claude() {
  mkdir -p "$TEST_TMPDIR/bin"
  printf '%s\n' "$1" >"$TEST_TMPDIR/judgment.json"
  cat >"$TEST_TMPDIR/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '[%s]\n' "$@" >"$TEST_TMPDIR/claude.args"
cat >"$TEST_TMPDIR/claude.prompt"
jq -n --rawfile j "$TEST_TMPDIR/judgment.json" '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.04,
  result: ("Here is my judgment:\n```json\n" + $j + "```")}'
STUB
  chmod +x "$TEST_TMPDIR/bin/claude"
  PATH="$TEST_TMPDIR/bin:$PATH"
  export TEST_TMPDIR
}

# selection_on [config lines]: test selection on, with a command that
# records the test files it was given in ran.txt, and a suite that records
# that it ran in suite.txt; committed.
selection_on() {
  {
    printf 'selected_tests_command: sh %s/runner.sh {tests}\n' "$TEST_TMPDIR"
    printf '%s\n' "$@"
  } >.artisan-agent/config.yml
  printf 'printf "%%s\\n" "$@" >>%s/ran.txt\n' "$TEST_TMPDIR" >"$TEST_TMPDIR/runner.sh"
  git add -A
  git commit -qm "selection on"
}

risk() { # args...: selection.sh risk on main~1...HEAD, its record in risk.json
  printf '# Ticket 9: Export JSON\n- [ ] the export writes JSON\n' >"$TEST_TMPDIR/ticket.md"
  "$SEL" risk --base main~1 --ticket "$TEST_TMPDIR/ticket.md" --suite "echo suite >>$TEST_TMPDIR/suite.txt" \
    --out "$TEST_TMPDIR/risk.json" "$@" >/dev/null 2>"$TEST_TMPDIR/risk.err"
}

test_risk_runs_the_extra_tests_the_judgment_lists_and_not_the_floor_again() {
  seed_repo
  selection_on
  stub_claude '{"risk": "low", "reason": "one function in the export", "tests": ["tests/billing.test.sh", "tests/export.test.sh", "tests/no-such.test.sh"]}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "tests/billing.test.sh" "$(cat "$TEST_TMPDIR/ran.txt")" "only the extra test the floor lacks"
  [ ! -e "$TEST_TMPDIR/suite.txt" ] || fail "the full suite ran for a low-risk change"
  local args= prompt=
  args=$(cat "$TEST_TMPDIR/claude.args")
  assert_contains "$args" "[--model]
[claude-sonnet-5-5]"
  assert_contains "$args" "[--max-budget-usd]
[0.25]"
  prompt=$(cat "$TEST_TMPDIR/claude.prompt")
  assert_contains "$prompt" "+echo export v2" "the diff"
  assert_contains "$prompt" "the export writes JSON" "the ticket"
  assert_contains "$prompt" "tests/billing.test.sh: billing.sh: charges the card" "the test index"
  assert_eq 'low|one function in the export|tests/billing.test.sh|tests|true' \
    "$(jq -r '[.risk, .reason, (.tests | join(" ")), .ran, .passed] | map(tostring) | join("|")' "$TEST_TMPDIR/risk.json")"
}

test_risk_runs_the_full_suite_for_a_high_risk_judgment() {
  seed_repo
  selection_on
  stub_claude '{"risk": "high", "reason": "changes the CSV format every reader parses", "tests": ["tests/billing.test.sh"]}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq suite "$(cat "$TEST_TMPDIR/suite.txt")"
  [ ! -e "$TEST_TMPDIR/ran.txt" ] || fail "the selection ran as well as the suite"
  assert_eq 'high|suite|true' "$(jq -r '[.risk, .ran, .passed] | map(tostring) | join("|")' "$TEST_TMPDIR/risk.json")"
}

test_an_area_floor_above_the_judgment_raises_it_and_one_below_leaves_it() {
  seed_repo
  selection_on 'areas:' '  exports:' '    paths: [src/export.sh]' '    risk: low' '  billing:' '    paths: [src]' '    risk: high'
  stub_claude '{"risk": "medium", "reason": "the export feeds billing", "tests": []}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "high|medium" "$(jq -r '[.risk, .judged.risk] | join("|")' "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "the export feeds billing; raised to high by the area billing's risk floor"
  assert_eq suite "$(cat "$TEST_TMPDIR/suite.txt")" "high after the floor runs the full suite"
  # Without the high area, the low one leaves the judgment as it was.
  selection_on 'areas:' '  exports:' '    paths: [src/export.sh]' '    risk: low'
  printf 'echo export v3\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "medium|the export feeds billing|none" "$(jq -r '[.risk, .reason, .ran] | join("|")' "$TEST_TMPDIR/risk.json")"
}

test_a_ticket_risk_floor_raises_the_judgment_and_runs_the_full_suite() {
  seed_repo
  selection_on
  stub_claude '{"risk": "low", "reason": "one line", "tests": []}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk --risk-floor high || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "high|low|suite" "$(jq -r '[.risk, .judged.risk, .ran] | join("|")' "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "raised to high by the ticket's risk floor"
}

test_tighten_raises_a_low_judgment_to_medium_with_the_reason_and_leaves_a_higher_one() { # #845
  seed_repo
  selection_on
  stub_claude '{"risk": "low", "reason": "one line", "tests": []}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk --tighten "#2 missed tests/x.test.sh" || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "medium|low" "$(jq -r '[.risk, .judged.risk] | join("|")' "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "raised to medium by a miss earlier in the run: #2 missed tests/x.test.sh"
  assert_eq "tightened" "$(jq -r '.floors[0] | keys[] | select(. != "risk")' "$TEST_TMPDIR/risk.json")"
  risk --tighten "#2 missed tests/x.test.sh" --risk-floor high || fail "risk failed"
  assert_eq "high" "$(jq -r .risk "$TEST_TMPDIR/risk.json")"
}

test_learned_reads_a_second_file_for_the_floor_and_the_risk_record() { # #845
  seed_repo
  selection_on
  stub_claude '{"risk": "low", "reason": "one line", "tests": []}'
  printf 'src/export.sh tests/never.test.sh\n' >"$TEST_TMPDIR/run-learned.txt"
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  assert_contains "$("$SEL" floor --base main~1 --learned "$TEST_TMPDIR/run-learned.txt")" "tests/never.test.sh"
  risk --learned "$TEST_TMPDIR/run-learned.txt" || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_contains "$(jq -r '.floor | join(" ")' "$TEST_TMPDIR/risk.json")" "tests/never.test.sh"
}

test_a_docs_only_change_is_low_by_the_generic_default_unless_an_area_floor_raises_it() {
  seed_repo
  selection_on
  stub_claude '{"risk": "high", "reason": "never asked", "tests": []}'
  printf '# More notes\n' >docs/notes.md
  git commit -qam docs
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  [ ! -e "$TEST_TMPDIR/claude.args" ] || fail "a docs-only change was judged"
  assert_eq "low|null|none" "$(jq -r '[.risk, (.judged | tostring), .ran] | join("|")' "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "docs-only"
  selection_on 'areas:' '  handbook:' '    paths: [docs/]' '    risk: medium'
  printf '# Even more notes\n' >docs/notes.md
  git commit -qam docs
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq medium "$(jq -r .risk "$TEST_TMPDIR/risk.json")"
}

test_a_judgment_that_cannot_be_read_is_medium_and_says_why() {
  seed_repo
  selection_on
  stub_claude 'I think it is fine.'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq medium "$(jq -r .risk "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "the judgment failed"
}

test_risk_judges_nothing_with_selection_off_or_no_command() {
  seed_repo
  stub_claude '{"risk": "high", "reason": "never asked", "tests": []}'
  printf 'echo export v2\n' >src/export.sh
  git commit -qam change
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_eq "null|none" "$(jq -r '[(.risk | tostring), .ran] | join("|")' "$TEST_TMPDIR/risk.json")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "no selected_tests_command"
  selection_on 'test_selection: off'
  risk || fail "risk failed: $(cat "$TEST_TMPDIR/risk.err")"
  assert_contains "$(jq -r .reason "$TEST_TMPDIR/risk.json")" "test selection is off"
  [ ! -e "$TEST_TMPDIR/claude.args" ] || fail "judged with selection off"
}
