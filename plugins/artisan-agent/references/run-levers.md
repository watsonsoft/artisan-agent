# Levers on a running run

How the Artisan changes a run that is already going (#76): **steering** a worker, **deciding** a waiting decision, **holding** a ticket, **pausing** dispatch, **fast-tracking** a blocking fix, changing a **run number** or a ticket's **expected files**, **adding work**, and **urgent** tickets. Script: `${CLAUDE_PLUGIN_ROOT}/scripts/lever.sh`, with `wave.sh dispatch` and `end-gate.sh urgent-*`. Tested in `tests/levers.test.sh` and `tests/main-checkout.test.sh`. Skills cite this file rather than copying it.

## Steering

In version one, steering is stopping a worker and dispatching it again with the Artisan's notes.

```bash
lever.sh steer <run> <ticket> --note "what to do differently"
```

It stops the ticket's worker, commits what it had not committed to its branch as WIP, and puts the ticket back to `queued` with the notes kept in `tickets.<t>.steering`. The next `wave.sh dispatch` is a fresh worker on the same branch with the notes in its prompt. **It is steering, not a failed attempt:** `failures` does not grow, the event is `steered`, and the ticket keeps its attempts under `attempts_per_ticket`.

While a wave's orchestrator holds the state lock, the chat can't write the state file. `steer` leaves `steering/<ticket>.<attempt>.json`, stops the worker, and the orchestrator's next sweep (`sweep.sh`) records the steering from that file instead of a failed attempt.

## Deciding

A waiting decision is answered with `lever.sh decide`, whether or not a wave's orchestrator holds the state lock (#920):

```bash
lever.sh decide <run> <decision-id> <choice> [--note TEXT] [--by NAME] [--why W]   # state.sh decide's options
```

With no lock holder it applies at once through `state.sh decide`. While an orchestrator holds the lock it writes `levers/decide-<id>.json` and exits 0, and the orchestrator's next sweep applies it, by the Artisan's name (`--by` changes it). `retry` on the exception decision of a blocked ticket needs `--note`: it does what `gate-action.sh retry` does. The ticket goes back to `queued` with the note and one more attempt, for a fresh worker. Its exception gate, if it has one, is decided, and the sweep comments on and closes the gate issue (tried again at the next sweep when GitHub fails). An `unmeetable` gate needs no `--note` ("retry anyway").

Any answer to a `design` decision (a worker's design question, #976) puts its ticket back to `queued` with the ruling as steering: the question, the choice, `--note` and the worker's recommendation. No attempt is used, and the next worker's brief carries the ruling. Give the ruling as the choice, in one sentence, for example `lever.sh decide <run> 3 "Two queues, one per lane"`. A ticket that is no longer blocked, or that has its own exception decision waiting, is left as it is and the answer is only recorded. A ticket also waiting on a filed question stays blocked until that is answered, and keeps the ruling for its next brief.

It refuses when the ruling is written, leaving no lever file:

- 6: the decision is not waiting. Also the ticket of an exception decision that is neither blocked nor waiting at its exception gate. Also a kind another command answers: `review-gate`, `risk-gate`, `end-gate`, `usage`, `overrun`, `ci`, `question` or `defer-question`.
- 2: a retry with no `--note`, or a choice its kind does not take. The choices are:
  - `exception`: `retry`. Its other answers need the exception gate and `gate-action.sh`.
  - `guardrail-base` exception: `merge`, `keep-base`, `halt`.
  - `orchestrator-exit`: `resume`, `retry`, `halt`.
  - `end-gate-setup`: `retry`, `bypass`.
  - `base-red`: `retry`.
  - Other kinds take any choice.

The sweep checks again. A ruling that no longer passes (the decision was answered otherwise in between) changes nothing and logs one `lever-refused` event.

## Holding, run numbers and expected files

```bash
lever.sh hold <run> <ticket> [--why W]
lever.sh release <run> <ticket> [--why W]
lever.sh set <run> <key> <value> [--why W]        # e.g. set <run> max_agents 3
lever.sh files <run> <ticket> <path>... [--why W]
```

Each queues a request in `levers/req-<n>.json`, as `add` does. With no lock holder it applies at once; while an orchestrator holds the lock, that orchestrator's next sweep applies it. Every applied or refused request logs one event that names it.

- **hold** keeps one ticket back: it is not dispatched or retried, and `wave-width.sh pick` prints `held #<t>: held by the Artisan: <why>`. A hold counts from the moment it is asked, before the sweep. A worker already in flight carries on. **release** lifts it. A run whose queued tickets are all held drains as for any other held queue.
- **set** takes the keys and value checks of `state.sh override`. A bad key or value is refused at once, with nothing queued.
- **files** replaces the ticket's expected files, as `state.sh set-plan <ticket> expected_files` does. A ticket outside the run is refused (exit 6), and the refusal is printed and logged as `lever-refused`.

## Pausing and resuming

```bash
lever.sh pause <run> [--why W] [--by NAME]
lever.sh resume <run> [--why W] [--by NAME]
```

Use it to hold a run, for a release say, without stopping its orchestrator. Both queue in `levers/req-<n>.json`, as `hold` does: with no lock holder they apply at once, else at the orchestrator's next sweep. A pause counts from the moment it is asked, before the sweep.

- While paused, `wave.sh dispatch` refuses new tickets and retries (exit 25) and `wave-width.sh pick` holds them. Workers in flight carry on and are verified, merged and closed as usual. An urgent ticket still dispatches on its slot.
- `wave.sh status` and the run digest show `paused: <why>, since <time>`. Once nothing is in flight or left to merge, `status` says `next: parked`, waiting on the Artisan.
- An orchestrator with nothing left to finish exits once `wave.sh park-idle` says `idle: paused`. The exit is clean and counts no restart.
- `resume` lifts it; then `wave.sh launch` if no orchestrator is running. `resume` with no pause is refused (exit 6).

## Adding work

A higher-priority ticket gets its own plan step, shown as one line, which is the scope gate:

```bash
lever.sh add <run> <ticket> --model M --estimate-usd N [--title T] [--minutes N] [--expected-files a/x.sh,b.sh] [--priority P]
# Add #12 (Title): claude-sonnet-5-5, estimate $0.5, run budget $6.25 -> $6.88 (estimate plus the 25% overrun allowance)
lever.sh add … --expected-files a/x.sh,b.sh --approve       # the Artisan's yes
```

Without `--approve` nothing is recorded. `--approve` refuses (exit 6) without `--expected-files`: `wave-width.sh` takes a ticket with no expected files to overlap every other ticket, so it would run alone in each wave it joins (#660). `add` also refuses (exit 6), approved or not, a directory in `--expected-files` (a path ending in `/`, or one that is a directory in the main checkout or integration worktree): name the files. When the added ticket overlaps more than half the queued tickets, it warns on stderr with their numbers, and still goes on (#835). With the approval line it also prints each pair the added ticket makes with a queued or in-flight ticket that changes the same behaviour, with a recommendation (fold them, add a blocking edge, or run both), or one line saying the check did not run (`same-behaviour.sh`, one capped call, config `same_behaviour`, #995). A warning only. Approved, the ticket joins `plan.scope` with its caps (as the plan step sets them), `plan.estimate_usd` and `plan.budget_usd` grow by the estimate and its overrun allowance (`plan.additions` records each, with the budget before and after), and it carries `priority` (default 1; planned tickets are 0). The reconciler orders the frontier by priority, then number, so the ticket dispatches in the next wave ahead of lower-priority work. Work in flight is untouched.

## Urgent tickets

Marking a ticket `urgent` is its scope approval:

```bash
lever.sh urgent <run> <ticket> --model M --estimate-usd N [--title T] [--escalation a,b]
```

- It joins the scope at once and its estimate joins the run budget, as for an addition.
- **Escalation tests.** The chat works out which escalation tests the ticket meets as for a planned ticket (`references/end-gate.md`, "Gate placement") and passes them as `--escalation` (`new-seam`, `tracer-bullet`, `vocabulary-adr`, `judgement-criteria`; with `--expected-files`, the config's area settings add `area:<name>`). `lever.sh` runs them through `gate-plan.sh propose`, so the names and the unknown-test refusal (exit 2) are the plan step's, and records them as `plan.tickets.<t>.escalation`. The ticket gets **no** slice or risk gate (a risk gate holds dependents, and it has none in the run); its own end gate packet shows them instead.
- It dispatches at once (`lever.sh pending <run>` lists the urgent tickets waiting; the orchestrator dispatches them in its dispatch step, where `wave-width.sh pick` lists one first while the slot is free, and again after every sweep; `wave.sh status` shows each with an `urgent:` line and says `next: launch`, #205) on **one extra slot above Max Agents**: urgent tickets are counted apart from Max Agents, one at a time. A second urgent ticket gets exit 9 from `wave.sh dispatch` and waits for the slot.
- It **branches from `main`**, not the integration branch, and skips the blocker and overlap checks. It **keeps its gates and cost cap**: the usage and budget guard, its caps, the verifier.
- It is never on the frontier, never merges into the integration branch (`wave.sh merge` refuses, 6), and is left out of the run's own PRs.
- It ships through **its own end gate and PR**, the same `end-gate.sh` as the run's, scoped to that one ticket and based on `main`:

  | Step | Call |
  |---|---|
  | its packet | `end-gate.sh urgent-packet <run> <t>` |
  | open the gate (once returned with a passing verdict) | `end-gate.sh urgent-open <run> <t>` |
  | the Artisan approves | `end-gate.sh urgent-approve <run> <t> [--why W]` |
  | cut the PR to `main` (body written with upstream `pr`) | `end-gate.sh urgent-cut <run> <t> --body-file F` |
  | the Artisan merges the PR; then | `end-gate.sh urgent-finish <run> <t>` |

  `urgent-finish` merges `main` into the integration branch, runs the plan's **full suite** there (red undoes the merge, queues a decision, exit 7), marks the ticket merged and removes `in-run`. Then `wave.sh close <run> <t>` closes it on the tracker. A merge conflict with `main` gets the one `/artisan-agent:resolve-conflicts` try every merge gets: `urgent-finish` leaves the merge in progress, records it (`tickets.<t>.resolve`, with a `sync` block) and exits 11 naming the paths; then `wave.sh resolved <run> <t>` (adding `--gave-up` after UNRESOLVED) commits it and runs the full suite through the detached merge gate (exit 20 while it runs; `wave.sh merge <run> <t>` finishes it). Green marks the ticket shipped as above. A failed or already-used try, or a red suite, aborts or undoes the merge and queues an `exception` decision naming the ticket and paths (`wave.sh status` lists it); the urgent ticket is not blocked, its PR being merged.

## Fast-track

A fix that holds the run up ships to the default branch before the run carries on, on one approval of the Artisan's:

```bash
lever.sh fast-track <run> <ticket> --model M --estimate-usd N [urgent's options] [--requeue] [--why W]
```

It is the urgent path with a pause round it:

1. The ticket becomes urgent (as `lever.sh urgent`, with the same refusals, checked before anything is paused) and the run is paused. Workers in flight finish; with `--requeue` each is stopped and its ticket queued again as `steer` does: no attempt charged, uncommitted work committed as WIP on its branch.
2. It dispatches on the urgent slot, from `main`. While an orchestrator holds the lock, that orchestrator dispatches it at its next sweep; else the command runs `wave.sh dispatch`, and `wave.sh launch` follows.
3. Once it passes verification: `end-gate.sh urgent-open`, the Artisan's `urgent-approve`, then `urgent-cut`, as for any urgent ticket.
4. `lever.sh fast-track-finish <run> <ticket> [--timeout-minutes N]` does the rest:
   - `end-gate.sh urgent-merge` merges the PR once every check on it has passed, then runs `end_gate.release_command` when one is recorded.
   - `end-gate.sh urgent-finish` merges `main` into the integration branch and runs the full suite.
   - It lifts the pause and runs `wave.sh relaunch`, or `wave.sh launch` when no orchestrator is running. Neither counts a restart. A pause made before the fast-track stays.

   It exits as the step that failed (checks still running 19, conflicts 11, a red suite 7, the lock held 3). After fixing that, run it again; finished steps are skipped.

`wave.sh status` shows `fast-track: #<t> at <step>; waits on <what>` until it has finished. The steps are dispatch, build, verify, end gate, PR, merge, sync and relaunch, plus blocked. The state file records them: `fast_track`, the ticket's status and `urgent_gates.<t>`. One fast-track is open at a time.

## Relaunching the orchestrator

To move a run onto a plugin version the chat has just loaded, or to make the orchestrator act on something it missed (an urgent ticket it hasn't dispatched), relaunch it. Never kill its `claude` process: that exit is judged a crash and counted against `orchestrator_restarts`.

```bash
wave.sh relaunch <run> [--why W]
```

- It asks the orchestrator to stop at its next safe point: `relaunch.json` in the run folder names it, and the command waits until no `wave.sh merge` or `resolved` is running (the merge hold, `merge.hold`), no conflict waits on its one resolution try (a ticket's `resolve.outcome` is `pending`; the hold stays free meanwhile, so `resolved` can finish it; one an earlier orchestrator left behind holds nothing, as the next merge abandons it) and no local merge gate runs. A detached CI merge gate may keep running; the next orchestrator finishes it. A merge the orchestrator starts while the relaunch waits waits too (exit 3 after `ARTISAN_MERGE_HOLD_WAIT` seconds, default 90), and is stopped with the orchestrator before it merges anything.
- It then stops the orchestrator's runner, waits for its exit and runs `wave.sh launch` from the caller's own plugin scripts, so the new orchestrator runs on the plugin version now loaded. Its output is launch's (`orchestrator-w<n> <attempt> <pid>`); start `wave.sh wait` again as after any launch.
- The exit is clean: the orchestrator's `exit` records `relaunch: {why, at}` and a `relaunch` event is logged. No restart is counted, no decision is queued, and `wave.sh status` shows no `orchestrator-restart:` line.
- The new orchestrator is named `(relaunched)`, and its prompt tells it to run `lever.sh pending` and dispatch each urgent ticket it lists before anything else.
- 6: no orchestrator is running (use `wave.sh launch`). 3: the safe point, or the exit, did not come within `ARTISAN_RELAUNCH_WAIT` seconds (default 3600); nothing was stopped if the safe point never came.

## Starting `/implement-plan` while a run holds the lock

The run-start hook (`guard/protect.sh run-start`) refuses a second plan and leaves it as a `plan` issue. It lets two requests through to the add-work flow instead, because they are not a second run: a request whose first word is `add` (or `add-work`) and that names the tickets to add (`#45`), and one whose first word is `urgent` (or `--urgent`) and names the urgent ticket. `add login page` names no ticket, so it is a new plan and is refused as before. The chat then follows `skills/implement-plan/SKILL.md`, "Adding to a running run".
