#!/usr/bin/env bash
# A slice gate's journey-step screenshots (#334): for each ticket of the
# slice that changes a journey step, the design screenshot beside the built
# one and the differences the verifier listed (#333). The packet shows them
# side by side; the built ones are attached to the gate issue.
#
# Usage:
#   gate-screens.sh build <run-dir> <ticket>... [--upload]
#       a JSON array, one entry per built step of the given tickets that have
#       journey steps in the plan:
#         {ticket, step, design, built: [{file, url}], differences: [text]}
#       design is a commit-pinned link to docs/journeys/screenshots/<step>.<ext>
#       on the integration branch's tip, or null when the repo has none for
#       the step. built holds the files stored in the run folder (paths
#       relative to it) from the ticket's last attempt's record. With
#       --upload each built file is committed through the contents API to the
#       run's ci/<run-id>-screenshots branch, which is cut from the default
#       branch when missing, and url is its link; without it, or when an
#       upload fails (said on stderr), url is null.
#   gate-screens.sh tick <run-dir> <ticket>...
#       on each ticket's Human check, ticks the items that ask whether a built
#       screenshot matches its design screenshot by eye (the items verify.sh
#       adds, one per difference). The check stays open: only `gate.sh check`
#       closes it. Prints "ticked <n> on #<check>" per check changed.
#
# Exit status: 0 done, 1 error, 2 usage.
#
# Portable to bash 3.2 (macOS) and Linux. Needs jq, git and gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
state_require_jq

usage() { state_usage "$0"; }
die() { state_die 1 "gate-screens.sh: $*"; }

cmd=${1:-}
[ $# -gt 0 ] && shift || usage
[ $# -ge 1 ] || usage
open_run "$1"
shift
tickets=() upload=0
while [ $# -gt 0 ]; do
  case "$1" in
    --upload) upload=1 ;;
    -*) usage ;;
    *) tickets+=("$1") ;;
  esac
  shift
done
[ "${#tickets[@]}" -gt 0 ] || usage

# The design screenshot's file name for a step, on the integration branch.
design_file() { # step -> file name or empty
  local name=${1##*: } f=
  git -C "$MAIN" ls-tree --name-only "refs/heads/$(integration_branch)" docs/journeys/screenshots/ 2>/dev/null \
    | while IFS= read -r f; do
        f=${f##*/}
        [ "${f%.*}" != "$name" ] || { printf '%s\n' "$f"; break; }
      done
}

# Put each file on the screenshots branch; prints its link or nothing.
screens_branch() { printf 'ci/%s-screenshots\n' "$RUN_ID"; }
ensure_branch() { # repo branch
  local repo=$1 branch=$2 db="" sha=""
  gh api "repos/$repo/git/ref/heads/$branch" >/dev/null 2>&1 && return 0
  db=$(gh api "repos/$repo" --jq .default_branch) || return 1
  sha=$(gh api "repos/$repo/git/ref/heads/$db" --jq .object.sha) || return 1
  gh api --method POST "repos/$repo/git/refs" -f "ref=refs/heads/$branch" -f "sha=$sha" >/dev/null
}
upload_file() { # repo branch file(relative to run dir)
  local repo=$1 branch=$2 rel=$3 path="" old="" req=""
  path="gate-screenshots/$RUN_ID/${rel#screenshots/}"
  old=$(gh api "repos/$repo/contents/$path?ref=$branch" --jq .sha 2>/dev/null || true)
  req=$(base64 <"$RUN_DIR/$rel" | tr -d '\n' | jq -Rs --arg b "$branch" --arg old "$old" --arg m "Screenshot $rel of run $RUN_ID" \
    '{message: $m, branch: $b, content: .} + (if $old == "" then {} else {sha: $old} end)') || return 1
  printf '%s' "$req" | gh api --method PUT "repos/$repo/contents/$path" --input - >/dev/null || return 1
  printf 'https://github.com/%s/blob/%s/%s?raw=true\n' "$repo" "$branch" "$path"
}

case "$cmd" in
  build)
    repo=$(run_repo)
    tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$(integration_branch)" 2>/dev/null || true)
    branch=$(screens_branch)
    ready=0
    if [ "$upload" = 1 ]; then
      if ensure_branch "$repo" "$branch"; then ready=1
      else echo "gate-screens.sh: could not open $branch on $repo; the built screenshots stay in the run folder" >&2; fi
    fi
    out='[]'
    for t in "${tickets[@]}"; do
      [ "$(get --arg t "$t" '((.plan.tickets[$t].steps // []) | length) > 0')" = true ] || continue
      attempt=$(get --arg t "$t" '.tickets[$t].evidence.attempt // empty')
      [ -n "$attempt" ] || continue
      stored=$("$SCRIPT_DIR/built-screenshot.sh" stored --run-dir "$RUN_DIR" --record "$RUN_DIR/results/$t.$attempt.result.json") \
        || die "could not read the built screenshots of #$t"
      diffs=$(get --arg t "$t" '[(.tickets[$t].evidence.screenshot_differences // [])[] | {step, difference}]')
      n=$(jq length <<<"$stored")
      i=0
      while [ "$i" -lt "$n" ]; do
        step=$(jq -r --argjson i "$i" '.[$i].step' <<<"$stored")
        built='[]'
        for f in $(jq -r --argjson i "$i" '.[$i].files[]' <<<"$stored"); do
          url=""
          if [ "$ready" = 1 ]; then
            url=$(upload_file "$repo" "$branch" "$f") || { url=""; echo "gate-screens.sh: could not upload $f" >&2; }
          fi
          built=$(jq -c --arg f "$f" --arg u "$url" '. + [{file: $f, url: (if $u == "" then null else $u end)}]' <<<"$built")
        done
        df=$(design_file "$step")
        design=""
        [ -z "$df" ] || [ -z "$tip" ] || design="https://github.com/$repo/blob/$tip/docs/journeys/screenshots/$df?raw=true"
        out=$(jq -c --arg t "$t" --arg step "$step" --arg d "$design" --argjson built "$built" --argjson diffs "$diffs" \
          '. + [{ticket: $t, step: $step, design: (if $d == "" then null else $d end), built: $built,
                 differences: [$diffs[] | select(.step == $step or .step == "") | .difference]}]' <<<"$out")
        i=$((i + 1))
      done
    done
    printf '%s\n' "$out" ;;
  tick)
    repo=$(run_repo)
    for t in "${tickets[@]}"; do
      hc=$(get --arg t "$t" '.tickets[$t].evidence.human_check // empty')
      [ -n "$hc" ] || continue
      [ "$(get --arg t "$t" '((.tickets[$t].evidence.screenshot_differences // []) | length) > 0')" = true ] || continue
      body=$(gh issue view "$hc" -R "$repo" --json body --jq .body) || die "could not read Human check #$hc"
      new=$(printf '%s\n' "$body" | sed -E 's/^([-*] )\[ \]( Built screenshot of .* matches its design screenshot by eye)/\1[x]\2/')
      [ "$new" != "$(printf '%s' "$body")" ] || continue
      before=$(printf '%s\n' "$body" | grep -c '^[-*] \[x\] Built screenshot of ' || true)
      after=$(printf '%s\n' "$new" | grep -c '^[-*] \[x\] Built screenshot of ' || true)
      count=$((after - before))
      printf '%s\n' "$new" | gh issue edit "$hc" -R "$repo" --body-file - >/dev/null || die "could not tick Human check #$hc"
      echo "ticked $count on #$hc"
    done ;;
  *) usage ;;
esac
