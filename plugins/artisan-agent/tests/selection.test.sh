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
