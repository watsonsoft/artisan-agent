---
name: implement-plan
description: Run a defined set of work to completion — a plan, several plans, individual tickets, a single ticket, or any mix. The Run chat reads the published tickets and their blocking edges, plans a worker for each one (model, brief, expected output), gets the plan approved, then launches a detached headless orchestrator per wave. The orchestrator dispatches workers that each run /artisan-agent:implement in their own worktree, merges their work into the run's integration branch, runs the suite and closes the tickets; the chat reports each wave and files findings for triage. Use this whenever the Artisan wants tickets built — "run this ticket", "work the backlog", "run the plan", "implement these tickets", "fan out the tickets", "run them in parallel", "kick this off overnight", "burn down the frontier" — and whenever they ask to orchestrate, dispatch, or parallelize work over one or more issues, even if they do not say the word "ticket". Claude may call it, for example when another pipeline step hands an approved ticket or plan on to be built.
---

# Implement Plan

Run a defined set of work to done: a plan, several plans, individual tickets, a single ticket, or any combination. That set is the run's scope; anything outside it waits.

`/artisan-agent:implement` builds one ticket and ends at the commit and its evidence record. It never closes the ticket or merges, and for a queue that is fatal on its own: the frontier is tickets whose blockers are all **merged**, so if nothing merges, nothing ever unblocks. This skill is the layer above it. It owns the dependency graph, the plan, the dispatch and the reconciliation. It never implements anything itself.

Wherever this skill puts something in front of the Artisan (the plan, a wave digest, a question, the run summary), follow `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md`. Findings tickets, issue comments and wave reports follow the voice standards (`VOICE_STANDARDS.md`; ARTISAN.md rule 7). Wherever it lists tickets, use a markdown table, never a numbered list: one row per ticket, with its number and a short plain description together (such as "#12 (retry failed uploads)"), its wave or blockers, its model, and its expected output or status.

## Two tiers

You are the **Run chat**. You stay light: you hold the plan, show progress, take the Artisan's decisions and start each wave. You never dispatch a worker, merge or close a ticket yourself.

Each wave runs in a fresh headless **orchestrator** that you launch detached and then leave alone. It dispatches the wave's **workers** (one headless `claude -p` per ticket, each running `/artisan-agent:implement` in its own worktree), waits on their files, merges their work into the run's integration branch, runs the full suite after each merge, closes each merged ticket, writes the state file after every event, and exits. Its brief is `references/orchestrator.md`; the mechanics both tiers share are in `references/dispatch.md`.

| Who | Holds the state lock | Does | Learns what happened from |
|---|---|---|---|
| Run chat | between waves | plan step, `wave.sh start`, `wave.sh launch`, reports, decisions, findings for triage | the orchestrator's exit record and result file, and `wave.sh status` (sweep and reconciler) |
| Orchestrator | for its wave | `wave.sh dispatch`, `wait-any.sh`, `sweep.sh`, `wave.sh merge`, `wave.sh close`, `wave.sh report` | result files, exit records, git and the tracker |
| Worker | never | `/artisan-agent:implement` on one ticket in its own worktree | its ticket |

Both the orchestrator and its workers are launched by `${CLAUDE_PLUGIN_ROOT}/scripts/run-ticket.sh`, detached in their own session under `nohup`, never as a tool background command. So neither the 2-hour cap on background commands, nor your turn ending, nor this chat being closed or killed, stops a wave. Nobody reads a transcript: completion is judged from files.

## Preconditions

Stop and tell the Artisan which is missing rather than working around it:

- Tickets are published on the tracker that `docs/agents/issue-tracker.md` describes. If not, route to `/to-tickets` first.
- `/setup-matt-pocock-skills` has run for this repo.
- **No other run holds the run lock.** Before anything else, run `${CLAUDE_PLUGIN_ROOT}/scripts/tidy.sh --pending`, which finishes cleaning up ended runs whose PRs have merged since (tell the Artisan what it kept, and why). Then run `${CLAUDE_PLUGIN_ROOT}/scripts/run-lock.sh check`. Exit 3 means another run holds this repo's lock (it prints the run id and pid): do not start. Leave the request as a `plan` issue (`${CLAUDE_PLUGIN_ROOT}/guard/queue-plan.sh "<request>"`), tell the Artisan which run holds the lock, and stop. A repo has one run at a time; the rule is in `${CLAUDE_PLUGIN_ROOT}/references/main-checkout.md`. Exit 4 means no run holds the lock here, but one may be open on another machine: it prints what it found (an unmerged `run/<id>` branch, a `runs/<id>` snapshot not ended, open `in-run` tickets). Do not start: show the Artisan those lines and stop. Start only if the Artisan says to go ahead anyway, and then run `${CLAUDE_PLUGIN_ROOT}/scripts/run-lock.sh check --override "<who>: <why>"`, which exits 0 and records the override in `.artisan-agent/runs/run-lock-overrides.jsonl`. A line saying the remote or the tracker was not checked is not a refusal: tell the Artisan which one couldn't be read.
- **Leftovers from earlier runs are reported** (once the lock check passes). Run `${CLAUDE_PLUGIN_ROOT}/scripts/leftovers.sh report`. If it says there are none, carry on. If it fails, say why and carry on without a cleanup. Otherwise show the Artisan its table and recommendation as printed, say that a line on stderr saying something was not checked means that part is missing, and end your turn with `Waiting on you: clean up the leftovers? (all, only here, or nothing)`. On the answer run `${CLAUDE_PLUGIN_ROOT}/scripts/leftovers.sh clean`, adding `--remote` only when the Artisan said yes to the deletions on origin and `--also <name>` for each suggestion they named; on a no, run nothing. Show any `kept` line it prints, then carry on with the run.
- **No session edits the main checkout.** You may sit in it, but you change nothing tracked there: the run's files go in its run folder (`.artisan-agent/runs/<run-id>/`, git-ignored), merges happen only in the run's own integration worktree, and workers work in their own worktrees. `${CLAUDE_PLUGIN_ROOT}/references/main-checkout.md` has the rule.
- **On the always-on host, the login outlasts the run.** `wave.sh launch` runs `${CLAUDE_PLUGIN_ROOT}/scripts/login-check.sh` before each wave launch and refuses (exit 15) when the claude.ai login would expire mid-run; tell the Artisan to log in again and `login-check.sh stamp`. To move a run between the host and the laptop (`implement-plan move`), follow `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/host-and-move.md`.
- **A project whose runs live on the host starts there.** Before starting a run, run `${CLAUDE_PLUGIN_ROOT}/scripts/host-notice.sh`; on exit 10 say its one line to the Artisan, offer to start the run on the host, and do not start locally without a yes. Show any `legacy:` line as an offer. Details: `${CLAUDE_PLUGIN_ROOT}/skills/setup/HOST.md`.
- `git worktree` is available, and `jq`, `python3`, `perl` (macOS) and `gh` are on PATH.
- **Every check the workers will report on has been proven capable of failing.** Run each one (test suite, typecheck, lint) against a deliberately broken file in a scratch worktree and confirm a non-zero exit, then throw the worktree away. A check that can't fail turns every worker's evidence into noise for the length of the run, and nothing downstream reveals it: the results all say "clean", the merges all stay green. In one real run, `npm run typecheck` was `tsc --noEmit` against a root `tsconfig.json` with `"files": []`; it compiled an empty program and exited 0, so thirty tickets reported "typecheck clean" and every claim was vacuous. Say in the plan what each check actually covers, and say what the workers can't verify. Checks recorded in `CODING_STANDARDS.md` `## Checks` were proven by setup; this applies to any you fall back to (`${CLAUDE_PLUGIN_ROOT}/references/checks.md`).

## Composition

This skill is Claude-callable, so another pipeline step can hand it work. Dispatch still never happens in this session: an in-session subagent shares its working directory and cannot give a ticket a fresh context window. Each ticket gets its own `claude -p` worker in its own worktree. Agent teams are not used for code.

## Process

**An open run first.** Before step 1, run `${CLAUDE_PLUGIN_ROOT}/scripts/run-digest.sh`. If it prints a digest, a run is open in this repo: open with the digest as printed and carry that run on from step 6; plan nothing new until the Artisan asks. Neither tier ever stops to compact: before each launch, whenever woken and before every message you send, check your context with `${CLAUDE_PLUGIN_ROOT}/scripts/drain.sh chat <run folder> --transcript <this chat's transcript, named by the plugin's start-up line>`, and add the one-line warning (or the one-time fallback ask) it calls for, as `references/context-drain.md` says.

### 1. Read the queue and build the graph

If the Artisan named a plan issue (labelled `plan`), several, or plans mixed with tickets, resolve them to tickets first: `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/plan-issues.md`, using `${CLAUDE_PLUGIN_ROOT}/scripts/resolve-scope.sh`.

Read every ticket body in full, not just titles. Extract for each: its number, title, blockers (native tracker links or the `## Blocked by` body section), acceptance criteria, and the layers it touches.

Compute **waves** by topological level: wave 1 is every ticket with no open blockers, wave 2 is everything unblocked once wave 1 merges, and so on. Tickets within a wave run in parallel; waves run in series. The waves are a forecast: each orchestrator recomputes the frontier from the tracker and git.

If the graph has a cycle, stop and show it: it is a planning bug to fix, not something to route around.

Watch for the expand–contract shape. Migrate batches from a wide refactor look independent but often touch overlapping call sites; when two tickets in a wave name the same package or directory, put them in separate waves and say why.

### 2. Design a worker per ticket

Each ticket gets its own worker spec, designed from the ticket body, not a template.

**Model.** Implementation mostly follows context and tolerates a cheaper model; the expensive reasoning happened during grilling. Default every ticket to the mid tier and escalate deliberately: when the ticket introduces a new seam or module boundary, is the first tracer bullet through a layer that doesn't exist yet, changes domain vocabulary or an ADR, or has acceptance criteria that read as judgement rather than behaviour. Use the fast tier only for mechanical migrate batches. Map tiers to model ids once, in the plan.

**Expected size.** Input tokens, output tokens and minutes, judged from the body: how much it reads, how much it writes, how many layers it touches. With no history these make the estimate, so size each ticket on its own; there are no per-tier defaults. A tiny ticket's estimate is raised to its model's minimum (`minimum_estimates`, shown in the approval as "minimum for <model>"; see Estimates in `${CLAUDE_PLUGIN_ROOT}/scripts/README.md`).

**Brief.** Under a paragraph: the seams to test at if the ticket names them, and any `GLOSSARY.md` vocabulary or ADRs it must respect. `wave.sh dispatch` and `verify.sh start` add the ADRs that govern the ticket themselves (`adr-check.sh govern`, read from `docs/adr` at that moment, so an ADR written after the plan counts), so name an ADR here only when the ticket touches it in a way its text and expected files don't show. The ticket is the spec; don't copy it into the brief.

**Expected files.** The paths the ticket will touch (`expected_files` in the draft); they set how wide each wave can be (`references/parallel-waves.md`).

**Journey steps.** A ticket with a `Steps:` line changes those journey steps: copy them into its `steps` in the draft, as `to-plan.sh graph` reads them (#333). The worker's brief then names the ticket's built-screenshot criterion, and the judge requires a built screenshot of each step in the run folder.

**Expected output.** What "done" looks like for this ticket in one or two lines, from its acceptance criteria. The orchestrator checks the worker's diff against it before merging. If you can't write a concrete one, the ticket is underspecified and goes back to `/to-tickets`.

### 3. Get the plan approved

Open with the ADR and guardrail check, as `${CLAUDE_PLUGIN_ROOT}/references/adr-check.md` describes it: it is part of this approval, and it is run here when the route skipped `/artisan-agent:to-plan` (a Small change, a Bug, or a Feature without chunks), including a one-ticket run. It also holds the ADR adjustment loop.

**If the run lock is held** (the precondition's `run-lock.sh check` exited 3) the plan waits as a `plan` issue, and the Artisan's approval of this envelope is recorded on it with `${CLAUDE_PLUGIN_ROOT}/scripts/chats.sh approve-envelope --repo <owner/name> <plan issue>`; a plan that starts at once never calls it. When a sweep later prints `ACTION start-plan <issue> envelope-approved`, don't ask for the approval again. After queuing the plan, ring the doorbell as step 7 says (look up the other chat; message the plan number only when exactly one live session has the name; else say you couldn't ring). See `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/labels-and-envelope.md`.

The plan step sets the run's envelope in one approval: scope, waves, a model per ticket, the estimate per ticket and in total, Max Agents, gates and every config number. Proposing the waves is yours (job 11); the rest is the Artisan's to approve or change.

1. **Write the draft** as JSON in the run folder (`$(${CLAUDE_PLUGIN_ROOT}/scripts/state.sh run-dir <run-id>)/draft.json`): `run_id`, `repo` (`owner/name` on the tracker, as `docs/agents/issue-tracker.md` names it), `integration_branch` (`run/<run-id>`), `scope` (exactly the defined set of work), `plans` and `spec` (copied from `resolve-scope.sh`'s output when it ran; they name the orchestrator sessions), `waves`, `gates`, `suite_command` (leave it out to run the project's recorded checks; with none recorded, name the suite you found and add `suite_found`, where you found it; `${CLAUDE_PLUGIN_ROOT}/references/checks.md`), and per ticket `title`, `model`, `ci: true` for a CI ticket (the owner's rule: CI work goes first; `plan.sh build` then sets each ticket's `priority` from scope order, CI tickets ahead, so the wave picker follows the approved order and not ticket number; list `scope` in plan order), `blocked_by` (copied from that ticket's `blocked_by` in `resolve-scope.sh`'s output, `[]` for none; `plan.sh build` refuses a ticket without it), `acceptance` (its acceptance criteria, as written), `expected_output` and `expected` (`input_tokens`, `output_tokens`, `minutes`). Shape and rules: `${CLAUDE_PLUGIN_ROOT}/scripts/README.md`, "Config and the plan step".
   **Check every ticket against criterion 8 as you write it** (`${CLAUDE_PLUGIN_ROOT}/references/open-decisions.md`): an open decision is one where any answer a worker could give would leave the feature incomplete or misaligned, invent user-facing behaviour or settle something that needs an ADR. When in doubt, it isn't one. Record each you can name the case and harm of in the draft's `open_decisions`: `[{ticket, case, harm, recommendation}]`, one recommendation and no research (researching it is the Decision chat's work).
2. **Hands-on ticket.** Suggest at most one, off the critical path, with its focus; a critical-path pick shows its delay before the Artisan confirms: `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/hands-on.md`.
3. **Propose the gates, then build the plan.** First `${CLAUDE_PLUGIN_ROOT}/scripts/gate-plan.sh propose <draft.json>`: it writes the draft's `gates` and prints their table. Then `${CLAUDE_PLUGIN_ROOT}/scripts/plan.sh build --draft <draft.json> > <run folder>/plan.json`, which copies those gates into the plan (#732). It reads the project config (`.artisan-agent/config.yml`), estimates each ticket in estimated dollars and sets each ticket's caps, the total and the budget.
4. **Show it:** `${CLAUDE_PLUGIN_ROOT}/scripts/plan.sh render <plan.json>`, as printed: a table per wave with each ticket's number and description, wave, model, estimate and expected output, a table of each wave's orchestrator (turn limit, estimate and dollar cap), then every number the run uses. Underneath, add your tier mapping, the suite command, and what each check actually covers (from the preconditions). Then the gates: show the table `propose` printed (`${CLAUDE_PLUGIN_ROOT}/scripts/gate-plan.sh render <draft.json>` prints it again). The Artisan moves or removes slice, risk and end gates, never exception gates (`${CLAUDE_PLUGIN_ROOT}/references/end-gate.md`, "Gate placement"). Each `gate-plan.sh move`, `remove` or `keep` changes only the draft, so rebuild the plan after it, as in step 5: the plan approved carries the gates shown.
5. **Iterate until approved.** An open decision (`open_decision_flags`, first under "Needs your attention") blocks approval. Recommend filing it for the Decision chat: `${CLAUDE_PLUGIN_ROOT}/scripts/plan.sh drop --draft <draft.json> <ticket>` files each open decision on the ticket and its dependents through `questions.sh` (raised at the plan step, with no run) and takes them all out of the draft's scope; then rebuild. Only with the Artisan's reason, keep it in instead: rebuild with `--override-open-decision <ticket> --why "<reason>"`. A criterion `plan.sh build` flags as needing a person (`human_check_flags`, under "Needs your attention" in the render) blocks approval: recommend splitting it into a Human check (`${CLAUDE_PLUGIN_ROOT}/scripts/to-plan.sh split-human-check`) or, with the Artisan's reason, rebuild with `--override-human-check <ticket> "<criterion>" --why "<reason>"` (`${CLAUDE_PLUGIN_ROOT}/references/human-checks.md`). A criterion it flags as needing CI, a PR or the full suite (`merge_gate_flags`, under "Already checked by the merge gate") blocks approval too: recommend dropping it from the ticket, offer rewording it to "CI is green" (then rebuild), or, with the Artisan's reason, rebuild with `--override-merge-gate <ticket> "<criterion>" --why "<reason>"` (same file, "Merge-gate flags"). Two warnings that don't block approval (#424): `running_app_flags` (a criterion with a phrase from the config's `running_app_phrases`, a value only the running app gives) and `undeclared_dependency_flags` (a criterion citing another ticket of the plan the ticket isn't blocked by): recommend splitting the first into a Human check or rewording it, and adding the `blocked_by` edge for the second. A change to the scope, waves, a model or an expected size goes into the draft; a number the Artisan overrides for this run is a `--set key=value` on the build (for example `--set max_agents=3`). Rebuild and show it again. Each time you show it and wait for approval, end your turn with the `Waiting on you:` line (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"), for example `Waiting on you: approve the run envelope for plan #347`. Never edit `config.yml` for an override: it holds the project's numbers, and changing them for good is job 23, by PR.
6. **Start the run:** `${CLAUDE_PLUGIN_ROOT}/scripts/state.sh init <run folder> <plan.json>`. From here the run's numbers come from the state file's `plan.config`; a number overridden mid-run goes through `state.sh override`. When the Artisan asks to change a ticket's expected files or the run's gates mid-run, offer `state.sh set-plan <run folder> <ticket> expected_files <paths...>` or `state.sh set-plan <run folder> gates '<gates-json>'` (#700); never edit `state.json` by hand.
   Then, once, before the first wave launches: `${CLAUDE_PLUGIN_ROOT}/scripts/chats.sh label-run --repo <owner/name> <run folder>` labels every in-scope ticket `in-run` with one run comment. Details, and the approval recorded when the run can't start at once: `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/labels-and-envelope.md`.

The approved scope is the run's scope, exactly: `state.sh dispatch` and `run-ticket.sh` refuse any ticket outside it (exit 4), and `run-ticket.sh` refuses to launch anything into a run folder with no state file. A ticket that should join gets its own plan step and approval first. Review capacity comes from Max Agents and the gates the Artisan approved; never size waves by guessing what the Artisan can review. Dispatch nothing before approval.

### 4. Take the lock and start the integration branch

1. **Hold the run.** Your session's process is the long-lived pid that holds the state lock between waves. In every Bash call that runs a run script, set `ARTISAN_WRITER_PID=$(ps -o ppid= -p $$ | tr -d ' ')` (the tool shell's parent is this session), and take the lock once: `ARTISAN_WRITER_PID=… ${CLAUDE_PLUGIN_ROOT}/scripts/state.sh lock <run folder> "$ARTISAN_WRITER_PID"`. While you hold it, `run-lock.sh check` refuses a second run in this repo.
2. **Start the integration branch:** `${CLAUDE_PLUGIN_ROOT}/scripts/wave.sh start <run folder>`. It creates `run/<run-id>` from the main checkout's branch and checks it out in the run's own integration worktree, `<repo>-wt/run-<run-id>`, beside the repo. Every merge in this run happens there; the main checkout is never touched. The run's `worktree_setup` runs there first (#252); exit 6 is that setup failing, with its stderr tail, and leaves no worktree: fix the command (`state.sh override <run folder> worktree_setup '<command>'`) and run start again.

### 5. Launch a wave and yield

`ARTISAN_WRITER_PID=… ${CLAUDE_PLUGIN_ROOT}/scripts/wave.sh launch <run folder>` launches the next wave's orchestrator, detached, in the integration worktree, with `references/orchestrator.md` as its brief. It hands the state lock to the orchestrator for the wave and prints `orchestrator-w<wave> <attempt> <pid>`, then, on stderr, the step that comes next: `next: start wave.sh wait <run folder> as a background task, then end the turn`. Launching also reads the guardrail levels afresh and records their commits for the wave; the rules are in `${CLAUDE_PLUGIN_ROOT}/references/guardrails.md`, and the packet's guardrails table comes from `scripts/guardrails.sh table --run-dir <run folder>`.

On every wake, also run `${CLAUDE_PLUGIN_ROOT}/scripts/tidy.sh --pending`.

Then start `ARTISAN_WRITER_PID=… ${CLAUDE_PLUGIN_ROOT}/scripts/wave.sh wait <run folder>` as a **background** Bash task (`run_in_background`), so the orchestrator's exit wakes you: it returns as soon as the orchestrator has ended, however it ended (exit 3 after about 110 minutes with it still running: start it again). It also returns, the orchestrator still running, at a red merge gate and once a finding or question has been logged (batched, each once; `references/findings.md`, "Reaching the Artisan mid-wave"). While it waits it keeps its pid in the run folder's `waiter.pid`, so `wave.sh status` and the run digest can tell when nothing is waiting on a running orchestrator. The orchestrator itself stays detached; only this wait is a background task. Tell the Artisan in two or three lines what is running and that you'll report when the wave ends, and **end your turn**. Don't poll, sleep or start a monitor beside that wait: the wave runs without you, and a chat that waits spends its context on nothing.

### 6. When you're woken: check, report, carry on

You learn what happened from files alone. Whenever you are woken (the Artisan writes, the `wave.sh wait` task ends, a task notification or `notify_when_idle` notice arrives, or the session resumes), run:

```bash
ARTISAN_WRITER_PID=… ${CLAUDE_PLUGIN_ROOT}/scripts/wave.sh status <run folder>
```

Every wave report lists the tickets filed during the wave, number and title (see step 7).

**Findings first.** When the wait returned `finding from …` or `question from …` lines, relay each to the Artisan in one line before anything else, whatever `next:` says: who found it, its title and why, a question naming its ticket for the Decision chat. Ask the Artisan nothing about it: relaying pauses nothing, and the wave carries on.

The first line is the orchestrator's state from its exit record (`running`, `completed`, or `failed`/`not-completed` with a reason), the second is what to do next, then a ticket table. Once the orchestrator has ended, `status` takes the lock back for you and runs the reconciler (git, the sweep, the tracker) before printing. Notices are a convenience that may wake you sooner; nothing depends on them, and messaging can be off entirely.

| `next:` | Do |
|---|---|
| `wait` | The wave is still running. Say so in one line, with the table if asked, start the wait again as in step 5 when it returned for a finding or a gate, and end your turn. |
| `wait (no waiter running: …)` | The wave is still running and no `wave.sh wait` waits on it, so its end would wake no one (after a compaction, a resume or a plugin update mid-run). Start the wait as in step 5, as a background task, say so in one line, and end your turn. |
| `launch` | Show the wave digest (below), then launch the next wave (step 5) without asking: the Artisan approved the plan. An `orchestrator-restart:` line under `next:` means the orchestrator exited without finishing its wave and is restarted automatically (below): say so in one line and launch the same way, with no decision and no notification. |
| `halted` | A whole wave failed and the run stopped (`references/parallel-waves.md`). Report it with the decisions waiting, each with your recommendation, and wait for the Artisan; `wave.sh launch --resume` only on their say-so. Then end your turn with the `Waiting on you:` line (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"). |
| `decide` | Report the wave with the decisions waiting (the table `status` prints), each with your recommendation, and wait for the Artisan. At every `next: decide`, idle or not, first run `${CLAUDE_PLUGIN_ROOT}/scripts/chats.sh sweep` and send each `notify:` line it prints as a push notification (#701). The sweep prints one per decision the run is parked on (budget, usage reserve, gate, an orchestrator's exit), naming the decision and the answer it needs, and none for a decision an earlier sweep already notified. An `orchestrator-exit:` line under `next:` means the orchestrator exited without finishing its wave (below). Then end your turn with the `Waiting on you:` line naming the most pressing decision and its answer, for example `Waiting on you: decision 3 in run p717-1210, raise, cut or stop the budget` (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"). |
| `parked` | Say why, as `status` prints it (one line per reason). A hands-on ticket the Artisan is building, and work behind it, is all that is left: say which ticket and that the run waits for them; follow `${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/references/hands-on.md`. "Waiting on N reviews": `${CLAUDE_PLUGIN_ROOT}/references/gate-actions.md`. "parked <window>" on plan usage: `${CLAUDE_PLUGIN_ROOT}/references/cost-and-usage.md`. A usage park queues a `usage` decision: sweep and push its `notify:` line as at `decide`. When the run waits on the Artisan (reviews, a hands-on ticket, a usage window only they can lift), end your turn with the `Waiting on you:` line (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"). |
| `blocked` | Nothing is dispatchable but tickets remain (a blocker outside the run, a `ready-for-human` ticket, or the tracker was unreadable). Report it and recommend what unblocks it. When the unblocking is the Artisan's to do, end your turn with the `Waiting on you:` line (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"). |
| `done` | Every ticket in scope is merged or closed: give the run summary (step 8). Open Human checks don't hold it (the `Human checks: N open` line); the end gate settles them. |

**The orchestrator never fails silently.** Its exit is judged once: by its own runner as it exits (#184), or else by `status`. A clean end leaves every ticket the wave dispatched merged, blocked with a decision, parked or requeued with a reason. Anything else is first restarted without a decision (#707): status says `next: launch` with an `orchestrator-restart: <cause> in wave <n> (<tickets>): restart <k> of <cap>` line, the run record logs an `orchestrator-restart` event and the wave report counts them (`restarts`). The cap is `orchestrator_restarts` in the config, default 2 per wave. A park on usage, CI, the base or a review holds the restart (`next: parked`) until it lifts. There is no restart for `unmerged` alone. Past the cap, or for `unmerged`, it queues an `orchestrator-exit` decision, its cause one of `nonzero-exit`, `error_max_turns`, `budget`, `deadline`, `not-completed`, `no-verdict` (a ticket returned or in flight with no verdict) or `unmerged` (verified, not merged), and status says `next: decide` with an `orchestrator-exit: <cause> in wave <n> (<tickets>): …` line. Then, at once, before you report: run `${CLAUDE_PLUGIN_ROOT}/scripts/chats.sh sweep` and send its `notify:` line for the exit as a push notification (it names the cause, the tickets and the answers; a run's decision is notified idle or not). The Artisan answers `resume` (`wave.sh launch --resume`, or `state.sh decide <run folder> <id> resume`: the next orchestrator reconciles and carries the wave on), `retry` (`state.sh decide … retry`: the decision's returned tickets go back to `queued` for fresh workers, no attempt used) or `halt` (`state.sh decide … halt`: the run halts, as above). Until they answer, `wave.sh launch` refuses with 23; never answer it for them.

**The wave digest** is the status table below and the evidence table after it, never a list:

| Ticket | Wave | Model | Status |
|---|---|---|---|
| #12 (retry failed uploads) | 1 | claude-sonnet-5-5 | merged as `a1b2c3d`, closed |
| #13 (billing tab) | 1 | claude-opus-5-5 | blocked: the suite failed after merging |

Under it, one line each for: cost so far against the budget (`.costs`, `.plan.budget_usd`), review remarks not acted on, and what runs next. Then the wave's findings and questions, as printed: `${CLAUDE_PLUGIN_ROOT}/scripts/findings.sh table <run folder> --wave <n>` (each with who found it and what became of it; one line when there were none). Never write "findings: none" without running it.

**Budget and plan usage.** An `overrun` decision (the overrun gate, defer only) or a `parked …` line on plan usage: follow `${CLAUDE_PLUGIN_ROOT}/references/cost-and-usage.md` (`scripts/budget.sh`).

**Review gates.** A waiting `review-gate` decision is a slice gate: show `${CLAUDE_PLUGIN_ROOT}/scripts/gate.sh chat <run folder>` as printed, and act on the Artisan's answer as `${CLAUDE_PLUGIN_ROOT}/references/review-gates.md` says. Its Human checks are answered one by one (pass, fail or later), never by "keep all": `${CLAUDE_PLUGIN_ROOT}/references/human-checks.md`, "In a run". While the gate waits, end your turn with the `Waiting on you:` line (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "Waiting on you"), for example `Waiting on you: slice gate #41 (run 1038)`.

**Gate actions, exception gates and parking.** Approve, redirect, bypass and defer at any gate, the exception gate for a ticket the run gave up on (show `gate-action.sh chat <run folder>`), and `next: parked` with "waiting on N reviews": `${CLAUDE_PLUGIN_ROOT}/references/gate-actions.md`.

Then the evidence table of the digest, as printed: `${CLAUDE_PLUGIN_ROOT}/scripts/evidence.sh digest <run folder>` (a table naming each ticket with its verdict, unsure and decision counts, and cost against its estimate; the contract behind it is in `${CLAUDE_PLUGIN_ROOT}/references/evidence-contract.md`).

### Adding to a running run, steering and urgent tickets

While a run holds the lock, `/implement-plan add <tickets>` and `/implement-plan urgent <ticket>` are let through by the run-start hook to this flow; they are not refused or queued as a separate plan. The rules and calls are in `${CLAUDE_PLUGIN_ROOT}/references/run-levers.md`:

- **Add:** one plan step per added ticket (model, estimate, as in step 2), shown as `lever.sh add`'s one-line approval (model, estimate, new run budget). On the Artisan's yes, `lever.sh add … --expected-files … --approve` (it refuses without expected files, as a planned ticket has them): it joins the next wave ahead of lower-priority tickets.
- **Urgent:** marking a ticket `urgent` is its approval: `lever.sh urgent`. Work out which escalation tests the ticket meets, as the plan step does, and pass them as `--escalation a,b` (names and rules in `${CLAUDE_PLUGIN_ROOT}/references/run-levers.md`); without it the end gate packet says "No escalation tests met". It dispatches at once on the one extra slot, from `main`; ship it through `end-gate.sh urgent-open`, `urgent-approve`, `urgent-cut` and, after the Artisan merges the PR, `urgent-finish`.
- **Steer:** when the Artisan wants to change what a worker is doing, `lever.sh steer <run> <ticket> --note "…"`, then dispatch it again. It is steering, not a failed attempt.

### Design tweaks during a run

When the Artisan asks for a tweak to a design while its run is open, use the paths above; no new path. Tell the two kinds apart by one test: whether a journey step changes (the design question in `/artisan-agent:craft`: does it alter what a persona sees or does at any journey step?). Give your answer and the step that decided it.

- **A look-only tweak** (spacing, colour, type, copy, with every journey step as it was) becomes a **Small change ticket** in the open run: draft it as `/artisan-agent:craft` section 4 does, with checkable acceptance criteria, then add it with `lever.sh add` as above.
- **A journey-changing tweak** (a step added, removed, reordered or changed in what the persona does) is not yours to decide: a change to a user journey is always the Artisan's. File it as an **open decision**, controversy criterion 8: `${CLAUDE_PLUGIN_ROOT}/scripts/questions.sh file --ticket <the ticket whose design it tweaks> --criterion 8 --case invented --harm "<the journey step that changes>" --recommendation "<one>" --non-blocking --raised-by plan --run <run folder>`, as `${CLAUDE_PLUGIN_ROOT}/references/open-decisions.md` says. It goes to the Decision chat; tell the Artisan it is there. Don't draft a ticket for it in the run.

When unsure which kind it is, treat it as journey-changing.

### 7. Findings filed for triage

Each wave report (step 6) also lists the tickets filed during the wave, number and title, so a single chat sees them without a second chat's sweep. A report that arrives while the Artisan is in a grill waits until the grill pauses.

A finding is a fact a worker turned up that may matter to other work (its evidence record's `findings`, logged by the sweep). Between waves, file each finding that names missing work as a new ticket on the tracker, citing the ticket that found it, **off the frontier**: no blocking edges, no wave. File it with `${CLAUDE_PLUGIN_ROOT}/scripts/tracker.sh new-issue --kind finding --from <ticket> [--field NAME=VALUE]... -- --title … --body-file <file> --label needs-triage` (the body as a file, never an argument), never `gh issue create`, so a project with a board gets it there (`${CLAUDE_PLUGIN_ROOT}/references/tracker-board.md`); a `--field` for each of the finding's own `fields`. **Doorbell.** When a second chat exists, after filing a finding or queuing a plan, look up the Decision chat by its name and message the ticket or plan number only when exactly one live session has that name; otherwise say in one line that you couldn't ring (`${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`, "The doorbell"). With one chat, list the ticket in the report instead. Then run `/artisan-agent:triage` on it before it can join any run. A ticket a worker invented mid-run hasn't been grilled, sized or checked, and an untriaged finding entering the dispatch queue is how one worker's guess becomes three more workers' work. Only once triage admits it does it get edges, and it joins a run only through its own plan step and approval. If that changes the waves, show what moved before continuing.

Questions a worker filed for triage are not findings to file again: `${CLAUDE_PLUGIN_ROOT}/references/worker-questions.md` says how a blocked ticket waits on its question while the wave carries on, how `questions.sh sync` (run it whenever `wave.sh status` says `decide`, and between waves) redispatches it with the answer, and the "pull from the run or carry on" ask when triage defers one.

### 8. The run summary

When `status` says `done`, or the run halts, report:

| Ticket | Wave | Model | Outcome |
|---|---|---|---|
| #12 (retry failed uploads) | 1 | claude-sonnet-5-5 | merged, closed |
| #14 (export CSV) | 2 | claude-sonnet-5-5 | blocked: merge conflict in `export.py`; branch `agent/14` kept |

Blocked tickets and unmerged branches go at the top of the table, not buried: the value of an unattended run is knowing exactly where it stopped. Below the table: the tickets filed during the run (a second table: ticket number and title, from ticket, triage outcome; the chat then offers triage), review remarks not acted on (count, by ticket), cost against the budget, the merge gate table `end-gate.sh finish` printed (what the merge gates cost and how long gates waited on the Artisan), and the integration branch ready for its PR to `main`. Release the state lock (`state.sh unlock <run folder> "$ARTISAN_WRITER_PID"`) once the run has ended.

Before the summary, when `status` says `done`, run the end gate and cut the PRs to `main` (`${CLAUDE_PLUGIN_ROOT}/scripts/end-gate.sh`; `${CLAUDE_PLUGIN_ROOT}/references/end-gate.md`): it lists every deferred gate and carried card, the PRs follow the `pr-boundaries` guardrail, and `end-gate.sh finish` takes the `in-run` labels off.

Then every run gets its retro: `/artisan-agent:retro` (`${CLAUDE_PLUGIN_ROOT}/skills/retro/SKILL.md`).

## Failure handling

- **A worker fails or runs out of time.** The sweep counts the failed attempt; the orchestrator dispatches it once more with the failure evidence (two attempts in all by default), then it is blocked with a decision for the Artisan.
- **A worker reports success but the diff misses the expected output.** The orchestrator blocks it rather than merging. A result file is a claim; the merge is the fact.
- **A merge conflicts or the suite goes red after a merge.** `wave.sh merge` undoes the merge, blocks the ticket and queues a decision; the branch and worktree stay for inspection. A red merge gate on CI is a failed attempt instead: the ticket is retried with the failing tests in its notes, and blocked only after its last attempt.
- **Everything in a wave fails.** When every ticket in a wave ended blocked and none passed verification, the run halts: something upstream is wrong (a bad spec, a broken base, a missing setup step) and the next wave would fail the same way. Report it and wait for the Artisan.
- **A finding invalidates the graph.** Show the Artisan the new graph before the next wave. A silently reshuffled plan is one the Artisan never approved.

## Rules

- One worker, one ticket. Never batch tickets into one worker.
- Dispatch only on merged work. A ticket is dispatchable only when every blocker is merged into the integration branch, never when its worker merely reported `complete`; a blocker and its dependent are never in flight together. `wave.sh dispatch` enforces this.
- Neither tier writes product code. A conflict the orchestrator can't merge comes to the Artisan as a blocked ticket.
- Keep the chat's context small: read the status, result summaries and the tracker; never a worker's or orchestrator's transcript.
- The tracker duties you share with the Decision chat (sweep on the wakes that already happen, never a recurring wake-up; the doorbell when a second chat exists, `in-run` labels with `chats.sh label-run` right after `state.sh init`, plans queued behind the lock, push notifications): `${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`.
