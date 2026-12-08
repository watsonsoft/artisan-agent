# leftovers.sh (#652): before a run starts, what earlier runs left behind, here
# and on origin, as one table, and the cleanup of what the Artisan said yes to.
# Fake `gh`; the origin is a local bare repo.

. "$TESTS_DIR/helpers/run-state.sh"

LEFT="$PLUGIN_ROOT/scripts/leftovers.sh"

# A project cloned from a bare origin. $TEST_TMPDIR/merged-heads holds the head
# commits gh reports as merged PRs.
setup_left() {
  ORIGIN="$TEST_TMPDIR/origin.git"
  git_quiet init --bare -b main "$ORIGIN"
  PROJECT="$TEST_TMPDIR/project"
  git_quiet clone "$ORIGIN" "$PROJECT"
  printf '.artisan-agent/runs/\n' >"$PROJECT/.gitignore"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m init
  git_quiet -C "$PROJECT" push -u origin main
  WT="$TEST_TMPDIR/project-wt"
  : >"$TEST_TMPDIR/merged-heads"
  mkdir -p "$TEST_TMPDIR/bin"
  cat >"$TEST_TMPDIR/bin/gh" <<STUB
#!/usr/bin/env bash
[ "\$1 \$2" = "pr list" ] || exit 1
cat "$TEST_TMPDIR/merged-heads"
STUB
  chmod +x "$TEST_TMPDIR/bin/gh"
  PATH="$TEST_TMPDIR/bin:$PATH"
  export PATH
}

commit_in() { # worktree file
  echo "$2" >"$1/$2"
  git_quiet -C "$1" add -A
  git_quiet -C "$1" commit -m "$2"
}

# land branch: a branch with one commit, merged into origin's main.
land() {
  git_quiet -C "$PROJECT" worktree add -b "$1" "$TEST_TMPDIR/land" main
  commit_in "$TEST_TMPDIR/land" "$(echo "$1" | tr / _)"
  git_quiet -C "$TEST_TMPDIR/land" push origin HEAD:main
  git_quiet -C "$PROJECT" worktree remove "$TEST_TMPDIR/land"
  git_quiet -C "$PROJECT" pull --ff-only
}

has_branch() { git -C "$PROJECT" rev-parse -q --verify "refs/heads/$1" >/dev/null && echo yes || echo no; }
on_origin() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$1" >/dev/null && echo yes || echo no; }
is_dir() { [ -d "$1" ] && echo yes || echo no; }
row() { printf '%s\n' "$out" | grep -F "| $1 |" || true; } # what

# state id json: a run folder whose state file is json.
state() {
  mkdir -p "$PROJECT/.artisan-agent/runs/$1"
  printf '%s\n' "$2" >"$PROJECT/.artisan-agent/runs/$1/state.json"
}

test_unmerged_and_uncommitted_work_is_reported_as_kept_and_survives_the_cleanup() {
  setup_left
  land agent/1
  git_quiet -C "$PROJECT" worktree add -b agent/2 "$WT/r1-2.1" main
  commit_in "$WT/r1-2.1" unmerged
  git_quiet -C "$PROJECT" push origin agent/2
  git_quiet -C "$PROJECT" worktree add -b agent/3 "$WT/r1-3.1" main
  echo wip >"$WT/r1-3.1/untracked"
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "branch agent/1")" "remove"
  assert_contains "$(row "branch agent/2")" "keep"
  assert_contains "$(row "branch agent/2")" "not on origin/main"
  assert_contains "$(row "worktree $WT/r1-3.1")" "keep"
  assert_contains "$(row "worktree $WT/r1-3.1")" "uncommitted or untracked work"
  assert_contains "$(row "branch agent/3")" "keep"
  assert_eq yes "$(has_branch agent/1)" "the report deletes nothing"
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq no "$(has_branch agent/1)"
  assert_eq yes "$(has_branch agent/2)"
  assert_eq yes "$(on_origin agent/2)"
  assert_eq yes "$(is_dir "$WT/r1-2.1")"
  assert_eq yes "$(has_branch agent/3)"
  assert_eq wip "$(cat "$WT/r1-3.1/untracked")"
}

test_a_remote_branch_is_deleted_only_with_the_yes() {
  setup_left
  land run/r1
  git_quiet -C "$PROJECT" push origin run/r1
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "remote branch run/r1")" "remove"
  "$LEFT" clean "$PROJECT" >/dev/null
  assert_eq no "$(has_branch run/r1)"
  assert_eq yes "$(on_origin run/r1)" "no --remote, no remote deletion"
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq no "$(on_origin run/r1)"
}

test_a_branch_the_pipeline_did_not_make_goes_only_when_named() {
  setup_left
  land feature/x
  git_quiet -C "$PROJECT" push origin feature/x
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "branch feature/x")" "suggestion"
  assert_contains "$(row "remote branch feature/x")" "suggestion"
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq yes "$(has_branch feature/x)"
  assert_eq yes "$(on_origin feature/x)"
  "$LEFT" clean "$PROJECT" --remote --also feature/x >/dev/null
  assert_eq no "$(has_branch feature/x)"
  assert_eq no "$(on_origin feature/x)"
}

test_a_squash_merged_branch_inside_a_merged_prs_head_is_offered() {
  setup_left
  git_quiet -C "$PROJECT" worktree add -b agent/4 "$WT/r1-4.1" main
  commit_in "$WT/r1-4.1" squashed
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/r1-4.1")" "keep"
  git_quiet -C "$PROJECT" worktree add -b pr/r1/1 "$TEST_TMPDIR/prwt" agent/4
  commit_in "$TEST_TMPDIR/prwt" more
  git -C "$TEST_TMPDIR/prwt" rev-parse HEAD >"$TEST_TMPDIR/merged-heads"
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/r1-4.1")" "remove"
  assert_contains "$(row "branch agent/4")" "remove"
  "$LEFT" clean "$PROJECT" >/dev/null
  assert_eq no "$(is_dir "$WT/r1-4.1")"
  assert_eq no "$(has_branch agent/4)"
}

test_nothing_of_a_run_that_has_not_ended_is_offered() {
  setup_left
  # A run just started: its branches are still on the default branch's commit.
  git_quiet -C "$PROJECT" worktree add -b run/r2 "$WT/run-r2" main
  git_quiet -C "$PROJECT" worktree add -b agent/9 "$WT/r2-9.1" main
  git_quiet -C "$PROJECT" push origin run/r2
  state r2 '{"tickets": {"9": {"branch": "agent/9"}}}'
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/run-r2")" "run r2 has not ended"
  assert_contains "$(row "branch agent/9")" "run r2 has not ended"
  assert_contains "$(row "remote branch run/r2")" "keep"
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq yes "$(is_dir "$WT/run-r2")"
  assert_eq yes "$(is_dir "$WT/r2-9.1")"
  assert_eq yes "$(on_origin run/r2)"
}

# snapshot id json: origin's runs/<id>, holding a state file.
snapshot() {
  local c="$TEST_TMPDIR/snap-$1"
  git_quiet clone "$ORIGIN" "$c"
  mkdir -p "$c/.artisan-agent/runs/$1"
  printf '%s\n' "$2" >"$c/.artisan-agent/runs/$1/state.json"
  git_quiet -C "$c" add -f .artisan-agent
  git_quiet -C "$c" commit -m snapshot
  git_quiet -C "$c" push origin "HEAD:refs/heads/runs/$1"
}

test_only_an_ended_runs_snapshot_is_stale() {
  setup_left
  snapshot old '{"end_gate": {"status": "ended"}}'
  snapshot live '{"location": {"machine": "elsewhere"}}'
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "snapshot runs/old")" "remove"
  assert_contains "$(row "snapshot runs/live")" "keep"
  "$LEFT" clean "$PROJECT" >/dev/null
  assert_eq yes "$(on_origin runs/old)"
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq no "$(on_origin runs/old)"
  assert_eq yes "$(on_origin runs/live)"
}

test_what_the_artisan_did_not_see_is_not_deleted() {
  setup_left
  assert_status 1 "$LEFT" clean "$PROJECT" --remote
  land agent/1
  "$LEFT" report "$PROJECT" >/dev/null
  land agent/2
  git_quiet -C "$PROJECT" push origin agent/2
  "$LEFT" clean "$PROJECT" --remote >/dev/null
  assert_eq no "$(has_branch agent/1)"
  assert_eq yes "$(has_branch agent/2)"
  assert_eq yes "$(on_origin agent/2)"
}

test_a_clean_checkout_says_there_are_no_leftovers() {
  setup_left
  assert_contains "$("$LEFT" report "$PROJECT")" "no leftovers"
}

test_an_open_run_does_not_claim_another_detached_worktree() {
  setup_left
  git_quiet -C "$PROJECT" worktree add --detach "$WT/r1-verify-1.1" main
  state r2 '{}'
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/r1-verify-1.1")" "remove"
}

test_the_main_checkouts_branch_never_stands_in_for_the_default_branch() {
  setup_left
  git_quiet -C "$PROJECT" checkout -b feature/y
  commit_in "$PROJECT" unmerged
  git_quiet -C "$PROJECT" branch agent/5
  git_quiet -C "$PROJECT" remote set-url origin "$TEST_TMPDIR/gone.git"
  git -C "$PROJECT" symbolic-ref -d refs/remotes/origin/HEAD 2>/dev/null || true
  assert_status 1 "$LEFT" report "$PROJECT"
  git_quiet -C "$PROJECT" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  local out=
  out=$("$LEFT" report "$PROJECT" 2>/dev/null)
  assert_contains "$(row "branch agent/5")" "not on origin/main"
  assert_contains "$(row "branch feature/y")" "keep"
}

test_the_main_checkouts_own_branch_is_listed_as_kept() {
  setup_left
  git_quiet -C "$PROJECT" checkout -b agent/6
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "branch agent/6")" "checked out in the main checkout"
}

test_a_worktree_whose_folder_is_gone_is_listed_before_its_record_goes() {
  setup_left
  git_quiet -C "$PROJECT" worktree add -b agent/7 "$WT/r1-7.1" main
  git_quiet -C "$PROJECT" worktree add --detach "$WT/lone" main
  commit_in "$WT/lone" only-here
  rm -rf "$WT/r1-7.1" "$WT/lone"
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/r1-7.1")" "its folder is gone"
  assert_contains "$(row "worktree $WT/lone")" "keep"
  "$LEFT" clean "$PROJECT" >/dev/null
  assert_eq no "$(has_branch agent/7)"
  assert_contains "$(git -C "$PROJECT" worktree list)" "$WT/lone"
}

test_a_worktrees_ignored_files_are_named_before_they_go() {
  setup_left
  git_quiet -C "$PROJECT" worktree add -b agent/8 "$WT/r1-8.1" main
  mkdir -p "$WT/r1-8.1/.artisan-agent/runs"
  echo secret >"$WT/r1-8.1/.artisan-agent/runs/env"
  local out=
  out=$("$LEFT" report "$PROJECT")
  assert_contains "$(row "worktree $WT/r1-8.1")" "ignored files go with it"
}
