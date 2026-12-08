---
name: implement
description: Build one ticket in the current worktree as a pipeline worker. Builds test-first at the seams the ticket names and records any new seam as a decision card. Runs mattpocock-skills:code-review, fixes bugs and documented-standard violations, and records judgement-call smells as decision cards without changing them. Commits, then writes the evidence record as the result file. Use when an orchestrator dispatches a ticket ("Run /artisan-agent:implement against <ticket>"), or when the Artisan or another pipeline step asks to implement, build or work one ticket. Claude may call it.
---

# Implement

Build one ticket on the current branch, in the current worktree, and leave behind two things: commits, and an **evidence record** the orchestrator, verifier and packet read instead of your transcript. The Artisan judges your work through that record, so the decisions you made alone have to be visible in it. That is the point of this skill: interface shape and review fixes are not decided silently.

You are a worker. You never close your ticket, merge your branch, or edit the tracker, and you push only through `worker-ci.sh` (step 5: for a check that can't run here, or for your full suite when no suite host is set, which `worker-suite.sh` runs through it). Those are orchestrator jobs, and an agent that judges its own completion has no independent check.

Anything in the record that the Artisan will read (decision cards, what you were unsure of, notes) follows `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md`: each decision card arrives with the choice already made and the strongest alternative named (rules 2 and 3).

## Inputs

Take these from the prompt that invoked you:

- **Ticket.** A file path or a tracker reference. Fetch a tracker reference the way `docs/agents/issue-tracker.md` says, and state the ticket's title before starting.
- **Result path.** Where to write the evidence record. With none given, use `.artisan-agent/runs/manual/results/<ticket>.json`. `.artisan-agent/runs/` is git-ignored, so the record never lands in a commit.
- **Base.** The commit your branch started from. With none given, use `git merge-base HEAD <default branch>`.

## Worker rules

- **Never `git stash`.** `refs/stash` is shared by every worktree, so another worker's stash can vanish. You have your own branch; commit instead.
- **Never end a turn to wait.** In a headless session, ending your turn ends the session, and with it any chance to write the record. Run everything in the foreground, to the end.
- **Run the full suite through `worker-suite.sh`, never yourself here.** As you build, run the test files that cover the code you changed, plus the project's guard tests (below), plus the project's fast checks (typecheck, lint, syntax), in the foreground. The full suite runs once, before you hand in, through `${CLAUDE_PLUGIN_ROOT}/scripts/worker-suite.sh run` (step 5): on the suite host when this machine has one set (your brief's "Machine:" line says which machine you are on; on the suite host itself it runs here, in a fresh clone, with no ssh hop, and you never `ssh` to it yourself), else as a CI run on your branch when the project has a gate workflow. With neither, or when the suite host doesn't answer, it runs nothing and you run the guard and covering tests here instead. Never start the full suite on this machine yourself: it can outlast a foreground command. The merge gate (`wave.sh merge` / `wave.sh resolved`) still runs it after the merge. On a retry whose notes list the tests a red merge gate failed, run those too, and name them in `tests.files`.
- **Leave nothing running.** Run commands in the foreground. If a test needs a server or watcher, stop it before moving on. A background process outlives you and holds the run's deadline open.
- **Commit early and often**, with honest messages saying what is and isn't done. A crash, timeout or budget cap can come at any moment; uncommitted work is unverifiable and lost.
- **Never skip a step to save budget.** `tdd` and the full two-axis `mattpocock-skills:code-review`, sub-agents included, are part of every ticket's cost, and the Artisan trusts the record because they ran. If you really are about to run out, commit what you have and write the record with status `failed` and what's left in `notes`. Don't hand in a record that is `complete` with a step missing.
- **Keep to the ticket.** Missing work you find goes in the record's `findings` list, not into your diff. Adding scope is controversy criterion 2.
- **Findings go out at once, and in from the orchestrator.** Append each finding to `$ARTISAN_FINDINGS_FILE` as you find it (`{"title", "why", "blocks": [ticket ids]}`, plus `"fields": {"Area": …}` when the project's board rule puts it in another area than your ticket's), not at the end, so a worker it concerns hears now. A message starting `FINDING from #<n>` is a fact relayed from another ticket's worker: take it as given and don't reply. Details: `${CLAUDE_PLUGIN_ROOT}/references/findings.md`.
- **Design never goes between workers.** Stop only when the ticket can't be built without changing the design or interface of something another ticket owns: record the question and finish with status `blocked`. Put the question and your recommendation in the record's `design_question`. An interface *you* introduce is not that. It is a new seam: carry on and record it as a decision card (step 2), unless it is ADR-worthy, which makes it an open decision (step 3).
- **A criterion no worker can meet: say so in `unmeetable`, rarely.** Use it only when no worker could meet the criterion in this environment, whatever it did: it needs recorded fixtures that don't exist yet, outside access the run doesn't have, or something only another ticket can provide. Never because you ran out of time or budget, or because it is hard: that criterion is simply unmet. Build and finish every other criterion, end `complete`, mark that one `"met": false` with `evidence.why`, and list it in the record's `unmeetable` (`{"criterion", "why"}`, the criterion verbatim, the why naming what stands in the way). If the verifier agrees, the ticket goes to an exception gate instead of another attempt; if not, the attempt fails as usual (`${CLAUDE_PLUGIN_ROOT}/references/evidence-record.md`).

## 1. Read before you build

- The ticket in full: its acceptance criteria, the seams it names, and anything it says to stop and ask about.
- `GLOSSARY.md` and the ADRs in `docs/adr/` that touch the area. Name things in the glossary's words.
- **The chosen design.** When the ticket has a `## Chosen design` section, it names the prototype variant the Artisan chose, with its markup or a pointer to it. Read the markup or open the pointer, and build the layout it shows: the same rows, grouping, order and states, not your own reading of the acceptance criteria. A departure you judge necessary is a decision card (step 3) naming the variant and why you left it; never a silent change.
- **The standards, at the point of use.** `CODING_STANDARDS.md` and `PRODUCT_STANDARDS.md` at the repo root, and the Artisan's individual standards in `~/.claude/artisan-agent/` where they exist, each including its **"Always ask"** section; and the voice standards (`VOICE_STANDARDS.md` at the repo root, the team's in the team guardrails repo, the individual one in `~/.claude/artisan-agent/`; ARTISAN.md rule 7), which govern your commit messages, decision cards and evidence record; and `${CLAUDE_PLUGIN_ROOT}/references/controversy-criteria.md`. When the ticket changes a step of a user journey, also read the design standards (`DESIGN_STANDARDS.md`: `${CLAUDE_PLUGIN_ROOT}/scripts/guardrails.sh design` lists the product, team and individual files in that order, product winning a contradiction); a ticket that touches no journey step reads none. Read them now, and read the relevant section again whenever you reach a choice they might cover. Don't rely on what you remember from the start of the session.
- **The project's checks: the recorded ones.** Run `${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh list`. It prints the checks setup proved can fail, from `CODING_STANDARDS.md` `## Checks`; those, exactly, are your checks. Don't swap one for a command you found in the README or build files, and don't add one. Exit 16 means none are recorded: only then find them from the ticket, README or build files, and say so in the record (step 5). The rules: `${CLAUDE_PLUGIN_ROOT}/references/checks.md`.

## 2. Build test-first at the named seams

Before writing the first test, call the Skill tool with `mattpocock-skills:tdd` and follow it. Don't run red-green from memory: the skill carries what a good test is and where tests go.

`tdd` tests only at pre-agreed seams and asks for them to be confirmed first. In this skill, **the seams the ticket names are the pre-agreed seams**, and naming them in the ticket was the confirmation. Don't ask anyone to confirm them; there may be no one to ask.

When the work needs a test at a public boundary the ticket does not name (a new module, a new public function or type other code calls, a new boundary between modules), that is a **new seam**, and choosing it is a decision you are making alone:

- If the seam changes the design or interface of something another ticket owns, or the ticket or an "Always ask" item says to ask, don't choose it. Stop and file the question (step 3), then finish with status `blocked`.
- If choosing it needs an ADR (hard to reverse, surprising without its context, and a real trade-off), don't choose it. An ADR-worthy seam is an open decision: file it with `--criterion 8 --case adr` (step 3).
- Otherwise, including when it is a new public interface, a new module or a new boundary that only your ticket introduces, **carry on**: you build a new seam alone only when it isn't ADR-worthy. Build it test-first like a named seam and record a decision card for it (step 3). Don't stop for it, even though it is hard to reverse. Name controversy criterion 3 in the card when other code will come to depend on it; the card is what makes the Artisan see it, and a later risk gate fires on it (the orchestrator's job, not yours). Where no criterion applies, it is engineering taste.

Run typechecks and the test files that cover your change as you go, and once more when the ticket is built; the full suite comes once, in step 5. Commit.

## 3. Record the decisions you made alone

A notable decision is one the Artisan might have made differently: every new seam; every judgement-call smell you left unchanged (step 4); every reading you chose of an ambiguous acceptance criterion, unless the decision is open (below); every easy-to-reverse matter of taste you picked (controversy criteria 4, 6 and 7). Meeting the brief, fixing bugs, closing test gaps and refactors inside the agreed design are not notable decisions; leave them out.

Record each one as in `${CLAUDE_PLUGIN_ROOT}/references/decision-record.md`, with the decision-card fields `${CLAUDE_PLUGIN_ROOT}/references/evidence-record.md` adds: the question, the alternative you rejected, its kind (product taste, engineering taste or engineering) and the controversy criterion it meets.

A decision that is controversial and **not** easy-to-reverse taste is not yours to make, with one exception: a new seam you introduce that isn't ADR-worthy (step 2), which you build and record, naming criterion 3 where it applies. Everything else, such as changing something another ticket owns or an "Always ask" item, is a question to file, not a choice to make. File it, as in `${CLAUDE_PLUGIN_ROOT}/references/worker-questions.md`: `${CLAUDE_PLUGIN_ROOT}/scripts/questions.sh file --ticket <id> --criterion <1-7|always-ask> --question … --option … --option … --recommendation … (--blocking | --split)`. It opens a `needs-triage` ticket with the question, the options, your recommendation and the criterion that triggered it. Read the criteria and every "Always ask" item again at this point; don't go from memory.

- If your own ticket can't finish without the answer (`--blocking`): commit what is safe, finish with status `blocked`, and name the question ticket in `unsure`. The orchestrator marks your ticket blocked by it and the wave carries on.
- If the question can be split off (`--split`): finish every other criterion and end `complete`, naming the question ticket in `unsure`.
- Easy-to-reverse taste (criteria 4, 6 and 7) you may instead pick provisionally: record the card with `confidence: "provisional"`; it is shown at the next slice gate.

**An open decision** (criterion 8, `${CLAUDE_PLUGIN_ROOT}/references/open-decisions.md`) is one where any answer you could give would leave the feature incomplete or misaligned, invent user-facing behaviour the ticket doesn't describe, or need an ADR. **When in doubt, it's your call**: file one only when you can name its case and the concrete harm; otherwise decide and record a card. File it with the case, the harm and one recommendation, nothing more (no options, no research): `${CLAUDE_PLUGIN_ROOT}/scripts/questions.sh file --ticket <id> --criterion 8 --case <incomplete|misaligned|invented|adr> --harm … --recommendation … (--blocking | --split)`. `--blocking` when its answer changes what your ticket builds, `--split` when it is a case beside your ticket; either then goes as above. An open decision you find in another ticket is filed for it, never blocking it: `--ticket <that ticket> --raised-by finding --from <yours> --non-blocking`. Criterion 8 is never picked provisionally.

Never leave a controversial choice made and unrecorded.

## 4. Review, then act on the remarks

Commit, then call the Skill tool with `mattpocock-skills:code-review`: upstream's two-axis review (Standards and Spec), not Claude Code's built-in `code-review`, which shares the short name and reviews only for bugs. Give it the base as the fixed point and the ticket as the spec source, so it has no reason to ask.

Sort every finding the review returns into one of these, and act on it:

| Finding | Action | `disposition` |
|---|---|---|
| A bug: behaviour that is wrong, including a spec-axis "implemented but looks wrong" | Fix it test-first: a failing test at an existing seam, then the fix | `fixed` |
| A requirement the ticket asked for that is missing or partial | Build it | `fixed` |
| A hard violation of a documented standard (the finding cites the file and rule) | Fix it | `fixed` |
| Scope creep in your own diff | Remove it | `fixed` |
| A judgement call: any baseline smell (Mysterious Name, Data Clumps, …), or taste no documented standard settles | **Leave the code unchanged.** Record a decision card: the question is whether to change it, the choice is to leave it, the alternative is the reviewer's fix | `decision` |
| A finding you judge wrong | Leave it, and say why | `not_acted` |

Where a fix would itself meet a controversy criterion or an "Always ask" item, don't make it: record it as a decision card instead. When a finding could be either a hard violation or a judgement call, it's a judgement call.

`review.remarks` holds what the review found. A problem you found and fixed yourself while building isn't a review remark; mention it in `notes` if it matters.

Run the covering test files again after the fixes and commit. One review pass is enough. Run a second only when the fixes changed more code than the findings pointed at.

## 5. Finish

**Merge the current integration branch first, when it moved** (#269). Sibling tickets merge into the run's integration branch while you build; the brief names it as your base. A sibling that changed a rule, type or seam you depend on can leave your checks green and the merge gate red. Once your work is committed:

- Run `git merge-base --is-ancestor <integration branch> HEAD`. Exit 0 means it hasn't moved since your branch point, and `integration_merge` is `null`.
- Otherwise run `git merge --no-edit <integration branch>`. The worktrees share refs, so there is nothing to fetch. Resolve any conflict so both sides keep what they meant, and commit the merge.
- Record `integration_merge: {"branch", "commit"}`, where the commit is `git rev-parse <integration branch>` as you merged it.
- Everything below runs on the merged branch. A test or check the merge broke is yours to fix test-first.
- Check once more just before writing the record. If the branch moved again, merge again and rerun the covering tests and checks.
- A conflict you can't resolve without changing what another ticket owns is a design question: finish `blocked` with `design_question`.

1. Run the test files covering your change, and the guard tests, before the result file: the tests that check the whole tree rather than one seam, which a change to any script can break. Where the project has a test list for them (this plugin's own: `tests/run.sh --guard`, which runs the tests in `tests/guard.txt`), run it; where it has none, run the tests that scan every file. Name each test you ran in `tests.files`, and list every test you could not run, with why, in `tests.not_run` (`[{"test": …, "why": …}]`). Then the checks: `${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh run --worker`. With checks recorded it runs exactly those and prints their results, except a recorded check that is the run's suite command (its command equals what `checks.sh suite` prints): it skips that one and lists it in `not_run`, for `worker-suite.sh` below. With none recorded, pass the commands you found after `--` (`checks.sh run --worker -- 'npm test' 'npm run lint'`: one quoted argument per command), and its output says `no recorded checks (…): found …`. Its JSON output goes into the record's `checks` as it is. The working tree must be clean and every change committed.
2. **The full suite.** With everything committed, run `${CLAUDE_PLUGIN_ROOT}/scripts/worker-suite.sh run --timeout-minutes 9` in the foreground (Bash timeout 600000 ms). It runs the recorded suite on the suite host (`suite_host` in this machine's `host.json`) in a fresh clone, so it tests your commit, not the main checkout's branch. With no suite host it runs the project's gate workflow on your pushed branch instead (`where: "ci"`). Its JSON output goes into the record's `tests.full_suite` as it is: where it ran, the commit, and how it went; a `ci_run` in it also goes into `ci_runs`. Exit 0: green. Exit 7: the full suite failed, often in a test outside the files you changed. Read the log or `ci_run.failing_tests` it names, fix the failure test-first as you would a failing covering test, commit and run it again; you don't hand in `complete` while it is red. If you can't fix it, finish `failed` with what is left in `notes`. When the failure is the suite host's and not your code's (the suite fails before any test runs, at its build or setup, in a way no change of yours causes or can fix: a tool not on PATH there, a dependency missing), don't retry it or work around it: finish `failed` with `environment: {"why": …}` naming what is broken on the host. The ticket is then parked for the Artisan without counting an attempt (#423). On the suite host itself a "didn't answer" can't happen: it runs, so a `ran: false` there is a bug to report as a finding. Exit 19: the CI run gave no verdict; handle it as step 3 says for `worker-ci.sh` (wait on a run still going with `--wait-run <ci_run.run_id>`). Exit 17: nothing ran (no suite host and no gate workflow, or the suite host didn't answer): the guard and covering tests you ran in step 1 are what ran before hand-in, and `tests.full_suite` says so (`ran: false`, with `why`). Exit 16: no recorded checks; put its output in `tests.full_suite` as it is.
3. **Checks this machine can't run go to CI on your branch.** When the output has `ci_only` (a recorded check `needs:` a capability this machine lacks, such as `ci`), run `${CLAUDE_PLUGIN_ROOT}/scripts/worker-ci.sh run` once everything is committed, unless step 2 ran on CI for this commit: that run stands for these checks too, and its `ci_run` is already in `ci_runs`. It pushes your branch, dispatches the project's gate workflow there (with `ci_gate.worker_inputs`, if the config sets any) and waits for that run in the same call: give the Bash call its longest timeout (600000 ms) and pass `--timeout-minutes 9`; a 19 whose `why` says no conclusion within 9 minutes is a run still going, so call it again with `--wait-run <its run_id>`, which waits on that run rather than dispatching another. Exit 7 (red): read its `failing_tests`, fix test-first, commit and run it again; any other 19 (no verdict): run it once more, then finish `failed` with its `why` in `notes`. Repeat until it is green for your final commit. Put every run's output, red ones too, in the record's `ci_runs`, in order: they are the attempt's CI cost, and the verifier fails a commit without a green one. Open no PR. With no `ci_only`, skip this step.
4. Write the evidence record to the result path, in the shape in `${CLAUDE_PLUGIN_ROOT}/references/evidence-record.md`. **Write it even if you failed or are blocked.** A missing result file looks exactly like a crash. Include `plugin_version` (the plugin version you ran: the version directory in `${CLAUDE_PLUGIN_ROOT}`'s path) and `skills` (every skill you invoked through the Skill tool, by full name, here `mattpocock-skills:tdd` and `mattpocock-skills:code-review`): the verifier fails the attempt when the version isn't the run's, or either skill is missing.
5. End with one line: status, commit and result path.
