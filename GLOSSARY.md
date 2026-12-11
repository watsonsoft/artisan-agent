# Artisan Agent

A reusable way of delivering software projects where agents do most of the delivery and people set the guardrails and supply product and engineering taste.

## Language

### The product

**Artisan Agent**:
The product's name: a Claude Code plugin (`artisan-agent`) and project template. Inside the skills, "workflow" is never a technical term.
_Avoid_: watsonsoft (former name), workflow (as a technical term), factory

**Pipeline**:
The end-to-end path work takes, from a request to merged code and the lessons kept from it.
_Avoid_: workflow, process

**Route**:
One of the four ways work enters the pipeline: Effort, Feature, Small change or Bug, chosen by how clear and how big the work is.
_Avoid_: lane, track

**Cockpit**:
Agent Development Cockpit, a separate product in its own repo: an optional cmux layout that makes the pipeline faster to drive from the terminal. The pipeline never depends on it.
_Avoid_: dashboard, UI

### People

**Artisan**:
A person building on a product, in any role such as designer, engineer or product manager, who instils taste in how its problems are solved. A project can have several Artisans, each holding some of its roles.
_Avoid_: user, human orchestrator, owner (as a role), craftsman

**Individual home**:
The Artisan's own store, outside any project, for what follows them between projects: their individual standards, their motivation for each product, and their satisfaction record. Set up once per machine.
_Avoid_: personal config, dotfiles

**Motivation**:
An Artisan's personal reason for caring about a product they work on: their own connection to it, separate from the product's purpose. One per product, kept in their individual home and private unless they choose to share it.
_Avoid_: purpose, mission (those belong to the product, not the Artisan)

**Focus**:
One of the three things an Artisan's attention is for: understanding the problem, finding the best solution, or improving the pipeline. Every human step serves one.
_Avoid_: priority, concern

**Chore**:
Something that takes the Artisan's time without serving a focus, such as confirming, relaying or retyping. A chore is automated or removed.
_Avoid_: toil, admin

**Job**:
A recurring piece of human judgement the pipeline needs done, phrased as an outcome, such as "decide what's in scope" or "approve how work is sliced".
_Avoid_: task, duty

**Role**:
A bundle of jobs that one Artisan holds. A role is never a job title.
_Avoid_: persona, position

**Product role**:
The role holding the jobs about what to build and why, including design.

**Engineering role**:
The role holding the jobs about how it's built, including QA.

**Lane**:
A strand of agent work in the pipeline, such as planning or triage. A lane is not a person or a role.
_Avoid_: swimlane (except when describing the diagram)

### Who acts at each step

**Human-led step**:
A step only a person can do, because it needs their judgement. Drawn red.
_Avoid_: manual step, red box (except when describing the diagram)

**Approved step**:
A step an agent leads and a person approves before its result counts. Drawn blue.
_Avoid_: reviewed step, blue box

**Autonomous step**:
A step an agent completes with no person involved. Drawn black.
_Avoid_: automatic step, black box

### Sessions and agents

**Chat**:
An interactive session an Artisan talks to. There are two: the Decision chat and the Run chat.
_Avoid_: session (except in Claude Code's technical sense), console

**Decision chat**:
The chat where decisions are researched and made: triage, grilling, specs and open decisions. It is kept apart so the Artisan can decide while a run goes on, and so neither chat's context crowds out the other's.
_Avoid_: Product chat (former name)

**Run chat**:
The chat that plans and drives runs, answers gates and cuts releases.
_Avoid_: Engineering chat (former name)

**Orchestrator**:
A fresh headless session that runs one wave of a run: it dispatches workers, merges their work and records the run's state, then exits.
_Avoid_: wave runner, dispatcher, scheduler

**Worker**:
A headless session that implements one ticket in its own worktree.
_Avoid_: agent (when a worker is meant), implementer

**Verifier**:
A short-lived session that checks one ticket's changes against its acceptance criteria.
_Avoid_: reviewer

**Doorbell**:
A message from one chat to the other that only names an issue to look at, and carries no content.
_Avoid_: notification, ping

### Planning and running

**Plan**:
A chunk of tickets the Artisan has approved to run together.
_Avoid_: batch (bare), milestone, sprint

**Run**:
One execution of the pipeline's build stage over a defined set of work: one or more plans, individual tickets, or a mix.
_Avoid_: session, job, execution

**Wave**:
A set of tickets dispatched together within a run, none of which depends on another in the same wave.
_Avoid_: round, phase

**Merge batch**:
The tickets ready to merge at once that the merge gate gates together with one CI run on their combined branch; on red, it is split in half until the culprit is found.
_Avoid_: batch (bare), merge train, merge queue

**Urgent ticket**:
A ticket the Artisan marks to join the current run and start at once, ahead of the queue.
_Avoid_: hotfix, quick fix

**Human check**:
A `ready-for-human` ticket that verifies an agent ticket's result by hand: in game, by eye, on a real device, or with outside access. The agent ticket natively blocks it, and its title (`Human check: <what> (#<agent ticket>)`) and body marker (`<!-- artisan-agent:human-check-for #<n> -->`) mark it. The agent ticket's acceptance criteria keep only what an agent can show. A Human check is not a hands-on ticket: on a hands-on ticket the Artisan builds the work, while a Human check verifies work an agent built.
_Avoid_: hand check, manual AC, in-game criterion

**Backlog review**:
The Artisan's periodic sort of open tickets into the next plan, closed, or left open. Deferred tickets come back here.
_Avoid_: sweep (a chat's regular check of runs and gates), grooming

**Finding**:
A fact a worker turns up during a run that may matter to other work.
_Avoid_: discovery, note

**Open decision**:
A critical decision an execution agent may not make alone, because any answer it could give would leave the feature incomplete or misaligned, invent user-facing behaviour, or need an ADR. Every other decision is the execution agent's judgement. The Decision chat makes it.
_Avoid_: requirement gap, ambiguity, unclear requirement

**State file**:
The record of a run's plan, progress and evidence that lets any fresh session carry the run on.
_Avoid_: checkpoint, memory

**Integration branch**:
The branch a run merges each finished ticket into, kept apart from `main` until the end gate approves the run's PRs.
_Avoid_: staging branch, run branch

**Integration worktree**:
The run's own checkout of its integration branch, where merges and the full suite run, so no session changes the main checkout.
_Avoid_: merge worktree

**Merge gate**:
The full suite after each merge into the integration branch: green keeps the merge, red undoes it and blocks the ticket. It runs locally in the integration worktree, or on CI, where the project's gate workflow runs on the merge commit itself. A project that records a gate workflow gates on CI unless the project or the machine says otherwise; one that records none gates locally. On CI only a failed or hung suite is red; a run CI never judged (unreachable, slow, cancelled) parks the run instead and leaves the ticket unblocked. Either way it runs detached from the orchestrator's call, which waits on it at most a minute; the orchestrator then waits for its result in one long wait, so a cut-off call never cuts the gate off.
_Avoid_: post-merge check, CI check

**Merge-gate criterion**:
An acceptance criterion only the merge gate can check, such as "CI is green on the PR" or "the run's merge gate is green". The verifier marks it `gate` and doesn't judge it; the ticket's merge gate does: green ticks it with the met ones, red undoes the merge and blocks the ticket. A criterion about a script that runs CI is not one; the verifier judges that.
_Avoid_: CI criterion, deferred criterion

**Unmeetable criterion**:
An acceptance criterion a worker says no worker could meet in this environment, such as one needing recorded fixtures that don't exist or outside access the run lacks. "Hard" or "ran out of time" never makes one. When the verifier agrees, the ticket uses no further attempt and is blocked, and its unmeetable gate opens. The gate is an exception gate: the Artisan chooses among its options, such as splitting the criterion into a Human check.
_Avoid_: impossible criterion, unreachable criterion

**Unmeetable gate**:
The exception gate that opens on a ticket whose unmeetable criterion the verifier agreed with. Its body lists each criterion with the worker's and the verifier's reasons, beside its choices.
_Avoid_: blocked gate

**Wave digest**:
What the Artisan sees after each wave: each ticket's status and verdict, what it cost against its estimate, and what runs next.
_Avoid_: wave report, wave summary

**Run digest**:
Where an open run stands, read first by any chat that picks the run up, after compaction, on resume or in a new session.
_Avoid_: run summary (that's the end-of-run report)

**Budget**:
A run's spending limit in estimated dollars: the approved estimate plus the overrun allowance (25% by default). Only the Artisan raises it, at the overrun gate.
_Avoid_: cap (that's one ticket's limit), quota

**Overrun gate**:
The exception gate a run hits when its projected spend crosses the budget. It holds new dispatch, never work in flight, and offers three choices: raise the budget, cut scope or stop. It is a defer-only gate: the Artisan picks one, and it's reviewed again at the end gate.
_Avoid_: budget alert, cost gate

**Plan-window guard**:
The check before every dispatch that the Artisan's claude.ai plan has room in its five-hour and seven-day usage windows. When a window is near its limit, or its reading is unknown or stale, the guard parks the run instead of letting work be cut off midway. An account with no plan windows (overage billing only, or an API key), seen by the workers' own rate-limit events, is let through: the budget limits its spend.
_Avoid_: rate limiter, usage check

**Park**:
To hold a run's new dispatch while work in flight carries on, until something outside the run changes: the Artisan finishes a hands-on ticket, reviews come back, plan usage resets, or CI is back for a merge gate that got no verdict. A parked run is waiting, not stuck; `wave.sh status` says `next: parked` and why.
_Avoid_: pause, suspend, halt (that stops the run)

### Judgement

**Taste**:
A person's product or engineering judgement on a choice where several answers would work.
_Avoid_: preference, style

**Guardrail**:
A standing rule that limits what agents may do, usually capturing a past decision of taste. It holds at one of three levels: team, product or individual.
_Avoid_: policy, constraint

**Team guardrail**:
A guardrail for everyone who works together, across all their products.

**Agent standards repo**:
The repo that holds a team's standards and defaults, read by every product of that team: coding, design and voice standards, the check categories and tool picks, team config defaults and starter CI workflows. Each team names its own copy.
_Avoid_: team guardrails repo, team standards repo

**Waiver**:
A product's recorded, reasoned exception to a team standard, such as skipping a check category its platform can't run.
_Avoid_: opt-out, exemption

**Product guardrail**:
A guardrail for one product and its repo.

**Individual guardrail**:
A guardrail carrying one Artisan's taste, which follows them into every project they work on.

**Move**:
A change to a guardrail's strictness: a tightening, which a person can make at any time, or a loosening, made only at a retro with the evidence shown. Agents propose moves; only a person makes one. Each move is recorded with its evidence and who made it.
_Avoid_: relaxing, adjustment

**Scope floor**:
The rule that anything adding scope is never autonomous. It is a guardrail that never loosens.
_Avoid_: scope guard

**Defer-only gate**:
A gate the Artisan can defer but never approve away or bypass, such as the overrun gate. Like the scope floor, it never loosens; its guardrail record is marked `defer_only`.
_Avoid_: hard gate

**Guardrail health**:
The retro's view of every guardrail in force: whether it fired, was bypassed (and why) or never fired, and the loosen and tighten evidence that adds up to a proposed move. A guardrail fires when it makes something happen: a gate opens because of it, or a verifier fails a criterion because of it. A bug traced to a guardrail's area is tighten evidence wherever the Artisan found it: caught at any review gate, though it never shipped, or confirmed at the retro after shipping.
_Avoid_: guardrail metrics, guardrail report

**Spot-check**:
A retro question about a decision a worker made alone that no gate showed: would the Artisan have decided differently? "Differently" is tighten evidence.
_Avoid_: sample review, audit (alone)

**Backstop**:
The retro's audit for work that reached `main` outside the pipeline: direct commits, merges with no PR or run, PRs no run opened, and tickets closed outside a run.
_Avoid_: bypass check

**Individual standards**:
The Artisan's written taste that applies in every project: their individual guardrails, what should always come back to them, and how the pipeline speaks to them. Kept in their individual home.
_Avoid_: personal standards, preferences

**Voice standards**:
How agents write any prose a person reads: chat, tickets, specs, plans, comments, PR bodies, commit messages, ADRs, glossary entries, decision cards and evidence records. Held at the team, product and individual levels, and seeded with plain-language rules against AI filler. Code, code comments and briefs written for agents are outside them.
_Avoid_: voicing preferences, tone guide, style guide

**Design standards**:
A product's design conventions for its users: its personas, where its design system lives, the UX patterns it follows and avoids, its accessibility floor, and the design choices that must come back to an Artisan. Held at the team, product and individual levels; the product level wins, then team, then individual. They point to the design system rather than copying it.
_Avoid_: style guide, brand guide, design conventions

**User journey**:
The ordered path one kind of person who uses a product takes through it, from arriving to getting what they came for: at each step, their goal, what they do and see, and where they go next. A product has several, and every feature has to find its place in one. "User" here means a person using the product being built, such as a player; the Artisan is never called a user.
_Avoid_: customer journey, user flow, funnel

**Persona**:
One kind of person who uses a product, named by why they come to it. Each user journey belongs to one persona, and a persona can have several. A product's personas are kept in its design standards.
_Avoid_: actor, user type, audience

**Design stage**:
The pipeline step that designs a change to the experience before it is specified. It takes the user journeys the change touches, the design standards and screenshots of those steps as they are on main, and hands spec writing a design package, whatever design tool is used inside it.
_Avoid_: design phase, UX step

**Design package**:
What the design stage hands to spec writing: the journey diff on the feature branch, a screenshot of each journey step that changes (from the prototype or a high-fidelity design; for a CLI, a terminal transcript of the command and its output), a link to the prototype when one was built, and the design tool's file link when one was used. A functional prototype is recommended when a step's behaviour changes, and high-fidelity design is optional; the designer may skip either.
_Avoid_: handoff bundle, mockups, design deliverable

**Area**:
A named part of a project, defined by its paths, that guardrails and gates can apply to separately. A ticket belongs to every area it touches, and the strictest setting wins.
_Avoid_: module, zone

**Check**:
An automated test of the work, such as a test suite, typecheck or lint, which must be shown to fail before anyone trusts it.
_Avoid_: gate (for automated checks)

**Test selection**:
The tests a change runs in place of the full suite, at hand-in or at a merge gate: the tests that name what it changed, the guard tests, and those an independent judge adds for indirect effects.
_Avoid_: affected tests, partial suite

**Change risk**:
How far a change reaches, judged low, medium or high; it decides whether its test selection may stand in for the full suite. A path's floor can raise it, never lower it.
_Avoid_: risk tier, risk level (beside risk gate)

**Capability**:
A thing a machine has that a check can need: its detected OS (`macos`, `linux`, `windows`) or a name declared in `host.json` at machine setup, such as `docker` or `ksp`. A check whose `needs` this machine lacks runs on CI. `ci` is never a machine's capability, and a CI provider has provider features, not capabilities.
_Avoid_: feature, trait, requirement, tag, label (for what a machine has)

**Provider feature**:
An optional operation a CI provider's adapter may offer beyond the required run operations: rerun only the failed work, a structured test report, infrastructure and runner-shortage signals, an API budget. A provider without one gives slower or blunter verdicts, never wrong ones. The adapter's `capabilities` operation reports which it has; the operation keeps that name.
_Avoid_: capability, optional capability (for a CI provider's)

**CI provider**:
The system that runs a project's checks away from the Artisan's machines, such as GitHub Actions or Jenkins. Build tools a check calls (Gradle, Maven, npm) are not CI providers.
_Avoid_: CI pipeline, pipeline (for a CI system), CI gate

**Gate workflow**:
The CI definition the merge gate starts on a merge commit: a GitHub Actions workflow file, a Jenkins job or a GitLab CI config. One per project, run by the project's CI provider.
_Avoid_: gate pipeline, gate job

**Suite host**:
A machine a worker sends its full suite to before hand-in, set per machine. With none, the worker's full suite runs on CI on its branch when the project has a gate workflow.
_Avoid_: fallback host, home PC

**CI question**:
The one-line question asked when a request is routed, beside the design question: does the change add a component, stack, owned I/O, user journey or deploy target that the architecture sketch lacks? A yes adds the CI work to the request.
_Avoid_: CI check (a check is a test), CI review

**Scheduled check**:
A check that runs on main on a timer rather than at a merge, and files a ticket when it goes red instead of blocking.
_Avoid_: nightly, cron check

**Results ledger**:
A run's record of check results, each keyed by tree, command and environment and written only by the check runner from a fresh checkout, never by an agent. A later stage reuses a green entry for the same key instead of running the check again. The merge gate reuses only results the CI provider confirms.
_Avoid_: cache, check cache

**Architecture sketch**:
A product's components, one row each, with the stack, the I/O it owns, the user journeys it serves and where it deploys. The Artisan corrects it, and it decides which test levels and check categories apply.
_Avoid_: architecture diagram, system map

**Gate**:
A point where the Artisan reviews work before what depends on it continues: a slice, risk, exception or end gate.
_Avoid_: checkpoint, approval step, gate (for automated checks)

**Folded risk gate**:
A risk gate whose ticket nothing still to merge depends on, so it holds nothing: it opens no gate of its own and is shown and answered in the next gate covering its ticket (its slice gate, else the end gate).
_Avoid_: skipped gate, auto-passed gate

**Packet**:
What the Artisan sees at a gate: the decisions agents made, what they were unsure of, and the evidence, framed as problem, solution and verification.
_Avoid_: report, summary

**Evidence**:
For each acceptance criterion, what shows it was met, together with what the agent was unsure of and what the work cost.
_Avoid_: proof, results

**Evidence record**:
A worker's own account of one ticket: its evidence for each acceptance criterion, what it was unsure of and the decisions it made alone. The verifier checks it; it is the worker's claim, not the verdict.
_Avoid_: result file, report

**Evidence contract**:
The verified evidence for one ticket: each acceptance criterion with the verifier's verdict and its evidence. It is posted on the ticket and is what the packet and wave digest are built from.
_Avoid_: verdict file

**Lesson**:
Something a retro keeps from a run so later runs go better.
_Avoid_: learning, takeaway

**Retro**:
The step after every run where agents propose lessons from the run and the Artisan decides which to keep and where they go.
_Avoid_: retrospective (in skills), post-mortem

**Satisfaction record**:
An Artisan's private history of their answers to the satisfaction questions asked at every retro (problem, solution, pipeline and chores), kept with each run's facts. Shared only if the Artisan chooses.
_Avoid_: survey, scores, feedback log
