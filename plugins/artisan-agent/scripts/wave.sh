#!/usr/bin/env bash
# A run's waves: its integration worktree, the orchestrator that runs each
# wave, and the orchestrator's steps for one ticket. The two tiers and who
# calls what: ${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/SKILL.md and
# references/orchestrator.md beside it. State file: references/state-file.md.
#
# Usage, from the Run chat:
#   wave.sh start <run-dir> [--base REF]
#       create the integration branch (from REF; by default, with an origin,
#       from origin/<the main checkout's branch> after fetching it, else from
#       that branch as it is; a failed fetch exits 1, #377) and the run's integration worktree beside the repo, at
#       <repo>-wt/run-<run-id>; record both. Prints the worktree. Idempotent.
#       A new worktree runs the run's worktree_setup first (#252); a failing
#       one exits 6 with the setup failure, records an
#       integration-setup-failed event and removes the worktree (and the
#       branch, if this start made it): run start again once it is fixed.
#   wave.sh launch <run-dir> [--resume] [--handoff] [--model M] [--estimate-usd N] [-- claude args...]
#       launch the next wave's orchestrator: a detached headless claude -p
#       under run-ticket.sh --role orchestrator, in the integration worktree.
#       Its --max-turns scales with the wave (#175): orchestrator_turns.base
#       + per_ticket x T + per_ci_gate x G (orchestrator_max_turns, below).
#       Its estimate is --estimate-usd, else the plan's orchestrator.estimate_usd,
#       else its turns x orchestrator_usd_per_turn (#216); run-ticket.sh caps it
#       at twice that. Launch prints its turns, estimate and cap on stderr.
#       Its session is named "<repo> · Wave <n> · <plan title>" (#189,
#       orchestrator_name in lib/wave-lib.sh), with " (resumed)" or
#       " (handoff k)" on a later attempt at the same wave; the name is
#       recorded in orchestrators[], its exit record and status's first line,
#       and the prompt's first line names the wave, repo, run and plan.
#       The state lock passes to the orchestrator's runner for the wave.
#       Prints "orchestrator-w<wave> <attempt> <runner-pid>", then (not on
#       --handoff) "next: start wave.sh wait <run-dir> as a background task,
#       then end the turn" on stderr (#237). 12: the run
#       halted (a whole wave failed); --resume is the Artisan's decision to
#       carry on, and clears the halt. --handoff is for drain.sh handoff
#       only: the running orchestrator, having recorded its hand-off, launches
#       the next attempt of the same wave and hands it the lock (6 from anyone
#       else); the wave's guardrails are not read again. Launch runs the usage
#       guard first (budget.sh guard), the guard's step between waves, when no
#       orchestrator's sweep is running: 18 parked on plan usage, 17 the
#       overrun gate; nothing launches. Not on --handoff (the sweep covers it).
#       First it judges the last orchestrator's exit, as status does, and
#       carries out the Artisan's answer to an orchestrator-exit decision
#       (resume, retry, halt); 23 while one waits (--resume answers it
#       "resume").
#       Then (not on --handoff) it starts the recorded suite on the suite
#       host against the integration tip (worker-suite.sh preflight, #423):
#       failing within its seconds is a host whose build is broken, which
#       would fail every worker the same way. 24: nothing launched, a
#       preflight-failed event logged, and the reason and the log's last
#       lines on stderr. A host that doesn't answer, or no recorded checks,
#       is no refusal.
#   wave.sh relaunch <run-dir> [--why W]
#       the Run chat stops the running orchestrator at its next safe point
#       and launches the wave again on the plugin it has loaded (#910): to
#       move a run onto a new plugin version, or to make the orchestrator act
#       on something it missed. It writes relaunch.json in the run folder,
#       waits until no wave.sh merge or resolved is running (the merge hold,
#       merge.hold), no conflict waits on this orchestrator's resolution
#       (resolve.outcome pending; the hold stays free so resolved can finish
#       it) and no local merge gate runs (a detached CI gate may keep
#       running), stops the orchestrator's runner, waits for its exit and
#       runs this script's launch. The exit is judged clean (exit.relaunch, a
#       relaunch event): no restart is counted and no decision queued. The
#       new orchestrator is named "(relaunched)" and told to dispatch the
#       pending urgent tickets (lever.sh pending) before anything else.
#       6: no orchestrator is running. 3: the safe point or the exit did not
#       come within ARTISAN_RELAUNCH_WAIT seconds (default 3600). Otherwise
#       launch's own codes and output.
#   wave.sh wait <run-dir> [--timeout SECONDS]
#       block until the last orchestrator has ended (default at most 6600
#       seconds, then 3: wait again), then print "orchestrator: <state>". The
#       chat runs it as a background task so the orchestrator's exit wakes it.
#       While it waits it keeps "<pid> <orchestrator-id> <attempt>" in the
#       run folder's waiter.pid (#237), removed when it exits. It also
#       returns, with the orchestrator still running, at each red merge gate
#       (#447): "red merge gate: #<t>: failing: <tests>; <what happens next>",
#       or "unreadable merge gate: #<t>: ..." when the gate named no test.
#       Wait again to keep watching; status lists unreadable gates.
#       It returns the same way once the sweep has logged a finding or
#       question (#603): it waits ARTISAN_FINDINGS_SETTLE seconds (default 30)
#       for the ones that come with it, then prints one line each,
#       "finding from #<t>: <title> (why: <why>)" or "question from #<t>:
#       <title> (why: <why>)", the why left out when it has none. Each is
#       printed once, by whichever waiter sees it first (findings.seen in the
#       run folder); any not yet printed come before the end line.
#   wave.sh status <run-dir>
#       how the run stands, from files only: the orchestrator's exit record
#       and classification, then (once it has ended) the reconciler (git, the
#       sweep, the tracker). First line "orchestrator: <state>", second
#       "next: <launch|wait|halted|decide|parked|stranded|blocked|done>"
#       ("next: wait (no waiter running: start wave.sh wait <run-dir> in the
#       background)" while the orchestrator runs and no live wave.sh wait in
#       waiter.pid waits on it, #237), then a
#       ticket table (a returned ticket's status is its stage: verifying,
#       waiting for the merge gate, behind the tickets in it, or in the merge
#       gate, #978), after a "Human checks: N open (next slice gate, end
#       gate, or how many at each)" line when any is open (references/human-checks.md: a Human
#       check is never waited on, so the run can be done with it open).
#       The header ends with "Estimated finish:" and "Based on:" lines
#       (stages.sh estimate, #996) while any ticket is unmerged.
#       Last comes the status view (stages.sh status, #710): a "Time by
#       stage:" line, then each open ticket's stage, the minutes in it, what
#       it waits on and the tool failures its workers worked around, then,
#       when anything is slow, a "Slow:" section saying why (#907): failed
#       attempts, one line per cause naming its tickets; verifiers stopped at
#       their deadline; workers' suite runs over 10 minutes; urgent tickets
#       waiting past one sweep. Nothing slow, no section.
#       "parked" (with a line naming it) means the merge gate
#       on CI got no verdict ("parked ci: ...", cleared with unpark-ci), or
#       merging is parked on a red base and nothing else can run ("parked
#       base: ...", cleared with unpark-base; with work on the frontier, next
#       is launch and the line still shows), or only a hands-on
#       ticket the Artisan is building, and work behind it, is left
#       (human.sh parked), or everything left waits behind open reviews
#       ("waiting on N reviews", gate-action.sh parked), or dispatch is
#       parked on plan usage (budget.sh parked, the guard's last word: a "parked <window>" line,
#       printed with the reviews line when both hold; each logs one "parked"
#       event whose reason says which). "stranded" means only tickets that
#       wait for good behind a dropped or resliced one are left: one line per
#       blocker ("#12 dropped: #14, #15 can't start") and the command that
#       sends them back to triage (gate-action.sh send-back); "blocked" is
#       any other cause. A waiting risk gate (drain.sh gate) holds only its
#       ticket's dependents: next is still launch while the frontier has work.
#       An urgent ticket still to dispatch (lever.sh urgent) is work too, though
#       never on the frontier (#205): next is launch, with an "urgent: #<t>
#       pending dispatch on the extra slot" line, or "urgent: #<t> waits
#       for the extra slot (held by #<u>)" while another urgent ticket holds
#       the one slot above Max Agents.
#       While next is launch or wait, each frontier ticket the wave picker
#       holds back gets its "held #<t>: <why>" line (wave-width.sh pick), so
#       a wave serialised by a ticket with no expected_files shows (#660).
#       Status never writes the usage guard's state and never touches the
#       tracker for it: the guard runs in the orchestrator's sweep and in
#       launch, and a "usage guard: <verdict>, since <time>" line says
#       what it last found.
#       The orchestrator never fails silently (#171): once it has ended, its
#       exit is judged once. A clean end leaves every ticket its wave
#       dispatched with a final status; anything else (a nonzero exit,
#       error_max_turns, a budget or deadline limit, no completion line, a
#       ticket with no verdict, or verified but not merged) queues an
#       orchestrator-exit decision and event, and next is "decide" (after
#       "halted" only), with an "orchestrator-exit: <cause> in wave <n>
#       (<tickets>): <detail>" line. The orchestrator's runner judges it first
#       in its exit hook (judge-exit, #184); whichever judges first, one exit
#       gives one decision and one event.
#
# Usage, from the orchestrator's runner (run-ticket.sh's exit hook):
#   wave.sh judge-exit <run-dir> <orchestrator-id> <attempt> --exit-record PATH
#       sweep, then judge that orchestrator's exit as status does (#184),
#       from its exit record at PATH (the runner's temp file, moved into
#       place after), writing as the runner's pid, which holds the lock;
#       print the orchestrator-exit line, if one waits. Nothing for an
#       orchestrator already judged or handed off.
#
# Usage, from the orchestrator:
#   wave.sh dispatch <run-dir> <ticket> [--brief TEXT]
#       refuse a Human check (1: it is answered at a gate, never built), and
#       ignore one as a blocker; refuse unless the ticket is in scope (4), queued, every blocker is
#       merged into the integration branch or closed (5), a slot is free
#       under Max Agents (9) and its expected files overlap no ticket in
#       flight or returned (10, wave-width.sh check), and budget.sh
#       guard passes (12 halted, 17 the overrun gate, 18 parked on plan
#       usage); then branch a
#       worktree from the integration tip and launch the worker with
#       /artisan-agent:implement. A retry is a fresh worker on the same
#       branch, given the failed attempt's evidence, and only once the
#       failed attempt's session has ended (8 until then). Prints its pid.
#       A settings file in the last attempt's worktree whose JSON equals
#       HEAD's is restored first, as merge does.
#       An urgent ticket (lever.sh urgent) takes the one extra slot above Max
#       Agents (9 while another urgent ticket holds it), skips the blocker and
#       overlap checks and branches from main; keeps the guard and its cost cap.
#       A ticket the Artisan stopped and steered (lever.sh steer) is dispatched
#       again like a retry, with their notes in its prompt.
#   wave.sh merge <run-dir> <ticket>... [--wait SECONDS]
#       A .claude/settings.json or settings.local.json in the integration
#       worktree whose JSON equals HEAD's is restored from HEAD first (a
#       settings-restored event, #984); any other change refuses (1).
#       the merge gate is a queue (#703): with merge batching on, the gate
#       free and the run not parked, the tickets named are joined by every
#       other verified ticket waiting (returned, passing verdict at its branch
#       tip, not urgent, no resolve or ci_retry on record, not left out at
#       this attempt), in ticket order; a first-named ticket that is any of
#       those merges alone. Each merge-gate event names its tickets.
#       several tickets, ready together, are a merge batch (#167; merge_batch
#       in host.json, merge-gate.sh batch, default on): each is checked as
#       below, they are merged --no-ff in order and the tip is gated once.
#       Green merges them all; red is split (the first half's tip is gated,
#       a green half merges, a red one is halved again) until the ticket
#       whose merge turns a green tip red is found: it alone is undone and
#       blocked, and the tickets after it are merged afresh without it and
#       gated again. A ticket that conflicts while building is left out, to
#       be merged alone (the conflict path below). A ticket whose branch
#       carries an undone merge (a "Merge #<n> (...) into <integration
#       branch>" commit the integration branch no longer has, #573) is never
#       merged: it is blocked with an exception decision, left out of a merge
#       batch, and a ticket merging alone exits 6. Prints one line per
#       ticket: "#<t> merged <commit>", "#<t> red" or "#<t> left out:
#       conflict in <paths>; merge it alone (...)". 0 none red, 7 one red,
#       19 parked on CI (the tickets not merged stay returned; merge them
#       again after unpark-ci), 20 a gate still running: merge again naming
#       any of the merge batch's tickets. With merge_batch off, only the first
#       ticket merges, alone. One ticket is a merge batch of one:
#       merge a completed worker's branch --no-ff into the integration
#       branch in the integration worktree, run the merge gate (the plan's
#       suite command there, or on a machine whose merge gate runs on CI,
#       merge-gate.sh, the project's gate workflow on the merge commit; never
#       the suite here), record the merge with the gate's record and remove
#       the worker's worktree. A local gate whose tickets are all low risk,
#       with test_selection on and a selected_tests_command, runs the union
#       of their selections (the floor of the merge plus each verifier's
#       extra tests) in the suite's place (#841); any other gate runs the
#       suite. The merge-gate event and the suite record say which, as scope
#       (selection or full). Prints the merge commit. The gate runs
#       detached (merge-gate.sh start) and writes its outcome under results/;
#       this call waits for it at most SECONDS (default 60), so no call nears
#       a 2-minute Bash timeout. 20: the gate is still running (or another
#       ticket's gate is in progress, named): wait-any.sh, then merge again,
#       which finishes that same gate, waits on it again, resumes a CI gate
#       whose runner died on its same run and branch, or (a gate that died
#       with nothing to wait on) undoes it and gates the merge commit again. 8: the worker is still running. 13: not verified (no
#       passing verdict from verify.sh for this attempt and commit; nothing
#       changes). 11: a conflict, left in
#       progress for its one /artisan-agent:resolve-conflicts try (then
#       wave.sh resolved; the conflicted paths are a JSON array in the state
#       file's conflict event, exactly as git reports them). 6: refused, or a conflict after that try was used,
#       7: suite red, or CI red: failure or timed_out (both mark the ticket
#       blocked and queue a decision). 19: parked on CI: CI gave no verdict
#       (none in time, unreachable, or a run cancelled or the like), so the
#       merge is undone, the ticket stays returned and nothing merges or
#       dispatches until unpark-ci; a gate a crash cut short is undone here
#       and gated again.
#       Before a red CI gate counts (#195), merge-gate.sh reruns its failed
#       jobs and gates the base (the integration tip before the merge, or
#       the merge batch's base) at once: a green rerun merges as flaky
#       (0, no attempt used; its failing tests are quarantined with a fix
#       ticket each when ci_gate.quarantine_file is set, #791, else a
#       flaky-test finding for triage); a base that
#       fails the same tests undoes the merge and parks merging (19, "the
#       base is red": base_park and a base-red decision; the tickets stay
#       verified, no attempt used, dispatch carries on) until unpark-base;
#       after merges gated on their selection since the last full green
#       run, the red base is a miss (#844, lib/miss-lib.sh): split to the
#       ticket (with an interaction miss's partner), no decision, and the
#       miss's rework merges through the park and clears it;
#       only failures new against the base are charged (7, as above). Each
#       CI gate logs a ci-wait event (minutes from its start to its outcome).
#       While a gate runs, new work branches from the commit before its merge,
#       and the integration branch stays there too (#788): the merge is built
#       and gated with the integration worktree detached (on CI, on its ci/*
#       branch), and only a green gate fast-forwards the branch to it.
#       An attempt that did not complete is a failed attempt: queued for a
#       fresh worker, or blocked once it has used its attempts (6).
#   wave.sh resolved <run-dir> <ticket> [--gave-up REASON] [--wait SECONDS]
#       after /artisan-agent:resolve-conflicts: commit the resolved merge and
#       run the gate as merge does (20: still running; merge finishes it). 6: still conflicted, markers, unstaged
#       changes or untracked files left, or gave up (the merge is aborted
#       and the untracked files removed); 7: suite red, or CI red. Either way
#       the ticket is blocked with its branch and worktree kept. 19: parked on
#       CI, as merge (the resolved merge commit is the one retried).
#   wave.sh unpark-base <run-dir> [--by NAME]
#       the Artisan has fixed the base: clears a park on a red base and
#       decides its base-red decision; the parked tickets, still verified,
#       are merged afresh by the next merge. 6: not parked on a red base.
#       To send the parked tickets back to workers instead (the merge's
#       failure is theirs): state.sh decide <run-dir> <id> retry --note TEXT (#457).
#   wave.sh unpark-ci <run-dir> [--by NAME]
#       the Artisan clears a park on CI: the parked ticket's next merge
#       retries the gate on the same merge commit. 6: not parked on CI.
#   wave.sh park-idle <run-dir>
#       the orchestrator asks whether it may finish (#823): 0 when the run is
#       parked on CI and no worker is in flight and no merge gate runs; prints
#       the returned tickets still to verify. It then verifies them and exits;
#       the exit is clean (exit.parked "ci"), counts no restart and frees the
#       lock for unpark-ci. 1: not idle.
#       Also 0, "idle: paused", when the run is paused (lever.sh pause) with
#       nothing in flight, left to verify or merge, or urgent to dispatch.
#   wave.sh block <run-dir> <ticket> <reason>
#       block a returned ticket the orchestrator won't merge (its diff misses
#       the expected output): queues an exception decision, logs the event.
#   wave.sh close <run-dir> <ticket>
#       post the evidence contract on the ticket (evidence.sh comment), write
#       the Artisan's criteria changes at an exception gate onto its criteria
#       (rewritten, or struck through as dropped or moved: criteria.py mark,
#       #220) and tick its met ones, where they live (the body, or the triage
#       comment they are in: lib/criteria-lib.sh), close it, then delete on the
#       remote the ticket branches the run pushed whose tickets are done
#       (pushed.sh prune, #211; a failed delete warns, the next sweep retries).
#   wave.sh report <run-dir>
#       the wave report (JSON) the orchestrator writes as its result file;
#       ci_wait has the minutes each merge waited on CI and their total.
#       Halts the run first if every ticket dispatched in this wave failed.
#
# Environment:
#   ARTISAN_WRITER_PID      the long-lived pid writing state (the chat's
#                           session between waves; set for the orchestrator)
#   ARTISAN_CLAUDE_ARGS     extra arguments, split on whitespace, added to
#                           every orchestrator and worker session
#   ARTISAN_MAX_BUDGET_USD  ceiling on any one session's --max-budget-usd
#                           (for trials; caps are otherwise twice the estimate)
#   ARTISAN_MERGE_POLL_SECONDS  how often merge and resolved look for the
#                           merge gate's outcome while they wait (default 0.5;
#                           tests set it shorter)
#   ARTISAN_WAIT_INTERVAL   seconds between wave.sh wait's looks (default 5)
#   ARTISAN_MERGE_HOLD_WAIT seconds merge and resolved wait for a relaunch's
#                           merge hold before exiting 3 (default 90)
#   ARTISAN_RELAUNCH_WAIT   seconds relaunch waits for the safe point, and
#                           again for the exit (default 3600)
#
# Exit status: 0 ok, 1 error, 2 usage, 3 lock held or an orchestrator still
# running (relaunch: no safe point or exit in time; merge, resolved: a
# relaunch held the merge hold), 4 outside the scope, 5 a blocker not
# merged, 6 merge refused or conflicted, or a worktree_setup failure (dispatch, start), 7 suite red,
# 8 worker still running, 9 no free slot, 10 expected files overlap,
# 11 conflict awaiting its one resolution try,
# 12 the run is halted, 13 not verified, 15 the login would expire mid-run,
# 17 the overrun gate holds dispatch, 18 parked on plan usage, 19 parked on
# CI, 20 the merge gate is still running, 21 launch: main changed a product
# guardrail but the run's base is not in it, a decision is waiting, 23 launch:
# an orchestrator-exit decision is waiting, 25 dispatch: the run is paused,
# 24 launch: the suite host failed
# its preflight. One table of every code, with
# verify.sh's: scripts/README.md, "Exit status".
#
# Portable to bash 3.2 (macOS) and Linux. Needs git, jq, python3, gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/wave-lib.sh
. "$SCRIPT_DIR/lib/wave-lib.sh"
# shellcheck source=lib/config-lib.sh
. "$SCRIPT_DIR/lib/config-lib.sh"   # the template's defaults (orchestrator_turns)
# shellcheck source=lib/headless-lib.sh
. "$SCRIPT_DIR/lib/headless-lib.sh"   # headless_args: never a permission prompt (#187)
# shellcheck source=lib/criteria-lib.sh
. "$SCRIPT_DIR/lib/criteria-lib.sh"   # criteria_read/criteria_write: criteria where they live (#215)
# shellcheck source=lib/paths-lib.sh
. "$SCRIPT_DIR/lib/paths-lib.sh"   # paths_overlap: the retry brief's merged-since line (#708)
# shellcheck source=lib/remote-suite-lib.sh
. "$SCRIPT_DIR/lib/remote-suite-lib.sh"   # suite_host_is_local: the worker brief's machine line (#438)
# shellcheck source=lib/adr-lib.sh
. "$SCRIPT_DIR/lib/adr-lib.sh"   # governing_adrs: the ADRs the worker brief names (#613)
# shellcheck source=lib/miss-lib.sh
. "$SCRIPT_DIR/lib/miss-lib.sh"   # find_miss: a red base after selection merges is a miss (#844)
# shellcheck source=lib/process-skills.sh
. "$SCRIPT_DIR/lib/process-skills.sh"   # PROCESS_SKILLS: the worker brief names each (#834)
state_require_jq

DEFAULT_ORCHESTRATOR_MODEL=claude-sonnet-5-5
SESSION_TOOLS="Bash,Read,Write,Edit,Glob,Grep,Skill,Agent"

usage() { state_usage "$0"; }
die() { state_die 1 "wave.sh: $*"; }

MERGE_POLL_SECONDS=${ARTISAN_MERGE_POLL_SECONDS:-0.5}
# How long merge and resolved wait for the merge hold a relaunch holds (#910).
MERGE_HOLD_WAIT=${ARTISAN_MERGE_HOLD_WAIT:-90}
case "$MERGE_POLL_SECONDS" in   # a number of seconds: digits, then at most one . and digits
  ''|.*|*.|*.*.*|*[!0-9.]*)
    state_die 2 "wave.sh: ARTISAN_MERGE_POLL_SECONDS must be a number of seconds, got: $MERGE_POLL_SECONDS" ;;
esac

# ----------------------------------------------------------------- helpers

# orchestrator_config: the plan's orchestrator settings as JSON
# (orchestrator_settings: templates/config.yml's for any the plan lacks).
orchestrator_config() {
  local defaults=""
  defaults=$(config_yaml_json "$CONFIG_TEMPLATE") || die "unreadable defaults: $CONFIG_TEMPLATE"
  get -c --argjson d "$defaults" "$CONFIG_JQ_DEFS"'.plan.config | orchestrator_settings($d)'
}

# orchestrator_max_turns: the --max-turns launch gives a wave's orchestrator
# (#175): base + per_ticket x T + per_ci_gate x G. T is the tickets the wave
# can take: the scope's tickets not merged or blocked, at most Max Agents, at
# least 1. G is T when this machine's merge gate runs on CI, else 0. The three
# numbers are the plan's config orchestrator_turns, else templates/config.yml's.
orchestrator_max_turns() {
  local cfg="" mode="" ci=0
  cfg=$(orchestrator_config) || exit 1
  mode=$(run_gate_mode 2>/dev/null) || mode=local
  [ "$mode" != ci ] || ci=1
  get --argjson c "$cfg" --argjson ci "$ci" "$CONFIG_JQ_DEFS"'
    ([.plan.scope[] as $t | .tickets[$t].status // "queued"
      | select(. != "merged" and . != "blocked")] | length) as $open
    | ([[$open, (.plan.max_agents // 5)] | min, 1] | max) as $t
    | $c | orchestrator_turns_for($t; $ci)'
}

# gate_allowance_seconds: expected gate minutes x the merges still to make
# (tickets queued, in flight or returned), in seconds (#312). The minutes are
# the slowest of the gate workflow's recent runs when the gate runs on CI
# (merge-gate.sh minutes); with no history, or a local gate, DEFAULT_GATE_MINUTES.
# The basis goes to stderr, so a launch says what it added.
DEFAULT_GATE_MINUTES=10
gate_allowance_seconds() {
  local merges="" mins="" src="default" wf="" repo="" m=""
  merges=$(get '[.tickets[]? | select(.status == "queued" or .status == "in_flight" or .status == "returned")] | length')
  mins=$DEFAULT_GATE_MINUTES
  if [ "$(run_gate_mode 2>/dev/null)" = ci ]; then
    wf=$(get '.plan.config.ci_gate.workflow // empty')
    repo=$(get -r '.repo // empty')
    if [ -n "$wf" ] && [ -n "$repo" ] \
       && m=$("$SCRIPT_DIR/merge-gate.sh" minutes --provider "$(ci_provider)" --repo "$repo" --workflow "$wf" 2>/dev/null) \
       && [ "$(jq -r '.slowest != null' <<<"$m")" = true ]; then
      mins=$(jq -r '.slowest' <<<"$m") src="slowest of the last $(jq -r '.runs' <<<"$m") gate runs"
    fi
  fi
  echo "wave.sh: orchestrator deadline +$mins min x $merges merge(s) for the merge gate ($src)" >&2
  awk -v m="$mins" -v n="$merges" 'BEGIN { printf "%d\n", m * n * 60 }' # portable: numbers only
}

# orchestrator_estimate turns: the orchestrator's estimate in dollars when
# neither --estimate-usd nor the plan's orchestrator.estimate_usd gives one
# (#216): its turn limit x orchestrator_usd_per_turn, so its dollar cap
# (twice the estimate, run-ticket.sh) grows with its turn limit.
orchestrator_estimate() { # turns
  local cfg=""
  cfg=$(orchestrator_config) || exit 1
  jq -rn --argjson c "$cfg" --argjson turns "$1" "$CONFIG_JQ_DEFS"'$c | orchestrator_estimate_for($turns)'
}

# halt_if_wave_failed: once nothing in the current wave is still in flight,
# returned or waiting to retry, every ticket dispatched in it (two or more)
# failed, and none of them passed verification, the run halts: a decision for
# the Artisan, and no wave launches until they resume it. A ticket failed when
# it is blocked for any reason but its worker's own design question (result
# status "blocked"). One verifier's pass for a ticket's current attempt
# (a pass from an earlier attempt or wave doesn't count), merged or not (a red suite or CI gate
# can block a verified ticket at its merge), means the wave did not fail
# whole: something downstream of the workers works, and each failed ticket
# keeps its own handling (retry, exception gate). A one-ticket wave failing
# is that ticket's own exception decision. The decision lists each failed
# ticket with its reason. Idempotent.
halt_if_wave_failed() {
  apply '
    current_wave as $w
    | [.tickets | to_entries[] | select(.value.wave != null and .value.wave == $w)] as $d
    | if $w == 0 or .halted != null or ($d | length) < 2
         or ([$d[] | select(.value.status != "blocked" or .value.result.status? == "blocked")] | length) > 0
         or any($d[]; .value | verified_pass) then .
      else ([$d[].key]) as $ts
        | ($d | map("#\(.key): \(.value.blocked_reason // ((.value.failures // []) | last | .reason?) // "see its decision")") | join("; ")) as $why
        | .halted = {wave: $w, tickets: $ts, at: $now,
                     reason: "every ticket dispatched in wave \($w) failed"}
        | .decisions += [{id: ((.decisions | length) + 1), kind: "halt",
            question: "Wave \($w) failed whole (\($ts | map("#" + .) | join(", "))), and none of its tickets passed verification: \($why). Something upstream is likely wrong. Recommended: look at the blocked tickets for a shared cause (a broken base, a missing setup step, a bad spec) and fix it before resuming; resume as is, reslice or end the run?",
            status: "waiting", at: $now}]
        | event({event: "halted", wave: $w, tickets: $ts}; $now)
      end'
}

# ------------------------------------------------- the orchestrator's exit

# The orchestrator never fails silently (#171). Once it has ended, its exit is
# judged once: a clean end to its wave leaves every ticket the wave dispatched
# with a final status (merged, blocked with a decision, parked, or requeued
# with a reason); anything else is unclean. An unclean exit is restarted
# without a decision (#707): it marks restart_pending, which makes the next
# step launch, and logs an `orchestrator-restart` event, up to the config's
# orchestrator_restarts per wave (default 2). A park on CI, usage, the base or
# a review holds the restart until it lifts. Not for "unmerged" (a clean exit
# whose tickets all have a verdict). Past the cap, and for "unmerged", it
# queues an `orchestrator-exit` decision for the Artisan (resume, retry the
# tickets, or halt) and logs the event.

# exit_cause: classify-worker.sh's line for an ended orchestrator -> the cause
# of an unclean exit, or nothing when the session itself ended cleanly.
exit_cause() { # classification
  case "$1" in
    completed*) ;;
    "failed turns") echo error_max_turns ;;
    "failed budget") echo budget ;;
    "failed deadline") echo deadline ;;
    not-completed*) echo not-completed ;;
    *) echo nonzero-exit ;;   # error, crashed, vanished, stopped
  esac
}

# check_orchestrator_exit: judge the ended orchestrator's exit, once (it marks
# the orchestrator's `exit`). A handed-off one is not judged: its wave carries
# on in the next attempt. Unfinished: a ticket dispatched in its wave, or in
# an earlier one and left over, still in flight,
# returned with no passing verdict ("no-verdict"), or verified but not merged
# ("unmerged"; not while the run is parked on CI, whose own decision holds it).
# Two paths judge it (the runner's exit hook, judge-exit, and status or
# launch, #184); the "not judged yet" test is made again inside the locked
# write, so whichever comes second changes nothing: one decision, one event.
check_orchestrator_exit() { # id attempt wave classification
  local code="" cause="" cap="" rl=""
  orchestrator_unjudged "$1" "$2" || return 0
  code=$(jq -r '.exit_code // "none"' "${EXIT_RECORD:-$RUN_DIR/results/$1.$2.exit.json}" 2>/dev/null || echo none)
  cause=$(exit_cause "$4")
  cap=$(orchestrator_config | jq '.orchestrator_restarts') || exit 1
  rl=$(relaunch_request "$1" "$2")
  apply '
    (.orchestrators | map(.id == $id and .attempt == $a) | index(true)) as $i
    | if $i == null or .orchestrators[$i].exit != null or .orchestrators[$i].handoff != null then . else
    . as $s
    | [.tickets | to_entries[] | .key as $t | .value as $k
     | select((($k.wave // 0) > 0 and $k.wave <= $w) or $k.dispatch_refused.wave == $w)
     | ($k | verified_pass) as $passed
     | if $k.status == "queued" and $k.dispatch_refused.wave == $w and $s.ci_park == null and $s.base_park == null
       then {ticket: $t, why: "queued, its dispatch refused (exit \($k.dispatch_refused.exit))", cause: "dispatch-refused"}
       elif $k.status == "in_flight" then {ticket: $t, why: "in flight, no verdict", cause: "no-verdict"}
       elif $k.status != "returned" then empty
       elif ($passed | not) and $s.ci_park != null then empty   # parked on CI: left returned for the next orchestrator (#823)
       elif ($passed | not) then {ticket: $t, why: "returned, no verdict", cause: "no-verdict"}
       elif $s.ci_park == null and $s.base_park == null then {ticket: $t, why: "verified, not merged", cause: "unmerged"}
       else empty end] as $u
    | (if $cause != "" then $cause
       elif any($u[]; .cause == "no-verdict") then "no-verdict"
       elif any($u[]; .cause == "dispatch-refused") then "dispatch-refused"
       elif ($u | length) > 0 then "unmerged"
       else "" end) as $c
    | (.orchestrators | map(.id == $id and .attempt == $a) | index(true)) as $i
    | ([.events[]? | select(.event == "orchestrator-restart" and .wave == $w)] | length) as $restarts
    | if $rl != null then
        # Stopped by wave.sh relaunch (#910): a clean exit, no restart, no decision.
        .orchestrators[$i].exit = ({clean: true, relaunch: {why: $rl.why, at: $rl.at}, at: $now}
          + (if $s.ci_park != null then {parked: "ci", why: $s.ci_park.why} else {} end))
        | event({event: "relaunch", id: $id, attempt: $a, wave: $w, why: $rl.why, tickets: ($u | map(.ticket))}; $now)
      elif $c == "" then .orchestrators[$i].exit = ({clean: true, at: $now} + (if $s.ci_park != null then {parked: "ci", why: $s.ci_park.why} else {} end))
      else
        ($u | map(.ticket)) as $ts
        | ("\($id) attempt \($a) ended \($cls) (exit code \($code))"
           + (if ($u | length) > 0 then "; " + ($u | map("#\(.ticket) \(.why)") | join(", ")) else "" end)) as $detail
        | if $c != "unmerged" and $restarts < $cap then
          # Restarted without a decision (#707): launch carries the same wave on
          # once nothing parks the run (run_next says launch only then).
          .orchestrators[$i].exit = {clean: false, cause: $c, restart: ($restarts + 1), at: $now}
          | .restart_pending = {wave: $w, cause: $c, tickets: $ts, restart: ($restarts + 1), cap: $cap, at: $now}
          | event({event: "orchestrator-restart", id: $id, attempt: $a, wave: $w, cause: $c, tickets: $ts,
                   detail: $detail, restart: ($restarts + 1), cap: $cap}; $now)
        else
        ((.decisions | length) + 1) as $d
        | (if $restarts > 0 then " after \($restarts) automatic restart\(if $restarts == 1 then "" else "s" end)" else "" end) as $after
        | .orchestrators[$i].exit = {clean: false, cause: $c, decision: $d, at: $now}
        | .decisions += [{id: $d, kind: "orchestrator-exit", cause: $c, wave: $w, tickets: $ts,
            detail: $detail, orchestrator: $id, attempt: $a, restarts: $restarts, options: ["resume", "retry", "halt"],
            question: "The orchestrator for wave \($w) exited without finishing its wave (\($c))\($after): \($detail). Recommended: resume (the next orchestrator reconciles and carries the wave on, keeping the work already done); retry \(if ($ts | length) > 0 then ($ts | map("#" + .) | join(", ")) else "its tickets" end) with fresh workers only if that work looks wrong, as it throws it away; halt only if the cause looks shared and would fail the next orchestrator too. Resume, retry or halt?",
            status: "waiting", at: $now}]
        | event({event: "orchestrator-exit", id: $id, attempt: $a, wave: $w, cause: $c, tickets: $ts, detail: $detail, restarts: $restarts}; $now)
        end
      end end' --arg id "$1" --argjson a "$2" --argjson w "$3" --arg cls "$4" --arg code "$code" --arg cause "$cause" \
    --argjson cap "$cap" --argjson rl "$rl"
}

# relaunch_request id attempt: the relaunch request (relaunch.json in the run
# folder, written by wave.sh relaunch before it stops the orchestrator) as
# JSON when it names this orchestrator, else null.
relaunch_request() {
  local r=""
  r=$(jq -c --arg id "$1" --argjson a "$2" 'select(.id == $id and .attempt == $a)' "$RUN_DIR/relaunch.json" 2>/dev/null) || r=""
  printf '%s\n' "${r:-null}"
}

# orchestrator_unjudged id attempt: the orchestrator is recorded, its exit not
# judged yet, and it did not hand its wave off.
orchestrator_unjudged() {
  [ "$(get --arg id "$1" --argjson a "$2" '[(.orchestrators // [])[] | select(.id == $id and .attempt == $a)]
        | last | . != null and .exit == null and .handoff == null')" = true ]
}

# wave.sh judge-exit: the orchestrator's runner judges its own exit in its
# exit hook (run-ticket.sh, #184), with its own pid as the writer, so the
# decision and its event never wait on the chat's `wave.sh wait` or status.
# The runner calls it with its exit record still a temp file (--exit-record)
# and moves the record into place after, so the record landing still means
# the runner is done and the lock free. It sweeps first, as status reconciles
# first, so a worker launched but not recorded (#190) is named. Prints the
# orchestrator-exit line, if one waits.
EXIT_RECORD=
cmd_judge_exit() {
  open_run "${1:-}"
  [ $# -eq 5 ] && [ "$4" = --exit-record ] && state_is_uint "$3" || usage
  local id="$2" attempt="$3" wave="" cls=""
  EXIT_RECORD=$5
  orchestrator_unjudged "$id" "$attempt" || return 0
  wave=$(get --arg id "$id" --argjson a "$attempt" '[.orchestrators[] | select(.id == $id and .attempt == $a)] | last | .wave')
  "$SCRIPT_DIR/sweep.sh" "$RUN_DIR" --no-guard >/dev/null
  cls=$("$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$id" "$attempt" --exit-record "$EXIT_RECORD")
  check_orchestrator_exit "$id" "$attempt" "$wave" "$cls"
  exit_decision_lines
}

# The waiting orchestrator-exit decision's id, or nothing.
exit_decision_waiting() {
  get '[.decisions[] | select(.kind == "orchestrator-exit" and .status == "waiting")] | last | .id // empty'
}

# "orchestrator-exit: <cause> in wave <w> (<tickets>): <detail>; decision <id>",
# one line per waiting decision, for status.
exit_decision_lines() {
  get '.decisions[] | select(.kind == "orchestrator-exit" and .status == "waiting")
       | "orchestrator-exit: \(.cause) in wave \(.wave)\(if (.tickets | length) > 0 then " (" + (.tickets | map("#" + .) | join(", ")) + ")" else "" end): \(.detail); decision \(.id) waits (resume, retry or halt)"'
}

# "orchestrator-restart: <cause> in wave <w> (<tickets>): restart <n> of
# <cap>; ...", while an automatic restart waits for launch (#707).
restart_line() {
  get '.restart_pending // empty
       | "orchestrator-restart: \(.cause) in wave \(.wave)\(if (.tickets | length) > 0 then " (" + (.tickets | map("#" + .) | join(", ")) + ")" else "" end): restart \(.restart) of \(.cap); launch carries the wave on, no decision needed"'
}

# "end-gate-setup: PR <n>: `<command>` exited <status>: <stderr tail>; decision
# <id> waits (retry or bypass)", one line per waiting end-gate-setup decision
# (end-gate.sh cut, #182), for status.
end_gate_setup_lines() {
  get '.decisions[] | select(.kind == "end-gate-setup" and .status == "waiting")
       | "end-gate-setup: PR \(.pr): `\(.command)` \(if .exit == null then "could not start" else "exited \(.exit)" end): \(.stderr | gsub("\n"; " | ")); decision \(.id) waits (retry or bypass: state.sh decide, then end-gate.sh cut again)"'
}

# apply_exit_answers: carry out the Artisan's answers to orchestrator-exit
# decisions (state.sh decide <run-dir> <id> resume|retry|halt), once each:
# resume carries the wave on; retry sends the decision's tickets still
# returned back to queued for fresh workers, like steering (no attempt used);
# halt halts the run, so launch refuses (12) until --resume.
apply_exit_answers() {
  apply '
    . as $s0
    | reduce (.decisions[] | select(.kind == "orchestrator-exit" and .status == "decided" and .applied != true)) as $d (.;
      (if $d.choice == "retry" then
         reduce ($d.tickets[] | select(. as $t | $s0.tickets[$t].status == "returned")) as $t (.;
           steered($t; "retry after the orchestrator for wave \($d.wave) exited (\($d.cause))"; $now))
       elif $d.choice == "halt" and .halted == null then
         .halted = {wave: $d.wave, tickets: $d.tickets, at: $now,
                    reason: "the Artisan halted the run after the orchestrator for wave \($d.wave) exited (\($d.cause))"}
         | event({event: "halted", wave: $d.wave, tickets: $d.tickets, reason: "orchestrator-exit"}; $now)
       else . end)
      | .decisions |= map(if .id == $d.id then .applied = true else . end))'
}

# settle_orchestrator_exit: launch's step. Judge the last orchestrator's exit;
# a waiting decision refuses the launch (23) unless --resume answers it
# "resume"; then carry out any answers.
settle_orchestrator_exit() { # id attempt wave classification resume
  local d=""
  [ -z "$1" ] || check_orchestrator_exit "$1" "$2" "$3" "$4"
  d=$(exit_decision_waiting)
  if [ -n "$d" ]; then
    [ "$5" -eq 1 ] || state_die 23 "wave.sh: $(exit_decision_lines | tail -1); nothing launches until the Artisan answers: state.sh decide $RUN_DIR $d resume|retry|halt (or wave.sh launch --resume)"
    apply 'decide($d; {choice: "resume", by: "Artisan"}; $now)
      | event({event: "decided", decision: $d, kind: "orchestrator-exit", choice: "resume", by: "Artisan"}; $now)' \
      --argjson d "$d"
  fi
  apply_exit_answers
}

remove_waiter_file() {
  local pid="" rest=""
  read -r pid rest 2>/dev/null <"$WAITER_FILE" || return 0
  [ "$pid" != "$$" ] || rm -f "$WAITER_FILE"
}

# The next-step line while an orchestrator runs (#237): plain "wait" with a
# waiter on it, else the step that starts one.
wait_step() { # id attempt
  if state_waiter_running "$RUN_DIR" "$1" "$2"; then echo wait
  else echo "wait (no waiter running: start wave.sh wait $RUN_DIR in the background)"
  fi
}

# report_findings SEEN_FILE: one line per finding or question logged past the
# count SEEN_FILE holds (its source, title and why), then the new count
# (#603), so each is relayed once.
report_findings() {
  local out="" seen=0
  seen=$(cat "$1")
  # The lines and the new count from one read, so a finding logged between
  # two reads is neither lost nor printed twice: the count comes last.
  out=$(get -r --argjson s "$seen" '(.findings // []) as $f
    | ($f[$s:][]
       | "\(if .kind == "question" then "question" else "finding" end) from "
         + (.from | tostring | if test("^[0-9]+$") then "#" + . else . end)
         + ": \(.title // .raw // "untitled")"
         + (if (.why // "") == "" then "" else " (why: \(.why))" end)),
      ($f | length)')
  printf '%s\n' "$out" | sed '$d'
  printf '%s\n' "$out" | tail -n 1 >"$1"
}

# wave.sh wait: block until the last orchestrator has ended, for the chat to
# run as a background task so the exit wakes it.
cmd_wait() {
  open_run "${1:-}"
  shift
  local timeout=6600 last="" cls="" waited=0 interval="${ARTISAN_WAIT_INTERVAL:-5}" seen_seq=0 red="" gate_seen=""
  local found_seen="" settle="${ARTISAN_FINDINGS_SETTLE:-30}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --timeout) [ $# -ge 2 ] && state_is_uint "$2" || usage; timeout=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  last=$(last_orchestrator)
  [ -n "$last" ] || { echo "orchestrator: none"; return 0; }
  set -- $last
  # Red merge gates since the last report wake the waiter (#447); what it has
  # reported is kept in the run folder, so none falls between two waiters.
  gate_seen="$RUN_DIR/gate-events.seen"
  [ -f "$gate_seen" ] || get '(.events // []) | map(.seq) | max // 0' >"$gate_seen"
  seen_seq=$(cat "$gate_seen")
  # Findings and questions logged since the last report wake it too (#603),
  # each once: the count already reported is kept beside the gates'. It
  # starts at 0, so one logged before the first waiter is relayed too.
  found_seen="$RUN_DIR/findings.seen"
  [ -f "$found_seen" ] || echo 0 >"$found_seen"
  # Record this waiter (#237), so status and the digest can tell the chat
  # when nothing is waiting; removed on exit while it is still this one's.
  WAITER_FILE=$(state_waiter_path "$RUN_DIR")
  printf '%s %s %s\n' "$$" "$1" "$2" >"$WAITER_FILE.tmp.$$" && mv "$WAITER_FILE.tmp.$$" "$WAITER_FILE"
  trap 'remove_waiter_file' EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  trap 'exit 129' HUP
  while :; do
    # A red merge gate while the orchestrator runs: say which, now (#447).
    red=$(get -r --argjson s "$seen_seq" "$GATE_LINE_JQ"'[.events[]? | select(.seq > $s and gate_event)] | .[] | gate_line')
    if [ -n "$red" ]; then
      get '(.events // []) | map(.seq) | max // 0' >"$gate_seen"
      printf '%s\n' "$red"
      echo "orchestrator: still running (wave $3, attempt $2); run wave.sh status, wait again to keep watching"
      return 0
    fi
    cls=$(orchestrator_state "$1" "$2")
    case "$cls" in
      running*) ;;
      *) report_findings "$found_seen"; echo "orchestrator: $cls (wave $3, attempt $2); run wave.sh status"; return 0 ;;
    esac
    # A finding mid-wave (#603): wait $settle seconds for the ones that come
    # with it, then report them all on one wake. The orchestrator carries on.
    if [ "$(get '(.findings // []) | length')" -gt "$(cat "$found_seen")" ]; then
      sleep "$settle"
      report_findings "$found_seen"
      cls=$(orchestrator_state "$1" "$2")
      case "$cls" in
        running*) echo "orchestrator: still running (wave $3, attempt $2); run wave.sh status, wait again to keep watching" ;;
        *) echo "orchestrator: $cls (wave $3, attempt $2); run wave.sh status" ;;
      esac
      return 0
    fi
    [ "$waited" -lt "$timeout" ] \
      || state_die 3 "wave.sh: the orchestrator for wave $3 is still running after ${waited}s; wait again"
    sleep "$interval"
    waited=$((waited + interval))
  done
}

# ------------------------------------------------------------------- start

# The branch a run cuts from when start is given no REF: ARTISAN_MAIN_BRANCH,
# else (with an origin) origin/HEAD's name, i.e. the default branch (#377),
# else the main checkout's current branch; empty on a detached HEAD.
main_branch_name() {
  local h=
  [ -z "${ARTISAN_MAIN_BRANCH:-}" ] || { printf '%s\n' "$ARTISAN_MAIN_BRANCH"; return; }
  if h=$(git -C "$MAIN" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null); then
    printf '%s\n' "${h#origin/}"; return
  fi
  git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || true
}

cmd_start() {
  open_run "${1:-}"
  shift
  local base= ib= wt= sha= made_branch="" rc="null"
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  heal_empty_agent_refs
  ib=$(integration_branch)
  run_repo | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' \
    || die "the plan's repo must be owner/name on the tracker (as docs/agents/issue-tracker.md names it), not $(run_repo)"
  if ! git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib" >/dev/null; then
    if [ -z "$base" ]; then
      # No REF given (#377): with an origin, fetch the default branch and cut
      # from origin/<it>, as design.sh start does (#369), so the main
      # checkout's local branch can lag without the run starting stale.
      # Without an origin, or on a detached HEAD, cut from HEAD as before.
      base=$(main_branch_name)
      if [ -z "$base" ]; then
        base=$(git -C "$MAIN" rev-parse HEAD)
      elif git -C "$MAIN" remote get-url origin >/dev/null 2>&1; then
        git -C "$MAIN" fetch -q origin "$base" >&2 \
          || die "could not fetch origin $base (remote $(git -C "$MAIN" remote get-url origin)); a run cut from a stale base would miss merged work"
        base="origin/$base"
      fi
    fi
    git -C "$MAIN" branch "$ib" "$base" >/dev/null || die "could not create $ib from $base"
    made_branch=1
  fi
  wt="$WT_ROOT/run-$RUN_ID"
  if [ ! -d "$wt" ]; then
    mkdir -p "$WT_ROOT"
    git -C "$MAIN" worktree add -q "$wt" "$ib" >/dev/null 2>&1 \
      || die "could not add the integration worktree $wt for $ib"
  fi
  # The run's worktree_setup (#252), so the first merge gate has the
  # dependencies: until the worktree is recorded, so a start cut off during
  # its setup runs it again. A failure is a setup failure, not a red suite:
  # the worktree goes, and the branch too if this start made it, so nothing
  # of a half-made run is left and start can run again once it is fixed.
  if [ "$(get '.integration.worktree // ""')" != "$wt" ]; then
    if ! worktree_setup "$wt"; then
      git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || true
      [ -z "$made_branch" ] || git -C "$MAIN" branch -D "$ib" >/dev/null 2>&1 || true
      # No exit status (null) when the command never started.
      ! state_is_uint "${SETUP_RC:-}" || rc=$SETUP_RC
      apply 'event({event: "integration-setup-failed", branch: $b, worktree: $wt, command: $c,
          exit: $rc, stderr: $e}; $now)' \
        --arg b "$ib" --arg wt "$wt" --arg c "$SETUP_CMD" --argjson rc "$rc" --arg e "$SETUP_TAIL"
      state_die 6 "wave.sh: the integration worktree for $ib: $SETUP_ERR"
    fi
  fi
  sha=$(git -C "$wt" rev-parse HEAD)
  apply '
    if .integration.worktree == $wt then .
    else .integration.worktree = $wt
         | .integration.base = (.integration.base // $sha)
         | event({event: "integration", branch: .integration.branch, worktree: $wt, base: $sha}; $now)
    end' --arg wt "$wt" --arg sha "$sha"
  printf '%s\n' "$wt"
}

# ------------------------------------------------------------------ launch

# orchestrator_named id attempt: ' as "<its name>"' (#189), or nothing for
# an orchestrator launched before names.
orchestrator_named() {
  get --arg id "$1" --argjson a "$2" \
    '[(.orchestrators // [])[] | select(.id == $id and .attempt == $a)] | last | .name // empty | " as \"\(.)\""'
}

# Last orchestrator: "id attempt wave pid", or nothing. Its pid is its
# runner's, from the runner's own pid file ("-" before it has one).
# cmd_status's open_run reads the last orchestrator too (#185): ORCH_LAST,
# used while RUN_READ says nothing was written since.
ORCH_LAST= ORCH_LAST_READ=
last_orchestrator() {
  local line= pid=
  if [ -n "$RUN_READ" ] && [ -n "$ORCH_LAST_READ" ]; then line=$ORCH_LAST
  else line=$(get '(.orchestrators // []) | last // empty | "\(.id) \(.attempt) \(.wave)"'); fi
  [ -n "$line" ] || return 0
  set -- $line
  pid=$(cat "$RUN_DIR/workers/$1.$2/runner.pid" 2>/dev/null || echo -)
  printf '%s %s\n' "$line" "$pid"
}

orchestrator_state() { # id attempt -> classify-worker.sh's line
  # An error is not a dead session: it stops the command, and the caller runs it again.
  "$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$1" "$2" || state_die 1 "wave.sh: could not classify $1 attempt $2; run it again"
}

cmd_launch() {
  open_run "${1:-}"
  shift
  local model= estimate= args=() resume=0 handoff=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --resume) resume=1; shift ;;
      --handoff) handoff=1; shift ;;
      --model) [ $# -ge 2 ] || usage; model=$2; shift 2 ;;
      --estimate-usd) [ $# -ge 2 ] || usage; estimate=$2; shift 2 ;;
      --) shift; args=("$@"); break ;;
      *) usage ;;
    esac
  done
  local wt= last= id= attempt= wave= pid= cls= me= deadline= minutes= prompt= runner= turns= name= again=""
  local -a ended=("" "" "")
  heal_empty_agent_refs
  wave=1 attempt=1
  last=$(last_orchestrator)
  if [ -n "$last" ]; then
    set -- $last
    id=$1 attempt=$2 wave=$3 pid=$4
    cls=$(orchestrator_state "$id" "$attempt")
    ended=("$id" "$attempt" "$wave")
    # A hand-off (drain.sh handoff): the running orchestrator, which recorded
    # why, launches the next one for the same wave before it exits.
    if [ "$handoff" -eq 1 ]; then
      [ "$(writer)" = "$pid" ] && [ "$(get '(.orchestrators | last | .handoff) != null')" = true ] \
        || state_die 6 "wave.sh: --handoff is for the running orchestrator that recorded its hand-off (drain.sh handoff)"
      cls=handoff
    fi
    case "$cls" in
      handoff) attempt=$((attempt + 1)) ;;
      running*) state_die 3 "wave.sh: the orchestrator for wave $wave is still running (pid $pid)" ;;
      completed*) wave=$((wave + 1)) attempt=1 ;;
      *) attempt=$((attempt + 1)) ;;   # it ended without finishing: carry the same wave on
    esac
  fi
  id="orchestrator-w$wave"
  wt=$(integration_worktree)

  # A run on the always-on host must not outlive the claude.ai login (#69):
  # checked before every orchestrator launch but a hand-off (exit 15, nothing
  # launched), so a run moved onto the host is checked there too, against the
  # tickets it has left. A machine with no host record is not checked.
  if [ "$handoff" -eq 0 ]; then
    "$SCRIPT_DIR/login-check.sh" check --run-dir "$RUN_DIR" >&2 || exit $?
  fi

  # The chat's writer pid holds the lock (or takes it now) until it hands it on.
  me=$(writer)
  state_lock "$RUN_DIR" "$me" || exit 3
  export ARTISAN_WRITER_PID=$me

  # The last orchestrator's exit is judged, and the Artisan's answer carried
  # out, before anything launches: an unclean exit never passes silently (#171).
  if [ "$handoff" -eq 0 ]; then
    settle_orchestrator_exit "${ended[0]}" "${ended[1]}" "${ended[2]}" "${cls:-}" "$resume"
    # An orchestrator that exited 0 without finishing its wave: the next one
    # carries that same wave on, as after any other unclean exit.
    if [ -n "${ended[0]}" ] && [ "$(get --arg id "${ended[0]}" --argjson a "${ended[1]}" \
         '[.orchestrators[] | select(.id == $id and .attempt == $a)] | last | .exit.clean == false')" = true ]; then
      wave=${ended[2]} attempt=$((ended[1] + 1)) id="orchestrator-w${ended[2]}"
    fi
  fi

  local was_halted=0 halted=""
  halted=$(get '.halted != null')
  [ "$halted" = false ] || was_halted=1
  if [ "$halted" = true ]; then
    [ "$resume" -eq 1 ] || state_die 12 "wave.sh: the run is halted: $(get '.halted.reason'); nothing launches until the Artisan decides (wave.sh launch --resume carries on)"
    apply '
      .decisions |= map(if .kind == "halt" and .status == "waiting"
                        then .status = "decided" | .choice = "resume" | .by = "Artisan" | .decided_at = $now
                        else . end)
      | event({event: "resumed", wave: .halted.wave}; $now)
      | .halted = null'
  fi

  # The usage guard between waves (#120): no sweep runs now, and launch is the
  # chat's step that already writes state. A park or the overrun gate refuses.
  # A launch that clears a halt (--resume) is the Artisan's own decision; the
  # halt is already gone by here, and the sweep and dispatch guard the wave.
  if [ "$handoff" -eq 0 ] && [ "$was_halted" -eq 0 ]; then
    "$SCRIPT_DIR/budget.sh" guard "$RUN_DIR" >&2 || exit $?
  fi

  # The suite host, when one is set (#543), before anyone is dispatched (#423): every worker runs the
  # full suite there before hand-in (worker-suite.sh), so a host whose build
  # is broken fails them all the same way, each attempt. Its suite is
  # started on the integration tip and given a few seconds; failing in them
  # refuses the launch (24). A host that doesn't answer is no refusal: the
  # workers fall back to their guard and covering tests.
  if [ "$handoff" -eq 0 ]; then
    local pre="" prc=0 ghv="" sh_host=""
    # The gh the merge gate will use (#437): old versions lack JSON fields,
    # so a slow gate is traceable to it.
    ghv=$(gh --version 2>/dev/null | head -n 1) || ghv=""
    echo "wave.sh: preflight: ${ghv:-gh not found}" >&2
    sh_host=$(suite_host_setting "$wt")
    [ -z "$sh_host" ] || pre=$("$SCRIPT_DIR/worker-suite.sh" preflight --dir "$wt" --host "$sh_host" 2>/dev/null) || prc=$?
    if [ "$prc" -eq 7 ]; then
      apply 'event({event: "preflight-failed", wave: $w} + ($p | {host: .where, commit, why, log}); $now)' \
        --argjson w "$wave" --argjson p "$pre"
      state_die 24 "wave.sh: nothing launched: $(jq -r .why <<<"$pre"). Fix the host, then launch again. Its last lines (log $(jq -r .log <<<"$pre")):
$(jq -r .tail <<<"$pre")"
    fi
  fi

  # The plan's model, estimate and deadline for the orchestrator, in one
  # read (#185); nothing below writes them.
  local plan_model="" plan_estimate=""
  fields plan_model plan_estimate deadline -- '[(.plan.orchestrator.model // $d), (.plan.orchestrator.estimate_usd // ""),
    # The orchestrator outlives every worker it waits on: its deadline is the
    # longest worker deadline plus half an hour.
    (.plan.orchestrator.deadline_seconds // (([.plan.tickets[]?.caps.deadline_seconds // 0] | max // 0) + 1800))]' \
    --arg d "$DEFAULT_ORCHESTRATOR_MODEL"
  [ -n "$model" ] || model=$plan_model
  # The merge gate's real time (#312): every merge this wave still has to
  # make runs the whole suite, and a deadline sized from the workers alone
  # killed orchestrators mid-merge. Added to the derived deadline only; a
  # deadline the plan sets is the Artisan's own number.
  if [ "$(get '.plan.orchestrator.deadline_seconds != null')" = false ]; then
    local gate_secs=""
    gate_secs=$(gate_allowance_seconds) || exit 1
    deadline=$((deadline + gate_secs))
  fi
  turns=$(orchestrator_max_turns) || exit 1
  # The estimate: --estimate-usd, else the plan's, else from the turn limit
  # (#216), so the dollar cap (twice it) grows with the turns.
  [ -n "$estimate" ] || estimate=$plan_estimate
  [ -n "$estimate" ] || estimate=$(orchestrator_estimate "$turns") || exit 1
  estimate=$(clamp_estimate "$estimate")
  minutes=$(awk -v s="$deadline" 'BEGIN { printf "%d", (s / 120 < 1 ? 1 : s / 120) }') # portable: numbers only

  # Its name (#189): a later attempt at the same wave says how it came; the
  # attempt before it recorded a hand-off, however this launch was called.
  if [ "$attempt" -gt 1 ]; then
    if [ "$(get --argjson w "$wave" '[(.orchestrators // [])[] | select(.wave == $w)] | last | .handoff != null')" = true ]; then
      again=" (handoff $(get --argjson w "$wave" '[(.orchestrators // [])[] | select(.wave == $w and .handoff != null)] | length'))"
    elif [ "$(get --argjson w "$wave" '[(.orchestrators // [])[] | select(.wave == $w)] | last | .exit.relaunch != null')" = true ]; then
      again=" (relaunched)"
    else
      again=" (resumed)"
    fi
  fi
  name=$(orchestrator_name "$wave" "$again")

  mkdir -p "$RUN_DIR/prompts"
  prompt="$RUN_DIR/prompts/$id.$attempt.md"
  cat >"$prompt" <<EOF
Wave $wave of $(run_label): you are its orchestrator. Follow $PLUGIN_DIR/skills/implement-plan/references/orchestrator.md exactly; it is your whole brief.

- Run folder: $RUN_DIR
- Integration worktree: $wt (branch $(integration_branch)); you are in it.
- Scripts: $PLUGIN_DIR/scripts
- Your state-writer pid is already exported as ARTISAN_WRITER_PID, and you hold the state lock.
EOF
  if [ "$attempt" -gt 1 ]; then
    printf -- '- An earlier orchestrator for this wave %s. Carry the same wave on from the state file: reconcile first.\n' \
      "$(get '(.orchestrators | last) as $o | if $o.handoff then "handed off to you (\($o.handoff.reason))" elif $o.exit.relaunch then "was relaunched by the Run chat (\($o.exit.relaunch.why))" else "ended without finishing" end')" >>"$prompt"
    # A relaunch is often the Artisan steering round something the last one
    # missed (#910): urgent tickets go out before anything else.
    [ "$(get '(.orchestrators | last | .exit.relaunch) != null')" = false ] \
      || printf -- '- Before anything else, run %s/lever.sh pending %s and dispatch each urgent ticket it lists.\n' "$SCRIPT_DIR" "$RUN_DIR" >>"$prompt"
  fi

  # Guardrails are read at the point of use: fetch the team, product and
  # individual sources, bring main in if a product guardrail changed, record
  # each commit and the plugin version for this wave (references/guardrails.md).
  # A hand-off carries the wave on with the guardrails its workers were given.
  if [ "$handoff" -eq 0 ]; then
    local gs=0
    "$SCRIPT_DIR/guardrails.sh" wave-start "$RUN_DIR" "$wave" >/dev/null || gs=$?
    case "$gs" in
      0) ;;
      9) exit 21 ;;   # the run's base is not in main: a decision is waiting (guardrails.sh said so)
      10) exit 12 ;;  # the Artisan answered halt: the run is halted
      *) die "could not read the guardrails for wave $wave (guardrails.sh wave-start failed)" ;;
    esac
  fi

  # The chat that holds the run during the wave (#192, the run status file's
  # owner): the pid the lock is handed from, or on a handoff the chat the
  # wave's first orchestrator named; and the chat's Claude session id, when
  # its environment gives one (a handoff is the orchestrator's call: it keeps
  # the chat's).
  apply '
    (if $handoff == 1 then ((.orchestrators // []) | last | .chat_pid) // null else $me end) as $chat
    | .orchestrators = ((.orchestrators // []) + [{id: $id, wave: $w, attempt: $a, name: $name, launched_at: $now, chat_pid: $chat}])
    | (if $handoff == 1 then . else .restart_pending = null end)
    | (if $handoff == 1 or $sid == "" then . else .chat_session = $sid end)
    | event({event: "orchestrator", id: $id, wave: $w, attempt: $a}; $now)' \
    --arg id "$id" --argjson w "$wave" --argjson a "$attempt" --arg name "$name" \
    --argjson handoff "$handoff" --argjson me "$me" --arg sid "$(state_chat_session)"

  # The runner takes the lock over from this writer before its session
  # starts: the orchestrator is the writer for the wave.
  read_extra_args
  headless_args "$SESSION_TOOLS"
  runner=$("$SCRIPT_DIR/run-ticket.sh" --role orchestrator --lock-from "$me" --run-dir "$RUN_DIR" --ticket "$id" \
    --attempt "$attempt" --prompt-file "$prompt" --workdir "$wt" --model "$model" \
    --estimate-usd "$estimate" --expected-minutes "$minutes" --deadline-seconds "$deadline" \
    --max-turns "$turns" --name "$name" \
    -- "${HEADLESS_ARGS[@]}" \
    --add-dir "$MAIN" --add-dir "$WT_ROOT" \
    ${EXTRA[@]+"${EXTRA[@]}"} ${args[@]+"${args[@]}"}) || die "could not launch $id"

  [ "$(state_lock_holder "$RUN_DIR")" = "$runner" ] \
    || die "$id started (pid $runner) but did not take the state lock; see $RUN_DIR/workers/$id.$attempt/runner.log"
  awk -v id="$id" -v t="$turns" -v e="$estimate" \
    'BEGIN { printf "wave.sh: %s has %d turns and an estimate of $%.2f (cap $%.2f)\n", id, t, e, e * 2 }' >&2 # portable: a ticket id and numbers
  printf '%s %s %s\n' "$id" "$attempt" "$runner"
  # The step after a launch, from the script itself (#237): a chat holding
  # older skill text still learns it.
  [ "$handoff" -eq 1 ] \
    || echo "next: start wave.sh wait $RUN_DIR as a background task, then end the turn" >&2
}

# ------------------------------------------------------------------ status

# A returned ticket's status is its stage (#978, stages.sh), with the ticket
# ahead of it at the merge gate; "returned" only when the stages cannot be read.
ticket_table() {
  local view=
  view=$("$SCRIPT_DIR/stages.sh" json "$RUN_DIR" 2>/dev/null) || view=null
  jq -r --slurpfile view <(printf '%s' "$view") '
    def returned_status:
      {verifying: "verifying", in_gate: "in the merge gate", waiting_on_review: "waiting on a review",
       waiting_for_gate: ("waiting for the merge gate"
         + (if .behind then " behind \(.behind)" else "" end))}[.stage // ""] // "returned";
    . as $s
    | ($s.plan.waves // []) as $w
    | "| Ticket | Wave | Model | Status |",
      "|---|---|---|---|",
      ( $s.plan.scope[] as $t | $s.tickets[$t] as $k | $s.plan.tickets[$t] as $p
        | ([$w | to_entries[] | select(.value | index($t)) | .key + 1] | first // "-") as $wave
        | "| #\($t) (\($p.title // "untitled")) | \($wave) | \($p.model // "-") | "
          + (if $k.status == "returned" then $view[0].tickets[$t] // {} | returned_status else $k.status end)
          + (if $k.status == "merged" then " as \($k.merge_commit[0:7])"
                + (if $k.tracker_closed then ", closed" else ", not closed yet" end)
             elif $k.status == "blocked" then ": \($k.blocked_reason // ($k.failures | last | .reason) // "see decisions")"
             elif $k.status == "in_flight" then " (attempt \($k.attempts))"
             elif $k.status == "queued" and ($k.blockers_waiting // []) != [] then
               ": waiting on " + ($k.blockers_waiting | map("#\(.number) (from the \(if .from == "state" then "run state" elif .from == "tracker" then "tracker" else "tracker and run state" end))") | join(", "))
             elif $k.status == "queued" and ($k.gate_waits // []) != [] then
               ": waiting on " + ($k.gate_waits | map("\(.kind) gate \(.slice)") | join(", "))
             else "" end) + " |" )' "$FILE"
}

# An ended orchestrator's spend, from its session's output, counted once.
record_orchestrator_cost() { # id attempt
  local usd=
  usd=$(jq -r '.total_cost_usd // empty' "$RUN_DIR/workers/$1.$2/output.json" 2>/dev/null || true)
  [ -n "$usd" ] || return 0
  apply '(.orchestrators | map(.id == $id and .attempt == $a) | index(true)) as $i
    | if $i == null or .orchestrators[$i].cost_usd != null then .
      else .orchestrators[$i].cost_usd = $usd
        | .costs.orchestrator_usd += $usd
        | .costs.total_usd = (.costs.workers_usd + .costs.orchestrator_usd) end' \
    --arg id "$1" --argjson a "$2" --argjson usd "$usd"
}

# Seconds per stage (#549), a row per attempt; nothing before a stage ends.
stage_table() {
  get -r '[.plan.scope[] as $t | .tickets[$t].stage_seconds // {} | to_entries | sort_by(.key | tonumber)[]
      | .value as $v
      | "| #\($t) | \(.key) | "
        + ([$v | .worker_build, .hand_in_checks, .worker_ci, .verifier, .merge_gate | . // "-" | tostring] | join(" | "))
        + " |"]
    | select(length > 0)
    | "", "Seconds per stage:",
      "| Ticket | Attempt | Worker build | Hand-in checks | Worker CI | Verifier | Merge gate |",
      "|---|---|---|---|---|---|---|", .[]'
}

# "Human checks: N open (<where they are answered>)", when any is open
# (references/human-checks.md): at a slice gate when one lists it now, or one
# still to open will (its agent ticket is in that slice, or it is carried from
# a gate that has closed); else at the end gate.
human_checks_line() {
  local n="" at_slice="" waiting=""
  # The count, where they are answered and the reworks they wait on, in one
  # read (#185); the last two only when any is open.
  fields n at_slice waiting -- "$STATE_JQ_DEFS"' (open_human_checks | length) as $n
    | if $n == 0 then [0, "", ""] else [$n,
    (. as $s | ($s.review_gates // []) as $rg
    | [slice_gates[] | select(.kind == "slice") | select(.id as $id | $rg | all(.id != $id))] as $unopened
    | [open_human_checks[] as $c | ($s | human_check_for($c)) as $a
       | ($s.tickets[$c].human_check.gate // null) as $hg
       | select(any($rg[]; .id == $hg and (.status == "open" or .status == "deferred"))
                or any($unopened[]; .tickets | index($a))
                or ($hg != null and ($unopened | length) > 0))] | length),
    (. as $s | [open_human_checks[] as $c | ($s | check_rework($c)) as $o
    | select($o != null) | "#\($c) waiting on rework #\($o | split(" ")[1])"] | join(", "))] end'
  [ "$n" -gt 0 ] || return 0
  if [ "$at_slice" -eq 0 ]; then
    echo "Human checks: $n open (end gate)"
  elif [ "$at_slice" -eq "$n" ]; then
    echo "Human checks: $n open (next slice gate)"
  else
    echo "Human checks: $n open ($at_slice at the next slice gate, $((n - at_slice)) at the end gate)"
  fi
  [ -z "$waiting" ] || echo "Human checks waiting on a rework: $waiting"
}

# One line per pending urgent ticket: the first is dispatched on the one extra
# slot above Max Agents while it is free, the rest wait for it.
urgent_lines() {
  get -r '(first(.tickets | to_entries[] | select(.value.urgent == true and .value.status == "in_flight") | .key) // null) as $h
    | [.tickets | to_entries[] | select(.value.urgent == true and .value.status == "queued") | .key] as $u
    | ($u | to_entries[])
    | if $h == null and .key == 0 then "urgent: #\(.value) pending dispatch on the extra slot"
      else "urgent: #\(.value) waits for the extra slot (held by #\($h // $u[0]))" end'
}

cmd_status() {
  open_run "${1:-}" ORCH_LAST -- '[(.orchestrators // []) | last | if . == null then "" else "\(.id) \(.attempt) \(.wave)" end]'
  [ -z "$RUN_EXTRA" ] || ORCH_LAST_READ=1
  local last= id= attempt= wave= pid= cls= next= reconciled=1 o= parked= reviews= stranded= probe= step= found= why=
  last=$(last_orchestrator)
  if [ -z "$last" ]; then
    echo "orchestrator: none"
  else
    set -- $last
    id=$1 attempt=$2 wave=$3 pid=$4
    cls=$(orchestrator_state "$id" "$attempt")
    echo "orchestrator: $cls (wave $wave, attempt $attempt, pid $pid)$(orchestrator_named "$id" "$attempt")"
  fi
  case "${cls:-}" in
    running*) next=$(wait_step "$id" "$attempt") ;;
    *)
      # Ended (or never started): this tier writes again. Between waves the
      # chat holds the lock with its own long-lived pid.
      if [ -n "${ARTISAN_WRITER_PID:-}" ]; then
        state_lock "$RUN_DIR" "$ARTISAN_WRITER_PID" || exit 3
      fi
      # Every ended orchestrator's spend, a handed-off one's included.
      for o in $(get '(.orchestrators // [])[] | select(.cost_usd == null) | "\(.id).\(.attempt)"'); do
        record_orchestrator_cost "${o%.*}" "${o##*.}"
      done
      # The Artisan's answers to an orchestrator's unclean exit (#171), before
      # the reconciler, so a retried ticket is back on the frontier.
      apply_exit_answers
      # A hands-on ticket the Artisan finished, and any that can now start (human.sh).
      "$SCRIPT_DIR/human.sh" sync "$RUN_DIR" >/dev/null 2>"$RUN_DIR/.human.err" \
        || echo "human.sh sync failed: $(tr '\n' ' ' <"$RUN_DIR/.human.err")" >&2
      grep -E ': moved |could not move' "$RUN_DIR/.human.err" >&2 || true
      # Exception gates for tickets the run gave up on (gate-action.sh, #70).
      "$SCRIPT_DIR/gate-action.sh" sync "$RUN_DIR" >/dev/null 2>"$RUN_DIR/.gate-action.err" \
        || echo "gate-action.sh sync failed: $(tr '\n' ' ' <"$RUN_DIR/.gate-action.err")" >&2
      # The Artisan's gate actions taken while the lock was held, a gate
      # closed on the tracker, and any slice gate due (gate.sh, #65).
      "$SCRIPT_DIR/gate.sh" sync "$RUN_DIR" >/dev/null 2>"$RUN_DIR/.gate.err" \
        || echo "gate.sh sync failed: $(tr '\n' ' ' <"$RUN_DIR/.gate.err")" >&2
      "$SCRIPT_DIR/reconcile.sh" "$RUN_DIR" >/dev/null 2>"$RUN_DIR/.status.err" || {
        reconciled=0
        "$SCRIPT_DIR/sweep.sh" "$RUN_DIR" --no-guard >/dev/null
      }
      [ -z "${id:-}" ] || halt_if_wave_failed
      # The ended orchestrator's exit, judged once (#171).
      [ -z "${id:-}" ] || check_orchestrator_exit "$id" "$attempt" "$wave" "$cls"
      # The next step is run_next (lib/state-lib.sh), the one chain the run
      # status file (status.json) reads too (#192). What the state file
      # cannot say is asked for only where the chain reaches it: gate-action.sh
      # parked (open reviews hold every ticket left), human.sh parked (only a
      # hands-on ticket is left) and gate-action.sh stranded (tickets wait for
      # good behind a dropped or resliced one, #116). A risk, review or
      # exception gate holds only its tickets' dependents, so the run carries
      # on while the frontier has work; a pending urgent ticket is work too
      # (#205). The usage guard runs from the orchestrator's sweep and from
      # launch, never from here: status writes no guard state and opens no
      # gate (#120); budget.sh parked only reads the park it left.
      # One read per step (#185): its probe, next and why. The probe is
      # built here as JSON; each key is answered once, so it is only added.
      if [ "$reconciled" -eq 1 ]; then probe='{"reconciled":true}'; else probe='{"reconciled":false}'; fi
      while :; do
        fields step next why -- "$STATE_JQ_DEFS"'run_next($p) | [.probe // "", .next, .why]' --argjson p "$probe"
        case "$step" in
          reviews) found=false
            parked=$("$SCRIPT_DIR/gate-action.sh" parked "$RUN_DIR" --record 2>/dev/null) && found=true
            probe="${probe%?},\"reviews\":$found}" ;;
          human) found=false
            parked=$("$SCRIPT_DIR/human.sh" parked "$RUN_DIR" --record 2>/dev/null) && found=true
            probe="${probe%?},\"human\":$found}" ;;
          stranded) found=false
            stranded=$("$SCRIPT_DIR/gate-action.sh" stranded "$RUN_DIR" 2>/dev/null) && found=true
            probe="${probe%?},\"stranded\":$found}" ;;
          *) break ;;
        esac
      done
      case "$why" in
        ci) parked=$(get -r "$STATE_JQ_DEFS"'ci_park_line') ;;
        usage) parked=$("$SCRIPT_DIR/budget.sh" parked "$RUN_DIR" 2>/dev/null || true)
          # Parked on usage and behind open reviews too: both reasons show.
          if [ "$reconciled" -eq 1 ] && reviews=$("$SCRIPT_DIR/gate-action.sh" parked "$RUN_DIR" --record 2>/dev/null); then
            parked="$parked
$reviews"
          fi ;;
        paused) parked="the run waits on the Artisan: it is paused and nothing is in flight; lift it with lever.sh resume $RUN_DIR" ;;
        base) parked="parked base: $(base_red_line); clear it with wave.sh unpark-base once the base is fixed" ;;
      esac
      ;;
  esac
  echo "next: $next"
  get -r --argjson requests "$(state_lever_requests "$RUN_DIR")" \
    "$STATE_JQ_DEFS"'(pause_now($requests) | select(. != null) | pause_line(.)),
      (fast_track_now($requests) as $f | select($f != null) | fast_track_line($f))'
  [ "$next" != launch ] || restart_line
  [ "$next" != decide ] || { exit_decision_lines; end_gate_setup_lines; }
  [ "$next" != parked ] || echo "$parked"
  [ "$next" = parked ] || [ "$(get '.base_park != null')" != true ] \
    || echo "parked base: $(base_red_line); merging waits, other work carries on; $(get -r 'if .base_park.miss.rework then "merge the rework #\(.base_park.miss.rework) once verified" else "clear it with wave.sh unpark-base once the base is fixed" end')"
  [ "$next" != done ] || echo "run the end gate: end-gate.sh open $RUN_DIR"
  urgent_lines
  # Why each frontier ticket would wait for a later wave (#660): a ticket
  # with no expected_files holds the rest back, and the chat should see it.
  case "$next" in
    launch* | wait*) "$SCRIPT_DIR/wave-width.sh" pick "$RUN_DIR" 2>&1 >/dev/null | grep '^held #' || true ;;
  esac
  human_checks_line
  # The merge gate's waits for the GitHub API limit's reset (#460).
  get -r '[.events[]? | select(.event == "rate-limited")] | select(length > 0)
    | "rate-limited: \(length) gate wait\(if length == 1 then "" else "s" end) for the GitHub API limit (last: \(last.remaining) calls left, waited \(last.wait_seconds)s)"'
  # Red merge gates that named no failing test (#447): the last three.
  get -r "$GATE_LINE_JQ"'[.events[]? | select(.event == "gate-unnamed")] | select(length > 0)
    | (if length > 3 then ["\(length - 3) earlier unreadable merge gates"] else [] end) + (.[-3:] | map(gate_line)) | .[]'
  [ "$next" != stranded ] || echo "$stranded"
  [ "$reconciled" -eq 1 ] || echo "tracker: unreadable, frontier not recomputed ($(tr '\n' ' ' <"$RUN_DIR/.status.err"))"
  [ "$next" != halted ] || get "$STATE_JQ_DEFS"'halted_line'
  "$SCRIPT_DIR/budget.sh" last "$RUN_DIR" 2>/dev/null || true
  # When the run should end, and what that rests on (#996).
  "$SCRIPT_DIR/stages.sh" estimate "$RUN_DIR" 2>/dev/null || echo "Estimated finish: could not be read"
  echo
  ticket_table
  stage_table
  # Each open ticket's stage, minutes in it and what it waits on, after the
  # run's time by stage (#710, stages.sh).
  echo
  "$SCRIPT_DIR/stages.sh" status "$RUN_DIR" 2>/dev/null || echo "stages: could not be read"
  if [ "${next}" = decide ] || [ "${next}" = halted ] || [ "${next}" = parked ] \
     || { [ "$next" = launch ] && [ "$(get '[.decisions[] | select(.status == "waiting")] | length')" -gt 0 ]; }; then
    echo
    echo "| Decision | Ticket | Question |"
    echo "|---|---|---|"
    get '.decisions[] | select(.status == "waiting") | "| \(.id) (\(.kind)) | \(if .ticket then "#" + .ticket else "-" end) | \(.question) |"'
  fi
}

# ---------------------------------------------------------------- dispatch

# Every blocker of the ticket must be merged into the integration branch (a
# blocker in the run) or closed (one outside it). The tracker and the run
# state's blocked_by (#470) say what blocks what; git says what is merged. Refuses with 5, or 1 if either can't be read.
check_blockers() { # ticket
  local t="$1" repo= ib= tip= blockers= b= state= status= sha= from= sb= extra=
  repo=$(run_repo)
  ib=$(integration_branch)
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib") || die "no integration branch $ib"
  blockers=$(gh api "repos/$repo/issues/$t/dependencies/blocked_by") \
    || die "could not read the blockers of #$t from the tracker; not dispatching blind"
  # Blockers set in the run state (tickets.<t>.blocked_by, #470) count too; one
  # outside the run is read from the tracker.
  extra=$(printf '%s' "$blockers" | jq -r '[.[] | .number | tostring]')
  for sb in $(get --arg t "$t" '(.tickets[$t].blocked_by // [])[] | tostring'); do
    if [ -n "$(get --arg b "$sb" '.tickets[$b].status // empty')" ]; then state=open
    else
      state=$(gh api "repos/$repo/issues/$sb" | jq -r '.state | ascii_downcase') \
        || die "could not read #$sb, a blocker of #$t named in the run state, from the tracker; not dispatching blind"
    fi
    blockers=$(printf '%s' "$blockers" | jq -c --argjson n "$sb" --arg s "$state" --argjson e "$extra" \
      'if ($e | index($n | tostring)) != null then . else . + [{number: $n, state: $s, from_state: true}] end')
  done
  for b in $(printf '%s' "$blockers" | jq -r '.[] | "\(.number)=\(.state | ascii_downcase)=\(.from_state // false)"'); do
    from=; [ "${b##*=}" != true ] || from=" (from the run state)"
    b=${b%=*}
    state=${b#*=} b=${b%%=*}
    # A Human check in the run never holds anything up (references/human-checks.md).
    [ "$(get --arg b "$b" "$STATE_JQ_DEFS"' is_human_check($b)')" = false ] || continue
    status=$(get --arg b "$b" '.tickets[$b].status // ""')
    if [ -n "$status" ]; then
      sha=$(get --arg b "$b" '.tickets[$b].merge_commit // ""')
      if [ "$status" != merged ] || [ -z "$sha" ] || ! git -C "$MAIN" merge-base --is-ancestor "$sha" "$tip" 2>/dev/null; then
        state_die 5 "wave.sh: refusing #$t: its blocker #$b$from is not merged into $ib (status $status); dispatch only on merged work"
      fi
      [ "$(get --arg b "$b" '.tickets[$b].risk_gate.status? // ""')" != waiting ] \
        || state_die 5 "wave.sh: refusing #$t: its blocker #$b$from merged under a risk gate the Artisan hasn't cleared (drain.sh gate)"
      [ "$("$SCRIPT_DIR/gate.sh" holds "$RUN_DIR" "$b" "$t" 2>/dev/null)" = free ] \
        || state_die 5 "wave.sh: refusing #$t: its blocker #$b$from is in a slice whose review gate the Artisan hasn't answered (gate.sh)"
    elif [ "$state" != closed ]; then
      state_die 5 "wave.sh: refusing #$t: its blocker #$b$from, outside this run, is still open"
    fi
  done
}

# is_attempt_worktree path branch: 0 when path is the root of a worktree of
# this repo with branch checked out, the worktree a dispatch makes.
is_attempt_worktree() {
  local wt="$1" branch="$2" top="" common="" ours=""
  top=$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null) || return 1
  [ "$(cd "$top" && pwd -P)" = "$(cd "$wt" && pwd -P)" ] || return 1
  common=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  ours=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ "$(cd "$common" && pwd -P)" = "$(cd "$ours" && pwd -P)" ] || return 1
  [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" = "refs/heads/$branch" ]
}

# clear_leftover_worktree ticket attempt path branch: a dispatch stopped after
# making this attempt's worktree but before recording it and launching the
# worker leaves a worktree the state doesn't know of (#210). Removed when clean,
# so the dispatch makes it again on the same branch; the ticket is blocked (6)
# when it holds uncommitted work. Never touched: a worktree this attempt's
# worker was launched in (8), or a path that isn't this ticket's worktree (1).
clear_leftover_worktree() {
  local t="$1" n="$2" wt="$3" branch="$4" rc=0
  "$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$t" "$n" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    2) ;;
    0) state_die 8 "wave.sh: #$t attempt $n's worker was launched in $wt; leaving it for the sweep to take in" ;;
    *) state_die 1 "wave.sh: could not classify #$t attempt $n; run it again" ;;
  esac
  is_attempt_worktree "$wt" "$branch" \
    || die "$wt is in the way of #$t attempt $n and is not its worktree on $branch; not touching it"
  restore_rewritten_settings "$wt" "$t"
  if ! git -C "$MAIN" worktree remove "$wt" 2>/dev/null; then
    block "$t" "attempt $n's worktree $wt, left by a dispatch that stopped before launching its worker, has uncommitted work"
    state_die 6 "wave.sh: #$t blocked: the worktree $wt a stopped dispatch left has uncommitted work"
  fi
}

# The checks cmd_dispatch makes before it starts a worker: one row (#185).
DISPATCH_CHECKS='[is_human_check($t), .tickets[$t].status, (.tickets[$t].human == null),
     (.plan.max_agents // 5), (.tickets[$t].urgent // false),
     (if (.tickets[$t].urgent // false) == true
      then [.tickets | to_entries[] | select(.key != $t and .value.status == "in_flight" and (.value.urgent // false))] | length
      else [.tickets[] | select(.status == "in_flight" and ((.urgent // false) | not))] | length end)]'
cmd_dispatch() {
  local t="${2:-}" brief=
  local human_check= status= hands_on= in_flight= max= urgent=
  # The checks come with open_run's read (#185): the scope check between
  # them writes nothing. in_flight counts the urgent slot for an urgent
  # ticket and the Max Agents slots otherwise.
  open_run "${1:-}" human_check status hands_on max urgent in_flight -- "$STATE_JQ_DEFS$DISPATCH_CHECKS" --arg t "$t"
  [ -n "$t" ] || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --brief) [ $# -ge 2 ] || usage; brief=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  "$SCRIPT_DIR/state.sh" in-scope "$RUN_DIR" "$t" || exit $?
  [ -n "$RUN_EXTRA" ] \
    || fields human_check status hands_on max urgent in_flight -- "$STATE_JQ_DEFS$DISPATCH_CHECKS" --arg t "$t"
  [ "$human_check" = false ] \
    || die "#$t is a Human check: the Artisan answers it at a gate (gate.sh check); it is never dispatched to a worker"
  [ "$status" = queued ] || die "#$t is $status, not queued"
  # An earlier refusal is stale: only this dispatch's outcome stands (#824).
  [ "$(get --arg t "$t" '.tickets[$t].dispatch_refused != null')" = false ] \
    || apply 'del(.tickets[$t].dispatch_refused)' --arg t "$t"
  [ "$hands_on" = true ] \
    || die "#$t is a hands-on ticket, held for the Artisan (human.sh); it is never dispatched to a worker"
  if [ "$urgent" = true ]; then
    # The one extra slot above Max Agents (lever.sh urgent): a second urgent
    # ticket waits until the first has left it.
    [ "$in_flight" -lt 1 ] || state_die 9 "wave.sh: the urgent slot is taken: another urgent ticket is in flight; #$t waits"
  else
    [ "$in_flight" -lt "$max" ] || state_die 9 "wave.sh: no free slot: $in_flight of Max Agents $max in flight"
  fi
  # The plan-window guard and the budget (budget.sh, #72): 18 parked, 17 the
  # overrun gate, 12 halted. Work already in flight is never stopped.
  "$SCRIPT_DIR/budget.sh" guard "$RUN_DIR" >&2 || exit $?
  # Parked on CI (the merge gate got no conclusion): nothing new starts.
  local ci_parked= ci_park_why=
  fields ci_parked ci_park_why -- '[.ci_park != null, .ci_park.why]'
  [ "$ci_parked" = false ] \
    || state_die 19 "wave.sh: parked on CI: $ci_park_why; nothing dispatches until the park is cleared (wave.sh unpark-ci)"
  # An urgent ticket was approved by being marked urgent: it dispatches at
  # once, whatever blocks it or runs beside it.
  if [ "$urgent" != true ]; then
    check_blockers "$t"
  fi
  # The Artisan's hold, and for a ticket that is not urgent the overlap.
  "$SCRIPT_DIR/wave-width.sh" check "$RUN_DIR" "$t" || exit $?
  # From here the ticket is dispatchable: a refusal is recorded, so the
  # orchestrator's exit can't pass as completed with it still queued (#824).
  REFUSED_TICKET=$t
  STATE_OUTER_TRAP='note_refusal $?'
  trap "$STATE_OUTER_TRAP" EXIT

  local ib= base= branch= n= wt= prev= repo= title= path= expected= estimate= minutes= model= turns= deadline= prompt= pid= ref=
  local pre= attempts=
  fields ib pre branch attempts prev -- '[.integration.branch, (.merge_gate.pre // .merge_batch.pre // ""),
    .tickets[$t].branch, .tickets[$t].attempts, (.tickets[$t].worktree // "")]' --arg t "$t"
  # integration_tip, from the values just read.
  if [ -n "$pre" ]; then base=$pre; else base=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib"); fi
  # An urgent ticket branches from main, not from the integration branch.
  [ "$urgent" != true ] || base=$(git -C "$MAIN" rev-parse "refs/heads/$(main_branch)") || die "no main branch to branch #$t from"
  n=$(( $attempts + 1 ))
  wt="$WT_ROOT/$RUN_ID-$t.$n"
  # A fresh worker never starts while the last attempt's session is still
  # ending in its worktree (a worker can report failed before it exits).
  if [ "$n" -gt 1 ]; then
    # Exit 2 is "no such attempt" (a ticket held for a question never started
    # one): nothing is running. Any other error stops the dispatch.
    prev_rc=0
    prev_cls=$("$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$t" "$((n - 1))" 2>/dev/null) || prev_rc=$?
    case "$prev_rc" in 0 | 2) ;; *) state_die 1 "wave.sh: could not classify #$t attempt $((n - 1)); run it again" ;; esac
    case "$prev_cls" in
      running*) state_die 8 "wave.sh: #$t's attempt $((n - 1)) is still ending; dispatch the retry once it has" ;;
    esac
  fi
  # The attempt before this one ended without a completion line (#464): its one
  # automatic retry when none ran yet (recorded below, once the worktree is
  # made), whoever asked for the retry.
  local not_completed=false auto_retry=false lost=false steered=false
  if [ "$n" -gt 1 ]; then
    not_completed=$(get --arg t "$t" --argjson p "$((n - 1))" '[.tickets[$t].failures[] | select(.attempt == $p and .kind == "not-completed")] | length > 0')
    [ "$not_completed" = false ] || auto_retry=$(get --arg t "$t" '(.tickets[$t].auto_retry // null) == null')
  fi
  # A requeued attempt's session was lost (#824); a steered one was stopped, or
  # its design question ruled (#976). Both only name the WIP commit below.
  [ "$n" -le 1 ] || lost=$(get --arg t "$t" --argjson p "$((n - 1))" 'any(.tickets[$t].requeues // [] | .[]; .attempt == $p)')
  [ "$n" -le 1 ] || steered=$(get --arg t "$t" --argjson p "$((n - 1))" 'any(.tickets[$t].steering // [] | .[]; .attempt == $p)')
  if [ -n "$prev" ] && [ -d "$prev" ]; then
    # A retry continues the same branch in a fresh worktree. However the last
    # attempt ended (also blocked, #982), what it left uncommitted is committed
    # as WIP first. Not off the branch: removing the worktree would lose that
    # commit.
    restore_rewritten_settings "$prev" "$t"
    if [ -n "$(git -C "$prev" status --porcelain 2>/dev/null)" ] && is_attempt_worktree "$prev" "$branch"; then
      local wip_why="left uncommitted work"
      [ "$not_completed" = false ] || wip_why="ended without a completion line"
      [ "$lost" = false ] || wip_why="was lost and requeued"
      [ "$steered" = false ] || wip_why="was stopped and steered"
      if git -C "$prev" add -A >/dev/null 2>&1 \
        && git -C "$prev" commit -q --no-verify -m "WIP: attempt $((n - 1)) of ticket $t $wip_why (automatic)" >/dev/null 2>&1; then
        apply 'event({event: "wip-commit", ticket: $t, attempt: ($n - 1), automatic: true,
                      commit: $c}; $now)' --arg t "$t" --argjson n "$n" --arg c "$(git -C "$prev" rev-parse HEAD)"
      else
        echo "wave.sh: #$t: the automatic WIP commit in $prev failed" >&2
      fi
    fi
    if ! git -C "$MAIN" worktree remove "$prev" 2>/dev/null; then
      block "$t" "attempt $((n - 1))'s worktree $prev has uncommitted work, so no fresh worker can take the branch"
      state_die 6 "wave.sh: #$t blocked: the previous attempt's worktree $prev has uncommitted work"
    fi
  fi
  # This attempt's worktree already there (the previous one is gone by now):
  # a dispatch stopped before recording it. Its branch is reused below.
  if [ -e "$wt" ]; then
    clear_leftover_worktree "$t" "$n" "$wt" "$branch"
  elif [ "$n" -eq 1 ] && [ -z "$prev" ]; then
    # No attempt of this run recorded the branch: an earlier run left it (#977).
    move_branch_aside "$t" "$branch"
  fi
  mkdir -p "$WT_ROOT"
  if git -C "$MAIN" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
    git -C "$MAIN" worktree add -q "$wt" "$branch" >/dev/null 2>&1 || die "could not add worktree $wt for $branch"
  else
    git -C "$MAIN" worktree add -q -b "$branch" "$wt" "$base" >/dev/null 2>&1 || die "could not add worktree $wt"
  fi
  # The project's worktree_setup (#173) runs before the worker starts. If it
  # fails the attempt fails with the reason "setup", not a red test; nothing
  # ran in the worktree, so it goes, and the attempt is the one that counts.
  if ! worktree_setup "$wt"; then
    git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || true
    apply '.tickets[$t].attempts += 1 | failed_attempt($t; $r; $now)' --arg t "$t" --arg r "$SETUP_ERR"
    state_die 6 "wave.sh: #$t attempt $n: $SETUP_ERR; it is now $(get --arg t "$t" '.tickets[$t].status')"
  fi

  if [ "$auto_retry" = true ]; then
    apply '.tickets[$t].auto_retry = $n
      | event({event: "auto-retry", ticket: $t, attempt: $n, automatic: true,
               why: "attempt \($n - 1) ended without a completion line"}; $now)' --arg t "$t" --argjson n "$n"
  fi

  # Everything the prompt and the launch need, in one read (#185). Each list
  # comes as its lines, as `get` would print them, with an "x" after them so
  # no trailing newline of theirs is cut.
  local plugin_version= n_answers= answers= n_notes= notes= n_changes= changes= n_steering= steering=
  local n_failures= attempts_allowed= last_failure= n_provisional= provisional= n_merged_since= merged_since=
  fields repo title path expected estimate minutes model turns deadline plugin_version \
    n_answers answers n_notes notes n_changes changes n_steering steering \
    n_failures attempts_allowed last_failure n_provisional provisional n_merged_since merged_since -- "$PATHS_JQ"'
    def lines(f): ([f | . + "\n"] | add // "") + "x";
    .plan.tickets[$t] as $p | .tickets[$t] as $k
    | [.repo, ($p.title // "untitled"), ($p.ticket_path // ""),
       ($p.expected_output // "see the ticket'"'"'s acceptance criteria"), ($p.estimate_usd // 1),
       ($p.expected.minutes // 30), ($p.model // ""), ($p.caps.max_turns // ""), ($p.caps.deadline_seconds // ""),
       (.waves | last | .plugin_version // "unknown"),
       (($k.answers // []) | length), lines($k.answers[]? | "  - #\(.question): \(.answer)"),
       (($k.notes // []) | length), lines($k.notes[]? | "  - \(.note)\(if .issue then " (exception gate #\(.issue))" else "" end)"),
       (($k.criteria_changes // []) | length),
       lines($k.criteria_changes[]?
         | "  - \(.criterion): " + (if .action == "rewrite" then "now reads: \(.as)"
             elif .action == "split" then "moved to #\(.to); not yours to meet"
             else "dropped; not yours to meet" end)
           + (if .why then " (\(.why))" else "" end)),
       (($k.steering // []) | length), lines($k.steering[]? | "  - \(.note) (attempt \(.attempt))"),
       ($k.failures | length), ((.plan.attempts_per_ticket // 2) + ($k.extra_attempts // 0)),
       ($k.failures | last | "\(.reason)"),
       # The risk gates reviewed after the fact that this ticket is built on (#705).
       ([(.review_gates // [])[] | select(.after_the_fact and .status == "folded" and ((.built_on // []) | index($t)))] as $on
        | ([$on[].cards[]?] | length), lines($on[] | .id as $g | .cards[]?
            | "  - #\(.ticket), risk gate \($g): \(.question // "-") → \(.choice // "-")"))]
       # Tickets whose expected files overlap this one that merged since its
       # last attempt was dispatched (#708): they held nothing while it was
       # not in flight, so its branch may not have them yet.
       + (. as $s | (.plan.tickets[$t].expected_files // null) as $mine
          | (last(.events[]? | select(.event == "dispatch" and .ticket == $t) | .seq) // null) as $since
          | [if $since == null then empty else .events[]
             | select(.event == "merge" and .ticket != $t and .seq > $since) | .ticket end]
          | unique
          | [.[] as $o | paths_overlap($mine; $s.plan.tickets[$o].expected_files // null) as $hit
             | select($hit != null)
             | "  - #\($o) (" + (if $hit == "unknown" then "one of you declares no expected_files"
                                 else "both expect \($hit)" end) + ")"]
          | [length, lines(.[])])' --arg t "$t"
  estimate=$(clamp_estimate "$estimate")
  if [ -n "$path" ]; then ref="$path (ticket $t)"; else ref="#$t on $repo"; fi

  mkdir -p "$RUN_DIR/prompts"
  prompt="$RUN_DIR/prompts/$t.$n.md"
  cat >"$prompt" <<EOF
/artisan-agent:implement $ref: $title

You are the worker for ticket $t, attempt $n, in run $RUN_ID.
- Base: $base ($([ "$urgent" = true ] && echo "main, because this ticket is urgent and ships on its own PR to main" || echo "the integration branch $ib")). Your branch: $branch, already checked out here.
- Expected output: $expected
- Plugin version this wave: $plugin_version. Guardrails in force for this wave, with their versions: run $SCRIPT_DIR/guardrails.sh resolve --run-dir $RUN_DIR --ticket $t (an area-scoped guardrail is listed only if this ticket touches its area; plugin version and source commits are in the state file's latest wave). Follow them; product beats team beats individual.
- Write the evidence record to the result file named below, as in $PLUGIN_DIR/references/evidence-record.md.
- Do not close the ticket, edit the tracker or merge. Do not use git stash; commit instead. Never push, with one exception: when a recorded check needs something your machine lacks (checks.sh run --worker prints it as ci_only), run worker-ci.sh run, which pushes your agent/$t branch and waits for the gate workflow. Make no other push.
- The one merge you make: before hand-in, merge the current integration branch ($([ "$urgent" = true ] && main_branch || echo "$ib")) into your branch if it moved since your base, then rerun your covering tests, guard tests and checks on the result; name the integration commit you merged in the record's integration_merge (null when it had not moved).
- Dependencies (such as node_modules) are installed by the project's worktree_setup before you start. If a tool is "not found" or a module is missing, that is a setup failure, not a code failure: say so in your notes and don't change the code to work around it.
EOF
  # Every skill call the process check requires, from the list verify.sh reads (#834).
  printf -- '- Call each of these through the Skill tool, and list each in your record'"'"'s skills; the verifier fails an attempt that lacks one (mattpocock-skills:tdd before your first test):\n' >>"$prompt"
  printf '  - %s\n' $PROCESS_SKILLS >>"$prompt"
  # The checks this machine leaves to CI on the branch (a need it lacks, #542):
  # the brief names each and requires worker-ci.sh for them (#476).
  local ci_checks=
  ci_checks=$( (cd "$MAIN" && "$SCRIPT_DIR/checks.sh" ci-only) 2>/dev/null | sed 's/^/  - /') || ci_checks=
  if [ -n "$ci_checks" ]; then
    printf -- '- These recorded checks never run on your machine, so you must run worker-ci.sh run for them once everything is committed (the only push you may make), and hand in a green run in ci_runs:\n%s\n' "$ci_checks" >>"$prompt"
  fi
  # The machine the worker is on, and how its full suite reaches the suite host (#438).
  local me= suite_host=
  me=$(hostname -s 2>/dev/null || hostname)
  suite_host=$(suite_host_setting "$MAIN")
  if [ -z "$suite_host" ]; then
    if (cd "$MAIN" && "$SCRIPT_DIR/config.sh" get ci_gate.workflow 2>/dev/null | jq -e '(. // "") != ""' >/dev/null); then
      printf -- '- No suite host is set: worker-suite.sh run runs your full suite as a CI run on agent/%s, pushing it through worker-ci.sh, so that push is allowed. Put its ci_run in ci_runs; it stands for any CI-only check too, so do not run worker-ci.sh again for the same commit.\n' "$t" >>"$prompt"
    fi
  elif suite_host_is_local "$suite_host"; then
    printf -- '- Machine: you are on %s, which is the suite host (%s). There is no ssh hop: worker-suite.sh runs the full suite here, in a fresh clone of your commit. Never ssh to %s.\n' "$me" "$suite_host" "$suite_host" >>"$prompt"
  else
    printf -- '- Machine: you are on %s; the suite host is %s, reached over ssh by worker-suite.sh.\n' "$me" "$suite_host" >>"$prompt"
  fi
  [ -z "$brief" ] || printf -- '- Brief: %s\n' "$brief" >>"$prompt"
  # The ADRs that govern the ticket, read from the main checkout's docs/adr
  # now, so one written after the ticket was published is named too (#613).
  local adrs=
  adrs=$(governing_adrs "$MAIN" "$t" "$repo" "$path" "$title" "$expected" \
    "$(get --arg t "$t" '.plan.tickets[$t].expected_files // null | tojson')")
  if [ -n "$adrs" ]; then
    printf -- '- ADRs that govern this ticket, including any written after it was published. Read each before you build and build to it. Where the ticket cannot be built without working against one, that is an open decision (criterion 8, case adr) to file, not a choice to make:\n%s\n' "$adrs" >>"$prompt"
  fi
  # A journey-step ticket (its plan entry's steps, from its Steps line) proves
  # each changed step with a built screenshot as well as tests (#333).
  local steps=
  steps=$(get --arg t "$t" '(.plan.tickets[$t].steps // []) | if type == "array" then map(strings) | join(", ") else "" end')
  if [ -n "$steps" ]; then
    printf -- '- Journey steps this ticket changes: %s. Prove each with tests and meet its built-screenshot criterion: once the step is built, capture it from your build with %s capture --run-dir %s --ticket %s --attempt %s --step "<step>", and put each entry it prints in your record'"'"'s built_screenshots. The screenshot stays in the run folder; the verifier counts it as that criterion'"'"'s evidence and lists any difference from the design screenshot for the Human check, which decides whether it matches.\n' \
      "$steps" "$SCRIPT_DIR/built-screenshot.sh" "$RUN_DIR" "$t" "$n" >>"$prompt"
  fi
  # A risk gate reviewed after the fact (#705) didn't hold this ticket: it
  # builds on the gate's cards as they stand, which the end gate reviews.
  if [ "$n_provisional" -gt 0 ]; then
    printf -- '- You build on choices the Artisan has not reviewed yet: a risk gate on a ticket you depend on goes to the end gate. Build on each as it stands; if the Artisan changes one there, a rework ticket follows:\n' >>"$prompt"
    printf '%s' "${provisional%x}" >>"$prompt"
  fi
  # The Artisan's answers to the questions an earlier worker filed (questions.sh).
  if [ "$n_answers" -gt 0 ]; then
    printf -- '- The Artisan has answered what blocked an earlier attempt; treat each answer as decided, and continue from the branch:\n' >>"$prompt"
    printf '%s' "${answers%x}" >>"$prompt"
  fi
  # Notes the Artisan gave on a retry: at an exception gate (gate-action.sh retry)
  # or on its decision (lever.sh decide, #920).
  if [ "$n_notes" -gt 0 ]; then
    printf -- '- The Artisan sent this ticket back with notes on a retry; follow them:\n' >>"$prompt"
    printf '%s' "${notes%x}" >>"$prompt"
  fi
  # Criteria the Artisan changed at an exception gate
  # (#186): the verifier judges the ticket's criteria with these applied.
  if [ "$n_changes" -gt 0 ]; then
    printf -- '- The Artisan changed these acceptance criteria at an exception gate; the verifier judges the ticket with them applied, whatever the ticket still says:\n' >>"$prompt"
    printf '%s' "${changes%x}" >>"$prompt"
  fi
  # Steering (lever.sh steer): the Artisan stopped the last attempt and gave notes.
  if [ "$n_steering" -gt 0 ]; then
    printf -- '- The Artisan stopped an earlier attempt to steer you, or answered its design question. This is not a failed attempt: continue from the branch, and follow their notes:\n' >>"$prompt"
    printf '%s' "${steering%x}" >>"$prompt"
  fi
  if [ "$auto_retry" = true ]; then
    printf -- '- This is the automatic retry (#464): the last attempt ended without a completion line. A WIP commit holds its work, if it left any uncommitted; build on it and finish the ticket.\n' >>"$prompt"
  fi
  if [ "$n_merged_since" -gt 0 ]; then
    printf -- '- These tickets whose expected files overlap yours have merged into the integration branch since your last attempt. Your branch may not have them yet: merge the integration branch before you build on the files you share:\n' >>"$prompt"
    printf '%s' "${merged_since%x}" >>"$prompt"
  fi
  # The last attempt vanished (also one requeued after a host restart, which is
  # no failure) after committing (#833): the retry verifies that work before it
  # builds anything. A steered attempt is not one: its notes change the work.
  # .from is the branch head past which the work is unverified: this attempt's
  # start, or the vanished attempt's whose work it was handed.
  mkdir -p "$RUN_DIR/prompts"
  local holds_work= from= since=
  from=$(git -C "$MAIN" rev-parse "refs/heads/$branch")
  since=$(cat "$RUN_DIR/prompts/$t.$((n - 1)).from" 2>/dev/null) || since=
  case "${prev_cls:-}" in
    "failed vanished"*)
      if [ ! -f "$RUN_DIR/results/$t.$((n - 1)).result.json" ] && [ ! -f "$RUN_DIR/steering/$t.$((n - 1)).json" ] && [ -n "$since" ] \
        && [ "$(git -C "$MAIN" rev-list --count --no-merges "$from" "^$since" "^$base")" -gt 0 ]; then
        holds_work=1
        from=$since
        printf -- '- The last attempt vanished (its runner was gone, with no result) after committing to %s. The branch holds its work. Verify it first; do not rebuild it. Run the floor: %s floor --base %s --head HEAD --learned %s, and run the test files it prints. Then check git diff %s...HEAD against every acceptance criterion. When the floor passes and the branch covers them all, build nothing: go on to the review and the evidence record. Build, test-first, only what is missing or red. Invoke the mattpocock-skills:tdd and mattpocock-skills:code-review skills all the same: the verifier requires both.\n' \
          "$branch" "$SCRIPT_DIR/selection.sh" "$base" "$RUN_DIR/learned-floor.txt" "$base" >>"$prompt"
      fi ;;
  esac
  printf '%s\n' "$from" >"$RUN_DIR/prompts/$t.$n.from"
  if [ "$n" -gt 1 ] && [ "$n_failures" -gt 0 ]; then
    printf -- '- This is a retry, attempt %s of %s. The last attempt failed: %s\n' "$n" \
      "$attempts_allowed" "$last_failure" >>"$prompt"
    failure_evidence "$t" "$((n - 1))" "$holds_work" >"$RUN_DIR/prompts/$t.$n.failure.md"
    { echo; cat "$RUN_DIR/prompts/$t.$n.failure.md"; } >>"$prompt"
  fi

  # The ticket's wave, worktree and base are written before its worker
  # starts. A stop between the launch and its record (the orchestrator
  # stopped at its deadline) then leaves a ticket the sweep takes the
  # launched attempt into, so the orchestrator's exit still names it (#190).
  apply 'current_wave as $w | .tickets[$t] |= (.worktree = $wt | .base = $base | .wave = $w)' \
    --arg t "$t" --arg wt "$wt" --arg base "$base"

  read_extra_args
  headless_args "$SESSION_TOOLS"
  local caps=()
  [ -z "$turns" ] || caps+=(--max-turns "$turns")
  [ -z "$deadline" ] || caps+=(--deadline-seconds "$deadline")
  [ -z "$model" ] || caps+=(--model "$model")
  pid=$("$SCRIPT_DIR/run-ticket.sh" --run-dir "$RUN_DIR" --ticket "$t" --attempt "$n" \
    --prompt-file "$prompt" --workdir "$wt" --estimate-usd "$estimate" --expected-minutes "$minutes" \
    ${caps[@]+"${caps[@]}"} \
    -- "${HEADLESS_ARGS[@]}" --add-dir "$RUN_DIR/results" \
    ${EXTRA[@]+"${EXTRA[@]}"}) || die "could not launch the worker for #$t"

  if [ -n "$deadline" ]; then
    "$SCRIPT_DIR/state.sh" dispatch "$RUN_DIR" "$t" "$pid"
  else
    "$SCRIPT_DIR/state.sh" dispatch "$RUN_DIR" "$t" "$pid" \
      "$(awk -v now="$(state_now)" -v m="$minutes" 'BEGIN { printf "%d", now + m * 120 }')" # portable: numbers only
  fi
  printf '%s\n' "$pid"
}

# note_refusal status: cmd_dispatch's exit trap. A dispatchable ticket still
# queued after a failed dispatch keeps tickets.<t>.dispatch_refused (#824).
REFUSED_TICKET=
note_refusal() { # status
  [ "$1" -ne 0 ] || return 0
  STATE_OUTER_TRAP=
  apply 'if .tickets[$t].status != "queued" then . else
      current_wave as $w | .tickets[$t].dispatch_refused = {wave: $w, exit: $rc, at: $now}
      | event({event: "dispatch-refused", ticket: $t, wave: $w, exit: $rc}; $now) end' \
    --arg t "$REFUSED_TICKET" --argjson rc "$1"
  exit "$1"
}

# The branch the Artisan's PRs go to (and an urgent ticket branches from).
main_branch() {
  [ -z "${ARTISAN_MAIN_BRANCH:-}" ] || { printf '%s\n' "$ARTISAN_MAIN_BRANCH"; return; }
  git -C "$MAIN" symbolic-ref -q --short HEAD 2>/dev/null || echo main
}

# failure_evidence ticket attempt: what a retry's fresh worker is told about
# the attempt that failed, from that attempt's files and its branch. Bounded:
# a few lines from each source, never a transcript. A third argument says the
# commits are a vanished attempt's work, to be verified first (#833).
failure_evidence() {
  local t="$1" p="$2" holds_work="${3:-}" w="$RUN_DIR/workers/$1.$2" res="$RUN_DIR/results/$1.$2.result.json"
  local exitf="$RUN_DIR/results/$1.$2.exit.json" branch= base= log=
  echo "## Failure evidence from attempt $p"
  echo
  get --arg t "$t" --argjson p "$p" '.tickets[$t].failures[] | select(.attempt == $p) | "- Why it counted as failed: \(.reason)"'
  echo "- Judged from its files: $("$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$t" "$p" 2>/dev/null || echo "unknown")"
  [ ! -f "$exitf" ] || jq -r '"- Exit record: \(.reason), exit code \(.exit_code)"' "$exitf" 2>/dev/null || true
  [ ! -f "$w/output.json" ] || jq -r '"- Session: \(.subtype // "-"), is_error \(.is_error | tostring), \(.num_turns // "-") turns"' "$w/output.json" 2>/dev/null || true
  if [ -f "$res" ]; then
    jq -r '
      "- Its evidence record said: status \(.status // "-")"
        + (if .tests then ", covering tests \((.tests.files // []) | join(" ")) \(if .tests.suite_passed == true then "passed" else "failed" end) (\(.tests.summary // "-"))" else "" end),
      ((.acceptance // [])[] | select(.met != true) | "- Not met: \(.criterion) (\(.evidence.why // "no reason given"))"),
      ((.unsure // [])[] | "- Unsure: \(.)"),
      (if .notes then "- Notes: \(.notes)" else empty end)' "$res" 2>/dev/null || true
  else
    echo "- It wrote no evidence record."
  fi
  # A verifier's fail: what it found unmet, from the contract it judged.
  if [ -f "$RUN_DIR/verify/$t.$p.evidence.json" ]; then
    jq -r '
      "- The verifier found \(.criteria_met) of \(.criteria_total) criteria met:",
      (.acceptance[] | select(.met != true and .human != true and .gate != true) | "- Unmet (verifier): \(.criterion) (\(.evidence.why // "no reason given"))"),
      (.acceptance[] | select(.human == true) | "- Needs a human check, not yours to meet (verifier): \(.criterion) (\(.evidence.why // "no reason given"))"),
      (.acceptance[] | select(.gate == true) | "- Checked by the merge gate, not yours to meet (verifier): \(.criterion)"),
      (.acceptance[] | select(.unmeetable != null and .unmeetable.verifier_agrees != true)
        | "- The last worker said no worker could meet \(.criterion) (\(.unmeetable.why)); the verifier did not agree, so meet it: \(.evidence.why // "no reason given")"),
      ((.verifier.unsure // [])[] | "- The verifier was unsure: \(.)")' "$RUN_DIR/verify/$t.$p.evidence.json" 2>/dev/null || true
  fi
  # A red CI merge gate (#176): the tests it failed, read from the CI log.
  get --arg t "$t" --argjson p "$p" '.tickets[$t].failures[] | select(.attempt == $p and .kind == "ci") | .ci
    | (.failing_tests // {tests: [], total: 0}) as $f
    | "- The merge gate ran the full suite on CI with your work merged, and it went red (\(.conclusion // "red") on \(.url // "no run")). The failing tests\(if $f.truncated then " (the first \($f.tests | length) of \($f.total))" else "" end), as job: place name: message:",
      ($f.tests[] | "    - \(.job): \([.where, .name] | map(select(. != null)) | join(" "))\(if .message then ": \(.message)" else "" end)"),
      (if $f.tests == [] then
         (if ($f.excerpt // []) != [] then "    No test could be named from the log; its last error lines:", ($f.excerpt[] | "    - \(.)")
          else "    No failing test could be read from the log\(if $f.why then " (\($f.why))" else "" end); open the run to see what failed." end)
       else empty end),
      "- The break may be outside the tests you ran last time: run these failing tests (or the specs they are in) yourself before you finish, as well as your covering tests."'
  branch=$(get --arg t "$t" '.tickets[$t].branch')
  base=$(get --arg t "$t" '.tickets[$t].base // ""')
  if [ -n "$base" ] && log=$(git -C "$MAIN" log --oneline -n 10 "$base..refs/heads/$branch" 2>/dev/null) && [ -n "$log" ]; then
    local use="build on them or replace them"
    [ -z "$holds_work" ] || use="they hold its work: verify them first"
    echo "- Its commits, already on $branch ($use):"
    printf '%s\n' "$log" | sed 's/^/    /'
  else
    echo "- It left no commits on $branch."
  fi
  if [ -f "$w/output.json" ] && [ -n "$(jq -r '.result // empty' "$w/output.json" 2>/dev/null)" ]; then
    echo "- The end of its last reply:"
    jq -r '.result' "$w/output.json" | tail -n 8 | sed 's/^/    /'
  fi
  if [ -s "$w/stderr.log" ]; then
    echo "- The end of its stderr:"
    tail -n 8 "$w/stderr.log" | sed 's/^/    /'
  fi
}

# ------------------------------------------------------------------- merge

# The sweep can record a result before the session has written its JSON
# output; once the attempt has ended, take its cost from there.
record_session_cost() { # ticket attempt
  local usd=
  usd=$(jq -r '.total_cost_usd // empty' "$RUN_DIR/workers/$1.$2/output.json" 2>/dev/null || true)
  [ -n "$usd" ] || return 0
  apply 'attempt_cost($t; $n; $usd)
    | .costs.workers_usd = ([.tickets[].cost_usd // 0] | add // 0)
    | .costs.total_usd = (.costs.workers_usd + .costs.orchestrator_usd)' --arg t "$1" --argjson n "$2" --argjson usd "$usd"
}

# Paths stay a list end to end: git's -z output (no quoting, no splitting on
# spaces) becomes a JSON array, and only messages join it for display.
unmerged_json() { # worktree
  git -C "$1" diff -z --name-only --diff-filter=U | jq -Rs 'split("\u0000")[:-1]'
}
join_paths() { # JSON array -> "a b c" for messages
  jq -r 'join(" ")' <<<"$1"
}

# An urgent ticket reaching a merge gate is main joining the integration
# branch after its PR merged (end-gate.sh urgent-finish), never the ticket's
# own branch (#143). Its failures queue a decision instead of blocking it.
is_urgent_sync() { [ "$(get --arg t "$1" '.tickets[$t].urgent // false')" = true ]; }

# unrecord_merge ticket: a red gate overrides a merge the reconciler recorded
# while the gate ran (#443): the merge was undone, so the ticket is returned
# again, with no merge commit, for the red handling that follows. A ticket
# not recorded merged is left as it is.
unrecord_merge() {
  apply '.tickets[$t] |= (if .status == "merged" then .status = "returned" | .merge_commit = null else . end)
    | .integration.merges |= map(select(.ticket != $t))' --arg t "$1"
}

# ci_red ticket why gate-record: a red CI merge gate (failure or timed_out,
# #176) is a failed attempt of kind ci, the merge already undone: the ticket
# is queued for a fresh worker, whose notes list the failing tests the
# gate's record read from the CI log (failure_evidence), or, once it has
# used its attempts, blocked with an exception decision whose gate lists
# them (gate-action.sh). The reason names the first few.
ci_red() {
  local t="$1" why="$2" g="$3" names=""
  names=$(jq -r '(.failing_tests.tests // []) as $ts | (.failing_tests.total // ($ts | length)) as $n
    | (if .base_check.verdict == "unchecked" and $ts != [] then "; the gate couldn'"'"'t name the base'"'"'s failing tests, so it did not judge the base" else "" end) as $unj
    | if $ts == [] then "; the gate couldn'"'"'t name the failing tests" + (if .base_check.verdict == "unchecked" then ", so it did not judge the base" else "" end)
      else $unj + "; failing: " + ([$ts[:3][] | [.where, .name] | map(select(. != null)) | join(" ")] | join(", "))
        + (if $n > 3 then ", and \($n - 3) more" else "" end) end' <<<"$g")
  apply 'failed_attempt($t; $r; $now)
    | .tickets[$t].failures[-1] += {kind: "ci", ci: ($g | {run_id, url, conclusion, failing_tests})}
    | .events[-1] += {kind: "ci"}
    | (.tickets[$t] | if .status == "queued"
          then "queued for attempt \(.attempts + 1) with the failing tests in its notes"
          else "blocked, with an exception decision" end) as $next
    | if (($g.failing_tests.tests // []) | length) > 0
      then event({event: "gate-red", ticket: $t, tests: $n, url: ($g.url // null), next: $next}; $now)
      else event({event: "gate-unnamed", ticket: $t, run_id: ($g.run_id // null), url: ($g.url // null), next: $next}; $now) end' \
    --arg t "$t" --arg r "$why$names" --argjson g "$g" --arg n "$(test_names "$(jq -c '.failing_tests // {}' <<<"$g")")"
}

# The words a red or parked merge gate is told in, for wave.sh wait and status (#447).
GATE_LINE_JQ='def gate_line:
  if .event == "gate-red"
  then "red merge gate: #\(.ticket): failing: \(.tests); \(.next)\(if .url then " (\(.url))" else "" end)"
  elif .event == "gate-unnamed"
  then "unreadable merge gate: #\(.ticket): no failing test named (\(.why // (if .url then "run \(.run_id // "unknown"), \(.url)" else "run \(.run_id // "unknown")" end))); \(.next)"
  else "parked merge gate (\(.reason)): #\(.ticket): \(.detail // "no detail"); see wave.sh status" end;
def gate_event: .event == "gate-red" or .event == "gate-unnamed" or (.event == "parked" and (.reason == "ci" or .reason == "base"));
'

# ci_red_next ticket: what became of a ticket after ci_red, for a message.
ci_red_next() {
  get -r --arg t "$1" '.tickets[$t] | if .status == "queued"
    then "a failed attempt: queued for attempt \(.attempts + 1) with the failing tests in its notes"
    else "a failed attempt, its last: blocked, with an exception decision" end'
}

# gate_failed ticket reason: the merge was undone. A ticket is blocked; an
# urgent ticket's main sync queues a decision (its PR is merged already).
gate_failed() {
  # A gate with no test names to give (the local suite's log, an urgent merge): its own event (#447).
  apply 'event({event: "gate-unnamed", ticket: $t, why: $w, next: (if $u then "its main sync waits on a decision" else "blocked" end)}; $now)' \
    --arg t "$1" --arg w "$2" --argjson u "$(is_urgent_sync "$1" && echo true || echo false)"
  if is_urgent_sync "$1"; then
    # Its resolve try is spent on a merge that was undone: the next urgent-finish starts afresh.
    apply '.tickets[$t].resolve = null' --arg t "$1"
    queue_sync_decision "$1" "$2"
  else
    block "$1" "$2"
  fi
}

# ship_urgent ticket sha: the full suite is green with main in the
# integration branch; record the urgent ticket shipped (as urgent-finish does).
ship_urgent() {
  local t="$1" sha="$2" url= oid= ib= repo=
  url=$(get -r --arg t "$t" '.urgent_gates[$t].pr.url // ""')
  oid=$(get -r --arg t "$t" '.tickets[$t].resolve.sync.oid // ""')
  ib=$(integration_branch)
  repo=$(get -r .repo)
  apply '
    .tickets[$t] |= (.status = "merged" | .pid = null | .merge_commit = (if $oid == "" then $sha else $oid end)
      | .suite = $r
      | .shipped = {pr: $url, main_merged_into: $ib, sync_commit: $sha, at: $now})
    | .urgent_gates[$t] += {status: "ended", ended_at: $now, sync_commit: $sha}
    | event({event: "urgent-shipped", ticket: $t, pr: $url, sync_commit: $sha}; $now)' \
    --arg t "$t" --arg oid "$oid" --arg sha "$sha" --arg url "$url" --arg ib "$ib" --argjson r "$3"
  gh issue edit "$t" -R "$repo" --remove-label in-run >/dev/null 2>&1 || echo "wave.sh: could not remove in-run from #$t" >&2
}

# Seconds wave.sh merge (and resolved) waits on a running merge gate before
# returning 20, so no call comes near the orchestrator's 2-minute Bash
# timeout (#142). --wait overrides it; 0 returns at once.
DEFAULT_GATE_WAIT_SECONDS=60

gate_wait_arg() { # value -> validated seconds
  grep -Eq '^[0-9]+$' <<<"$1" || usage
  printf '%s\n' "$1"
}

# What cmd_merge's open_run read of the gate records (#185), for settle_gate
# while RUN_READ says nothing was written since.
MERGE_CI_GATE= MERGE_GATE=
# And merge_one's count of the ticket's merge gates, for finish_merge.
MERGE_K= MERGE_K_FOR=
cmd_merge() {
  local mbatch=""
  open_run "${1:-}" mbatch MERGE_CI_GATE MERGE_GATE -- '[(.merge_batch != null), (.ci_gate != null), (.merge_gate != null)]'
  merge_hold_take "$MERGE_HOLD_WAIT" || state_die 3 "wave.sh: a relaunch holds the merge (merge.hold); merge again once the orchestrator is relaunched"
  [ -n "$RUN_EXTRA" ] || { mbatch=$(get '.merge_batch != null'); MERGE_CI_GATE= MERGE_GATE=; }
  shift
  # The tickets named, each once, in order: a list in the shell, made JSON
  # (one jq call) only for a merge batch (#185).
  local wait=$DEFAULT_GATE_WAIT_SECONDS list='[]' x="" seen=""
  local -a named=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --wait) [ $# -ge 2 ] || usage; wait=$(gate_wait_arg "$2"); shift 2 ;;
      -*) usage ;;
      *) seen=""
        for x in ${named[@]+"${named[@]}"}; do [ "$x" != "$1" ] || seen=1; done
        [ -n "$seen" ] || named+=("$1")
        shift ;;
    esac
  done
  [ "${#named[@]}" -ge 1 ] || usage
  if [ "$mbatch" = true ] || [ "${#named[@]}" -gt 1 ]; then
    list=$(jq -nc '$ARGS.positional' --args "${named[@]}")
  fi
  # A merge batch in progress is finished first, whichever of its tickets is named.
  if [ "$mbatch" = true ]; then
    [ "$(get --argjson l "$list" '[.merge_batch.tickets[] | select(. as $t | $l | index($t))] | length > 0')" = true ] \
      || state_die 20 "wave.sh: not merged yet: merge batch $(get '.merge_batch.id') ($(get -r '.merge_batch.tickets | map("#" + .) | join(", ")')) is in progress; finish it first (wave.sh merge $RUN_DIR $(get -r '.merge_batch.tickets | join(" ")'))"
    # Tickets named beside it are not in it: its report names them, to merge next.
    BATCH_EXTRA=$(get -c --argjson l "$list" '[$l[] | select(. as $t | $b.tickets | index($t) | not)]' \
      --argjson b "$(get -c '.merge_batch')")
    batch_run "$wait"
    return 0
  fi
  local batching=
  batching=$("$SCRIPT_DIR/merge-gate.sh" batch) || batching=
  # The merge gate is a queue (#703): with batching on and the gate free, it
  # takes every other verified ticket waiting beside the ones named, unless the
  # first one named merges alone: left out of a merge batch for a conflict, a
  # gate to retry (ci_retry), a conflict resolution on record, or urgent. A
  # gate in progress or a park is the named ticket's to settle.
  if [ "$batching" = on ] && ! left_out_now "${named[0]}" \
      && [ "$(get --arg t "${named[0]}" '.merge_gate == null and .ci_park == null and .base_park == null
            and (.tickets[$t] | .ci_retry == null and .resolve == null and (.urgent // false | not))')" = true ]; then
    local queued=
    queued=$(merge_queue "${named[@]}")
    if [ -n "$queued" ]; then
      # shellcheck disable=SC2206 # ticket ids, one word each
      named+=($queued)
      echo "wave.sh: the merge gate takes every verified ticket waiting: $(printf '#%s ' "${named[@]}" | sed 's/ $//' | sed 's/ /, /g')" >&2
    fi
  fi
  if [ "${#named[@]}" -gt 1 ]; then
    list=$(jq -nc '$ARGS.positional' --args "${named[@]}")
    if [ "$batching" = on ]; then
      batch_start "$wait" "$list"
      return 0
    fi
    echo "wave.sh: merge batching is off (merge-gate.sh show): #${named[0]} merges alone; merge $(jq -r '.[1:] | map("#" + .) | join(", ")' <<<"$list") after it" >&2
  fi
  merge_one "${named[0]}" "$wait"
}

# left_out_now ticket: 0 when the ticket's current attempt was left out of a
# merge batch for a conflict (batch_close): it waits for a gate of its own.
left_out_now() {
  [ "$(get --arg t "$1" '.tickets[$t] | .left_out != null and .left_out.attempt == .attempts')" = true ]
}

# merge_queue ticket...: every other ticket waiting at the merge gate, one id
# per line in ticket order: returned, with a passing verdict for its current
# attempt at its branch tip, not urgent (its own end gate), with no conflict
# resolution on record (resolve: its one try is the conflict path's), no gate
# to retry (ci_retry: its own merge retries it) and not left out of a merge
# batch for a conflict at this attempt.
merge_queue() {
  local t= branch= commit=
  get -r --argjson l "$(jq -nc '$ARGS.positional' --args "$@")" '.tickets | to_entries[]
      | select(.key as $k | $l | index($k) | not) | .value as $v
      | select($v.status == "returned" and ($v.urgent // false | not) and $v.resolve == null and $v.ci_retry == null
          and $v.evidence != null and $v.evidence.verdict == "pass" and $v.evidence.attempt == $v.attempts
          and ($v.left_out == null or $v.left_out.attempt != $v.attempts))
      | "\(.key) \($v.branch) \($v.evidence.commit)"' | sort -n \
    | while read -r t branch commit; do
        [ "$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$branch" 2>/dev/null)" != "$commit" ] || echo "$t"
      done
}

# undone_merges worktree branch ticket: the other tickets whose undone merges
# the branch carries, one "#<n>" each, comma-separated (#573). Only the gate
# makes "Merge #<n> (...) into <integration branch>" commits, on the
# integration branch, so a branch carrying one the integration branch (the
# worktree's HEAD) lacks took it from there while it was on it. It was undone
# (a red or abandoned gate) when the tip it merged (its second parent) is not
# on the integration branch either; a merge commit remade on the same tip (a
# rebuilt merge batch, a retried gate) undid no work. The ticket's own merges
# bring back only its own work.
undone_merges() {
  local ib= p2= subject= n= out=""
  ib=$(integration_branch)
  while read -r _ p2 subject; do
    case "$subject" in "Merge #"*" ("*") into $ib") ;; *) continue ;; esac
    n=${subject#Merge #}
    n=${n%% *}
    case "$n" in "$3" | *[!0-9]* | "") continue ;; esac
    case ", $out, " in *", #$n, "*) continue ;; esac
    ! git -C "$1" merge-base --is-ancestor "$p2" HEAD 2>/dev/null || continue
    out="${out:+$out, }#$n"
  done < <(git -C "$1" log --merges --format='%P %s' "HEAD..$2" 2>/dev/null)
  printf '%s\n' "$out"
}

# refuse_undone ticket worktree branch: 0 when the branch carries no undone
# merge. Otherwise the ticket is blocked, with an exception decision, and 1.
refuse_undone() {
  local undone=
  undone=$(undone_merges "$2" "$3" "$1")
  [ -n "$undone" ] || return 0
  block "$1" "its branch carries the undone merge of $undone (it merged the integration branch while that merge was on it); merging it would bring that work back. Rebuild the branch without it"
  return 1
}

# merge_one ticket wait: a merge batch of one, the merge as it always was.
merge_one() {
  local t="$1" wait="$2"
  local n= branch= wt= ib= suite= pre= title=
  wt=$(integration_worktree)
  # A gate already started: finish it, wait on it, resume it, or (dead, with
  # nothing to wait on) undo it for a retry below. First of all: a gate whose
  # merge was recorded just before a crash leaves its ticket merged, not
  # returned, and only finishing it clears the record.
  settle_gate "$t" "$wait" "$wt"
  # (An urgent ticket's own gate to retry, after its runner died or a CI park
  # cleared, is the one merge it may take: main joining the integration branch.)
  local urgent= retry=
  fields urgent retry -- '[(.tickets[$t].urgent // false), (.tickets[$t].ci_retry != null)]' --arg t "$t"
  [ "$urgent" != true ] || [ "$retry" = true ] \
    || state_die 6 "wave.sh: #$t is urgent: it ships through its own end gate and PR to main (end-gate.sh urgent-open), never into the integration branch"
  check_returned wave.sh "$t" "not merged"
  n=$ATTEMPT
  # Every check below in one read (#185).
  # abandon_pending_resolution changes only the resolve record.
  local verdict= ci_parked= ci_park_why= base_parked= rpre= rsha=
  fields branch verdict suite ci_parked ci_park_why base_parked retry rpre rsha title MERGE_K -- '[.tickets[$t].branch,
    (.tickets[$t].evidence | if . != null and .verdict == "pass" and .attempt == $n and .commit == $tip then "pass" else "" end),
    (.plan.suite_command // ""), (.ci_park != null), .ci_park.why,
    (.base_park != null and (.base_park.miss.rework // "" | tostring) != $t),
    (.tickets[$t].ci_retry != null), .tickets[$t].ci_retry.pre, .tickets[$t].ci_retry.sha,
    (.plan.tickets[$t].title // "untitled"),
    ([.events[] | select(.event == "merge-gate" and .ticket == $t)] | length)]' \
    --arg t "$t" --argjson n "$n" --arg tip "$TIP"
  MERGE_K_FOR=$t
  # Only verified work merges: a fresh verifier's pass for this attempt at
  # this commit (verify.sh, references/evidence-contract.md).
  [ "$verdict" = pass ] \
    || state_die 13 "wave.sh: #$t not merged: no passing verdict for attempt $n at $TIP; run verify.sh start, then verify.sh judge"
  [ -n "$suite" ] || die "the plan has no suite_command; the full suite must run after every merge"
  ib=$(integration_branch)
  [ "$ci_parked" = false ] \
    || state_die 19 "wave.sh: #$t not merged: the run is parked on CI ($ci_park_why); nothing merges until the park is cleared (wave.sh unpark-ci)"
  [ "$base_parked" = false ] \
    || state_die 19 "wave.sh: #$t not merged: merging is parked: $(base_red_line); clear it once the base is fixed (wave.sh unpark-base)"
  abandon_pending_resolution "$wt"
  restore_rewritten_settings "$wt" "$t"
  [ -z "$(git -C "$wt" status --porcelain)" ] || die "the integration worktree $wt has uncommitted changes"
  # The worktree starts at the branch tip: a merge a crash left ungated is dropped (#788).
  pre=$(git -C "$wt" rev-parse "refs/heads/$ib")
  integration_at "$wt" "$pre"
  # A gate to retry (a cleared CI park, or a gate that died with no outcome):
  # the same merge commit, if nothing has merged since; otherwise merged afresh.
  if [ "$retry" = true ]; then
    apply '.tickets[$t].ci_retry = null' --arg t "$t"
    if [ "$rpre" = "$pre" ] && integration_at "$wt" "$rsha" 2>/dev/null; then
      finish_merge "$t" "$n" "$wt" "$pre" "$wait"
      return 0
    fi
  fi
  refuse_undone "$t" "$wt" "$branch" \
    || state_die 6 "wave.sh: #$t not merged: $(get -r --arg t "$t" '.tickets[$t].blocked_reason')"
  # Built and gated off the branch: it moves only when the gate is green (#788).
  integration_detach "$wt"
  if ! git -C "$wt" merge --no-ff --no-edit -m "Merge #$t ($title) into $ib" "$branch" >/dev/null 2>&1; then
    local paths= pjson=
    pjson=$(unmerged_json "$wt")
    paths=$(join_paths "$pjson")
    if [ "$(get --arg t "$t" '.tickets[$t].resolve != null')" = true ] || [ -z "$paths" ]; then
      integration_abort "$wt" "$pre"
      block "$t" "merge conflict in ${paths:-unknown paths}; its one /artisan-agent:resolve-conflicts try is used"
      state_die 6 "wave.sh: #$t not merged: conflict in ${paths:-unknown paths}"
    fi
    # Left in progress for the one try at resolving it.
    apply '.tickets[$t].resolve = {attempt: $n, paths: $p, pre: $pre, outcome: "pending", at: $now}
      | event({event: "conflict", ticket: $t, paths: $p, next: "resolve-conflicts"}; $now)' \
      --arg t "$t" --argjson n "$n" --argjson p "$pjson" --arg pre "$pre"
    state_die 11 "wave.sh: #$t conflicts in $paths; run /artisan-agent:resolve-conflicts once in $wt, then wave.sh resolved $RUN_DIR $t"
  fi
  finish_merge "$t" "$n" "$wt" "$pre" "$wait"
}

# local_left_out result: {left_out} when the local gate left checks out of the
# suite (#575), else {}.
local_left_out() { jq -c '.record.left_out? // null | if . == null then {} else {left_out: .} end' "$1"; }

# gate_scope mode tickets-json pre sha: what a gate runs (ADR 0008, #841).
# Sets GATE_SCOPE (full or selection) and GATE_COMMAND (what a local gate runs
# in the suite's place; empty for full). Only a local gate selects: CI runs the
# gate workflow in full. A local gate runs the selection only when test
# selection is on, selected_tests_command is recorded, and every ticket in the
# gate was judged low risk by its verifier, with no risk_floor above low;
# the selection is the union of the floor of pre...sha and each ticket's
# extra tests, those that are files here.
# Anything it can't read is full.
GATE_SCOPE=full GATE_COMMAND= GATE_TESTS=
gate_scope() {
  local mode="$1" tickets="$2" pre="$3" sha="$4" tsel= tcmd= files= extra= f= quoted= plain= plain_ok=true
  GATE_SCOPE=full GATE_COMMAND= GATE_TESTS=
  fields tsel tcmd -- '[(.plan.config.test_selection // "on"), (.plan.config.selected_tests_command // "")]'
  [ "$tsel" = on ] && [ -n "${tcmd//[[:space:]]/}" ] || return 0
  # After a miss no merge gate selects again in the run (#845).
  [ "$(get '(.misses // []) | length == 0')" = true ] || return 0
  # A ticket's own floor above low (a miss's rework is high, #843) is full too.
  [ "$(get --argjson ts "$tickets" '[$ts[] as $t | (.tickets[$t].evidence.risk.risk? // "") == "low"
      and ((.plan.tickets[$t].risk_floor? // "low") == "low")] | all')" = true ] || return 0
  # A CI gate passes the selection to the gate workflow's `tests` input (#842),
  # and only when the workflow at sha declares it: without, it runs in full.
  if [ "$mode" = ci ] && ! gate_workflow_takes_tests "$sha"; then return 0; fi
  files=$(cd "$(integration_worktree)" && "$SCRIPT_DIR/selection.sh" floor --base "$pre" --head "$sha" --learned "$RUN_DIR/learned-floor.txt" 2>/dev/null) || return 0
  extra=$(get -r --argjson ts "$tickets" '[$ts[] as $t | (.tickets[$t].evidence.risk.tests? // [])[]] | .[]')
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$(integration_worktree)/$f" ] || continue
    quoted="$quoted$(printf '%q' "$f") "
    # The input is one space-separated value: a path with a space can't be told apart.
    case "$f" in *[[:space:]]*) plain_ok=false ;; esac
    plain="$plain$f "
  done < <(printf '%s\n%s\n' "$files" "$extra" | sort -u)
  quoted=${quoted% }
  if [ "$mode" = ci ]; then
    # Nothing selected leaves the input out: the workflow runs the full suite.
    if [ -n "$plain" ] && [ "$plain_ok" = true ]; then GATE_SCOPE=selection GATE_TESTS=${plain% }; fi
    return 0
  fi
  GATE_SCOPE=selection
  if [ -z "$quoted" ]; then GATE_COMMAND=true  # nothing selected: nothing to run
  else
    case "$tcmd" in
      *'{tests}'*) GATE_COMMAND=${tcmd//\{tests\}/$quoted} ;;
      *) GATE_COMMAND="$tcmd $quoted" ;;
    esac
  fi
}

# gate_workflow_takes_tests sha: whether the gate workflow, as it is at sha,
# declares a `tests` workflow_dispatch input (#842), read through the CI
# provider's param-defaults.
gate_workflow_takes_tests() {
  local wf=""
  wf=$(ci_setting workflow)
  [ -n "$wf" ] || return 1
  "$SCRIPT_DIR/ci-provider.sh" --provider "$(ci_provider)" --repo "$(run_repo)" --workflow "$wf" \
      param-defaults "$(integration_worktree)" "$1" 2>/dev/null | jq -e '.defaults | has("tests")' >/dev/null 2>&1
}

# gate_shadow tickets-json pre sha: shadow mode's comparison for a local gate
# (ADR 0008, #846). The gate ran the full suite in the integration worktree;
# the selection it would have run (the floor of pre...sha, the tickets' extra
# tests) is compared with the JUnit results test_results names. Each ticket
# gets the record as .shadow, a failed test outside the selection is added to
# the state's shadow_misses {test, tickets} with a shadow-miss event, and with
# no test_results the record says "not measured". Nothing else changes: a
# shadow miss gates nothing. A gate on CI keeps no per-test results here, so
# it is not compared.
gate_shadow() {
  local tickets="$1" pre="$2" sha="$3" tsel= glob= extra= f= rec= ids=
  local -a args=()
  fields tsel glob -- '[(.plan.config.test_selection // "on"), (.plan.config.test_results // "")]'
  [ "$tsel" = shadow ] || return 0
  [ "$(get '.merge_gate.mode')" = local ] || return 0
  extra=$(get -r --argjson ts "$tickets" '[$ts[] as $t | (.tickets[$t].evidence.risk.tests? // [])[]] | .[]')
  while IFS= read -r f; do
    [ -z "$f" ] || args+=(--also "$f")
  done <<<"$extra"
  [ -z "$glob" ] || args+=(--results "$glob")
  ids=$(jq -r 'join(",")' <<<"$tickets")
  mkdir -p "$RUN_DIR/merges"
  rec=$(cd "$(integration_worktree)" && "$SCRIPT_DIR/selection.sh" shadow --base "$pre" --head "$sha" --ticket "$ids" --mode shadow \
    --out "$RUN_DIR/merges/shadow-$sha.json" --learned "$RUN_DIR/learned-floor.txt" ${args[@]+"${args[@]}"} 2>/dev/null) \
    || rec=$(jq -nc --arg t "$ids" '{mode: "shadow", ticket: $t, measured: false, why: "not measured: selection.sh shadow failed",
         selection: [], misses: [], unattributed: []}')
  apply '. as $s | reduce $ts[] as $t (.; .tickets[$t].shadow = $r)
    | .shadow_misses = ((.shadow_misses // []) + [($r.misses // [])[] | {test: .test, tickets: $ts}])
    | if (($r.misses // []) | length) > 0 then event({event: "shadow-miss", tickets: $ts, tests: [$r.misses[].test], sha: $sha}; $now) else . end' \
    --argjson ts "$tickets" --argjson r "$rec" --arg sha "$sha"
}

# shadow_clear: in shadow mode, removes the files test_results names from the
# integration worktree before a local gate, so the gate's results are its own
# and not an earlier gate's.
shadow_clear() {
  local tsel= glob= f=
  fields tsel glob -- '[(.plan.config.test_selection // "on"), (.plan.config.test_results // "")]'
  [ "$tsel" = shadow ] && [ -n "$glob" ] || return 0
  # shellcheck disable=SC2086
  # Only files git doesn't track: a committed fixture the glob matches stays.
  ( cd "$(integration_worktree)" && shopt -s nullglob && for f in $glob; do
      git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 || rm -f -- "$f"
    done ) || true
}

# finish_merge ticket attempt worktree pre wait: the merge gate for the merge
# commit at the worktree's HEAD. Where it runs is the machine's merge gate
# mode (merge-gate.sh): local runs the plan's suite in the worktree; ci gates
# on the project's gate workflow for this exact commit, on a unique
# ci/<run>-<ticket>-<attempt>-<ts> branch. Either way the gate runs detached
# (merge-gate.sh start), recorded first as merge_gate, and writes its outcome
# to results/merge-<ticket>.<attempt>.g<k>.json; this call waits up to `wait`
# seconds for it (await_gate), then 20 if it is still running. Green records
# the merge; red undoes it and blocks the ticket (7); a CI that gives no
# verdict undoes it and parks the run (19) (finish_gate).
finish_merge() {
  local t="$1" n="$2" wt="$3" pre="$4" wait="$5" mode= sha= k= key= ci='{}'
  mode=$(run_gate_mode) || {
    integration_at "$wt" "$pre"
    die "could not tell this machine's merge gate mode (merge-gate.sh show); #$t not merged"
  }
  sha=$(git -C "$wt" rev-parse HEAD)
  if [ "$mode" = ci ]; then
    ci=$(gate_ci_json "$t-$n") || {
      integration_at "$wt" "$pre"
      die "#$t not merged: $NO_GATE_WORKFLOW"
    }
    # The worker's green run on its branch is offered for reuse (#194): the
    # one for its CI-only checks, else its full suite's (#543, #548). Never a
    # results ledger entry (ADR 0006).
    # merge-gate.sh reads the run itself (#212): it reuses it only when it is
    # a dispatch of the gate workflow whose name shows it ran in full and this
    # merge's tree is the tree it tested. The evidence's full is not relied on.
    ci=$(jq -c --argjson r "$(get -c --arg t "$t" --arg c "$TIP" '.tickets[$t].evidence
        | if . == null or .commit != $c then null else
            [.checks.ci_run, (.tests | objects | .full_suite | objects | .ci_run)
             | objects | select(.run_id != null and .sha != null) | {run_id, sha}] | first end')" \
      'if $r == null then . else . + {reuse: $r} end' <<<"$ci")
  fi
  # The ticket's gates so far, as merge_one read them while nothing has been
  # written since (#185).
  if [ -n "$RUN_READ" ] && [ "$MERGE_K_FOR" = "$t" ]; then k=$((MERGE_K + 1))
  else k=$(( $(get --arg t "$t" '[.events[] | select(.event == "merge-gate" and .ticket == $t)] | length') + 1 )); fi
  key="$t.$n.g$k"
  mkdir -p "$RUN_DIR/merges" "$RUN_DIR/results"
  gate_scope "$mode" "$(jq -nc --arg t "$t" '[$t]')" "$pre" "$sha"
  apply '.merge_gate = ({ticket: $t, attempt: $n, gate: $k, mode: $mode, pre: $pre, sha: $sha,
        scope: $scope, command: (if $cmd == "" then null else $cmd end),
        tests: (if $tests == "" then null else $tests end),
        result: "results/merge-\($key).json", pid_file: "merges/\($key).gate.pid",
        log: "merges/\($key).gate.log", at: $now} + $ci)
    | event({event: "merge-gate", ticket: $t, tickets: [$t], attempt: $n, gate: $k, mode: $mode, scope: $scope, sha: $sha} + (if $tests == "" then {} else {tests: $tests} end); $now)' \
    --arg t "$t" --argjson n "$n" --argjson k "$k" --arg key "$key" --arg mode "$mode" \
    --arg pre "$pre" --arg sha "$sha" --argjson ci "$ci" --arg scope "$GATE_SCOPE" --arg cmd "$GATE_COMMAND" --arg tests "$GATE_TESTS"
  if ! launch_gate; then
    integration_at "$wt" "$pre"
    apply '.merge_gate = null'
    die "#$t not merged: its merge gate did not start; see $RUN_DIR/merges/$key.gate.log"
  fi
  await_gate "$t" "$wait" "$wt"
}

# launch_gate [--resume]: start the recorded gate's detached runner
# (merge-gate.sh start). Its command line names the run folder, so a test's
# cleanup finds it.
launch_gate() {
  local p= args=() mode= workflow= branch= sha= deadline= pre= reuse= reuse_run= reuse_sha= suite= suite_log= result= pid_file= log= selected= tests=
  # The recorded gate, in one read (#185), each field as `jq -r` gives it.
  fields mode workflow branch sha deadline pre reuse reuse_run reuse_sha suite suite_log result pid_file log selected tests -- '
    .plan.suite_command as $suite | .merge_gate
    | [.mode, .workflow, .branch, .sha, .deadline, .pre, (.reuse != null), .reuse.run_id, .reuse.sha, $suite,
       (.suite_log // "merges/\(.ticket).\(.attempt).suite.log"), .result, .pid_file, .log,
       (.command // ""), (.tests // "")]'
  if [ "$mode" = ci ]; then
    args=(ci --repo "$(run_repo)" --workflow "$workflow" --branch "$branch"
          --sha "$sha" --dir "$(integration_worktree)" --deadline "$deadline"
          --base "$pre" --runner-waits "$(runner_waits)")
    # The release allowlist (#168): a merge that only changes these paths over
    # a green commit is recorded green without a dispatch.
    while IFS= read -r p; do args+=(--skip-path "$p"); done < <(skip_paths)
    if [ "$reuse" = true ]; then
      args+=(--reuse-run "$reuse_run" --reuse-sha "$reuse_sha")
    fi
    # An all-low batch's selection, for the workflow's `tests` input (#842).
    [ -z "$tests" ] || args+=(--tests "$tests")
    [ "${1:-}" != --resume ] || args+=(--resume)
    # A run no runner takes in the start window parks the gate (#461): the
    # suite is never run here in its place.
    args+=(--start-minutes "$(ci_start_minutes)")
    # Stay under the GitHub API limit (#460).
    args+=(--poll-seconds "$(ci_gate_number poll_seconds 60)" --rate-threshold "$(ci_gate_number rate_limit_threshold 300)")
    # The CI provider (ADR 0007, #539): ci_gate.provider, else github-actions.
    args+=(--provider "$(ci_provider)")
  else
    # A selection gate (#841) runs the selected tests; the rest, the suite.
    shadow_clear
    args=(local --dir "$(integration_worktree)" --command "${selected:-$suite}"
          --log "$RUN_DIR/$suite_log")
  fi
  "$SCRIPT_DIR/merge-gate.sh" start --result "$RUN_DIR/$result" \
    --pid-file "$RUN_DIR/$pid_file" --log "$RUN_DIR/$log" \
    -- "${args[@]}" >/dev/null
}

gate_pid() { cat "$RUN_DIR/$(get '.merge_gate.pid_file')" 2>/dev/null || true; }

# The recorded gate's runner is alive: its pid is live and still the runner,
# never a recycled pid. Its pid file and result are read together, once per
# check (#185), as gate_pid and gate_result read them.
gate_alive() {
  local pid="" pf="" rs=""
  fields pf rs -- '[.merge_gate.pid_file, .merge_gate.result]' || return 1
  pid=$(cat "$RUN_DIR/$pf" 2>/dev/null || true)
  state_pid_alive "$pid" || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -qF "merge-gate.sh run --result $RUN_DIR/$rs"
}

gate_result() { printf '%s/%s\n' "$RUN_DIR" "$(get '.merge_gate.result')"; }

# settle_gate ticket wait worktree: what to do with a gate recorded in
# progress. None: return. One with an outcome or a live runner: this ticket's
# is awaited and finished (await_gate exits); another ticket's is named (20).
# One whose runner died with no outcome: on CI, if its run was dispatched, a
# fresh runner waits on that same run (same branch, same run id, no new
# dispatch); otherwise the gate is undone for a retry (abandon_gate). A
# ci_gate record from before #142 has no runner, so it is a dead gate.
settle_gate() {
  local t="$1" wait="$2" wt="$3" gt="" cg="" mg=""
  if [ -n "$RUN_READ" ] && [ -n "$MERGE_GATE" ]; then cg=$MERGE_CI_GATE mg=$MERGE_GATE; else cg=$(get '.ci_gate != null'); fi
  if [ "$cg" = true ]; then
    apply '.merge_gate = (.merge_gate // (.ci_gate + {mode: "ci", deadline: (.ci_gate.at + 1800)})) | .ci_gate = null'
  fi
  [ -n "$RUN_READ" ] && [ -n "$mg" ] || mg=$(get '.merge_gate != null')
  [ "$mg" = true ] || return 0
  gt=$(get '.merge_gate.ticket')
  if gate_dead && ! revive_gate "$wt"; then
    abandon_gate "$wt"
    return 0
  fi
  [ "$gt" = "$t" ] \
    || state_die 20 "wave.sh: #$t not merged yet: #$gt's merge gate is in progress; finish it first (wave.sh merge $RUN_DIR $gt)"
  await_gate "$t" "$wait" "$wt"
}

# The recorded gate's runner died with no outcome (read twice around the
# liveness check: an outcome written meanwhile is not a death).
gate_dead() {
  local result=""
  result=$(gate_result)
  [ ! -f "$result" ] && ! gate_alive && [ ! -f "$result" ]
}

# revive_gate worktree: a dead CI gate whose run was dispatched gets a fresh
# runner that waits on that same run (same branch, same run id, no new
# dispatch). 1 when there is nothing to wait on (a local gate, or a CI gate
# cut off before its dispatch).
revive_gate() {
  local wt="$1" run=
  [ "$(get '.merge_gate.mode')" = ci ] && [ "$(git -C "$wt" rev-parse HEAD)" = "$(get '.merge_gate.sha')" ] || return 1
  run=$("$SCRIPT_DIR/merge-gate.sh" find --provider "$(ci_provider)" --repo "$(run_repo)" --workflow "$(get '.merge_gate.workflow')" \
          --branch "$(get '.merge_gate.branch')" --sha "$(get '.merge_gate.sha')" 2>/dev/null) || return 1
  launch_gate --resume || return 1
  apply 'event({event: "merge-gate-resumed", ticket: .merge_gate.ticket, branch: .merge_gate.branch, run_id: $id}
      + (if .merge_gate.batch then {batch: .merge_gate.batch, tickets: .merge_gate.tickets} else {} end); $now)' \
    --argjson id "$(jq '.id // null' <<<"$run")"
}

# await_gate ticket wait worktree: wait up to `wait` seconds for the gate's
# outcome and finish it (exits: 0 merged, 7 red, 19 parked); 20 while it runs.
await_gate() {
  local t="$1" wait="$2" wt="$3" result= end=0
  result=$(gate_result)
  end=$((SECONDS + wait))
  while [ ! -f "$result" ] && [ "$SECONDS" -lt "$end" ] && gate_alive; do
    sleep "$MERGE_POLL_SECONDS"
  done
  if [ -f "$result" ]; then
    finish_gate "$t" "$wt" "$result"
    exit 0
  fi
  if gate_alive; then
    state_die 20 "wave.sh: #$t's merge gate is running ($(get '.merge_gate | if .mode == "ci" then "CI on \(.branch)" else "the suite here" end')); wait (wait-any.sh), then run wave.sh merge $RUN_DIR $t again"
  fi
  state_die 20 "wave.sh: #$t's merge gate ended without an outcome; run wave.sh merge $RUN_DIR $t again to resume or retry it"
}

# finish_gate ticket worktree result-file: act on the gate's outcome. Green
# records the merge; red undoes it and blocks the ticket (7); on CI, no
# verdict undoes it and parks the run (19). Undo first, then clear the gate's
# record: a crash between the two leaves the record, never an ungated merge.
GATE_JSON=
finish_gate() {
  local t="$1" wt="$2" result="$3" n= pre= sha= mode= rc= suite= record= log= worker_wt= url= why= minutes=
  # What the gate's outcome is judged and recorded with, in one read (#185):
  # the writes below never change the gate record, the suite or the
  # ticket's worktree.
  local finished= no_record= scope= scmd=
  fields n pre sha mode suite finished no_record worker_wt scope scmd -- '.merge_gate as $g
    | [$g.attempt, $g.pre, $g.sha, $g.mode, .plan.suite_command,
       (.tickets[$t] | .status == "merged" and (.merge_commit == $g.sha or .shipped.sync_commit? == $g.sha)),
       ($g | {mode: "ci", workflow, branch, sha, run_id: null, url: null, conclusion: null, jobs: [], why: "merge-gate.sh gave no record"}),
       (.tickets[$t].worktree // ""), ($g.scope // "full"), ($g.command // "")]' --arg t "$t"
  rc=$(jq -r '.exit_code // 1' "$result")
  note_gate_seconds
  # Finished before (a crash after recording it): only the record is left.
  # A red outcome never counts: the reconciler may have recorded the merge
  # while the gate ran, and red overrides it (#443).
  if [ "$finished" = true ] && { [ "$rc" -eq 0 ] || is_urgent_sync "$t"; }; then
    gate_land "$wt" "$sha" "$t"
    apply '.merge_gate = null'
    printf '%s\n' "$sha"
    return 0
  fi
  [ "$finished" != true ] || unrecord_merge "$t"
  # Not green, and already undone by a call cut off before it cleared the record.
  [ "$rc" -eq 0 ] || [ "$(git -C "$wt" rev-parse HEAD)" != "$pre" ] || integration_at "$wt" "$sha"
  [ "$(git -C "$wt" rev-parse HEAD)" = "$sha" ] \
    || die "the integration worktree $wt is at $(git -C "$wt" rev-parse --short HEAD), not the merge commit #$t's gate judged ($sha); left as it is for the Artisan"
  log="merges/$t.$n.suite.log"
  if [ "$mode" = local ]; then
    gate_shadow "$(jq -nc --arg t "$t" '[$t]')" "$pre" "$sha"
    if [ "$rc" -ne 0 ]; then
      integration_at "$wt" "$pre"
      apply '.tickets[$t].suite = ({command: $c, passed: false, log: $l, mode: "local", scope: $s}
          + (if $sc == "" then {} else {selected_command: $sc} end)) | .merge_gate = null' \
        --arg t "$t" --arg c "$suite" --arg l "$log" --arg s "$scope" --arg sc "$scmd"
      gate_failed "$t" "the suite failed after merging ($log); the merge was undone"
      state_die 7 "wave.sh: #$t not merged: the suite failed after the merge; see $RUN_DIR/$log"
    fi
    record=$(jq -nc --arg c "$suite" --arg l "$log" --arg s "$scope" --arg sc "$scmd" --argjson o "$(local_left_out "$result")" \
      '{command: $c, passed: true, log: $l, mode: "local", scope: $s} + (if $sc == "" then {} else {selected_command: $sc} end) + $o')
  else
    GATE_JSON=$(jq -c '.record' "$result")
    jq -e 'type == "object"' <<<"$GATE_JSON" >/dev/null 2>&1 \
      || GATE_JSON=$no_record
    note_ci_wait "$rc" "$(jq -nc --arg t "$t" '{ticket: $t}')"
    if [ "$rc" -ne 0 ]; then
      integration_at "$wt" "$pre"
      apply '.merge_gate = null'
      url=$(jq -r '.url // "no run"' <<<"$GATE_JSON")
      # The base failed the same tests (#195): park, charge no one.
      # A miss's rework whose gate still finds the base red didn't fix it: charged as red (#844).
      if [ "$rc" -eq 7 ] && [ "$(jq -r '.base_check.verdict // ""' <<<"$GATE_JSON")" = base-red ] && ! is_urgent_sync "$t" \
          && [ "$(get --arg t "$t" '(.base_park.miss.rework // "" | tostring) == $t')" != true ]; then
        base_park "$(jq -nc --arg t "$t" --argjson n "$n" '{ticket: $t, attempt: $n}')" "#$t" "$pre" "$sha"
        state_die 19 "wave.sh: #$t not merged: $(base_red_line); it stays verified and uses no attempt, and nothing merges until the base is fixed (wave.sh unpark-base)"
      fi
      if [ "$rc" -eq 7 ]; then
        apply '.tickets[$t].suite = ({command: $c, passed: false}
            + ($g | {mode, workflow, branch, sha, run_id, url, conclusion, jobs})
            + {tier: ($g.tier // "ci")}
            + (if $g.runner_reruns then {runner_reruns: $g.runner_reruns} else {} end)
            + (if $g.base_check then {base_check: $g.base_check} else {} end))' \
          --arg t "$t" --arg c "$suite" --argjson g "$GATE_JSON"
        why="CI went red after merging ($(jq -r '.conclusion' <<<"$GATE_JSON") on $url); the merge was undone"
        if is_urgent_sync "$t"; then
          gate_failed "$t" "$why"
          state_die 7 "wave.sh: #$t not merged: CI concluded $(jq -r '.conclusion' <<<"$GATE_JSON") for the merge ($url)"
        fi
        ci_red "$t" "$why" "$GATE_JSON"
        state_die 7 "wave.sh: #$t not merged: CI concluded $(jq -r '.conclusion' <<<"$GATE_JSON") for the merge ($url); $(ci_red_next "$t")"
      fi
      why=$(jq -r '.why // "no conclusion from CI"' <<<"$GATE_JSON")
      minutes=$(ci_setting timeout_minutes)
      [ -n "$minutes" ] || minutes=30
      apply '.ci_park = ({ticket: $t, attempt: $n, pre: $pre, sha: $sha, minutes: $m, at: $now}
            + ($g | {workflow, branch, run_id, url, conclusion, why}))
        | .decisions += [{id: ((.decisions | length) + 1), kind: "ci", ticket: $t,
            question: (if $g.kind == "infrastructure"
              then "The merge gate for #\($t) went red on CI infrastructure: no test failed. \($g.failed_steps | map("\(.job): \(.step // "the job") (\(.error // "no error message"))") | join("; "))\(if $g.url then " (\($g.url))" else "" end). Neither the ticket nor the base is at fault, and it uses no attempt; nothing new merges or dispatches. Recommended: fix CI (the step and error above), then clear the park to retry the gate (wave.sh unpark-ci); or set this machine'"'"'s merge_gate to local?"
              else "The merge gate for #\($t) got no verdict from CI: \($g.why)\(if $g.url then " (\($g.url))" else "" end). The ticket is not at fault and nothing new merges or dispatches. Recommended: once CI is back, clear the park to retry the gate (wave.sh unpark-ci); or set this machine'"'"'s merge_gate to local?" end),
            status: "waiting", at: $now}]
        | event({event: "parked", reason: "ci", ticket: $t, detail: $g.why} + (if $g.kind then {kind: $g.kind} else {} end); $now)' \
        --arg t "$t" --argjson n "$n" --arg pre "$pre" --arg sha "$sha" --argjson m "$minutes" --argjson g "$GATE_JSON"
      state_die 19 "wave.sh: #$t not merged: $why; the run is parked on CI (wave.sh unpark-ci retries the gate)"
    fi
    record=$(jq -c --arg c "$suite" --arg s "$(get '.merge_gate.scope // "full"')" '{command: $c, passed: true, scope: $s}
      + {mode, workflow, branch, sha, run_id, url, conclusion, jobs}
      + (if .skipped then {skipped, relied_on, why} else {} end)
      + (if .reused then {reused, relied_on, why} else {} end)
      + (if .runner_reruns then {runner_reruns} else {} end)
      + {tier: (.tier // "ci")}
      + (if .base_check then {base_check, failing_tests} else {} end)' <<<"$GATE_JSON")
  fi
  gate_land "$wt" "$sha" "$t"
  if is_urgent_sync "$t"; then
    apply '.merge_gate = null'
    ship_urgent "$t" "$sha" "$record"
    note_flaky "$record" "$t" "#$t"
    printf '%s\n' "$sha"
    return 0
  fi
  "$SCRIPT_DIR/state.sh" merge "$RUN_DIR" "$t" "$sha"
  record_session_cost "$t" "$n"
  apply '.tickets[$t].suite = $r | .merge_gate = null' --arg t "$t" --argjson r "$record"
  unpark_miss "$t"
  note_skipped_gate "$record" "$(jq -nc --arg t "$t" '{ticket: $t}')"
  note_flaky "$record" "$t" "#$t"
  if [ -n "$worker_wt" ] && [ -d "$worker_wt" ]; then
    restore_rewritten_settings "$worker_wt" "$t"
    git -C "$MAIN" worktree remove "$worker_wt" 2>/dev/null \
      || echo "wave.sh: left $worker_wt in place (it has changes); the merge stands" >&2
  fi
  printf '%s\n' "$sha"
}

# gate_land worktree sha ticket: the gate passed on sha: the integration
# branch fast-forwards to it (#788), else the run stops for the Artisan.
gate_land() {
  integration_advance "$1" "$2" \
    || die "the integration branch $(integration_branch) cannot fast-forward to #$3's green merge commit ($2); left as it is for the Artisan"
}

# ------------------------------------------------------------- merge batch

# A merge batch (#167): tickets ready together are merged in order onto the
# integration branch and their tip is gated once. Green merges them all. Red
# is split: the gate runs on the tip of the first half (a prefix of the
# merge batch, its merge commits already built); a green prefix merges and the
# split goes on in what is left, a red one is halved again, until one
# ticket's merge turns a green tip red. That ticket alone gets the red
# handling (finish_gate's), and the tickets after it are merged afresh
# without it and gated as the merge batch's next round. A conflict while building
# leaves its ticket out, for the existing conflict path (merge it alone). A
# merge batch run counts against no ticket's attempts. Recorded as merge_batch:
#   {id, tickets, attempts, pre, order, commits, red, red_record, rebuild,
#    merged, red_tickets, left_out, gates, at}
# pre is always green (the integration tip before the merge batch, or the last
# green prefix); order are the tickets still to settle, commits their merge
# commits built on pre; red is the shortest prefix of order known red.

# batch_start wait tickets-json: check every ticket as a merge does, build
# the merge batch and run it.
batch_start() {
  local wait="$1" list="$2" t= wt= pre= gt= attempts='{}' id=
  wt=$(integration_worktree)
  if [ "$(get '.merge_gate != null')" = true ]; then
    gt=$(get '.merge_gate.ticket')
    state_die 20 "wave.sh: not merged yet: #$gt's merge gate is in progress; finish it first (wave.sh merge $RUN_DIR $gt)"
  fi
  [ "$(get '.ci_park != null')" = false ] \
    || state_die 19 "wave.sh: not merged: the run is parked on CI ($(get -r '.ci_park.why')); nothing merges until the park is cleared (wave.sh unpark-ci)"
  [ "$(get '.base_park != null')" = false ] \
    || state_die 19 "wave.sh: not merged: merging is parked: $(base_red_line); clear it once the base is fixed (wave.sh unpark-base)"
  [ -n "$(get '.plan.suite_command // ""')" ] || die "the plan has no suite_command; the full suite must run after every merge"
  for t in $(jq -r '.[]' <<<"$list"); do
    [ "$(get --arg t "$t" '.tickets[$t].urgent // false')" != true ] \
      || state_die 6 "wave.sh: #$t is urgent: it ships through its own end gate and PR to main (end-gate.sh urgent-open), never in a merge batch"
    check_returned wave.sh "$t" "not merged"
    [ "$(get --arg t "$t" --argjson n "$ATTEMPT" --arg tip "$TIP" \
          '.tickets[$t].evidence | if . != null and .verdict == "pass" and .attempt == $n and .commit == $tip then "pass" else "" end')" = pass ] \
      || state_die 13 "wave.sh: #$t not merged: no passing verdict for attempt $ATTEMPT at $TIP; run verify.sh start, then verify.sh judge"
    attempts=$(jq -c --arg t "$t" --argjson n "$ATTEMPT" '. + {($t): $n}' <<<"$attempts")
  done
  abandon_pending_resolution "$wt"
  restore_rewritten_settings "$wt" "$(jq -r '.[0]' <<<"$list")"
  [ -z "$(git -C "$wt" status --porcelain)" ] || die "the integration worktree $wt has uncommitted changes"
  # A ticket whose branch carries an undone merge is left out, blocked (#573).
  for t in $(jq -r '.[]' <<<"$list"); do
    refuse_undone "$t" "$wt" "$(get --arg t "$t" '.tickets[$t].branch')" && continue
    echo "wave.sh: #$t not merged: $(get -r --arg t "$t" '.tickets[$t].blocked_reason')" >&2
    list=$(jq -c --arg t "$t" 'map(select(. != $t))' <<<"$list")
    attempts=$(jq -c --arg t "$t" 'del(.[$t])' <<<"$attempts")
  done
  [ "$list" != '[]' ] || state_die 6 "wave.sh: nothing merged: every ticket named carries an undone merge"
  pre=$(git -C "$wt" rev-parse "refs/heads/$(integration_branch)")
  integration_at "$wt" "$pre"
  id=$(( $(get '[.events[] | select(.event == "merge-batch")] | length') + 1 ))
  # Recorded before anything is merged, to be built (rebuild) by batch_run:
  # a crash mid-build leaves a merge batch whose next call builds it again on pre,
  # never merge commits nothing records.
  apply '.merge_batch = {id: $id, tickets: $l, attempts: $a, pre: $pre, order: $l, commits: [],
          red: null, red_record: null, rebuild: true, merged: [], red_tickets: [], left_out: [], gates: 0, at: $now}
    | reduce $l[] as $t (.; .tickets[$t].ci_retry = null)
    | event({event: "merge-batch", batch: $id, tickets: $l}; $now)' \
    --argjson id "$id" --argjson l "$list" --argjson a "$attempts" --arg pre "$pre"
  batch_run "$wait"
}

# batch_build pre tickets-json: reset the integration worktree to pre and
# merge each ticket --no-ff in order; a ticket that conflicts is left out
# (its merge aborted). Sets BUILT to {order, commits, left_out}.
BUILT=
batch_build() {
  local pre="$1" list="$2" wt= ib= t= branch= title= pjson= order='[]' commits='[]' left='[]'
  wt=$(integration_worktree)
  ib=$(integration_branch)
  integration_at "$wt" "$pre"
  for t in $(jq -r '.[]' <<<"$list"); do
    branch=$(get --arg t "$t" '.tickets[$t].branch')
    title=$(get --arg t "$t" '.plan.tickets[$t].title // "untitled"')
    integration_detach "$wt"
    if git -C "$wt" merge --no-ff --no-edit -m "Merge #$t ($title) into $ib" "$branch" >/dev/null 2>&1; then
      order=$(jq -c --arg t "$t" '. + [$t]' <<<"$order")
      commits=$(jq -c --arg c "$(git -C "$wt" rev-parse HEAD)" '. + [$c]' <<<"$commits")
    else
      pjson=$(unmerged_json "$wt")
      integration_abort "$wt" "$(jq -r --arg p "$pre" 'last // $p' <<<"$commits")"
      left=$(jq -c --arg t "$t" --argjson p "$pjson" '. + [{ticket: $t, paths: $p}]' <<<"$left")
    fi
  done
  BUILT=$(jq -nc --argjson o "$order" --argjson c "$commits" --argjson l "$left" '{order: $o, commits: $c, left_out: $l}')
}

# batch_run wait: settle the merge batch, gate by gate, within `wait` seconds:
# exits 0 (all merged), 7 (a ticket red), 19 (parked on CI), 20 (a gate
# still running).
batch_run() {
  local end=$((SECONDS + $1)) red= n= p=
  while :; do
    if [ "$(get '.merge_gate != null')" = true ]; then
      if batch_await "$end"; then
        batch_outcome
      elif [ "$SECONDS" -ge "$end" ]; then
        state_die 20 "wave.sh: merge batch $(get '.merge_batch.id')'s gate ended without an outcome and was undone; run wave.sh merge $RUN_DIR $(get -r '.merge_batch.tickets | join(" ")') again to gate it again"
      fi
      continue
    fi
    if [ "$(get '.merge_batch.rebuild')" = true ]; then
      batch_build "$(get '.merge_batch.pre')" "$(get -c '.merge_batch.order')"
      apply '.merge_batch |= (.order = $b.order | .commits = $b.commits | .left_out += $b.left_out | .rebuild = false)' \
        --argjson b "$BUILT"
      continue
    fi
    n=$(get '.merge_batch.order | length')
    [ "$n" -gt 0 ] || batch_end
    red=$(get '.merge_batch.red // 0')
    if [ "$red" -eq 1 ]; then
      batch_red_ticket
      continue
    fi
    if [ "$red" -eq 0 ]; then p=$n; else p=$((red / 2)); fi
    batch_gate "$p"
  done
}

# batch_gate p: gate the tip of the merge batch's first p tickets (the merge
# commit of order[p-1]), recorded as merge_gate with the tickets it judges.
batch_gate() {
  local p="$1" wt= mode= sha= pre= id= k= key= ci='{}' tickets=
  wt=$(integration_worktree)
  pre=$(get '.merge_batch.pre')
  id=$(get '.merge_batch.id')
  sha=$(get --argjson p "$p" '.merge_batch.commits[$p - 1]')
  tickets=$(get -c --argjson p "$p" '.merge_batch.order[:$p]')
  integration_at "$wt" "$sha"
  mode=$(run_gate_mode) || {
    integration_at "$wt" "$pre"
    die "could not tell this machine's merge gate mode (merge-gate.sh show); merge batch $id not gated"
  }
  k=$(( $(get '.merge_batch.gates') + 1 ))
  if [ "$mode" = ci ]; then
    ci=$(gate_ci_json "b$id-g$k") || {
      integration_at "$wt" "$pre"
      die "merge batch $id not merged: $NO_GATE_WORKFLOW"
    }
  fi
  key="batch-$id.g$k"
  mkdir -p "$RUN_DIR/merges" "$RUN_DIR/results"
  gate_scope "$mode" "$tickets" "$pre" "$sha"
  apply '.merge_batch.gates = $k
    | .merge_gate = ({batch: $id, tickets: $ts, ticket: $ts[0], attempt: .merge_batch.attempts[$ts[0]],
        gate: $k, mode: $mode, pre: $pre, sha: $sha, result: "results/merge-\($key).json",
        scope: $scope, command: (if $cmd == "" then null else $cmd end),
        tests: (if $tests == "" then null else $tests end),
        pid_file: "merges/\($key).gate.pid", log: "merges/\($key).gate.log",
        suite_log: "merges/\($key).suite.log", at: $now} + $ci)
    | event({event: "merge-gate", batch: $id, tickets: $ts, gate: $k, mode: $mode, scope: $scope, sha: $sha} + (if $tests == "" then {} else {tests: $tests} end); $now)' \
    --argjson id "$id" --argjson ts "$tickets" --argjson k "$k" --arg key "$key" --arg mode "$mode" \
    --arg pre "$pre" --arg sha "$sha" --argjson ci "$ci" --arg scope "$GATE_SCOPE" --arg cmd "$GATE_COMMAND" --arg tests "$GATE_TESTS"
  if ! launch_gate; then
    integration_at "$wt" "$pre"
    apply '.merge_gate = null'
    die "merge batch $id not merged: its merge gate did not start; see $RUN_DIR/merges/$key.gate.log"
  fi
}

# batch_await end: 0 once the merge batch's gate has an outcome; 1 when its runner
# died with nothing to wait on (undone: batch_run gates it again); 20 while
# it runs past `end`.
batch_await() {
  local end="$1" wt= result=
  wt=$(integration_worktree)
  if gate_dead && ! revive_gate "$wt"; then
    abandon_gate "$wt"
    return 1
  fi
  result=$(gate_result)
  while [ ! -f "$result" ] && [ "$SECONDS" -lt "$end" ] && gate_alive; do
    sleep 0.5
  done
  [ ! -f "$result" ] || return 0
  state_die 20 "wave.sh: merge batch $(get '.merge_batch.id')'s gate is running on $(get -r '.merge_gate | "\(.tickets | map("#" + .) | join(", ")) (\(if .mode == "ci" then "CI on \(.branch)" else "the suite here" end))"'); wait (wait-any.sh), then run wave.sh merge $RUN_DIR $(get -r '.merge_batch.tickets | join(" ")') again"
}

# batch_outcome: act on the merge batch gate's outcome. Green merges the prefix it
# judged; red marks it the shortest red prefix; no verdict from CI parks the
# run (batch_park). The integration worktree ends at the merge batch's green pre.
batch_outcome() {
  local wt= result= rc= mode= sha= pre= p= suite= record= head= who=
  wt=$(integration_worktree)
  result=$(gate_result)
  mode=$(get '.merge_gate.mode') sha=$(get '.merge_gate.sha') pre=$(get '.merge_gate.pre')
  p=$(get '.merge_gate.tickets | length')
  suite=$(get '.plan.suite_command')
  note_gate_seconds
  rc=$(jq -r '.exit_code // 1' "$result")
  head=$(git -C "$wt" rev-parse HEAD)
  [ "$head" = "$sha" ] || [ "$head" = "$pre" ] \
    || die "the integration worktree $wt is at $(git -C "$wt" rev-parse --short HEAD), not the commit merge batch $(get '.merge_batch.id')'s gate judged ($sha); left as it is for the Artisan"
  if [ "$mode" = local ]; then
    [ "$head" != "$sha" ] || gate_shadow "$(get -c '.merge_gate.tickets')" "$pre" "$sha"
    record=$(jq -nc --arg c "$suite" --arg l "$(get '.merge_gate.suite_log')" --argjson p "$([ "$rc" -eq 0 ] && echo true || echo false)" \
      --argjson o "$(local_left_out "$result")" --arg s "$(get '.merge_gate.scope // "full"')" --arg sc "$(get '.merge_gate.command // ""')" \
      '{command: $c, passed: $p, log: $l, mode: "local", scope: $s} + (if $sc == "" then {} else {selected_command: $sc} end) + $o')
    [ "$rc" -eq 0 ] || rc=7
  else
    GATE_JSON=$(jq -c '.record' "$result")
    jq -e 'type == "object"' <<<"$GATE_JSON" >/dev/null 2>&1 \
      || GATE_JSON=$no_record
    record=$(jq -c --arg c "$suite" --argjson p "$([ "$rc" -eq 0 ] && echo true || echo false)" --arg s "$(get '.merge_gate.scope // "full"')" '{command: $c, passed: $p, scope: $s}
      + {mode, workflow, branch, sha, run_id, url, conclusion, jobs}
      + (if .skipped then {skipped, relied_on, why} else {} end)
      + (if .failing_tests then {failing_tests} else {} end)
      + (if .runner_reruns then {runner_reruns} else {} end)
      + {tier: (.tier // "ci")}
      + (if .base_check then {base_check} else {} end)' <<<"$GATE_JSON")
    note_ci_wait "$rc" "$(get -c '{batch: .merge_batch.id, tickets: .merge_gate.tickets}')"
  fi
  record=$(jq -c --argjson b "$(get '.merge_batch.id')" --argjson ts "$(get -c '.merge_gate.tickets')" \
    '. + {batch: $b, batch_tickets: $ts}' <<<"$record")
  case "$rc" in
    0) who=$(get -c '{batch: .merge_batch.id, tickets: .merge_gate.tickets}')
       batch_merge_prefix "$p" "$record"
       note_skipped_gate "$record" "$who"
       note_flaky "$record" "$(jq -r '.tickets[0]' <<<"$who")" \
         "merge batch $(jq -r .batch <<<"$who") ($(jq -r '.tickets | map("#" + .) | join(", ")' <<<"$who"))" ;;
    7)
      integration_at "$wt" "$pre"
      if [ "$(jq -r '.base_check.verdict // ""' <<<"$record")" = base-red ]; then
        batch_base_park
      fi
      apply '.merge_batch |= (.red = $p | .red_record = $r) | .merge_gate = null' --argjson p "$p" --argjson r "$record" ;;
    *)
      integration_at "$wt" "$pre"
      batch_park ;;
  esac
}

# batch_merge_prefix p record: the merge batch's first p tickets passed their gate:
# record each merged at its own merge commit, with the gate's record as its
# suite, and move the merge batch's green pre up to the last of them.
batch_merge_prefix() {
  local p="$1" record="$2" wt= i=0 t= c= worker_wt=
  wt=$(integration_worktree)
  # Green: the integration branch fast-forwards to the prefix's tip (#788).
  integration_advance "$wt" "$(get --argjson p "$p" '.merge_batch.commits[$p - 1]')" \
    || die "the integration branch $(integration_branch) cannot fast-forward to merge batch $(get '.merge_batch.id')'s green commit; left as it is for the Artisan"
  while [ "$i" -lt "$p" ]; do
    t=$(get --argjson i "$i" '.merge_batch.order[$i]')
    c=$(get --argjson i "$i" '.merge_batch.commits[$i]')
    i=$((i + 1))
    # Merged already by a call cut off before it moved the merge batch on: the
    # rest (cost, suite record, worktree) is done again, harmlessly.
    # (One the reconciler recorded at a commit of an earlier build, before a
    # red ticket was undone, is recorded again at this one: #443.)
    [ "$(get -r --arg t "$t" '.tickets[$t] | "\(.status) \(.merge_commit)"')" = "merged $c" ] || "$SCRIPT_DIR/state.sh" merge "$RUN_DIR" "$t" "$c"
    record_session_cost "$t" "$(get --arg t "$t" '.merge_batch.attempts[$t]')"
    apply '.tickets[$t].suite = $r' --arg t "$t" --argjson r "$record"
    worker_wt=$(get -r --arg t "$t" '.tickets[$t].worktree // ""')
    if [ -n "$worker_wt" ] && [ -d "$worker_wt" ]; then
      restore_rewritten_settings "$worker_wt" "$t"
      git -C "$MAIN" worktree remove "$worker_wt" 2>/dev/null \
        || echo "wave.sh: left $worker_wt in place (it has changes); the merge stands" >&2
    fi
  done
  apply '.merge_batch |= (.merged += [range(0; $p) as $i | {ticket: .order[$i], commit: .commits[$i]}]
      | .pre = .commits[$p - 1] | .order = .order[$p:] | .commits = .commits[$p:]
      | .red = (if .red == null then null else .red - $p end))
    | .merge_gate = null' --argjson p "$p"
}

# batch_red_ticket: the merge batch's first ticket turned its green pre red. It
# alone gets the red handling, as finish_gate gives a single merge (its suite
# record, then blocked with a decision); the tickets after it are merged
# afresh on pre without it (batch_run, rebuild).
batch_red_ticket() {
  local t= record= url=
  t=$(get '.merge_batch.order[0]')
  record=$(get -c '.merge_batch.red_record')
  # Handled first: a call cut off after it only moves the merge batch on (the un-record below is idempotent).
  # A ticket the reconciler recorded merged while the gate ran is returned
  # again first (#443): red overrides that merge.
  unrecord_merge "$t"
  if [ "$(get --arg t "$t" '.tickets[$t].status')" = returned ]; then
    apply '.tickets[$t].suite = ($r | del(.failing_tests))' --arg t "$t" --argjson r "$record"
    if [ "$(jq -r .mode <<<"$record")" = local ]; then
      gate_failed "$t" "the suite failed after merging ($(jq -r .log <<<"$record"), merge batch $(get '.merge_batch.id')); the merge was undone"
    else
      url=$(jq -r '.url // "no run"' <<<"$record")
      ci_red "$t" "CI went red after merging ($(jq -r .conclusion <<<"$record") on $url, merge batch $(get '.merge_batch.id')); the merge was undone" "$record"
    fi
  fi
  apply '.merge_batch |= (.red_tickets += [.order[0]] | .order = .order[1:] | .commits = []
      | .rebuild = (.order | length > 0) | .red = null | .red_record = null)'
}

# batch_park: CI gave the merge batch's gate no verdict. The tickets not yet merged
# stay returned, the merge batch ends, and the run parks on CI as for one merge;
# unpark-ci clears it and they are merged afresh.
batch_park() {
  local minutes=
  GATE_JSON=$(jq -c '.record' "$(gate_result)")
  jq -e 'type == "object"' <<<"$GATE_JSON" >/dev/null 2>&1 \
    || GATE_JSON=$(get -c '.merge_gate | {mode: "ci", workflow, branch, sha, run_id: null, url: null, conclusion: null, jobs: [], why: "merge-gate.sh gave no record"}')
  minutes=$(ci_setting timeout_minutes)
  [ -n "$minutes" ] || minutes=30
  apply '.merge_gate as $mg | .merge_batch as $b
    | .ci_park = ({ticket: $b.order[0], tickets: $b.order, batch: $b.id, attempt: $b.attempts[$b.order[0]],
          pre: $mg.pre, sha: $mg.sha, minutes: $m, at: $now} + ($g | {workflow, branch, run_id, url, conclusion, why}))
    | .decisions += [{id: ((.decisions | length) + 1), kind: "ci", ticket: $b.order[0],
        question: (if $g.kind == "infrastructure"
          then "The merge gate for merge batch \($b.id) (\($b.order | map("#" + .) | join(", "))) went red on CI infrastructure: no test failed. \($g.failed_steps | map("\(.job): \(.step // "the job") (\(.error // "no error message"))") | join("; "))\(if $g.url then " (\($g.url))" else "" end). Neither the tickets nor the base are at fault; nothing new merges or dispatches. Recommended: fix CI (the step and error above), then clear the park and merge them again (wave.sh unpark-ci); or set this machine'"'"'s merge_gate to local?"
          else "The merge gate for merge batch \($b.id) (\($b.order | map("#" + .) | join(", "))) got no verdict from CI: \($g.why)\(if $g.url then " (\($g.url))" else "" end). The tickets are not at fault and nothing new merges or dispatches. Recommended: once CI is back, clear the park and merge them again (wave.sh unpark-ci); or set this machine'"'"'s merge_gate to local?" end),
        status: "waiting", at: $now}]
    | event({event: "parked", reason: "ci", ticket: $b.order[0], tickets: $b.order, batch: $b.id, detail: $g.why} + (if $g.kind then {kind: $g.kind} else {} end); $now)
    | .merge_gate = null' --argjson m "$minutes" --argjson g "$GATE_JSON"
  batch_report
  batch_close
  state_die 19 "wave.sh: merge batch not merged: $(jq -r '.why // "no conclusion from CI"' <<<"$GATE_JSON"); the run is parked on CI (wave.sh unpark-ci, then merge them again)"
}

# batch_base_park: the merge batch's gate failed tests its base fails too
# (#195). The tickets not yet merged stay returned and verified, the batch
# ends, and merging parks on the red base; after unpark-base they are merged
# afresh.
batch_base_park() {
  local who= label=
  who=$(get -c '.merge_batch as $b | {ticket: $b.order[0], tickets: $b.order, batch: $b.id, attempt: $b.attempts[$b.order[0]]}')
  label="merge batch $(jq -r .batch <<<"$who") ($(jq -r '.tickets | map("#" + .) | join(", ")' <<<"$who"))"
  base_park "$who" "$label" "$(get '.merge_gate.pre')" "$(get '.merge_gate.sha')"
  apply '.merge_gate = null'
  batch_report
  batch_close
  state_die 19 "wave.sh: merge batch not merged: $(base_red_line); its tickets stay verified and use no attempt, and nothing merges until the base is fixed (wave.sh unpark-base, then merge them again)"
}

# batch_end: every ticket settled. One line per ticket, the merge batch cleared.
# 0 all merged (or left out for their own merge); 7 a ticket went red.
batch_end() {
  local red=
  red=$(get '.merge_batch.red_tickets | length')
  batch_report
  batch_close
  [ "$red" -eq 0 ] || state_die 7 "wave.sh: not merged: $(get -r '. as $s | [.events[] | select(.event == "merge-batch-ended")] | last | .red
      | map("#\(.) (\(if $s.tickets[.].status == "queued" then "a failed attempt: queued for attempt \($s.tickets[.].attempts + 1)" else "blocked, with a decision queued" end))")
      | join(", ")') went red in its merge batch"
  exit 0
}

# batch_report: what became of each ticket, in the merge batch's order:
#   #<t> merged <commit> | #<t> red | #<t> left out: conflict in <paths>; merge it alone
# then each ticket named beside the merge batch (BATCH_EXTRA): #<t> not merged: ...
BATCH_EXTRA='[]'
batch_report() {
  get -r --arg rd "$RUN_DIR" '.merge_batch as $b | $b.tickets[] as $t
    | if ([$b.merged[] | select(.ticket == $t)] | length) > 0 then "#\($t) merged \([$b.merged[] | select(.ticket == $t)][0].commit)"
      elif ($b.red_tickets | index($t)) then "#\($t) red"
      elif ([$b.left_out[] | select(.ticket == $t)] | length) > 0
        then "#\($t) left out: conflict in \([$b.left_out[] | select(.ticket == $t)][0].paths | join(" ")); merge it alone (wave.sh merge \($rd) \($t))"
      else "#\($t) not merged" end,
    ($x[] | "#\(.) not merged: not in merge batch \($b.id); merge it next")' --argjson x "$BATCH_EXTRA"
}

# batch_close: log the merge batch's end and clear it.
batch_close() {
  apply '.merge_batch as $b
    | event({event: "merge-batch-ended", batch: $b.id, tickets: $b.tickets, merged: [$b.merged[].ticket],
             red: $b.red_tickets, left_out: [$b.left_out[].ticket], not_merged: $b.order, gates: $b.gates}; $now)
    | reduce $b.left_out[].ticket as $t (.; .tickets[$t].left_out = {batch: $b.id, attempt: $b.attempts[$t]})
    | .merge_batch = null'
}

# ------------------------------------------------------------ CI merge gate

NO_GATE_WORKFLOW="this project's merge gate runs on CI (merge-gate.sh show), but the project records no gate workflow (ci_gate.workflow in .artisan-agent/config.yml, which project setup records); record it, or set merge_gate to local (in .artisan-agent/config.yml for this project, or machine-setup.sh merge-gate local for the machine)"

# ------------------------------------------------- the base check (#195)

# test_names failing-tests-json: "where name, ..." for the first three, and
# how many more.
test_names() {
  jq -r '(.tests // []) as $ts | (.total // ($ts | length)) as $n
    | [$ts[:3][] | [.where, .name] | map(select(. != null)) | join(" ")] | join(", ")
      + (if $n > 3 then ", and \($n - 3) more" else "" end)' <<<"$1"
}

# base_park who-json label pre sha: a red gate whose tests the base fails too
# (GATE_JSON's base_check verdict base-red). Nobody is charged: the tickets
# stay returned and verified, merging pauses (dispatch carries on) and one
# base-red decision waits for the Artisan, who fixes the base and clears it
# with unpark-base.
base_park() {
  local who="$1" label="$2" pre="$3" sha="$4" names= steps= flaky=
  base_miss "$pre"
  names=$(test_names "$(jq -c '.base_check.base.failing_tests // {}' <<<"$GATE_JSON")")
  [ -n "$names" ] || names=$(test_names "$(jq -c '.failing_tests // {}' <<<"$GATE_JSON")")
  # The failed job and step, and a network or runner error as flaky (#458).
  steps=$(jq -r '(.base_check.base.failed_steps // []) | map("\(.job): \(.step // "the job")" + (if .error then " (\(.error | gsub("[\\r\\n]+"; " ") | .[0:160]))" else "" end)) | join("; ")' <<<"$GATE_JSON")
  flaky=$(jq -r '.base_check.base.flaky // false' <<<"$GATE_JSON")
  if [ -z "$names" ]; then
    names="no test named in its log"
    [ -z "$steps" ] || names="$names; failed step: $steps"
  elif [ -n "$steps" ]; then names="$names; failed step: $steps"; fi
  [ "$flaky" != true ] || names="$names; looks flaky: a network or runner error, so rerunning may pass"
  apply '($g.base_check.base) as $b
    | ([(.misses // [])[] | select(.tip == $pre and .rework != null)] | last) as $m
    | .base_park = ($who + {pre: $pre, sha: $sha, at: $now, label: $l, tests: $names,
          failed_steps: ($b.failed_steps // []), flaky: ($b.flaky // false),
          workflow: $g.workflow, run_id: $b.run_id, url: $b.url, conclusion: $b.conclusion,
          base_sha: $b.sha, merge_run: {run_id: $g.run_id, url: $g.url, conclusion: $g.conclusion}}
          + (if $m then {miss: {ticket: $m.ticket, with: ($m.with // null), rework: $m.rework}} else {} end))
    # A miss with its rework filed needs no decision: the rework clears the park (#844).
    | if $m then . else .decisions += [{id: ((.decisions | length) + 1), kind: "base-red", ticket: $who.ticket,
        question: "Merging \($l) is parked: the base is red: \($names), run \($b.run_id)\(if $b.url then " (\($b.url))" else "" end). The merge gate (run \($g.run_id)) failed the same tests on the merge, and the integration tip before it (\($b.sha[0:12])) fails them too, so \($l) is not at fault: it stays verified and uses no attempt. Nothing merges until the base is fixed; other work carries on. Recommended: fix the base, then clear the park (wave.sh unpark-base) and merge again?",
        status: "waiting", at: $now}] end
    | event({event: "parked", reason: "base", detail: "the base is red: \($names), run \($b.run_id)"} + $who
        + (if $m then {miss: $m.ticket, rework: $m.rework} else {} end); $now)' \
    --argjson who "$who" --arg l "$label" --arg pre "$pre" --arg sha "$sha" --arg names "$names" --argjson g "$GATE_JSON"
}

# base_red_line: the park, for a message.
base_red_line() {
  get -r '.base_park | "\(.label // "#\(.ticket)")'"'"'s merge gate failed tests the base fails too: the base is red: \(.tests), run \(.run_id)\(if .url then " (\(.url))" else "" end)"
    + (if .miss then "; a miss: #\(.miss.ticket)'"'"'s merge\(if .miss.with then " together with #\(.miss.with)'"'"'s" else "" end) turned it red, and the park clears once its rework #\(.miss.rework) merges" else "" end)'
}

# base_miss pre: the base check found pre red in full (#844, ADR 0008). After
# merges gated on their selection since the last full green run, that is a
# miss: find_miss splits them to the ticket, records it (caught_at merge) and
# files its high-risk rework, whose merge clears the park (unpark_miss).
base_miss() {
  local url= tests=
  url=$(jq -r '.base_check.base.url // .base_check.base.run_id // "the base check" | tostring' <<<"$GATE_JSON")
  tests=$(jq -c '[(.base_check.base.failing_tests.tests // [])[] | [.where, .name] | map(select(. != null)) | join(" ")
    | select(. != "")][:20]' <<<"$GATE_JSON")
  find_miss "$1" merge "$url" "$tests"
}

# unpark_miss ticket: ticket is the rework of the miss a red base is parked
# on, and it merged: the park clears, and the tickets it held merge afresh.
unpark_miss() {
  [ "$(get --arg t "$1" '(.base_park.miss.rework // "" | tostring) == $t')" = true ] || return 0
  apply '.base_park as $p
    | .decisions |= map(if .kind == "base-red" and .status == "waiting"
                        then .status = "decided" | .choice = "base fixed" | .by = "rework #\($t)" | .decided_at = $now else . end)
    | event({event: "unparked", reason: "base", ticket: $p.ticket, how: "merge", by: "rework #\($t)"}
            + (if $p.batch then {tickets: $p.tickets, batch: $p.batch} else {} end); $now)
    | .base_park = null' --arg t "$1"
  echo "wave.sh: the base is fixed by rework #$1: merging carries on" >&2
}

# quarantine_template worktree file: 0 when the quarantine file is in
# templates/ci/quarantine-check.sh's "<test> <ticket> expires <YYYY-MM-DD>
# <why>" format (#806): a line of it, entry or comment, names an expiry, as
# the list ci.sh build seeds does, or it has no entry yet and ci.sh build's
# copy of the check is in the worktree. Else it is in tests/run.sh's format.
quarantine_template() {
  grep -qE 'expires[[:space:]]+(<YYYY-MM-DD>|[0-9]{4}-[0-9]{2}-[0-9]{2})' "$2" 2>/dev/null && return 0
  [ -f "$1/.artisan-agent/ci/quarantine-check.sh" ] && ! grep -qvE '^[[:space:]]*(#|$)' "$2" 2>/dev/null
}

# How long a quarantine line in the template's format lives (#806).
QUARANTINE_DAYS=30

# quarantine_flaky record from label (#791): with ci_gate.quarantine_file set
# (a path in the repo, in tests/run.sh's "<file>: <test> #<issue> <why>"
# format, or in quarantine-check.sh's, which adds "expires <date>"
# QUARANTINE_DAYS on and takes any name, spaces too, #806), each test a flaky
# gate named in the file's form goes into it on
# the integration branch, as one commit, naming the run, the ticket and the
# CI run. Each gets one needs-triage fix ticket: an open one (named by the
# file's line for the test, else titled "Flaky test: <test>") gets a comment
# instead. Each is recorded in the state file's quarantined list, for the end
# gate packet. Sets FLAKY_LEFT to the record's failing_tests holding only the
# tests it could not quarantine (another test format, or no fix ticket), for
# note_flaky's finding. 1 when it quarantined nothing (no file set, no test
# named in its form, or the integration worktree off its branch).
FLAKY_LEFT=
quarantine_flaky() {
  local r="$1" from="$2" label="$3" qf= wt= ib= repo= url= run= t= name= n= body= open= new= left='[]' added=0 expires=
  local named='^[^:]+: [^ ]+$'
  FLAKY_LEFT=
  qf=$(ci_setting quarantine_file)
  [ -n "$qf" ] || return 1
  wt=$(integration_worktree); ib=$(integration_branch)
  if [ "$(git -C "$wt" symbolic-ref -q HEAD)" != "refs/heads/$ib" ]; then
    echo "wave.sh: the integration worktree is off $ib, so the flaky tests are not quarantined" >&2
    return 1
  fi
  repo=$(run_repo); url=$(jq -r '.url // ""' <<<"$r"); run=$(jq -r '.run_id // ""' <<<"$r")
  open=$(gh issue list -R "$repo" --state open --limit 10000 --json number,title 2>/dev/null) || open='[]'
  mkdir -p "$(dirname "$wt/$qf")"; touch "$wt/$qf"
  if quarantine_template "$wt" "$wt/$qf"; then
    named='^[^[:space:]](.*[^[:space:]])?$'
    expires=$(jq -rn --argjson d "$QUARANTINE_DAYS" 'now + $d * 86400 | strftime("%Y-%m-%d")')
  fi
  while IFS= read -r t; do
    name=$(jq -r '[.where, .name] | map(select(. != null)) | join(" ")' <<<"$t")
    if ! [[ $name =~ $named ]]; then left=$(jq -c --argjson t "$t" '. + [$t]' <<<"$left"); continue; fi
    n=$(awk -v p="$name #" 'index($0, p) == 1 { s = substr($0, length(p) + 1); sub(/ .*/, "", s); print s; exit }' "$wt/$qf") # portable: a single-line name
    [ -z "$n" ] || jq -e --argjson n "$n" 'any(.[]; .number == $n)' <<<"$open" >/dev/null || n=
    [ -n "$n" ] || n=$(jq -r --arg t "Flaky test: $name" 'first(.[] | select(.title == $t) | .number) // empty' <<<"$open")
    body="\`$name\` failed the merge gate for $label on CI run $run ($url) and passed when it was rerun, in run $RUN_ID. It is quarantined in \`$qf\`: it still runs and reports, but can't fail a gate. Make it reliable, then close this ticket and take its quarantine line out."
    if [ -n "$n" ]; then
      gh issue comment "$n" -R "$repo" --body-file - <<<"$body" >/dev/null \
        || echo "wave.sh: could not comment on #$n for flaky $name" >&2
    elif new=$("$SCRIPT_DIR/tracker.sh" new-issue --kind finding --from "$from" --run-dir "$RUN_DIR" \
        -- -R "$repo" --title "Flaky test: $name" --label needs-triage --body-file - <<<"$body"); then
      n=${new##*/}
    else
      echo "wave.sh: could not file a fix ticket for flaky $name" >&2
      left=$(jq -c --argjson t "$t" '. + [$t]' <<<"$left"); continue
    fi
    grep -qF "$name #$n " "$wt/$qf" \
      || printf '%s #%s %sflaky in run %s, ticket %s, CI %s\n' "$name" "$n" "${expires:+expires $expires }" "$RUN_ID" "$label" "$url" >>"$wt/$qf"
    apply '.quarantined = ((.quarantined // []) + [{test: $t, issue: ($n | tonumber), ticket: $k, label: $l, run_id: $run, url: $u, at: $now}])' \
      --arg t "$name" --arg n "$n" --arg k "$from" --arg l "$label" --arg run "$run" --arg u "$url"
    added=1
  done < <(jq -c '(.failing_tests.tests // [])[] | select(.name != null)' <<<"$r")
  FLAKY_LEFT=$(jq -c '{tests: ., total: length, truncated: false}' <<<"$left")
  if [ "$added" = 1 ] && [ -n "$(git -C "$wt" status --porcelain -- "$qf")" ]; then
    git -C "$wt" add -- "$qf"
    git -C "$wt" commit -q -m "Quarantine the tests that flaked on $label's merge gate (run $RUN_ID)" -- "$qf" \
      || echo "wave.sh: could not commit $qf on $ib" >&2
  fi
  [ "$added" = 1 ]
}

# note_flaky record from label: a gate that went red and passed on its
# rerun merged as flaky (#195): a finding for triage names the tests and runs.
note_flaky() {
  local r="$1" from="$2" label="$3" names= title= why=
  [ "$(jq -r '.base_check.verdict // ""' <<<"$r")" = flaky ] || return 0
  if quarantine_flaky "$r" "$from" "$label"; then
    # The finding names only the tests it could not quarantine.
    [ "$(jq '.total' <<<"$FLAKY_LEFT")" -gt 0 ] || return 0
    r=$(jq -c --argjson f "$FLAKY_LEFT" '.failing_tests = $f' <<<"$r")
  fi
  names=$(test_names "$(jq -c '.failing_tests // {}' <<<"$r")")
  if [ -n "$names" ]; then title="Flaky test: $names"
  else title="Flaky merge gate: $(jq -r '"\(.workflow) run \(.run_id)"' <<<"$r")"; fi
  why=$(jq -r --arg l "$label" --arg n "${names:-no test named in its log}" '
    "The merge gate for \($l) went red on run \(.run_id) (\(.url)) and passed \(if .base_check.rerun.run_id then "on a new full run (\(.base_check.rerun.run_id))" else "when its failed jobs were rerun (attempt \(.base_check.rerun.attempt))" end), so it merged and was charged nothing. Failing on the first try: \($n). The base ran as run \(.base_check.base.run_id // "none") (\(.base_check.base.url // "no url")): \(.base_check.base.conclusion // "no verdict"). A test that fails and passes on the same commit is flaky; make it reliable or retry it in the job."' <<<"$r")
  "$SCRIPT_DIR/findings.sh" add "$RUN_DIR" "$from" "$title" "$why" >/dev/null 2>&1 \
    || echo "wave.sh: could not log the flaky-test finding ($title); file it by hand" >&2
}

# note_gate_seconds: the merge gate ended, so each ticket it judged gets its
# seconds (#549), summed over the attempt's gates. A merge batch's shared gate
# counts in full for each. Once per gate, however often it is settled.
note_gate_seconds() {
  local fin=
  fin=$(jq -r '.finished_at // ""' "$(gate_result)" 2>/dev/null) || fin=
  apply "$STATE_JQ_DEFS"'
    if .merge_gate == null or .merge_gate.timed then . else
      (($fin | iso_epoch) // $now) as $end
      | ($end - (.merge_gate.at // $end)) as $s
      | reduce (.merge_gate | .tickets // [.ticket])[] as $t (.;
          .tickets[$t].attempts as $n
          | stage_seconds($t; $n; "merge_gate"; (.tickets[$t].stage_seconds[$n | tostring].merge_gate // 0) + $s))
      | .merge_gate.timed = true
    end' --arg fin "$fin"
}

# note_ci_wait exit-code who-json: how long the merge gate waited on CI,
# from its start to its outcome (the base check included), as a ci-wait
# event; the wave report and the run digest add them up per merge.
note_ci_wait() {
  local fin=
  fin=$(jq -r '.finished_at // ""' "$(gate_result)" 2>/dev/null) || fin=
  apply '.merge_gate as $g
    | ((if $fin == "" then $now else ($fin | fromdateiso8601) end) - ($g.at // $now)) as $s
    | event({event: "ci-wait", gate: $g.gate, sha: $g.sha, tier: ($r.tier // "ci"),
             minutes: (if $s < 0 then 0 else ($s / 6 | round) / 10 end),
             outcome: (if $rc == 0 then "success" elif $rc == 7 then "red" elif ($r.kind // "") == "infrastructure" then "infrastructure" else "no-verdict" end)} + $who; $now)
    # Each wait for the API limit to reset (#460), shown by wave.sh status.
    | reduce (($r.rate_limited // [])[]) as $x (.;
        event({event: "rate-limited", gate: $g.gate, remaining: $x.remaining, threshold: $x.threshold,
               wait_seconds: $x.wait_seconds, reset: $x.reset} + $who; $x.at))' \
    --arg fin "$fin" --argjson rc "$1" --argjson who "$2" --argjson r "$(jq -c 'if type == "object" then . else {} end' <<<"${GATE_JSON:-null}")"
}

# skip_paths: the release allowlist (merge_gate_skip_paths), one pattern per
# line: the plan's snapshot of the config, else the project's.
skip_paths() {
  local v=
  v=$(get -c '.plan.config.merge_gate_skip_paths // empty')
  [ -n "$v" ] || v=$( (cd "$MAIN" && "$SCRIPT_DIR/config.sh" get merge_gate_skip_paths) 2>/dev/null) || v='[]'
  jq -r '.[]?' <<<"$v"
}

# note_skipped_gate record who-json: a gate that CI never ran, because only
# release paths changed over a green commit, leaves an event naming the green
# run it relied on (#168); one that reused a worker's green run on its branch
# (#194) leaves merge-gate-reused. Any other record leaves nothing.
note_skipped_gate() {
  if [ "$(jq -r '.reused // null' <<<"$1")" != null ]; then
    # A worker's green run on its branch tested this merge's tree (#194).
    apply 'event({event: "merge-gate-reused", sha: $g.sha, run_id: $g.relied_on.run_id, url: $g.relied_on.url,
        relied_on_sha: $g.relied_on.sha, why: $g.why} + $who; $now)' --argjson g "$1" --argjson who "$2"
    return 0
  fi
  [ "$(jq -r '.skipped // false' <<<"$1")" = true ] || return 0
  apply 'event({event: "merge-gate-skipped", sha: $g.sha, run_id: $g.relied_on.run_id, url: $g.relied_on.url,
      relied_on_sha: $g.relied_on.sha, why: $g.why} + $who; $now)' --argjson g "$1" --argjson who "$2"
}

# gate_ci_json label: the CI part of a merge gate's record, on a unique
# ci/<run>-<label>-<ts> branch: {workflow, branch, minutes, deadline}. 1 when
# the project records no gate workflow. Sweeps the leftovers of a gate that
# died first (its record is cleared at the next merge).
gate_ci_json() {
  local wf= minutes= branch= deadline=
  wf=$(ci_setting workflow)
  [ -n "$wf" ] || return 1
  minutes=$(ci_setting timeout_minutes)
  [ -n "$minutes" ] || minutes=30
  branch="ci/$RUN_ID-$1-$(state_now)"
  deadline=$(( $(date +%s) + minutes * 60 ))
  "$SCRIPT_DIR/merge-gate.sh" sweep --prefix "ci/$RUN_ID-" --dir "$(integration_worktree)" >/dev/null 2>&1 || true
  jq -nc --arg wf "$wf" --arg b "$branch" --argjson m "$minutes" --argjson d "$deadline" \
    '{workflow: $wf, branch: $b, minutes: $m, deadline: $d}'
}

# abandon_gate worktree: a gate whose runner died with no outcome and nothing
# to wait on (a local suite cut off, or a CI gate cut off before its run was
# dispatched): stop anything left in its runner's group, undo its merge
# commit and keep it for the ticket's next merge to gate again (ci_retry;
# a merge batch's gate is gated again by the merge batch).
# A CI gate's branch goes at the next gate's sweep.
abandon_gate() {
  local wt="$1" pid= sha=
  pid=$(gate_pid)
  # What its runner left in its group: a pid can't be reused while its group
  # lives, so a live pid that isn't the runner is someone else's (skip it).
  if state_is_uint "$pid" && ! state_pid_alive "$pid"; then kill -KILL "-$pid" 2>/dev/null || true; fi
  note_gate_seconds
  sha=$(get '.merge_gate.sha')
  if [ "$(git -C "$wt" rev-parse HEAD)" = "$sha" ]; then integration_at "$wt" "$(get '.merge_gate.pre')"; fi
  # A merge batch's gate is gated again by the merge batch itself (batch_run), on its
  # own recorded commits: no ticket keeps a retry.
  apply '.merge_gate as $g
    | if $g.batch then . else .tickets[$g.ticket].ci_retry = {pre: $g.pre, sha: $g.sha, at: $now} end
    | event({event: (if $g.mode == "ci" then "ci-gate-abandoned" else "merge-gate-abandoned" end),
             ticket: $g.ticket, branch: ($g.branch // null)}
            + (if $g.batch then {batch: $g.batch, tickets: $g.tickets} else {} end); $now)
    | .merge_gate = null'
}

# restore_rewritten_settings worktree ticket: Claude Code's plugin commands
# rewrite the project's settings files with their keys reordered (#984). One
# whose JSON equals HEAD's, in the index and on disk, is restored from HEAD and
# logged, so it never counts as uncommitted work. Any other change stays.
# During a merge the disk file is compared with, and restored from, the index,
# which keeps what the merge staged (#1000).
restore_rewritten_settings() {
  local wt="$1" t="$2" f= from=HEAD base=HEAD: source=HEAD
  if git -C "$wt" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
    from= base=: source="the index"
  fi
  for f in .claude/settings.json .claude/settings.local.json; do
    [ -f "$wt/$f" ] && [ ! -L "$wt/$f" ] || continue
    [ -n "$(git -C "$wt" status --porcelain -- "$f" 2>/dev/null)" ] || continue
    jq -ne --slurpfile base <(git -C "$wt" show "$base$f" 2>/dev/null) \
      --slurpfile index <(git -C "$wt" show ":$f" 2>/dev/null) --slurpfile disk "$wt/$f" \
      '($base | length) == 1 and $index == $base and $disk == $base' >/dev/null 2>&1 || continue
    git -C "$wt" checkout -q ${from:+"$from"} -- "$f" || continue
    apply 'event({event: "settings-restored", ticket: $t, file: $f, worktree: $w}; $now)' \
      --arg t "$t" --arg f "$f" --arg w "$wt"
    echo "wave.sh: restored $f in $wt from $source: only its JSON's layout had changed" >&2
  done
}

# A conflict left in progress whose resolution never came back (the
# orchestrator ended mid-try): abort it, and block its ticket, whose one try
# is used. Runs before any other merge.
abandon_pending_resolution() { # integration worktree
  local wt="$1" t=
  t=$(get '[.tickets | to_entries[] | select(.value.resolve.outcome? == "pending") | .key] | first // ""')
  [ -n "$t" ] || return 0
  integration_abort "$wt" "$(get --arg t "$t" '.tickets[$t].resolve.pre')"
  apply '.tickets[$t].resolve.outcome = "abandoned"' --arg t "$t"
  if is_urgent_sync "$t"; then
    queue_sync_decision "$t" "main's conflict in $(join_paths "$(get --arg t "$t" '.tickets[$t].resolve.paths')") was never resolved (the merge was aborted); its one /artisan-agent:resolve-conflicts try is used"
    return 0
  fi
  block "$t" "its conflict resolution never finished (the merge was aborted); its one /artisan-agent:resolve-conflicts try is used"
}

# --------------------------------------------------------------- resolved

cmd_resolved() {
  open_run "${1:-}"
  merge_hold_take "$MERGE_HOLD_WAIT" || state_die 3 "wave.sh: a relaunch holds the merge (merge.hold); run resolved again once the orchestrator is relaunched"
  local t="${2:-}" gave_up= wait=$DEFAULT_GATE_WAIT_SECONDS
  [ -n "$t" ] || usage
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --gave-up) [ $# -ge 2 ] || usage; gave_up=$2; shift 2 ;;
      --wait) [ $# -ge 2 ] || usage; wait=$(gate_wait_arg "$2"); shift 2 ;;
      *) usage ;;
    esac
  done
  local wt= ib= n= pre= branch= paths= pjson= left= markers= title= why= p=
  [ "$(get --arg t "$t" '.tickets[$t].resolve.outcome? // ""')" = pending ] \
    || die "#$t has no conflict waiting on its resolution"
  wt=$(integration_worktree)
  ib=$(integration_branch)
  n=$(get --arg t "$t" '.tickets[$t].resolve.attempt')
  pre=$(get --arg t "$t" '.tickets[$t].resolve.pre')
  branch=$(get --arg t "$t" '.tickets[$t].branch')
  local sync= expect=
  sync=$(get -r --arg t "$t" '.tickets[$t].resolve.sync.ref // ""')
  expect=$(get -r --arg t "$t" '.tickets[$t].resolve.sync.head // ""')
  pjson=$(get --arg t "$t" '.tickets[$t].resolve.paths')
  paths=$(join_paths "$pjson")
  why=$gave_up
  if [ -z "$why" ]; then
    if ! git -C "$wt" rev-parse -q --verify MERGE_HEAD >/dev/null; then
      why="the merge is no longer in progress"
    elif [ -n "$sync" ] && [ "$(git -C "$wt" rev-parse MERGE_HEAD)" != "$expect" ]; then
      why="the merge in progress is not $sync"
    elif [ -z "$sync" ] && [ "$(git -C "$wt" rev-parse MERGE_HEAD)" != "$(git -C "$MAIN" rev-parse "refs/heads/$branch")" ]; then
      why="the merge in progress is not $branch"
    else
      left=$(join_paths "$(unmerged_json "$wt")")
      markers=
      # Each recorded path, quoted: no word splitting, no glob expansion.
      while IFS= read -r -d '' p; do
        if grep -q -E '^(<<<<<<<|>>>>>>>)( |$)' -- "$wt/$p" 2>/dev/null; then markers="$markers$p "; fi
      done < <(jq -j '.[] + "\u0000"' <<<"$pjson")
      restore_rewritten_settings "$wt" "$t"
      if [ -n "$left" ]; then why="still conflicted: $left"
      elif [ -n "$markers" ]; then why="conflict markers left in ${markers% }"
      elif ! git -C "$wt" diff --quiet; then why="changes left unstaged: $(git -C "$wt" diff --name-only | tr '\n' ' ')"
      elif [ -n "$(git -C "$wt" ls-files --others --exclude-standard)" ]; then
        why="files left behind: $(git -C "$wt" ls-files --others --exclude-standard --directory | tr '\n' ' ')"
      fi
    fi
  fi
  if [ -n "$why" ]; then
    integration_abort "$wt" "$pre"
    # The integration worktree holds nothing but the integration branch.
    git -C "$wt" clean -q -fd >/dev/null 2>&1 || true
    apply '.tickets[$t].resolve |= (.outcome = "unresolved" | .why = $w)
      | event({event: "resolve", ticket: $t, outcome: "unresolved", why: $w}; $now)' --arg t "$t" --arg w "$why"
    if [ -n "$sync" ]; then
      queue_sync_decision "$t" "main's conflict in $paths that /artisan-agent:resolve-conflicts could not resolve: $why"
      state_die 6 "wave.sh: main not merged into $ib after urgent #$t: $why; merge aborted, a decision is queued"
    fi
    block "$t" "merge conflict in $paths that /artisan-agent:resolve-conflicts could not resolve: $why"
    state_die 6 "wave.sh: #$t not merged: $why; blocked, with $branch and its worktree kept"
  fi
  title=$(get --arg t "$t" '.plan.tickets[$t].title // "untitled"')
  local msg="Merge #$t ($title) into $ib"
  [ -z "$sync" ] || msg="Merge $(main_branch) into $ib (urgent #$t shipped)"
  git -C "$wt" commit -q --no-verify -m "$msg" \
    -m "Conflicts in $paths resolved by /artisan-agent:resolve-conflicts." >/dev/null \
    || die "could not commit the resolved merge of #$t"
  apply '.tickets[$t].resolve.outcome = "resolved"
    | event({event: "resolve", ticket: $t, outcome: "resolved"}; $now)' --arg t "$t"
  finish_merge "$t" "$n" "$wt" "$pre" "$wait"
}

# ------------------------------------------------------------- unpark-ci

# The Artisan clears a CI park: the parked ticket's next merge retries the
# gate on the same merge commit, and dispatch carries on.
cmd_unpark_ci() {
  open_run "${1:-}"
  shift
  local by=Artisan
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ "$(get '.ci_park != null')" = true ] || state_die 6 "wave.sh: run $RUN_ID is not parked on CI"
  # A merge batch's park retries nothing in place: its tickets are merged afresh.
  apply '.ci_park as $p
    | if $p.batch then . else .tickets[$p.ticket].ci_retry = {pre: $p.pre, sha: $p.sha, at: $now} end
    | .decisions |= map(if .kind == "ci" and .status == "waiting"
                        then .status = "decided" | .choice = "retry" | .by = $by | .decided_at = $now else . end)
    | event({event: "unparked", reason: "ci", ticket: $p.ticket, how: "retry", by: $by}
            + (if $p.batch then {tickets: $p.tickets, batch: $p.batch} else {} end); $now)
    | .ci_park = null' --arg by "$by"
  get -r '[.events[] | select(.event == "unparked" and .reason == "ci")] | last
    | if .tickets then "unparked: merge \(.tickets | map("#" + .) | join(", ")) again (their merge batch is merged and gated afresh)"
      else "unparked: #\(.ticket) merges next with the gate retried" end'
}

# ------------------------------------------------------------- park-idle

# #823: a run parked on CI with nothing in flight can make no progress, so its
# orchestrator finishes (verifies what returned) and exits, freeing the state
# lock for `unpark-ci`. Exit 0: idle; prints the returned tickets still without
# a passing verdict (verify them, then report and exit). Exit 1: not idle (not
# parked on CI, a worker in flight, or a merge gate running).
cmd_park_idle() {
  open_run "${1:-}"
  local idle="" toverify=""
  idle=$(get '.ci_park != null and .merge_gate == null
    and ([.tickets[] | select(.status == "in_flight")] | length) == 0')
  if [ "$idle" != true ] \
     && [ "$(get --argjson requests "$(state_lever_requests "$RUN_DIR")" \
          "$STATE_JQ_DEFS"'.ci_park == null and pause_now($requests) != null and pause_drained')" = true ]; then
    echo "idle: paused; report and exit"
    return 0
  fi
  [ "$idle" = true ] || { echo "not idle"; return 1; }
  toverify=$(get -r "$STATE_JQ_DEFS"'[.tickets | to_entries[] | select(.value.status == "returned" and (.value | verified_pass | not)) | "#" + .key] | join(", ")')
  echo "idle: parked on CI ($(get -r '.ci_park.why')); verify ${toverify:-nothing}, then report and exit"
}

# ------------------------------------------------------------ relaunch

# The merge hold (#910): merge.hold in the run folder, a directory holding the
# pid of the wave.sh merge or resolved that runs, so a relaunch never stops
# the orchestrator mid-merge. wave.sh relaunch takes it too: a merge the
# orchestrator starts while a relaunch holds it waits, and is stopped with the
# orchestrator before it merges anything. mkdir is the atomic step; a hold
# whose pid is gone is taken over. Freed when the command exits.
MERGE_HOLD_TAKEN=
merge_hold_take() { # seconds -> 0 taken, 1 still held after them
  local hold="$RUN_DIR/merge.hold" i=0 pid=""
  while ! mkdir "$hold" 2>/dev/null; do
    pid=$(cat "$hold/pid" 2>/dev/null || true)
    if [ -n "$pid" ] && ! state_pid_alive "$pid"; then rm -rf "$hold"; continue; fi
    [ "$i" -lt $(($1 * 10)) ] || return 1
    sleep 0.1
    i=$((i + 1))
  done
  echo "$$" >"$hold/pid"
  MERGE_HOLD_TAKEN=1
  # State writes put this trap back after their lock's own (state_lock).
  STATE_OUTER_TRAP='merge_hold_release'
  trap "$STATE_OUTER_TRAP" EXIT
}
merge_hold_release() {
  [ -z "$MERGE_HOLD_TAKEN" ] || rm -rf "$RUN_DIR/merge.hold"
  MERGE_HOLD_TAKEN=
}

# A local merge gate still running: a relaunch waits for it (a CI gate runs
# detached on its own and may keep running; the next orchestrator finishes it).
local_gate_running() {
  [ "$(get '.merge_gate != null and .merge_gate.mode != "ci"')" = true ] && gate_alive
}

# A conflict wave.sh merge left in progress (exit 11) that resolved has not
# yet finished: the merge is still under way in the integration worktree.
# Only the running orchestrator's count: one an earlier orchestrator left
# behind has no session to finish it, and the next merge abandons it.
resolution_pending() {
  [ "$(get '(.orchestrators // [] | last | .launched_at // 0) as $since
    | [.tickets[] | select(.resolve.outcome? == "pending" and .resolve.at >= $since)] | length > 0')" = true ]
}

cmd_relaunch() {
  open_run "${1:-}"
  shift
  local why="the Run chat relaunched it" wait_s=${ARTISAN_RELAUNCH_WAIT:-3600} last="" id="" attempt="" wave="" pid="" i=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --why) [ $# -ge 2 ] || usage; why=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  last=$(last_orchestrator)
  [ -n "$last" ] || state_die 6 "wave.sh: no orchestrator has been launched; use wave.sh launch"
  set -- $last
  id=$1 attempt=$2 wave=$3 pid=$4
  case "$(orchestrator_state "$id" "$attempt")" in
    running*) ;;
    *) state_die 6 "wave.sh: the orchestrator for wave $wave is not running; use wave.sh launch" ;;
  esac
  # The request first, so whoever judges the exit finds it.
  jq -n --arg id "$id" --argjson a "$attempt" --arg why "$why" --argjson now "$(state_now)" \
    '{id: $id, attempt: $a, why: $why, at: $now}' >"$RUN_DIR/.relaunch.json.tmp.$$"
  mv "$RUN_DIR/.relaunch.json.tmp.$$" "$RUN_DIR/relaunch.json"
  # The safe point: no wave.sh merge or resolved running, no conflict left
  # pending for /artisan-agent:resolve-conflicts, no local gate. The hold is
  # let go while one is unfinished, so the orchestrator's resolved can finish it.
  echo "wave.sh: relaunch: waiting for the orchestrator's safe point (no merge in progress)" >&2
  local busy=""
  while :; do
    if merge_hold_take 0; then
      if resolution_pending; then busy="a pending conflict resolution"
      elif local_gate_running; then busy="the local merge gate"
      else break
      fi
      merge_hold_release
    else
      busy="a merge"
    fi
    [ "$i" -lt $((wait_s * 10)) ] || relaunch_abandon "$busy held on for ${wait_s}s"
    sleep 0.1
    i=$((i + 1))
  done
  # Its runner stops the session, writes the exit record and judges the exit
  # (clean, from relaunch.json) in its exit hook, then frees the lock.
  ! state_is_uint "$pid" || kill -TERM "$pid" 2>/dev/null || true
  i=0
  while { [ ! -f "$RUN_DIR/results/$id.$attempt.exit.json" ] || { state_is_uint "$pid" && state_pid_alive "$pid"; }; }; do
    [ "$i" -lt $((wait_s * 10)) ] || state_die 3 "wave.sh: $id attempt $attempt did not end within ${wait_s}s of being stopped"
    sleep 0.1
    i=$((i + 1))
  done
  merge_hold_release
  # The launch is this script's, so the new orchestrator runs on the plugin
  # the caller has loaded. It judges the exit too, if the runner's hook did
  # not, so the request goes only after it.
  local rc=0
  "$SCRIPT_DIR/wave.sh" launch "$RUN_DIR" || rc=$?
  rm -f "$RUN_DIR/relaunch.json"
  return "$rc"
}

# relaunch_abandon why: no safe point in time. The request goes, so a later
# crash of the same orchestrator is still judged a crash.
relaunch_abandon() {
  rm -f "$RUN_DIR/relaunch.json"
  merge_hold_release
  state_die 3 "wave.sh: $1; nothing stopped, run relaunch again"
}

# ------------------------------------------------------------ unpark-base

# The Artisan has fixed the base: merging carries on, and the parked tickets
# (still returned and verified) are merged afresh on the integration tip.
cmd_unpark_base() {
  open_run "${1:-}"
  shift
  local by=Artisan
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) [ $# -ge 2 ] || usage; by=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ "$(get '.base_park != null')" = true ] || state_die 6 "wave.sh: run $RUN_ID is not parked on a red base"
  apply '.base_park as $p
    | .decisions |= map(if .kind == "base-red" and .status == "waiting"
                        then .status = "decided" | .choice = "base fixed" | .by = $by | .decided_at = $now else . end)
    | event({event: "unparked", reason: "base", ticket: $p.ticket, how: "merge", by: $by}
            + (if $p.batch then {tickets: $p.tickets, batch: $p.batch} else {} end); $now)
    | .base_park = null' --arg by "$by"
  get -r '[.events[] | select(.event == "unparked" and .reason == "base")] | last
    | "unparked: merge \(if .tickets then .tickets | map("#" + .) | join(", ") else "#\(.ticket)" end) again (merged afresh on the integration tip)"'
}

# ------------------------------------------------------------------- close

# The ticket branches the run pushed whose tickets are done are deleted on
# the remote (pushed.sh, #211). A failure warns; the next sweep tries again.
prune_pushed() {
  "$SCRIPT_DIR/pushed.sh" prune "$RUN_DIR" >&2 || echo "wave.sh: could not prune the run's pushed branches; the next sweep tries again" >&2
}

cmd_close() {
  open_run "${1:-}"
  local t="${2:-}"
  [ -n "$t" ] || usage
  local status= repo= body= newbody= where=
  status=$(get --arg t "$t" '.tickets[$t].status // ""')
  [ "$status" = merged ] || die "#$t is ${status:-not in the run}, not merged; only merged work closes"
  if [ "$(get --arg t "$t" '.tickets[$t].tracker_closed // false')" = true ]; then
    prune_pushed
    "$SCRIPT_DIR/gate.sh" sync "$RUN_DIR" >/dev/null || die "#$t is closed, but its slice gate could not be opened (gate.sh sync)"
    return 0
  fi
  repo=$(run_repo)
  mkdir -p "$RUN_DIR/merges"
  # The comment is the evidence contract in the state file, shown.
  body="$RUN_DIR/merges/$t.comment.md"
  "$SCRIPT_DIR/evidence.sh" comment "$RUN_DIR" "$t" >"$body" || die "no evidence contract for #$t"
  gh issue comment "$t" -R "$repo" --body-file "$body" >/dev/null || die "could not comment on #$t"
  newbody="$RUN_DIR/merges/$t.body.md"
  get --arg t "$t" '.tickets[$t].evidence' >"$newbody.evidence.json"
  # The Artisan's changes at an exception gate (#186), each with
  # the gate's issue number (its criterion-changed event names the gate),
  # are written onto the criteria first (#220), so the rewritten ones tick.
  # The gate's answer wrote them already; this catches a ticket answered
  # before it did, and leaves a line already written as it is.
  get --arg t "$t" '[.events[]? | select(.event == "criterion-changed" and .ticket == $t)] as $ev
    | (.exception_gates // []) as $gates
    | [(.tickets[$t].criteria_changes // [])[] as $c
       | ([$ev[] | select(.action == $c.action and .criterion == $c.criterion) | .gate] | last) as $gid
       | $c + {gate: ([$gates[] | select(.id == $gid) | .issue] | first // null)}]' >"$newbody.changes.json"
  if where=$(criteria_read "$repo" "$t" "$newbody.orig" 2>/dev/null) \
    && python3 -I "$SCRIPT_DIR/lib/criteria.py" mark "$newbody.changes.json" <"$newbody.orig" \
       | python3 -I "$SCRIPT_DIR/lib/criteria.py" tick "$newbody.evidence.json" >"$newbody" \
    && ! cmp -s "$newbody.orig" "$newbody"; then
    criteria_write "$repo" "$t" "$where" "$newbody" || die "could not mark and tick the criteria on #$t"
  fi
  gh issue close "$t" -R "$repo" >/dev/null || die "could not close #$t"
  "$SCRIPT_DIR/state.sh" closed "$RUN_DIR" "$t"
  prune_pushed
  # The last merge of a slice opens its review gate before anything else
  # dispatches (gate.sh, references/review-gates.md).
  "$SCRIPT_DIR/gate.sh" sync "$RUN_DIR" >/dev/null || die "#$t is closed, but its slice gate could not be opened (gate.sh sync)"
}

# ------------------------------------------------------------------ report

# The wave's state snapshot goes to runs/<run-id> (move.sh snapshot, #429), so
# a lost machine loses at most one wave. A failure is logged and never stops
# the run; a project with no remote has nothing to push and logs nothing.
push_state_snapshot() {
  local out= rc=0 reason=
  out=$("$SCRIPT_DIR/move.sh" snapshot "$RUN_DIR" 2>&1) || rc=$?
  case "$rc" in
    0) apply 'event({event: "state-pushed", commit: $c}; $now)' --arg c "$(printf '%s\n' "$out" | tail -n 1)" ;;
    7) ;;
    *)
      reason=$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)
      apply 'event({event: "state-push-failed", reason: $r}; $now)' --arg r "${reason:-move.sh snapshot exited $rc}" ;;
  esac
  return 0
}

cmd_report() {
  open_run "${1:-}"
  halt_if_wave_failed
  push_state_snapshot
  # The run's time by stage (#710): its summary line, and the view behind it.
  local stages=
  stages=$("$SCRIPT_DIR/stages.sh" json "$RUN_DIR" 2>/dev/null) || stages=null
  stages=$(jq -c 'if . == null then null else {summary, totals_minutes, first_attempt, tool_failures, tickets} end' <<<"$stages")
  jq --argjson stages "$stages" "$STATE_JQ_DEFS"'{
    run_id, wave: ((.orchestrators // []) | last | .wave // null),
    integration: .integration,
    tickets: [.plan.scope[] as $t | .tickets[$t] as $k | {
      ticket: $t, title: (.plan.tickets[$t].title // null), status: $k.status,
      attempts: $k.attempts, merge_commit: $k.merge_commit,
      tracker_closed: ($k.tracker_closed // false), cost_usd: $k.cost_usd,
      verdict: ($k.evidence.verdict // null),
      blocked_reason: ($k.blocked_reason // null), resolve: ($k.resolve // null)}],
    decisions_waiting: [.decisions[] | select(.status == "waiting")],
    halted: (.halted // null),
    restarts: (((.orchestrators // []) | last | .wave) as $w
               | [.events[]? | select(.event == "orchestrator-restart" and .wave == $w)] | length),
    findings: (.findings | length),
    ci_wait: ci_wait,
    stages: $stages,
    costs: .costs,
    events: (.events // [] | length)
  }' "$FILE"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  start) cmd_start "$@" ;;
  launch) cmd_launch "$@" ;;
  relaunch) cmd_relaunch "$@" ;;
  status) cmd_status "$@" ;;
  wait) cmd_wait "$@" ;;
  judge-exit) cmd_judge_exit "$@" ;;
  dispatch) cmd_dispatch "$@" ;;
  merge) cmd_merge "$@" ;;
  resolved) cmd_resolved "$@" ;;
  park-idle) cmd_park_idle "$@" ;;
  unpark-ci) cmd_unpark_ci "$@" ;;
  unpark-base) cmd_unpark_base "$@" ;;
  close) cmd_close "$@" ;;
  block)
    [ $# -eq 3 ] || usage
    open_run "$1"
    "$SCRIPT_DIR/state.sh" in-scope "$RUN_DIR" "$2" || exit $?
    block "$2" "$3"
    ;;
  report) cmd_report "$@" ;;
  *) usage ;;
esac
