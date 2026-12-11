# Two chats through the tracker

One chat is the default (ADR 0002, amended 2026-11-21). A chat that holds both decisions and runs needs no second chat: the tickets filed during a run (findings, `needs-triage`) are listed in each wave report and in the run report, and the chat offers triage. A wave report that arrives during a grill waits until the grill pauses.

A second chat is optional, for an Artisan who wants to decide while a run goes on. Then the **Run chat** drives runs and the **Decision chat** runs triage and holds requirements discussion and writing. They share nothing but the tracker: a direct message is only a **doorbell** naming an issue or plan, and never carries content. `${CLAUDE_PLUGIN_ROOT}/scripts/chats.sh` does the work; `tests/chats.test.sh` and `tests/gate.test.sh` test it against the fake `gh`. Skills cite this file rather than copying it.

## Who writes what

| Thing | Written by | The other chat may |
|---|---|---|
| Incoming tickets: triage labels, outcomes, `ready-for-agent` | Decision chat | read; the Run chat files findings as new tickets |
| `plan` issues: their tickets | Decision chat | read |
| `plan` issues: the plan step | Run chat | read and approve |
| Runs: state files, integration branches, merges | Run chat (via orchestrators) | read the digest |
| `review-gate` issues | Run chat (via orchestrators) | read and act on |

Either chat can approve a plan or act on a gate. The Decision chat never reads a run's state file: what it needs from a run is on the tracker.

## In-run tickets

| Step | Who | Call |
|---|---|---|
| Mark every ticket in the approved scope `in-run`, with one comment naming the run (`<!-- artisan-agent:run <id> -->`) | Run chat, right after `state.sh init` | `chats.sh label-run --repo R <run folder>` (once; repeating changes nothing) |
| Before triaging, editing or relabelling any ticket | Decision chat | `chats.sh guard --repo R <issue>`: exit 6 and a line naming the run if the ticket is `in-run`. Refuse, say so in one line, and offer a comment or a new ticket instead |

A ticket leaves the run by its own rules (`deferred`, closed); the label is not the Decision chat's to remove.

## Sending work to the Run chat

"Send #345 and #346 to engineering" in the Decision chat: `chats.sh send --repo R 345 346`. It creates a `plan` issue (title `Plan: send #345, #346 to engineering`) with those tickets as sub-issues and nothing else: no models, estimate or gates, because the plan step is the Run chat's. It refuses (6) a ticket that is `in-run`, closed or missing, and reuses the open plan with the same title. Tell the Artisan the plan's number and ring the doorbell as in [The doorbell](#the-doorbell) ("plan #347 waits for you").

## The doorbell

Only with a second chat. After filing a ticket, or queuing a plan, a chat looks up the other chat by its name (**Run chat** or **Decision chat**) among the live sessions on this machine (`ListAgents`). It messages the ticket or plan number (`SendMessage`, number only, no content) only when exactly one live session has that name. With none, or with two or more (a name two sessions share can't be told apart), it says in one line that it couldn't ring, for example `Couldn't ring the Run chat (2 sessions share the name); #412 is on the tracker`, and goes on: the tracker stays the record. A chat never rings itself, and with one chat there is no one to ring.

## The sweep

Each chat runs `chats.sh sweep --repo R --chat run|decision` (the names from before the rename, `engineering` and `product`, still work) on the wakes that already happen: the Artisan typing, a wave's background wait ending, a resume. No chat sets a recurring wake-up for it; a chat that is idle is not woken to sweep. `chats.sh due` says whether the last sweep is older than `sweep_minutes` (default 5), for a chat that wants to skip a sweep made moments ago. It is a few `gh` queries and local files, never a transcript. A wake that came from a clock or a notice, not the Artisan typing, passes `--idle`.

It prints, in order:

| Section | Both chats | Content |
|---|---|---|
| Review gates | yes | open `review-gate` issues from the tracker, batched by job and role (`--role` keeps one role's, for a pair) |
| Gates closed on GitHub | yes | the one-line announcement below, once per chat |
| Changes | yes | a changed guardrail source (team, product or individual) or a newly installed plugin version, as "applies from the next wave". The first sweep records the baseline and announces nothing |
| Incoming for triage | Decision chat only | open `needs-triage` tickets not yet announced to this chat, oldest first, open decisions and worker questions (titles `Open decision in #N:` and `Question from #N:`) before the rest; each line gives the number, title and who filed it (the worker, run, a finding's source such as `orchestrator-w1`, a retro or a person). The chat's sweep record keeps what it announced and forgets a ticket once it leaves `needs-triage` |
| Plans waiting for Engineering | Run chat only | `plan` issues not yet in a run, oldest first |
| Decisions waiting | Run chat only | the waiting decisions in a run's state file |

Then `ACTION` lines for the chat to act on (`gates`, `announce-changes`, `triage <issues>`, `start-plan <issue> approve-envelope|envelope-approved`), and, with `--idle`, a `notify: <text>` line when a decision waits that no earlier sweep notified (a gate, a plan needing its envelope approved, or, in the Decision chat, an open decision or worker question waiting in `needs-triage`; other incoming tickets are listed, never notified). Each decision a run is parked on (budget, usage reserve, gate, an orchestrator that exited without finishing its wave, #171) gets its own `notify:` line at once, `--idle` or not, naming the run, the decision and the answer it needs, for example `notify: Artisan Agent: run r1 needs decision 2: Dispatch is parked: … raise the ceiling, or stop? Answer: resume, raise or stop` (#701). A later sweep doesn't notify it again. Send the text with the PushNotification tool. When the sweep surfaces something only the Artisan can decide (a gate, a plan needing its envelope approved, a run's decision, a worker question, a non-empty Incoming for triage section naming the triage queue), the chat ends its turn with the `Waiting on you:` line ([Waiting on you](#waiting-on-you)). The sweep remembers what it has notified in `.artisan-agent/runs/.chat/<chat>.json` (git-ignored, each chat's own) and forgets it once the decision is answered.

## Waiting on you

The Agent Cockpit's agents pane flags a chat as **needs input** when the last text of its turn has a line of its own starting `Waiting on you:` (any case; it may be bold), and shows the rest of that line as what the chat waits for. Anything the Artisan types next clears the flag. Both chats use it the same way:

- **When a chat ends its turn needing the Artisan to decide or do something, its final line is `Waiting on you: <what, naming the issue>`**, for example `Waiting on you: approve the wave 2 plan (#347)` or `Waiting on you: rule on #31 (worker question from #12)`. When several things wait, name the most pressing one and say how many more (`Waiting on you: gate #41 and 2 more decisions`).
- **A Decision chat sweep with an Incoming for triage section ends its turn with the line naming the triage queue**, for example `Waiting on you: triage the incoming queue (#316, #317 and 1 more)`, until the tickets are triaged; the section lists each ticket once, so the chat keeps the line while they wait.
- **Handing work to the other chat is not waiting on the Artisan.** A turn that only rings a doorbell, runs `chats.sh send` or files a question for triage doesn't add the line.
- **A chat that is only reporting progress doesn't add it.** That covers a wave still running, a launched wave, or a sweep with nothing for the Artisan.
- **When the Artisan says to hold** ("hold", "not now", "later"), reply without the line so the flag clears. Add it again only when the chat next ends a turn waiting on them.

Skills cite this section rather than copying it.

## Plans queued behind the run lock

A run request that arrives while a run holds the lock waits as a `plan` issue (`guard/queue-plan.sh`, or the Decision chat's `send`). When the lock frees, **the first sweep** of the Run chat names the oldest plan that is startable (not blocked by an open plan, with a ticket not yet in a run) and prints `ACTION start-plan`; younger plans show "queued behind #N". The chat starts the plan step for it (`${CLAUDE_PLUGIN_ROOT}/skills/implement-plan/SKILL.md`, step 3; `resolve-scope.sh` reads the plan back) and puts **the run envelope** (waves, models, estimates, budget) in front of the Artisan to approve, as a table. Only one plan starts per lock.

A queued plan skips that approval only if its envelope was approved before it was queued: the chat that got the approval records it with `chats.sh approve-envelope --repo R <plan issue>` (a comment, `<!-- artisan-agent:envelope-approved -->`); the sweep then prints `envelope-approved` and the chat goes straight to starting the run. A plan from the Decision chat, or a plan left by the run-lock hook, never has it.

## A plan approved in the other chat

Plan approval is on the tracker, so either chat can give it, and the other honours it. The chat that approves a plan's envelope records `approve-envelope`; the Run chat's sweep treats that as given. It never asks the Artisan the same question twice.

## Gates closed by hand

A gate (`review-gate` issue) the Artisan closes on GitHub is approved at the next `gate.sh sync` (the Run chat's sweep calls it for each run with an open gate), by "Artisan (closed on the tracker)", every undecided card kept. The sync records which cards were undecided (`review_gates[].closed_on_tracker`, `carried`; event `gate-approved` carries both) and comments once on the issue:

```
Gate #41 closed on GitHub: treated as approved; 3 undecided cards carried to the end gate
```

Either chat's sweep announces that line from the tracker, once. `gate.sh carried <run folder>` is the table of those cards, which **the end gate lists** for the Artisan to decide.

## The gate listing

`gate.sh list [<run folder>]` and the sweep's gate section both read open `review-gate` issues from the tracker (`chats.sh gates`), replacing #65's listing from one run's state file, so it works for both chats and several runs. A gate's role is read from its packet's header table; its job is 13 for a slice gate and `unassigned` for a kind that doesn't name one.
