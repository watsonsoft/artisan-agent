#!/usr/bin/env bash
# The verifier: a fresh, short-lived headless session per returned ticket
# that checks the worker's diff against the ticket's acceptance criteria and
# returns a verdict in the evidence format. The orchestrator reads only the
# one line this script prints, never the verifier's transcript. The
# verifier's brief: ${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/verifier.md.
# The verdict and the evidence contract: ${CLAUDE_PLUGIN_ROOT}/references/evidence-contract.md.
#
# Usage, from the orchestrator:
#   verify.sh start <run-dir> <ticket>
#       for a returned ticket whose attempt completed: read its acceptance
#       criteria from the tracker (or its ticket_path), check out the
#       worker's commit in a throwaway detached worktree and launch the
#       verifier there, detached (run-ticket.sh --role verifier), named
#       "Verify #<t> · <repo> · Wave <n>" (#189; the verification records
#       the name). Prints
#       the verifier's runner pid. Idempotent per attempt: while the
#       attempt has a verifier running, ended but not judged, or passed (or
#       another call is starting one), it launches nothing and prints that
#       verifier's pid; only after an error (judge's 14) does it start the
#       next, or after the Artisan changed the criteria (gate-action.sh rewrite,
#       split, drop-criterion mark the judged verifier superseded, #400): then
#       the next judges the same commit against the new criteria.
#       The verifier is told the recorded checks (checks.sh, read from
#       the integration worktree's CODING_STANDARDS.md, not the worker's
#       branch) and the one command that runs them and writes their results
#       to verify/checks/<t>.<v>.json; with none recorded, to run what it
#       finds through the same command, which records the fallback.
#       8: the worker (or a verifier left from an earlier attempt) is
#       still running, or another call's verifier did not come up: call again. 6: the attempt did not complete (a failed attempt, as
#       wave.sh merge counts it) or the result does not describe the branch
#       tip (blocked). 6 also: the ticket has no acceptance criteria
#       (#480): it is blocked with an exception decision, reason
#       "no-criteria", naming the ticket and what to add; the orchestrator
#       carries on with the rest.
#   verify.sh judge <run-dir> <ticket>
#       once the verifier has ended: read its verdict, build the ticket's
#       evidence contract, write it to the state file (one event,
#       "verified"), remove the verifier's worktree. Prints one line:
#         pass <met>/<total>                    every criterion met: merge it
#         pass <met>/<total>, <k> to Human check #<n>
#                                               every criterion met but k the
#                                               verifier marked "human" (only a
#                                               person can verify them): merge
#                                               it; those k moved to Human
#                                               check #n (to-plan.sh
#                                               split-human-check), in the
#                                               run's scope, for the next slice
#                                               gate. Never a failed attempt
#         pass <met>/<total>, <k> to Human check #<n> (<a> checked after merge)
#                                               the same, a of the k measured on
#                                               the run's PR or CI run after
#                                               merge (lib/criteria.py
#                                               after_merge_criterion, #244)
#         pass <met>/<total>, <k> need a human check (no tracker ticket to split them into)
#                                               the same, for a ticket with a
#                                               ticket_path: its contract's
#                                               unsure says to move them by hand
#         pass <met>/<total>, <g> to the merge gate
#                                               every criterion met but g about
#                                               CI, the merge gate or the PR
#                                               (marked "gate", or read as one:
#                                               lib/criteria.py merge_gate_criterion):
#                                               merge it; wave.sh merge's gate
#                                               is what satisfies them (after
#                                               any Human check part, when both)
#         fail <met>/<total> retry: <first unmet>   a failed attempt: queued
#                                               for a fresh worker given the
#                                               verifier's findings
#         fail <met>/<total> blocked: <first unmet> a failed attempt, the last:
#                                               blocked, with a decision
#         fail <met>/<total> unmeetable: <criterion>
#                                               the worker listed it as one no
#                                               worker could meet here and the
#                                               verifier agrees (#186): blocked
#                                               for an exception gate (reason
#                                               "unmeetable"), no further
#                                               attempt used until the Artisan
#                                               answers (gate-action.sh split,
#                                               rewrite, drop-criterion, retry)
#         error <reason>                        the verifier itself failed
#       A spot check that disagreed with the results ledger (#547) is filed as
#       a needs-triage finding, whatever the verdict.
#       With checks recorded, a verdict without their results is an error (the
#       verifier did not run them), and a red one makes every criterion that
#       cites it unmet, or every criterion when none does.
#       An unmet criterion on which the verifier named a guardrail (its
#       `guardrail`, an id from guardrails.sh resolve) logs guardrail-fired
#       in the same write. A fail posts the evidence comment on the ticket.
#       A "human" criterion is neither met nor unmet: it never fails an
#       attempt, and a pass with some splits them off before anything is
#       recorded (logging human-check-split), so judging again, or after a
#       crash, makes no second Human check. A ticket with a ticket_path has
#       no tracker ticket to split: its contract says to move them by hand.
#       A "gate" criterion is neither met nor unmet either: the verdict's
#       "verified" event lists them (gate), and a red merge gate still fails
#       the ticket, in wave.sh merge.
#       Open decisions the verdict names (open_decisions: case, harm,
#       recommendation; references/open-decisions.md) change nothing about
#       the verdict or the attempt: the contract keeps them
#       (verifier.open_decisions), the verification keeps them unfiled
#       (question null) and the sweep files each, split (#230). One without
#       a case, harm or recommendation goes to the verifier's unsure, unfiled.
#       Every criterion the worker's record lists in `unmeetable` logs
#       criterion-unmeetable (ticket, attempt, criterion, why,
#       verifier_agrees) in the verdict's write. One the verifier disagrees
#       with fails as any unmet criterion, and the retry's notes say why.
#       Exit 0 pass, 6 fail
#       or a second verifier failure (blocked), 8 the verifier is still
#       running, 14 the verifier failed once: start it again.
#
# Plan settings (state file, all optional): plan.verifier.model (default
# claude-sonnet-5-5), plan.verifier.estimate_usd (0.5), plan.verifier.minutes
# (unset: the deadline is measured, #347, verifier-deadline.sh: the recorded
# checks' measured time plus a criteria allowance, the fixed 30 minutes
# without history; set, the deadline is twice it). ARTISAN_CLAUDE_ARGS and ARTISAN_MAX_BUDGET_USD apply as in wave.sh.
# ARTISAN_VERIFIER_UP_SECONDS: how long start waits for a verifier's runner to
# record its pid before giving up with 8 (whole seconds, default 10; tests set
# it shorter where a pid is meant never to come).
#
# Exit status: 0 ok, 1 error, 2 usage, 3 the state lock is held, 4 outside the scope, 6 not verified
# (a failed attempt, or blocked), 8 still running, 14 the verifier failed and
# may be started again. The numbers mean what they mean in wave.sh; one table
# of every code: scripts/README.md, "Exit status".
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq, python3, gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
# shellcheck source=lib/headless-lib.sh
. "$SCRIPT_DIR/lib/headless-lib.sh"   # headless_args: never a permission prompt (#187)
# shellcheck source=lib/adr-lib.sh
. "$SCRIPT_DIR/lib/adr-lib.sh"   # governing_adrs: the ADRs the verifier judges against (#613)
state_require_jq

DEFAULT_MODEL=claude-sonnet-5-5
DEFAULT_ESTIMATE_USD=0.5
DEFAULT_MINUTES=15
VERIFIER_TOOLS="Bash,Read,Write,Glob,Grep"
VERIFIER_FAILURES_ALLOWED=2

usage() { state_usage "$0"; }
die() { state_die 1 "verify.sh: $*"; }

VERIFIER_UP_SECONDS=${ARTISAN_VERIFIER_UP_SECONDS:-10}
case "$VERIFIER_UP_SECONDS" in
  ''|*[!0-9]*) state_die 2 "verify.sh: ARTISAN_VERIFIER_UP_SECONDS must be whole seconds, got: $VERIFIER_UP_SECONDS" ;;
esac

# A classifier error is never a dead session: it stops the command, and the
# caller runs it again. Callers assign the result first (cls=$(classify ...)),
# so the stop is not swallowed inside another command.
classify() {
  local out= err=
  err=$(mktemp) || die "no temp file to classify $1 attempt $2"
  out=$("$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$1" "$2" 2>"$err") \
    || { local msg=; msg=$(cat "$err"); rm -f "$err"; die "could not classify $1 attempt $2 ($msg); nothing recorded, run it again"; }
  rm -f "$err"
  printf '%s\n' "$out"
}

# The ticket's acceptance criteria, verbatim, as a JSON array, with the
# changes the Artisan made at an unmeetable-criterion exception gate (#186:
# tickets.<t>.criteria_changes) applied.
read_criteria() { # ticket
  local path= body= issue= crit= changes= repo=
  fields path repo changes -- '[.plan.tickets[$t].ticket_path // "", .repo, (.tickets[$t].criteria_changes // [])]' --arg t "$1"
  if [ -n "$path" ]; then
    case "$path" in /*) ;; *) path="$MAIN/$path" ;; esac
    [ -f "$path" ] || die "no ticket file $path for #$1"
    body=$(cat "$path")
    crit=$(printf '%s' "$body" | python3 -I "$SCRIPT_DIR/lib/criteria.py" extract) || die "could not read #$1's criteria"
  else
    issue=$(gh issue view "$1" -R "$repo" --json body,comments) \
      || die "could not read #$1 from the tracker; not verifying blind"
    issue=$(printf '%s' "$issue" | python3 -I "$SCRIPT_DIR/lib/criteria.py" ticket) \
      || die "could not read #$1's criteria; not verifying blind"
    crit=$(printf '%s' "$issue" | jq -c .criteria)
  fi
  if [ "$changes" = "[]" ]; then printf '%s\n' "$crit"; return 0; fi
  mkdir -p "$RUN_DIR/verify"
  printf '%s\n' "$changes" >"$RUN_DIR/verify/$1.criteria-changes.json"
  printf '%s' "$crit" | python3 -I "$SCRIPT_DIR/lib/criteria.py" change "$RUN_DIR/verify/$1.criteria-changes.json" \
    || die "could not apply #$1's criteria changes"
}

session_cost() { # id attempt -> the session's total_cost_usd, or nothing
  jq -r '.total_cost_usd // empty' "$RUN_DIR/workers/$1.$2/output.json" 2>/dev/null || true
}

remove_worktree() { # path: a throwaway detached checkout of a committed sha
  [ -n "$1" ] && [ -d "$1" ] || return 0
  git -C "$MAIN" worktree remove --force "$1" >/dev/null 2>&1 \
    || echo "verify.sh: could not remove the verifier's worktree $1" >&2
}

# ------------------------------------------------------------------- start

# The runner pid of verifier v, once it is up (up to VERIFIER_UP_SECONDS,
# default 10s, as run-ticket.sh waits). 8 when it will not come up: its launch
# failed, or the start that claimed it ended before recording it (its claim is
# then cleared). Call again.
started_pid() { # ticket v
  local f="$RUN_DIR/workers/verify-$1.$2/runner.pid" claim="$RUN_DIR/verify/claims/$1.$2" i=0 rec= owner=
  while [ ! -s "$f" ]; do
    rec=$(get --arg t "$1" --argjson v "$2" '[(.tickets[$t].verifications // [])[] | select(.attempt == $v)] | last | if . == null then "none" else (.verdict // "-") end')
    [ "$rec" != error ] || state_die 8 "verify.sh: #$1's verifier $2 could not launch; start again"
    if [ "$rec" = none ]; then
      owner=$(cat "$claim/pid" 2>/dev/null || true)
      if [ ! -d "$claim" ] || { [ -n "$owner" ] && ! state_pid_alive "$owner"; }; then
        rm -rf "$claim"
        state_die 8 "verify.sh: the start that claimed #$1's verifier $2 ended without launching it; start again"
      fi
    fi
    i=$((i + 1))
    [ "$i" -le $((10#$VERIFIER_UP_SECONDS * 10)) ] || state_die 8 "verify.sh: #$1's verifier $2 has not come up yet; start again, or judge it"
    sleep 0.1
  done
  cat "$f"
}

cmd_start() {
  open_run "${1:-}"
  local t="${2:-}"
  [ -n "$t" ] || usage
  "$SCRIPT_DIR/state.sh" in-scope "$RUN_DIR" "$t" || exit $?
  local n= tip=
  check_returned verify.sh "$t" "not verified"
  n=$ATTEMPT tip=$TIP

  # Idempotent per attempt: while this attempt has a verifier running, ended
  # but not judged, or judged pass, starting again launches nothing and
  # prints that verifier's runner pid. Only an error (14) starts the next.
  local last= v=
  last=$(get --arg t "$t" '(.tickets[$t].verifications // []) | last // empty
    | "\(.attempt) \(.worker_attempt) \(.verdict // "-") \(.superseded // false)"')
  v=1
  if [ -n "$last" ]; then
    set -- $last
    # A verifier superseded by the Artisan's change of the criteria (#400:
    # gate-action.sh rewrite, split, drop-criterion) judged criteria that no
    # longer stand: the next one starts, whatever its verdict.
    case "$4:$3" in
      true:*) ;;
      *:-|*:pass)
        if [ "$2" = "$n" ]; then
          echo "verify.sh: #$t attempt $n already has verifier $1 (verdict $3); not starting another" >&2
          started_pid "$t" "$1"
          return 0
        fi
        if [ "$3" = - ]; then # left over from an earlier attempt, not judged
          cls=$(classify "verify-$t" "$1")
          [ "$cls" != "running -" ] || state_die 8 "verify.sh: #$t's verifier $1 is still running"
          die "#$t's verifier $1 has ended but is not judged yet; run verify.sh judge"
        fi
        ;;
    esac
    v=$(($1 + 1))
  fi
  # Two starts at once (an orchestrator's parallel Bash calls share one
  # writer pid, so the state lock does not part them): the first to claim
  # this verifier launches it; the other waits for its pid.
  # The claim holds the claimer's pid and is cleared if it ends before the
  # verifier is recorded; once recorded, the state file answers instead.
  local claim="$RUN_DIR/verify/claims/$t.$v"
  mkdir -p "$RUN_DIR/verify/claims"
  if ! mkdir "$claim" 2>/dev/null; then
    echo "verify.sh: #$t's verifier $v is being started by another call; not starting another" >&2
    started_pid "$t" "$v"
    return 0
  fi
  echo $$ >"$claim/pid"
  trap 'rm -rf "'"$claim"'"' EXIT

  local criteria= base= ib= wt= id= prompt= cfile= repo= title= path= expected= result= model= estimate= minutes= ref= suite=
  local std= checks= cout= leave= gate= cionly='[]' worker=0 leaveci=0
  criteria=$(read_criteria "$t")
  # Their count and the prompt's numbered list in one call (#185); if that
  # fails, each is read as before.
  local clist="" ccount="" clines="" clisted=""
  if clist=$(printf '%s' "$criteria" | jq -r 'length, (to_entries[] | "  \(.key + 1). \(.value)")' 2>/dev/null); then
    clisted=1
    ccount=${clist%%$'\n'*}
    clines=${clist#"$ccount"}
    clines=${clines#$'\n'}
  else
    ccount=$(printf '%s' "$criteria" | jq length) || ccount=""
  fi
  case "$ccount" in ''|*[!0-9]*) die "could not count #$t's criteria" ;; esac
  if [ "$ccount" -eq 0 ]; then
    # #480: not an error the orchestrator can only exit on. The ticket is
    # blocked with a decision that names the cause, so the wave carries on.
    local why="no acceptance criteria on #$t: add checkbox criteria to the ticket, then retry"
    apply '
      .tickets[$t] |= (.status = "blocked" | .pid = null | .blocked_reason = $r)
        | .decisions += [{id: ((.decisions | length) + 1), kind: "exception", reason: "no-criteria", ticket: $t,
            question: "Ticket \($t) is blocked: \($r). Its work is committed and unverified. Add `- [ ]` criteria to the ticket (or a triage Agent Brief comment), then retry; or take it myself, or drop; or bypass or defer its exception gate?",
            status: "waiting", at: $now}]
        | event({event: "blocked", ticket: $t, reason: $r}; $now)' --arg t "$t" --arg r "$why"
    state_die 6 "verify.sh: #$t blocked: $why"
  fi
  # Everything the prompt and the launch read of the state, in one read
  # (#185): nothing below writes it before the launch is recorded.
  local result_file=
  fields ib base repo title path expected suite std result_file model estimate minutes -- '
    [.integration.branch, (.tickets[$t].base // ""), .repo, (.plan.tickets[$t].title // "untitled"),
     (.plan.tickets[$t].ticket_path // ""), (.plan.tickets[$t].expected_output // "see the acceptance criteria"),
     (.plan.suite_command // ""), (.integration.worktree // ""), (.tickets[$t].result.file // ""),
     (.plan.verifier.model // $dm), (.plan.verifier.estimate_usd // $de), (.plan.verifier.minutes // "")]' \
    --arg t "$t" --arg dm "$DEFAULT_MODEL" --arg de "$DEFAULT_ESTIMATE_USD"
  [ -n "$base" ] || base=$(git -C "$MAIN" merge-base "refs/heads/$ib" "$tip") || die "no merge base between $ib and #$t's commit"
  id="verify-$t"
  wt="$WT_ROOT/$RUN_ID-$id.$v"
  mkdir -p "$WT_ROOT" "$RUN_DIR/prompts"
  [ ! -e "$wt" ] || die "the verifier's worktree $wt already exists"
  git -C "$MAIN" worktree add -q --detach "$wt" "$tip" >/dev/null 2>&1 || die "could not add the verifier's worktree $wt"

  cfile="$RUN_DIR/prompts/$id.$v.criteria.json"
  printf '%s\n' "$criteria" >"$cfile"
  # The change-risk step (#839) only where test selection is in effect: on
  # or shadow, with a selected_tests_command recorded. Its ticket: the
  # title, the expected output and the criteria.
  local riskout="" tfile="" sel=""
  sel=$("$SCRIPT_DIR/config.sh" show --file "$MAIN/.artisan-agent/config.yml" 2>/dev/null \
    | jq -r 'if (.test_selection | tostring) != "off" and (.test_selection | tostring) != "false"
        and (.selected_tests_command // "" | tostring) != "" then "on" else "" end') || sel=""
  if [ -n "$sel" ]; then
    riskout="verify/risk/$t.$v.json"
    tfile="$RUN_DIR/prompts/$id.$v.ticket.md"
    mkdir -p "$RUN_DIR/verify/risk"
    { printf '# %s\n\nExpected output: %s\n\n## Acceptance criteria\n\n' "$title" "$expected"
      printf '%s' "$criteria" | jq -r '.[] | "- \(.)"'; } >"$tfile"
  fi
  # The recorded checks, read at the point of use from what the run has
  # merged (the integration worktree), so a worker's branch can't change the
  # checks it is judged by. Only checks.sh reads them.
  [ -n "$std" ] && [ -d "$std" ] || std=$MAIN
  std="$std/CODING_STANDARDS.md"
  checks=$("$SCRIPT_DIR/checks.sh" json --file "$std") || die "could not read the recorded checks in $std"
  cout="$RUN_DIR/verify/checks/$t.$v.json"
  # On a machine whose merge gate runs on CI (merge-gate.sh), the verifier
  # leaves a recorded check that is the run's suite command to that gate, as a
  # worker does (checks.sh run --worker); it runs every other recorded check.
  gate=$(run_gate_mode) || die "could not tell this machine's merge gate mode (merge-gate.sh show)"
  if [ -n "$suite" ] && [ "$gate" = ci ]; then leave=$suite; fi
  # And a recorded check this machine can't run (needs, #542) is the
  # worker's CI run on its branch: judge checks that run instead.
  cionly=$("$SCRIPT_DIR/checks.sh" ci-only --file "$std" | jq -Rsc 'split("\n") | map(select(. != ""))') \
    || die "could not read the recorded checks in $std"
  if [ "$gate" = ci ] && { [ -n "$leave" ] || [ "$cionly" != '[]' ]; }; then worker=1; fi
  # On a local gate it runs the suite too, so it leaves out only those (#542).
  if [ "$gate" != ci ] && [ "$cionly" != '[]' ]; then leaveci=1; fi
  # Its deadline (#347): the plan's own minutes (twice them) when it sets
  # them; else the measured time of the checks it will run plus room for the
  # criteria (verifier-deadline.sh), or the fixed 30 minutes without history.
  local dl="" dl_seconds="" dl_source=""
  if [ -n "$minutes" ]; then
    dl_seconds=$(awk -v m="$minutes" 'BEGIN { s = m * 2 * 60; if (s > int(s)) s = int(s) + 1; print s }')
    dl_source="the plan's verifier.minutes ($minutes, doubled)"
  else
    minutes=$DEFAULT_MINUTES
    dl=$("$SCRIPT_DIR/verifier-deadline.sh" --file "$std" --history "$(dirname "$RUN_DIR")" --criteria "$ccount" \
      ${leave:+--leave "$leave"}) || die "could not work out the verifier's deadline"
    dl_seconds=$(jq -r .deadline_seconds <<<"$dl")
    dl_source="$(jq -r '.source + ": " + .note' <<<"$dl") ($(jq -r .runs <<<"$dl") earlier check outputs read)"
  fi
  printf 'verify.sh: #%s verifier deadline %s s, %s\n' "$t" "$dl_seconds" "$dl_source" >&2
  result="$RUN_DIR/$result_file"
  if [ -n "$path" ]; then ref="$path (ticket $t)"; else ref="#$t on $repo"; fi
  prompt="$RUN_DIR/prompts/$id.$v.md"
  {
    printf 'You are the verifier for ticket %s, %s: %s (attempt %s, run %s). Follow %s exactly; it is your whole brief.\n\n' \
      "$t" "$ref" "$title" "$n" "$RUN_ID" "$PLUGIN_DIR/skills/implement-plan/references/verifier.md"
    printf -- '- You are in a detached checkout of the worker'"'"'s commit %s.\n' "$tip"
    printf -- '- The diff to verify: git diff %s...%s\n' "$base" "$tip"
    printf -- '- Your deadline is %s minutes of wall-clock time (%s). It covers the recorded checks plus your look at each criterion; at the deadline you are stopped with no verdict. Never rerun the full suite by hand: where a recorded check is the suite it ran it (or the merge gate will), and a second run, or one under load, is what runs out the deadline. Test a criterion with the test files that bear on it.\n' \
      "$(( (dl_seconds + 59) / 60 ))" "$dl_source"
    printf -- '- Guardrails that apply to this ticket (an area-scoped one only if the ticket touches its area): run %s resolve --run-dir %s --ticket %s\n' \
      "$SCRIPT_DIR/guardrails.sh" "$RUN_DIR" "$t"
    printf -- '- Expected output (from the plan): %s\n' "$expected"
    # The ADRs that govern the ticket, from the main checkout's docs/adr now,
    # so one written after the ticket was published counts too (#613).
    local adrs=""
    adrs=$(governing_adrs "$MAIN" "$t" "$repo" "$path" "$title" "$expected" \
      "$(get --arg t "$t" '.plan.tickets[$t].expected_files // null | tojson')")
    if [ -n "$adrs" ]; then
      printf -- '- ADRs that govern this ticket, including any written after it was published. Read each and judge the work against each: a criterion met in a way that works against one is unmet, and its evidence names the ADR:\n%s\n' "$adrs"
    fi
    printf -- '- Dependencies (such as node_modules) are installed by the project'"'"'s worktree_setup before you start. "Not found" or a missing module is a setup failure, not a code failure: say so in notes and never mark a criterion unmet for it.\n'
    [ -z "$suite" ] || printf -- '- The full suite: %s\n' "$suite"
    printf -- '- The worker'"'"'s evidence record (a claim to check, not proof): %s\n' "$result"
    # Whether the checks are recorded, and their lines or the reason they
    # are not, in one read (#185).
    local ckrec="" cklines=""
    ckrec=$(printf '%s' "$checks" | jq -r --arg l "$leave" --argjson ci "$cionly" '(.recorded | tostring),
      if (.recorded | tostring) == "true" then (.checks[] | "    - `\(.command)`"
        + (if .command == $l then ": left to the merge gate, which runs on CI from this machine; the command skips it"
           elif (.command as $c | $ci | index($c)) != null then ": runs on CI on the worker'"'"'s branch (this machine can'"'"'t run it); the command skips it, and the judge checks the worker'"'"'s CI run for this commit"
           else "" end))
      else .reason end') || ckrec=""
    cklines=${ckrec#*$'\n'}
    [ "$cklines" != "$ckrec" ] || cklines=
    ckrec=${ckrec%%$'\n'*}
    if [ "$ckrec" = true ]; then
      printf -- '- The recorded checks (%s, `## Checks`; each proven to fail at setup). Run exactly these, from your checkout, with this one command. It writes their results where the judge reads them; a verdict without them is an error. Where the results ledger already holds every one for this commit, the command runs one of them, picked at random, and takes the others from the ledger: run no other yourself:\n' "$std"
      printf '    $ %q run%s --file %q --out %q --reuse\n' "$PLUGIN_DIR/scripts/checks.sh" \
        "$([ "$worker" = 0 ] || printf ' --worker'; [ "$leaveci" = 0 ] || printf ' --leave-ci'; [ -z "$leave" ] || printf ' --suite %q' "$leave")" "$std" "$cout"
      [ -z "$cklines" ] || printf '%s\n' "$cklines"
      printf '  A red one makes every criterion it bears on unmet: cite it in that criterion'"'"'s evidence.checks. If you can'"'"'t tie it to any criterion, every criterion is unmet.\n'
    else
      printf -- '- No recorded checks (%s). Find the project'"'"'s checks yourself (the ticket, README, build files) and run them with this command followed by -- and each command you found, one quoted argument each. It writes their results where the judge reads them and says you fell back:\n' \
        "$cklines"
      printf '    $ %q run --file %q --out %q\n' "$PLUGIN_DIR/scripts/checks.sh" "$std" "$cout"
      printf '  Begin your notes with "no recorded checks: found <the commands>".\n'
    fi
    # The change risk (#839, ADR 0008): with test selection in effect, the
    # verifier judges it through selection.sh risk, which runs the extra
    # tests (the full suite when high) and writes what ran for the judge.
    if [ -n "$riskout" ]; then
      printf -- '- The change risk (ADR 0008). Run this one command before the checks above, from your checkout. It judges the change risk on %s, applies the risk floors, runs the extra tests the judgment names (the full suite when the risk is high) and writes what ran where the judge reads it. A red run of it makes every criterion unmet; never run those tests again yourself:\n' "claude-sonnet-5-5"
      local rfloor=""
      rfloor=$(get -r --arg t "$t" '.plan.tickets[$t].risk_floor? // "" | select(IN("low", "medium", "high")) // ""')
      local tighten=""
      tighten=$(get -r '[(.misses // [])[] | "#\(.ticket // "?") missed \(.test // "the full suite")"] | first // ""')
      printf '    $ %q risk --base %q --head %q --ticket %q --config %q%s%s%s%s --out %q\n' "$PLUGIN_DIR/scripts/selection.sh" \
        "$base" "$tip" "$tfile" "$MAIN/.artisan-agent/config.yml" "$([ -z "$suite" ] || printf ' --suite %q' "$suite")" \
        "$([ -z "$rfloor" ] || printf ' --risk-floor %s' "$rfloor")" \
        "$([ -z "$tighten" ] || printf ' --tighten %q' "$tighten")" \
        "$([ ! -s "$RUN_DIR/learned-floor.txt" ] || printf ' --learned %q' "$RUN_DIR/learned-floor.txt")" "$RUN_DIR/$riskout"
    fi
    # A journey-step ticket's built screenshots (#333): the verifier compares
    # each with its design screenshot and lists what differs; the judge
    # counts the stored files for the built-screenshot criterion.
    local bsteps=""
    bsteps=$(get --arg t "$t" '(.plan.tickets[$t].steps // []) | if type == "array" then map(strings) | join(", ") else "" end')
    if [ -n "$bsteps" ] || jq -e '(.built_screenshots // []) | type == "array" and length > 0' "$result" >/dev/null 2>&1; then
      printf -- '- Journey steps this ticket changes: %s. The worker'"'"'s built screenshots are in its record'"'"'s built_screenshots, stored in the run folder (%s): %s. A criterion about the built screenshot is judged for you from those files. Compare each with its step'"'"'s design screenshot, linked from the spec'"'"'s Experience section (the ticket'"'"'s Design: line names the design ticket that records it). List every difference you see in your verdict'"'"'s screenshot_differences, [{"step", "difference"}], one plain sentence each; [] when you see none or there is no design screenshot to compare with (say which in notes). Never decide whether it matches, and never fail a criterion for a difference: each one goes to the Human check, which judges by eye. No pixel diff.\n' \
        "${bsteps:-not named in the plan}" "$RUN_DIR" \
        "$(jq -r '[(.built_screenshots // [])[]? | objects | "\(.step // "?"): \((.files // []) | if type == "array" then join(" ") else tostring end)"] | if length == 0 then "none listed" else join("; ") end' "$result" 2>/dev/null || echo "the record is unreadable")"
    fi
    printf -- '- A criterion only a person can verify (play, eyes, a real device, outside access; never one merely hard to test): mark it "met": "human" with evidence.why saying what only a person can do. It moves to a Human check and does not fail the ticket.\n'
    # The worker says no worker could meet these here (#186): the verifier
    # says whether it agrees, and an agreed one sends the ticket to an
    # exception gate instead of another attempt.
    if jq -e '(.unmeetable // []) | type == "array" and length > 0' "$result" >/dev/null 2>&1; then
      printf -- '- The worker says no worker could meet these criteria in this environment (its record'"'"'s unmeetable). For each one you find unmet, add "unmeetable": true to its entry if you agree that no worker could meet it here for the reason given (evidence.why says what stands in the way), or "unmeetable": false if a worker could (evidence.why says how). Never agree because it is hard or the worker ran out of time. Leave it out on a criterion you find met:\n'
      jq -r '.unmeetable[] | objects | "  - \(.criterion // "?"): \(.why // "no reason given")"' "$result"
    fi
    printf -- '- A criterion measured on the run'"'"'s PR or CI run after merge (a PR run'"'"'s wall time or duration, a run id, a PR'"'"'s CI timing): mark it "met": "human" with evidence.why saying it is measured after merge. No one in the run can observe it; it moves to the Human check and does not fail the ticket.\n'
    printf -- '- A criterion about CI, the merge gate or the PR ("CI green", "the PR shows / lists …", "merge gate green"): mark it "met": "gate" and don'"'"'t judge it. Workers never open PRs and the merge gate runs after you, so nothing in this checkout can show it; wave.sh merge'"'"'s gate is what satisfies it. Never for a criterion about code that runs CI or the merge gate: judge that one.\n'
    printf -- '- The acceptance criteria, verbatim and in order (also in %s):\n' "$cfile"
    if [ -n "$clisted" ]; then printf '%s\n' "$clines"
    else printf '%s' "$criteria" | jq -r 'to_entries[] | "  \(.key + 1). \(.value)"'; fi
  } >"$prompt"

  estimate=$(clamp_estimate "$estimate")
  local vname="" itip="" ibranch="$ib"
  vname=$(verifier_name "$t")   # its session name (#189), recorded with it
  # The tip of the branch the worker merges before hand-in, as the verifier
  # starts: judge compares the commit the worker last merged with it (#269).
  # An urgent ticket branches from main and merges main.
  if [ "$(get --arg t "$t" '.tickets[$t].urgent == true')" = true ]; then
    ibranch=${ARTISAN_MAIN_BRANCH:-$(git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || echo main)}
  fi
  itip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ibranch^{commit}" 2>/dev/null) || itip=""
  # Recorded before it launches, so no verifier ever runs unrecorded.
  apply '
    .tickets[$t].verifications = ((.tickets[$t].verifications // [])
      + [{attempt: $v, worker_attempt: $n, commit: $c, base: $b, model: $m, worktree: $wt, name: $vname, started_at: $now, verdict: null,
          integration_tip: (if $itip == "" then null else $itip end), integration_branch: $ibranch,
          risk_file: (if $ro == "" then null else $ro end),
          checks: ($ck | {recorded, file, reason, commands: [.checks[].command | select(. as $c | $c != $leave and ($ci | index($c) | not))], results: $co}
                   + (if $leave != "" and ([.checks[].command] | index($leave)) != null
                      then {left_to_merge_gate: [$leave]} else {} end)
                   + (if $ci == [] then {} else {ci_only: $ci} end))}])
    | event({event: "verify", ticket: $t, attempt: $n, verifier: $v}; $now)' \
    --arg t "$t" --argjson v "$v" --argjson n "$n" --arg c "$tip" --arg b "$base" --arg m "$model" --arg wt "$wt" \
    --argjson ck "$checks" --arg co "verify/checks/$t.$v.json" --arg leave "$leave" --argjson ci "$cionly" --arg vname "$vname" --arg itip "$itip" --arg ibranch "$ibranch" --arg ro "$riskout"
  trap - EXIT   # recorded: the claim stays, and the state file speaks for it
  local pid=
  # The project's worktree_setup (#173) runs before the verifier starts. A
  # failure is an error verdict with the reason "setup", not a red check.
  if ! worktree_setup "$wt"; then
    remove_worktree "$wt"
    apply '.tickets[$t].verifications[-1] |= (.verdict = "error" | .reason = $r)' --arg t "$t" --arg r "$SETUP_ERR"
    die "the verifier's worktree for #$t: $SETUP_ERR"
  fi
  # The page-script check (#268): when the diff changes an HTML page, its
  # scripts are loaded (or the project's page_check_command runs) before the
  # verifier starts. A red one is recorded with the verification, shown in the
  # prompt, and fails every criterion at judge time.
  local pcfile="$RUN_DIR/verify/page-check/$t.$v.json" pcrc=0
  mkdir -p "$RUN_DIR/verify/page-check"
  "$SCRIPT_DIR/page-check.sh" run --repo "$wt" --base "$base" --tip "$tip" --file "$MAIN/.artisan-agent/config.yml" \
    >"$pcfile" 2>"$pcfile.err" || pcrc=$?
  if [ "$pcrc" -gt 1 ] || ! jq -e '.passed | type == "boolean"' "$pcfile" >/dev/null 2>&1; then
    tail -n 5 "$pcfile.err" 2>/dev/null | jq -Rs '{checked: false, ran: null, passed: true, pages: [], errors: [], skipped: "the page-script check itself failed: \(.)"}' >"$pcfile"
  fi
  apply '.tickets[$t].verifications[-1].page_check = ($pc[0])' --arg t "$t" --slurpfile pc "$pcfile" \
    || die "could not record #$t's page-script check"
  if [ "$(jq -r .checked "$pcfile")" = true ]; then
    {
      printf -- '- The page-script check (%s) ran on the changed page(s) %s: %s.%s It is judged for you: a red one fails every criterion.\n' \
        "$(jq -r .ran "$pcfile")" "$(jq -r '[.pages[].file] | join(", ")' "$pcfile")" \
        "$(jq -r 'if .passed then "passed" else "FAILED" end' "$pcfile")" \
        "$(jq -r '.errors[] | " \(.file): \(.message)"' "$pcfile")"
    } >>"$prompt"
  fi
  read_extra_args
  headless_args "$VERIFIER_TOOLS"
  if ! pid=$("$SCRIPT_DIR/run-ticket.sh" --role verifier --run-dir "$RUN_DIR" --ticket "$id" --attempt "$v" \
    --prompt-file "$prompt" --workdir "$wt" --model "$model" \
    --estimate-usd "$estimate" --expected-minutes "$minutes" --deadline-seconds "$dl_seconds" --name "$vname" \
    -- "${HEADLESS_ARGS[@]}" --add-dir "$RUN_DIR" \
    ${EXTRA[@]+"${EXTRA[@]}"}); then
    remove_worktree "$wt"
    apply '.tickets[$t].verifications[-1] |= (.verdict = "error" | .reason = "could not launch")' --arg t "$t"
    die "could not launch the verifier for #$t"
  fi
  printf '%s\n' "$pid"
}

# ------------------------------------------------------------------- judge

# ci_only_results ticket checks-record results: the results with one entry
# per CI-only check (#194; the verification's checks.ci_only), passed only
# when the worker's evidence names a run (ci_runs) that worker-ci.sh check
# finds green for exactly the commit verified (the last run for it, standing
# for every CI-only check), with that run as ci_run and the runs' cost as
# ci_cost {runs, minutes}.
# A red entry makes the criteria unmet as a red recorded check does.
ci_only_results() {
  local t="$1" ck="$2" res="$3" commit="" rec="" id="" out="" ok=false why="" run='null' cost="null" prov=""
  [ "$(printf '%s' "$ck" | jq '(.ci_only // []) | length')" -gt 0 ] || { printf '%s\n' "$res"; return 0; }
  commit=$(get --arg t "$t" '.tickets[$t].verifications[-1].commit')
  rec="$RUN_DIR/$(get --arg t "$t" '.tickets[$t].result.file // ""')"
  # The last run for the commit counts, and only when it stood for every
  # CI-only check this machine has.
  run=$(jq -c --arg c "$commit" '[(.ci_runs // [])[] | objects | select(.sha == $c)] | last // null' "$rec" 2>/dev/null) || run=null
  [ -n "$run" ] || run=null
  if [ "$run" = null ]; then
    why="no green CI run for $commit in the worker's evidence (ci_runs); the worker runs worker-ci.sh run on its branch for a check that can't run locally"
  elif [ "$(printf '%s' "$run" | jq -r '.conclusion')" != success ]; then
    why="no green CI run for $commit: the worker's last run for it, $(printf '%s' "$run" | jq -r '.run_id'), concluded $(printf '%s' "$run" | jq -r '.conclusion // "nothing"'); fix it and run worker-ci.sh run again"
    run=null
  elif [ "$(printf '%s' "$run" | jq -c --argjson ck "$ck" '$ck.ci_only - (.checks // [])')" != '[]' ]; then
    why="no green CI run for $commit covering $(printf '%s' "$run" | jq -r --argjson ck "$ck" '$ck.ci_only - (.checks // []) | join(", ")'); run worker-ci.sh run again"
    run=null
  else
    id=$(printf '%s' "$run" | jq -r .run_id)
    # The CI provider: the plan's, else the one $MAIN's config names.
    prov=$(get '.plan.config.ci_gate.provider // empty')
    if out=$(cd "$MAIN" && "$SCRIPT_DIR/worker-ci.sh" check --repo "$(run_repo)" --run-id "$id" --sha "$commit" ${prov:+--provider "$prov"}); then
      ok=true why="green on CI: run $id"
    else
      why="no green CI run for $commit: $(printf '%s' "$out" | jq -r '.why // "run \($id) could not be read"' 2>/dev/null || echo "run $id could not be read")"
      run=null
    fi
  fi
  # What the branch's CI cost the attempt, red runs included (#194).
  cost=$(jq -c '[(.ci_runs // [])[] | objects] | {runs: length, minutes: (map(.minutes // 0) | add // 0)}' "$rec" 2>/dev/null) || cost=null
  [ -n "$cost" ] || cost=null
  printf '%s' "$res" | jq -c --argjson ck "$ck" --argjson ok "$ok" --arg why "$why" --argjson run "$run" --argjson cost "$cost" '
    .results += [$ck.ci_only[] | {command: ., passed: $ok, exit_code: (if $ok then 0 else 1 end), result: $why, ci: true}]
    | if $run == null then . else .ci_run = ($run | {run_id, url, sha, tree, workflow, branch, full, inputs, minutes}) end
    | .ci_cost = $cost'
}

# file_spot_finding ticket attempt mismatch-file: when the verifier's spot check
# disagreed with the results ledger (#547), files that as a needs-triage
# finding (findings.sh, which does it once however often judge runs).
file_spot_finding() {
  local title="" why="" seq=""
  [ -f "$3" ] || return 0
  title=$(jq -r --arg t "$1" --arg n "$2" \
    '"Spot check disagreed with the results ledger on #\($t) attempt \($n): `\(.command)`"' "$3") \
    || die "could not read $3; judge again"
  why=$(jq -r '"The ledger says `\(.command)` passed, and the verifier'"'"'s run of it failed (seed \(.seed)). \(.discarded) ledger entries written by \(.writer // "an unnamed session") were discarded and every check was rerun."' "$3")
  "$SCRIPT_DIR/findings.sh" add --source spot-check "$RUN_DIR" "$1" "$title" "$why" >/dev/null \
    || die "could not log #$1's spot check finding; nothing recorded, judge again"
  seq=$(get --arg t "$1" --arg title "$title" '[.findings[] | select(.from == $t and .title == $title) | .seq] | first // empty')
  [ -n "$seq" ] || die "#$1's spot check finding is not in the state file; judge again"
  "$SCRIPT_DIR/findings.sh" mark "$RUN_DIR" "$1" "$seq" "" triage >/dev/null \
    || die "could not file #$1's spot check finding; nothing recorded, judge again"
}

# integration_seen ticket record-json base: the integration commit the worker
# last had (its record's integration_merge.commit, or its base when it merged
# none) beside the integration tip the verifier saw as it started (#269):
# {branch, tip, merged, current, behind}, and a note when the worker's commit
# is behind the tip, so a sibling's change it never ran against shows before
# the merge gate. It never changes the verdict. null when no tip was recorded.
integration_seen() {
  local t="$1" rec="$2" base="$3" tip="" merged="" ib="" behind=0 current=true note=""
  fields tip ib -- '[(.tickets[$t].verifications[-1].integration_tip // ""),
    (.tickets[$t].verifications[-1].integration_branch // .integration.branch)]' --arg t "$t"
  [ -n "$tip" ] || { echo null; return 0; }
  merged=$(printf '%s' "$rec" | jq -r '.integration_merge | objects | .commit // empty | strings')
  [ -n "$merged" ] || merged=$base
  if [ "$merged" != "$tip" ]; then
    current=false
    behind=$(git -C "$MAIN" rev-list --count "$merged..$tip" 2>/dev/null) || behind=null
    if git -C "$MAIN" merge-base --is-ancestor "$merged" "$tip" 2>/dev/null; then
      note="The worker last merged $ib at ${merged:0:7}, $behind commit(s) behind the tip ${tip:0:7} the verifier saw: it never ran its checks against what landed since, so the merge gate may go red on a sibling's change"
    else
      note="The integration commit the worker recorded, ${merged:0:7}, is not on $ib (tip ${tip:0:7}): it never ran its checks against the integration branch it merges into"
    fi
  fi
  jq -n --arg b "$ib" --arg tip "$tip" --arg m "$merged" --argjson c "$current" --argjson n "$behind" --arg note "$note" \
    '{branch: $b, tip: $tip, merged: $m, current: $c, behind: $n} + (if $note == "" then {} else {note: $note} end)'
}

# Moves the criteria (a JSON array) off ticket $1 into its Human check, one
# split-human-check call each; prints the Human check's number.
# With --add, each is an item added to the Human check as written, and
# nothing comes off the agent ticket (#333: a built screenshot's difference).
split_human_check() { # ticket criteria-json [--add]
  local c="" out="" hc="" n=0 i=0
  n=$(printf '%s' "$2" | jq length)
  while [ "$i" -lt "$n" ]; do
    c=$(printf '%s' "$2" | jq -r --argjson i "$i" '.[$i]')
    out=$("$SCRIPT_DIR/to-plan.sh" split-human-check --repo "$(run_repo)" ${3:+"$3"} "$1" "$c") \
      || die "could not split \"$c\" off #$1 into its Human check; nothing recorded, judge again"
    hc=$(printf '%s\n' "$out" | sed -n 's/^Human check #\([0-9][0-9]*\) for .*/\1/p' | tail -1)
    [ -n "$hc" ] || die "split-human-check named no Human check for #$1 ($out); judge again"
    i=$((i + 1))
  done
  printf '%s\n' "$hc"
}

# The evidence contract, from the criteria lined up with the verdict and the
# worker's claims ($acc, lib/criteria.py align), the worker's evidence record
# ($record), the verdict ($verdict) and the state file.
CONTRACT_FILTER='
  # The open decisions the verifier named (#230; references/open-decisions.md):
  # each with a case, a harm and a recommendation. They never change the
  # verdict; the sweep files the well-formed ones, split.
  def named_open_decisions: [($verdict.open_decisions // []) | if type == "array" then .[] else . end | objects
    | {case: (.case // "" | tostring), harm: (.harm // "" | tostring), recommendation: (.recommendation // "" | tostring)}];
  def well_formed: .case as $c | (["incomplete", "misaligned", "invented", "adr"] | index($c)) != null
    and (.harm | test("\\S")) and (.recommendation | test("\\S"));
  def nums: [to_entries[] | select(.key | test("^[0-9]+$")) | .value] | add // 0;
  def vers: [to_entries[] | select(.key | startswith("verify.")) | .value] | add // 0;
  # The process claims in the worker record (#453): its plugin version is that of
  # the run, and it invoked the tdd and code-review skills. Red-first order is not
  # checked. A failure fails the attempt, as an unmet criterion does.
  # A hands-on ticket is the Artisan work, with a record human.sh writes: no checks.
  def process_failures($s; $k; $record):
    if $k.human != null then [] else
    ([$s.waves[]? | objects | select(.wave == $k.wave) | .plugin_version // empty] | last
      // ([$s.waves[]? | objects | .plugin_version // empty] | last)) as $run
    | ($record.plugin_version // "" | tostring) as $rec
    | ($record.skills // [] | if type == "array" then [.[] | strings] else [] end) as $sk
    | [ (if $run == null then empty
         elif $rec == "" then "the record names no plugin version (the run'"'"'s is \($run))"
         elif $rec != $run then "the record names plugin version \($rec), the run'"'"'s is \($run)"
         else empty end),
        (["mattpocock-skills:tdd", "mattpocock-skills:code-review"][] | select(. as $n | $sk | index($n) | not)
          | "the record shows no \(.) invocation (skills: \($sk | if length == 0 then "none" else join(", ") end))") ] end;
  # What the verifier saw differ between a built screenshot and its design
  # screenshot (#333): never a verdict; unsure, and the Human check decides.
  def screenshot_differences: [($verdict.screenshot_differences // []) | if type == "array" then .[] else . end | objects
    | {step: (.step // "" | tostring), difference: (.difference // "" | tostring)} | select(.difference | test("\\S"))];
  . as $s | $s.tickets[$t] as $k
  | process_failures($s; $k; $record) as $process
  | ([$acc[] | select(.met)] | length) as $met
  | ([$acc[] | select(.human == true)] | length) as $human
  | ([$acc[] | select(.gate == true)] | length) as $gate
  | { ticket: $t,
      title: ($s.plan.tickets[$t].title // null),
      attempt: $n,
      commit: $commit,
      base: $base,
      verdict: (if $met + $human + $gate == ($acc | length) and ($process | length) == 0 then "pass" else "fail" end),
      process_failures: $process,
      checks: $checks,
      criteria_met: $met,
      criteria_human: $human,
      criteria_gate: $gate,
      criteria_after_merge: ([$acc[] | select(.after_merge == true)] | length),
      criteria_total: ($acc | length),
      acceptance: $acc,
      tests: ($record.tests // null),
      risk: $risk,
      integration: $integ,
      diff: {summary: $shortstat, files: $files},
      unsure: (($record.unsure // []) + [screenshot_differences[]
        | "Built screenshot of \(if .step == "" then "a changed step" else .step end) differs from its design screenshot: \(.difference)"]),
      screenshot_differences: screenshot_differences,
      decisions: ($record.decisions // []),
      cost: { worker_usd: (($k.attempt_costs // {}) | nums),
              verifier_usd: (($k.attempt_costs // {}) | vers),
              total_usd: ($k.cost_usd // 0),
              estimate_usd: ($s.plan.tickets[$t].estimate_usd // null) },
      verifier: { attempt: $v, model: $model,
                  unsure: (($verdict.unsure // []) + [named_open_decisions[] | select(well_formed | not)
                    | "The verifier named an open decision without a case (incomplete, misaligned, invented or adr), a harm and a recommendation, so it was not filed: \(.harm | if test("\\S") then . else "no harm given" end)"]),
                  notes: ($verdict.notes // null),
                  open_decisions: [named_open_decisions[] | select(well_formed)] },
      verified_at: $now }
  | if $met > 0 or .verdict != "pass" or ($human + $gate) == 0 then .
    elif $gate == 0
    then .note = "Every criterion needs a human check: the verifier could show none of them, so this work passed on the Human check alone"
    elif $human == 0
    then .note = "Every criterion is checked by the merge gate: the verifier could show none of them, so this work passes on the merge gate alone"
    else .note = "Every criterion needs a human check or is checked by the merge gate: the verifier could show none of them" end'

# The line judge prints for a judged verifier, and its exit status.
say_again() { # ticket
  local t="$1" line=
  line=$(get --arg t "$t" '.tickets[$t] as $k | $k.verifications[-1] as $x
    | if $x.verdict == "error" then "error \($x.reason)"
      else $k.evidence as $e
        | "\($e.verdict) \($e.criteria_met)/\($e.criteria_total)"
          + (if $e.verdict != "pass" then " \($x.next // "blocked"): \([$e.acceptance[] | select((.met | not) and .human != true and .gate != true)
                 | select($x.next != "unmeetable" or .unmeetable.verifier_agrees == true) | .criterion] | first // ($e.process_failures // [])[0])"
             else (($e.screenshot_differences // []) | length) as $d
               | (if ($e.criteria_human // 0) == 0 then ""
               elif $e.human_check then ", \($e.criteria_human) to Human check #\($e.human_check)"
               else ", \($e.criteria_human) need a human check (no tracker ticket to split them into)" end)
               + (if ($e.criteria_after_merge // 0) == 0 then "" else " (\($e.criteria_after_merge) checked after merge)" end)
               + (if $d == 0 or ($e.human_check // null) == null then ""
                  else ", \($d) screenshot difference\(if $d == 1 then "" else "s" end) to Human check #\($e.human_check)" end)
               + (if ($e.criteria_gate // 0) == 0 then "" else ", \($e.criteria_gate) to the merge gate" end) end)
      end')
  echo "$line"
  case "$line" in
    pass*) return 0 ;;
    fail*) exit 6 ;;
  esac
  [ "$(get --arg t "$t" '.tickets[$t].status')" != blocked ] || exit 6
  exit 14
}

cmd_judge() {
  open_run "${1:-}"
  local t="${2:-}"
  [ -n "$t" ] || usage
  local entry= v= n= done_verdict=
  # What judging reads of the state, in one read (#185). The writes below
  # touch the costs, the verifications' verdicts, the evidence and the
  # status, never these; an error ends the call (say_again).
  local wt= ck= ck_results= ck_recorded= result_file= commit= base= vmodel= tpath= repo= ttitle= hands_on= risk_file=
  fields entry wt ck ck_results ck_recorded result_file commit base vmodel tpath repo ttitle hands_on risk_file -- '
    .tickets[$t] as $k | ($k.verifications[-1].checks // {recorded: false, reason: "not read for this verifier"}) as $ck
    | [((($k.verifications // []) | last) as $l | if $l then "\($l.attempt) \($l.worker_attempt) \($l.verdict // "-")" else "" end),
       ($k.verifications[-1].worktree // ""), $ck, ($ck.results // "verify/checks/\($t).\((($k.verifications // []) | last).attempt).json"), $ck.recorded, ($k.result.file // ""),
       $k.verifications[-1].commit, $k.verifications[-1].base, ($k.verifications[-1].model // ""),
       (.plan.tickets[$t].ticket_path // ""), .repo, (.plan.tickets[$t].title // "#\($t)"), ($k.human != null),
       ($k.verifications[-1].risk_file // "")]' \
    --arg t "$t"
  [ -n "$entry" ] || die "no verifier has been started for #$t; run verify.sh start"
  set -- $entry
  v=$1 n=$2 done_verdict=$3
  if [ "$done_verdict" != - ]; then # judged already: say it again
    say_again "$t"
    return 0
  fi
  local id="verify-$t" cls= verdict=
  cls=$(classify "$id" "$v")
  case "$cls" in running*) state_die 8 "verify.sh: #$t's verifier is still running" ;; esac
  # The verifier stage ended (#549): every verifier of this worker attempt,
  # summed, so judging again changes nothing.
  local ex="$RUN_DIR/results/$id.$v.exit.json"
  jq -e . "$ex" >/dev/null 2>&1 || ex=/dev/null
  apply "$STATE_JQ_DEFS"'
    (($ex[0].finished_at? | iso_epoch) // $now) as $end
    | .tickets[$t].verifications |= map(if .attempt == $v then .seconds = ([$end - .started_at, 0] | max) else . end)
    | stage_seconds($t; $n; "verifier";
        [.tickets[$t].verifications[] | select(.worker_attempt == $n) | .seconds // 0] | add)' \
    --arg t "$t" --argjson v "$v" --argjson n "$n" --slurpfile ex "$ex"
  verdict="$RUN_DIR/results/$id.$v.result.json"

  local vcost= wcost=
  vcost=$(session_cost "$id" "$v")
  wcost=$(session_cost "$t" "$n")
  # Both sessions have ended: log what each cost, once.
  apply 'attempt_cost($t; $n; $w) | attempt_cost($t; "verify.\($v)"; $vc)
    | .costs.workers_usd = ([.tickets[].cost_usd // 0] | add // 0)
    | .costs.total_usd = (.costs.workers_usd + .costs.orchestrator_usd)' \
    --arg t "$t" --argjson n "$n" --argjson v "$v" \
    --argjson w "${wcost:-null}" --argjson vc "${vcost:-null}"

  local why=
  case "$cls" in
    completed*)
      jq -e '(.acceptance | type) == "array" and (.acceptance | length) > 0' "$verdict" >/dev/null 2>&1 \
        || why="the verdict is not in the evidence format"
      ;;
    *) why="the verifier ended $cls" ;;
  esac
  # The checks the verifier ran, through checks.sh run. Recorded checks it
  # didn't run make the verdict an error; with none recorded, what it found.
  local cres="" cout="" cran=""
  cres="$RUN_DIR/$ck_results"
  # In one read (#185), when the results file holds one JSON value and the
  # worker's record is missing, empty or one JSON value: whether the
  # recorded checks ran, then the results as the steps below make them.
  # Anything else goes the long way, below.
  local wrec="$RUN_DIR/$result_file"
  local -a wsrc=(--arg wr "")
  [ ! -f "$wrec" ] || wsrc=(--rawfile wr "$wrec")
  if cout=$(jq -rcs --argjson ck "$ck" "${wsrc[@]}" '
      if length != 1 then error("not one value") else .[0] end
      | (try (.recorded == true and (.results | type) == "array"
          and [.results[].command] == $ck.commands) catch false | tostring),
        (if (try ((.results | type) == "array") catch false) then
          ($wr | if . == "" then null else (fromjson | [.checks.results // [] | .[] | .command?]) end) as $listed
          | . + {worker_listed: $listed}
          + (if .recorded and $listed != null then {worker_matches: ($listed == [.results[].command])} else {} end)
        else $ck | {recorded: false, reason, results: [],
          fallback: "no recorded checks (\(.reason)): the verifier ran none it found"} end)' "$cres" 2>/dev/null) \
    && [ "${cout%%$'\n'*}" != "$cout" ]; then
    cran=${cout%%$'\n'*}
    cres=${cout#*$'\n'}
    if [ -z "$why" ] && [ "$ck_recorded" = true ] && [ "$cran" != true ]; then
      why="the verifier did not run the recorded checks"
    fi
  else
  if [ -z "$why" ] && [ "$ck_recorded" = true ] \
    && ! jq -e --argjson ck "$ck" '.recorded == true and (.results | type) == "array"
          and [.results[].command] == $ck.commands' "$cres" >/dev/null 2>&1; then
    why="the verifier did not run the recorded checks"
  fi
  if jq -e '(.results | type) == "array"' "$cres" >/dev/null 2>&1; then
    cres=$(jq -c . "$cres")
    # What the worker's evidence listed, beside what the verifier ran, so a
    # worker that ran other checks than the recorded ones is visible.
    cres=$(printf '%s' "$cres" | jq -c --slurpfile w <(jq -c '[.checks.results // [] | .[] | .command?]' "$wrec" 2>/dev/null || echo null) '
      ($w[0] // null) as $listed
      | . + {worker_listed: $listed}
      + (if .recorded and $listed != null then {worker_matches: ($listed == [.results[].command])} else {} end)')
  else
    cres=$(printf '%s' "$ck" | jq -c '{recorded: false, reason, results: [],
      fallback: "no recorded checks (\(.reason)): the verifier ran none it found"}')
  fi
  fi
  # A spot check that disagreed with the ledger (#547) is filed whatever
  # becomes of the verdict.
  file_spot_finding "$t" "$n" "$RUN_DIR/${ck_results%.json}.spot-mismatch"
  [ -n "$why" ] || cres=$(ci_only_results "$t" "$ck" "$cres")
  if [ -n "$why" ]; then
    remove_worktree "$wt"
    apply '.tickets[$t].verifications[-1] |= (.verdict = "error" | .reason = $r)
      | event({event: "verified", ticket: $t, attempt: $n, verifier: $v, verdict: "error", reason: $r}; $now)' \
      --arg t "$t" --argjson n "$n" --argjson v "$v" --arg r "$why"
    local errors=
    errors=$(get --arg t "$t" --argjson n "$n" '[.tickets[$t].verifications[] | select(.worker_attempt == $n and .verdict == "error")] | length')
    # The worker's work is not at fault: a verifier that keeps failing goes
    # to the Artisan, without using up an attempt.
    [ "$errors" -lt "$VERIFIER_FAILURES_ALLOWED" ] || block "$t" "the verifier failed $errors times ($why)"
    say_again "$t"
  fi

  local record= shortstat= files= contract= acc=
  record="$RUN_DIR/$result_file"
  local record_json='{"unsure": ["The worker'"'"'s evidence record was missing or unreadable, so its uncertainties and decisions are unknown"]}'
  [ ! -f "$record" ] || record_json=$(jq -c 'if type == "object" then . else error("not an object") end' "$record" 2>/dev/null || echo "$record_json")
  acc=$(python3 -I "$SCRIPT_DIR/lib/criteria.py" align "$RUN_DIR/prompts/$id.$v.criteria.json" "$verdict" "$record") \
    || die "could not line the verdict up with #$t's criteria"
  # The built-screenshot criterion (#333): judged from the run folder, not by
  # the verifier. Met when every journey step the ticket changes (its plan
  # entry's steps; with none, any one) has a built screenshot stored there,
  # the files its evidence; unmet otherwise, naming the steps without one.
  # Matching the design is the Human check's call (screenshot_differences).
  local shots="" steps=""
  shots=$("$SCRIPT_DIR/built-screenshot.sh" stored --run-dir "$RUN_DIR" --record "$record") \
    || die "could not read #$t's built screenshots"
  steps=$(get --arg t "$t" '(.plan.tickets[$t].steps // []) | if type == "array" then map(strings) else [] end | tojson')
  acc=$(printf '%s' "$acc" | jq -c --argjson shots "$shots" --argjson steps "$steps" '
    def name: split(": ") | last | ascii_downcase;
    def has($s): any($shots[]; .step == $s or (.step | name) == ($s | name));
    (if $steps == [] then (if $shots == [] then ["the changed step"] else [] end)
     else [$steps[] | select(has(.) | not)] end) as $missing
    | map(if (.criterion | test("built[- ]screenshot"; "i")) | not then .
      elif $missing == [] then .met = true | del(.human) | del(.gate)
        | .evidence = ((.evidence | objects // {}) + {screenshots: [$shots[].files[]]})
      else .met = false | del(.human) | del(.gate)
        | .evidence = ((.evidence | objects // {})
            + {why: "no built screenshot stored in the run folder for \($missing | join(", ")) (built-screenshot.sh capture puts it there and in the record'"'"'s built_screenshots)"})
      end)') || die "could not apply the built screenshots to #$t's criteria"
  # A red recorded check: every criterion marked met that cites it is unmet;
  # one no criterion cites leaves no criterion shown met, nor any left to a
  # Human check or the merge gate (a broken build is not passed on to the
  # Artisan to try, nor merged to find out).
  acc=$(printf '%s' "$acc" | jq -c --argjson res "$cres" '
    def cited: [(.evidence | objects | .checks // []) | if type == "array" then .[] else . end | objects | .command];
    if ($res.recorded | not) then . else
      [$res.results[] | select(.passed | not)] as $red
      | if ($red | length) == 0 then . else
          ([.[] | cited[]]) as $all
          | [$red[] | select(.command as $c | $all | index($c))] as $named
          | map(if (.human == true or .gate == true) and ($named | length) == 0
              then del(.human) | del(.gate) | .evidence = ((.evidence | objects // {})
                + {why: ($red | map("recorded check `\(.command)` is red: \(.result)") | join("; "))})
            elif .met | not then . else
              cited as $mine
              | (if ($named | length) == 0 then $red else [$named[] | select(.command as $c | $mine | index($c))] end) as $hit
              | if ($hit | length) == 0 then .
                else .met = false
                  | .evidence = ((.evidence | objects // {})
                      + {why: ($hit | map("recorded check `\(.command)` is red: \(.result)") | join("; "))})
                end
            end)
        end
    end') || die "could not apply the recorded checks to #$t's criteria"
  # A red page-script check (#268): every criterion is unmet, with the page
  # and the error as the evidence.
  local pcheck=
  pcheck=$(get --arg t "$t" '.tickets[$t].verifications[-1].page_check // null | tojson') || pcheck=null
  acc=$(printf '%s' "$acc" | jq -c --argjson pc "$pcheck" '
    if $pc == null or $pc.passed != false then . else
      map(.met = false | del(.human) | del(.gate)
        | .evidence = ((.evidence | objects // {})
            + {why: ("page-script check failed: " + ($pc.errors | map("\(.file): \(.message)") | join("; ")))}))
    end') || die "could not apply the page-script check to #$t's criteria"
  # The change risk (#839): what selection.sh risk judged and ran, null where
  # test selection is not in effect. A red run of its extra tests or suite
  # makes every criterion unmet, as a red page-script check does.
  local risk=null
  if [ -n "$risk_file" ]; then
    risk=$(jq -c 'if type == "object" then . else error("not a record") end' "$RUN_DIR/$risk_file" 2>/dev/null) \
      || risk='{"risk": null, "reason": "not judged: the verifier did not run the change-risk step", "ran": "none"}'
    acc=$(printf '%s' "$acc" | jq -c --argjson r "$risk" '
      if $r.ran == "none" or $r.passed != false then . else
        map(.met = false | del(.human) | del(.gate)
          | .evidence = ((.evidence | objects // {})
              + {why: "the change-risk step'"'"'s \(if $r.ran == "suite" then "full suite" else "extra tests" end) failed: `\($r.command)` exited \($r.exit_code)"}))
      end') || die "could not apply the change risk to #$t's criteria"
    apply 'attempt_cost($t; "verify.\($v).risk"; $c)
      | .costs.workers_usd = ([.tickets[].cost_usd // 0] | add // 0)
      | .costs.total_usd = (.costs.workers_usd + .costs.orchestrator_usd)' --arg t "$t" --argjson v "$v" \
      --argjson c "$(printf '%s' "$risk" | jq '.judged.cost_usd // null')"
  fi
  shortstat=$(git -C "$MAIN" diff --shortstat "$base...$commit" | sed 's/^ *//')
  files=$(git -C "$MAIN" diff --numstat "$base...$commit" \
    | awk -F '\t' '{ printf "%s%s +%s -%s", (NR > 1 ? ", " : ""), $3, $1, $2 }')
  local integ=
  integ=$(integration_seen "$t" "$record_json" "$base")
  mkdir -p "$RUN_DIR/verify"
  contract="$RUN_DIR/verify/$t.$n.evidence.json"
  jq -n --arg t "$t" --argjson n "$n" --argjson v "$v" --arg commit "$commit" --arg base "$base" \
    --arg shortstat "$shortstat" --arg files "$files" --argjson now "$(state_now)" \
    --arg model "$vmodel" \
    --slurpfile st "$FILE" --slurpfile verdict "$verdict" \
    --argjson acc "$acc" --argjson record "$record_json" --argjson checks "$cres" --argjson integ "$integ" --argjson risk "$risk" \
    '$st[0] | ($verdict[0]) as $verdict | '"$CONTRACT_FILTER" >"$contract" \
    || die "could not build the evidence contract for #$t"

  # A pass with criteria only a person can verify: they move to the agent
  # ticket's Human check first (to-plan.sh split-human-check: created, or the
  # open one added to; a repeat changes nothing) and the agent ticket says
  # so, then the verdict is recorded with it. A split or comment that fails
  # records nothing: judge again (a crash just after the comment repeats it).
  # What the steps below judge the contract by, in one read (#185): the
  # verdict and acceptance it reads are never changed by the writes below.
  local hc="" hcrit="" hdiff="" cverdict="" cagrees="" creason=""
  state_fields "$contract" cverdict hcrit hdiff cagrees creason -- '[.verdict,
      ([.acceptance[] | select(.human == true) | .criterion] | tojson),
      ([.screenshot_differences[]? | "Built screenshot of \(if .step == "" then "a changed step" else .step end) matches its design screenshot by eye (the verifier saw: \(.difference))"] | tojson),
      ([.acceptance[] | select(.unmeetable.verifier_agrees == true)] | length),
      (([.acceptance[] | select((.met | not) and .human != true and .gate != true) | .criterion] | first) as $u
        | (if $u == null then "" else "the verifier found \(.criteria_total - .criteria_met - (.criteria_human // 0) - (.criteria_gate // 0)) of \(.criteria_total) criteria unmet, first: \($u)" end) as $unmet
        | (if (.process_failures | length) == 0 then "" else "the record fails the process checks, first: \(.process_failures[0])" end) as $proc
        | [$unmet, $proc | select(. != "")] | join("; "))]' \
    || die "could not read the evidence contract for #$t"
  if [ "$cverdict" = pass ] && [ "$hcrit" != "[]" ]; then
    if [ -n "$tpath" ]; then
      jq '.unsure += ["Only a person can verify \(.criteria_human) of its criteria, and it has no tracker ticket to split them from: move them into a Human check by hand"]' \
        "$contract" >"$contract.tmp" && mv "$contract.tmp" "$contract"
    else
      hc=$(split_human_check "$t" "$hcrit") || exit 1
      jq --arg hc "$hc" '.human_check = $hc' "$contract" >"$contract.tmp" && mv "$contract.tmp" "$contract"
    fi
  fi
  # Differences from the design screenshot (#333) join the Human check as
  # items of their own; the agent ticket keeps its criteria. With no tracker
  # ticket they stay in unsure, which says so.
  if [ "$cverdict" = pass ] && [ "$hdiff" != "[]" ]; then
    if [ -n "$tpath" ]; then
      jq '.unsure += ["Its built screenshots differ from the design, and it has no tracker ticket to add them to: check them by eye in a Human check made by hand"]' \
        "$contract" >"$contract.tmp" && mv "$contract.tmp" "$contract"
    else
      hc=$(split_human_check "$t" "$hdiff" --add) || exit 1
      jq --arg hc "$hc" '.human_check = $hc' "$contract" >"$contract.tmp" && mv "$contract.tmp" "$contract"
    fi
  fi

  if [ -n "$hc" ]; then
    # Said on the agent ticket before the verdict is recorded, so a comment
    # that fails stops here and judging again posts it. Nothing is ticked for
    # them: they are the Human check's now.
    gh issue comment "$t" -R "$repo" --body "$(jq -r --arg hc "$hc" '
      (if .criteria_human == 0 then empty else
        "The verifier marked \(.criteria_human) of this ticket'"'"'s criteria as needing a human check (only a person can verify them), so they moved to Human check #\($hc), for the next slice gate:",
        "", (.acceptance[] | select(.human == true) | "- \(.criterion): \(.evidence.why // "no reason given")") end),
      (if (.screenshot_differences | length) == 0 then empty else
        (if .criteria_human == 0 then empty else "" end),
        "The verifier saw these differences between the built and design screenshots. Whether the build matches the design is for Human check #\($hc) to judge by eye:",
        "", (.screenshot_differences[] | "- \(if .step == "" then "a changed step" else .step end): \(.difference)") end)' "$contract")" >/dev/null 2>&1 \
      || die "could not comment on #$t that its criteria moved to Human check #$hc; nothing recorded, judge again"
  fi

  apply '.tickets[$t].evidence = $ev[0]
    | .tickets[$t].verifications[-1] |= (.verdict = $ev[0].verdict
        | if ($ev[0].verifier.open_decisions | length) == 0 then .
          else .open_decisions = [$ev[0].verifier.open_decisions[] | . + {question: null}] end)
    | event({event: "verified", ticket: $t, attempt: $n, verifier: $v, verdict: $ev[0].verdict,
             met: $ev[0].criteria_met, total: $ev[0].criteria_total}
             + ([$ev[0].acceptance[] | select(.gate == true) | .criterion] | if length > 0 then {gate: .} else {} end)
             + ([$ev[0].acceptance[] | select(.after_merge == true) | .criterion] | if length > 0 then {after_merge: .} else {} end); $now)
    | reduce ($ev[0].acceptance[] | select(.unmeetable != null)) as $c (.;
        event({event: "criterion-unmeetable", ticket: $t, attempt: $n, criterion: $c.criterion,
               why: $c.unmeetable.why, verifier_agrees: $c.unmeetable.verifier_agrees}; $now))
    | reduce ($ev[0].acceptance[] | select((.met | not) and (.guardrail // "") != "")) as $c (.;
        event({event: "guardrail-fired", guardrail: $c.guardrail, ticket: $t, attempt: $n,
               criterion: $c.criterion, by: "verifier"}; $now))
    | if ($ev[0].human_check // null) == null then . else
        ($ev[0].human_check) as $h
        | join_human_check($h; $t; $title)
        | event({event: "human-check-split", ticket: $t, attempt: $n, human_check: $h,
                 criteria: [$ev[0].acceptance[] | select(.human == true) | .criterion]}; $now)
      end' \
    --arg t "$t" --argjson n "$n" --argjson v "$v" --slurpfile ev "$contract" \
    --arg title "Human check: $ttitle (#$t)"
  remove_worktree "$wt"

  if [ "$cverdict" = fail ]; then
    # A criterion missed is a failed attempt: a fresh worker gets the
    # verifier's findings (wave.sh dispatch), or, after the last attempt,
    # the Artisan gets the ticket.
    # The next step is kept with the verdict, so judging again says the same.
    if [ "$hands_on" = true ]; then
      # A hands-on ticket is the Artisan's: no fresh worker, no attempt used.
      # It goes back to them with what the verifier found (human.sh verdict).
      apply '.tickets[$t] |= (.status = "queued" | .human.done_at = null
          | .human.feedback += [{round: $n, unmet: [$e[0].acceptance[] | select((.met | not) and .human != true and .gate != true) | .criterion]}])
        | .tickets[$t].verifications[-1].next = "human"
        | event({event: "human-feedback", ticket: $t, attempt: $n}; $now)' \
        --arg t "$t" --argjson n "$n" --slurpfile e "$contract"
    elif [ "$cagrees" -gt 0 ]; then
      # The worker said no worker could meet a criterion here and the
      # verifier agrees (#186): another attempt would fail the same way. The
      # ticket goes to an exception gate (reason "unmeetable") and uses no
      # further attempt until the Artisan answers it.
      apply '[$e[0].acceptance[] | select(.unmeetable.verifier_agrees == true)
          | {criterion, why: .unmeetable.why, verifier_why: (.evidence.why // null)}] as $u
        | ("the verifier agrees no worker can meet \($u | length) of \($e[0].criteria_total) criteria here, first: \($u[0].criterion)") as $r
        | .tickets[$t] |= (.status = "blocked" | .pid = null | .blocked_reason = $r
            | .unmeetable = {status: "open", attempt: $n, verifier: $v, criteria: $u})
        | .tickets[$t].verifications[-1].next = "unmeetable"
        | .decisions += [{id: ((.decisions | length) + 1), kind: "exception", reason: "unmeetable", ticket: $t,
            question: "Ticket \($t): \($r). Split each into a Human check or a new ticket, rewrite it, drop it with a reason, or retry anyway; or bypass or defer its exception gate?",
            status: "waiting", at: $now}]
        | event({event: "blocked", ticket: $t, reason: $r}; $now)' \
        --arg t "$t" --argjson n "$n" --argjson v "$v" --slurpfile e "$contract"
    else
    apply 'failed_attempt($t; $r; $now)
      | .tickets[$t].verifications[-1].next = (if .tickets[$t].status == "queued" then "retry" else "blocked" end)' --arg t "$t" --arg r "$creason"
    fi
    # Work that failed is on the audit trail too: the same contract, on the ticket.
    local body="$RUN_DIR/verify/$t.$n.comment.md"
    if ! "$SCRIPT_DIR/evidence.sh" comment "$RUN_DIR" "$t" >"$body" \
      || ! gh issue comment "$t" -R "$(run_repo)" --body-file "$body" >/dev/null 2>&1; then
      echo "verify.sh: could not post the evidence on #$t; it is in the state file" >&2
    fi
  fi
  say_again "$t"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  start) cmd_start "$@" ;;
  judge) cmd_judge "$@" ;;
  *) usage ;;
esac
