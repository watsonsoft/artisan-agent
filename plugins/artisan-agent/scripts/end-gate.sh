#!/usr/bin/env bash
# The end gate and the PRs to main (#71): once every ticket in scope is done,
# a review-gate issue holds the end gate's packet (the deferred gates of both
# kinds, the open decisions raised at gates and not yet ruled on, the cards
# carried from gates closed on GitHub, and, when it doubles as
# the slice gate of a Small change or Bug, the decision cards and evidence, a
# Bug's leading with its failing test). After the Artisan approves, the PRs to
# main are cut along the pr-boundaries guardrail, each body written with
# upstream `pr`; then the in-run labels come off and the retro is offered.
# The rules: ${CLAUDE_PLUGIN_ROOT}/references/end-gate.md.
#
# Usage, from the Run chat once wave.sh status says `done`:
#   end-gate.sh status <run-dir>
#       one word: not-due (tickets remain; Human checks don't count),
#       due, open, removed (the Artisan
#       removed the end gate at the plan step), approved, ended.
#   end-gate.sh packet <run-dir>
#       the end gate's packet, as it would be opened now.
#   end-gate.sh open <run-dir>
#       opens the review-gate issue "End gate: run <id>" (or finds the one a
#       crashed call opened) and queues an "end-gate" decision. Prints the
#       issue. Refused (6) when not due or removed. First deletes any
#       ci/<run-id>-* branch a merge gate on CI left on origin (merge-gate.sh sweep).
#       Before the packet is written, runs each skill in end_gate.advisory_skills
#       headless over the integration diff (#320): an advisory section each,
#       which never blocks.
#   end-gate.sh boundary <run-dir>
#       the PR boundary as JSON: {value, level, source: "guardrail"} from the
#       pr-boundaries guardrail (product, then team, then individual), the
#       approved one once recorded, or {value: null, proposed: "slice",
#       source: "none"}.
#   end-gate.sh boundary <run-dir> --set slice|plan|ticket|run [--by NAME] [--why W]
#       changes the boundary after approval (#614): records it as approved, a
#       pr-boundary decision (job 17) and event pr-boundary-changed. Refused
#       (6) before approval (give approve --boundary) or once a PR is cut.
#   end-gate.sh approve <run-dir> [--boundary slice|plan|ticket|run] [--by NAME]
#                       [--why W] [--changed] [--keep-branches] [--merge|--release]
#                       [--version X.Y.Z]
#       --merge ('approve and merge') has finish merge each PR once every
#       check on it has passed; --release ('approve, merge and release') also
#       runs end_gate.release_command after (6 when there is none) (#861).
#       With end_gate.release_version_file and release_changelog recorded,
#       --release first commits the version (the next minor, or --version;
#       6 unless newer X.Y.Z) and an entry from the merged tickets' titles to
#       the integration branch, and the last PR carries it (#913).
#       A run with no slice gate is one PR, with no boundary to give.
#       the Artisan approves the end gate: refused (6) while a deferred gate
#       other than an overrun gate is still open (a deferred overrun gate is
#       resolved by the approval, gate-action.sh approve, #614) or an open decision raised at a gate (gate-action.sh
#       triage) is not ruled on (it reads the rulings with questions.sh sync
#       first), refused (22) while a Human check is open and not
#       deferred, or (6) with no boundary recorded and none given (job 17 is
#       approved until a guardrail covers it). Decides the end-gate decision
#       (job 13, changed), and a pr-boundary decision (job 17) when the
#       boundary was the Artisan's; closes the issue with the decisions.
#       Approving an open gate also approves deleting the run's branches on
#       origin once merged (the packet lists them; --keep-branches keeps
#       them): end_gate.remote_cleanup (#649).
#   end-gate.sh defer-check <run-dir> <ticket> --why W [--by NAME] [--return CONDITION]
#       a Human check deferred past the run (references/human-checks.md):
#       it stays open, labelled deferred with a return condition, and no
#       longer holds approval; event human-check-deferred. Refused (6)
#       before the end gate is due.
#   end-gate.sh prs <run-dir> [--json]
#       the PRs to cut, stacked in merge order: number, branch, base, tickets.
#       Warns on stderr when one PR per slice gives one PR per ticket (#614).
#       One PR per run is the integration branch into the default branch. A
#       group whose tickets are all on the default branch, and no cut PR
#       carries, is left out; the table names it with the reason (#363).
#   end-gate.sh cut <run-dir> <n> --body-file F [--title T]
#       builds branch pr/<run-id>/<n> (the integration branch's merge commit
#       where the group's tickets end, or the group cherry-picked onto the
#       previous PR when its merges are not consecutive), pushes it when the
#       repo has an origin, and opens the PR with the body upstream `pr`
#       wrote. Prints the PR's URL; again, the same URL. PR n-1 first (6).
#       Refused (6) while the last full suite (end-gate.sh suite) is red or
#       missing for the integration branch's current tip, naming the tip (#840).
#       A worktree_setup that fails in the PR's worktree (#182) records an
#       end-gate-setup-failed event and a waiting end-gate-setup decision
#       (command, exit status, stderr tail), cuts nothing and refuses (6);
#       cut refuses that PR (6) until the Artisan answers with
#       state.sh decide <run-dir> <id> retry|bypass (bypass: cut it without
#       the setup).
#   end-gate.sh suite <run-dir>
#       the full suite on the integration branch's tip, before cut (#840).
#       With a gate workflow recorded (ci_gate.workflow) it is on CI
#       (merge-gate.sh ci --reuse-tree, #953, ADR 0006): a passed full run of
#       that workflow on the tip's tree is recorded with its run id and
#       nothing runs, else the workflow runs on a ci/<run-id>-end-* branch;
#       exit 19 when CI gives no verdict, which records nothing. With none,
#       the plan's suite_command runs in the integration worktree at suite
#       priority (merge-gate.sh local). Records {tip, passed, log, at} (on CI
#       also run_id, url) as
#       end_gate.suite; run again after a new merge, since cut wants a green
#       result for the tip as it is now. Skipped (prints it) when that result
#       is already green for this tip. Exit 0 green, 7 red, 6 when the end gate
#       is not due. open runs it too; a red result there shows in the packet
#       and stops cut, not open. A plan with no suite_command has none to run.
#       A red result after merges that ran a selection is a miss (#843): it
#       splits the merges since the last full green run, retesting each half
#       in the integration worktree, records misses[] {ticket, test,
#       caught_at: end, ...} and files a rework ticket in the run with
#       risk_floor high. approve and cut wait for it; once it merges, run
#       suite again on the new tip. The missed test joins the run's
#       learned-floor.txt for each path the ticket's merge changed (#845);
#       from then on every verifier judgement is at least medium and no
#       local merge gate selects.
#   end-gate.sh finish <run-dir> [--timeout-minutes N]
#       after approve --merge or --release, first merges and releases; exits
#       19 when checks are still running after N minutes (default 60).
#       Else with end_gate.auto_merge true in the project config (#393), first
#       merges the cut PRs in stack order (merge_stack; a failed merge stops
#       it, exit 1, and the run does not end); then,
#       once every PR is cut, or once the integration branch's tip is already
#       on the default branch because the Artisan merged it as one PR (#364:
#       records that PR, found with gh pr list, as end_gate.merged_outside;
#       with the tip off main it refuses and names the merges main lacks): retires each design whose feature the run ships
#       and whose PR has merged into main, with every PR under it in the stack
#       (a design whose PR is cut but not merged is listed as waiting; run
#       finish again after the merge, even once the run has ended)
#       (design.sh retire: a ticket in scope whose body has a "Design: #<n>"
#       line names design ticket <n>; the design's ticket closes with the URL
#       of the last PR carrying one of its tickets; a design no ticket names is
#       left alone), removes the in-run label from every ticket in
#       scope, records the run's end and prints the merge gate costs
#       (retro.py gate-costs) and the retro offer. Then runs tidy.sh: with every
#       PR merged on the origin, it fast-forwards the main checkout and removes
#       the run's worktrees and merged branches (the worker and verifier ones
#       with the PRs still open); run finish again after the merges (and the
#       retro's) to tidy then. A runs/<id> on origin is first marked ended.
#
# An urgent ticket (lever.sh urgent, references/run-levers.md) ships through
# its own end gate and PR, scoped to that one ticket and based on main, with
# this same packet, PR body and cut. From the Run chat, once the
# ticket has returned and been verified:
#   end-gate.sh urgent-packet <run-dir> <ticket>
#       the packet for that ticket alone, as it would be opened now.
#   end-gate.sh urgent-open <run-dir> <ticket>
#       opens "End gate: urgent #<t> (run <id>)" and queues its decision. 6
#       unless the ticket has returned with a passing verdict at its tip.
#   end-gate.sh urgent-approve <run-dir> <ticket> [--by NAME] [--why W]
#   end-gate.sh urgent-cut <run-dir> <ticket> --body-file F [--title T]
#       builds pr/<run-id>/urgent-<t> at the ticket's tip (never through the
#       integration branch), pushes it when there is an origin, opens the PR
#       to main with the body upstream `pr` wrote. Prints the URL; again, the same.
#   end-gate.sh urgent-merge <run-dir> <ticket> [--timeout-minutes N]
#       (#911, lever.sh fast-track-finish) merges the approved ticket's PR once
#       every check on it has passed, then runs end_gate.release_command when
#       recorded. 19: checks still running; 1: a check or the merge failed.
#   end-gate.sh urgent-finish <run-dir> <ticket>
#       once the Artisan has merged that PR: merges main into the integration
#       branch in its worktree, runs the plan's full suite there at background
#       priority (merge-gate.sh local, #248, #575; red undoes the merge, queues a
#       decision, exit 7), marks the ticket merged and
#       takes the in-run label off. 6 while the PR is not merged.
#
# Environment: ARTISAN_HOME, ARTISAN_TEAM_CACHE (as guardrails.sh);
# ARTISAN_MAIN_BRANCH, the branch PRs go to (default the main checkout's);
# ARTISAN_CLAUDE_BIN (stand-in) and ARTISAN_ADVISORY_MODEL for the advisory reviews.
#
# Exit status: 0 ok, 1 error, 2 usage, 3 the state lock is held, 6 refused,
# 22 a Human check is still open (approve).
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq, python3 and gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
# shellcheck source=lib/priority-lib.sh
. "$SCRIPT_DIR/lib/priority-lib.sh"
# shellcheck source=lib/headless-lib.sh
. "$SCRIPT_DIR/lib/headless-lib.sh"
# shellcheck source=lib/release-lib.sh
. "$SCRIPT_DIR/lib/release-lib.sh"   # the release settings and commit (#913)
# shellcheck source=lib/miss-lib.sh
. "$SCRIPT_DIR/lib/miss-lib.sh"   # find_miss, open_miss_reworks (#843, #844)
state_require_jq

usage() { state_usage "$0"; }
die() { state_die 1 "end-gate.sh: $*"; }
refuse() { state_die 6 "end-gate.sh: $*"; }

CFG=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
HOME_DIR=${ARTISAN_HOME:-$CFG/artisan-agent}
TEAM_CACHE=${ARTISAN_TEAM_CACHE:-$CFG/artisan-agent-team}
URGENT=
PACKET() { python3 -I "$SCRIPT_DIR/lib/packet.py" "$@"; }

# ------------------------------------------------------------------ status

placed() { [ "$(get '[(.plan.gates // [])[] | select(.kind? == "end")] | length')" -gt 0 ]; }
end_def() { get -c '[(.plan.gates // [])[] | select(.kind? == "end")] | first // {}'; }

# Every ticket done; a Human check is not work the run waits on (the end
# gate settles it: approve refuses while one is open).
all_done() {
  [ "$(get "$STATE_JQ_DEFS"' . as $s | [.plan.scope[] | tostring
        | select(. as $t | $s | is_human_check($t) | not)
        | select(($s.tickets[.].status // "queued") as $st
                 | ($st == "merged" or $st == "closed" or (out_of_run | index($st))) | not)] | length')" -eq 0 ]
}

status_word() {
  local st=
  st=$(get '.end_gate.status // ""')
  case "$st" in ended|approved|open) echo "$st"; return ;; esac
  if ! all_done; then echo not-due
  elif ! placed; then echo removed
  else echo due; fi
}

cmd_status() { [ $# -eq 1 ] || usage; open_run "$1"; status_word; }

# ---------------------------------------------------------------- boundary

# A pr-boundaries line as setup records it: - `pr-boundaries`: one PR per <x>
boundary_in() { grep -E '^- `pr-boundaries`: one PR per (slice|plan|ticket|run)' | head -1 | sed -E 's/.*one PR per (slice|plan|ticket|run).*/\1/' || true; }

team_repo() {
  local f="$MAIN/.artisan-agent/config.yml"
  [ -f "$f" ] || return 0
  "$SCRIPT_DIR/config.sh" get agent_standards_repo --file "$f" 2>/dev/null | jq -r '. // empty' 2>/dev/null || true
}

guardrail_boundary() { # -> {value, level, source} or nothing
  local v= repo= tf=
  v=$(git -C "$MAIN" show HEAD:CODING_STANDARDS.md 2>/dev/null | boundary_in)
  if [ -n "$v" ]; then jq -nc --arg v "$v" '{value: $v, level: "product", source: "guardrail"}'; return; fi
  repo=$(team_repo)
  # The team clone's working tree stays at clone time; guardrails.sh
  # fetch_team only fetches, so read the file at the fetched main (#569).
  tf="$TEAM_CACHE/$(printf %s "$repo" | tr / _)"
  if [ -n "$repo" ] && [ -d "$tf/.git" ]; then
    v=$(git -C "$tf" show refs/remotes/origin/main:CODING_STANDARDS.md 2>/dev/null | boundary_in)
    if [ -n "$v" ]; then jq -nc --arg v "$v" '{value: $v, level: "team", source: "guardrail"}'; return; fi
  fi
  if [ -f "$HOME_DIR/CODING_STANDARDS.md" ]; then
    v=$(boundary_in <"$HOME_DIR/CODING_STANDARDS.md")
    if [ -n "$v" ]; then jq -nc --arg v "$v" '{value: $v, level: "individual", source: "guardrail"}'; return; fi
  fi
}

# default_boundary: what applies unless the Artisan names another. A run with
# no slice gate is one PR, whatever the guardrail says (#861).
default_boundary() {
  if [ "$(get '[(.plan.gates // [])[] | select(.kind? == "slice")] | length')" -eq 0 ]; then
    echo '{"value":"run","source":"no-slice-gate"}'
  else guardrail_boundary; fi
}

current_boundary() {
  local b=
  b=$(get -c '.end_gate.boundary // empty')
  [ -n "$b" ] || b=$(default_boundary)
  [ -n "$b" ] || b='{"value":null,"proposed":"slice","source":"none"}'
  printf '%s\n' "$b"
}

# boundary <run-dir> --set B: the Artisan changes the approved boundary
# (#614). Only between approval and the first PR cut: before approval the
# boundary is given to approve, and a cut PR has fixed the groups.
cmd_boundary() {
  [ $# -ge 1 ] || usage
  open_run "$1"
  shift
  [ $# -gt 0 ] || { current_boundary; return; }
  local set= by=Artisan why= old=
  while [ $# -gt 0 ]; do
    case "$1" in
      --set) [ $# -ge 2 ] || usage; set=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$set" in slice|plan|ticket|run) ;; *) usage ;; esac
  [ "$(status_word)" = approved ] \
    || refuse "the boundary changes after the end gate's approval; before it, give it to approve (--boundary $set)"
  [ "$(get '(.end_gate.prs // []) | length')" -eq 0 ] \
    || refuse "a PR is already cut along one PR per $(get -r '.end_gate.boundary.value'); the boundary can't change now"
  old=$(get -r '.end_gate.boundary.value')
  apply '.end_gate.boundary = {value: $v, source: "approved", by: $by}
    | .decisions += [{id: ((.decisions | length) + 1), kind: "pr-boundary", gate: "end",
        question: "How are the PRs to main cut?", status: "decided", at: $now, decided_at: $now,
        choice: $v, by: $by, job: 17, changed: ($v != $old), was: $old}
        + (if $why == "" then {} else {why: $why} end)]
    | event({event: "pr-boundary-changed", from: $old, to: $v, by: $by}; $now)' \
    --arg v "$set" --arg by "$by" --arg why "$why" --arg old "$old"
  echo "PRs one per $set (was $old); next: end-gate.sh prs"
}

# --------------------------------------------------------------------- PRs

main_branch() {
  [ -z "${ARTISAN_MAIN_BRANCH:-}" ] || { printf '%s\n' "$ARTISAN_MAIN_BRANCH"; return; }
  git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || echo main
}

# main_ref: the ref the default branch is read from: origin's, fetched now,
# when the repo has an origin and the fetch works, else the local branch.
main_ref() {
  local b=
  b=$(main_branch)
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1 \
    && git -C "$MAIN" fetch -q origin "$b" >/dev/null 2>&1; then
    b="origin/$b"
  fi
  printf '%s\n' "$b"
}

# on_main: the merged tickets whose merge commit is already on the default
# branch, as a JSON array of strings. Once a PR is cut the tickets left out
# then are recorded (end_gate.left_out) and read instead, so the PRs keep
# their numbers whatever reaches main afterwards.
on_main() {
  local ref= t= c= out=
  if [ "$(get '.end_gate.left_out != null')" = true ]; then get -c '.end_gate.left_out'; return; fi
  ref=$(main_ref)
  while read -r t c; do
    [ -n "$c" ] || continue
    git -C "$MAIN" merge-base --is-ancestor "$c" "$ref" 2>/dev/null && out="$out${out:+,}\"$t\""
  done <<EOF2
$(get -r '. as $s | [((.integration.merges // [])[] | [(.ticket | tostring), .commit]),
    (.plan.scope[] | tostring | select($s.tickets[.].merge_commit? != null) | [., $s.tickets[.].merge_commit])]
  | .[] | join(" ")')
EOF2
  printf '[%s]\n' "$out"
}

# The PRs for a boundary, stacked in merge order: each group of merged tickets
# (by ticket, slice, plan or the whole run; a rework ticket goes with what it
# reworks) ends at its last merge; groups are ordered by that merge. A group
# whose every ticket is already on the default branch, and no cut PR carries,
# is left out (#363): {prs, left_out}. One PR per run is the integration
# branch itself, into the default branch.
pr_groups() { # boundary-value
  get -c --arg b "$1" --arg run "$RUN_ID" --arg main "$(main_branch)" --arg ib "$(integration_branch)" \
    --argjson onmain "$(on_main)" '
    . as $s
    | ((.integration.merges // []) | map(.ticket | tostring)) as $m0
    | (if $m0 == [] then [.plan.scope[] | tostring | select($s.tickets[.].merge_commit? != null and ($s.tickets[.].urgent // false | not))] else $m0 end) as $m1
    | [$m1 | to_entries[] | .value as $v | select(.key as $k | $m1[$k + 1:] | index($v) | not) | $v
       | select($s.tickets[.].status? == "merged")] as $order
    | ([(.end_gate.prs // [])[].tickets[]] | map(tostring)) as $cut
    | def key($t): ($s.plan.tickets[$t] // {}) as $p | ($s.plan.tickets[$p.rework_of // ""] // {}) as $o
        | if $b == "ticket" then $t
          elif $b == "run" then "run"
          elif $b == "slice" then ($p.slice // $o.slice // "#\($t)") | tostring
          else ($p.plan // $o.plan // "run") | tostring end;
    def commit($t): ([($s.integration.merges // [])[] | select((.ticket | tostring) == $t) | .commit] | last)
        // $s.tickets[$t].merge_commit;
    [$order[] | key(.)] as $keys
    | [$keys | unique[] as $k | {key: $k, tickets: [$order[] | select(key(.) == $k)],
        last: ([$keys | to_entries[] | select(.value == $k) | .key] | max)}]
    | sort_by(.last)
    | ([.[].tickets[]] == $order) as $consecutive
    | map(. + {left_out: (all(.tickets[]; . as $t | ($onmain | index($t)) != null and ($cut | index($t)) == null))}) as $all
    | {left_out: [$all[] | select(.left_out) | {key, tickets, why: "already on \($main)"}],
       prs: ([$all[] | select(.left_out | not)] | to_entries | map(.key as $i | .value
        | {n: ($i + 1), key, tickets, consecutive: $consecutive,
           branch: (if $b == "run" then $ib else "pr/\($run)/\($i + 1)" end),
           base: (if $i == 0 then $main else "pr/\($run)/\($i)" end),
           commits: [.tickets[] | commit(.)]}))}'
}

pr_plan() { pr_groups "$1" | jq -c .prs; } # boundary-value

need_prs_allowed() {
  need_ruled "No PR to main is cut"
  case "$(status_word)" in
    approved) ;;
    ended) ;;
    *) refuse "the PRs to main wait for the end gate's approval (end-gate.sh approve)" ;;
  esac
}

# stack_steps: how to merge stacked PRs (#271). Printed with two or more PRs in
# the plan, nothing for one. A PR deleted with its branch closes the PR stacked
# on it instead of retargeting it, so no merge command carries --delete-branch:
# retarget the next PR to main after each merge, delete branches at the end.
stack_steps() { # plan-json
  local plan="$1"
  [ "$(jq length <<<"$plan")" -gt 1 ] || return 0
  echo
  echo "Merge the stack in this order. Never use \`--delete-branch\`: deleting a PR's branch closes the PR stacked on it instead of retargeting it."
  echo
  jq -r --slurpfile s "$FILE" '. as $plan | length as $len | to_entries[] | .key as $i | .value as $p
    | (($s[0].end_gate.prs // []) | map(select(.n == $p.n)) | first | .url // "<PR \($p.n)>") as $url
    | "\($i + 1). `gh pr merge \($url) --merge`"
      + (if $i + 1 < $len
         then "\n   then `gh pr edit \(($s[0].end_gate.prs // []) | map(select(.n == $plan[$i + 1].n)) | first | .url // "<PR \($plan[$i + 1].n)>") --base main`"
         else "" end)' <<<"$plan"
  echo
  echo "Delete the merged branches (\`$(jq -r 'map(.branch) | join("`, `")' <<<"$plan")\`) only after the whole stack has merged."
}

cmd_prs() {
  [ $# -ge 1 ] || usage
  open_run "$1"
  need_prs_allowed
  local plan= groups=
  groups=$(pr_groups "$(get -r '.end_gate.boundary.value')")
  plan=$(jq -c .prs <<<"$groups")
  # One PR per slice where no slice holds two tickets is one PR per ticket
  # (#614): a warning, with the command to cut fewer.
  if [ "$(get -r '.end_gate.boundary.value')" = slice ] \
    && jq -e 'length > 1 and all(.[]; (.tickets | length) == 1)' <<<"$plan" >/dev/null; then
    echo "end-gate.sh: warning: one PR per slice gives one PR per ticket here ($(jq length <<<"$plan") PRs): no slice holds two tickets. To cut fewer: end-gate.sh boundary $RUN_DIR --set plan|run" >&2
  fi
  if [ "${2:-}" = --json ]; then printf '%s\n' "$plan"; return; fi
  echo "| PR | Branch | Into | Tickets | Cut |"
  echo "|---|---|---|---|---|"
  jq -r --slurpfile s "$FILE" '.[] | . as $p
    | "| \(.n) | `\(.branch)` | `\(.base)` | \(.tickets | map("#" + . + (($s[0].plan.tickets[.].title // null) | if . then " (\(.))" else "" end)) | join(", ")) | \(($s[0].end_gate.prs // []) | map(select(.n == $p.n)) | first | .url // "not yet") |"' <<<"$plan"
  jq -r '.left_out[] | "\nLeft out: \(.tickets | map("#" + .) | join(", ")) (\(.key)): \(.why); no PR is cut for it."' <<<"$groups"
  stack_steps "$plan"
}

git_id() { { git -C "$MAIN" config user.name && git -C "$MAIN" config user.email; } >/dev/null 2>&1 \
  || printf -- '-c user.name=Artisan-Agent -c user.email=artisan-agent@localhost'; }

# setup_failed n branch: the project's worktree_setup failed in PR n's
# worktree (#182). Records an end-gate-setup-failed event and a waiting
# end-gate-setup decision (retry or bypass) naming the command, its exit
# status and its stderr tail, then refuses (6) with one line. No PR is cut.
setup_failed() {
  local n="$1" branch="$2" id="" line="" rc="null"
  state_is_uint "${SETUP_RC:-}" && rc=$SETUP_RC
  # The id is the decision count inside the locked write, as everywhere else.
  apply '((.decisions | length) + 1) as $id
    | .decisions += [{id: $id, kind: "end-gate-setup", gate: "end", pr: $n, branch: $b,
          question: "PR \($n)'"'"'s worktree_setup failed at the end gate: retry once the command is fixed, or bypass the setup for this PR?",
          command: $cmd, exit: $rc, stderr: $tail, detail: $err, options: ["retry", "bypass"],
          status: "waiting", at: $now}]
    | event({event: "end-gate-setup-failed", n: $n, branch: $b, command: $cmd, exit: $rc, stderr: $tail, decision: $id}; $now)' \
    --argjson n "$n" --arg b "$branch" --arg cmd "$SETUP_CMD" --argjson rc "$rc" \
    --arg tail "$SETUP_TAIL" --arg err "$SETUP_ERR"
  id=$(setup_decision "$n" waiting)
  line=$(printf '%s' "$SETUP_ERR" | tr '\n' ' ' | sed 's/  */ /g; s/ $//')
  refuse "PR $n: $line; no PR is cut and decision $id waits: state.sh decide $RUN_DIR $id retry|bypass, then end-gate.sh cut again"
}

# setup_decision n status [choice]: the last end-gate-setup decision for PR n
# with that status (and choice) not yet applied, or nothing.
setup_decision() {
  get --argjson n "$1" --arg st "$2" --arg c "${3:-}" '[.decisions[] | select(.kind == "end-gate-setup" and .pr == $n
    and .status == $st and .applied != true and ($c == "" or .choice == $c))] | last | .id // empty'
}

build_branch() { # pr-json [bypass-setup]: points pr/<run>/<n> at the group's work
  local pr="$1" bypass="${2:-}" branch="" base="" tmp="" c="" ident=""
  branch=$(jq -r .branch <<<"$pr")
  if [ "$(jq -r .consecutive <<<"$pr")" = true ]; then
    git -C "$MAIN" branch -f "$branch" "$(jq -r '.commits | last' <<<"$pr")" >/dev/null || die "could not create $branch"
    return
  fi
  if [ "$(jq -r .n <<<"$pr")" = 1 ]; then base=$(get -r '.integration.base // empty'); else base=$(jq -r .base <<<"$pr"); fi
  [ -n "$base" ] || die "no integration base recorded for run $RUN_ID"
  tmp="$WT_ROOT/$RUN_ID-pr-$(jq -r .n <<<"$pr")"
  rm -rf "$tmp"; git -C "$MAIN" worktree prune
  git -C "$MAIN" worktree add -q --detach "$tmp" "$base" || die "could not make a worktree for $branch"
  # The project's worktree_setup (#173), unless the Artisan bypassed it for
  # this PR after it failed (#182).
  if [ -z "$bypass" ] && ! worktree_setup "$tmp"; then
    git -C "$MAIN" worktree remove --force "$tmp" >/dev/null 2>&1 || true
    setup_failed "$(jq -r .n <<<"$pr")" "$branch"
  fi
  ident=$(git_id)
  for c in $(jq -r '.commits[]' <<<"$pr"); do
    # shellcheck disable=SC2086
    if ! git -C "$tmp" $ident cherry-pick -m 1 "$c" >/dev/null 2>&1; then
      git -C "$tmp" cherry-pick --abort >/dev/null 2>&1 || true
      git -C "$MAIN" worktree remove --force "$tmp"
      refuse "$branch: merge $c does not apply on its own; its merges are not consecutive on the integration branch. Choose another boundary, or cut this PR by hand"
    fi
  done
  git -C "$MAIN" branch -f "$branch" "$(git -C "$tmp" rev-parse HEAD)" >/dev/null
  git -C "$MAIN" worktree remove --force "$tmp"
}

# The full suite on the integration tip (#840): the safety net before any PR.
# suite_state prints green, red, stale (it ran on an earlier tip) or missing.
# A plan with no suite_command has nothing to run, and nothing to wait for.
suite_tip() { git -C "$MAIN" rev-parse -q --verify "refs/heads/$(integration_branch)" 2>/dev/null || true; }
suite_state() {
  local tip=
  tip=$(suite_tip)
  # The release commit (#913) changes only the version and changelog, so a
  # result for its parent stands for it.
  get -r --arg tip "$tip" '(.plan.suite_command // "") as $cmd | (.end_gate.release // {}) as $r | .end_gate.suite // null
    | if . == null then "missing"
      elif (.tip != $tip and (.tip != $r.parent or $tip != $r.commit)) or .command != $cmd then "stale"
      elif .passed == true then "green" else "red" end'
}
need_suite_green() {
  local tip= st=
  [ -n "$(get -r '.plan.suite_command // ""')" ] || return 0
  [ -z "$(open_miss_reworks)" ] \
    || refuse "the end gate waits for the rework of a miss: $(open_miss_reworks). Once it merges, end-gate.sh suite $RUN_DIR on the new tip"
  st=$(suite_state); tip=$(suite_tip)
  case "$st" in
    green) ;;
    red) refuse "the full suite is red on the integration tip ${tip:0:7} ($(get -r '.end_gate.suite.log // "no log"')): fix it on the integration branch, then end-gate.sh suite $RUN_DIR" ;;
    stale) refuse "the full suite last ran on $(get -r '.end_gate.suite.tip[0:7]'), not on the integration tip ${tip:0:7}: end-gate.sh suite $RUN_DIR first" ;;
    *) refuse "the full suite has not run on the integration tip ${tip:0:7}: end-gate.sh suite $RUN_DIR first" ;;
  esac
}

# Runs the suite for the tip unless a green result already stands for it.
# 0 green (or nothing to run), 7 red, 19 no verdict from CI.
suite_run() {
  local wt= ib= tip= suite= log= rc=0
  suite=$(get -r '.plan.suite_command // ""')
  [ -n "$suite" ] || { echo "the plan has no suite_command: no full suite to run"; return 0; }
  tip=$(suite_tip)
  [ -n "$tip" ] || die "no integration branch tip to run the suite on"
  if [ "$(suite_state)" = green ]; then echo "the full suite is already green on ${tip:0:7}"; return 0; fi
  ib=$(integration_branch)
  # Also on CI: a red run's split resets this worktree.
  wt=$(integration_worktree)
  [ -z "$(git -C "$wt" status --porcelain)" ] || die "the integration worktree $wt has uncommitted changes"
  if [ -n "$(ci_setting workflow)" ]; then suite_on_ci "$tip" "$suite" "$ib"; return $?; fi
  priority_init || exit 1
  integration_at "$wt" "$tip"
  mkdir -p "$RUN_DIR/merges"
  log="$RUN_DIR/merges/end-suite-${tip:0:7}.log"
  "$SCRIPT_DIR/merge-gate.sh" local --dir "$wt" --command "$suite" --log "$log" >/dev/null || rc=$?
  apply '.end_gate.suite = {tip: $tip, command: $suite, passed: ($rc == 0), log: $log, at: $now}
    | event({event: "end-suite", tip: $tip, passed: ($rc == 0), log: $log}; $now)' \
    --arg tip "$tip" --arg suite "$suite" --arg log "merges/end-suite-${tip:0:7}.log" --argjson rc "$rc"
  if [ "$rc" -eq 0 ]; then echo "the full suite is green on ${tip:0:7} ($ib)"; return 0; fi
  echo "the full suite is red on ${tip:0:7} ($ib); see $log" >&2
  find_miss "$tip" end "merges/end-suite-${tip:0:7}.log" "$(miss_tests "$log" | jq -Rsc 'split("\n") | map(select(. != ""))')"
  return 7
}

# suite_on_ci tip suite branch: the end suite from the gate workflow (#953,
# ADR 0006): a passed full run on the tip's tree, else a run of the tip now.
suite_on_ci() {
  local tip="$1" suite="$2" ib="$3" minutes= out= log= rc=0 tests= p=
  minutes=$(ci_setting timeout_minutes)
  mkdir -p "$RUN_DIR/merges"
  log="merges/end-suite-${tip:0:7}.log"
  out=$("$SCRIPT_DIR/merge-gate.sh" ci --reuse-tree --repo "$(run_repo)" --workflow "$(ci_setting workflow)" \
    --branch "ci/$RUN_ID-end-${tip:0:7}-$(state_now)" --sha "$tip" --dir "$MAIN" --timeout-minutes "${minutes:-30}" \
    --runner-waits "$(runner_waits)" --start-minutes "$(ci_start_minutes)" \
    --poll-seconds "$(ci_gate_number poll_seconds 60)" --rate-threshold "$(ci_gate_number rate_limit_threshold 300)" \
    --provider "$(ci_provider)") || rc=$?
  printf '%s\n' "$out" >"$RUN_DIR/$log"
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 7 ]; then
    echo "no verdict on the full suite for ${tip:0:7} from CI: $(jq -r '.why // empty' <<<"$out" 2>/dev/null); end-gate.sh suite $RUN_DIR runs it again" >&2
    return 19
  fi
  apply '.end_gate.suite = {tip: $tip, command: $suite, passed: ($rc == 0), log: $log, at: $now,
      run_id: $r.run_id, url: $r.url}
    | event({event: "end-suite", tip: $tip, passed: ($rc == 0), log: $log, run_id: $r.run_id}; $now)' \
    --arg tip "$tip" --arg suite "$suite" --arg log "$log" --argjson rc "$rc" --argjson r "$out"
  if [ "$rc" -eq 0 ]; then echo "the full suite is green on ${tip:0:7} ($ib): CI run $(jq -r .run_id <<<"$out")"; return 0; fi
  echo "the full suite is red on ${tip:0:7} ($ib): CI run $(jq -r '.url // .run_id' <<<"$out")" >&2
  tests=$(jq -c '[(.failing_tests.tests // [])[] | [.where, .name] | map(select(. != null)) | join(" ")
    | select(. != "")][:20]' <<<"$out")
  find_miss "$tip" end "$log" "$tests" ci
  return 7
}

cmd_suite() {
  [ $# -eq 1 ] || usage
  open_run "$1"
  case "$(status_word)" in
    due | open | approved) ;;
    *) refuse "the end gate is not due: tickets in scope are still to merge" ;;
  esac
  suite_run
}

# ", CI run <url>" when the recorded result is a CI run's (#953).
suite_run_note() { get -r '.end_gate.suite.url // empty | ", CI run \(.)"'; }
# The packet's section on it: the result and the tip it ran on.
suite_section() {
  local st= tip= suite=
  suite=$(get -r '.plan.suite_command // ""')
  echo "## Full suite on the integration tip"
  echo
  tip=$(suite_tip)
  if [ -z "$suite" ]; then echo "The plan has no suite command, so no full suite ran before the PRs."; return 0; fi
  st=$(suite_state)
  # A green result for the release commit's parent stands (#913).
  local ran="\`${tip:0:7}\`, the integration tip now"
  [ "$(get -r '.end_gate.suite.tip // empty')" = "$tip" ] || [ "$st" = stale ] \
    || ran="\`$(get -r '.end_gate.suite.tip[0:7]')\`, the release commit's parent"
  case "$st" in
    green) echo "**Green** on $ran (\`$suite\`, log \`$(get -r '.end_gate.suite.log')\`$(suite_run_note)). \`cut\` is allowed." ;;
    red) echo "**Red** on $ran (\`$suite\`, log \`$(get -r '.end_gate.suite.log')\`$(suite_run_note)). No PR is cut until a fix merges and \`end-gate.sh suite\` passes." ;;
    stale) echo "**Not run on the tip.** It last ran on \`$(get -r '.end_gate.suite.tip[0:7]')\` ($(get -r 'if .end_gate.suite.passed then "green" else "red" end')); the integration tip now is \`${tip:0:7}\`. \`cut\` waits for \`end-gate.sh suite\`." ;;
    *) echo "**Not run.** The integration tip is \`${tip:0:7}\`; \`cut\` waits for \`end-gate.sh suite\`." ;;
  esac
}

cmd_cut() {
  [ $# -ge 2 ] || usage
  open_run "$1"
  local n="$2" body= title= plan= groups= pr= url= branch= base= repo= d=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --body-file) [ $# -ge 2 ] || usage; body=$2; shift 2 ;;
      --title) [ $# -ge 2 ] || usage; title=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$body" ] || usage
  need_prs_allowed
  url=$(get -r --argjson n "$n" '(.end_gate.prs // [])[] | select(.n == $n) | .url')
  if [ -n "$url" ]; then echo "$url"; return 0; fi
  [ -f "$body" ] || die "no body file at $body"
  groups=$(pr_groups "$(get -r '.end_gate.boundary.value')")
  plan=$(jq -c .prs <<<"$groups")
  pr=$(jq -c --argjson n "$n" '.[] | select(.n == $n)' <<<"$plan")
  [ -n "$pr" ] || refuse "there is no PR $n (end-gate.sh prs)"
  if [ "$n" -gt 1 ]; then
    [ -n "$(get -r --argjson p "$((n - 1))" '(.end_gate.prs // [])[] | select(.n == $p) | .url')" ] \
      || refuse "PR $n is stacked on PR $((n - 1)): cut that first"
  fi
  need_suite_green
  # A failed worktree_setup waits for the Artisan: retry or bypass (#182).
  d=$(setup_decision "$n" waiting)
  [ -z "$d" ] || refuse "PR $n's worktree_setup failed and decision $d waits: state.sh decide $RUN_DIR $d retry|bypass, then end-gate.sh cut again"
  branch=$(jq -r .branch <<<"$pr"); base=$(jq -r .base <<<"$pr"); repo=$(get -r .repo)
  # One PR per run is the integration branch itself: nothing to build.
  [ "$(get -r '.end_gate.boundary.value')" = run ] || build_branch "$pr" "$(setup_decision "$n" decided bypass)"
  [ "$n" != "$(jq length <<<"$plan")" ] || release_carry "$branch"
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
    git -C "$MAIN" push -q origin "$branch:refs/heads/$branch" >&2 || die "could not push $branch"
  fi
  [ -n "$title" ] || title="Run $RUN_ID, PR $n of $(jq length <<<"$plan"): $(jq -r '.tickets | map("#" + .) | join(", ")' <<<"$pr")"
  url=$(gh pr create -R "$repo" --base "$base" --head "$branch" --title "$title" --body-file "$body") \
    || die "could not open the PR for $branch (the branch is kept)"
  url=$(printf '%s\n' "$url" | tail -1)
  apply '.end_gate.prs = ((.end_gate.prs // []) + [$pr + {url: $url, at: $now}])
    | .end_gate.left_out //= $lo
    | .decisions |= map(if .kind == "end-gate-setup" and .pr == $pr.n and .status == "decided" then .applied = true else . end)
    | event({event: "pr-cut", n: $pr.n, branch: $pr.branch, base: $pr.base, tickets: $pr.tickets, url: $url}; $now)' \
    --argjson pr "$(jq -c '{n, branch, base, tickets}' <<<"$pr")" --arg url "$url" \
    --argjson lo "$(jq -c '[.left_out[].tickets[]]' <<<"$groups")"
  echo "$url"
}

# ------------------------------------------------------------------ packet

packet() {
  local def= b= gview= title=
  def=$(end_def)
  title="End gate: run $RUN_ID"
  [ -z "$URGENT" ] || title="End gate: urgent #$URGENT (run $RUN_ID)"
  echo "# $title"
  echo
  if [ "$(jq -r '.bug // false' <<<"$def")" = true ] || [ "$(get -r '.plan.route // ""')" = bug ]; then
    echo "## The failing test"
    echo
    echo "The core of a bug's verification: the test that failed before the fix and passes after it."
    echo
    echo "| Ticket | Failing test | Verdict | Evidence |"
    echo "|---|---|---|---|"
    get -r '. as $s | .plan.scope[] | tostring as $t | ($s.plan.tickets[$t].failing_test // null) as $ft
      | ($s.tickets[$t].evidence.acceptance // []) as $acc
      | ([$acc[] | select(.met == true and ((.evidence.tests // []) | length) > 0
            and ($ft == null or any(.evidence.tests[]; contains($ft))))] | length > 0) as $proven
      | "| #\($t)" + (($s.plan.tickets[$t].title // null) | if . then " (\(.))" else "" end)
        + " | " + (if $ft then "`\($ft)`" else "**none named**" end)
        + " | " + (if $proven then "proven" else "**needs you**" end)
        + " | " + ([$acc[] | .evidence.tests // [] | .[]] | unique | join("; ") | if . == "" then "-" else gsub("\\|"; "/") end) + " |"'
    echo
  fi
  if [ "$(jq -r '.doubles_as_slice // false' <<<"$def")" = true ]; then
    # It doubles as the slice gate: the slice packet over every merged ticket,
    # without its title and its overall action (the end gate's follows).
    gview=$(jq -n --slurpfile s "$FILE" --arg title "$title" '
      {gate: {kind: "end", slice: "the run", title: $title, role: "Engineering (QA)",
              tickets: [$s[0].plan.scope[] | tostring | select($s[0].tickets[.].status? == "merged")],
              dependents: []},
       state: $s[0], guardrails: "", provisional: ""}')
    # The view and its cards grow with the run: both reach jq on stdin (#203).
    gview=$({ printf '%s\n' "$gview"; PACKET cards <<<"$gview"; } | jq -s '.[0].gate.cards = .[1] | .[0]')
    PACKET body <<<"$gview" | sed '1,2d' | sed '/^## Overall action/,$d'
  else
    echo "| Gate | Role needed | Tickets | PRs to |"
    echo "|---|---|---|---|"
    echo "| end | Engineering (QA) | $(get -r '. as $s | [.plan.scope[] | tostring | "#\(.)" + (($s.plan.tickets[.].title // null) | if . then " (\(.))" else "" end)] | join(", ")') | \`$(main_branch)\` |"
    echo
    echo "| Ticket | Outcome | Merge |"
    echo "|---|---|---|"
    get -r '. as $s | .plan.scope[] | tostring as $t
      | "| #\($t)" + (($s.plan.tickets[$t].title // null) | if . then " (\(.))" else "" end)
        + " | \($s.tickets[$t].status // "queued") | " + (($s.tickets[$t].merge_commit // null) | if . then "`\(.[0:7])`" else "-" end) + " |"'
    echo
  fi
  if [ -n "$URGENT" ]; then
    # The escalation tests it meets: it gets no risk gate (no dependents wait
    # on it), so its own end gate covers what a risk gate would have.
    jq -n --slurpfile s "$FILE" --arg t "$URGENT" '{gate: {tickets: [$t]}, state: $s[0]}' | PACKET risk
    echo "## PR to main"
    echo
    echo "One PR for #$URGENT alone, based on \`$(main_branch)\`; the run's other tickets are not in it. Its body is written with upstream \`pr\`. Once it is merged, \`end-gate.sh urgent-finish\` merges \`$(main_branch)\` into the integration branch and runs the full suite."
    echo
    echo "## Overall action"
    echo
    echo "- **approve**: the PR to \`$(main_branch)\` is cut."
    echo "- **not yet**: say what is wrong. The gate stays open and nothing is cut."
    echo "- **a bug in #$URGENT**: say so with either answer; it is recorded as a bug found at this gate (\`gate.sh bug <run-dir> $URGENT --gate urgent-$URGENT\`), tighten evidence for the ticket's areas at the retro."
    return 0
  fi
  [ -z "$(unruled)" ] || sync_unruled >/dev/null
  suite_section
  echo
  [ -n "$URGENT" ] || release_section
  # The risk gates folded into the end gate (#241): their slice gate had
  # opened when they were raised; and the gates a small clean run carried
  # here (#407). Nothing when there are none.
  jq -n --slurpfile s "$FILE" '{gate: {id: "end", kind: "end", tickets: []}, state: $s[0]}' | PACKET folded
  echo "## Deferred gates"
  echo
  echo "Still waiting here. Answer each before approving: a review gate with \`gate.sh approve\` or \`gate.sh change\`, an exception gate with \`gate-action.sh\` (references/gate-actions.md)."
  echo
  "$SCRIPT_DIR/gate-action.sh" deferred "$RUN_DIR"
  echo
  open_decisions_section
  echo
  # Every finding and question the run logged, and what became of it (#603).
  echo "## Findings and questions"
  echo
  "$SCRIPT_DIR/findings.sh" table "$RUN_DIR"
  echo
  advisory_section
  human_checks_section
  quarantined_section
  echo
  echo "## Cards carried from gates closed on GitHub"
  echo
  "$SCRIPT_DIR/gate.sh" carried "$RUN_DIR"
  echo
  echo "## PRs to main"
  echo
  b=$(current_boundary)
  case "$(jq -r .source <<<"$b")" in
    guardrail) echo "One PR per **$(jq -r .value <<<"$b")**, from the $(jq -r .level <<<"$b") \`pr-boundaries\` guardrail. Each PR's body is written with upstream \`pr\`." ;;
    no-slice-gate) echo "One PR per **run**: the run has no slice gate, so there is no boundary to approve. Its body is written with upstream \`pr\`." ;;
    approved) echo "One PR per **$(jq -r .value <<<"$b")**, approved by $(jq -r .by <<<"$b")." ;;
    *) echo "No PR boundary is recorded: proposed **one PR per slice** (each PR reviewable end to end). Approve it, or name per plan, per ticket or one per run; until a \`pr-boundaries\` guardrail covers it, the boundary is yours to approve (job 17)." ;;
  esac
  echo
  echo "## Overall action"
  echo
  echo "- **approve**: the PRs to \`$(main_branch)\` are cut, the \`in-run\` labels come off and the retro is offered.$(remote_line)"
  if [ -n "$(release_command)" ]; then
    echo "- **approve, merge and release**: as approve, and each PR is merged once every one of its checks has passed; then \`end_gate.release_command\` tags and publishes the release (\`approve --release\`)."
  else
    echo "- **approve and merge**: as approve, and each PR is merged once every one of its checks has passed (\`approve --merge\`). The project records no release step."
  fi
  echo "- **not yet**: say what is wrong. The end gate stays open and nothing is cut; a fix joins the run through its own plan step."
  echo "- **a bug in #<ticket>**: say so with either answer; it is recorded as a bug found at this gate (\`gate.sh bug <run-dir> <ticket> --gate end\`), tighten evidence for the ticket's areas at the retro."
}

# The run's branches on origin, as one line of the approval (#649): those there
# now, and those the PRs and the retro will push. Nothing without an origin.
remote_line() {
  local there= all=
  git -C "$MAIN" remote get-url origin >/dev/null 2>&1 || return 0
  # shellcheck disable=SC2046
  there=$(git -C "$MAIN" ls-remote origin $(run_remote_refs) 2>/dev/null | sed 's|^.*refs/heads/||' || true)
  all=$(printf '%s\n' "run/$RUN_ID" "runs/$RUN_ID" "pr/$RUN_ID/*" "retro/$RUN_ID" $there \
    | grep . | awk '!seen[$0]++ { printf "%s`%s`", (n++ ? ", " : ""), $0 }')
  printf ' It also approves deleting the branches the run made on origin, each once merged: %s (`approve --keep-branches` keeps them).' "$all"
}

cmd_packet() { [ $# -eq 1 ] || usage; open_run "$1"; packet; }

# ------------------------------------------------------------------ advisory reviews

# Other plugins' reviews of the whole run merged (#320): each skill named in
# end_gate.advisory_skills runs once, as a headless session in the integration
# worktree, over git diff <integration base>...<integration branch>, capped by
# end_gate.advisory_budget_usd and end_gate.advisory_timeout_minutes. Its reply
# becomes a numbered advisory section of the packet. It never holds the gate and
# records no check result: a skill that fails, overruns or hits its budget is
# named in its section, and the gate opens all the same.
ADVISORY_TOOLS="Skill,Read,Grep,Glob,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git status:*)"

advisory_conf() { # key: one end_gate setting from the project config, as JSON
  "$SCRIPT_DIR/config.sh" get "end_gate.$1" --file "$MAIN/.artisan-agent/config.yml"
}

# The configured skills, one per line. An unreadable setting is a warning: an
# advisory review never stops the gate.
advisory_skills() {
  local v=
  v=$(advisory_conf advisory_skills 2>&1) || { printf 'end-gate.sh: advisory reviews skipped: %s\n' "$v" >&2; return 0; }
  jq -r '(. // [])[] | strings' <<<"$v" 2>/dev/null || true
}

advisory_dir() { echo "$RUN_DIR/gates/advisory"; }
advisory_range() { echo "$(get -r '.integration.base // empty')...$(integration_branch)"; }

# run_advisory n skill: runs one advisory skill and writes <n>.json:
# {skill, status: done|not-run, why?, cost_usd, text?}. A record already there
# for the same skill (open again after a crash) is kept. Its cap is
# advisory_budget_usd or what is left of the run's budget, whichever is less;
# with nothing left it is not run. Its cost is added to the run's
# costs.orchestrator_usd, as state.sh cost adds a headless session's.
run_advisory() {
  local n=$1 skill=$2 dir= budget= left= minutes= secs= wt= range= prompt= rc=0 sess= err= rec='{}' status=not-run why= text= cost=0
  dir=$(advisory_dir); mkdir -p "$dir"
  [ "$(jq -r '.skill // ""' "$dir/$n.json" 2>/dev/null)" != "$skill" ] || return 0
  budget=$(advisory_conf advisory_budget_usd 2>/dev/null | jq -r '. // 1') || budget=1
  minutes=$(advisory_conf advisory_timeout_minutes 2>/dev/null | jq -r '. // 10') || minutes=10
  left=$(get -r 'if .plan.budget_usd == null then "" else (.plan.budget_usd - (.costs.total_usd // 0)) | . * 100 | floor / 100 end')
  if [ -n "$left" ] && awk -v l="$left" 'BEGIN { exit !(l <= 0) }'; then # portable: numbers only
    why="the run's budget has \$$left left"
  elif ! why=$(headless_check_add_dirs --add-dir "$RUN_DIR" 2>&1); then
    : # the run folder sits under a .claude/ folder: why says so
  else
    if [ -n "$left" ] && awk -v l="$left" -v b="$budget" 'BEGIN { exit !(l < b) }'; then budget=$left; fi # portable: numbers only
    secs=$(awk -v m="$minutes" 'BEGIN { s = m * 60; printf "%d", (s < 1 ? 1 : s) }') # portable: numbers only
    wt=$(get -r '.integration.worktree // empty'); [ -d "$wt" ] || wt=$MAIN
    range=$(advisory_range)
    prompt="/$skill Advisory review of run $RUN_ID's integration diff: \`git diff $range\`, in this checkout. The run folder, $RUN_DIR, is there to read. Change no file and commit nothing. Reply with only the review: a numbered Markdown list, one item per finding, or \"No findings.\""
    sess="$dir/$n.session.json"; err="$dir/$n.err"
    headless_trimmed_args "$ADVISORY_TOOLS"
    ( cd "$wt" && ARTISAN_ROLE=advisory ARTISAN_RUN_DIR="$RUN_DIR" limited "$secs" "${ARTISAN_CLAUDE_BIN:-claude}" -p "$prompt" \
        "${HEADLESS_ARGS[@]}" --add-dir "$RUN_DIR" \
        --model "${ARTISAN_ADVISORY_MODEL:-claude-sonnet-5-5}" --max-budget-usd "$budget" \
        --output-format json ) >"$sess" 2>"$err" </dev/null || rc=$?
    rec=$(jq -c 'if type == "array" then .[-1] else . end | if type == "object" then . else {} end' "$sess" 2>/dev/null) || rec='{}'
    [ -n "$rec" ] || rec='{}'
    cost=$(jq -r '.total_cost_usd // 0 | numbers' <<<"$rec"); cost=${cost:-0}
    if [ "$rc" -eq 124 ]; then
      why="stopped at its $minutes-minute limit"
    elif [ "$(jq -r '.subtype // ""' <<<"$rec")" = error_max_budget_usd ]; then
      why="hit its \$$budget budget"
    elif [ "$rc" -ne 0 ] || [ "$(jq -r '.is_error // false' <<<"$rec")" != false ]; then
      why="exited $rc: $(tail -n 3 "$err" 2>/dev/null | tr '\n' ' ' | cut -c1-300 | sed 's/ *$//')"
    else
      status=done; text=$(jq -r '.result // ""' <<<"$rec")
    fi
  fi
  jq -n --arg skill "$skill" --arg status "$status" --arg why "$why" --arg text "$text" --argjson cost "$cost" \
    '{skill: $skill, status: $status, cost_usd: $cost} + (if $why == "" then {} else {why: $why} end)
     + (if $status == "done" then {text: $text} else {} end)' >"$dir/$n.json"
  apply '.costs.orchestrator_usd = ((.costs.orchestrator_usd // 0) + $cost)
    | .costs.total_usd = ((.costs.workers_usd // 0) + .costs.orchestrator_usd)
    | event({event: "advisory-review", n: $n, skill: $skill, status: $status, cost_usd: $cost}; $now)' \
    --argjson n "$n" --arg skill "$skill" --arg status "$status" --argjson cost "$cost"
}

run_advisories() {
  local n=0 skill=
  while IFS= read -r skill; do
    [ -n "$skill" ] || continue
    n=$((n + 1))
    run_advisory "$n" "$skill" || printf 'end-gate.sh: advisory review %s (%s) could not run\n' "$n" "$skill" >&2
  done < <(advisory_skills)
}

advisory_section() {
  local n=0 skill= f= status=
  while IFS= read -r skill; do
    [ -n "$skill" ] || continue
    n=$((n + 1))
    if [ "$n" -eq 1 ]; then
      echo "## Advisory reviews"
      echo
      echo "Other plugins' reviews of the whole run merged (\`end_gate.advisory_skills\`), over \`git diff $(advisory_range)\`. Advisory: they never hold approval and record no check. Triage can turn an item into a ticket."
      echo
    fi
    echo "### Advisory $n: $skill"
    echo
    f="$(advisory_dir)/$n.json"
    status=$(jq -r 'select(.skill == $s) | .status' --arg s "$skill" "$f" 2>/dev/null || true)
    case "$status" in
      done) jq -r '.text | if . == "" then "No findings." else . end' "$f" ;;
      "") echo "_It runs when the end gate opens._" ;;
      *) echo "_Not run: $(jq -r .why "$f")._" ;;
    esac
    echo
  done < <(advisory_skills)
}

# The open decisions raised at a gate (gate-action.sh triage, #232) that the
# Decision chat hasn't ruled on: no ruling read by questions.sh sync yet. Any
# ruling counts, Defer and Discard too: the Decision chat has decided what
# happens to it. Each is {in: the ticket it is in} + its question record.
UNRULED_JQ='[.tickets | to_entries[] | .key as $t | (.value.questions // [])[]
  | select(.raised_at == "gate" and .ruling == null) | {in: $t} + .]'
unruled() { get -r "$UNRULED_JQ"' | map("#\(.ticket)") | join(", ")'; }

# Read the rulings first, so one given on the tracker counts at once. A
# tracker that can't be read leaves the state as it was: the hold stands.
sync_unruled() {
  [ -n "$(unruled)" ] || return 0
  "$SCRIPT_DIR/questions.sh" sync "$RUN_DIR" >/dev/null \
    || echo "end-gate.sh: could not read the open decisions' rulings (questions.sh sync); going by the state file" >&2
}

# No PR to main while one is open: approve and cut both refuse (6).
need_ruled() { # what is refused
  sync_unruled
  [ -z "$(unruled)" ] \
    || refuse "open decisions raised at a gate wait for the Decision chat's ruling: $(unruled). $1 until each is ruled on"
}

open_decisions_section() {
  echo "## Open decisions raised at gates"
  echo
  if [ -z "$(unruled)" ]; then
    echo "None waiting: every open decision raised at a gate is ruled on."
    return 0
  fi
  echo "Sent to the Decision chat from a gate and not ruled on yet. No PR to \`$(main_branch)\` is cut until each is ruled on (\`questions.sh sync\` reads the rulings)."
  echo
  echo "| Open decision | Ticket | Raised at | Item |"
  echo "|---|---|---|---|"
  get -r "$UNRULED_JQ"'[] | "| #\(.ticket) | #\(.in) | gate #\(.gate_issue // "-") (\(.gate // "-")) | \(.item | to_entries | map("\(.key) \(.value)") | join(", ")) |"'
}

# ------------------------------------------------------------ Human checks

# The Human checks the end gate lists (references/human-checks.md): every one
# still open, and every one deferred past the run.
end_checks_json() {
  get -c "$STATE_JQ_DEFS"' . as $s
    | [.plan.scope[] | tostring | select(. as $t | $s | is_human_check($t))
       | select($s.tickets[.].status == "queued" or $s.tickets[.].human_check.state? == "deferred")
       | . as $c
       | {ticket: ., for: ($s | human_check_for($c)), state: ($s.tickets[.].human_check.state // "open")}
         + (($s.tickets[.].human_check.deferral // null) | if . then {deferral: .} else {} end)
         + (($s.tickets[.].human_check.gate // null) | if . then {carried_from: .} else {} end)
         + (($s | check_rework($c)) | if . then {waiting_on: split(" ")[1]} else {} end)]'
}

# quarantined_section: the tests a flaky merge gate quarantined in this run
# (#791, wave.sh's quarantine_flaky), each with its fix ticket.
quarantined_section() {
  echo "## Tests quarantined in this run"
  echo
  get -r 'if (.quarantined // []) == [] then "No test was quarantined."
    else "They still run and report, but can'"'"'t fail a gate until their fix ticket closes and their line comes out.\n\n| Test | Fix ticket | Flaked on | CI run |\n|---|---|---|---|\n"
      + ([.quarantined | group_by(.test)[]
          | "| \(.[0].test) | #\(.[-1].issue) | \(map(.label // ("#" + .ticket)) | join(", ")) | \(map(.url) | join(", ")) |"]
         | join("\n")) end'
}

human_checks_section() {
  human_checks_view "$(end_checks_json)" | PACKET checks
}

open_checks() { get -r "$STATE_JQ_DEFS"' open_human_checks | map("#" + .) | join(", ")'; }

# defer-check: a Human check deferred past the run, on the Artisan's word,
# with who and why. It stays open on the tracker, labelled deferred with a
# return condition, and no longer holds the end gate's approval.
cmd_defer_check() {
  [ $# -ge 2 ] || usage
  open_run "$1"
  local t="$2" by=Artisan why="" ret="" agent="" repo="" open=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --why) [ $# -ge 2 ] && [ -n "$2" ] || usage; why=$2; shift 2 ;;
      --by) [ $# -ge 2 ] && [ -n "$2" ] || usage; by=$2; shift 2 ;;
      --return) [ $# -ge 2 ] && [ -n "$2" ] || usage; ret=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$why" ] || usage
  [ "$(get --arg t "$t" "$STATE_JQ_DEFS"' is_human_check($t)')" = true ] || refuse "#$t is not a Human check of this run"
  case "$(status_word)" in
    due|open|removed) ;;
    *) refuse "a Human check is deferred past the run at the end gate; it is not due yet (answer #$t at its slice gate with gate.sh check)" ;;
  esac
  [ "$(get --arg t "$t" '.tickets[$t].status')" = queued ] \
    || refuse "Human check #$t is $(get --arg t "$t" '.tickets[$t].human_check.state // .tickets[$t].status'), not open"
  # The same refusal as gate.sh check: a failed check waits on its rework (#178).
  open=$(get -r --arg t "$t" "$STATE_JQ_DEFS"' check_rework($t) // ""')
  [ -z "$open" ] || refuse "Human check #$t already failed at ${open% *}; rework #${open#* } is open"
  agent=$(get --arg t "$t" "$STATE_JQ_DEFS"' human_check_for($t)')
  [ -n "$ret" ] || ret="check #$agent's work on $(main_branch) once run $RUN_ID's PRs are merged"
  repo=$(get -r .repo)
  gh issue edit "$t" -R "$repo" --add-label deferred --remove-label in-run >/dev/null \
    || die "could not label #$t deferred on the tracker"
  gh issue comment "$t" -R "$repo" --body "> *This was generated by AI during a run.*

Deferred past run $RUN_ID at its end gate by $by: $why. This Human check stays open; nothing in the run waits on it.

Return condition: $ret" >/dev/null || die "could not comment on #$t"
  apply '.tickets[$t].status = "deferred" | .tickets[$t].pid = null
    | .tickets[$t].human_check = ((.tickets[$t].human_check // {for: $a}) + {state: "deferred",
        deferral: {by: $by, why: $why, return: $ret, at: $now}})
    | event({event: "human-check-deferred", ticket: $t, agent_ticket: $a, gate: "end", by: $by, why: $why}; $now)' \
    --arg t "$t" --arg a "$agent" --arg by "$by" --arg why "$why" --arg ret "$ret"
  echo "Human check #$t deferred past the run by $by; it stays open, labelled deferred (return condition: $ret)"
}

# check_merges_on_tip: refuse while a ticket recorded merged has a merge
# commit that is not an ancestor of the integration branch's tip (#443): the
# PRs would ship code the integration branch never held, or never gated. An
# urgent ticket ships on its own PR to main, so its commit is not checked.
check_merges_on_tip() {
  local ib= tip= off= t= c=
  ib=$(integration_branch)
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib" 2>/dev/null) || return 0
  while IFS=' ' read -r t c; do
    [ -n "$t" ] || continue
    git -C "$MAIN" merge-base --is-ancestor "$c" "$tip" 2>/dev/null || off="$off #$t (${c:0:7})"
  done < <(get -r '. as $s | .plan.scope[] | tostring
      | select($s.tickets[.].status? == "merged" and ($s.tickets[.].urgent // false | not) and $s.tickets[.].merge_commit? != null)
      | "\(.) \($s.tickets[.].merge_commit)"')
  [ -z "$off" ] || refuse "not opening the end gate: the merge commit of$off is not on the tip of $ib; requeue the ticket or find where its merge went"
}

cmd_open() {
  [ $# -eq 1 ] || usage
  open_run "$1"
  local num= repo= title= url= dir=
  num=$(get -r '.end_gate.issue // empty')
  if [ -n "$num" ]; then echo "$num"; return 0; fi
  case "$(status_word)" in
    due) ;;
    removed) refuse "the Artisan removed the end gate at the plan step: approve the PR boundary with end-gate.sh approve" ;;
    *) refuse "the end gate is not due: tickets in scope are still to merge" ;;
  esac
  check_merges_on_tip
  # Any ci/<run-id>-* branch a merge gate on CI left behind (a crash mid-gate).
  "$SCRIPT_DIR/merge-gate.sh" sweep --prefix "ci/$RUN_ID-" --dir "$MAIN" >/dev/null 2>&1 || true
  repo=$(get -r .repo); title="End gate: run $RUN_ID"
  dir="$RUN_DIR/gates"; mkdir -p "$dir"
  # A subshell: a suite that cannot start exits, and open goes on; red shows in the packet and stops cut (#840).
  (suite_run) >&2 || true
  run_advisories
  packet >"$dir/end.md"
  num=$(gh issue list -R "$repo" --state open --limit 10000 --label review-gate --json number,title \
          | jq -r --arg t "$title" '[.[] | select(.title == $t)] | first | .number // empty')
  if [ -z "$num" ]; then
    url=$("$SCRIPT_DIR/tracker.sh" new-issue --kind gate -- -R "$repo" --title "$title" --label review-gate --body-file "$dir/end.md") \
      || die "could not open the end gate's issue"
    num=${url##*/}
  fi
  apply '
    if .end_gate.issue? != null then .
    else .end_gate = ((.end_gate // {}) + {status: "open", issue: $num, title: $title, opened_at: $now})
      | .decisions += [{id: ((.decisions | length) + 1), kind: "end-gate", gate: "end", issue: $num,
          question: "\($title) is #\($num): approve to cut the PRs to main, end the run and offer the retro.",
          status: "waiting", at: $now}]
      | event({event: "gate-opened", gate: "end", kind: "end", issue: $num}; $now) end' \
    --argjson num "$num" --arg title "$title"
  echo "$num"
}

# Reworks the end gate's own cards opened (#471) that haven't merged: "#n, #m".
open_reworks() {
  get -r "$STATE_JQ_DEFS"'. as $s
    | [(.review_gates // [])[] | select(.folded_into == "end") | (.reworks // [])[] | .ticket | tostring
       | select(. as $t | ($s.tickets[$t].status // "queued") as $st
                | ($st == "merged" or $st == "closed" or (out_of_run | index($st))) | not)]
    | unique | map("#" + .) | join(", ")'
}

# The deferred gates that hold approval. A deferred overrun gate doesn't
# (#614): its raise, cut or stop is already applied, so approve resolves it.
open_deferred() {
  get -r "$(state_deferred_gates_jq)"'| map(select(.kind != "overrun") | "\(.title) #\(.issue)") | join("; ")'
}

deferred_overruns() {
  get -r '(.overrun_gates // [])[] | select(.status == "deferred") | .issue // empty'
}

# The cards the Artisan kept at the run's gates (#426), for the kept-cards
# ticket: {kept: [{ticket, gate, question, choice, confidence, criterion,
# area}], left_out: N}. A card is kept when its gate was approved (a folded
# gate answered with the gate it folded into, one closed on the tracker, a
# deferred one answered at the end gate) and the Artisan didn't change it,
# make it a guardrail or send it to triage at any gate; those are counted in
# left_out. A card is its ticket and question, so a risk gate's card shown
# again at its slice gate is listed once, at the first gate that showed it.
KEPT_CARDS_JQ='
  def key($c): "\($c.ticket | tostring)\u0000\($c.question)";
  . as $s
  | (.review_gates // []) as $gs
  | ($gs | map({key: .id, value: .}) | from_entries) as $by_id
  | def link($g): if $g.issue then "#\($g.issue)"
      elif $g.folded_into == "end" then (if $s.end_gate.issue then "#\($s.end_gate.issue)" else "the end gate" end)
      elif $by_id[$g.folded_into // ""].issue then "#\($by_id[$g.folded_into].issue)"
      else $g.id end;
    ([$gs[] | . as $g
      | ([.decisions[]? | select(.outcome? == "change" or .guardrail_level != null) | .card]
         + [.triaged[]? | .card]) as $acted
      | (.cards // [])[] | select(.card as $n | $acted | index($n)) | key(.)] | unique) as $done
  | [$gs[] | select(.status == "approved") | . as $g
     | (.cards // [])[] | select(key(.) as $k | $done | index($k) | not)
     | {key: key(.), ticket: (.ticket | tostring), gate: link($g), question, choice,
        confidence: (.confidence // "provisional"), criterion: (.criterion // null)}]
  | reduce .[] as $c ([]; if any(.[]; .key == $c.key) then . else . + [$c] end)
  | map(del(.key)) as $kept
  | {kept: $kept, left_out: ($done | length)}
  | .kept |= map(. as $c | . + {area: (($s.plan.tickets[$c.ticket].areas // []) | join(", "))})'

# kept_cards_body run-id: the kept-cards ticket body, from KEPT_CARDS_JQ on stdin.
kept_cards_body() {
  jq -r --arg run "$1" '
    def cell: tostring | gsub("\\|"; "/") | gsub("\n"; " ");
    "> *Filed by the end gate of run \($run): an agent-filed review of kept decision cards, not yet triaged.*",
    "",
    "<!-- artisan-agent:kept-cards \($run) -->",
    "",
    "The decision cards the Artisan kept at this run'"'"'s gates, each listed once, grouped by the area of its ticket.",
    "",
    (.kept | group_by(.area == "") | map(group_by(.area)) | flatten(1)[]
      | "### \(if .[0].area == "" then "No area" else .[0].area end)", "",
        "| Ticket | Kept at | Question | Choice | Confidence | Criterion |", "|---|---|---|---|---|---|",
        (.[] | "| #\(.ticket) | \(.gate) | \(.question | cell) | \(.choice | cell) | \(.confidence) | \(.criterion // "-") |"),
        ""),
    (if .left_out > 0 then "\(.left_out) card\(if .left_out == 1 then " is" else "s are" end) left out: the Artisan already changed them, made them a guardrail or sent them to triage.", "" else empty end),
    "**To act on it**, in the Decision chat: name any card to change, and each named card becomes its own ticket for triage. Closing this ticket with nothing named keeps them all. It blocks nothing: not the end gate, the PRs to main or any ticket."'
}

# file_kept_cards: files the kept-cards ticket once per run (#426) and records
# it as end_gate.kept_cards with a kept-cards-filed event; nothing when no card
# was kept. Approve runs it, and finish again for one approve couldn't file.
# One already recorded, or already on the tracker (a crash between
# filing and recording), is reused. A failure warns and never holds approval.
KEPT_N=
file_kept_cards() {
  local cards= n= repo= title= url=
  KEPT_N=$(get -r '.end_gate.kept_cards.issue // empty')
  [ -z "$KEPT_N" ] || return 0
  cards=$(jq -c "$KEPT_CARDS_JQ" "$FILE") \
    || { echo "end-gate.sh: could not read the kept decision cards; file them by hand" >&2; return 0; }
  n=$(jq '.kept | length' <<<"$cards")
  [ "$n" -gt 0 ] || return 0
  repo=$(get -r .repo)
  title="Review kept decision cards: run $RUN_ID"
  # By title, whatever its labels: triage may have relabelled it already.
  KEPT_N=$(gh issue list -R "$repo" --state all --limit 10000 --json number,title 2>/dev/null \
    | jq -r --arg t "$title" '[.[] | select(.title == $t)] | first | .number // empty') || KEPT_N=
  if [ -z "$KEPT_N" ]; then
    url=$(kept_cards_body "$RUN_ID" <<<"$cards" \
      | "$SCRIPT_DIR/tracker.sh" new-issue --kind question -- -R "$repo" --title "$title" --label needs-triage --body-file -) \
      || { echo "end-gate.sh: could not file the kept decision cards' ticket; end-gate.sh finish tries again" >&2; return 0; }
    KEPT_N=${url##*/}
  fi
  apply '.end_gate = ((.end_gate // {}) + {kept_cards: {issue: $n, cards: $c, left_out: $l, at: $now}})
    | event({event: "kept-cards-filed", issue: $n, cards: $c, left_out: $l}; $now)' \
    --argjson n "$KEPT_N" --argjson c "$n" --argjson l "$(jq .left_out <<<"$cards")"
}

cmd_approve() {
  [ $# -ge 1 ] || usage
  open_run "$1"
  shift
  local by=Artisan why= set= changed=false st= b= issue= src= keep=false remote=false after= version=
  while [ $# -gt 0 ]; do
    case "$1" in
      --boundary) [ $# -ge 2 ] || usage; set=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      --changed) changed=true; shift ;;
      --keep-branches) keep=true; shift ;;
      --merge) [ "$after" = release ] || after=merge; shift ;;
      --release) after=release; shift ;;
      --version) [ $# -ge 2 ] || usage; version=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$set" in ""|slice|plan|ticket|run) ;; *) usage ;; esac
  [ -z "$version" ] || [ "$after" = release ] || usage
  st=$(status_word)
  [ "$st" = not-due ] || [ -z "$(open_deferred)" ] \
    || refuse "deferred gates are still waiting here; answer each first: $(open_deferred)"
  # A rework opened from a card at this gate (gate.sh change, #471) is built and merged first.
  [ "$st" = not-due ] || [ -z "$(open_reworks)" ] \
    || refuse "reworks opened at this gate are still to merge: $(open_reworks). Approve once they have merged"
  [ "$st" = not-due ] || [ -z "$(open_miss_reworks)" ] \
    || refuse "reworks for misses the full suite caught are still to merge: $(open_miss_reworks). Approve once they have merged"
  # Nothing an open decision touches reaches main before it is ruled on.
  [ "$st" = not-due ] || need_ruled "The end gate can't be approved"
  # No PR is cut while a Human check is open, unless it is deferred past the run.
  [ "$st" = not-due ] || [ -z "$(open_checks)" ] \
    || state_die 22 "end-gate.sh: Human checks are still open: $(open_checks). Answer each (gate.sh check $RUN_DIR <n> pass|fail --why W) or defer it past the run (end-gate.sh defer-check $RUN_DIR <n> --why W)"
  case "$st" in
    open|removed) ;;
    due) refuse "open the end gate first (end-gate.sh open)" ;;
    approved|ended) refuse "the end gate is already $st" ;;
    *) refuse "the end gate is not due: tickets in scope are still to merge" ;;
  esac
  [ "$after" != release ] || [ -n "$(release_command)" ] \
    || refuse "the project has no release step (config end_gate.release_command): approve --merge merges without one"
  b=$(default_boundary)
  if [ -n "$set" ]; then
    src=approved
    b=$(jq -nc --arg v "$set" --arg by "$by" --argjson g "${b:-null}" \
      '{value: $v, source: "approved", by: $by, proposed: ($g.value // "slice")}')
  elif [ -n "$b" ]; then
    src=$(jq -r .source <<<"$b")
  else
    refuse "no pr-boundaries guardrail is recorded: the boundary is the Artisan's to approve. Proposed: one PR per slice (--boundary slice|plan|ticket|run)"
  fi
  [ -z "$version" ] || release_bumps \
    || refuse "--version needs end_gate.release_version_file and release_changelog: the end gate writes no bump"
  # The bump and entry the release will tag (#913), before anything is cut.
  if [ "$after" = release ] && release_bumps; then
    local made=
    made=$(get -r '.end_gate.release.commit // empty')
    [ -z "$made" ] || [ -z "$version" ] || [ "$version" = "$(get -r '.end_gate.release.version')" ] \
      || refuse "$(get -r '.end_gate.release.version') is already committed to $(integration_branch) (${made:0:7}): approve it, or reset the branch first"
    if [ -z "$made" ] || ! git -C "$MAIN" merge-base --is-ancestor "$made" "$(suite_tip)"; then
      version=$(release_wanted "$version") || exit $?
      release_commit "$version"
    fi
  fi
  # Only an open gate's packet put the branches in front of the Artisan.
  [ "$st" != open ] || [ "$keep" = true ] || remote=true
  # Before the approval is recorded, so a rerun after a crash files it then.
  file_kept_cards
  issue=$(get -r '.end_gate.issue // empty')
  apply '
    .end_gate = ((.end_gate // {}) + {status: "approved", approved_at: $now, by: $by, boundary: ($b | del(.proposed)), remote_cleanup: {approved: $remote}}
      + (if $after == "" then {} else {after: $after} end))
    | decide((.decisions | map(select(.kind == "end-gate" and .status == "waiting")) | first | .id // -1);
        {choice: "approve", by: $by, job: 13, changed: $changed} + (if $why == "" then {} else {why: $why} end); $now)
    | (if $src == "approved" then
         .decisions += [{id: ((.decisions | length) + 1), kind: "pr-boundary", gate: "end",
           question: "How are the PRs to main cut?", status: "decided", at: $now, decided_at: $now,
           choice: $b.value, by: $by, job: 17, changed: ($b.value != $b.proposed)}
           + (if $why == "" then {} else {why: $why} end)]
       else . end)
    | event({event: "end-gate-approved", by: $by, boundary: $b.value, source: $src, changed: $changed}; $now)
    | answer_folded("end"; "approved"; $by; $changed; $now)' \
    --arg by "$by" --arg why "$why" --argjson changed "$changed" --argjson b "$b" --arg src "$src" --argjson remote "$remote" --arg after "$after"
  local o=
  for o in $(deferred_overruns); do
    "$SCRIPT_DIR/gate-action.sh" approve "$RUN_DIR" "$o" --by "$by" >/dev/null \
      || die "approved, but could not resolve overrun gate #$o: gate-action.sh approve $RUN_DIR $o"
  done
  if [ -n "$issue" ]; then
    gh issue close "$issue" -R "$(get -r .repo)" --comment "Approved by $by. PRs to main: one per $(jq -r .value <<<"$b") ($src$([ "$src" != guardrail ] || printf ', %s level' "$(jq -r .level <<<"$b")")).$([ -n "$why" ] && printf ' Why: %s' "$why")" >/dev/null \
      || die "approved in the state file, but could not close #$issue"
  fi
  [ -z "$KEPT_N" ] || echo "kept decision cards: #$KEPT_N for the Decision chat to review (needs-triage; it blocks nothing)"
  echo "approved: PRs one per $(jq -r .value <<<"$b"); next: end-gate.sh prs, then write each body with upstream pr and end-gate.sh cut"
}

# pr_unmerged_through <n>: the URLs of the cut PRs 1..n that are not merged yet,
# space-separated (empty when all are). A stacked PR merges into its base, so a
# PR counts as shipped to the default branch only once every PR under it has
# merged too. Fails when a PR's state can't be read.
pr_unmerged_through() {
  local n="$1" i= u= st= out= repo=
  repo=$(get -r .repo)
  for ((i = 1; i <= n; i++)); do
    u=$(get -r --argjson n "$i" '[(.end_gate.prs // [])[] | select(.n == $n) | .url] | first // empty')
    [ -n "$u" ] || return 1
    st=$(gh pr view "${u##*/}" -R "$repo" --json state -q .state 2>/dev/null) || return 1
    [ "$st" = MERGED ] || out="$out${out:+ }$u"
  done
  printf '%s\n' "$out"
}

# retire_designs: design.sh retire for each open design a ticket in scope names
# ("Design: #<n>" at the start of a line in its body), and no other (#335). Its
# merge is the last PR that carries one of the design's tickets, and a design
# is retired only once that PR has merged (#396); one whose PR hasn't is left
# alone and named in $waiting. Safe to run again: a design already retired has
# a closed ticket and is skipped.
retire_designs() {
  local repo= t= body= d= dj= slug= plan= pr= url= pairs= seen=" " rc=0 unmerged= last= groups= mine= out=
  waiting=
  repo=$(get -r .repo)
  groups=$(pr_groups "$(get -r '.end_gate.boundary.value')")
  plan=$(jq -c .prs <<<"$groups")
  for t in $(get -r '.plan.scope[]'); do
    body=$(gh issue view "$t" -R "$repo" --json body --jq .body 2>/dev/null) || { echo "end-gate.sh: could not read #$t to look for its design" >&2; rc=1; continue; }
    for d in $(printf '%s\n' "$body" | sed -nE 's/^[Dd]esign: #([0-9]+).*$/\1/p'); do
      pairs="$pairs$d:$t "
    done
  done
  for d in $(printf '%s\n' $pairs | cut -d: -f1 | sort -un); do
    case "$seen" in *" $d "*) continue ;; esac
    seen="$seen$d "
    dj=$(gh issue view "$d" -R "$repo" --json labels,state,body 2>/dev/null) || { echo "end-gate.sh: could not read design #$d" >&2; rc=1; continue; }
    jq -e 'any(.labels[]; .name == "design") and (.state | ascii_downcase) == "open"' <<<"$dj" >/dev/null || continue
    slug=$(jq -r .body <<<"$dj" | sed -nE 's/^- \*\*Feature branch:\*\* `feature\/([^`]+)`.*$/\1/p' | head -1)
    [ -n "$slug" ] || { echo "end-gate.sh: design #$d records no feature branch" >&2; rc=1; continue; }
    url=; last=
    for t in $(printf '%s\n' $pairs | sed -n "s/^$d://p"); do
      pr=$(jq -r --arg t "$t" '[.[] | select(.tickets | index($t))] | last | .n // empty' <<<"$plan")
      [ -z "$pr" ] || [ -n "$last" -a "$pr" -le "${last:-0}" ] || last=$pr
    done
    [ -z "$last" ] || { pr=$last; url=$(get -r --argjson n "$pr" '[(.end_gate.prs // [])[] | select(.n == $n) | .url] | first // empty'); }
    if [ -z "$url" ] && { [ "${outside:-0}" -eq 1 ] || [ "$(get '.end_gate.merged_outside != null')" = true ]; }; then
      # The whole branch merged as one PR outside end-gate.sh cut (#364): that PR carries every ticket.
      # finish found it before recording it; a rerun reads the record.
      url=$(get -r '.end_gate.merged_outside.url // empty')
      [ -n "$url" ] || url=${OUT_URL:-}
      [ -n "$url" ] || { echo "end-gate.sh: design #$d is not retired: the PR that merged the run was not found; retire it with design.sh retire" >&2; continue; }
      (cd "$MAIN" && "$SCRIPT_DIR/../skills/design/scripts/design.sh" retire --design "$slug" --ticket "$d" --merge "$url") >&2 \
        || { echo "end-gate.sh: could not retire design #$d" >&2; rc=1; }
      continue
    fi
    if [ -z "$url" ] && [ -z "$last" ]; then
      # Every ticket of the design was left out as already on main (#363): no
      # PR of this run carries it, and the one that merged it isn't known.
      mine=$(printf '%s\n' $pairs | sed -n "s/^$d://p" | jq -Rsc 'split("\n") | map(select(. != ""))')
      out=$(jq -r --argjson m "$mine" '[.left_out[].tickets[]] as $lo
        | if all($m[]; . as $t | $lo | index($t) != null) then $m | map("#" + .) | join(", ") else "" end' <<<"$groups")
      if [ -n "$out" ]; then
        echo "end-gate.sh: design #$d is not retired: its tickets ($out) reached main outside this run's PRs; retire it with design.sh retire --merge <the PR that merged them>" >&2
        continue
      fi
    fi
    [ -n "$url" ] || { echo "end-gate.sh: no cut PR carries a ticket of design #$d" >&2; rc=1; continue; }
    # Cutting a PR isn't shipping it: retire once the PR, and every PR under it
    # in the stack, has merged (#396). Until then the design is waiting.
    unmerged=$(pr_unmerged_through "$pr") || { echo "end-gate.sh: could not read the PRs carrying design #$d" >&2; rc=1; continue; }
    if [ -n "$unmerged" ]; then
      echo "end-gate.sh: design #$d is waiting on the merge of $unmerged; run end-gate.sh finish again once it has merged" >&2
      waiting="$waiting #$d"
      continue
    fi
    (cd "$MAIN" && "$SCRIPT_DIR/../skills/design/scripts/design.sh" retire --design "$slug" --ticket "$d" --merge "$url") >&2 \
      || { echo "end-gate.sh: could not retire design #$d" >&2; rc=1; }
  done
  return "$rc"
}

# outside_merge: the integration branch's tip is already on the default branch
# (the Artisan merged the whole branch as one PR, #364). Sets $OUT_TIP and
# $OUT_REF; on success $OUT_URL (the merging PR's URL, empty when none is
# found); on failure $OUT_MISSING, the merges the default branch lacks.
outside_merge() {
  local ib= base= ref= t= c= merges=
  OUT_URL= OUT_MISSING=
  ib=$(integration_branch); base=$(main_branch); ref=$base
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
    git -C "$MAIN" fetch -q origin "$base" >&2 || die "could not fetch origin $base"
    ref="origin/$base"
  fi
  OUT_REF=$ref
  OUT_TIP=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib^{commit}" 2>/dev/null) || OUT_TIP=
  if [ -n "$OUT_TIP" ] && git -C "$MAIN" merge-base --is-ancestor "$OUT_TIP" "$ref" 2>/dev/null; then
    OUT_URL=$(gh pr list -R "$(get -r .repo)" --state merged --search "$OUT_TIP" --json number,url -q '.[0].url // ""' 2>/dev/null || true)
    return 0
  fi
  merges=$(get -r '(.integration.merges // [])[] | "\(.ticket) \(.commit)"')
  while read -r t c; do
    [ -n "$t" ] || continue
    git -C "$MAIN" merge-base --is-ancestor "$c" "$ref" 2>/dev/null || OUT_MISSING="$OUT_MISSING${OUT_MISSING:+, }#$t (${c:0:7})"
  done <<EOF2
$merges
EOF2
  [ -n "$OUT_MISSING" ] || OUT_MISSING="the integration branch's tip ${OUT_TIP:0:7}"
  return 1
}

# auto_merge_on: the project's end_gate.auto_merge is true (#393). An invalid
# value stops finish rather than reading as off.
auto_merge_on() {
  local f="$MAIN/.artisan-agent/config.yml" v=
  [ -f "$f" ] || return 1
  v=$("$SCRIPT_DIR/config.sh" get end_gate.auto_merge --file "$f") || die "could not read end_gate.auto_merge from $f"
  [ "$v" = true ]
}

# merge_stack: with end_gate.auto_merge on, merges the cut PRs in stack order
# as stack_steps prints them (#271): each PR not merged yet is retargeted to the
# default branch (the PR under it has merged by then), then merged with a
# merge commit and its branch kept, since deleting it would close the PR
# stacked on it. The merged branches go once the whole stack is in, all but
# the integration branch. The first merge that fails stops it there: an
# auto-merge-stopped event, the PR and gh's reason, exit 1, and the PRs after
# it left as they are. Safe to run again: merged PRs are skipped.
merge_stack() { # [deadline]: with one, each PR's checks must pass first (#861)
  local deadline=${1:-} repo= main= ib= n= i= u= st= err= b= merged= sha=
  repo=$(get -r .repo); main=$(main_branch); ib=$(integration_branch)
  n=$(get '(.end_gate.prs // []) | length')
  for ((i = 1; i <= n; i++)); do
    u=$(get -r --argjson n "$i" '[(.end_gate.prs // [])[] | select(.n == $n) | .url] | first // empty')
    [ -n "$u" ] || die "PR $i of the stack has no URL recorded"
    st=$(gh pr view "${u##*/}" -R "$repo" --json state -q .state 2>&1) || stop_merge "$i" "$u" "could not read its state: $st"
    [ "$st" != MERGED ] || continue
    if [ "$i" -gt 1 ]; then
      err=$(gh pr edit "$u" -R "$repo" --base "$main" 2>&1 >/dev/null) || stop_merge "$i" "$u" "could not retarget it to $main: $err"
    fi
    sha=
    [ -z "$deadline" ] || wait_for_checks "$i" "$u" "$deadline"
    # --match-head-commit: the commit merged is the one whose checks passed.
    err=$(gh pr merge "$u" -R "$repo" --merge ${sha:+--match-head-commit "$sha"} 2>&1 >/dev/null) || stop_merge "$i" "$u" "$err"
    merged="$merged $u"
  done
  for b in $(get -r '(.end_gate.prs // [])[].branch'); do
    [ "$b" != "$ib" ] || continue
    gh api --method DELETE "repos/$repo/git/refs/heads/$b" >/dev/null 2>&1 \
      || echo "end-gate.sh: could not delete the merged branch $b; delete it by hand" >&2
  done
  apply 'event({event: "auto-merged", prs: ((.end_gate.prs // []) | map(.url))}; $now)'
  echo "Merged the stack into $main ($([ -n "$deadline" ] && echo "approve and merge" || echo end_gate.auto_merge)):${merged:- every PR had merged already}."
}

stop_merge() { # n url why
  apply 'event({event: "auto-merge-stopped", n: $n, url: $url, why: $why}; $now)' \
    --argjson n "$1" --arg url "$2" --arg why "$3"
  [ -z "$U" ] || die "the merge of #$U's PR ($2) stopped: $3. Fix that and run lever.sh fast-track-finish again"
  die "auto-merge stopped at PR $1 ($2): $3. The PRs after it are left open and the run has not ended; fix that and run end-gate.sh finish again, or merge the rest by hand"
}

# wait_for_checks <n> <url> <deadline>: returns once every check on the PR's
# head has passed (or was skipped) and no workflow run on that commit is still
# going, since a job that waits on another has no check yet, and not before the
# grace period, since a check can register late; sets merge_stack's
# sha. A failed or cancelled check stops the merge. So does a project with
# workflows where none reports within the grace period. Still pending at the
# deadline exits 19: nothing is merged, and finish again waits on.
wait_for_checks() {
  local n=$1 u=$2 deadline=$3 repo= out= bad= going= waiting=
  local poll=${ARTISAN_CHECK_POLL_SECONDS:-30} grace=${ARTISAN_CHECK_GRACE_SECONDS:-120} start=$SECONDS err="$RUN_DIR/pr-checks.err"
  repo=$(get -r .repo)
  while :; do
    sha=$(gh pr view "${u##*/}" -R "$repo" --json headRefOid -q .headRefOid 2>/dev/null) || sha=
    # Its exit status says pending or failed too, so only the JSON is read.
    out=$(gh pr checks "${u##*/}" -R "$repo" --json name,bucket 2>"$err") || true
    # Only gh's own "no checks" is an empty list; a call that failed read nothing.
    if ! jq -e 'type == "array"' <<<"$out" >/dev/null 2>&1; then
      if grep -q "no checks reported" "$err"; then out='[]'; else out='[]'; sha=; fi
    fi
    bad=$(jq -r '[.[] | select(.bucket == "fail" or .bucket == "cancel") | .name] | join(", ")' <<<"$out")
    [ -z "$bad" ] || stop_merge "$n" "$u" "checks did not pass: $bad"
    going=
    [ -z "$sha" ] || going=$(gh run list -R "$repo" --commit "$sha" --limit 100 --json status -q '[.[] | select(.status != "completed")] | length' 2>/dev/null) || going=
    waiting=$(jq '[.[] | select(.bucket != "pass" and .bucket != "skipping")] | length' <<<"$out")
    # Not before the grace period: a check can register after another passed.
    if [ -n "$sha" ] && [ "$going" = 0 ] && [ "$waiting" -eq 0 ] && [ $((SECONDS - start)) -ge "$grace" ]; then
      [ "$(jq length <<<"$out")" -eq 0 ] || return 0
      compgen -G "$MAIN/.github/workflows/*.y*ml" >/dev/null || return 0
      stop_merge "$n" "$u" "no check was reported on it, though the project has workflows (when none is expected, merge it by hand and run finish again)"
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "end-gate.sh: PR $n ($u): checks are still running; nothing more is merged. Run $([ -n "$U" ] && echo "lever.sh fast-track-finish" || echo "end-gate.sh finish") again to wait on" >&2
      exit 19
    fi
    sleep "$poll"
  done
}

# release_run: the project's release command, which tags and publishes, in a
# fresh worktree of the default branch as merged. Once it has succeeded it is
# not run again.
release_run() {
  # An urgent ticket's release is recorded on its own gate, so the run's still runs.
  local cmd= ref= wt= rc=0 sha= key=.end_gate.released
  [ -z "$U" ] || key=".urgent_gates[\"$U\"].released"
  [ -z "$(get -r "$key.at // empty")" ] || return 0
  cmd=$(release_command)
  [ -n "$cmd" ] || die "the release was approved but end_gate.release_command is no longer set"
  ref=$(main_branch)
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
    git -C "$MAIN" fetch -q origin "$ref" >&2 || die "could not fetch origin $ref"
    ref="origin/$ref"
  fi
  wt="$RUN_DIR/release-worktree"
  git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || true
  git -C "$MAIN" worktree add -q --detach "$wt" "$ref" >&2 || die "could not check out $ref to release it"
  sha=$(git -C "$wt" rev-parse HEAD)
  # Not a suite or check, so not at suite priority.
  (cd "$wt" && bash -eo pipefail -c "$cmd") >&2 || rc=$?
  git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || true
  if [ "$rc" -ne 0 ]; then
    apply 'event({event: "release-failed", commit: $sha, exit: $rc}; $now)' --arg sha "$sha" --argjson rc "$rc"
    die "the release command failed (exit $rc) at ${sha:0:7}; the PRs are merged and the run has not ended. Fix it and run $([ -n "$U" ] && echo "lever.sh fast-track-finish" || echo "end-gate.sh finish") again"
  fi
  apply "$key"' = {commit: $sha, at: $now} | event({event: "released", commit: $sha}; $now)' --arg sha "$sha"
  echo "Released ${sha:0:7} with end_gate.release_command."
}

# The tidy sweep (#427): once the run's PRs have merged, fast-forward the main
# checkout and remove the run's worktrees. Says why when it does nothing; a
# failure never fails finish.
tidy_run() {
  "$SCRIPT_DIR/tidy.sh" "$RUN_DIR" || echo "end-gate.sh: the tidy sweep failed; run tidy.sh $RUN_DIR" >&2
}

# The run has ended: drop the state lock the chat held, so a chat that stays
# open does not block the next run. Only the writer's own lock, or a dead
# holder's; a live holder that is someone else keeps it (state_unlock).
release_lock() {
  state_unlock "$RUN_DIR" "$(state_writer_pid)" || echo "end-gate.sh: the run's state lock is held by another process; run-lock.sh check treats it as stale now the run has ended" >&2
}

# A run whose state went to runs/<id> says there that it ended (#611), so no
# later lock check waits on it; tidy.sh deletes it once the PRs have merged.
end_snapshot() {
  git -C "$MAIN" ls-remote --exit-code origin "refs/heads/runs/$RUN_ID" >/dev/null 2>&1 || return 0
  "$SCRIPT_DIR/move.sh" snapshot "$RUN_DIR" >/dev/null \
    || echo "end-gate.sh: could not mark runs/$RUN_ID ended on origin; tidy.sh deletes it once the PRs have merged, if its deletion was approved" >&2
}

cmd_finish() {
  [ $# -ge 1 ] || usage
  open_run "$1"
  shift
  local want= have= repo= t= bad=0 done_list= outside=0 via= auto=0 after= minutes=60
  while [ $# -gt 0 ]; do
    case "$1" in
      --timeout-minutes) [ $# -ge 2 ] || usage; minutes=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$minutes" in ''|*[!0-9]*) usage ;; esac
  # A rerun after the run ended retires the designs whose PRs have merged since (#396).
  if [ "$(status_word)" = ended ]; then
    waiting=
    retire_designs || die "some designs are not retired; fix that and run end-gate.sh finish again"
    if [ -n "$waiting" ]; then echo "Run $RUN_ID has ended; designs still waiting on their PR's merge:$waiting."
    else echo "Run $RUN_ID has ended; every design it ships is retired."; fi
    release_lock   # the chat may have taken it back since (#454)
    end_snapshot   # again, in case the first push of it failed
    tidy_run
    return 0
  fi
  [ "$(status_word)" = approved ] || refuse "the run ends after the end gate's approval and its PRs"
  want=$(pr_plan "$(get -r '.end_gate.boundary.value')" | jq length)
  have=$(get '(.end_gate.prs // []) | length')
  # No PR cut at all: the branch may have reached main as one PR (#364), even
  # when that leaves no PR to cut (#363).
  if [ "$have" -lt "$want" ] || [ "$have" -eq 0 ]; then
    if outside_merge; then outside=1
    elif [ "$have" -lt "$want" ]; then refuse "$have of $want PRs cut; cut the rest first (end-gate.sh prs). The integration branch is not on $OUT_REF either; merges missing from it: $OUT_MISSING"
    fi
  fi
  after=$(get -r '.end_gate.after // empty')
  if [ "$outside" -eq 0 ] && [ "$have" -gt 0 ]; then
    if [ -n "$after" ]; then merge_stack $((SECONDS + minutes * 60)); auto=1
    elif auto_merge_on; then merge_stack; auto=1; fi
  fi
  [ "$after" != release ] || release_run
  repo=$(get -r .repo)
  waiting=
  retire_designs || die "some designs are not retired; fix that and run end-gate.sh finish again"
  for t in $(get -r '.plan.scope[]'); do
    if gh issue edit "$t" -R "$repo" --remove-label in-run >/dev/null 2>&1; then done_list="$done_list #$t"
    else echo "end-gate.sh: could not remove in-run from #$t" >&2; bad=1; fi
  done
  [ "$bad" -eq 0 ] || die "some in-run labels are still on; run end-gate.sh finish again"
  if [ "$outside" -eq 1 ]; then
    apply '.end_gate.status = "ended" | .end_gate.ended_at = $now
      | .end_gate.merged_outside = {url: (if $url == "" then null else $url end), tip: $tip, into: $ref}
      | event({event: "run-ended", prs: (((.end_gate.prs // []) | map(.url)) + (if $url == "" then [] else [$url] end))}; $now)' \
      --arg url "$OUT_URL" --arg tip "$OUT_TIP" --arg ref "$OUT_REF"
    via=${OUT_URL:-a PR that could not be found}
    echo "Run $RUN_ID ended: its integration branch was already on $(main_branch), through $via; in-run removed from$done_list."
  else
    apply '.end_gate.status = "ended" | .end_gate.ended_at = $now
      | event({event: "run-ended", prs: ((.end_gate.prs // []) | map(.url))}; $now)'
    echo "Run $RUN_ID ended: $have PR(s) to $(main_branch); in-run removed from$done_list."
  fi
  release_lock   # an ended run holds no lock (#454)
  end_snapshot
  [ -z "$waiting" ] || echo "Designs waiting on their PR's merge (run end-gate.sh finish $RUN_DIR again after it merges):$waiting."
  [ "$outside" -eq 1 ] || [ "$auto" -eq 1 ] || stack_steps "$(get -c '.end_gate.prs // []')"
  file_kept_cards   # files it now if approving couldn't
  [ -z "$KEPT_N" ] || echo "Kept decision cards: #$KEPT_N, for review in the Decision chat."
  # For the run summary: what the merge gates cost (#199).
  echo
  python3 -I "$SCRIPT_DIR/../skills/retro/scripts/retro.py" gate-costs "$FILE" \
    || echo "end-gate.sh: could not total the merge gates' costs" >&2
  echo
  tidy_run
  echo "Next: offer the retro, /artisan-agent:retro."
}

# ------------------------------------------------------------ urgent ticket

# An urgent ticket (lever.sh urgent) ships through its own end gate and PR,
# scoped to that one ticket and based on main, with the same packet, PR body
# (upstream `pr`) and cut as the run's. Its gate lives in urgent_gates.<t>.

urgent_args() { # run-dir ticket: opens the run, sets U
  [ $# -ge 2 ] || usage
  open_run "$1"
  U=$2
  [ "$(get --arg t "$U" '.tickets[$t].urgent // false')" = true ] || refuse "#$U is not an urgent ticket (lever.sh urgent)"
}
U=
ugate() { get -r --arg t "$U" "$1" ; }
ustatus() { ugate '.urgent_gates[$t].status // ""'; }

cmd_urgent_packet() {
  urgent_args "$@"
  local tmp= real=
  tmp=$(mktemp "${TMPDIR:-/tmp}/urgent-packet.XXXXXX")
  jq --arg t "$U" '.plan.scope = [$t] | .plan.gates = [] | .plan.route = "" | .end_gate = {}' "$FILE" >"$tmp"
  real=$FILE; FILE=$tmp; URGENT=$U
  packet || { FILE=$real; URGENT=; rm -f "$tmp"; return 1; }
  FILE=$real; URGENT=; rm -f "$tmp"
}

cmd_urgent_open() {
  urgent_args "$@"
  local num= repo= title= url= dir= st= tip=
  num=$(ugate '.urgent_gates[$t].issue // empty')
  if [ -n "$num" ]; then echo "$num"; return 0; fi
  st=$(get --arg t "$U" '.tickets[$t].status')
  [ "$st" = returned ] || refuse "#$U is $st: its end gate opens once its work has returned and been verified"
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$(get --arg t "$U" '.tickets[$t].branch')") || die "no branch for #$U"
  [ "$(get --arg t "$U" --arg tip "$tip" '.tickets[$t].evidence | if . != null and .verdict == "pass" and .commit == $tip then "pass" else "" end')" = pass ] \
    || refuse "#$U has no passing verdict at $tip: run verify.sh start, then verify.sh judge"
  repo=$(get -r .repo); title="End gate: urgent #$U (run $RUN_ID)"
  dir="$RUN_DIR/gates"; mkdir -p "$dir"
  cmd_urgent_packet "$RUN_DIR" "$U" >"$dir/urgent-$U.md"
  num=$(gh issue list -R "$repo" --state open --limit 10000 --label review-gate --json number,title \
          | jq -r --arg t "$title" '[.[] | select(.title == $t)] | first | .number // empty')
  if [ -z "$num" ]; then
    url=$("$SCRIPT_DIR/tracker.sh" new-issue --kind gate -- -R "$repo" --title "$title" --label review-gate --body-file "$dir/urgent-$U.md") \
      || die "could not open the urgent end gate's issue"
    num=${url##*/}
  fi
  apply '
    .urgent_gates = ((.urgent_gates // {}) | .[$t] = {status: "open", issue: $num, title: $title, opened_at: $now})
    | .decisions += [{id: ((.decisions | length) + 1), kind: "end-gate", gate: "urgent-\($t)", issue: $num,
        question: "\($title) is #\($num): approve to cut its PR to main.", status: "waiting", at: $now}]
    | event({event: "gate-opened", gate: "urgent-\($t)", kind: "end", issue: $num}; $now)' \
    --arg t "$U" --argjson num "$num" --arg title "$title"
  echo "$num"
}

cmd_urgent_approve() {
  urgent_args "$@"
  shift 2
  local by=Artisan why= issue=
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$(ustatus)" in
    open) ;;
    "") refuse "open #$U's end gate first (end-gate.sh urgent-open)" ;;
    *) refuse "#$U's end gate is already $(ustatus)" ;;
  esac
  issue=$(ugate '.urgent_gates[$t].issue // empty')
  apply '
    .urgent_gates[$t] += {status: "approved", approved_at: $now, by: $by}
    | decide((.decisions | map(select(.kind == "end-gate" and .gate == "urgent-\($t)" and .status == "waiting")) | first | .id // -1);
        {choice: "approve", by: $by, job: 13, changed: false} + (if $why == "" then {} else {why: $why} end); $now)
    | event({event: "end-gate-approved", gate: "urgent-\($t)", by: $by}; $now)' \
    --arg t "$U" --arg by "$by" --arg why "$why"
  if [ -n "$issue" ]; then
    gh issue close "$issue" -R "$(get -r .repo)" --comment "Approved by $by. PR to $(main_branch): #$U alone.$([ -n "$why" ] && printf ' Why: %s' "$why")" >/dev/null \
      || die "approved in the state file, but could not close #$issue"
  fi
  echo "approved: #$U ships on its own PR to $(main_branch); next: write its body with upstream pr, then end-gate.sh urgent-cut"
}

cmd_urgent_cut() {
  urgent_args "$@"
  shift 2
  local body= title= url= branch= base= repo= tip=
  while [ $# -gt 0 ]; do
    case "$1" in
      --body-file) [ $# -ge 2 ] || usage; body=$2; shift 2 ;;
      --title) [ $# -ge 2 ] || usage; title=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$body" ] || usage
  case "$(ustatus)" in
    approved | ended) ;;
    *) refuse "the PR waits for #$U's end gate approval (end-gate.sh urgent-approve)" ;;
  esac
  url=$(ugate '.urgent_gates[$t].pr.url // empty')
  if [ -n "$url" ]; then echo "$url"; return 0; fi
  [ -f "$body" ] || die "no body file at $body"
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$(get --arg t "$U" '.tickets[$t].branch')") || die "no branch for #$U"
  branch="pr/$RUN_ID/urgent-$U"; base=$(main_branch); repo=$(get -r .repo)
  git -C "$MAIN" branch -f "$branch" "$tip" >/dev/null || die "could not create $branch"
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
    git -C "$MAIN" push -q origin "$branch:refs/heads/$branch" >&2 || die "could not push $branch"
  fi
  [ -n "$title" ] || title="Urgent #$U: $(get -r --arg t "$U" '.plan.tickets[$t].title // "untitled"')"
  url=$(gh pr create -R "$repo" --base "$base" --head "$branch" --title "$title" --body-file "$body") \
    || die "could not open the PR for $branch (the branch is kept)"
  url=$(printf '%s\n' "$url" | tail -1)
  apply '.urgent_gates[$t].pr = {url: $url, branch: $branch, base: $base, at: $now}
    | event({event: "pr-cut", gate: "urgent-\($t)", branch: $branch, base: $base, tickets: [$t], url: $url}; $now)' \
    --arg t "$U" --arg url "$url" --arg branch "$branch" --arg base "$base"
  echo "$url"
}

# A fast-tracked urgent ticket (#911): once approved, its PR is merged when
# every check on it has passed, then end_gate.release_command runs, if recorded.
cmd_urgent_merge() {
  urgent_args "$@"
  shift 2
  local minutes=30 url= repo= state= sha= err=
  while [ $# -gt 0 ]; do
    case "$1" in
      --timeout-minutes) [ $# -ge 2 ] || usage; minutes=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  state_is_uint "$minutes" || usage
  case "$(ustatus)" in
    approved | ended) ;;
    *) refuse "#$U's end gate is not approved" ;;
  esac
  url=$(ugate '.urgent_gates[$t].pr.url // empty')
  [ -n "$url" ] || refuse "cut #$U's PR first (end-gate.sh urgent-cut)"
  repo=$(get -r .repo)
  state=$(gh pr view "${url##*/}" -R "$repo" --json state -q .state) || die "could not read $url"
  if [ "$state" != MERGED ]; then
    wait_for_checks 1 "$url" $((SECONDS + minutes * 60))
    err=$(gh pr merge "$url" -R "$repo" --merge ${sha:+--match-head-commit "$sha"} 2>&1 >/dev/null) || stop_merge 1 "$url" "$err"
    echo "Merged $url."
  fi
  [ -z "$(release_command)" ] || release_run
  # Last, so wave.sh status stays at "merge" while the release has not run.
  apply '.urgent_gates[$t].merged_at //= $now' --arg t "$U"
}

# Once the urgent PR is merged: main comes into the integration branch, the
# full suite runs there, and the ticket is merged for the run (it is on main).
cmd_urgent_finish() {
  urgent_args "$@"
  local url= num= state= oid= wt= ib= pre= suite= log= ref= base= sha= paths= repo=
  case "$(ustatus)" in
    ended) echo "#$U already shipped and synced"; return 0 ;;
    approved) ;;
    *) refuse "#$U's end gate is not approved" ;;
  esac
  url=$(ugate '.urgent_gates[$t].pr.url // empty')
  [ -n "$url" ] || refuse "cut #$U's PR first (end-gate.sh urgent-cut)"
  num=${url##*/}; repo=$(get -r .repo)
  state=$(gh pr view "$num" -R "$repo" --json state -q .state) || die "could not read $url"
  [ "$state" = MERGED ] || refuse "$url is $state: merge it first; main joins the integration branch after"
  oid=$(gh pr view "$num" -R "$repo" --json mergeCommit -q '.mergeCommit.oid // ""' 2>/dev/null || true)
  # A resolved main merge is gating (wave.sh resolved): finish it there.
  [ "$(get -r --arg t "$U" '.merge_gate.ticket // ""')" != "$U" ] \
    || state_die 20 "end-gate.sh: main's merge into the integration branch is in its merge gate; run wave.sh merge $RUN_DIR $U to wait on it"
  wt=$(integration_worktree); ib=$(integration_branch); base=$(main_branch)
  suite=$(get -r '.plan.suite_command // ""')
  [ -n "$suite" ] || die "the plan has no suite_command; the full suite must run after main joins the integration branch"
  priority_init || exit 1
  [ -z "$(git -C "$wt" status --porcelain)" ] || die "the integration worktree $wt has uncommitted changes"
  ref=$base
  if git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
    git -C "$MAIN" fetch -q origin "$base" >&2 || die "could not fetch origin $base"
    ref="origin/$base"
  fi
  pre=$(git -C "$wt" rev-parse "refs/heads/$ib")
  integration_at "$wt" "$pre"
  # Merged and gated off the branch: it moves only when the suite is green (#788).
  integration_detach "$wt"
  if ! git -C "$wt" -c user.name="${GIT_AUTHOR_NAME:-Artisan-Agent}" -c user.email="${GIT_AUTHOR_EMAIL:-artisan-agent@localhost}" \
       merge --no-edit -m "Merge $base into $ib (urgent #$U shipped)" "$ref" >/dev/null 2>&1; then
    local pjson= head=
    pjson=$(git -C "$wt" diff -z --name-only --diff-filter=U | jq -Rs 'split("\u0000")[:-1]')
    paths=$(jq -r 'join(" ")' <<<"$pjson")
    if [ "$(get --arg t "$U" '.tickets[$t].resolve != null')" = true ] || [ -z "$paths" ]; then
      integration_abort "$wt" "$pre"
      queue_sync_decision "$U" "merging $ref into $ib conflicts in ${paths:-unknown paths}; $([ -n "$paths" ] && echo "its one /artisan-agent:resolve-conflicts try is used" || echo "it failed with no conflicted paths to resolve")"
      refuse "merging $ref into $ib failed (${paths:-no conflicted paths}); nothing changed and a decision is queued"
    fi
    # Left in progress for the one try at resolving it (as wave.sh merge does).
    head=$(git -C "$wt" rev-parse "$ref")
    apply '.tickets[$t].resolve = {attempt: (.tickets[$t].attempts // 1), paths: $p, pre: $pre, outcome: "pending",
          sync: {ref: $ref, head: $head, url: $url, oid: $oid}, at: $now}
      | event({event: "conflict", ticket: $t, paths: $p, next: "resolve-conflicts", sync: true}; $now)' \
      --arg t "$U" --argjson p "$pjson" --arg pre "$pre" --arg ref "$ref" --arg head "$head" --arg url "$url" --arg oid "$oid"
    state_die 11 "end-gate.sh: merging $ref into $ib conflicts in $paths; run /artisan-agent:resolve-conflicts once in $wt, then wave.sh resolved $RUN_DIR $U"
  fi
  mkdir -p "$RUN_DIR/merges"
  log="$RUN_DIR/merges/urgent-$U.suite.log"
  if ! "$SCRIPT_DIR/merge-gate.sh" local --dir "$wt" --command "$suite" --log "$log" >/dev/null; then
    integration_at "$wt" "$pre"
    apply '.decisions += [{id: ((.decisions | length) + 1), kind: "exception", ticket: $t,
        question: "Merging main into the integration branch after urgent #\($t) shipped made the suite fail (merges/urgent-\($t).suite.log); the merge was undone. Fix the integration branch, or take it yourself?",
        status: "waiting", at: $now}]
      | event({event: "main-sync-red", ticket: $t, log: $l}; $now)' --arg t "$U" --arg l "merges/urgent-$U.suite.log"
    state_die 7 "end-gate.sh: merging $ref into $ib made the suite fail; the merge was undone (see $log)"
  fi
  sha=$(git -C "$wt" rev-parse HEAD)
  integration_advance "$wt" "$sha" || die "the integration branch $ib cannot fast-forward to $sha; left as it is for the Artisan"
  apply '
    .tickets[$t] |= (.status = "merged" | .pid = null | .merge_commit = (if $oid == "" then $sha else $oid end)
      | .suite = {command: $suite, passed: true, log: $l}
      | .shipped = {pr: $url, main_merged_into: $ib, sync_commit: $sha, at: $now})
    | .urgent_gates[$t] += {status: "ended", ended_at: $now, sync_commit: $sha}
    | event({event: "urgent-shipped", ticket: $t, pr: $url, sync_commit: $sha}; $now)' \
    --arg t "$U" --arg oid "$oid" --arg sha "$sha" --arg suite "$suite" --arg l "merges/urgent-$U.suite.log" \
    --arg url "$url" --arg ib "$ib"
  gh issue edit "$U" -R "$repo" --remove-label in-run >/dev/null 2>&1 || echo "end-gate.sh: could not remove in-run from #$U" >&2
  echo "#$U shipped: $url merged; $base is in $ib ($sha) with the full suite green. Close it with wave.sh close."
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  urgent-packet) cmd_urgent_packet "$@" ;;
  urgent-open) cmd_urgent_open "$@" ;;
  urgent-approve) cmd_urgent_approve "$@" ;;
  urgent-cut) cmd_urgent_cut "$@" ;;
  urgent-merge) cmd_urgent_merge "$@" ;;
  urgent-finish) cmd_urgent_finish "$@" ;;
  status) cmd_status "$@" ;;
  packet) cmd_packet "$@" ;;
  open) cmd_open "$@" ;;
  boundary) cmd_boundary "$@" ;;
  approve) cmd_approve "$@" ;;
  prs) cmd_prs "$@" ;;
  cut) cmd_cut "$@" ;;
  suite) cmd_suite "$@" ;;
  finish) cmd_finish "$@" ;;
  defer-check) cmd_defer_check "$@" ;;
  *) usage ;;
esac
