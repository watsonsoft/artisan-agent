# Parallel waves

Real parallelism with bounded failure: how wide a wave is, how its tickets merge, what happens to a conflict, how often a ticket is tried, and when the run stops. The orchestrator follows this page within its brief (`orchestrator.md`); the plan step supplies each ticket's expected files. Scripts: `${CLAUDE_PLUGIN_ROOT}/scripts/wave-width.sh` and `wave.sh`; their usage is in `${CLAUDE_PLUGIN_ROOT}/scripts/README.md`.

## Wave width

A wave is as wide as the **smallest** of:

| Limit | From |
|---|---|
| Max Agents, less the tickets already in flight | `plan.max_agents` |
| The ready tickets | the frontier the reconciler computed: queued, open, every blocker merged into the integration branch |
| The tickets whose expected file sets don't overlap | `plan.tickets.<t>.expected_files` |

`wave-width.sh pick <run folder>` applies all three to the frontier, in ticket order, and prints the tickets to dispatch now; each one it holds back gets a line on stderr (`held #14: overlaps #12: both expect src/export/`). Dispatch exactly what it prints.

**Expected files.** The plan step writes, per ticket, the paths it expects the ticket to touch, from the repo root: `"expected_files": ["src/export/", "tests/test_export.py"]`. A path ending in `/` covers everything under it. Two tickets overlap when a path of one equals, or lies under a directory of, the other's. A ticket with no `expected_files` is taken to overlap everything and runs alone in its wave: an undeclared ticket may touch anything, and parallelism that costs merge rework isn't worth having.

**Never in flight together.** Only a ticket being worked holds the tickets its expected files overlap (#708): `wave.sh dispatch` refuses (exit 10) a ticket whose expected files overlap a ticket in flight or returned and not yet merged. A ticket that has merged, is blocked or waits at a gate, is parked on a red base (`base_park`), or failed and waits to retry holds nothing, in any wave. When such a ticket retries, its brief names each overlapping ticket that merged since its last attempt, so its worker merges the integration branch before building on the files they share. A blocker and its dependent are never in flight together: the dependent isn't ready until its blocker is merged (`wave.sh dispatch` exit 5).

Expected files are a forecast. A worker that strays outside its set can still conflict, which is what the conflict rule below is for; a retro that sees it happen learns to slice or declare better.

## Merges

Only verified work merges: a fresh verifier's `pass` for the ticket's current attempt at its branch tip (`verify.sh`; the verifiers for a wave's returned tickets run in parallel, before the merges). Then into the integration branch, in the integration worktree: `wave.sh merge`, a `--no-ff` merge followed by the plan's full `suite_command` (the merge gate, run detached so no call waits on it for long: exit 20 below).

Several tickets that passed verification together merge as one merge batch. Naming one is enough: the merge gate is a queue (#703) and takes every other verified ticket waiting (not urgent, no conflict resolution or gate retry on record) into the same merge batch, in ticket order after the ones named. They are merged in that order and gated once, on the integration branch as the last merge left it; a red gate is split until the red ticket is found, and only it gets the red handling (the other tickets merge). So a break is still attributable to one ticket. A merge batch of one is a merge exactly as before: a single verified ticket waiting is merged and gated alone, and so is a ticket left out of a merge batch for a conflict. One gate runs at a time: another merge called while it runs exits 20 naming the gate in progress. With merge batching off on the machine (`merge_batch: off`), only the first ticket named merges, alone, and the rest are named to merge after it. The rules: `${CLAUDE_PLUGIN_ROOT}/references/checks.md`, "Merge batches".

| `wave.sh merge` exit | Means | Do |
|---|---|---|
| 0 | merged, suite green | `wave.sh close` |
| 7 | the suite went red | the merge was undone. A red local suite blocks only this ticket; a red CI gate is a failed attempt (#176): `queued` again (dispatch it, its notes list the failing tests) or blocked after its last. Carry on merging the rest |
| 11 | a conflict, left in progress | the one resolution try, below |
| 6 | refused, or a conflict whose try is used | nothing: blocked. If the ticket is `queued` again instead, its attempt didn't complete and it is retried (below) |
| 8 | its worker is still ending | wait, then merge again |
| 13 | not verified: no passing verdict for this attempt at this commit | `verify.sh start`, then `judge` (`references/evidence-contract.md`); nothing changed |
| 19 | parked on CI: CI gave no verdict | merge and dispatch nothing new until the Artisan clears it (`wave.sh unpark-ci`); the orchestrator finishes what is in flight and exits once `wave.sh park-idle` says idle (#823) |
| 19, "the base is red" | the red gate's tests fail on the base too (#195): nobody is charged | merge nothing until the Artisan fixes the base and clears it (`wave.sh unpark-base`); dispatch carries on. A miss (#844, "a miss" in the line): merge its rework, whose merge clears the park |
| 20 | the merge gate is still running (it runs detached; `merge` waits at most a minute) | `wait-any.sh --timeout 570` (one turn), then `wave.sh merge` again once it names the gate's `results/merge-…` or times out: it finishes the same gate, never a second one |

## A conflict: one try, then the Artisan

On exit 11 the merge is stopped halfway in the integration worktree, conflicts in place. Take the one try, in your own session (no merger subagent, no extra session):

1. Call the Skill tool with `artisan-agent:resolve-conflicts`, giving it the run folder and the ticket.
2. It ends with `RESOLVED: …` or `UNRESOLVED: …`. Then run `wave.sh resolved <run folder> <ticket>`, adding `--gave-up "<its sentence>"` after UNRESOLVED.

`wave.sh resolved` checks the work rather than trusting it: a file still unmerged, a conflict marker left, a change left unstaged, an untracked file left behind or `--gave-up` aborts the merge and blocks the ticket (6). Otherwise it commits the merge and runs the full suite, as `merge` does: green merges it (0), red undoes it and blocks it (7). A blocked ticket's branch and worktree are always kept for the Artisan.

**Once per ticket.** The try is recorded (`tickets.<t>.resolve`) the moment the conflict is left in progress. Any later conflict for that ticket blocks it at once, and a try that never came back (the orchestrator ended mid-try) is aborted and blocked by the next `wave.sh merge`. Never run the skill twice on one ticket, and never resolve a conflict by hand.

**`end-gate.sh urgent-finish`** (main joining the integration branch after an urgent ticket's PR merged) takes the same one try on exit 11, and `wave.sh resolved <run> <urgent ticket>` finishes it. The difference: the urgent ticket is not blocked when the try fails (its PR is merged); the merge is aborted and an exception decision naming the ticket and paths is queued.

## Two attempts

Each ticket gets at most `plan.attempts_per_ticket` attempts (2). An attempt fails when the worker reports `failed`, exits without a result, passes its deadline, vanishes, ends without completing (no completion line, a cap hit), or its verifier finds a criterion unmet; the sweep, `verify.sh` or `wave.sh merge` counts it. A verifier that itself fails (crashes, writes no verdict) uses up no attempt: it is started once more, then the ticket is blocked.

- **First failure:** the ticket goes back to `queued`. Dispatch it again in the same wave with `wave.sh dispatch`. That is a **fresh worker**: a new session in a new worktree on the same branch, so the first attempt's commits are there to build on, and its prompt carries the failure evidence (`prompts/<t>.<n>.failure.md`): why the attempt counted as failed, how it ended, what its evidence record said (unmet criteria, what it was unsure of, its notes), what the verifier found unmet, if it got that far, its commits, and the end of its last reply and its stderr. Exit 8 means the failed session is still ending: wait and dispatch again.
- **A vanished worker's commits** (#833): when the last attempt vanished (`failed vanished`, charged or requeued after a host restart) and left commits on the branch, the fresh worker's brief says the branch holds its work and to verify it first: run the floor, check the branch against the ticket, and build only what is missing. A steered attempt, or one that left a result file, is retried as before.
- **Second failure:** the ticket is blocked with an exception decision for the Artisan, and the next `wave.sh status` opens its exception gate (`${CLAUDE_PLUGIN_ROOT}/references/gate-actions.md`). Never dispatch it a third time unless the Artisan chooses "retry with notes" there, which grants one more attempt.

A conflict the try couldn't resolve, a red local suite and a worker's `blocked` (a design question) are not failed attempts: they block at once and go to the Artisan. A red CI merge gate is a failed attempt (#176).

## A wave that fails whole halts the run

When nothing in the wave is in flight, returned or waiting for its retry, **every** ticket dispatched in it failed (two or more tickets; blocked after its attempts, a red suite, an unresolved conflict or a miss of its expected output; a worker's own design question doesn't count), and **none** of them passed verification, the run halts: `wave.sh report` (or `wave.sh status`, if the orchestrator ended early) sets `halted`, logs a `halted` event and queues a `halt` decision whose question lists each failed ticket with its reason. Something upstream is likely wrong (a bad spec, a broken base, a missing setup step), and the next wave would fail the same way.

`wave.sh status` then says `next: halted` with the reason, and `wave.sh launch` refuses (exit 12) until the Artisan decides. If they choose to carry on, `wave.sh launch --resume` records their decision and launches. One ticket passing verification, merged or not, is enough for a wave not to have failed whole: a verified ticket that a red suite or a CI gate then blocked shows the base and the spec work, so its blocked neighbours more likely failed on their own. Each failed ticket still gets its own handling (a retry, or its exception gate). A one-ticket wave whose ticket fails doesn't halt the run: that ticket's own exception decision already brings it to the Artisan, and its dependents can't dispatch anyway.
