# Review gates: the slice gate and its packet

A **gate** is a point where the Artisan reviews work before what depends on it continues (GLOSSARY.md). This page covers the **slice gate**, the first of the four kinds (slice, risk, exception, end), built in #65. A gate is never triggered by context size, time or ticket count: a slice gate opens when, and only when, every ticket of a slice in the approved plan has merged (a ticket that left the run counts as done, and a slice none of whose tickets merged closes with nothing to review: `references/gate-actions.md`, #164). `${CLAUDE_PLUGIN_ROOT}/scripts/gate.sh` does the work; `scripts/lib/packet.py` renders the packet. Tested in `tests/gate.test.sh`.

Skills cite this file rather than copying it.

A **risk gate** placed on a ticket (an escalation test, or a worker's new-seam card) is opened, held and answered exactly as a slice gate of that one ticket, with kind `risk` and its own title; placement, risk gates and the end gate are `references/end-gate.md` (#71). An urgent ticket gets no risk gate: its own end gate packet names the escalation tests it meets instead. **Small clean runs (#407).** A run with at most `small_run_tickets` tickets in scope (the plan's config, default 3 in `templates/config.yml`, 0 off), in which no attempt has failed, no gate or decision was redirected and no exception gate was raised, doesn't wait on the Artisan at slice and risk gates. When one would open, `gate.sh open` carries it to the end gate instead (the plan must place one not yet opened, and a risk gate kept as its own still opens): no issue, no decision, a `review_gates` entry with `status: "folded"`, `folded_into: "end"` and `carried: true`, and a `gate-folded` event with `carried: true`; `sync` prints `carried <gate> to the end gate`. It holds nothing, so its dependents go ahead. The end gate's packet shows its cards under "## Gates carried to the end gate" (`packet.py folded`), and approving the end gate answers it as it answers a folded risk gate (`answer_folded`). A run that turns unclean opens its later gates as before; those already carried stay at the end gate. The rule is `GATE_CARRY_JQ` in `scripts/lib/gate-lib.sh`; a plan from before #407 has no `small_run_tickets` and keeps its gates. The retro counts the carried gates (`artisan_wait.carried`). Tested in `tests/small-runs.test.sh`.
**Risk gates reviewed after the fact (#705).** A risk gate with tickets in scope waiting on its ticket doesn't hold them by default. When it is due and the plan places an end gate not yet opened, `gate.sh open` folds it into the end gate with `after_the_fact: true` and `built_on` (the waiting tickets), adds no blocker and opens no issue; the `gate-folded` event carries both, and `sync` prints `<gate> reviewed after the fact at the end gate`. Each waiting ticket is dispatched with the gate's cards in its brief, as choices not reviewed yet. The end gate's packet lists the gate under "## Risk gates reviewed after the fact" with the tickets built on it, and `gate.sh change` on one of its cards opens a rework ticket whose body names each of them, under "## Built on the old choice". `blocking_risk_gates: true` in the project config (`templates/config.yml`, default false) makes risk gates open and hold their dependents as before; `gate-plan.sh` records the setting in the draft and its table says which mode the run uses. Exception gates are unchanged. The retro counts these gates and how many were changed (`artisan_wait.after_the_fact`, `after_the_fact_changed`). Tested in `tests/risk-gates.test.sh`, `tests/gate-plan.test.sh` and `tests/retro.test.sh`.

A risk gate whose ticket nothing still to merge depends on folds into its slice gate (or the end gate) instead of opening (#241, `references/end-gate.md`, "Folded risk gates"): the slice gate's packet shows it under "Folded risk gates", and approving the slice gate answers it.

## Slices in the plan

The plan's `gates` lists the slice gates the Artisan approved. A slice gate names its tickets one of three ways:

| Entry | Tickets |
|---|---|
| `{"kind": "slice", "slice": "export", "tickets": ["12", "13"]}` | the ones listed |
| `{"kind": "slice", "slice": "export"}` | every plan ticket whose `slice` is `export` (the `slice` the to-plan graph gives each ticket) |
| `{"kind": "slice", "after": "12"}` | that ticket alone |

Optional: `problem` and `solution` (one line each, for the packet's summary; without them the packet names the slice's tickets and their expected outputs) and `role` (default `Engineering (QA)`: job 13, "Check a finished slice at a review gate"). Gates are numbered by their place in `gates`: the first is `slice-1`. The plan's `checks`, `[{command, covers, proven_to_fail}]`, records the checks the plan step proved capable of failing; the packet shows them.

## The flow

| Step | Who | Call | Effect |
|---|---|---|---|
| From plan approval | reconciler, `wave.sh dispatch` | | a ticket **outside** the slice that depends (through the tracker's native edges) on a ticket **in** it waits until the gate is answered (approved, bypassed, deferred or redirected): off the frontier, refused (5), and shown in `wave.sh status` as `queued: waiting on slice gate <slice>` (`tickets.<t>.gate_waits`) once its blocker has merged. A ticket inside the slice is never held by its own gate and runs in its normal dependency order. `gate_holds(t; d)` in `lib/state-lib.sh` (#170). A gate none of whose tickets merged holds nothing (`gate.sh sync` closes it as empty) |
| The slice's last ticket closes | orchestrator | `wave.sh close` (calls `gate.sh sync`) | the gate opens before anything else dispatches |
| Open | `gate.sh open <run> <gate-id>` | | builds the packet, opens a GitHub issue labelled `review-gate` (no per-kind label; the kind is in the title, `Slice gate: <slice> (run <id>)`); a packet over GitHub's 65,536-character limit continues in the issue's comments, in order, and an open gate issue a crashed call left, found among every open `review-gate` issue, is reused (#209); makes it a native blocker (`dependencies/blocked_by`) of every in-run ticket still to merge that a slice ticket blocks, records the gate, queues a `review-gate` decision; event `gate-opened` |
| Between opening and approval | reconciler, `wave.sh dispatch` | | the dependents stay off the frontier and refused (5); every other ticket carries on. The native edge shows the hold on the tracker; `gate_holds` holds the same tickets from the state file before the gate opens, from plan approval on |
| Report | Run chat | `wave.sh status` (calls `gate.sh sync`) | `next: launch` while the frontier has work (a waiting `review-gate` decision doesn't stop the run, like a risk gate); `next: parked` ("waiting on N reviews", `references/gate-actions.md`) once only gated work is left; a gate that holds a ticket but has no issue yet is named `slice gate <slice> (not open yet)` |
| Show | Run chat | `gate.sh chat <run>` | the compressed packet (below) |
| Answer | Run chat, on the Artisan's word | `gate.sh approve`, `change`, `guardrail` | below |
| Release | next `wave.sh status` | | the closed issue no longer blocks; the dependents are on the frontier for the next wave |

The issue is the durable record: its body is the packet, and every decision made at the gate is posted on it before it closes. A gate the Artisan closes by hand on GitHub is approved at the next `sync`, recorded as by "Artisan (closed on the tracker)", every undecided card kept.

## The packet (variant B)

The issue body, top to bottom:

1. **Header.** The title with the gate kind; a table of the kind, the role needed, the slice's tickets and the tickets blocked.
2. **Summary line.** Counts of decisions (low confidence counted) and uncertainties, then one line each: **Problem**, **Solution**, **Verification** (criteria verified, how many proven by a test or check and how many need the Artisan, whether the suite passed after every merge).
3. **Decision cards**, one per decision a worker of the slice made alone (`tickets.<t>.evidence.decisions`, the cards of `references/evidence-record.md`): question, choice, alternative considered, confidence (`provisional` is low, shown in bold), kind (product taste, engineering taste or engineering), who made it under which job, and the actions keep, change, make it a guardrail (level and reach). Under them, provisional cards from other merged tickets no gate has shown yet (`questions.sh provisional`, `references/worker-questions.md`); every ticket whose cards the packet shows is added to `provisional_shown`.
4. **Uncertainties**: what each worker and verifier was unsure of, numbered from 1 (`packet.py uncertainties`; recorded on the gate as `uncertainties`), so `triage uncertainty <n>` can name one (`references/gate-actions.md`). The chat's compressed view lists them with the same numbers.

**Low confidence is `provisional`.** The decision record keeps two confidences, `firm` and `provisional`; there is no third value. A card is low confidence, and highlighted, when it is `provisional` (or gives none). What a worker was unsure of without deciding anything stays in its evidence record's `unsure` list and is read into the Uncertainties section, not onto a card (#48's question, settled here).
5. **Evidence by criterion**: each criterion `proven` (met, with a test or check) or **needs you** (unmet, or met on judgement alone); the guardrails applied with their versions and the wave's plugin version (`guardrails.sh table`); the checks proven to fail; cost against estimate per ticket and for the slice; each merge with the command that opens its diff. Verification is behaviour, not a line-by-line review: per-diff checks stay with the verifiers.
6. **Journey steps**, when a ticket of the slice changes one (#334): a table of each step's design screenshot beside its built screenshot, with the differences the verifier listed (`scripts/gate-screens.sh`). The built screenshots are committed to the run's `ci/<run-id>-screenshots` branch and linked, so they are attached to the gate issue; a failed upload leaves a note that the file is in the run folder. "Keep all" ticks the matching items of the Human checks (the checks stay open). A slice with no journey-step ticket has no such section.
7. **Human checks**, when the gate has any: one checklist of the open Human checks whose agent ticket is in the slice or that were carried from an earlier gate, with the build to try, answered with `check <n> pass|fail|later` (`references/human-checks.md`, "In a run"). "Keep all" never passes one.
8. **Overall action**: what each answer does.

The packet is built once and kept (`gates/<gate-id>.md`, with the view it was built from), so opening again, after a crash, opens nothing new.

## The chat's compressed view

`gate.sh chat <run> [<issue>]`, for every open gate:

```
Slice gate: export (run r1) #41: 3 decisions (1 low confidence), 2 uncertainties. Blocks #14 (billing tab).

| Card | Ticket | Decision | Confidence |
|---|---|---|---|
| 1 | #12 | Where should CSV export be tested? → to_csv() | **provisional (low)** |

Keep all, or name one to change.
```

## Answers

Answering needs only the choice. Why, confidence, guardrail level, reach and redirect are optional, as in `references/decision-record.md`.

| The Artisan says | Call | Effect |
|---|---|---|
| keep all | `gate.sh approve <run> <issue> [--by NAME] [--why W] [--confidence firm\|provisional]` | every card not yet decided is kept; the decisions are posted on the issue as a table and as JSON; the issue closes; the `review-gate` decision is decided; event `gate-approved`. The dependents dispatch in the next wave |
| change card N to X | `gate.sh change <run> <issue> N "X" [--why W] [--bug]` | a rework ticket (`Rework #<t>: <question>`, labelled `ready-for-agent` and `in-run`, its criterion the new choice) joins the run: in scope, `queued`, the original's model, caps and estimate. Its cost counts against the approved budget, which the change doesn't raise (raising it is the overrun gate's, #72). A repeat after a crash reuses the open rework ticket rather than opening a second. It natively blocks the slice's dependents too, so they wait for the rework as well as the gate. It is a ticket of its own, so it never counts against the original's attempts. Event `rework`. The gate stays open; approving keeps the other cards |
| add card N to a queued rework | `gate.sh bundle <run> <issue> N <rework> "X" [--why W]` | the card is recorded as changed (`outcome: change`, `rework` naming that ticket, `bundled: true`) and its criterion `X, replacing: <was>` is appended to the rework, which must be a queued rework of this run (refused, 6, otherwise). No new ticket opens, and the end gate's kept-cards list leaves the card out (#469). Event `rework`, with `bundled: true`. The gate stays open |
| check N pass, fail or later | `gate.sh check <run> N pass\|fail --why W\|later` | a Human check on the gate: `references/human-checks.md`, "In a run" |
| make card N a guardrail | `gate.sh guardrail <run> <issue> N <team\|product\|individual> <ticket\|area\|everywhere> [--area A]` | the card is kept with `guardrail_level` and `reach`, and a `guardrail` lesson is noted for the retro, where `guardrails.sh tighten` writes it (job 21) |

**A bug.** When the Artisan finds a bug in the card's ticket, the change takes `--bug` ("change 2 to X, a bug"): the same write logs `bug-found` (`ticket`, `areas`, `where: "gate"`, `gate`, `by`), tighten evidence for the ticket's areas at the retro even though it never shipped (`references/guardrail-health.md`). A redirect takes `--bug` too; at a gate with no card to change for it (the end gate, an urgent end gate) `gate.sh bug <run> <ticket> --gate end` logs it.

**For guardrail health.** `change` and `guardrail` log `gate-decision` with `outcome` (`change` or `keep`), `redirect: false` and `areas` (every area of the card's ticket). `approve` ("keep all") logs one `gate-decision` for the gate: `outcome: "keep"`, `redirect: false`, `card: null`, `cards` (the number kept) and `areas` (the union over the kept cards' tickets), not one per card, so a single gate counts once as loosen evidence; a gate the Artisan closes by hand on the tracker logs the same single event at the next `sync`, built by the same filter, with `by: "Artisan (closed on the tracker)"`; syncing again logs nothing more; cards changed earlier keep their own events. A risk gate an area's settings opened (`area:<name>` in its tests) records `guardrails: [{guardrail: "area:<name>", area}]` and logs `guardrail-fired` when it opens.

**What happens to kept cards.** A kept card is posted on the gate's issue, and the gate closes; it comes back once, at the end of the run: approving the end gate files the run's kept-cards ticket, one `needs-triage` ticket listing every card kept at any gate, each once, grouped by area, for the Decision chat to review (`references/end-gate.md`, "The end gate", step 6). A card changed, made a guardrail or sent with `triage` is not on it.

A card is decided once: a second answer on it is refused (6). Redirect, bypass and defer, the optional fields on approve, and answering a deferred gate at the end gate: `references/gate-actions.md` (`gate-action.sh`).

**Every decision recorded at a gate keeps its job and who made it.** A card's decision is the decision record with the card's own `job` (the job it would have been had a person made it), `choice`, `by` (the Artisan), and `card`, `ticket`, `gate`, `outcome` (`keep` or `change`) and `original` (`{choice, by}`: the worker's choice and the worker). The gate's own decision is job 13, `approve the slice`.

**Answers while a wave runs.** The orchestrator holds the state lock for its wave, so an answer given then goes on the tracker at once (the issue closes, the rework ticket opens) and waits as a file in `gates/pending/`; the next `gate.sh sync` (the orchestrator's next close, or the chat's next status) folds it into the state file. A pending answer already counts: the same card can't be answered twice.

## State

`review_gates`: `[{id, kind, slice, title, role, issue, tickets, dependents: [{number, title}], cards, human_checks: [ticket], status: open|approved|redirected|bypassed|deferred|empty, left_run?: [{number, status, title}], opened_at, approved_at?, decisions, reworks: [{card, ticket, human_check?}], guardrails?: [{guardrail, area?}]}]` (`redirected`, `bypassed`, `deferred` and `empty`, and the records they carry, with `left_run`: `references/gate-actions.md`). A `review-gate` entry in `decisions` (`gate`, `issue`). `plan.checks`. `lessons` entries of kind `guardrail`. Events `gate-opened`, `gate-decision`, `rework`, `gate-approved`, and `guardrail-fired` and `bug-found`. Details in `references/state-file.md`.
