---
name: craft
description: The pipeline's front door. Takes any request in plain words, proposes one of four routes (Effort, Feature, Small change, Bug) by the route test with the reason, and lets the Artisan approve or change it before anything starts. Drafts the ticket for a Small change or Bug; names the exact command to type for typed-only steps. With an open run, hands over to /artisan-agent:implement-plan. Use when the Artisan says what they need and doesn't name a skill, e.g. "I want to add...", "this is broken", "where do I start", "craft this".
disable-model-invocation: true
---

# Craft

The front door. The Artisan says what they need in plain words; you propose a **route**, they approve or change it, and only then does anything start. Every underlying skill stays directly usable without you: you are a convenience, not a requirement.

Wherever you put something in front of the Artisan, follow `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md`: lead with the problem, arrive with a recommendation, show the reasoning and the strongest rejected alternative. Use `GLOSSARY.md` vocabulary ("pipeline", never "workflow") and respect `docs/adr/`. Tracker commands come from `docs/agents/issue-tracker.md`; label strings from `docs/agents/triage-labels.md`.

## 1. Check for an open run first

Look for a run that is open in this repo: a run folder under `.artisan-agent/runs/` that isn't finished, or an open `plan` issue the Artisan has approved. If one exists, tell the Artisan in one line (`${CLAUDE_PLUGIN_ROOT}/scripts/run-digest.sh --line` prints it) and ask whether this request is about that run or new work. For the run, hand over to `/artisan-agent:implement-plan` with no arguments (that resumes the run), which owns resume and opens with the digest; don't summarize its state yourself. A new request then continues below, and an approved small item may be added to that run (section 4).

## 2. Propose a route by the route test

Take the request as given. Read what you need from the repo and tracker to answer the test; never ask the Artisan for a fact you can look up. Apply the test **in this order** and stop at the first answer:

1. **Can the destination and the acceptance criteria be stated now?** If not: **Effort**.
2. **Does it need more than one ticket?** If yes: **Feature**.
3. **Otherwise**, one ticket: a **Bug** if something is broken (it did work, or should, and doesn't), else a **Small change**.

**When unclear, propose the bigger route** (Effort over Feature, Feature over Small change) and say why. A request that is partly clear is not clear. Don't ask a string of questions to resolve it: pick, state the reason, let the Artisan correct you.

Put the proposal in front of the Artisan as one message:

- the route and **why**, naming which test answer decided it and the part of the request that decided it (rule 3 in ARTISAN.md);
- the strongest alternative route and why it lost;
- the **design question**: does the change alter what a persona sees or does at any journey step? Give your answer and the step that decided it (a bug fix that leaves the journey as it is answers no). The Artisan approves it with the route, so it costs no extra step, and craft records the answer with the route: in the ticket you draft (section 4) or, for Effort and Feature, in the one line you hand over with the first command. If they change it, adopt their answer;
- the **CI question**, beside it: does the change add something the architecture sketch in `.artisan-agent/ci.md` lacks, such as a component, a stack, I/O a component owns, a user journey a component serves, or a deploy target? Give your answer and the sketch row that decided it. The Artisan approves it with the route and craft records the answer, as with the design question. A yes on a Small change or Bug adds a CI acceptance criterion to the ticket (section 4); on Effort and Feature, `/artisan-agent:to-spec` picks it up in its CI impact section. For a big shift, such as a new deploy target or a second stack, also recommend rerunning `/artisan-agent:ci`. When `.artisan-agent/ci.md` holds no architecture sketch there is nothing to compare against: leave the CI question out. The question is advisory and blocks nothing;
- the steps of the route with the **exact command** for each (below);
- a prompt to approve or change the route. If they change it, adopt their route without argument.

Start nothing before they answer.

## 3. The routes

Name our replacements as `/artisan-agent:<name>` always, even when the skill ships in a later release. Name upstream skills that are typed-only in full as `/mattpocock-skills:<name>`. When you name a step, give the command the Artisan types, not a description of it.

**Effort** (foggy; no statable destination):

1. `/mattpocock-skills:wayfinder`: map the effort. Typed only (only the Artisan can invoke it), so the Artisan types it. Experience questions are ordinary map tickets; `wayfinder` itself stays as it is.
2. `/artisan-agent:design`: when the design question is yes, design the change to the experience between the map and the spec. Skip it when the answer is no.
3. `/artisan-agent:to-spec`: turn the decisions into a spec.
4. `/mattpocock-skills:to-tickets`: slice the spec into tickets. Typed only; the Artisan iterates the slicing until happy, so approval of the slices happens there.
5. `/artisan-agent:to-plan`: chunk the tickets into plans.
6. `/artisan-agent:implement-plan`: run them.

**Feature** (clear, more than one ticket):

1. `/artisan-agent:grill`: settle the decisions, writing terms and ADRs as they settle. When the design question is yes, it adds an experience pass that settles the journey diff in words.
2. `/artisan-agent:design`: when the design question is yes, design the change to the experience before the spec. Skip it when the answer is no.
3. `/artisan-agent:to-spec`
4. `/mattpocock-skills:to-tickets` (typed only; the Artisan iterates the slicing).
5. `/artisan-agent:implement-plan`. Offer `/artisan-agent:to-plan` between 4 and 5 only if the Artisan wants chunks; don't push it.

**Small change** (clear, one ticket): draft one ticket with acceptance criteria, section 4. When the design question is yes, run a light design stage while drafting the ticket, usually a prototype (`/artisan-agent:design` says how); when no, there is no design step.

**Bug** (one ticket, something is broken): run `/mattpocock-skills:diagnosing-bugs` yourself (through the Skill tool) to reproduce it and find the cause, then draft one ticket whose acceptance is a failing test, section 4. The design stage is skipped unless the fix changes the journey; if diagnosis shows it does, the answer to the design question is yes and a light design stage runs while drafting.

The Artisan can start `/artisan-agent:design` at any time, inside or outside a route.

For Effort and Feature, you hand the Artisan the first command and stop. You don't run `wayfinder`, `to-tickets`, `grill` or `to-spec` for them. At each step the Artisan finishes, if they come back to you, name the next command again.

## 4. Drafting a ticket (Small change and Bug)

Draft the ticket as the Artisan would want to approve it, following the durable-brief guidance in `${CLAUDE_PLUGIN_ROOT}/skills/triage/AGENT-BRIEF.md`: what to build and why (the problem first), no file paths or line numbers that will rot, and acceptance criteria as a checklist an agent can verify.

- **Small change:** the problem, the behaviour wanted, and acceptance criteria that can each be checked. If you can't write checkable criteria, the destination isn't statable: go back to section 2 and propose the bigger route.
- **Bug:** after `diagnosing-bugs` finishes, the ticket carries the **reproduction** (the exact steps or command and what is observed against what is expected), the **cause** found, and acceptance written as a **failing test**: "a test that reproduces the bug fails before the fix and passes after, and the suite stays green". Name the seam the test belongs at. If diagnosis can't reproduce the bug or find a cause, say so and propose the way forward (more evidence, or a bigger route); don't draft an unprovable ticket.

Put the approved answer to the design question in the ticket, in one line, and the answer to the CI question when craft asked it. When the CI question is yes, add a CI acceptance criterion: the checks the new thing needs (unit tests always, integration tests where it owns I/O, end-to-end tests where it serves a user journey) are in place, and the ticket also updates `.artisan-agent/ci.md` so the sketch stays current. Show the draft and wait for approval or edits. Don't file anything first.

**Once the Artisan approves it**, create the issue and apply `ready-for-agent` (plus `bug` or `enhancement` as the category) in one step. A ticket the Artisan approved **skips triage**: don't apply `needs-triage` and don't ask them to approve it twice. Don't start running it.

Then say it is filed and waiting, and offer the ways to run it:

- **alone:** `/artisan-agent:implement-plan #<n>`;
- **as a batch** with other `ready-for-agent` tickets: `/artisan-agent:implement-plan` naming them;
- **added to a larger run:** if a run is open (section 1), hand over to `/artisan-agent:implement-plan` with the ticket for it to add to that run's scope.

Nothing runs until the Artisan picks one. If a run is open and they pick it, or ask you to "just run it", invoke `/artisan-agent:implement-plan` through the Skill tool with the ticket so it opens or extends the run through its own plan approval.

## Boundaries

- Never skip the route approval, even for an obvious request. One line is enough when the route is obvious, but the Artisan still says yes.
- Never touch an issue the Artisan didn't approve you to file.
- Don't start implementing anything yourself. You route, diagnose (Bug) and draft.
- If the Artisan corrects your route or repeats themselves, offer to keep it: "make this a guardrail?" (ARTISAN.md rule 5).
