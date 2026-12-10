# Findings shared between workers

How a fact one worker turns up reaches the workers it concerns, and why design never travels that way. Tested in `tests/findings.test.sh` and `tests/run-ticket.test.sh`; the commands are in `scripts/findings.sh`.

## The worker's side

- A worker is started with `--name worker-<ticket>` and `--settings '{"crossSessionInbound":"accept"}'` (`run-ticket.sh`). The setting has to be passed on the command line: a project-level one is ignored.
- It appends each finding, one JSON object per line, to `$ARTISAN_FINDINGS_FILE` (`results/findings/<ticket>.jsonl`) **the moment it finds it**, not at the end: `{"title", "why", "blocks": [ticket ids]}`, `blocks` naming the tickets the fact concerns. The wait script watches that folder, so the orchestrator hears at once.
- A finding about a failing script can name its cause: `"script"` (the script that failed, such as `worker-suite.sh`) and `"error"` (the error it gave). A worker that knows its finding repeats one already filed for triage in this run names that ticket in `"same_as"` (its number). Its brief lists the tickets the run has filed for triage so far, with each one's title and any `script` and `error` (`run-ticket.sh`, from `findings.sh known`, #738). Either way a repeat is added to the first ticket instead of filing another (below).
- When the project has a board (`tracker.board`, `references/tracker-board.md`), a finding filed for triage takes its board fields from the worker's ticket. A worker whose finding belongs elsewhere names the value by the project's own rule for that field (its `docs/agents/issue-tracker.md`, such as "pick the Area the fix lives in"): `"fields": {"Area": "<value>"}` in the line. Leave it out to inherit the ticket's.
- A message that starts `FINDING from #<n>` is a fact from another ticket's worker, relayed by the orchestrator. One that starts `FINDING from <source>` without a `#` (such as `orchestrator-w1`) is a fact the orchestrator found itself (#735). Either kind arrives at the worker's next tool call. Take it as given, build on it, and don't reply to it.
- **Design never goes between workers.** A worker that needs a design or interface change to something another ticket owns stops, writes its question and recommendation in the result file's `design_question` (`references/evidence-record.md`), and finishes `blocked`.

## The orchestrator's side

After every wake, once the sweep has logged new findings (`wait-any.sh` reports `grew results/findings/<t>.jsonl`):

1. `findings.sh pending $RUN` lists each (finding, target ticket) not yet handled, with an action.
2. For `relay`: `SendMessage` the line's `message` to its `name`, then `findings.sh mark $RUN <from> <seq> <target> relay`. Only the in-flight workers a finding concerns get it.
3. For `comment` (the target hasn't started, or is blocked with the Artisan): `mark … comment`. The target's worker reads it on its ticket.
4. For `triage` (the target has finished): `mark … triage` files a `needs-triage` ticket, off every frontier (through `tracker.sh`, so with a board it goes on it, with the finding's `fields` or its ticket's), and comments on the finding's ticket. Nothing is relayed to a finished ticket.
   A finding with the same cause as one already filed for triage in this run files nothing new (#615). Same cause means its `same_as` names that ticket, or both findings give the same `script` and the same `error`, whitespace aside. `mark … triage` then comments on the first ticket (who saw it again, when, and the finding) and on the finding's ticket, and the relay records the first ticket in `same_as`. A different cause still files its own ticket. Findings from other runs are not matched.
5. `mark` comments on both tickets and writes the state file's `relays` and a `finding` event, once; marking again does nothing.
6. When a worker's result comes in, read its `notes` and `unsure` for facts it recorded but didn't act on. For each, `findings.sh add $RUN <from> "<title>" "<why>" <tickets it concerns>` logs it like any finding; then handle it as above.

## Reaching the Artisan mid-wave

The Run chat hears of each finding and question while the wave runs, without pausing it (#603). Once the sweep has logged one, `wave.sh wait` waits `ARTISAN_FINDINGS_SETTLE` seconds (default 30) for the ones that come with it. Then it prints one line each (`finding from #<t>: <title> (why: <why>)`, or `question from …` for a question) and returns, the orchestrator still running. Each is printed once, by whichever waiter sees it first (`findings.seen`). The chat relays each to the Artisan in one line, starts the wait again and ends its turn. The wave digest lists the wave's findings and questions with what became of each (`findings.sh table <run> --wave <n>`), and the end gate packet lists the whole run's (`findings.sh table <run>`).

An **open decision a worker finds in another ticket** isn't a finding to relay or comment: the worker files it with `questions.sh file --ticket <that ticket> --criterion 8 … --non-blocking --raised-by finding --from <its own>` (`references/open-decisions.md`), whose findings line names no ticket in `blocks`. The sweep logs its `guardrail-fired` and, when that ticket is in the run, records the open decision on it (`tickets.<n>.questions`, not blocking) so `questions.sh sync` reads its ruling. Nothing blocks that ticket unless the Decision chat's ruling asks for the block (`Add the block:`), which `sync` then adds (`references/worker-questions.md`). Tested in `tests/finding-open-decisions.test.sh`.

A finding whose `blocks` is empty, missing or null is listed once with `target` `""` and action `triage`; `mark <run-dir> <from> <seq> "" triage` files it for triage like any other finding and is recorded once (#467). A `blocks` that isn't a list is skipped, and so is an open-decision question line, which `questions.sh` filed already. `mark` posts no comment on a finding's source when its `from` is not a ticket number (an orchestrator's, `orchestrator-w1`); it files, relays or comments on the target as for any finding and records it once (#592).

## Design stops

The sweep reads a blocked result with a `design_question`: the ticket stays `blocked`, a `design` decision (the question and recommendation) is queued for the Artisan, and `lessons` gets a `slicing` lesson (a ticket that needed design from another is a slicing fault, for the retro). The orchestrator posts the question on the ticket and does not retry it. Nobody negotiates the answer between workers.
