---
name: retro
description: The retro after every run, in the Run chat. A fresh headless session reads the whole run and prepares lessons; the Artisan answers one chat round (obvious lessons batched for one "yes", only judgement calls as questions, the run's signals, their motivation for the product and the satisfaction questions). Kept lessons go to their homes - one project PR, individual-home commits with origin, pipeline tickets, upstream notes, voice lessons at the level the Artisan picks - and the answers to the private satisfaction record. Replaces upstream retro. Use after a run ends, or when the Artisan says "retro", "what did we learn", or runs /artisan-agent:retro.
---

# Retro

One joint retro per run, for Product and Engineering, run from the Run chat once a run has ended (done or halted). It keeps what the run taught while it is fresh and asks how the run felt. It replaces upstream `retro` and mirrors its categories: navigation, checks, coding standards, steering files, tool economy, no-ops, information access.

Follow `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md` for everything you put in front of the Artisan. Every list of tickets is a markdown table. Use `GLOSSARY.md` vocabulary (lesson, check, gate, guardrail, focus, chore, individual home, motivation, satisfaction record) and respect `docs/adr/`.

**Nothing changes until the Artisan answers.** The preparer only proposes; the script delivers only lessons the Artisan kept. There is no retro issue: the project PR is the record, and merging it is the approval.

The script is `${CLAUDE_PLUGIN_ROOT}/skills/retro/scripts/retro.sh` (usage at its top; run it with `bash`). Below, `retro` means `bash "${CLAUDE_PLUGIN_ROOT}/skills/retro/scripts/retro.sh"` and `<run>` the run folder (`${CLAUDE_PLUGIN_ROOT}/scripts/state.sh run-dir <run-id>`).

## Steps

1. **Prepare, headless.** `retro prepare <run> --chat-log <this chat's transcript>` (the transcript is the one the plugin's start-up line named). It runs a fresh capped `claude -p` (default `claude-sonnet-5-5`, `--max-budget-usd 1.00`) with `PREPARE.md` as its brief, which reads the whole run (state file, packets and gate actions, redirects, bypasses, deferrals, exit records, verifier results, findings, cost against estimate, triage misses since the last retro, the chat log) and writes `retro/lessons.json` and the Artisan's actions. Then the script computes the facts and checks the lessons. Run it as a background command; it takes a few minutes. Don't read the run yourself: your context is for the Artisan's answers. If the check reports problems, run `prepare` once more; if it fails again, tell the Artisan in one line and carry on with the satisfaction questions alone.
2. **Ask, in one chat round.** `retro render <run>`, shown as printed. It leads with what the run solved, then:
   - **Lessons to keep**: the obvious ones in one table, one line each, with home, role and reach (this-project or generalises), for one "yes".
   - **Judgement calls**, as questions with a recommendation: whether a lesson generalises; loosening, tightening or retiring a guardrail; calibration on thin evidence.
   - **Guardrail health and audits** (`${CLAUDE_PLUGIN_ROOT}/references/guardrail-health.md`): run `guardrail-health.sh health --table --record` (`--record` keeps the report that a later `guardrails.sh loosen` must follow), `audit --table` and `backstop --table --since <the last retro's date>` over the run history (the run folders, oldest first, with `--misses <run>/retro/misses.jsonl` and, for health, `--bugs <run>/retro/bugs.jsonl`) and show them as printed: each guardrail fired, bypassed or never fired with its origin, the loosen or tighten moves at the threshold (a judgement call each, with the evidence shown), counted misses and repeated discards with a suggested criterion or guardrail, and anything the backstop flagged. Before health, walk the Artisan through the bugs found after shipping: `guardrail-health.sh bugs --runs ... --since <the last retro's date> --bugs <run>/retro/bugs.jsonl --table` lists the `bug` issues that mention a ticket a run closed, with its areas. A mention can be loose, so ask about each one ("Is #90 a bug in #12?") in the same chat round, and record each yes with `bug-confirm --runs ... --out <run>/retro/bugs.jsonl --issue N --ticket T --by <name>`; only confirmed ones are tighten evidence. Bugs flagged at a gate during the run are already in its event log. Spot-check about three unshown decisions (`spot-check`), recording each answer. After a hands-on ticket ask the `hands-on` question; show its nudge when it has one. A kept loosening is delivered with `guardrails.sh loosen`; the scope floor and defer-only gates are never offered.
   - **Signals**: the balance between autonomous throughput and the Artisan's leverage (ADR 0002). Shares of the Artisan's actions by focus (problem, solution, pipeline, chores), the rubber-stamp rate over gate decisions and open-decision rulings, the leverage line (the share of those decisions that changed the outcome, with its trend over the recent runs in the satisfaction record), throughput, how long gates and open decisions waited on the Artisan, and cost per merged ticket against the estimate. With the balance, show guardrail health's proposals for the `open-decision` guardrail (criterion 8) from the health report above: loosen where rulings mostly said the decision didn't need the Decision chat, tighten where open decisions were first raised at a gate or after merge, plan-step catches on their own line. Each is a judgement call with its evidence, as in guardrail health; when it proposes none, say so in one line. Below them, a second table: what the merge gates cost and how long gates waited on the Artisan (counted below).
   - **How did this run feel?**: the Artisan's motivation for this product, when one is recorded, above the satisfaction questions (`ARTISAN.md`, "Retro questions", or the individual home's `ARTISAN.md` where it tunes them): three 1–5 scores with an optional sentence, "skip" kept as a skip, and the free-text chore question. With no motivation recorded the questions run unchanged.

   On a smooth run (no lessons) it says **"Nothing to learn from this run."** and goes straight to the signals and the satisfaction questions.
3. **Write down the answers**, from the Artisan's one reply, in the run folder:
   - `retro/decisions.json`: `{"<id>": "yes" | "no" | "this-project"}` for every lesson. "Yes to all" is `yes` for every batched lesson. For a generalises question, `yes` keeps and promotes it, `this-project` keeps it here only. For a voice lesson, `individual`, `product` or `team` keeps it at that level instead of the one shown.
   - `retro/answers.json`: `{"problem": {"score": 1-5 or "skip", "comment": "..."}, "solution": {...}, "pipeline": {...}, "chores": "..."}`.
4. **Record the satisfaction answers:** `retro satisfaction <run> retro/answers.json`. It appends one line to `satisfaction.jsonl` in the individual home (date, project, run, scores, comments, chores and the run's facts) and commits it there; it never touches the project. It prints:
   - `why <question> <reason>`: a score of 2 or less, or a fall of 1 or more over three runs. Ask "why?" for all of them in one message, then add each answer as a lesson in their words: `retro add-lesson <run> '{"kind": "...", "lesson": "...", "role": "...", "scope": "this-project", "why": "<question> scored <n>"}'`, choosing the kind (and so the home) from what they said; `experience` when it is about how the run felt.
   - `chore <text>`: each chore named becomes a pipeline lesson, kept without asking again (ARTISAN.md rule 6: they already said it).
5. **Offer to update the motivation** only when the answers suggest it has changed (a comment about why they care that no longer matches the recorded words). Propose the new wording, with your reason. Only on yes: `printf '%s' "<their words>" | retro motivation <run> update`, which commits it to the individual home.
6. **Prove each new check fails.** For every kept `mechanical` lesson, first `retro deliver <run> retro/decisions.json` (no `--pr`): it makes the branch `retro/<run-id>` in a worktree beside the repo, `<repo>-wt/retro-<run-id>`. Then prove each check there with `bash ${CLAUDE_PLUGIN_ROOT}/skills/setup/scripts/project-setup.sh prove-check --ref retro/<run-id> --break "<edit>" -- <check>` (PROJECT.md, "Proving a check fails"). A check that can't fail isn't trusted: tell the Artisan and leave it out (`git revert` its commit in the worktree).
7. **Deliver:** `retro deliver <run> retro/decisions.json --pr`. Kept lessons land in their homes (below), each with its origin (run, date, role, the evidence). Rerunning it delivers nothing twice.
8. **Report** in one table: lesson, home, where it landed (the PR link, the individual-home commit, the ticket link). Then the satisfaction triggers handled and the motivation, if updated.

After delivering, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/tidy.sh" <run>`: it cleans up what the run made once its PRs have merged, the retro's own worktree and branches included, and names what it keeps.

## Upstream check

Every retro, after the lessons are delivered, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/upstream-check.sh" refresh` then `... run <run>/retro/upstream` (usage and files at the script's top; the judgement agent's brief is `JUDGE.md`). With upstream unchanged it prints "no upstream change" and runs nothing else: say that in one line. With upstream moved it runs the mechanical check (a script) and the judgement check (an agent), and prints tables of port candidates, behaviour changes and kept skills that start breaking `ARTISAN.md`. A breaking change files a pipeline ticket and withholds the offer; otherwise it ends "Update upstream to X?", with other moved plugins from the marketplace to offer the same way. Show the tables as printed, ask once, and on yes run `file-ports <run>/retro/upstream` (one pipeline ticket per improvement worth porting). It reads the replaced and dependency lists from the guard and the individual home's `upstream-notes.md`. Tests: `tests/upstream-check.test.sh`.

**Prices.** In the same pass, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/model-prices.sh" run <run>/retro/prices` (usage at its top; the agent's brief is `PRICES.md`). It compares `references/model-prices.json`, which the plan step estimates from, with Anthropic's published pricing. It prints "no price change" (say so in one line and stop) or a table of the models that differ ending "Update model prices?". When it exits 1 with "price check failed" (the agent gave no usable answer), say "price check failed" in one line with the denied calls it names, never anything that reads as no change. Show the table as printed, ask once, and on yes run `model-prices.sh apply <run>/retro/prices/published.json`; the change goes in the project PR's commit or a plugin PR when the file is the plugin's own. Tests: `tests/model-prices.test.sh`.

## Homes

| Kind | Home | Delivered as |
|---|---|---|
| Mechanical | a check (lint rule, test, hook, CI job) | a commit in the project PR |
| Engineering taste | coding standards | a commit in the project PR |
| Product taste | product standards | a commit in the project PR |
| Domain | the glossary or an ADR | a commit in the project PR |
| Calibration | the project's config numbers, including estimate multipliers | a commit in the project PR (`.artisan-agent/config.yml`) |
| Pipeline | a ticket in watsonsoft/artisan-agent | a `needs-triage` ticket there |
| Upstream | the upstream check | a note in the individual home's `upstream-notes.md`, committed |
| Artisan experience | the satisfaction record | a `lesson` line in `satisfaction.jsonl`, committed |
| Voice, individual level | `VOICE_STANDARDS.md` in the individual home | a commit there, origin in its message |
| Voice, product level | the project's `VOICE_STANDARDS.md` | a commit in the project PR |
| Voice, team level | the team guardrails repo's `VOICE_STANDARDS.md` | a drafted line only, in `retro/team-voice.md` and the report, for the Artisan to land there by PR |
| Design, individual level | `DESIGN_STANDARDS.md` in the individual home | a commit there, origin in its message |
| Design, product level | the project's `DESIGN_STANDARDS.md` | a commit in the project PR |
| Design, team level | the team guardrails repo's `DESIGN_STANDARDS.md` | a drafted line only, in `retro/team-design.md` and the report, for the Artisan to land there by PR |

A design lesson's level is the Artisan's pick and defaults to product. Its line goes under `## UX conventions` (or the section it names) in `DESIGN_STANDARDS.md`, made if missing. Unlike a voice file there is no size cap: `check` and `deliver` never refuse a design lesson for length. Answer `individual`, `product` or `team` in `decisions.json` to land it at that level. Tests: `tests/retro.test.sh`.

A voice lesson's level is set by who reads the text (ADR 0003): one about chat only the Artisan reads defaults to individual, one about shared text, or one whose reader is unclear, to product. The Artisan can keep it at any level. Its rule goes at the end of the Artisan's own section (`## Your own rules`), never inside the default block. The cap: a voice file stays under about 1,500 tokens (characters ÷ 4). `check` measures each lesson alone against the file as it stands, and `deliver` counts only the lessons the Artisan kept, so a dropped lesson never makes a kept one look over the cap. Both refuse a lesson that would push the file past it, unless the lesson is a merge or replace of a rule in the Artisan's own section, which takes that rule's place. The retro never edits another repo, so the team file's cap is the Artisan's to keep when they land the line.

**The learned floor (#845, ADR 0008).** When the run recorded a miss, its `learned-floor.txt` (the run folder) lists the missed test for each path the ticket's merge changed. `retro.sh deliver` adds those lines to `.artisan-agent/learned-floor.txt` in a commit of the project PR, so `selection.sh floor` includes the test for any later change to those paths. It needs no lesson and no decision. Tests: `tests/retro.test.sh`.

**A newer default voice version.** `render` also shows a move for each voice file whose marked default block (`voice-default vN`) is older than the plugin template's (`retro.sh voice-moves <run>` prints just those, nothing when every file is current): the block's diff, and each default rule the Artisan edited or took out. Approve once per file with `"voice-default:individual": "yes"` or `"voice-default:product": "yes"` in `decisions.json`. Approval replaces only the default block and its version; the Artisan's own section is left byte for byte. An edited default rule is theirs: it keeps its place and the move names it. The individual file is changed by a commit in the individual home, the product file in the retro PR. `templates/voice-default-history/vN.md` holds each older default block; it is how an edited rule is told from a rule the new default changed, so a release that bumps the version adds the old block there. Without it every differing rule is kept and flagged. Tests: `tests/retro.test.sh`.

A taste lesson a machine can check becomes a check: the script moves an engineering-taste, product-taste or domain lesson marked `checkable` to the check home. A taste or check lesson marked generalises that the Artisan confirms is also promoted: a commit with its origin in the individual home, under `## Lessons` in `CODING_STANDARDS.md` or `PRODUCT_STANDARDS.md`, or, for a check, under `## Checks` in `CODING_STANDARDS.md` naming the check's file so the next project can take it. Pipeline lessons generalise as tickets already; domain and calibration lessons stay with the project. Team-level promotion is by PR to the team guardrails repo with `${CLAUDE_PLUGIN_ROOT}/scripts/guardrails.sh tighten --level team ... --pr`, when the Artisan asks for it.

## Pairs

Lessons are tagged by role. In a pair, each person keeps or drops their own role's lessons, and the product PR is merged by the role that owns it (`${CLAUDE_PLUGIN_ROOT}/WORKING-AS-A-PAIR.md`). Satisfaction answers stay private: each person records their own, in their own individual home.

## Files

In the run folder's `retro/` (git-ignored with the run folder):

| File | Written by | What |
|---|---|---|
| `facts.json` | `facts` | the run's facts and signals |
| `misses.jsonl` | `facts` | triage misses newer than the last retro |
| `bugs.jsonl` | `guardrail-health.sh bug-confirm` | bugs found after shipping that the Artisan confirmed, with the ticket's areas (`where: "shipped"`) |
| `prompt.md`, `session.json`, `session.err` | `prepare` | the preparer's prompt and output |
| `lessons.json`, `actions.jsonl` | the preparer | proposed lessons (shape in `PREPARE.md`) and the Artisan's actions from the chat log |
| `added.jsonl` | `add-lesson`, `satisfaction` | lessons in the Artisan's own words: "why?" answers and chores |
| `checked.json` | `check` | every lesson with its home, delivery, and batch or question |
| `decisions.json`, `answers.json` | the chat | the Artisan's answers |
| `triggers.json` | `satisfaction` | the "why?" prompts and chores |
| `delivered.jsonl` | `deliver` | what landed where; a rerun skips these |

In the main checkout, `.artisan-agent/retro/last` (ignored by its own `.gitignore`) is when the last retro delivered: the next one reads only triage misses newer than it.

How the signals are counted (`retro.py facts`): the Artisan's actions are the decisions a person made in the state file (not an agent's), each triage miss (job 18), and the actions the preparer found in the chat log (the Artisan's turns, which `retro.sh prepare` takes from the transcript into `retro/chat.md`). When the preparer was denied a tool (`retro/denied.json`), the focus shares say they are incomplete and name the denied tools, never showing a share as measured. Each counts for the focus of its job in `${CLAUDE_PLUGIN_ROOT}/references/jobs.md` (a decision with no job takes its kind's: exception 15, design 3, risk gate 13); one that names no job serves no focus and counts as a chore. Each open-decision ruling (a `ruled` event `questions.sh sync` logged) is one action, for job 3. A gate decision approved (its choice approve, clear or pass) with no redirect and no change is a rubber stamp, and so is a ruling that took the raiser's recommendation (`took_recommendation: true`); the rate is over gate decisions and rulings with a verdict. Every other gate decision, and every ruling that changed the recommendation, changed the outcome: the leverage line (`leverage`) is their share of those decisions, and a ruling with no verdict is counted as neither. Its trend (`leverage.trend`) pools this run with the four before it of the same project in the satisfaction record (`satisfaction.jsonl` in the individual home, each run's `facts`; a run recorded before #234 counts its gate decisions only). Open decisions waited on the Artisan (`open_decision_wait`) from each question's filing (its first `guardrail-fired` open-decision or `asked` event, else its `questions` entry) to its first ruling. Throughput is merged tickets over the hours from the first dispatch to the last merge. Cost per merged ticket is the run's total cost over its merged tickets. The run's time by stage (`stages`, from `stages.sh json` as `wave.sh status` shows it, #710) totals each stage's minutes over every ticket, with gate waits and CI waits as stages of their own; `stages.first_attempt` is the share of tickets whose first attempt passed the verifier (each ticket's first verdict on attempt 1), and `stages.tool_failures` counts the tool calls workers were denied and the suite hosts that did not answer.

The merge gate table (`facts.json` `merge_gates` and `artisan_wait`; `retro.py gate-costs <state.json>` prints the same table for the run summary). Every figure is read from the state file's events (`${CLAUDE_PLUGIN_ROOT}/references/state-file.md`, "The event log"):

| Figure | Field | Computed from |
|---|---|---|
| Merge gates run | `merge_gates.run`, `run_per_merged` | `merge-gate` events, less `merge-gate-skipped`; over the merged tickets |
| Waiting on merge gates | `merge_gates.minutes`, `minutes_per_merged` | each `ci-wait` event's `minutes` (a CI gate, start to outcome), plus each local `merge-gate` (`mode: "local"`) to the next `merge`, `failed`, `blocked`, `merge-gate`, `merge-gate-abandoned` or `merge-batch-ended` of its ticket or merge batch; over the merged tickets |
| Red gates: red base | `merge_gates.red.base` | `parked` events with `reason: "base"` |
| Red gates: the ticket's own failure | `merge_gates.red.own` | `ci-wait` events with `outcome: "red"` less the red bases, plus local gates that ended `failed` or `blocked` |
| Red gates: flaky | `merge_gates.red.flaky` | a ticket's `suite` record with `base_check.verdict: "flaky"` (a red gate whose rerun passed logs a green `ci-wait` and no event of its own), one per CI run |
| Red gates: infrastructure | `merge_gates.red.infrastructure` | `ci-wait` events with `outcome: "infrastructure"` (#420): the gate went red with no test failed and only infrastructure steps failed (artifact upload, runner lost, setup); the run parked on CI, not on a red base, and no ticket was charged |
| Red gates: no verdict | `merge_gates.red.no_verdict` | `ci-wait` events with `outcome: "no-verdict"` |
| Gates not run: skipped | `merge_gates.not_run.skipped` | `merge-gate-skipped` events (#168) |
| Gates not run: reused | `merge_gates.not_run.reused` | a ticket's `suite` record with `reused` (#194), one per CI run |
| The time limit (#200) | `merge_gates.median_minutes`, `limit_minutes`, `over_limit` | the median of each gate that ran: each `ci-wait` event's `minutes`, less those whose `sha` a `merge-gate-skipped` or `merge-gate-reused` event names (CI ran nothing), plus each local gate as above; the limit is the plan's `merge_gate_minutes_limit` (its config, defaults filled); over means the median is above it, not at it |
| Waiting on the Artisan | `artisan_wait.minutes`, `longest_minutes`, `decisions` | each `gate-opened` to the first `gate-approved`, `gate-decided`, `gate-redirected`, `gate-bypassed`, `gate-deferred`, `gate-resolved`, `gate-empty` or `end-gate-approved` with its `gate` (`end-gate-approved` with none closes `end`); a gate still open is not counted |
| Gates carried to the end gate | `artisan_wait.carried`, `carried_gates` | the slice and risk gates a small clean run carried to the end gate instead of waiting on the Artisan (#407: `review_gates` with `carried`); they never waited, so they add no minutes |

A run with no `merge-gate` and no `ci-wait` event (no merge gate ran, or a state file from before they were recorded) has every `merge_gates` figure null, one whose CI gates logged no `ci-wait` (before #195) has its minutes and red gates null, and one with no decided gate has the `artisan_wait` minutes null; the table shows each as a dash. With no gate minutes, `median_minutes` and `over_limit` are null; a plan from before #200 has no limit, so `limit_minutes` and `over_limit` are null.

When `over_limit` is true, the round shows one line under the table: the median, the limit and a proposed ticket in this project to bring the merge gate back under the limit. It is a proposal like any other in the round: on the Artisan's yes, file it in the project's tracker as `needs-triage`, naming the median and the limit. Nothing is blocked by the limit: no merge, plan or gate.

Tests: `tests/retro.test.sh`, on a seeded sample run with a throwaway individual home, the fake tracker and a stub `claude`.
