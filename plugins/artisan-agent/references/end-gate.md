# Gate placement, risk gates, the end gate and PRs to `main`

How the plan step places a run's **gates** (GLOSSARY.md), when a **risk gate** fires, and how a run ends: the **end gate**, the PRs to `main` along the PR-boundary guardrail, the `in-run` labels coming off and the retro. Built in #71, on the slice gate (#65, `references/review-gates.md`), the gate actions and exception gates (#70, `references/gate-actions.md`) and the context drain's risk gate (#59). Scripts: `${CLAUDE_PLUGIN_ROOT}/scripts/gate-plan.sh`, `gate.sh` and `end-gate.sh`. Tested in `tests/gate-plan.test.sh`, `tests/risk-gates.test.sh` and `tests/end-gate.test.sh`, with the fake `gh`.

Skills cite this file rather than copying it.

## Gate placement (the plan step)

The plan proposes one slice gate per slice, a risk gate for every ticket meeting an escalation test, and the end gate. The Artisan approves, moves or removes them in the same approval as the rest of the plan (job 10).

1. While designing each worker (step 2 of `skills/implement-plan/SKILL.md`), record in the draft, per ticket, the escalation tests it meets, as `escalation`: the same tests that decide its model.

   | `escalation` | The test |
   |---|---|
   | `new-seam` | a new seam or module boundary |
   | `tracer-bullet` | the first tracer bullet through a new layer |
   | `vocabulary-adr` | a change to vocabulary or an ADR |
   | `judgement-criteria` | acceptance criteria that read as judgement rather than behaviour |

   Also record the draft's `route` (`feature`, `small-change` or `bug`; default `feature`), each ticket's `slice` (from the to-plan graph; none means its own slice) and `plan` (its plan issue, for a per-plan PR boundary), and, for a bug, the ticket's `failing_test` (the test named in its acceptance criteria).
   For areas (#77) nothing more is recorded: they come from each ticket's `expected_files`, which the plan step already writes (`skills/implement-plan/SKILL.md`, "Expected files").
2. `gate-plan.sh propose <draft.json>` writes the draft's `gates` and prints them as a table: gate, kind, when it opens, why, and whether it can be removed.
3. Show the table under `plan.sh render`'s. The Artisan's changes:

   | The Artisan says | Call |
   |---|---|
   | remove a gate | `gate-plan.sh remove <draft.json> <gate-id>` (slice, risk or end) |
   | move a slice gate | `gate-plan.sh move <draft.json> slice-N --after T` or `--tickets T,T` |
   | move a risk gate | `gate-plan.sh move <draft.json> risk-N --after T` |
   | keep a folded risk gate as its own gate | `gate-plan.sh keep <draft.json> risk-N` (`own: true` on the draft's gate: it never folds) |

   A risk gate whose ticket no ticket in scope depends on (`blocked_by`; a Human check is no dependent) shows "folded into <gate>" (below, "Folded risk gates"); one kept shows "kept as its own gate".
   Each prints the table again. Ids are positional, as the run numbers them (`slice-<n>`, `risk-<n>`, `end`), so read them from the last table shown.

**Areas.** Config `areas.<name>` has `paths` and `gates` (`slice`, `risk` or both). `propose` puts a ticket in every area an entry of its `expected_files` overlaps (the entry equals the area path, lies inside it, or is a directory holding it; matched as `parallel-waves.md` matches overlap, through `scripts/lib/paths-lib.sh`; an area path with no trailing `/` also counts as a directory), writes `tickets.<t>.areas` (which the plan, and so the packet's "Areas" section, carries) and names them under the table. An area's `gates` is what its tickets get: `slice` a slice gate of the ticket alone, `risk` a risk gate (test "area <name> gate setting", joined with any escalation tests into the ticket's one risk gate). A ticket in several areas gets the union: the strictest setting wins. A ticket with no `expected_files` may touch anything (`parallel-waves.md` runs it alone for that reason), so it is in every area and gets the strictest settings; the Artisan can remove a gate it did not need. An empty list touches nothing. With no areas configured nothing changes.

**Exception gates can't be removed or moved.** They are never placed in the plan: the run opens one whenever it gives up on a ticket, its check won't go green or the budget overruns (`references/gate-actions.md`), whatever `plan.gates` says. `gate-plan.sh` refuses any `exception*` id (6).

**The end gate has one place**, after every ticket in scope and before the PRs to `main`; `move end` is refused (6). Removing it means the PRs are cut without that review, but the boundary is still approved first (below). Only `gate-plan.sh remove end` removes it: it writes `end_gate_removed: true` to the draft, and `plan.sh build` places the end gate in any draft without that flag, so "end gate only" written as `gates: []` keeps it (#614).

**A Small change or Bug** gets no slice gate: the end gate doubles as one (`doubles_as_slice`), carrying the workers' decision cards and the evidence. A ticket meeting an escalation test still gets its risk gate. For a bug the end gate's packet leads with the failing test, the core of its verification (`bug: true`).

The plan's `gates` entries:

| Entry | Gate |
|---|---|
| `{kind: "slice", slice, tickets?, after?, ...}` | a slice gate (`references/review-gates.md`) |
| `{kind: "risk", after: "<t>", tests: [...]}` | a risk gate on ticket `<t>` |
| `{kind: "end", doubles_as_slice?, bug?}` | the end gate |

## Risk gates

A risk gate holds only the dependents of one merged ticket, until the Artisan answers it. Nothing else in the run waits. Three things raise one:

| Raised by | When | How it is held and answered |
|---|---|---|
| a planned risk gate (an escalation test) | the ticket merges | a `review-gate` issue, `Risk gate: #<t> (<title>), <test> (run <id>)`, opened by `gate.sh sync` (from `wave.sh close` and `wave.sh status`) like a slice gate of one ticket: the same packet, native blocking of the dependents, `gate_holds` from plan approval (its dependents outside the gate wait for the answer, #170), and every answer (`gate.sh approve`, `change`, `guardrail`; `gate-action.sh redirect`, `bypass`, `defer`) |
| a new-seam card: a decision card in the ticket's evidence naming controversy criterion 3 (#87) | the ticket merges | the same, id `risk-seam-<t>`, `Risk gate: …, new seam (decision card) …`; none where a planned risk gate already covers the ticket |
| a merge processed at the review band (50% context or more) | the orchestrator runs `drain.sh gate` after the merge (`skills/implement-plan/references/context-drain.md`) | `tickets.<t>.context_risk` (the percentage), then a `risk-context-<t>` review gate and a `review-gate` decision, as for any risk gate. A state file from before this holds `tickets.<t>.risk_gate`, which still holds dependents and is cleared with `drain.sh gate-cleared` |

The first two are computed from the plan and the evidence alone (`slice_gates` in `scripts/lib/state-lib.sh`), so a crash between the merge and the issue still holds the dependents. A gate the Artisan removed at the plan step still fires on a new-seam card: new seams are never left unreviewed.

**Folded risk gates (#241).** A risk gate that would hold nothing folds: when it would open and no ticket in scope still to merge depends on its ticket (`gate.sh open`'s dependents, read from the tracker), it opens no issue and no decision. The rule is one jq def, `GATE_FOLD_JQ` in `scripts/lib/gate-lib.sh`, shared by `gate-plan.sh render` and `gate.sh open` (and so `sync` and `drain.sh gate`), and is the same for all three kinds of risk gate. One exception (#468): a risk gate on a smell-only rework folds even while a ticket waits on it. A rework is smell-only when its evidence has no cards, or only review remarks left as is (job 13) that name no new seam (criterion 3); `smell_only_rework` in `scripts/lib/state-lib.sh` decides, and `gate.sh open` passes it to the rule as `smell_rework`. Any other rework opens its own risk gate, and `gate-plan.sh keep` still keeps one as its own at the plan step.
- **Where it goes:** the first slice gate covering its ticket that has not opened yet, else the end gate (while it is placed and not open). With neither, or when the Artisan kept it (`own`), or while a dependent waits, it opens and holds as above. `sync` folds risk gates before it opens slice gates, so a risk gate raised by the merge that makes its slice due goes into that slice gate.
- **What is recorded:** a `review_gates` entry with `status: "folded"`, `folded_into`, `issue: null` and its cards, and a `gate-folded` event (an area's risk gate also logs `guardrail-fired`). It holds nothing: a folded gate counts as answered for `gate_holds`.
- **The packet:** the gate it folds into shows it under "## Folded risk gates" (`packet.py folded`): what raised it and, at a slice gate, the numbers of its cards, which are that gate's own (so `change`, `guardrail`, redirect, defer and triage work on them as on any card); at the end gate its cards are listed. `gate.sh chat` names it.
- **The answer:** approving that gate (`gate.sh approve`, a close on the tracker, `end-gate.sh approve`), or redirecting or bypassing it, answers each gate folded into it (`answer_folded` in `scripts/lib/state-lib.sh`): its status becomes that answer's with `answered_with`, a decided `review-gate` decision (job 13, `changed` when a card of its ticket was changed there or the gate was redirected) and a `gate-decision` event (`folded_into`, outcome `keep` or `change`), so guardrail health and the retro count it as a gate of its own. A deferred gate's folded gates wait with it for its approval at the end gate.

**For the retro**, every risk-gate answer records its job (13) and whether the Artisan changed anything: `changed` on the `review-gate` decision (a card changed or a rework ticket made), `changed: false` on a legacy `risk-gate` decision cleared with `drain.sh gate-cleared`.

## The end gate

When `wave.sh status` says `done`, run `end-gate.sh status <run>`. It says `due` once every ticket in scope is merged, closed or out of the run at a gate; a Human check doesn't count (the end gate settles it, below).

1. **Open it:** `end-gate.sh open <run>`: a `review-gate` issue, `End gate: run <id>`, holding the packet, and an `end-gate` decision. Show the Artisan `end-gate.sh packet <run>`.
2. **The packet**, top to bottom:
   - for a bug, **the failing test**: each ticket's `failing_test`, `proven` when a met criterion's evidence names it, else **needs you**;
   - when it doubles as the slice gate, the slice packet over every merged ticket (decision cards, uncertainties, evidence by criterion); otherwise the tickets and their outcomes;
   - **the deferred gates** of both kinds, still waiting here (`gate-action.sh deferred`);
   - **the open decisions raised at gates** (`gate-action.sh triage`, #232) that the Decision chat hasn't ruled on: each with its ticket, its gate and the card or uncertainty it came from;
   - **the findings and questions** the run logged, each with what became of it (`findings.sh table`, #603);
   - **the advisory reviews** (#320), when the project config names `end_gate.advisory_skills`: other plugins' skills, such as a duplication check, that review the whole run merged. `open` runs each one first as a headless session in the integration worktree over `git diff <integration base>...<integration branch>`, with the run folder added (`--add-dir`, `ARTISAN_RUN_DIR`) and read-only tools (`ARTISAN_ADVISORY_MODEL`, default `claude-sonnet-5-5`). Each is capped at `end_gate.advisory_budget_usd` (default $1.00) or what is left of the run's budget, whichever is less, and at `end_gate.advisory_timeout_minutes` (default 10); its cost is added to the run's `costs.orchestrator_usd`, as `state.sh cost` adds a headless session's. With the run's budget spent it is not run. Each is a numbered section, `Advisory <n>: <skill>`, holding the skill's numbered list, which triage can turn into tickets. It never holds approval and records no check: a skill that fails, overruns, hits its budget or isn't run shows as `Not run:` with the reason, and the gate opens all the same. `approve` never runs or reads one. Its output is kept in `gates/advisory/<n>.json`, so an `open` after a crash runs no finished skill again, and each run records an `advisory-review` event (`n`, `skill`, `status`: done or not-run, `cost_usd`). Before `open`, `packet` says each runs when the gate opens;
   - **the Human checks**: every one still open, with the build to try, and every one deferred past the run with who deferred it and why;
   - **the cards carried from gates closed on GitHub** (`gate.sh carried`, #73);
   - **the PRs to `main`**: the boundary and where it came from;
   - the overall action.
3. **Deferred gates first.** `end-gate.sh approve` is refused (6) while any gate is still deferred. Answer each where it is: a review gate with `gate.sh approve` or `gate.sh change` (a finding becomes a rework ticket), an exception gate with `gate-action.sh` (`references/gate-actions.md`). It is refused (6) the same way while an open decision raised at a gate has no ruling, and `end-gate.sh cut` cuts no PR to `main` then either: nothing an open decision touches reaches `main` before it is ruled on (ADR 0002). Both run `questions.sh sync` first, so a ruling given on the tracker counts at once. Once each is ruled on (any ruling: Answer, Reject, Add ticket, Defer or Discard), approval and the PRs go on as before.
4. **Human checks next.** `end-gate.sh approve` is refused (22) while a Human check is open and not deferred. Answer each with `gate.sh check <run> <n> pass|fail --why W`, or defer it past the run: `end-gate.sh defer-check <run> <n> --why W [--return CONDITION]` (the ticket stays open, labelled `deferred` with a return condition; event `human-check-deferred`). `references/human-checks.md`, "In a run".
5. **Approve:** `end-gate.sh approve <run> [--boundary slice|plan|ticket|run] [--why W] [--changed]`. It closes the issue with the decision, decides the `end-gate` decision (job 13, `by`, `changed`) and records `end_gate.boundary`. A deferred overrun gate doesn't hold it: its raise, cut or stop is already applied, so approve resolves it (`gate-action.sh approve`), also when the end gate was removed (#614).
6. **Kept cards come back for review (#426).** Approving also files one `needs-triage` ticket on the run's tracker, `Review kept decision cards: run <id>`, listing every decision card the Artisan kept at a gate in the run: slice and risk gates, folded and carried gates, gates closed on the tracker and deferred gates answered here. Each card appears once (a card is its ticket and question, so a risk gate's card shown again at its slice gate is listed at the first gate that showed it), grouped by the area of its ticket (one "No area" group), with its ticket, the gate it was kept at, the question, the worker's choice, its confidence and its controversy criterion. Cards the Artisan changed, made a guardrail or sent with `triage <card>` are left out and counted in one line. In the Decision chat the Artisan names any card to change, and each named card becomes its own ticket; closing it with nothing named keeps them all. The ticket blocks nothing: not the end gate, the PRs to `main` or any ticket. A run that kept no card files nothing. It is filed before the approval is recorded and reused when it already exists (recorded, or on the tracker after a crash), so approving again never files a second one. `approve` and `finish` name it for the run summary. A filing that fails warns and never holds approval; `finish` tries it again.

## PR boundaries

Job 17, "Set PR boundaries", is approved until a guardrail covers it, then autonomous. `end-gate.sh boundary <run>` reads the `pr-boundaries` guardrail as setup (#64) records it, at whichever level it was set, by the precedence in `references/guardrails.md` (product, then team, then individual):

| Level | Where |
|---|---|
| product | `CODING_STANDARDS.md` in the main checkout's `HEAD`, the line `` - `pr-boundaries`: one PR per <slice\|plan\|ticket\|run> `` |
| team | the same line in `CODING_STANDARDS.md` of the Agent standards repo (`agent_standards_repo`), read at the fetched `origin/main` of its clone in `ARTISAN_TEAM_CACHE` (the clone `guardrails.sh` fetches; its working tree is never read) |
| individual | the same line in `CODING_STANDARDS.md` in the individual home (`ARTISAN_HOME`) |

**With a guardrail**, the boundary is applied without asking. **With none**, the end gate proposes one PR per slice (each reviewable end to end) as an approved step: `approve` is refused without `--boundary`, and the Artisan's choice is recorded as a `pr-boundary` decision (job 17, `changed` when it differs from the proposal). A `--boundary` given over a guardrail is the Artisan's override, recorded the same way. After approval and before the first PR is cut, `end-gate.sh boundary <run> --set slice|plan|ticket|run [--why W]` changes it, recorded the same way with event `pr-boundary-changed` (#614). `prs` warns on stderr when one PR per slice gives one PR per ticket, naming that command.

## Cutting the PRs

After approval:

1. `end-gate.sh prs <run>`: the PRs as a table. Merged tickets are grouped by the boundary (a ticket; its `slice`, else its own; its `plan`, else the run; `run`, the whole run), a rework ticket with what it reworks. Groups are ordered by their last merge and **stacked**: PR 1 into `main`, PR n into PR n-1's branch, `pr/<run-id>/<n>`. **One PR per run** is a single PR whose head is the integration branch itself, into `main`; `cut` builds no branch for it. **A group already on `main`** (every ticket's merge commit is on `main`, or `origin/main` when there is an `origin`, and no cut PR carries it) is left out (#363): the table names it under "Left out" with the reason, and the stack starts after it. What is left out is fixed when the first PR is cut. A design whose tickets were all left out is not retired by `finish`, which names it: retire it with `design.sh retire` and the PR that merged them.
   **The full suite first** (#840). `cut` refuses (6) unless the plan's full suite (`suite_command`) last ran green on the integration branch's tip as it is now; the message names the tip and says whether the result is red, missing or from an earlier tip. `end-gate.sh suite <run>` runs it in the integration worktree at suite priority and records `end_gate.suite` (`{tip, command, passed, log, at}`, event `end-suite`); it skips a tip that already has a green result and exits 7 on red. `open` runs it first, and the packet's "Full suite on the integration tip" section shows the result and the tip it ran on. A red result does not stop `open`: it stops `cut`. After a fix merges into the integration branch the tip has moved, so run `end-gate.sh suite <run>` again before `cut`. A plan with no `suite_command` has nothing to run and `cut` is not held.
2. For each PR in order, write its body with upstream `pr` (`/mattpocock-skills:pr`) into a file, then `end-gate.sh cut <run> <n> --body-file F [--title T]`. When a group's merges are consecutive on the integration branch, its branch is the integration branch's own merge commit; otherwise the group's merges are cherry-picked onto the previous PR's branch, and a merge that won't apply on its own is refused (6) with the advice to choose another boundary. The branch is pushed when the repo has an `origin`. Cutting again prints the same URL.
   **A failed `worktree_setup`** (#182). A PR built by cherry-picking gets a worktree of its own, and the project's `worktree_setup` (#173, with #181's time limit) runs there first. When it fails, `cut` records an `end-gate-setup-failed` event and a waiting `end-gate-setup` decision naming the command, its exit status (124 for a timeout) and the last lines of its stderr, and refuses (6) with one line naming the decision. No PR is cut and the run does not end; `wave.sh status` says `next: decide` with an `end-gate-setup:` line. The Artisan answers with `state.sh decide <run> <id> retry` (once the command is fixed) or `bypass` (cut this PR without the setup), then `cut` runs again; until then `cut` refuses that PR (6). The answer is `applied` once the PR is cut; a bypass covers that PR only.
   **Stacked PRs (#271).** With two or more PRs in the plan, `end-gate.sh prs` and `finish` print the stack steps under the table: the PRs in merge order, each with `gh pr merge <url> --merge` (never `--delete-branch`: deleting a PR's branch closes the PR stacked on it instead of retargeting it) and, for each next PR, `gh pr edit <url> --base main` after the merge before it; the merged branches are deleted only after the whole stack has merged. One PR prints no stack steps.

   **Merging by `finish` (#393).** With `end_gate.auto_merge: true` in the project config (off by default; for a project where the Artisan is the only one a change affects), `finish` follows those steps itself before anything else: each PR not merged yet, in stack order, is retargeted to `main` (from PR 2 on) and merged with `gh pr merge <url> --merge`, its branch kept; once the whole stack is in, the merged branches are deleted (never the integration branch), an `auto-merged` event is recorded and no stack steps are printed. The first merge that fails (a conflict, a required check red, branch protection) stops it there: the PRs after it are left as they are, an `auto-merge-stopped` event records the PR and gh's reason, `finish` names both and exits 1, and the run does not end. Fix the cause and run `finish` again, which skips the PRs already merged, or merge the rest by hand. Off, `finish` merges nothing.
3. `end-gate.sh finish <run>`, once every PR is cut (or none is, because the integration branch is already on `main`): retires each design the run ships, **after the merge, not at the cut** (#396): a design is retired only once the PR carrying its tickets, and every PR under it in the stack, has merged into `main`; one whose PR is only cut is listed as waiting and left alone, and `finish` run again (also once the run has ended) retires it when the merge has happened. Then it removes `in-run` from every ticket in scope, records `run-ended`, and prints what the merge gates cost (the table the retro's Signals show, `retro.py gate-costs`: gates run, minutes waiting on them, red gates by cause, gates not run and minutes gates waited on the Artisan; `skills/retro/SKILL.md` names the events each is computed from) and the retro offer. Then give the run summary, that table included, and offer `/artisan-agent:retro`.

## Cleaning up after the run (#649)

The packet's **approve** line lists the branches the run made on origin (`run/<id>`, `runs/<id>`, `pr/<id>/*`, `retro/<id>` and any it pushed besides). Approving the open gate approves deleting each once merged, with no separate round; `approve --keep-branches` keeps them, as does a removed end gate, whose packet nobody saw. `finish` marks `runs/<id>` ended on origin and runs `tidy.sh`, which removes the worker and verifier worktrees straight away and the rest once the PRs have merged into `main` (`scripts/README.md`). `tidy.sh --pending` finishes it at the next wake or the next run's start check, and the retro runs `tidy.sh` on its run.

## State

`end_gate`: `{status: open|approved|ended, issue, suite: {tip, command, passed, log, at}?, title, opened_at, approved_at, by, boundary: {value, source: guardrail|approved, level?, by?}, remote_cleanup: {approved}, prs: [{n, branch, base, tickets, url, at}], left_out?, ended_at}` (`left_out`: the tickets left out as already on `main` when the first PR was cut, so the PRs keep their numbers; #363). Decisions of kind `end-gate` (job 13), `pr-boundary` (job 17) and `end-gate-setup` (a failed `worktree_setup`, retry or bypass). Events `gate-opened` (`kind: "end"`), `end-gate-approved` (`by`, `boundary`, `source`, `changed`), `kept-cards-filed` (`issue`, `cards`, `left_out`; `end_gate.kept_cards`: `{issue, cards, left_out, at}`), `end-gate-setup-failed` (`n`, `branch`, `command`, `exit`, `stderr`, `decision`), `pr-cut` (`n`, `branch`, `base`, `tickets`, `url`) and `run-ended` (`prs`). `review_gates[].kind` is `slice` or `risk`. Details in `references/state-file.md`.

## An urgent ticket's own end gate

An urgent ticket (`references/run-levers.md`) is not part of the run's end gate or its PRs. It gets the same gate and the same PR path, scoped to that one ticket and based on `main`: `end-gate.sh urgent-packet`, `urgent-open` (a `review-gate` issue, `End gate: urgent #<t> (run <id>)`, and an `end-gate` decision), `urgent-approve`, `urgent-cut` (the branch `pr/<run-id>/urgent-<t>` at the ticket's tip, the PR to `main` with the body upstream `pr` wrote) and, once the Artisan has merged it, `urgent-finish`, which merges `main` into the integration branch and runs the full suite there. State: `urgent_gates.<t>` (`references/state-file.md`). The packet has a **Risk** section (`packet.py risk`) listing each escalation test the ticket meets (`plan.tickets.<t>.escalation`, set by `lever.sh urgent --escalation`), named as `gate-plan.sh` names them, each with what to look over; with none it says "No escalation tests met." That review stands in for the risk gate an urgent ticket never gets.
