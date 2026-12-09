#!/usr/bin/env bash
# The tidy sweep (#427, #649): remove what a run made, once it is safe to.
#
# Usage: tidy.sh <run-dir>
#        tidy.sh --pending [dir]
#
# --pending tidies every ended run in dir's repo (default: the current
# directory) that recorded the end gate's remote-branch answer
# (end_gate.remote_cleanup) and still has a branch of its own, here or (when
# approved) on origin. The next wake and the next run's start check use it.
#
# A branch is merged when its tip is on origin/<default>, or inside the head of
# a PR the run cut that merged into <default> (a squash or rebase merge), or gh
# reports a PR merged into <default> whose head is that tip. The integration
# branch, or the branch of a ticket in a merged PR (cut by cherry-pick), counts
# too when merging it into <default> would change nothing (git 2.38 or later);
# a ticket's branch only while it holds nothing added since the run merged it.
# <default> is ARTISAN_MAIN_BRANCH, else origin's default branch.
#
# Once the run has ended (end_gate.status), with its PRs still open or not:
#   - the worker, verifier and hands-on worktrees (<run-id>-<ticket>.<n>,
#     <run-id>-verify-<ticket>.<n>, <run-id>-<ticket>.human) are removed;
#   - merged worker branches (tickets.<t>.branch) are deleted.
# Once every PR the run cut (the end gate's prs, or the one PR that merged the
# whole branch, end_gate.merged_outside) is merged into <default>:
#   1. The main checkout's default branch is fast-forwarded to origin/<default>
#      (git merge --ff-only, never a merge), only when it is the checked-out
#      branch, has no uncommitted change to a tracked file and has no commit
#      the origin lacks. Otherwise it is left alone with one "left alone:" line.
#   2. The integration branch (run/<id>), the PR branches (pr/<id>/<n>) and the
#      retro branch (retro/<id>) go, with their worktrees, when merged.
#   3. With end_gate.remote_cleanup.approved, the run's branches on origin
#      (run/<id>, pr/<id>/*, retro/<id>, ci/<id>-*, those in `pushed`) are
#      deleted when merged, and the runs/<id> snapshot unless another machine
#      holds a run there that has not ended.
# A worktree with uncommitted or untracked work, a detached HEAD holding
# commits no branch has, or a branch that is not merged, is kept, and a
# "kept <what>: <why>" line names it. Running it again changes nothing. It is
# called by end-gate.sh finish; the retro's PR is judged the same way, so
# running it after that merges removes the retro worktree and branches.
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq and gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
state_require_jq

usage() { state_usage "$0"; }
die() { state_die 1 "tidy.sh: $*"; }

# ---------------------------------------------------------------- pending

pending() { # dir
  local common= main= f= d= id= spaces= s=
  common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || die "not inside a git repository: $1"
  main=$(dirname "$common")
  for f in "$main"/.artisan-agent/runs/*/state.json; do
    [ -f "$f" ] || continue
    jq -e '(.end_gate.status // "") == "ended" and .end_gate.remote_cleanup != null' "$f" >/dev/null 2>&1 || continue
    d=$(dirname "$f"); id=$(basename "$d")
    spaces="refs/heads"
    ! jq -e '.end_gate.remote_cleanup.approved == true' "$f" >/dev/null 2>&1 || spaces="refs/heads refs/remotes/origin"
    # shellcheck disable=SC2046
    [ -n "$(git -C "$main" for-each-ref $(for s in $spaces; do printf '%s/run/%s %s/pr/%s/ %s/retro/%s ' "$s" "$id" "$s" "$id" "$s" "$id"; done) \
      $([ "$spaces" = refs/heads ] || echo "refs/remotes/origin/runs/$id refs/remotes/origin/ci/$id-*") \
      $(jq -r '(.tickets // {})[] | .branch // empty | "refs/heads/" + .' "$f"))" ] || continue
    "$SCRIPT_DIR/tidy.sh" "$d" || echo "tidy: could not tidy run $id" >&2
  done
}

if [ "${1:-}" = --pending ]; then
  [ $# -le 2 ] || usage
  pending "${2:-.}"
  exit 0
fi

[ $# -eq 1 ] || usage
open_run "$1"

repo=$(get -r .repo)
base=${ARTISAN_MAIN_BRANCH:-}
# Origin's default branch, whatever the main checkout is on.
[ -n "$base" ] || base=$(git -C "$MAIN" ls-remote --symref origin HEAD 2>/dev/null \
  | awk '$1 == "ref:" {sub("refs/heads/", "", $2); print $2; exit}' || true)
[ -n "$base" ] || base=$(git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || echo main)
ended=$(get -r 'if .end_gate.status? == "ended" then 1 else "" end')

# The run's PRs, merged into the default branch on the origin?
urls=$(get -r '(.end_gate.prs // [])[] | .url // empty')
outside=$(get -r '.end_gate.merged_outside // empty | .tip // empty')
all_merged=1
if [ -z "$urls" ] && [ -z "$(get -r '.end_gate.merged_outside // empty')" ]; then
  all_merged=
  if [ -z "$ended" ]; then
    echo "tidy: run $RUN_ID has no PR yet; nothing removed, nothing fast-forwarded"
    exit 0
  fi
fi
merged_heads=$outside
carried=' '   # the tickets in a merged PR
left=nothing\ removed,\ nothing\ fast-forwarded
[ -z "$ended" ] || left="only the worker and verifier files are tidied"
for u in $urls; do
  read -r st oid into <<EOF2 || true
$(gh pr view "$u" --json state,headRefOid,baseRefName -q '"\(.state) \(.headRefOid) \(.baseRefName // "")"' 2>/dev/null || echo "UNKNOWN -")
EOF2
  if [ "$st" != MERGED ]; then
    echo "tidy: $u is not merged ($st); $left"
    all_merged=
  elif [ -n "$into" ] && [ "$into" != "$base" ]; then
    # A stacked PR merged into its base: its work is not on the default branch.
    echo "tidy: $u merged into $into, not $base; $left"
    all_merged=
  else
    merged_heads="$merged_heads $oid"
    carried="$carried$(get -r --arg u "$u" '[(.end_gate.prs // [])[] | select(.url == $u) | (.tickets // [])[] | tostring] | join(" ")') "
  fi
done
[ -n "$all_merged" ] || [ -n "$ended" ] || exit 0

ref=$base
if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
  git -C "$MAIN" fetch -q origin "$base" >&2 || die "could not fetch origin $base"
  ref="origin/$base"
fi

# 1. the main checkout
fast_forward() {
cur=$(git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || echo "")
if [ "$ref" = "$base" ]; then :
elif [ "$cur" != "$base" ]; then
  echo "tidy: left alone: the main checkout is on ${cur:-a detached HEAD}, not $base"
elif [ -n "$(git -C "$MAIN" status --porcelain --untracked-files=no)" ]; then
  echo "tidy: left alone: main has uncommitted changes to tracked files"
elif git -C "$MAIN" merge-base --is-ancestor "$ref" HEAD 2>/dev/null; then
  if [ "$(git -C "$MAIN" rev-parse HEAD)" = "$(git -C "$MAIN" rev-parse "$ref")" ]; then
    echo "tidy: $base is already at $ref"
  else
    echo "tidy: left alone: main has local commits $ref lacks ($(git -C "$MAIN" rev-list --count "$ref..HEAD"))"
  fi
elif ! git -C "$MAIN" merge-base --is-ancestor HEAD "$ref" 2>/dev/null; then
  echo "tidy: left alone: main has local commits $ref lacks ($(git -C "$MAIN" rev-list --count "$ref..HEAD")) and has diverged"
elif git -C "$MAIN" merge --ff-only -q "$ref" >/dev/null 2>&1; then
  echo "tidy: fast-forwarded $base to $(git -C "$MAIN" rev-parse --short HEAD)"
else
  echo "tidy: left alone: main could not fast-forward to $ref"
fi

}
[ -z "$all_merged" ] || fast_forward

# 2. the run's worktrees and branches
# A PR cut by cherry-pick leaves no commit of the branch on the default branch.
# Then the integration branch, or the branch of a ticket in a merged PR, counts
# as merged only when merging it into the default branch would change nothing.
nothing_left_to_merge() { # tip branch
  local t= tree=
  if [ "$2" = "$(integration_branch)" ]; then
    [ -n "${carried// /}" ] || return 1
  else
    t=$(get -r --arg b "$2" '[.tickets // {} | to_entries[] | select(.value.branch == $b) | .key] | first // empty')
    [ -n "$t" ] || return 1
    case "$carried" in *" $t "*) ;; *) return 1 ;; esac
    # Commits added since the run merged the branch never shipped, even ones
    # that cancel each other out.
    git -C "$MAIN" merge-base --is-ancestor "$1" \
      "$(get -r --arg t "$t" '.tickets[$t].merge_commit // empty')" 2>/dev/null || return 1
  fi
  tree=$(git -C "$MAIN" merge-tree --write-tree "$ref" "$1" 2>/dev/null) || return 1
  [ "$tree" = "$(git -C "$MAIN" rev-parse "$ref^{tree}")" ]
}

merged_tip() { # tip branch: merged, as the header says
  local heads= h=
  git -C "$MAIN" merge-base --is-ancestor "$1" "$ref" 2>/dev/null && return 0
  for h in $merged_heads; do
    git -C "$MAIN" merge-base --is-ancestor "$1" "$h" 2>/dev/null && return 0
  done
  nothing_left_to_merge "$1" "$2" && return 0
  heads=$(gh pr list -R "$repo" --head "$2" --state all --json state,headRefOid,baseRefName \
    -q '.[] | "\(.state) \(.headRefOid) \(.baseRefName)"' 2>/dev/null || true)
  printf '%s\n' "$heads" | grep -qxE "MERGED $1( $base)?"
}

worktrees() { # branch<TAB>path, branch "-" when detached
  git -C "$MAIN" worktree list --porcelain | awk '
    /^worktree /{p=substr($0,10)}
    /^branch /{sub("refs/heads/","",$2); print $2 "\t" p}
    /^detached/{print "-\t" p}'
}

dirty() { [ -n "$(git -C "$1" status --porcelain --untracked-files=all 2>/dev/null)" ]; }

# The worker, verifier and hands-on worktrees of an ended run.
sweep_worktrees() {
  local b= wt= name=
  git -C "$MAIN" worktree prune
  while IFS=$'\t' read -r b wt; do
    name=${wt##*/}
    [ "${wt%/*}" -ef "$WT_ROOT" ] || continue
    case "$name" in "$RUN_ID"-*) ;; *) continue ;; esac
    printf '%s\n' "${name#"$RUN_ID"-}" | grep -qE '^(verify-)?[^-]+\.([0-9]+|human)$' || continue
    if dirty "$wt"; then echo "tidy: kept $wt: uncommitted work"; continue; fi
    if [ "$b" = - ] && [ -z "$(git -C "$MAIN" for-each-ref --count=1 --contains "$(git -C "$wt" rev-parse HEAD)" refs/heads refs/remotes)" ]; then
      echo "tidy: kept $wt: commits on a detached HEAD that no branch holds"; continue
    fi
    if git -C "$MAIN" worktree remove "$wt" >/dev/null 2>&1; then echo "tidy: removed $wt"
    else echo "tidy: kept $wt: git could not remove the worktree"; fi
  done <<<"$(worktrees)"
}

# remove_branch branch: it and its worktree go when merged and clean.
remove_branch() {
  local b=$1 wt= where= tip=
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$b^{commit}") || return 0
  wt=$(worktrees | awk -F'\t' -v b="$b" '$1 == b {print $2; exit}')
  [ -z "$wt" ] || [ "$wt" != "$MAIN" ] || return 0
  where=${wt:-$b}
  if [ -n "$wt" ] && dirty "$wt"; then echo "tidy: kept $where: uncommitted work"; return 0; fi
  if ! merged_tip "$tip" "$b"; then echo "tidy: kept $where: $b is not on $ref"; return 0; fi
  if [ -n "$wt" ] && ! git -C "$MAIN" worktree remove "$wt" >/dev/null 2>&1; then
    echo "tidy: kept $where: git could not remove the worktree"; return 0
  fi
  git -C "$MAIN" branch -D "$b" >/dev/null 2>&1 || { echo "tidy: kept $b: could not delete the branch"; return 0; }
  echo "tidy: removed ${wt:+$wt and }branch $b"
}

if [ -n "$ended" ]; then
  sweep_worktrees
  for b in $(get -r '[(.tickets // {})[] | .branch // empty] | unique[]'); do
    # A worktree left on it is dirty or another run's.
    wt=$(worktrees | awk -F'\t' -v b="$b" '$1 == b {print $2; exit}')
    if [ -n "$wt" ]; then
      echo "tidy: kept $b: checked out in $wt"
      continue
    fi
    remove_branch "$b"
  done
fi

[ -n "$all_merged" ] || exit 0
for b in $(git -C "$MAIN" for-each-ref --format='%(refname:short)' "refs/heads/run/$RUN_ID" "refs/heads/pr/$RUN_ID/" "refs/heads/retro/$RUN_ID"); do
  remove_branch "$b"
done

# 3. the run's branches on origin, as approved at the end gate
[ "$(get -r '.end_gate.remote_cleanup.approved // false')" = true ] || exit 0
[ "$ref" != "$base" ] || exit 0
# shellcheck disable=SC2046
rows=$(git -C "$MAIN" ls-remote origin $(run_remote_refs) 2>/dev/null) \
  || { echo "tidy: kept the branches on origin: it could not be read"; exit 0; }
while read -r sha full; do
  [ -n "$sha" ] || continue
  b=${full#refs/heads/}
  git -C "$MAIN" fetch -q origin "$full" >/dev/null 2>&1 || { echo "tidy: kept origin $b: could not fetch it"; continue; }
  if [ "$b" = "runs/$RUN_ID" ]; then
    # A snapshot is never merged: it goes with the ended run.
    holder=$(git -C "$MAIN" show "$sha:.artisan-agent/runs/$RUN_ID/state.json" 2>/dev/null \
      | jq -r --arg me "$(state_machine_id)" 'if .end_gate.status? == "ended" or .location.machine? == $me then empty else .location.machine // empty end' 2>/dev/null || true)
    [ -z "$ended" ] && { echo "tidy: kept origin $b: the run has not ended"; continue; }
    [ -z "$holder" ] || { echo "tidy: kept origin $b: held by $holder"; continue; }
  elif ! merged_tip "$sha" "$b"; then
    echo "tidy: kept origin $b: not on $ref"; continue
  fi
  if git -C "$MAIN" push -q --force-with-lease="$full:$sha" origin ":$full" >/dev/null 2>&1; then
    echo "tidy: deleted origin $b"
  else
    echo "tidy: kept origin $b: the delete was refused"
  fi
done <<<"$rows"
# Tracking refs of branches already gone from origin, so --pending stops here.
for r in $(git -C "$MAIN" for-each-ref --format='%(refname)' "refs/remotes/origin/run/$RUN_ID" \
    "refs/remotes/origin/runs/$RUN_ID" "refs/remotes/origin/retro/$RUN_ID" "refs/remotes/origin/pr/$RUN_ID/" \
    "refs/remotes/origin/ci/$RUN_ID-*"); do
  grep -q "refs/heads/${r#refs/remotes/origin/}\$" <<<"$rows" || git -C "$MAIN" update-ref -d "$r"
done
exit 0
