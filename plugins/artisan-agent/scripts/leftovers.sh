#!/usr/bin/env bash
# Leftovers from earlier runs (#652): what a new run finds before it starts, in
# this checkout and on origin, and the cleanup the Artisan said yes to.
#
# Usage:
#   leftovers.sh report [dir]
#       one table: each leftover worktree, branch, remote branch and runs/<id>
#       snapshot, what is recommended for it and why. Deletes nothing; saves
#       what it showed to .artisan-agent/runs/leftovers.tsv.
#   leftovers.sh clean [dir] [--remote] [--also NAME]...
#       delete what the last report recommended removing, judged again now.
#       --remote   also delete on origin: only after the Artisan's yes.
#       --also     also delete one suggestion, by branch name or worktree path.
#
# "remove": made by the pipeline (agent/, run/, pr/, retro/, a run's ci/ and
# runs/ branches, and worktrees on them) and safe. "suggestion": safe, but not
# the pipeline's, so it goes only when named. "keep": everything else.
# Safe means: a worktree with no uncommitted or untracked work; a branch whose
# tip is on origin/<default>, or inside the head of a PR merged into <default>
# (a squash merge); a snapshot of a run that has ended. Nothing of a run that
# has not ended is safe. <default> is ARTISAN_MAIN_BRANCH, else origin's.
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq and gh. Exit status: 0
# done, 1 error, 2 usage.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
state_require_jq

die() { state_die 1 "leftovers.sh: $*"; }

cmd=${1:-}
case "$cmd" in report | clean) shift ;; *) state_usage "$0" ;; esac
dir=. remote_yes=0 also=$'\n'
while [ $# -gt 0 ]; do
  case "$1" in
    --remote) [ "$cmd" = clean ] || state_usage "$0"; remote_yes=1; shift ;;
    --also) [ "$cmd" = clean ] && [ -n "${2:-}" ] || state_usage "$0"; also="$also$2"$'\n'; shift 2 ;;
    -*) state_usage "$0" ;;
    *) dir=$1; shift ;;
  esac
done

common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
  || die "not inside a git repository: $dir"
MAIN=$(dirname "$common")
RUNS="$MAIN/.artisan-agent/runs"
SHOWN="$RUNS/leftovers.tsv"
export GIT_TERMINAL_PROMPT=0
[ "$cmd" = report ] || [ -f "$SHOWN" ] || die "no report to clean up from: run leftovers.sh report first"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------- what is merged

base=${ARTISAN_MAIN_BRANCH:-}
remote_rows= # "<sha> <branch>" lines of origin
has_origin=0
! git -C "$MAIN" remote get-url origin >/dev/null 2>&1 || has_origin=1
if [ "$has_origin" = 1 ]; then
  if heads=$(git -C "$MAIN" ls-remote --symref origin HEAD 'refs/heads/*' 2>/dev/null) \
    && git -C "$MAIN" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' >/dev/null 2>&1; then
    [ -n "$base" ] || base=$(awk '$1 == "ref:" && $3 == "HEAD" { sub("refs/heads/", "", $2); print $2 }' <<<"$heads")
    remote_rows=$(awk '$1 != "ref:" && $2 ~ /^refs\/heads\// { sub("refs/heads/", "", $2); print $1, $2 }' <<<"$heads")
  else
    echo "leftovers.sh: remote not checked: origin could not be read" >&2
  fi
fi
# Never the main checkout's branch: a guess would call unmerged work merged.
if [ -z "$base" ] && [ "$has_origin" = 1 ]; then
  base=$(git -C "$MAIN" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null || true)
  base=${base#refs/remotes/origin/}
elif [ -z "$base" ]; then
  for b in main master; do
    ! git -C "$MAIN" rev-parse -q --verify "refs/heads/$b" >/dev/null || { base=$b; break; }
  done
fi
[ -n "$base" ] || die "cannot tell the default branch; nothing reported"
ref=$base
! git -C "$MAIN" rev-parse -q --verify "refs/remotes/origin/$base" >/dev/null || ref="origin/$base"

# The heads of PRs merged into the default branch, those this clone has.
merged_heads=$( (cd "$MAIN" && gh pr list --state merged --base "$base" --limit 1000 \
  --json headRefOid -q '.[].headRefOid') 2>/dev/null) \
  || { echo "leftovers.sh: merged PRs not checked: gh could not list them" >&2; merged_heads=; }
printf '%s\n' "$merged_heads" | git -C "$MAIN" cat-file --batch-check 2>/dev/null \
  | awk '$2 == "commit" { print "^" $1 }' >"$tmp/heads" || true

merged() { # tip: on the default branch, or inside a merged PR's head
  git -C "$MAIN" merge-base --is-ancestor "$1" "$ref" 2>/dev/null && return 0
  local left=
  [ -s "$tmp/heads" ] || return 1
  left=$({ printf '%s\n' "$1"; cat "$tmp/heads"; } | git -C "$MAIN" rev-list --stdin -n 1 2>/dev/null) || return 1
  [ -z "$left" ]
}

# ---------------------------------------------------------------- which runs are open

ended_state() { jq -e '(.end_gate.status // "") == "ended"' >/dev/null 2>&1; }

# A run has ended when its folder here or its snapshot on origin says so.
ended=' ' known=' '
for f in "$RUNS"/*/state.json; do
  [ -f "$f" ] || continue
  id=$(basename "$(dirname "$f")")
  known="$known$id "
  ! ended_state <"$f" || ended="$ended$id "
done
while read -r sha b; do
  case "$b" in runs/*) ;; *) continue ;; esac
  id=${b#runs/}
  known="$known$id "
  git -C "$MAIN" show "$sha:.artisan-agent/runs/$id/state.json" >"$tmp/snap-$id" 2>/dev/null || continue
  ! ended_state <"$tmp/snap-$id" || ended="$ended$id "
done <<<"$remote_rows"

# "<id> <ticket branch>" and "<id> -" for every run that has not ended.
open_runs=
for id in $known; do
  case "$ended" in *" $id "*) continue ;; esac
  open_runs="$open_runs$id -"$'\n'
  for f in "$RUNS/$id/state.json" "$tmp/snap-$id"; do
    [ -f "$f" ] || continue
    open_runs="$open_runs$(jq -r --arg id "$id" '(.tickets // {})[] | .branch // empty | "\($id) \(.)"' "$f" 2>/dev/null || true)"$'\n'
  done
done

open_run_of() { # branch worktree-name: print the open run it belongs to
  local id= b=
  while read -r id b; do
    [ -n "$id" ] || continue
    [ "$b" = - ] || [ "$1" != "$b" ] || { echo "$id"; return 0; }
    case "$1" in "run/$id" | "retro/$id" | "pr/$id/"* | "ci/$id-"*) echo "$id"; return 0 ;; esac
    case "$2" in "run-$id" | "retro-$id" | "$id-"*) echo "$id"; return 0 ;; esac
  done <<<"$open_runs"
  return 1
}

pipeline_branch() { # branch
  local id=
  case "$1" in agent/* | run/* | pr/* | retro/* | runs/*) return 0 ;; esac
  for id in $known; do case "$1" in "ci/$id-"*) return 0 ;; esac; done
  return 1
}

# ---------------------------------------------------------------- the rows

# row action kind name sha branch why  (tab-separated; "-" for none)
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }

offer() { if pipeline_branch "$1"; then echo remove; else echo suggestion; fi; }

judge_branch() { # kind branch sha
  local id=
  if id=$(open_run_of "$2" ""); then row keep "$1" "$2" "$3" "$2" "run $id has not ended"
  elif merged "$3"; then row "$(offer "$2")" "$1" "$2" "$3" "$2" "its tip is merged into $ref"
  else row keep "$1" "$2" "$3" "$2" "not on $ref"; fi
}

scan() {
  local p= sha= b= id= changes= action= why= kept= holder= judged= locked=
  # worktrees: path<TAB>head<TAB>branch ("-" when detached)<TAB>locked
  git -C "$MAIN" worktree list --porcelain | awk '
    /^worktree /{p=substr($0,10); h=""; b="-"; l="-"}
    /^HEAD /{h=$2}
    /^branch /{b=$2; sub("refs/heads/","",b)}
    /^locked/{l="locked"}
    /^$/{ if (n++) print p "\t" h "\t" b "\t" l }' >"$tmp/worktrees"
  : >"$tmp/kept"
  while IFS=$'\t' read -r p sha b locked; do
    action=keep changes=
    if id=$(open_run_of "$b" "${p##*/}"); then why="run $id has not ended"
    elif [ "$locked" = locked ]; then why="locked"
    elif [ -d "$p" ] && ! changes=$(git -C "$p" status --porcelain --untracked-files=all --ignored 2>/dev/null); then why="git could not read it"
    elif grep -qv -e '^!!' -e '^$' <<<"$changes"; then why="uncommitted or untracked work"
    elif ! merged "$sha"; then
      if [ "$b" = - ]; then why="detached HEAD not on $ref"; else why="$b is not on $ref"; fi
    elif [ "$b" = - ]; then
      action=suggestion why="clean, detached HEAD merged into $ref"
      case "${p##*/}" in *-verify-*) action=remove ;; esac
    else action=$(offer "$b") why="clean, and $b is merged into $ref"; fi
    if [ "$action" != keep ]; then
      if [ ! -d "$p" ]; then why="its folder is gone; only git's record of it is left"
      elif [ -n "$changes" ]; then why="$why; its ignored files go with it"; fi
    fi
    [ "$action" != keep ] || [ "$b" = - ] || printf '%s\t%s\n' "$b" "$p" >>"$tmp/kept"
    row "$action" worktree "$p" "$sha" "$b" "$why"
  done <"$tmp/worktrees"

  while read -r b sha; do
    [ "$b" != "$base" ] || continue
    if [ "$b" = "$(git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || true)" ]; then
      row keep branch "$b" "$sha" "$b" "checked out in the main checkout"
      continue
    fi
    kept=$(awk -F'\t' -v b="$b" '$1 == b { print $2; exit }' "$tmp/kept")
    judged=$(judge_branch branch "$b" "$sha")
    case "$judged" in
      keep*) printf '%s\n' "$judged" ;;
      *)
        if [ -n "$kept" ]; then row keep branch "$b" "$sha" "$b" "checked out in $kept, which is kept"
        else printf '%s\n' "$judged"; fi ;;
    esac
  done < <(git -C "$MAIN" for-each-ref --format='%(refname:lstrip=2) %(objectname)' refs/heads)

  while read -r sha b; do
    [ -n "$sha" ] && [ "$b" != "$base" ] || continue
    case "$b" in
      runs/*)
        id=${b#runs/}
        # Another machine may still hold a run this one ended.
        holder=$(jq -r --arg me "$(state_machine_id)" 'if .end_gate.status? == "ended" or .location.machine? == $me then empty else .location.machine // empty end' "$tmp/snap-$id" 2>/dev/null || true)
        case "$ended" in
          *" $id "*)
            if [ -n "$holder" ]; then row keep snapshot "$b" "$sha" "$b" "held by $holder"
            else row remove snapshot "$b" "$sha" "$b" "run $id has ended"; fi ;;
          *) row keep snapshot "$b" "$sha" "$b" "run $id has not ended" ;;
        esac ;;
      *) judge_branch remote "$b" "$sha" ;;
    esac
  done <<<"$remote_rows"
}

scan >"$tmp/rows"

label() { # kind name
  case "$1" in remote) echo "remote branch $2" ;; *) echo "$1 $2" ;; esac
}

# ---------------------------------------------------------------- report

if [ "$cmd" = report ]; then
  mkdir -p "$RUNS"
  cp "$tmp/rows" "$SHOWN"
  if [ ! -s "$tmp/rows" ]; then
    echo "leftovers: no leftovers from earlier runs"
    exit 0
  fi
  echo "| What | Where | Recommended | Why it's safe, or why it's kept |"
  echo "|---|---|---|---|"
  local_n=0 origin_n=0 other_n=0
  for want in remove suggestion keep; do
    while IFS=$'\t' read -r action kind name sha b why; do
      [ "$action" = "$want" ] || continue
      case "$kind" in remote | snapshot) where=origin ;; *) where="this checkout" ;; esac
      case "$action $where" in
        "remove origin") origin_n=$((origin_n + 1)) ;;
        remove*) local_n=$((local_n + 1)) ;;
        suggestion*) other_n=$((other_n + 1)) ;;
      esac
      printf '| %s | %s | %s | %s |\n' "$(label "$kind" "$name")" "$where" "$action" "$why"
    done <"$tmp/rows"
  done
  echo
  echo "Recommended cleanup: remove $local_n here and $origin_n on origin. $other_n suggestions (not made by the pipeline) stay unless named."
  exit 0
fi

# ---------------------------------------------------------------- clean

while IFS=$'\t' read -r action kind name sha b why; do
  [ "$action" != keep ] || continue
  if [ "$action" = suggestion ]; then
    case "$also" in *$'\n'"$name"$'\n'* | *$'\n'"$b"$'\n'*) ;; *) continue ;; esac
  fi
  case "$kind" in remote | snapshot) [ "$remote_yes" = 1 ] || continue ;; esac
  what=$(label "$kind" "$name")
  # Only what the report showed, at the commit it showed.
  if ! awk -F'\t' -v k="$kind" -v n="$name" -v s="$sha" \
    '$1 != "keep" && $2 == k && $3 == n && $4 == s { found = 1 } END { exit !found }' "$SHOWN"; then
    echo "kept $what: the report did not offer it as it is now"
    continue
  fi
  case "$kind" in
    worktree) git -C "$MAIN" worktree remove "$name" >/dev/null 2>&1 ;;
    branch) git -C "$MAIN" branch -D "$name" >/dev/null 2>&1 ;;
    *) git -C "$MAIN" push -q --force-with-lease="refs/heads/$name:$sha" origin ":refs/heads/$name" >/dev/null 2>&1 ;;
  esac && echo "removed $what" || echo "kept $what: git refused to delete it"
done <"$tmp/rows"
exit 0
