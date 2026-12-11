# Human checks

A `ready-for-agent` ticket's acceptance criteria hold only what an agent can show. Whatever only a person can verify (in game, by eye, on a real device, with outside access) goes into a separate **Human check** ticket (`GLOSSARY.md`). An agent criterion that needs a person can never be met by the verifier, so the ticket could never pass however good the build.

Skills cite this file rather than copying it. The script is `${CLAUDE_PLUGIN_ROOT}/scripts/to-plan.sh` (`check`, `render`, `split-human-check`, `publish --override-human-check`; usage in its header, tests in `tests/to-plan.test.sh`); `plan.sh build` flags the same criteria at the plan step.

## Writing an agent ticket

- Keep each criterion to something an agent can show: a test, a command's output, a file, a diff.
- Where a person will verify the result, an agent criterion can ask for the artefact they'll use, such as "a checklist entry for the in-game check", rather than for the check itself.
- Everything a person has to verify goes into the Human check ticket for that agent ticket.
- Write no criterion about the PR or CI: workers never open PRs, and the merge gate already runs the suite (or CI) on every merge. Ask for what the work leaves behind instead: "review notes committed at docs/review/<n>/", not "the PR shows the review notes"; and no "CI is green on the PR" line. One that slips in is checked by the merge gate, not judged (`references/evidence-contract.md`, "Checked by the merge gate").

## A Human check ticket

| Part | What it holds |
|---|---|
| Title | `Human check: <what> (#<agent ticket>)` |
| Marker | `<!-- artisan-agent:human-check-for #<agent ticket> -->` as the body's first line. It is the durable mark; there is no extra label |
| Label | `ready-for-human` |
| `## What to check` | What the person verifies, and on what (the build of #<agent ticket>) |
| `## Acceptance criteria` | The criteria only a person can check, as checkboxes |
| `## Blocked by` | `- #<agent ticket>`, and the native blocking edge: the agent ticket blocks the Human check |

A Human check is not a hands-on ticket: on a hands-on ticket the Artisan builds the work; a Human check verifies work an agent built. It belongs to the same plan as its agent ticket, is listed in that plan's view, and is not estimated as agent work.

## In a run

Runs don't wait on Human checks; the human stage gates validate them (the owner's ruling on #157). One can also join a run part way: a criterion the verifier marks as needing a human check is split off on a pass into the agent ticket's Human check, which joins the run's scope (`references/evidence-contract.md`, "Needs a human check"; the owner's decision on #158). A Human check in a run's scope is known from the plan graph's `human_check_for`, recorded by `state.sh init` as `tickets.<t>.human_check.for`, and by its body marker, which the reconciler records the same way.

- **Never dispatched, never waited on.** It is never on the frontier, `wave.sh dispatch` refuses it, and `human.sh` never makes it a hands-on ticket. Its native "blocked by" edge to its agent ticket stays on the tracker, but the run's own dependency logic ignores Human checks both ways: no ticket waits on one, it is never a gate's dependent, and an open one never makes the run `blocked`, `stranded` or `parked`, except one whose agent ticket left the run without it (dropped, resliced or sent back), which is stranded until `gate-action.sh send-back` sends it back to triage. A drop or reslice takes the ticket's Human checks with it (`references/gate-actions.md`). `wave.sh status` says `done` without them and counts them: `Human checks: 3 open (next slice gate)`, or `(end gate)`.
- **Slice gates combine them.** A slice gate's packet (`gate.sh open`) has a **Human checks** section: one checklist of every open Human check whose agent ticket is in the slice, and of every one carried from an earlier gate, each with what to check, its criteria and the build to try (the integration branch's tip and the run's integration worktree). A risk gate lists none. The chat's compressed view names them.
- **Answers**, from either chat (`gate.sh check <run> <n|all> pass|fail|later [--gate <issue|end>] [--by NAME]`; a fail is a bug unless `--not-bug`, so `--bug` changes nothing). An answer given while a wave holds the lock counts at once: a second is refused (6). A check that failed is refused every answer (6, "Human check #<n> already failed at <gate>; rework #<r> is open") until its rework merges or leaves the run; then the next gate that lists it takes an answer as usual. `check all` skips such a check and names it. `end-gate.sh defer-check` refuses it the same way (6, nothing recorded), and a slice gate's packet leaves it out of the checklist and says "waiting on rework #<r>", as `wave.sh status` does; once the rework merges, the next gate lists it as usual (#178).

| The Artisan says | Call | Effect |
|---|---|---|
| check N pass | `gate.sh check <run> N pass [--notes T]` | closes the Human check, with the result posted on it; event `human-check-passed` |
| pass all checks | `gate.sh check <run> all pass --gate <issue>` | the same for every open check on that gate |
| check N fail: why | `gate.sh check <run> N fail --why W [--not-bug]` | "change/redirect …, a bug": a rework ticket on the agent ticket joins the run (`Rework #<agent>: Human check #<n> failed`, `ready-for-agent`, `in-run`), natively blocking the gate's dependents while the gate is open, as a redirect does, and the check; events `human-check-failed`, `bug-found` (`where: "gate"`, #122; not with `--not-bug`) and `rework`. The check stays open, to be tried again on the rework's build |
| check N later | `gate.sh check <run> N later` | not done yet: it carries to the next gate |

  "Keep all" (`gate.sh approve`) never passes a Human check (it ticks the screenshot items of the slice's journey-step checks, #334, and the check stays open): one left unanswered carries to the next slice gate that opens, or to the end gate. An answer given while a wave holds the lock waits in `gates/pending/` like any other gate answer.
- **The end gate settles them.** Its packet lists every open Human check and every one deferred. `end-gate.sh approve` refuses (22) while one is open and not deferred: no PR is cut. Answer it with `gate.sh check` (the gate is `end`), or defer it past the run: `end-gate.sh defer-check <run> <n> --why W [--by NAME] [--return CONDITION]` leaves the ticket open, labelled `deferred` with a return condition, and logs `human-check-deferred`.

Each event names `ticket`, `agent_ticket`, `gate` and `by`. The state: `tickets.<t>.human_check` (`references/state-file.md`).

## The plan check

`to-plan.sh check` and `render` flag each agent ticket's criterion that contains one of the phrases below (case-insensitive, whole words), under "Needs your attention", with the offer to split it into a Human check. `plan.sh build` flags the same: in a draft ticket's `acceptance` list when it has one (the issue's criteria are then not read), otherwise in the criteria of the ticket's issue body (`scripts/lib/criteria.py extract`). It also reads every ticket's issue body for a **playtest checklist** (`criteria.py playtest`: the checkboxes under a heading or bold label containing "playtest") and flags each item with the phrase "playtest checklist", even when the draft's acceptance leaves it out (#459). Clear it by `split-human-check`, which moves a playtest item into the Human check like a criterion, or override it with a reason (`--override-human-check`). When an issue can't be read (no gh, offline) the build still succeeds and names those tickets on stderr as unchecked. A Human check ticket's own criteria are never flagged.

While a flag stands, the plan can't be approved: `check` exits 1, so `publish` refuses, and `state.sh init` refuses a plan with an open flag. Each flag is cleared one of two ways:

- **Split it**: `to-plan.sh split-human-check --repo <owner/name> [--graph <graph.json> [--plans <plans.json>]] <ticket> "<criterion>"` moves the criterion off the agent ticket into its Human check ticket, creating that ticket (title, marker, `ready-for-human`, blocking edge) or adding to the existing one. Running it again changes nothing. It reads the agent ticket's criteria the way the verifier does (`scripts/lib/criteria.py ticket`: the body's, else the newest triage comment's with an Agent Brief heading; in either, the checkboxes under an "Acceptance criteria" heading, or every checkbox in one with no such heading, as in the triage brief's `**Acceptance criteria:**` list) and moves that one line off wherever they live, editing the body or that comment in place (`scripts/lib/criteria-lib.sh`).
- **Override it**: the Artisan decides the criterion stays, with a reason: `--override-human-check <ticket> "<criterion>" --why "<reason>"` on `to-plan.sh check` or `publish`, or on `plan.sh build`. It is recorded on the plan (`human_check_overrides` in `plans.json` and the plan issue's body; in `plan.json` at the plan step).

## Measured after merge

A fact measured on the run's PR or CI run after merge ("A PR run's wall time is <= 8 min. Give the run id.", a PR's CI timing, a run's duration or run id) can't be observed by anyone inside a run: workers open no PR, and the verifier runs before the merge (#244).
The plan check flags it as a Human check flag, beside the phrases: `human_check_flags` gives it `"after_merge": true`, with the measure as its `phrase`, and `render` shows it as "(measured after merge)".
The rule is `scripts/lib/criteria.py` `after_merge_criterion`: the criterion names the PR, a pull request or CI, and a measure of a run (wall time, duration, timing, run id, runtime). One that names a script or a condition is about code, and one `merge_gate_criterion` reads is the merge gate's, so neither is flagged.
It is cleared like any Human check flag: split it into the ticket's Human check (recommended), or override it with a reason.
If one reaches a verifier anyway, the verifier reads it by the same rule: it needs a check after merge, never fails the attempt, and moves to the Human check (`references/evidence-contract.md`, "Checked by the merge gate").

## Merge-gate flags

A worker runs no CI, opens no PR and runs only the tests that cover its change; the merge gate runs the suite (or CI) on every merge. So an agent criterion that needs CI, a PR or the full suite can't be met by a worker. Worded as a merge-gate criterion ("CI is green", "the PR shows ...", `GLOSSARY.md`), the verifier leaves it to the merge gate. Worded any other way ("CI green on this ticket's branch", "All tests pass on CI", "The full suite passes"), the verifier would judge it, and the ticket fails its attempts.

The plan check flags those other wordings, beside the Human check flags: `to-plan.sh check` and `render` under "Needs your attention", `plan.sh build` as `merge_gate_flags` ([{ticket, criterion, needs}], `needs` being `CI`, `a pull request` or `the full suite`), read from the same criteria. The rule is `scripts/lib/criteria.py` `needs_merge_gate`, beside `merge_gate_criterion`: a criterion that states CI, a PR or the whole suite as the outcome. One that names a script or a condition is about code, and one that names CI in passing ("the script's CI mode prints ...") states no such outcome, so neither is flagged.

While a flag stands the plan can't be approved, as with a Human check flag. Each is cleared one of three ways:

- **Drop it** from the ticket (its body, or the triage comment its criteria are in): the merge gate already checks it. Then graph or build again.
- **Reword it** to a merge-gate criterion, "CI is green" or "The PR shows ...", which the verifier leaves to the merge gate. Then graph or build again.
- **Override it**: the Artisan decides it stays for the verifier to judge, with a reason: `--override-merge-gate <ticket> "<criterion>" --why "<reason>"` on `to-plan.sh check` or `publish`, or on `plan.sh build`. It is recorded on the plan (`merge_gate_overrides` in `plans.json` and the plan issue's body; in `plan.json` at the plan step).

The plugin writes no such criterion itself: a rework ticket a gate opens carries no full-suite line.

## Phrases

A criterion containing any of these reads as needing a person. A project adds its own in `.artisan-agent/config.yml` under `human_check_phrases`.

- `in game`
- `in-game`
- `by hand`
- `manually`
- `visually`
- `by eye`
- `on a real device`
- `the player checks`
- `the Artisan checks`
- `looks right`
