# tidy.sh (#427): once a run's PRs have merged on the origin, the main checkout
# is fast-forwarded (only when clean and only behind) and the run's worktrees
# and merged branches are removed; dirty work and unmerged branches are kept
# and named. Fake `gh`; the origin is a local bare repo.

. "$TESTS_DIR/helpers/run-state.sh"

TIDY="$PLUGIN_ROOT/scripts/tidy.sh"

# A project cloned from a bare origin, a run r1 with an integration worktree
# (run/r1, one commit) and one PR worktree (pr/r1/1) on the same commit.
# Nothing is merged yet.
setup_tidy() {
  ORIGIN="$TEST_TMPDIR/origin.git"
  git_quiet init --bare -b main "$ORIGIN"
  PROJECT="$TEST_TMPDIR/project"
  git_quiet clone "$ORIGIN" "$PROJECT"
  printf '.artisan-agent/runs/\n' >"$PROJECT/.gitignore"
  mkdir -p "$PROJECT/.artisan-agent"
  printf 'max_agents: 5\n' >"$PROJECT/.artisan-agent/config.yml"
  echo base >"$PROJECT/f.txt"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m init
  git_quiet -C "$PROJECT" push -u origin main
  RUN_DIR="$PROJECT/.artisan-agent/runs/r1"
  IWT="$TEST_TMPDIR/project-wt/run-r1"
  PWT="$TEST_TMPDIR/project-wt/pr-r1-1"
  git_quiet -C "$PROJECT" worktree add -b run/r1 "$IWT" main
  echo work >"$IWT/w.txt"
  git_quiet -C "$IWT" add -A
  git_quiet -C "$IWT" commit -m work
  git_quiet -C "$PROJECT" worktree add -b pr/r1/1 "$PWT" run/r1
  write_plan "$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.integration.worktree = $wt
    | .end_gate.prs = [{number: 5, url: "https://github.com/owner/repo/pull/5", branch: "pr/r1/1"}]' --arg wt "$IWT"
  mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/prs"
  cat >"$TEST_TMPDIR/bin/gh" <<STUB
#!/usr/bin/env bash
case "\$1 \$2" in
  "pr view") cat "$TEST_TMPDIR/prs/\${3##*/}" 2>/dev/null || echo "OPEN -" ;;
  "pr list") b=; while [ \$# -gt 0 ]; do [ "\$1" = --head ] && b=\$2; shift; done
             cat "$TEST_TMPDIR/prs/head-\$(echo "\$b" | tr / _)" 2>/dev/null || true ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$TEST_TMPDIR/bin/gh"
  PATH="$TEST_TMPDIR/bin:$PATH"
  export PATH
}

# merge_on_origin: the run's PR lands on origin/main (the local main stays behind).
merge_on_origin() {
  git_quiet -C "$PROJECT" push origin run/r1:main
  echo "MERGED $(git -C "$PROJECT" rev-parse pr/r1/1)" >"$TEST_TMPDIR/prs/5"
}

branch_exists() { git -C "$PROJECT" rev-parse -q --verify "refs/heads/$1" >/dev/null; }

test_merged_run_fast_forwards_main_and_removes_worktrees_and_branches() {
  setup_tidy
  merge_on_origin
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "$(git -C "$PROJECT" rev-parse origin/main)" "$(git -C "$PROJECT" rev-parse main)"
  assert_eq "no" "$([ -d "$IWT" ] && echo yes || echo no)"
  assert_eq "no" "$([ -d "$PWT" ] && echo yes || echo no)"
  assert_eq "no" "$(branch_exists run/r1 && echo yes || echo no)"
  assert_eq "no" "$(branch_exists pr/r1/1 && echo yes || echo no)"
  assert_contains "$out" "fast-forwarded"
}

test_run_whose_prs_are_not_merged_removes_and_moves_nothing() {
  setup_tidy
  local before=
  before=$(git -C "$PROJECT" rev-parse main)
  git_quiet -C "$PROJECT" push origin run/r1:other   # origin has the work, but not on main
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "$before" "$(git -C "$PROJECT" rev-parse main)"
  assert_eq "yes" "$([ -d "$IWT" ] && echo yes || echo no)"
  assert_eq "yes" "$([ -d "$PWT" ] && echo yes || echo no)"
  assert_contains "$out" "not merged"
}

test_main_with_local_commits_is_left_alone_with_one_line_saying_why() {
  setup_tidy
  merge_on_origin
  echo mine >"$PROJECT/mine.txt"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m local
  local before= out=
  before=$(git -C "$PROJECT" rev-parse main)
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "$before" "$(git -C "$PROJECT" rev-parse main)"
  assert_contains "$out" "left alone: main has local commits"
}

test_main_with_uncommitted_tracked_changes_is_left_alone_with_one_line_saying_why() {
  setup_tidy
  merge_on_origin
  echo edited >"$PROJECT/f.txt"
  local before= out=
  before=$(git -C "$PROJECT" rev-parse main)
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "$before" "$(git -C "$PROJECT" rev-parse main)"
  assert_eq "edited" "$(cat "$PROJECT/f.txt")"
  assert_contains "$out" "left alone: main has uncommitted changes"
}

test_a_worktree_with_uncommitted_work_is_kept_and_named_while_the_rest_goes() {
  setup_tidy
  merge_on_origin
  echo wip >"$PWT/wip.txt"
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "yes" "$([ -d "$PWT" ] && echo yes || echo no)"
  assert_eq "yes" "$(branch_exists pr/r1/1 && echo yes || echo no)"
  assert_eq "no" "$([ -d "$IWT" ] && echo yes || echo no)"
  assert_contains "$out" "kept $PWT: uncommitted work"
}

test_a_branch_not_on_the_origins_default_branch_is_kept_and_named() {
  setup_tidy
  merge_on_origin
  echo more >"$PWT/more.txt"
  git_quiet -C "$PWT" add -A
  git_quiet -C "$PWT" commit -m "after the merge"
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "yes" "$([ -d "$PWT" ] && echo yes || echo no)"
  assert_eq "yes" "$(branch_exists pr/r1/1 && echo yes || echo no)"
  assert_contains "$out" "kept $PWT: pr/r1/1 is not on origin/main"
}

test_the_retro_worktree_goes_once_its_pr_merged_and_stays_while_it_is_open() {
  setup_tidy
  merge_on_origin
  RWT="$TEST_TMPDIR/project-wt/retro-r1"
  git_quiet -C "$PROJECT" worktree add -b retro/r1 "$RWT" main
  echo lesson >"$RWT/l.txt"
  git_quiet -C "$RWT" add -A
  git_quiet -C "$RWT" commit -m lesson
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "yes" "$([ -d "$RWT" ] && echo yes || echo no)"
  assert_contains "$out" "kept $RWT"
  # The retro PR squash-merges: its commit is not an ancestor of main, but gh says merged at that tip.
  echo "MERGED $(git -C "$PROJECT" rev-parse retro/r1)" >"$TEST_TMPDIR/prs/head-retro_r1"
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "no" "$([ -d "$RWT" ] && echo yes || echo no)"
  assert_eq "no" "$(branch_exists retro/r1 && echo yes || echo no)"
}

test_a_run_merged_as_one_pr_outside_the_gate_is_tidied_too() {
  setup_tidy
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.end_gate.prs = [] | .end_gate.merged_outside = {url: null, tip: "x", into: "origin/main"}'
  git_quiet -C "$PROJECT" push origin run/r1:main
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "no" "$([ -d "$IWT" ] && echo yes || echo no)"
}

test_a_squash_merged_run_still_loses_its_integration_worktree_and_branch() {
  setup_tidy
  # The PR squash-merges: main gets a new commit, so no run branch is an ancestor of it.
  local wt="$TEST_TMPDIR/squash"
  git_quiet clone "$ORIGIN" "$wt"
  echo work >"$wt/w.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "squash of the run"
  git_quiet -C "$wt" push origin main
  echo "MERGED $(git -C "$PROJECT" rev-parse pr/r1/1)" >"$TEST_TMPDIR/prs/5"
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "no" "$([ -d "$IWT" ] && echo yes || echo no)"
  assert_eq "no" "$([ -d "$PWT" ] && echo yes || echo no)"
  assert_eq "no" "$(branch_exists run/r1 && echo yes || echo no)"
  assert_eq "$(git -C "$PROJECT" rev-parse origin/main)" "$(git -C "$PROJECT" rev-parse main)"
}

# ----------------------------------------------- the run's own files (#649)

# end_run: the run has ended, with its remote branches approved for deletion.
end_run() {
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.end_gate.status = "ended" | .end_gate.remote_cleanup = {approved: true}'
}

# worker <t>: ticket t's worktree and agent/<t> with one commit, merged into run/r1.
worker() {
  WWT="$TEST_TMPDIR/project-wt/r1-$1.1"
  git_quiet -C "$PROJECT" worktree add -b "agent/$1" "$WWT" run/r1
  echo "t$1" >"$WWT/t$1.txt"
  git_quiet -C "$WWT" add -A
  git_quiet -C "$WWT" commit -m "t$1"
  git_quiet -C "$IWT" merge --no-ff -m "Merge #$1" "agent/$1"
  git_quiet -C "$PWT" reset --hard run/r1
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets[$t] = ((.tickets[$t] // {}) + {branch: ("agent/" + $t), merge_commit: $m})' \
    --arg t "$1" --arg m "$(git -C "$IWT" rev-parse HEAD)"
}

exists() { [ -e "$1" ] && echo yes || echo no; }
has_branch() { branch_exists "$1" && echo yes || echo no; }
on_origin() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$1" >/dev/null && echo yes || echo no; }

test_an_ended_run_with_open_prs_loses_its_worker_and_verifier_worktrees() {
  setup_tidy
  worker 12
  local vwt="$TEST_TMPDIR/project-wt/r1-verify-12.1"
  git_quiet -C "$PROJECT" worktree add --detach "$vwt" agent/12
  end_run
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "no" "$(exists "$WWT")"
  assert_eq "no" "$(exists "$vwt")"
  assert_eq "yes" "$(has_branch agent/12)" "not on main yet"
  assert_contains "$out" "kept agent/12: agent/12 is not on origin/main"
  assert_eq "yes" "$(exists "$IWT")"
  # After the merge, nothing the run made is left.
  merge_on_origin
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "no" "$(has_branch agent/12)"
  assert_eq "no" "$(has_branch run/r1)"
  assert_eq "no" "$(exists "$IWT")"
}

test_uncommitted_and_unmerged_worker_work_is_kept_and_named() {
  setup_tidy
  worker 12
  local dirty=$WWT
  echo wip >"$dirty/wip.txt"
  worker 13
  echo late >"$WWT/late.txt"
  git_quiet -C "$WWT" add -A
  git_quiet -C "$WWT" commit -m "never merged"
  local vwt="$TEST_TMPDIR/project-wt/r1-verify-13.1"
  git_quiet -C "$PROJECT" worktree add --detach "$vwt" run/r1
  git_quiet -C "$vwt" commit --allow-empty -m "only on a detached HEAD"
  end_run
  merge_on_origin
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "yes" "$(exists "$dirty")"
  assert_eq "yes" "$(has_branch agent/12)"
  assert_contains "$out" "kept $dirty: uncommitted work"
  assert_eq "yes" "$(has_branch agent/13)"
  assert_contains "$out" "agent/13 is not on origin/main"
  assert_eq "yes" "$(exists "$vwt")"
  assert_contains "$out" "kept $vwt: commits on a detached HEAD"
}

test_a_worker_branch_in_a_cherry_picked_merged_pr_goes() {
  setup_tidy
  worker 12
  end_run
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.end_gate.prs[0].tickets = ["12"]'
  local wt="$TEST_TMPDIR/squash"
  git_quiet clone "$ORIGIN" "$wt"
  echo t12 >"$wt/t12.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "squash, one change dropped in review"
  git_quiet -C "$wt" push origin main
  echo "MERGED $(git -C "$wt" rev-parse HEAD) main" >"$TEST_TMPDIR/prs/5"
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(has_branch agent/12)" "w.txt is not on main"
  assert_eq "yes" "$(has_branch run/r1)"
  echo work >"$wt/w.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m "the rest"
  git_quiet -C "$wt" push origin main
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "no" "$(has_branch agent/12)"
  assert_eq "no" "$(has_branch run/r1)"
}

test_approved_remote_branches_are_deleted_once_merged_and_unmerged_ones_kept() {
  setup_tidy
  git_quiet -C "$PROJECT" push origin run/r1 pr/r1/1 run/r1:runs/r1 run/r1:feature/x
  git_quiet -C "$PROJECT" worktree add -b scratch "$TEST_TMPDIR/scratch" run/r1
  git_quiet -C "$TEST_TMPDIR/scratch" commit --allow-empty -m "not merged"
  git_quiet -C "$PROJECT" push origin scratch:retro/r1
  end_run
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(on_origin run/r1)" "the PR is still open"
  merge_on_origin
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "no" "$(on_origin run/r1)"
  assert_eq "no" "$(on_origin pr/r1/1)"
  assert_eq "no" "$(on_origin runs/r1)"
  assert_eq "yes" "$(on_origin feature/x)"
  assert_eq "yes" "$(on_origin retro/r1)"
  assert_contains "$out" "kept origin retro/r1: not on origin/main"
}

test_remote_branches_stay_without_the_approval() {
  setup_tidy
  git_quiet -C "$PROJECT" push origin run/r1
  end_run
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.end_gate.remote_cleanup = {approved: false}'
  merge_on_origin
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(on_origin run/r1)"
}

test_a_pr_merged_into_its_stack_base_and_not_main_removes_nothing() {
  setup_tidy
  end_run
  echo "MERGED $(git -C "$PROJECT" rev-parse pr/r1/1) pr/r1/0" >"$TEST_TMPDIR/prs/5"
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_eq "yes" "$(has_branch run/r1)"
  assert_contains "$out" "merged into pr/r1/0, not main"
}

test_pending_tidies_the_ended_runs_that_still_have_branches() {
  setup_tidy
  end_run
  merge_on_origin
  local out=
  out=$(cd "$PROJECT" && "$TIDY" --pending 2>&1)
  assert_eq "no" "$(has_branch run/r1)"
  assert_contains "$out" "removed"
  assert_eq "" "$(cd "$PROJECT" && "$TIDY" --pending 2>&1)"
}

test_commits_added_after_a_ticket_merged_are_kept_even_when_they_cancel_out() {
  setup_tidy
  worker 12
  echo try >"$WWT/try.txt"
  git_quiet -C "$WWT" add -A
  git_quiet -C "$WWT" commit -m "experiment"
  git_quiet -C "$WWT" revert --no-edit HEAD
  git_quiet -C "$PROJECT" worktree remove "$WWT"
  end_run
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.end_gate.prs[0].tickets = ["12"]'
  # A squash merge: main holds the run's work in one commit of its own.
  local wt="$TEST_TMPDIR/squash"
  git_quiet clone "$ORIGIN" "$wt"
  echo work >"$wt/w.txt"
  echo t12 >"$wt/t12.txt"
  git_quiet -C "$wt" add -A
  git_quiet -C "$wt" commit -m squash
  git_quiet -C "$wt" push origin main
  echo "MERGED $(git -C "$PROJECT" rev-parse pr/r1/1) main" >"$TEST_TMPDIR/prs/5"
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(has_branch agent/12)"
}

test_the_default_branch_is_origins_not_the_one_checked_out() {
  setup_tidy
  worker 12
  git_quiet -C "$PROJECT" worktree remove "$WWT"
  git_quiet -C "$PROJECT" checkout -b feature/x run/r1
  git_quiet -C "$PROJECT" push origin feature/x
  end_run
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(has_branch agent/12)" "it is on feature/x, not on main"
}

test_untracked_files_keep_a_worktree_whatever_git_is_told_to_show() {
  setup_tidy
  worker 12
  echo wip >"$WWT/wip.txt"
  git_quiet -C "$PROJECT" config status.showUntrackedFiles no
  end_run
  merge_on_origin
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "yes" "$(exists "$WWT/wip.txt")"
}

test_a_worker_branch_held_by_another_dirty_worktree_is_named() {
  setup_tidy
  worker 12
  git_quiet -C "$PROJECT" worktree remove "$WWT"
  local other="$TEST_TMPDIR/elsewhere"
  git_quiet -C "$PROJECT" worktree add "$other" agent/12
  echo wip >"$other/wip.txt"
  end_run
  local out=
  out=$("$TIDY" "$RUN_DIR" 2>&1)
  assert_contains "$out" "kept agent/12: checked out in $other"
}

test_pending_returns_to_a_run_with_only_a_worker_branch_left() {
  setup_tidy
  worker 12
  echo wip >"$WWT/wip.txt"
  end_run
  merge_on_origin
  "$TIDY" "$RUN_DIR" >/dev/null 2>&1
  assert_eq "no" "$(has_branch run/r1)"
  rm "$WWT/wip.txt"
  "$TIDY" --pending "$PROJECT" >/dev/null 2>&1
  assert_eq "no" "$(has_branch agent/12)"
}
