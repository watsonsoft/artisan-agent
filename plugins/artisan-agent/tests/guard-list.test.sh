# whole-tree rule: every whole-tree rule test is a guard test or excluded with a reason
# The guard tests: tests that check the whole plugin tree rather than one seam.
# tests/guard.txt lists them ("guard <file>") and the whole-tree scanners left
# out on purpose ("exclude <file> <why>"); tests/run.sh --guard runs just those.

GUARD_LIST="$TESTS_DIR/guard.txt"

# listed kind: the test names (no .test.sh) the list gives that kind.
listed() { awk -v k="$1" '$1 == k { print $2 }' "$GUARD_LIST"; }

# scanning_tests: every test file that checks the tree against a rule: one that
# walks it (a find or recursive grep from $PLUGIN_ROOT, a scan or shell_files
# helper handed it, or a glob over its scripts or skills), or one that says so
# on a "# whole-tree rule: <what>" line, for the rules that read a few named
# files (version, doc layout, state fields, the CI workflow, hooks wiring).
scanning_tests() {
  local dir=${1:-$TESTS_DIR}
  {
    grep -lE 'find "\$PLUGIN_ROOT|grep -[a-zA-Z]*r[a-zA-Z]* .*PLUGIN_ROOT|(scan|shell_files) "\$PLUGIN_ROOT|"\$PLUGIN_ROOT"/(scripts|skills)/\*' \
      "$dir"/*.test.sh || true
    grep -l '^# whole-tree rule: ' "$dir"/*.test.sh || true
  } | while IFS= read -r f; do
    basename "$f" .test.sh
  done | sort -u
}

test_the_list_names_the_whole_tree_rule_tests() {
  local n=
  for n in version state state-compat bare-local jq-args doc-layout guard-list tracker ci-workflow main-checkout; do
    in_list "$n" "$(listed guard)" || fail "$n is not in tests/guard.txt as a guard test"
  done
}

test_every_listed_test_exists() {
  local n=
  for n in $(listed guard) $(listed exclude); do
    [ -f "$TESTS_DIR/$n.test.sh" ] || fail "tests/guard.txt names $n, which has no $n.test.sh"
  done
}

test_every_excluded_test_says_why() {
  local bad=
  bad=$(awk '$1 == "exclude" && NF < 3 { print $2 }' "$GUARD_LIST")
  assert_eq "" "$bad" "excluded without a reason in tests/guard.txt"
}

test_every_line_is_a_guard_or_an_exclusion() {
  local bad=
  bad=$(awk '$0 !~ /^#/ && NF > 0 && $1 != "guard" && $1 != "exclude" { print }' "$GUARD_LIST")
  assert_eq "" "$bad" "lines in tests/guard.txt that are not 'guard <file>' or 'exclude <file> <why>'"
}

# in_list name list: whether name is a whole line of list. Not the pipe form
# (printf | grep -q): grep -q exits at its match, a printf still writing then
# dies of SIGPIPE, and under pipefail a listed name reads as missing. Under load
# that is how ci-starter-pins came out unlisted (#722). A here-string has no
# writer to kill.
in_list() {
  grep -qxF "$1" <<<"$2"
}

test_in_list_finds_a_name_early_in_a_list_longer_than_a_pipe_buffer() {
  local long=
  long=$(printf 'first\n'; awk 'BEGIN { for (i = 0; i < 20000; i++) print "filler-" i }')
  in_list first "$long" || fail "in_list missed 'first' at the top of a long list"
}

test_every_whole_tree_scanner_is_a_guard_or_deliberately_excluded() {
  local n= missing= all=
  all=$(printf '%s\n%s\n' "$(listed guard)" "$(listed exclude)")
  for n in $(scanning_tests); do
    in_list "$n" "$all" || missing="$missing $n"
  done
  assert_eq "" "$missing" "whole-tree scanning tests in neither list of tests/guard.txt (add 'guard <file>' or 'exclude <file> <why>')"
}

test_a_test_marked_as_a_whole_tree_rule_is_found_as_a_scanner() {
  mkdir suite
  printf '# whole-tree rule: a doc has no TODO\ntest_a() { :; }\n' > suite/marked.test.sh
  printf 'test_b() { :; }\n' > suite/plain.test.sh
  assert_eq "marked" "$(scanning_tests suite)" "scanning tests in a suite with one marked test"
}

test_guard_runs_only_the_guard_tests() {
  mkdir suite
  printf '# a comment\nguard a\nexclude c why not\n' > suite/guard.txt
  printf 'test_one() { :; }\n' > suite/a.test.sh
  printf 'test_two() { :; }\n' > suite/b.test.sh
  printf 'test_three() { :; }\n' > suite/c.test.sh
  local out=
  out=$("$TESTS_DIR/run.sh" --guard suite 2>&1) || fail "run.sh --guard failed: $out"
  assert_contains "$out" "ok   a: test_one"
  assert_not_contains "$out" "b: test_two" "a test outside the list ran under --guard"
  assert_not_contains "$out" "c: test_three" "an excluded test ran under --guard"
  assert_contains "$out" "1 passed, 0 failed"
}

test_guard_with_a_missing_listed_file_fails() {
  mkdir suite
  printf 'guard nothing-here\n' > suite/guard.txt
  printf 'test_a() { :; }\n' > suite/a.test.sh
  local rc=0 out=
  out=$("$TESTS_DIR/run.sh" --guard suite 2>&1) || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$out" "nothing-here"
}

test_guard_with_no_list_fails() {
  mkdir suite
  printf 'test_a() { :; }\n' > suite/a.test.sh
  local rc=0
  "$TESTS_DIR/run.sh" --guard suite >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

test_the_implement_skill_has_workers_run_the_guard_and_ticket_tests() {
  local s=
  s=$(cat "$PLUGIN_ROOT/skills/implement/SKILL.md")
  assert_contains "$s" "tests/run.sh --guard" "SKILL.md does not give the guard command"
  assert_contains "$s" "the guard tests, before the result file" "SKILL.md does not have workers run the guard tests before the result file"
  assert_contains "$s" "Name each test you ran in \`tests.files\`" "SKILL.md does not have workers name the tests they ran"
  assert_contains "$s" '`tests.not_run`' "SKILL.md does not say where a test it couldn't run goes"
}

test_the_implement_skill_says_not_to_run_the_full_suite_locally() {
  # #376: a full local suite is the slow case; #406 sends it to the home PC.
  assert_contains "$(cat "$PLUGIN_ROOT/skills/implement/SKILL.md")" "Never start the full suite on this machine yourself"
}
