# The run state file

The state file is the record of a run's plan, progress and evidence that lets any fresh session carry the run on. This page is its one definition. The scripts that read and write it are in `${CLAUDE_PLUGIN_ROOT}/scripts/`: `state.sh` (create, lock, record events), `sweep.sh` and `reconcile.sh`. They need `bash` (3.2 is enough), `git`, `jq`, and `gh` for the reconciler.

## Where it lives

```
<main checkout>/.artisan-agent/
  config.yml                       committed: the project's settings
  runs/                            gitignored: working state
    <run-id>/
      state.json                   the state file
      state.lock                   the writer lock, while held (a symlink to the holder's pid)
      results/
        <ticket>.<n>.result.json   attempt n's result file: the worker's evidence record (references/evidence-record.md)
        <ticket>.<n>.exit.json     attempt n's exit record: the worker ended (written by run-ticket.sh, even on a crash); an orchestrator's or verifier's also has its session `name` (#189)
        orchestrator-w<w>.<n>.*    the same two files for wave w's orchestrator; its result file is the wave report
        findings/<ticket>.jsonl    the worker's findings, one JSON object per line
      workers/<id>.<n>/            per session: runner.pid, session.pgid, prompt.md, output.json, logs (scripts/README.md)
      prompts/<id>.<n>.md          the prompt wave.sh or verify.sh wrote for each session (verify-<t>.<v>.criteria.json: a verifier's criteria)
      prompts/<ticket>.<n>.failure.md  a retry's failure evidence from attempt n-1, also in its prompt
      prompts/<ticket>.<n>.from        the branch head attempt n's unverified work starts after; an attempt handed a vanished one's work keeps that one's (#833)
      verify/<ticket>.<n>.evidence.json  the evidence contract verify.sh judge built for attempt n; <ticket>.<n>.comment.md, posted on a fail
      merges/<ticket>.<n>.suite.log  the full suite's output after merging; <ticket>.comment.md, the evidence posted
      workers/orchestrator-w<w>.<n>/transcript.path  the orchestrator's transcript (its SessionStart hook), for drain.sh check
      workers/orchestrator-w<w>.<n>/handoff.json     the hand-off marker its PreCompact hook left
      .digest-seen                 the last event seq the chat was shown in the run digest (run-digest.sh)
      findings.seen                how many entries of `findings` a `wave.sh wait` has already printed, so each wakes the chat once (#603)
      waiter.pid                   "<pid> <orchestrator-id> <attempt>" while a `wave.sh wait` waits on that orchestrator; status and the digest check the pid is alive (#237)
      status.json                  the run status file: one line for a display, rewritten with the state file (#192, "The run status file" below); nothing in the plugin reads it
```

Beside the repo, never inside it: `<repo>-wt/run-<run-id>/` is the run's integration worktree (the integration branch checked out; every merge happens here, detached from the branch while its gate runs, #788) and `<repo>-wt/<run-id>-<ticket>.<n>/` each worker's worktree, removed once its ticket merges. `scripts/wave.sh` makes and removes them.

The run folder is always in the main checkout, never a worktree: `state.sh run-dir <run-id>` prints it from anywhere in the repo. `state.sh init` refuses a run folder git does not ignore.

## Rules

- **Schema version.** `schema_version` is `1`. Every script refuses to read or write a file whose version is not the one it knows. Only a **breaking** change bumps it:
  - **No bump:** adding an optional field that older scripts ignore and newer scripts treat as defaulted when it is missing. Every field in "Optional fields" below was added this way.
  - **Bump:** removing or renaming a field, changing a field's meaning or type, or making an optional field required.
  - **A bump ships with one of two things:** a migration that brings an older run's state file forward on read, or a refusal that names the plugin version the run started on (the first entry of `waves` with a `plugin_version`, which `wave-start` records) and tells the Artisan to finish the run on that version. Never a bare "wrong schema version". `state_version_message` in `scripts/lib/state-lib.sh` writes that refusal for every script. A run with no wave recorded gets the same refusal without a version to name.

  Why additive changes must not bump: every script refuses any version but an exact match, and plugin auto-update applies a new version from a run's next wave, so a bump in an ordinary release would strand runs in progress between waves. `tests/state-compat.test.sh` holds the rule: a version-1 file with an unknown extra field is accepted, and one missing each optional field is read with the defaults below.
- **One writer.** A writer holds `state.lock`, a symlink whose target is its pid. The orchestrator holds it while a wave runs, the chat between waves. `wave.sh launch` hands the chat's lock to the orchestrator's runner (`run-ticket.sh --lock-from`) before the orchestrator's session starts, the runner exports its own pid to that session as `ARTISAN_WRITER_PID`, and once the orchestrator exits the lock is stale and `wave.sh status` takes it back for the chat. Otherwise: take it with `state.sh lock <run-dir> <pid>` using a long-lived pid (the session's process, not a one-off shell) and export `ARTISAN_WRITER_PID=<pid>` so every script call writes under it. A call with no lock held takes it for itself and releases it. Anyone else is refused with exit status `3` and the holder's pid. A lock whose pid is dead is stale; the next writer removes it and carries on.
- **One-step rewrite.** Every write produces the whole new file as a temp file in the run folder, checks it is valid JSON of this schema version, and renames it over `state.json`. An interrupted writer leaves a stray `.state.json.tmp.<pid>` and the previous state file untouched. A write that changes nothing is skipped, so the file is only rewritten when an event happened.
- **Files are the truth, git and the tracker are the facts.** Result files, exit records and findings files say what workers did; git says what is merged; the tracker says what is open and what blocks what. The state file is rebuilt from them by the sweep and the reconciler, and running either twice on the same inputs changes nothing.

## Events

Each event is one `state.sh` call (the file is rewritten once per event):

| Event | Call | Effect |
|---|---|---|
| wave starts | `wave-start <run-dir> <wave> <plugin-version> <team> <product> <individual>` (called by `scripts/guardrails.sh wave-start`, which fetches the sources) | records the wave's plugin version and guardrail source commits (`-` for a level with no source) |
| dispatch | `dispatch <run-dir> <ticket> <worker-pid> [deadline-epoch]` | `in_flight`, attempts + 1, pid, deadline (default: now + the ticket's `caps.deadline_seconds`; a dispatch with neither is refused). Attempt n's files are named `<ticket>.<n>.*`, with n the ticket's `attempts` after dispatch, so a retry never reads an earlier attempt's files |
| result | `sweep.sh <run-dir>` | reads result files, exit records, deadlines and pids; logs findings |
| verifier started | `verify.sh start <run-dir> <ticket>` | appends to `verifications`; event `verify` (`ticket`, `attempt`, `verifier`); once per verifier: while the attempt's verifier is running, is waiting to be judged, or has passed, starting again writes nothing, unless the Artisan changed the ticket's criteria since (`gate-action.sh` rewrite, split or drop-criterion mark the judged verifier `superseded: true`, #400): then the next starts on the same commit |
| verified | `verify.sh judge <run-dir> <ticket>` | stores the evidence contract in `evidence` (`references/evidence-contract.md`), logs both sessions' cost; event `verified` (`ticket`, `attempt`, `verifier`, `verdict`, and `met`, `total` or `reason`; `gate`: the criteria checked by the merge gate, when there are any, #174; `after_merge`: the criteria measured after merge, moved to the Human check, when there are any, #244) |
| evidence stored directly | `evidence <run-dir> <ticket> <evidence.json>` | stores the ticket's evidence |
| merge | `merge <run-dir> <ticket> <merge-commit>` | `merged`, merge commit recorded |
| closed on the tracker | `closed <run-dir> <ticket>` | `tracker_closed` set |
| any other event | `event <run-dir> <json>` | logged in `events` |
| decision waits | `decision <run-dir> <decision.json>` | adds to the decision queue |
| decision answered | `decide <run-dir> <id> <choice> [--by] [--job] [--why] [--level] [--reach] [--area] [--confidence] [--redirect] [--note]` | a waiting decision decided as a decision record; 6 when it is not waiting (`references/gate-actions.md`) |
| orchestrator spend | `cost <run-dir> <usd>` | adds to `costs` |
| number overridden for this run | `override <run-dir> <key> <value>` | changes `plan.config` and records `plan.overrides`; `.artisan-agent/config.yml` is never written |
| a running plan's ticket `expected_files` or the plan's `gates` changed (#700) | `set-plan <run-dir> [--by NAME] <ticket> expected_files [path...]`, `set-plan <run-dir> [--by NAME] gates <gates-json>` | the field replaced and one `plan-set` event logged; 2 an unknown field, a gate that is not slice, risk or end, a slice gate with neither `slice` nor `after` or a risk gate without `after` and `tests` (#733), 4 a ticket not in the plan, 6 a slice or risk gate dropped, or moved to another position (its id is `<kind>-<position>`), while its review is open in `review_gates` or a ticket's `gate_waits` names it (#733), 3 the lock held by another writer |
| anything else | `update <run-dir> <jq-filter> [jq args...]` | a locked, one-step jq rewrite |

## Fields

Top level:

| Field | Level | Meaning |
|---|---|---|
| `schema_version` | top-level | `1` |
| `run_id` | top-level | the run's id, also its folder name |
| `repo` | top-level | `owner/name` on the tracker |
| `plan` | top-level | the approved plan, as approved (below) |
| `tickets` | top-level | per-ticket progress, keyed by ticket number as a string (below) |
| `integration` | top-level | `branch`: the run's integration branch; `merges`: `[{ticket, commit}]` in merge order; `worktree` and `base`, once `wave.sh start` has made the integration worktree |
| `findings` | top-level | the findings log: each line of each findings file, as `{from, seq, ...the worker's object}` (`{from, seq, raw}` if the line is not a JSON object), plus `wave`, the wave the sweep logged it in (absent before #603 or before the first launch); `findings.sh table` lists them per wave for the wave digest and the end gate packet |
| `relays` | top-level | each finding handled: `{from, seq, target, action: relay\|comment\|triage, issue, at}`, plus `same_as` (the ticket it was added to) when a triage finding had the same cause as one already filed, written by `findings.sh mark` (`references/findings.md`) |
| `lessons` | top-level | lessons noted during the run for the retro: `{kind: "slicing", ticket, note, at}`, written by the sweep when a worker stops for a design question; `{kind: "guardrail", gate, card, ticket, choice, guardrail_level, reach, area, by, at}`, when the Artisan makes a card a guardrail at a gate |
| `findings_read` | top-level | per ticket, how many complete lines of its findings file are already logged |
| `pushed` | top-level | the ticket branches the plugin pushed to the project's remote, keyed by branch (#211): `{ticket, remote, sha, by: worker-ci\|move, at, failed?: {tries, why, at}}`. `move.sh out` records each branch it pushes; `worker-ci.sh run`, in a run's worker, leaves a note under `pushed/` that `pushed.sh prune` folds in (the newest push wins). `pushed.sh prune` (`wave.sh close`, every sweep) deletes a branch once its ticket is closed or has left the run, and only while its remote tip is `sha` or a commit merged into the integration branch; then the entry goes. A tip someone else moved is left on the remote and the entry goes with a warning; a failed delete stays with `failed` and the next sweep tries again. `move.sh in` sets each `remote` to the remote the run came through |
| `costs` | top-level | `workers_usd` (sum of tickets' `cost_usd`), `orchestrator_usd`, `total_usd` |
| `decisions` | top-level | the queue of decisions waiting for the Artisan: `{id, kind, ticket?, question, status: "waiting", at, ...}`; |
| `waves` | top-level | per wave started: `{wave, started_at, plugin_version, guardrails: {team, product, individual}}`, each a source commit or `null` |
| `frontier` | top-level | tickets dispatchable now, as last computed by the reconciler |
| `review_gates` | top-level | every review gate opened (or folded, #241): `{id, kind, slice, title, role, issue, tickets, dependents, cards, uncertainties, triaged?, status: open\|approved\|redirected\|bypassed\|deferred\|empty\|folded, left_run?, folded_into?, folded_at?, carried?, answered_with?, why?, opened_at, approved_at?, decisions, reworks, guardrails?}` (`guardrails`, `[{guardrail: "area:<name>", area}]`, on a risk gate an area's settings opened; `uncertainties`, `[{uncertainty, ticket, from: worker|verifier, text}]`, numbered as the packet lists them; `triaged`, `[{card|uncertainty, ticket, question, by, at}]`, each item sent to the Decision chat with `gate-action.sh triage`, #232); each decision a decision record with its job and who made it (`references/review-gates.md`); a redirect, bypass or deferral adds `redirect`, `bypass` or `deferral` (`{by, at, why?, notes?, released?, mode?, ticket?}`) and `answered`, every action in order (`references/gate-actions.md`) |
| `exception_gates` | top-level | every exception gate opened (`scripts/gate-action.sh`): `{id: "exception-<decision id>", kind: "exception", reason: gave-up\|red-check\|unmeetable\|environment\|blocked, title, headline, ticket, tickets, decision, dependents, issue, status: open\|decided\|bypassed\|deferred, downstream, opened_at, outcome?, bypass?, deferral?, answered, guardrails?}` (`references/gate-actions.md`); `guardrails` (`[{guardrail, area?}]`) when the exception decision named the guardrail that raised it; `unmeetable` (`[{criterion, why, verifier_why}]`) on one whose reason is `unmeetable` (#186) |
| `exception_gates[].outcome.close_pending` | gate | `true` after a retry ruled on the gate's decision (`lever.sh decide` or `state.sh decide`, #920), until a sweep has commented on and closed the gate issue; absent otherwise |
| `halted` | top-level | `null`, or, once a wave failed whole, every ticket blocked and none verified (or the Artisan answered an `orchestrator-exit` decision `halt`), `{wave, tickets, reason, at}`. `wave.sh launch` refuses while it is set; `--resume` (the Artisan's decision) sets it back to `null` |
| `orchestrators` | top-level | every orchestrator launched, in order: `{id, wave, attempt, name, launched_at, chat_pid}` (`chat_pid` the chat holding the run during the wave, #192; `name` its session's name, #189: `<repo> · Wave <n> · <plan title>`, with ` (resumed)` or ` (handoff <k>)` on a later attempt at the wave; absent before #189), plus `cost_usd` once `wave.sh status` has seen it end, `exit` once its exit was judged (#171: `{clean: true, at}` (+ `parked: "ci"`, #823), `{clean: false, cause, decision, at}` with an `orchestrator-exit` decision queued, or `{clean: false, cause, restart, at}` when it was restarted without a decision (#707); judged once, by its runner's exit hook, #184, or else by `wave.sh status` or `launch`), and `handoff` (`{reason, percent, at}`) when it handed its wave to the next one (`drain.sh handoff`; `skills/implement-plan/references/context-drain.md`). Its pid is in `workers/<id>.<attempt>/runner.pid`, its files are named like a worker's |
| `overrun_gates` | top-level | every overrun gate opened (`budget.sh`, `references/cost-and-usage.md`): `{id: "overrun-<n>", kind: "exception", title, issue, status: open\|deferred, gate_actions: ["defer"], opened_at, budget_usd, spent_usd, projected_usd, tickets_over: [{ticket, estimate, spent, over_by}], guardrails: [{guardrail: "defer-only"}], action?, decision?: {card, option, choice, why, by, job, at}, deferred_at?}`. An open one holds every new dispatch (17) |
| `usage_park` | top-level | `null`, or while the plan-window guard has parked dispatch (18): `{window: five-hour\|seven-day\|unknown, used, limit, resets_at, why, at, resume: null\|{by, at, after, raised?}}` |
| `paused` | top-level | absent or `null`, or `{why, by, since}` while the Artisan has paused dispatch (`lever.sh pause`, written by the sweep, cleared by `lever.sh resume`, #909) |
| `fast_track` | top-level | absent until `lever.sh fast-track` (#911): `{ticket, at, by, keep_paused, done_at?}`, written by the sweep; open until `done_at` (`lever.sh fast-track-finish`). |
| `base_park` | top-level | `null`, or while merging is parked on a red base (19, #195): a red CI merge gate whose failing tests the base fails too, so the merge was undone and nobody was charged: `{ticket, attempt, tickets?, batch?, label, pre, sha, at, tests, workflow, run_id, url, conclusion, base_sha, failed_steps: [{job, step, error}], flaky, merge_run: {run_id, url, conclusion}}` (`failed_steps`, `flaky`: the base run's failed steps; flaky for a network or runner error with no test named, #458; `run_id`, `url`, `conclusion` the base's run), with a `base-red` decision waiting. Only merging stops (dispatch and verifying carry on; a `base-red` decision holds no launch while the frontier has work). `wave.sh unpark-base` (the Artisan's word, once the base is fixed) clears it; the tickets, still `returned` and verified, are merged afresh. `state.sh decide <id> retry --note TEXT` instead steers them (status `queued`, no attempt used, a `steered` event) and clears it. |
| `quarantined` | top-level | the tests a flaky merge gate quarantined in this run (#791, `wave.sh` with `ci_gate.quarantine_file` set), in order: `[{test, issue, ticket, label, run_id, url, at}]`: the test as the quarantine file names it (`tests/run.sh`'s or `quarantine-check.sh`'s format, #806), its fix ticket, the ticket (`label`: the gate, a ticket or a merge batch) whose gate flaked, and the CI run. The end gate packet lists them |
| `restart_pending` | top-level | `null`, or after an unclean orchestrator exit restarted without a decision (#707): `{wave, cause, tickets, restart, cap, at}`, `restart` counting this wave's restarts up to `cap` (`orchestrator_restarts` in the config, default 2). It makes `wave.sh status` say `next: launch` once no park, waiting decision or unreadable tracker comes first, and `wave.sh launch` sets it back to `null` as it launches the same wave again |
| `ci_park` | top-level | `null`, or while the run is parked on CI (19, #139): the merge gate on CI got no verdict for a merge (CI unreachable, none within `ci_gate.timeout_minutes`, a run that concluded neither `success` nor `failure`/`timed_out`, such as `cancelled`, or a run still short of runners after its reruns, its `why` starting `no runner:` and naming the jobs, #258), so the merge was undone and nothing merges or dispatches: `{ticket, attempt, pre, sha, minutes, at, workflow, branch, run_id, url, conclusion, why}`, with a `ci` decision waiting. `wave.sh unpark-ci` (the Artisan's word) clears it and gives the ticket a `ci_retry` |
| `merge_gate` | top-level | `null`, or while a merge gate is in progress (#142): `{ticket, attempt, gate, mode, scope, command, tests, pre, sha, result, pid_file, log, at, timed?}` (`timed`: its seconds are already in `stage_seconds`, #549; `scope` is `selection` when a local gate runs the union of its tickets' selections (#841: test selection on, a `selected_tests_command` recorded, every ticket judged low risk) with `command` the command it runs, else `full` and `command` null; a CI gate under the same conditions is `selection` too when the gate workflow declares a `tests` input and the selection is not empty, with `tests` the files, space-separated, passed as that input (#842); otherwise `full` and `tests` null), |
| `usage_verdict` | top-level | `null` until the plan-window guard first runs, then the guard's current verdict `{ok, line, at}`, where `at` is when that verdict was first seen. `budget.sh guard` writes it only when the verdict (`ok` and `line`) changes, so a repeat reading leaves the file untouched and a second sweep changes nothing. `wave.sh status` only reads it (#120) |
| `merge_batch` | top-level | `null`, or while a merge batch is settling (#167, `wave.sh merge` with several tickets): `{id, tickets, attempts, pre, order, commits, red, red_record, rebuild, merged, red_tickets, left_out, gates, at}`. `tickets` and `attempts` (ticket → attempt) are the batch as asked; |
| `chat_session` | top-level | the Claude session id of the chat that holds the run (#192), from its environment (`CLAUDE_CODE_SESSION_ID`, else `CLAUDE_SESSION_ID`): `state.sh init` records it and each `wave.sh launch` (not `--handoff`) updates it; `null` when the environment gives none. Only the run status file reads it |
| `events` | top-level | the event log, in order: `{seq, at, event, ...}` (below) |

One entry per line: the longer rows of the table above continue here, a clause to a line.

`criteria_changes`, continued:

- `rewrite` and `drop-criterion` also write it at an attempts gate, and the overturned verdict's entry leaves `failures` (#906)

`decisions`, continued:

- `kind` is `exception` (a ticket out of attempts or blocked; adds `issue` and `gate` once its exception gate is open) or `design` (a worker stopped for a design question; adds `recommendation`)
- `end-gate` and `pr-boundary` (`references/end-gate.md`) among others, including an `exception` with `reason: "guardrail-base"` (no ticket: `base`, `ref`, `product`, `fingerprint`, `base_only`, `ref_only`, `files`, `options`, and `applied` once a halt answer was carried out)
- and an `exception` with `reason: "no-criteria"` (#480: `verify.sh start` found no acceptance criteria on the ticket and blocked it; the question names the ticket and what to add)
- and `overrun` (`gate`, `issue`, `gate_actions: ["defer"]`, `options`) and `usage` (`window`, `resets_at`, `options`)
- and `base-red` (#195: merging is parked on a red base, `base_park`; decided by `wave.sh unpark-base` with `choice: "base fixed"`)
- and `orchestrator-exit` (#171: the orchestrator exited without finishing its wave; `cause`: `nonzero-exit`, `error_max_turns`, `budget`, `deadline`, `not-completed`, `no-verdict`, `dispatch-refused` (#824) or `unmerged`; `wave`, `tickets` (its wave's unfinished tickets), `detail`, `orchestrator`, `attempt`, `restarts` (the wave's automatic restarts before this exit, #707), `options: ["resume", "retry", "halt"]`, and `applied` once `wave.sh status` or `launch` carried the answer out).
- and `end-gate-setup` (#182: the project's `worktree_setup` failed in a PR's worktree at `end-gate.sh cut`; `gate: "end"`, `pr`, `branch`, `question`, `command`, `exit` (124 for a timeout, `null` when it never started), `stderr` (its last lines), `detail`, `options: ["retry", "bypass"]`, and `applied` once that PR is cut)
- Answered, it is `status: "decided"` with `decided_at` and the decision record's fields (`choice`, `by`, `job?`, `why?`, `guardrail_level?`, `reach?`, `area?`, `confidence?`, `redirect?`, `note?`: the note of a base-red or exception retry): `state.sh decide`, or the gate action that answered it

`merge_gate`, continued:

- and on CI also `{workflow, branch, minutes, deadline}` and, when the verified worker ran the gate workflow on its branch (the gate reads the run before it reuses it, #212)
- `reuse {run_id, sha}` (#194), written before the gate starts and cleared with its outcome.
- A local gate's `suite` record also has `scope` (`selection` or `full`, #841) and, for a selection, `selected_command`.
- `base_park.miss` (`{ticket, with, rework}`, #844): the red base is a miss, after merges gated on their selection since the last full green run. No `base-red` decision is added; the rework alone merges through the park, and its merge clears it (an `unparked` event `by: "rework #<r>"`). A rework whose own gate still finds the base red is charged as a red gate.
- `misses[].caught_at` is `end` (the end gate's suite) or `merge` (a merge gate's base check found the tip red, and it fails here too, #844; `log` is the base run's URL). When the ticket passes on its own branch, a second split merges its branch onto each merge it had not seen, and the miss is an interaction miss: `interaction: true, with: <the earlier merge's ticket>, tickets: [<ticket>, <with>]`, its rework titled `Rework #<t> with #<w>: together they fail <test>`.
- `plan.tickets.<t>.risk_floor` (`low`, `medium` or `high`; #843) is the ticket's own risk floor: the verifier's `selection.sh risk --risk-floor` raises the judged risk to it, and a local merge gate runs the full suite for a floor above `low`. A miss's rework has `high`, with `miss: true`, `rework_of` and, for an interaction miss (#844), `interaction_with`.
- The gate runs detached (`merge-gate.sh start`); `result` (`results/merge-<t>.<n>.g<gate>.json`) is where its outcome lands and `pid_file` names its runner.
- The next `wave.sh merge` finishes a gate with an outcome, waits on one whose runner lives
- resumes a CI gate whose runner died but whose run was dispatched (same branch, same run; event `merge-gate-resumed`)
- and undoes any other dead gate, giving its ticket a `ci_retry` (event `ci-gate-abandoned` on CI, `merge-gate-abandoned` locally).
- Replaces `ci_gate` (`{ticket, attempt, pre, sha, branch, at}`, #139), which a state file from before may still hold: the next merge takes it as a dead CI gate

`merge_batch`, continued:

- `pre` is its green base (the integration tip before it, then the last green prefix)
- which new work branches from meanwhile; `order` the tickets still to settle and `commits` their merge commits built on `pre`
- in order; `red` the length of the shortest prefix of `order` known red (`null`: none yet)
- and `red_record` that gate's record; `rebuild` true while the tickets after a red one wait to be merged afresh
- `merged` (`[{ticket, commit}]`), `red_tickets` and `left_out` (`[{ticket, paths}]`: a conflict while building) what became of the rest
- `gates` how many gates it has run. While one of its gates runs, `merge_gate` carries `batch`
- `tickets` (the prefix it judges) and `suite_log`, with `ticket` and `attempt` the prefix's first.
- Cleared when every ticket is settled, or when CI gives a gate no verdict (then `ci_park` has `tickets` and `batch`, and `unpark-ci` gives no ticket a `ci_retry`: the tickets are merged afresh)

`plan`, copied from the approved plan by `state.sh init <run-dir> <plan.json>`. The plan file needs `run_id`, `repo`, `integration_branch` and `scope`; the rest default. `state.sh` never reads `config.yml` itself: the plan step (`plan.sh build`) reads it and puts its numbers into the plan.

| Field | Meaning |
|---|---|
| `scope` | the agreed scope: every ticket in the run, and the only tickets that dispatch. `state.sh dispatch` and `run-ticket.sh` refuse any other ticket with exit status 4. A ticket added later (triage-admitted, urgent) is added here, by its own approval, and the reconciler gives it a `tickets` entry |
| `waves` | the forecast waves, `[[ticket, ...], ...]`. A forecast only: the frontier never comes from it |
| `tickets` | per ticket: `model`, `caps` (`max_budget_usd`, `max_turns`, `deadline_seconds`), `branch` (default `agent/<ticket>`); from the plan step also `title`, `expected_output`, `expected` (`input_tokens`, `output_tokens`, `minutes`), `escalation` (an urgent ticket only: the escalation tests it meets, shown in its end gate packet), `expected_files` (paths the ticket will touch; a trailing `/` covers a directory; they bound the wave width), `estimate_usd` and `estimate_basis`; `steps` (#333), the journey steps a ticket changes, from its `Steps:` line (`to-plan.sh graph`'s `steps`): the worker's brief then names its built-screenshot criterion and the judge requires a built screenshot of each |
| `gates` | the gates the Artisan approved for this run; a slice gate is `{kind: "slice", slice, tickets?, after?, problem?, solution?, role?}` (`references/review-gates.md`), a risk gate `{kind: "risk", after, tests}` and the end gate `{kind: "end", doubles_as_slice?, bug?}` (`references/end-gate.md`); exception gates are never here. `plan.sh build` places the end gate unless the draft has `end_gate_removed: true` (`gate-plan.sh remove end`, #614), which the plan keeps |
| `route` | optional: `feature`, `small-change` or `bug`, as the plan step proposed the gates |
| `max_agents` | Max Agents (default 5) |
| `budget_usd` | the run's approved budget; raised only at the overrun gate, each change in `budget_history` (`{from, to, gate, by, at}`) |
| `attempts_per_ticket` | failed attempts allowed before a ticket is blocked (default 2) |
| `estimate_usd` | the approved estimate, in estimated dollars (`budget_usd` adds the overrun allowance) |
| `config` | every config number this run uses: the project config with this run's overrides. The orchestrator reads its numbers here, not from `config.yml`. `worktree_setup` and `worktree_setup_timeout` are read here too, each falling back to the project config when unset or empty (`worktree_setup` in `lib/wave-lib.sh`, #252) |
| `overrides` | `{<key>: {value, project}}`, one per number overridden for this run, with the project's value it replaced |
| `suite_command` | the full suite, run with `sh -c` in the integration worktree after every merge |
| `suite_source` | where the suite came from (`plan.sh build`): `recorded` (the project's recorded checks), `changed` (the Artisan approved another command), `discovered` (no recorded checks; found by the chat) or `none` |
| `recorded_checks` | the recorded checks at plan time (`checks.sh json`): `{recorded, file, commands, suite}`, or `{recorded: false, reason}`; `references/checks.md` |
| `same_behaviour` | `{ran, pairs: [{tickets, recommendation, why}], why?, cost_usd?}`: the tickets of the plan that change the same behaviour, each pair with `fold`, `blocking_edge` or `run_both` (`plan.sh build` through `same-behaviour.sh`, #995); shown under "Needs your attention", as is a check that did not run; never blocks approval |
| `worktree_setup_warning` | `{file: "package.json"}` when the project has a `package.json` and the run's `config.worktree_setup` is empty (`plan.sh build`, #252); shown under "Needs your attention", never blocks approval; absent otherwise |
| `checks` | `[{command, covers, proven_to_fail}]`: the checks the plan step proved capable of failing, shown in each gate's packet |
| `orchestrator` | optional `model`, `estimate_usd` and `deadline_seconds` for the orchestrators (defaults: `claude-sonnet-5-5`, the wave's turn limit x config `orchestrator_usd_per_turn` (#216), the longest ticket deadline plus 30 minutes) |
| `plans` | `[{number, title}]`, the plan issues the scope came through, in order (`resolve-scope.sh`'s `plans`, copied by the plan step; default `[]`). The first title, without its `Plan: ` prefix, names the orchestrator sessions, with `+N` for the others (#189) |
| `spec` | `{number, title}` or `null` (default): the spec the scope came from (`resolve-scope.sh`'s `spec`). Its title names the orchestrator sessions when there is no plan issue; with neither, they are named `run <id>` |

`tickets.<n>`:

| Field | Meaning |
|---|---|
| `status` | `queued` (waiting for the frontier), `in_flight` (a worker is on it), `returned` (result in, awaiting verification and merge), `merged`, `blocked` (needs the Artisan or a decision), `closed` (closed on the tracker without a merge), `deferred` (pulled from the run with a deferred question, `references/worker-questions.md`, or its exception gate deferred), `dropped`, `resliced`, `bypassed` (taken out of the run at its exception gate, `references/gate-actions.md`), `sent_back` (left the run with its dropped or resliced blocker, back in `needs-triage`; `sent_back: {from, at}`; or rejected at triage with an open decision, `sent_back: {from: <the question>, ruling: "reject", at}`) |
| `extra_attempts`, `notes` | attempts the Artisan added at an exception gate or by a retry on its decision (`lever.sh decide`) ("retry with notes"; failed attempts allowed are `attempts_per_ticket` plus these), and the notes given to the next worker, `[{note, issue, by, at}]` |
| `attempts` | dispatches so far |
| `pid` | the worker's pid while `in_flight`, else `null` |
| `branch` | the ticket's branch |
| `dispatched_at`, `deadline_at` | epoch seconds of the last dispatch and its wall-clock deadline |
| `result` | from the current attempt's result file: `{status, commit, notes, file}`. The sweep takes it only once the worker has ended: its exit record exists, its runner pid and every process of its session's group (`workers/<t>.<n>/session.pgid`) are gone (#792), or it is past its deadline and stopped (#760). `verify.sh start` and `wave.sh merge` read the final file too, and take its `commit` and `notes` (#745) |
| `evidence` | the ticket's evidence contract, written by `verify.sh judge` (`references/evidence-contract.md`); `wave.sh merge` needs its `verdict` to be `pass` for the current attempt and commit |
| `verifications` | `[{attempt, worker_attempt, commit, base, model, worktree, name, started_at, seconds?, verdict, reason?, stopped_at_deadline?, open_decisions?}]` (`stopped_at_deadline`: the verifier was stopped at its deadline and its verdict still counted, #933) (`name` the verifier's session name, `Verify #<t> · <repo> · Wave <n>`, #189), one per verifier started; `verdict` is `null` until judged, then `pass`, `fail` or `error`; `page_check` (#268), `page-check.sh`'s JSON for the verified commit (`{checked, ran, passed, pages, errors, skipped?}`), written by `verify.sh start`; a red one (`passed: false`) makes `judge` mark every criterion unmet; `open_decisions` (#230), written by `verify.sh judge` when the verdict names any: `[{case, harm, recommendation, question}]`, `question` `null` until the sweep files it, then the question ticket's number |
| `merge_commit` | the merge commit on the integration branch |
| `cost_usd` | the sum of `attempt_costs`: per attempt, from the result file's `cost_usd`, else the session's `total_cost_usd` in its JSON output (recorded by the sweep, and again by `verify.sh judge` and `wave.sh merge` once the session has ended); verifiers included |
| `failures` | `[{attempt, reason, at}]`, one per failed attempt; one that ended without a completion line adds `kind: "not-completed"` (#464), and `auto_retry: true` when it was the automatic retry; one a red CI merge gate charged (#176) adds `kind: "ci"` and `ci: {run_id, url, conclusion, failing_tests}` (`merge-gate.sh failed-tests`; since #195 only the failures new against a red base), which the next worker's notes and the exception gate list |
| `environment` | the attempt stopped on its environment, not its code (#423, `sweep.sh`: a `failed` result with `environment.why`): `{status: open\|answered, attempt, why}`; while `open` the ticket is `blocked`, no attempt counted against it, and its exception gate's reason is `environment`; `gate-action.sh retry` answers it |
| `unmeetable` | the criteria the worker said no worker could meet and the verifier agreed (#186, `verify.sh judge`): `{status: open\|answered, attempt, verifier, criteria: [{criterion, why, verifier_why}]}`; while `open` the ticket is `blocked` and its exception gate's reason is `unmeetable` |
| `criteria_changes` | the Artisan's changes to the ticket's criteria at an exception gate (`gate-action.sh split`, `rewrite`, `drop-criterion`): `[{action: drop\|split\|rewrite, criterion, as?, to?, why?}]`, applied in order whenever `verify.sh` reads the criteria, listed in a later worker's prompt, and written onto the ticket's criteria (`lib/criteria.py mark`, #220) by the gate's answer and again by `wave.sh close`, which takes the gate's issue number from the change's `criterion-changed` event |
| `repaired` | `[{attempt, cost_usd, failures, at}]`, each attempt `sweep.sh repair` took back (#151): it completed but was counted as failed because `output.json` was empty; `failures` is the entries that left `failures` |
| `attempt_costs` | `{"<attempt>": usd, "verify.<v>": usd}`, each attempt's session cost, failed attempts included, and each verifier's |
| `stage_seconds` | `{"<attempt>": {worker_build, hand_in_checks, worker_ci, verifier, merge_gate}}`, whole seconds per stage (#549), each written when its stage ends; a stage that did not run is left out. The sweep writes the worker's three as the session ends: `hand_in_checks` is the record's `checks.results[].seconds` (reused ones left out) plus `tests.full_suite.seconds` (not when that suite ran on CI), `worker_ci` its `ci_runs`' waits, `worker_build` the rest of the session since dispatch. `verifier` sums the attempt's verifiers; `merge_gate` its gates, a merge batch's shared gate in full for each ticket. `wave.sh status` shows them |
| `worktree`, `base` | the current attempt's worktree and the integration commit it branched from (`wave.sh dispatch`), written before its worker launches. A dispatch stopped before this write leaves the worktree unrecorded; the next dispatch of that attempt makes it again when clean, or blocks the ticket when it has uncommitted work (#210) |
| `suite` | the merge gate's record from the last merge attempt: `{command, passed, mode}`. `mode` is `local` (the suite ran in the integration worktree; `log` is its output, `merges/<t>.<n>.suite.log`) or `ci` (it ran on CI, #139: `workflow`, `branch`, the merge commit `sha`, the run's `run_id`, `url` and overall `conclusion`, and `jobs: [{name, conclusion, queued_seconds, run_seconds}]`, times where known (#954); a gate that dispatched nothing also has `skipped: true` (#168) or `reused: <run id>` (#194: a worker's green run on its branch tested this tree), with `relied_on {run_id, url, sha}` and `why`; a gate whose run was short of runners also has `runner_reruns: [{attempt, waited_minutes, jobs, conclusion}]`, one per rerun of the jobs no runner picked up, #258; on a provider that cannot rerun only failed work each is a new full run and also names its `run_id`, as `base_check.rerun.run_id` names the base check's, #541). A record from before #139 has no `mode`: it was local |
| `ci_retry` | `{pre, sha, at}`: the merge gate (on CI, or since #142 a local one too) is retried on merge commit `sha` at this ticket's next merge, if the integration branch is still at `pre` (otherwise it is merged afresh). Set by `wave.sh unpark-ci` and by a gate that died with no outcome and nothing to wait on; cleared by that merge |
| `tracker_closed` | `true` once the ticket is closed on the tracker with its evidence posted |
| `wave` | the wave its last dispatch belonged to (the last orchestrator's wave; 0 before any) |
| `left_out` | `{batch, attempt}`: this attempt conflicted while merge batch `batch` was built and was left out (#703). The merge queue skips it at that attempt, and `wave.sh merge` naming it first merges it alone |
| `resolve` | its one conflict-resolution try: `{attempt, paths, pre, outcome, why?, at}`, `outcome` `pending` (the merge left in progress), `resolved`, `unresolved` or `abandoned` |
| `context_risk` | `{percent, at}` when it merged while the orchestrator was at the review band (`drain.sh gate`): the fact that raises the risk gate `risk-context-<t>`, which holds its dependents like any review gate |
| `risk_gate` | legacy, from before that gate was an issue: `{status, percent, at, cleared_at?}`; `waiting` still holds its dependents off the frontier and out of `wave.sh dispatch` until `cleared` (`drain.sh gate-cleared`). Nothing writes it now |
| `human_check` | a Human check only (`references/human-checks.md`, "In a run"): `{for, state: open\|passed\|deferred, gate?, shown?, answers?: [{verdict: pass\|fail\|later, gate, by, at, notes?, why?, rework?}], deferral?: {by, why, return, at}}`. `for` is the agent ticket, from the plan graph's `human_check_for` (`state.sh init`) and the body marker (the reconciler), which agree; `gate` the gate that lists it now, `shown` every gate that has. Passed, the ticket is `closed`; deferred past the run, `deferred`. It is never dispatched, never on the frontier and never waited on |
| `questions`, `answers` | the questions its worker filed for triage, and the open decisions another ticket's worker found in it (`raised_by: "finding"`, `from` that ticket, `blocking: false` until an `Add the block:` ruling, `block_added` then; registered by the sweep, #231), `[{ticket, blocking, state: open|deferred|answered|rejected|discarded, answer?, ruling?, added?, follow_up?, raised_by?, from?, block_added?, at}]`, and the answers given to its next worker, `[{question, answer}]` (`questions.sh`, `references/worker-questions.md`). `ruling` (`{kind: answer|reject|add-ticket|defer|discard, took_recommendation, needed_decision_chat, at}`, each verdict `true`, `false` or `null` when not given) is the Decision chat's ruling as `questions.sh sync` read it; `added` the ticket an Add ticket ruling filed; `follow_up` the ticket a Reject filed for work that had merged | |
| `questions[]` gate fields | `raised_at: "gate"`, `gate`, `gate_issue` and `item` (`{card: n}` or `{uncertainty: n}`) an open decision the Artisan sent from a review gate (`gate-action.sh triage`, #232), which the end gate waits on until it has a `ruling` |
| `auto_retry` | the attempt number of the ticket's one automatic retry (#464): `wave.sh dispatch` sets it when the last attempt failed with `kind: "not-completed"` and no automatic retry ran yet, after committing that attempt's uncommitted work as a WIP commit. A second not-completed attempt that is this one blocks the ticket with an exception decision even with attempts left; the gate's packet says the retry ran |
| `steering` | `[{attempt, note, at}]`, each time the Artisan stopped the worker and gave notes (`lever.sh steer`, `references/run-levers.md`), or answered its design question (`lever.sh decide`, #976: the note holds the ruling). Not a failure: it is not in `failures` and uses none of the ticket's attempts; the notes go into the next worker's prompt |
| `requeues` | `[{attempt, reason, at}]`, each time a worker died with its orchestrator (the orchestrator vanished or crashed too: a host restart, #824) and the sweep put the ticket back to `queued`. Not a failure: it is not in `failures` and uses none of the ticket's attempts; the event is `requeued` with `reason: "host-restart"`. The next dispatch commits the lost attempt's uncommitted work as WIP, as it does for any previous attempt. A worker that is gone while its orchestrator runs is still a failed attempt, unless its `runner.pid` is empty (a truncated folder): then it is requeued with `reason: "empty-attempt-folder"` |
| `dispatch_refused` | `{wave, exit, at}`, when `wave.sh dispatch` failed on a dispatchable ticket and left it `queued` (#824); a later dispatch of the ticket removes it. The wave's orchestrator then exits unclean (`dispatch-refused`); the event is `dispatch-refused` |
| `urgent` | `true` for an urgent ticket (`lever.sh urgent`): dispatched on the one extra slot above Max Agents, from `main`, never on the frontier or merged into the integration branch; it ships through its own end gate (`urgent_gates`) |
| `shipped` | an urgent ticket once `end-gate.sh urgent-finish` has run: `{pr, main_merged_into, sync_commit, at}` |
| `held` | written by the sweep for `lever.sh hold`: `{why, by, at}`; removed by `lever.sh release`. A held ticket is not dispatched or retried (#912) |
| `ready_for_human` | a `queued` ticket only, never a Human check, written by the reconciler: `true` while the tracker labels it `ready-for-human`, so `drain.sh handoff`, `human.sh parked` and `status.json`, which read no tracker, count it as the Artisan's hands-on ticket before `human.sh setup` gives it a `human` record (#736, #744). Absent otherwise |
| `gate_waits` | a `queued` ticket only, written by the reconciler: the gates not yet answered that hold it through a merged blocker, `[{id, kind, slice}]` (`gate_waits` in `lib/state-lib.sh`, #170). `wave.sh status` prints `queued: waiting on slice gate <slice>` (`risk gate #<t>` for a risk gate), and `gate-action.sh parked` counts it as held. Absent when nothing holds it |
| `blocked_by` | optional, set with `state.sh update`: ticket numbers that block this one besides the tracker's native edges (#470). The reconciler keeps the ticket off the frontier, and `wave.sh dispatch` refuses it (exit 5), until each is merged into the integration branch (in the run) or closed (outside it). Never written by a script |
| `blockers_waiting` | a `queued` ticket only, written by the reconciler: the blockers not yet merged or closed, `[{number, from}]`, `from` being `tracker`, `state` or `tracker and state`. `wave.sh status` prints `queued: waiting on #<n> (from the run state)` (or `the tracker`). Absent when nothing blocks it |
| `blocked_reason` | why `wave.sh` or `verify.sh` blocked it (a conflict, a red suite, a result describing another commit, a verifier that failed twice); a ticket blocked after its last failed attempt has none, and its `failures` say why |

## Optional fields

Fields scripts treat as absent-means-default, so a state file from before the field (or from a newer plugin that adds more) is still version 1. Fields not listed here (`schema_version`, `run_id`, `repo`, `plan.scope`, `plan.tickets`, `tickets`, `integration.branch`, `costs`, `decisions`, `frontier`, `findings`, and each ticket's `status`, `attempts`, `branch`) are required.

| Field | Default when missing |
|---|---|
| `events` | `[]`; the first event written is `seq` 1 |
| `orchestrators` | `[]`; `current_wave` is 0 |
| `chat_session` | `null`: the chat's session is not known |
| `orchestrators[].chat_pid` | absent: the run status file names no chat during that wave |
| `findings_read` | `{}`; no finding line is read yet |
| `findings[].wave` | absent: the finding is listed in the run's table but in no wave's |
| `relays` | `[]` |
| `tickets.<n>.auto_retry` | absent: the ticket has had no automatic retry (#464) |
| `tickets.<n>.requeues` | absent: no attempt of the ticket was lost with its orchestrator or to a truncated folder (#824) |
| `tickets.<n>.held` | absent: the Artisan does not hold the ticket (`lever.sh hold`, #912) |
| `plan.config.one_entry_per_line_files` | `["scripts/README.md", "references/state-file.md"]` (#912) |
| `tickets.<n>.dispatch_refused` | absent: no dispatch of the ticket has failed since the last that didn't (#824) |
| `pushed` | `{}`: no ticket branch pushed, nothing to delete |
| `lessons` | `[]` |
| `review_gates` | `[]` |
| `end_gate` | absent: the end gate is not open |
| `misses` | absent: no miss (#843). `[{ticket, test, tests, caught_at, tip, good, merges, merge_commit, log, rework, at}]`: a red full suite after selection merges, split to the ticket whose merge fails it (`lib/miss-lib.sh`), `caught_at` `end` or `merge` (#844, below); `rework` is the rework ticket filed for it; `learned` (#845) is how many `<path> <test>` lines it added to the run's `learned-floor.txt` (the run folder; the retro PR lands it as `.artisan-agent/learned-floor.txt`). With a miss recorded, the verifier passes `selection.sh risk --tighten` (judgements at least medium, reason recorded) and no local merge gate selects |
| `shadow_misses` | absent: none (#846). `[{test, tickets}]`: with `test_selection: shadow`, a local merge gate's failed test outside the selection it would have run (`wave.sh` `gate_shadow`, from the JUnit files `test_results` names), one per test per gate, with the gate's tickets. A shadow miss gates nothing. The gate's `shadow-miss` event names the tests, and each of the gate's tickets has the comparison as `tickets.<t>.shadow` (`{mode, ticket, measured, why?, selection, files, results, failed, misses, unattributed}`; `measured: false` with a `why` starting "not measured" when there are no results) |
| `end_gate.suite` | absent: the full suite has not run on the integration tip (`{tip, command, passed, log, at}`, plus `run_id` and `url` for a CI run (#953), set by `end-gate.sh suite` and `open`; `cut` wants `passed` for the current tip, or for the parent of `end_gate.release.commit` when that is the tip, and `suite_command`; #840, #913) |
| `end_gate.remote_cleanup` | absent: not approved, so no branch on the remote is deleted (`{approved}`, set by `end-gate.sh approve`; #649) |
| `end_gate.after` | absent: a plain approval, so `finish` merges nothing unless `end_gate.auto_merge` (`merge` or `release`, set by `end-gate.sh approve --merge\|--release`; #861) |
| `end_gate.release` | absent: the end gate committed no version bump (`{version, parent, commit}`, set by `end-gate.sh approve --release`; #913) |
| `end_gate.released` | absent: the release command has not succeeded (`{commit, at}`, set by `end-gate.sh finish`; #861) |
| `overrun_gates` | `[]`: no overrun gate opened |
| `usage_park` | `null`: dispatch is not parked on plan usage |
| `quarantined` | `[]`: no test quarantined |
| `paused` | `null`: dispatch is not paused |
| `fast_track` | `null`: no fast-track |
| `ci_park`, `base_park`, `merge_gate`, `merge_batch`, `restart_pending` | `null`: not parked on CI or on a red base, no merge gate in progress, no merge batch settling and no orchestrator restart waiting |
| `usage_verdict` | `null`: the guard has not run yet (absent in older files reads the same) |
| `halted` | `null`: the run is not halted |
| `urgent_gates` | `{}`: no urgent ticket's end gate opened. Per urgent ticket: `{status: open\|approved\|ended, issue, title, opened_at, approved_at?, by?, pr?: {url, branch, base, at}, merged_at?, released?: {commit, at}, ended_at?, sync_commit?}` (`end-gate.sh urgent-*`) |
| `plan.additions` | `[]`: nothing added mid-run. Per ticket added (`lever.sh add`, `urgent`): `{ticket, urgent, estimate_usd, budget_before, budget_after, by, at}`; the estimate and its overrun allowance are already in `plan.estimate_usd` and `plan.budget_usd` |
| `plan.tickets.<t>.priority` | Absent reads `0`. `plan.sh build` sets it from the approved order: `0` for the first ticket, one lower for each next, in scope order (plan order, then listed order) with `ci: true` tickets first. A ticket added mid-run has 1 (urgent 2), above every planned one; the frontier is ordered by priority, then number |
| `waves` | `[]`: no wave started, so no starting plugin version to name |
| `location` | absent: the run is live on this machine (`Where a run lives`) |
| `provisional_shown` | `[]` |
| `integration.worktree`, `integration.base` | absent until `wave.sh start` makes the integration worktree |
| `plan.gates` | `[]` |
| `plan.overrides` | `{}` |
| `plan.suite_command` | `null`: no suite is run after a merge |
| `plan.checks` | `[]` |
| `plan.orchestrator` | `{}`: the orchestrator defaults apply (`claude-sonnet-5-5`, $1, the longest ticket deadline plus 30 minutes) |
| `attempt_costs` | `{}` (ticket field) |
| `stage_seconds` | `{}` (ticket field) |
| `verifications` | `[]` (ticket field) |
| `worktree`, `base` | absent (ticket fields): no worktree for the current attempt |
| `suite` | absent (ticket field): no merge attempted. A `suite` without `mode` is `local` |
| `ci_retry` | absent (ticket field): no gate to retry |
| `tracker_closed` | `false` (ticket field) |
| `wave` | `0` (ticket field) |
| `left_out`, `resolve`, `risk_gate`, `context_risk`, `blocked_reason`, `gate_waits`, `ready_for_human`, `blocked_by`, `blockers_waiting`, `held` | absent (ticket fields) |
| `questions`, `answers` | `[]` (ticket fields) |

#54 added `events`, `plan.suite_command`, `plan.orchestrator`, the ticket's `tracker_closed`, and (with the two-tier scripts) `integration.worktree`, `integration.base`, the ticket's `worktree`, `base` and `suite`. It also let a ticket's `cost_usd` fall back to the session's `total_cost_usd` when the result file has none. Reviewed in #96: none of these changed the meaning or type of a field that existed before (the cost fallback only fills a value that was `null`), so none needed a bump.

## The run status file

`status.json` in the run folder is one line of JSON saying how the run stands, for a display such as the Agent Cockpit to show beside the Run chat without spending a token (#192). It is display only: nothing in the plugin reads it back. One entry per line.

- **Written with the state file.** Every state write (`state_commit` in `scripts/lib/state-lib.sh`, under the state lock) rewrites it, and so does handing the lock to an orchestrator's runner (`state_hand_lock`). It is written as `.status.json.tmp.<pid>` and renamed over `status.json`, so a reader never sees a partial file. Content that has not changed is not rewritten. A failure to write it never fails the state write; the last one stays.
- **When the run ends** it stays in place: `next` is `done` once `end-gate.sh finish` ends the run, `halted` while the run is halted (halted first, as in `wave.sh status`).
- **Schema `v: 1`.** `{v, run, repo, plan, wave, waves, counts, cost_usd, budget_usd, next, waiting_on_artisan, last_event, last_event_at, owner, text}`.
- `run`, `repo`: `run_id` and `repo`.
- `plan`: the run's title, from the same source as the orchestrator's session name (#189): the first plan issue's title without `Plan: `, ` +N` for further plans, else the spec's title, else `run <id>`.
- `wave`: the last orchestrator's wave (`current_wave`, 0 before any); `waves`: the plan's wave count, or `wave` if that is more.
- `counts`: the scope's agent tickets (no Human check) by status: `merged`, `in_flight`, `verifying` (`returned`, not at a merge gate), `merge_gate` (`returned`, in `merge_gate`, `ci_gate` or `merge_batch`), `queued`, `blocked`, `other` (closed on the tracker, or out of the run) and `total`, their sum (`run_counts` in `scripts/lib/state-lib.sh`).
- `cost_usd`: `costs.total_usd`; `budget_usd`: `plan.budget_usd`, or `null`.
- `next`: `wave.sh status`'s next step, from the same chain (`run_next` in `scripts/lib/state-lib.sh`), with what only the tracker or the processes can say read from the state file: `wait` while an orchestrator runs (an orchestrator's runner, `workers/orchestrator-*/runner.pid`, holds the lock and the last orchestrator has no `exit`), the tracker counted as read, review parking from `review_park_possible`, hands-on parking from `human_park_line`, and stranded from `stranded_possible` (a dropped or resliced ticket in scope). `wave.sh status` itself prints `wait (no waiter running: ...)` where this says `wait`.
- `waiting_on_artisan`: the decisions waiting (gate decisions included), as `wave.sh status` lists them.
- `last_event`, `last_event_at`: the last event's name and time (epoch seconds); `last_event_at` is always set (the write's time when the log is empty), so a reader shows its age itself. `last_event_at` never goes below the value the file already held, so a wall clock stepping back doesn't move it back (#872).
- `owner.lock_pid`: the lock's holder when it is a long-lived writer (the chat, or an orchestrator's runner), else `null` (a one-off call holds it only for that call). A reader greys the line out when that process is gone.
- `owner.chat_pid`: the chat that holds the run: the lock's holder between waves, the last orchestrator's `chat_pid` (the pid `wave.sh launch` handed the lock from) while its runner holds the lock.
- `owner.chat_session`: `chat_session`, or `null`.
- `text`: `<repo> run <id> · Wave <w>/<n> · <m>/<total> merged[, <k> in flight][, <k> verifying][, <k> in CI or merging][, <k> blocked] · $<cost>[/$<budget>]`, at most 100 characters (a count that would pass that is left out, and a repo name too long for the line is cut, ending in `…`); no age, which a reader adds at display time.

## The end gate

Once the end gate opens, the state file gains a top-level `end_gate` (absent until then; `scripts/end-gate.sh`, `references/end-gate.md`): `{status: open|approved|ended, suite?: {tip, command, passed, log, at}, issue, title, opened_at, approved_at, by, boundary: {value, source, level?, by?}, prs: [{n, branch, base, tickets, url, at}], left_out?, kept_cards?, remote_cleanup?, ended_at}` (`kept_cards`: `{issue, cards, left_out, at}`, the run's kept-cards ticket, #426; `left_out`: the tickets left out as already on `main` when the first PR was cut, so the PRs keep their numbers; #363).

## Where a run lives

A run is live on one machine at a time. Until it first moves, its state file has no `location`. `scripts/move.sh` (`skills/implement-plan/references/host-and-move.md`) writes `location: {status: "moved"|"live", machine, branch: "runs/<run-id>", at, commit?}`. `moved` means pushed to its `runs/<run-id>` branch and in transit; `live` names the machine that claimed it. `state_lock` (`scripts/lib/state-lib.sh`) refuses with exit 3 every writer on a copy that is `moved`, or `live` on another machine (`ARTISAN_MACHINE`, default `hostname -s`), so the lock travels with the state. `move.sh` writes under `ARTISAN_MOVING=1`, which skips that refusal. Its events: `moved-out` (`from`, `branch`) and `moved-in` (`to`, `branch`).
After every wave `wave.sh report` runs `move.sh snapshot`, which pushes the same snapshot to `runs/<run-id>` fast-forward only (state marked `location.snapshot: true`, this copy stays live) and logs `state-pushed` (`commit`) or `state-push-failed` (`reason`); a failure never stops the run, and a project with no remote logs nothing (#429).
`move.sh drain` sets `halted` with `move: true`, which `move.sh out` and `in` clear.

## The event log

One entry per line: add an event or a row of the event list on a line of its own, so two tickets that add different events do not touch the same line.

Every event that changes a ticket is appended to `events` in the same one-step rewrite as the change, so the log and the fields can't disagree:

- `plan-set` (`field`: `expected_files` or `gates`, `ticket` for `expected_files`, `old`, `new`, `by`: who asked, default `Artisan`, `writer`: the pid that held the lock; `state.sh set-plan`, #700)
- `dispatch` (`ticket`, `attempt`, `pid`; `unrecorded: true` when the sweep recorded a launch whose dispatch was stopped before it recorded it, #190)
- `result` (`ticket`, `attempt`, `status`)
- `verify` and `verified` (above)
- `settings-restored` (`ticket`: the one dispatched or merged, a merge batch's first; `file`, `worktree`; `wave.sh dispatch`, `merge` and `resolved`, #984 and #1000, before a worktree is checked or removed: a settings file whose JSON equals HEAD's was restored from HEAD, or during a merge one equal to the index's restored from the index)
- `wip-commit` (`ticket`, `attempt`, `commit`, `automatic: true`; `wave.sh dispatch`, #464, #982: the uncommitted work the previous attempt left in its worktree, however it ended, committed as WIP before the retry, past the commit hooks; a worktree off the ticket's branch with uncommitted work is left as it is and the ticket blocked) and `auto-retry` (`ticket`, `attempt`, `why`, `automatic: true`: the ticket's one automatic retry started); `max-turns-exit` (`ticket`, `attempt`; `wave.sh merge` and `verify.sh`, #474: the attempt hit `--max-turns` after writing a complete result naming a commit, so it went to the verifier instead of failing; logged once per attempt)
- `failed` (`ticket`, `attempt`, `reason`, `next`, and `kind: "ci"` for a red CI merge gate)
- `blocked` (`ticket`, `reason`)
- `merge` (`ticket`, `commit`, and `source: "reconcile"` when the reconciler found it in git)
- `closed` (`ticket`)
- `conflict` (`ticket`, `paths`, `next`)
- `resolve` (`ticket`, `outcome`, `why?`)
- `finding` (`from`, `seq`, `target`, `action`)
- `board-add-failed` (`issue`, `kind`, `from?`, `why`: an issue `tracker.sh` created but could not add to the project's board; queued, and the next sweep adds it, #146)
- `design-question` (`ticket`)
- plus `integration` `orchestrator` and `guardrail-merge` (`wave`, `from`: `main`'s commit brought into the integration branch because a product guardrail changed, `by?`: who answered when the run's base was not in main; `references/guardrails.md`)
- `guardrail-base-kept` (`wave`, `ref_commit`, `in_force`, `decision`: the Artisan kept the guardrails as of the run's base) for the run's own steps
- `halted` (`wave`, `tickets`; `reason: "orchestrator-exit"` when the Artisan answered an orchestrator-exit decision `halt`)
- and `resumed` (`wave`) for the run as a whole
- `branch-moved` (`ticket`, `from`, `to`, `commit`: attempt 1's dispatch (#977), or a hands-on setup (#980), renamed a branch this run didn't make to `stale/agent-<t>-<run id>`; `commit` is its tip)
- `dispatch-refused` (`ticket`, `wave`, `exit`: a dispatch of a dispatchable ticket failed and left it queued, #824)
- `orchestrator-exit` (`id`, `attempt`, `wave`, `cause`, `tickets`, `detail`, `restarts`: an orchestrator exited without finishing its wave and a decision was queued, #171)
- `relaunch` (`id`, `attempt`, `wave`, `why`, `tickets`: `wave.sh relaunch` stopped that orchestrator at a safe point, #910; its exit is clean (`exit.relaunch: {why, at}`), counts no restart, and the next one is named ` (relaunched)`; `tickets` are those it left unfinished, which the relaunched one carries on)
- `orchestrator-restart` (`id`, `attempt`, `wave`, `cause`, `tickets`, `detail`, `restart`, `cap`: an orchestrator exited without finishing its wave and was restarted without a decision, #707; `wave.sh report` counts the wave's as `restarts`)
- and `handoff` (`id`, `attempt`, `wave`, `reason`, `percent`)
- `handoff-failed` (`id`, `attempt`: the next orchestrator didn't launch, the hand-off record was taken back)
- `handoff-held` (`id`, `attempt`, `wave`, `reason`, `tickets`: no orchestrator was launched because no queued ticket could be dispatched: the run halted or parked, the overrun gate open or the projection over budget, only Human checks queued, or every queued ticket held by a review gate, the hands-on ticket or a blocked ticket, #581, #721)
- `risk-gate` (`ticket`, `percent`)
- and `risk-gate-cleared` (`ticket`, `by`) for the context drain
- and for worker questions `asked` (`ticket`, `question`)
- `answered` (`ticket`, `question`, `next`)
- `deferred-question`
- `pulled` and `provisional-shown`
- `ruled` (`ticket`, `question`, `ruling`, `took_recommendation`, `needed_decision_chat`) once per ruling `questions.sh sync` reads
- `block-added` (`ticket`, `question`, `status`) once, when `questions.sh sync` reads an `Add the block:` ruling on an open decision a finding raised
- `held`, `released` (`ticket`), `override-set` (`key`, `value`): a `lever.sh hold`, `release` or `set` the sweep applied, each with `by`, `why` when given and `request` (the `levers/req-<n>` id); `lever.sh files` logs `plan-set` with the same. A refused one is `lever-refused` (`lever`, `why`, `request`, `ticket` when it names one). A held ticket carries `tickets.<t>.held` (`why`, `by`, `at`) until released.
- `fast-track`, `fast-track-done`: a fast-track opened and finished, each with `ticket`, `by`, `why` when given and `request`
- `paused`, `resumed`: a `lever.sh pause` or `resume` the sweep applied, each with `by`, `why` when given and `request`
- `lever-refused` (`decision`, `choice`, `why`, `written_at`) once, when a sweep finds a ruling in `levers/` it can no longer apply (`lever.sh decide`, `references/run-levers.md`)
- `rejected` (`ticket`, `question`, `pulled`, `follow_up?`)
- and for slice gates `gate-opened` (`gate`, `issue`, `tickets`, `dependents`)
- `gate-decision` (`gate`, `card`, `by`, `outcome`, `redirect`, `areas`, `cards?`)
- `rework` (`ticket`, `from`, `gate`, `card`, `bundled?`: `true` when the card's fix was added to a rework already queued, `gate.sh bundle`, #469) A card so added is `outcome: change` with `rework` naming that ticket and `bundled: true` on its decision in `review_gates[].decisions`.
- and `gate-approved` (`gate`, `issue`, `by`)
- and for gate actions and exception gates (`scripts/gate-action.sh`)
- `gate-opened` with `kind: "exception"` (or `"end"`)
- the end gate's `advisory-review` (`n`, `skill`, `status`: done or not-run, `cost_usd`, also added to `costs.orchestrator_usd`), one per advisory skill `end-gate.sh open` ran or left out (#320)
- the end gate's `end-gate-approved`, and `kept-cards-filed` (`issue`, `cards`, `left_out`) when approving it filed the run's kept-cards ticket (#426; also `end_gate.kept_cards`: `{issue, cards, left_out, at}`)
- `pr-boundary-changed` (`from`, `to`, `by`; `end-gate.sh boundary --set`, #614), `end-suite` (`tip`, `passed`, `log`; #840), `end-split` and `merge-split` (`sha`, `passed`, `log`; a probe of a miss's split at the end gate or a merge gate) `miss` (`ticket`, `test`, `caught_at`, `merge_commit`, `with` for an interaction miss; #843, #844), `shadow-miss` (`tickets`, `tests`, `sha`; #846), `release-committed` (`version`, `commit`; #913), `pr-cut` and `run-ended` (`references/end-gate.md`)
- `end-gate-setup-failed` (`n`, `branch`, `command`, `exit`, `stderr`, `decision`: a PR's `worktree_setup` failed at the end gate, #182)
- `integration-setup-failed` (`branch`, `worktree`, `command`, `exit`, `stderr`: the run's `worktree_setup` failed in a new integration worktree at `wave.sh start`, which removed the worktree, and the branch if it made it, and exited 6, #252)
- `gate-redirected`
- `gate-bypassed`
- `gate-deferred`
- `gate-triaged` (`gate`, `issue`, `card` or `uncertainty`, `ticket`, `question`, `by`: a card or uncertainty sent to the Decision chat as an open decision; the gate stays open, #232)
- `gate-decided` and `gate-resolved` (`gate`, `issue`, `kind`, `choice`, `by`)
- `gate-folded` (`gate`, `kind`, `into`: the slice gate id or `end`, `tickets`: a risk gate no unmerged ticket depends on, recorded without an issue, #241; or, with `carried: true`, a slice or risk gate a small clean run carried to the end gate, #407); when the gate it folded into is answered, the folded gate logs `gate-decision` (`card: null`, `cards`, `outcome`, `redirect`, `areas`, `folded_into`) and `gate-approved`, `gate-redirected` or `gate-bypassed` (`issue: null`, `folded_into`)
- `gate-empty` (the same, `issue: null`, plus `left_run`, `[{number, status, title}]`, and `why`: a slice gate whose tickets all left the run, closed by `gate.sh sync` with nothing to review, #164)
- `repaired` (`ticket`, `attempt`, `cost_usd`, `failures_taken_back`: `sweep.sh repair`, #151)
- `branch-deleted` (`branch`, `ticket`, `remote`, `sha`; `already: true` when it was gone from the remote already: `pushed.sh prune`, #211)
- `branch-left` (`branch`, `ticket`, `remote`, `sha`, `tip`: a pushed branch someone else pushed to, left on the remote, #211)
- `sent-back` (`ticket`, `from`, `by?`: a ticket left the run with its dropped or resliced blocker; `wave.sh status` says `next: stranded`, not `blocked`, when tickets are left waiting on one, `references/gate-actions.md`)
- `decided` (`decision`, `kind`, `choice`, `by`)
- and `parked` (`reason: "reviews"`, `detail`)
- and for Human checks (`references/human-checks.md`)
- `human-check-passed` (`ticket`, `agent_ticket`, `gate`, `by`, `notes?`)
- `human-check-failed` (the same, `why`, `rework`; with `bug-found` unless the Artisan said it was not a bug, and `rework` with `human_check`)
- and `human-check-deferred` (the same, `gate: "end"`, `why`)
- and `human-check-split` (`ticket`: the agent ticket, `attempt`, `criteria`, `human_check`: the Human check they moved to; `verify.sh judge` on a pass, #158, or `gate-action.sh split --human` with `gate`, #186)
- and for criteria no worker can meet (#186)
- `environment-failure` (`ticket`, `attempt`, `why`; `sweep.sh`, #423: a worker's `failed` record named an environment failure; the ticket is parked, no attempt counted)
- `preflight-failed` (`wave`, `host`, `commit`, `why`, `log`; `wave.sh launch`, #423: the suite host's preflight failed and nothing launched)
- `criterion-unmeetable` (`ticket`, `attempt`, `criterion`, `why`: the worker's, `verifier_agrees`; `verify.sh judge`, one per criterion the worker's record lists in `unmeetable`)
- and `criterion-changed` (`ticket`, `gate`, `action`, `criterion`, `as?`, `to?`, `why?`; `gate-action.sh split`, `rewrite`, `drop-criterion`)
- and for hands-on tickets (`scripts/human.sh`)
- `human-start` (`ticket`, `worktree`, `base`)
- `human-done` (`ticket`, `attempt`, `commit`)
- `human-feedback` (`ticket`, `attempt`: the verifier failed it and it went back to the Artisan)
- and `parked` (`reason: "human"`, `detail`)
- and for cost and usage limits (`scripts/budget.sh`, `references/cost-and-usage.md`)
- `overrun-gate` (`gate`, `budget`, `spent`, `projected`, `tickets_over`)
- `overrun-decision` (`gate`, `option`, `choice`, `by`, `action: "defer"`)
- `parked` (`reason: "usage"`, `window`, `detail`)
- and for the merge gate on CI (`scripts/merge-gate.sh`, #139) `parked` (`reason: "ci"`, `ticket`, `detail`)
- `unparked` (`reason: "ci"`, `ticket`, `how: "retry"`, `by`)
- and `ci-gate-abandoned` (`ticket`, `branch`)
- and for the base check on a red gate (#195) `parked` (`reason: "base"`, `ticket`, `attempt`, `detail`, and `tickets`, `batch` for a merge batch)
- `unparked` (`reason: "base"`, `ticket`, `how: "merge"`, `by`) and
- for every CI merge gate `ci-wait` (`ticket`, or `batch` and `tickets`; `gate`, `sha`, `minutes` from the gate's start to its outcome, `outcome`: `success`, `red`, `infrastructure` (#420: red with no test failed, only infrastructure steps; parked on CI) or `no-verdict`)
- which `wave.sh report` (`ci_wait`) and the run digest add up per merge and in total
- and for the detached merge gate (#142) `merge-gate` (`ticket`, `attempt`, `gate`, `mode`, `scope`, `sha`: a gate started, between `verified` and `merge`)
- `merge-gate-resumed` (`ticket`, `branch`, `run_id`)
- and `merge-gate-abandoned` (`ticket`, `branch: null`)
- and for a merge batch (#167) `merge-batch` (`batch`, `tickets`: the batch asked, recorded before it is built)
- one `merge-gate` per gate it runs (`batch`, `tickets`: every ticket in the commit it judges, `gate`, `mode`, `scope`, `sha`; no `ticket`, so it counts against no ticket)
- `merge-batch-ended` (`batch`, `tickets`, `merged`, `red`, `left_out`, `not_merged`, `gates`)
- and `batch` and `tickets` added to its `parked`
- `unparked`
- `merge-gate-resumed` and `*-gate-abandoned`
- `resume-asked`
- `ceiling-raised` (`key`, `value`, `by`)
- `unparked` (`reason: "usage"`, `window`, `how`, `by`)
- and `halted` (`reason: "overrun-stop"` or `"usage-stop"`).

One `parked` event serves every park; its `reason` (`human`, `reviews`, `usage`, `ci` or `base`) says which.

A ticket cut at the overrun gate is `deferred` with `cut: {gate, by, at}` and leaves `plan.scope`.

A hands-on ticket carries `human: {worktree, branch, base, focus, started_at, done_at, rounds, feedback}`; each round the Artisan says "done" counts as an attempt, and a ticket with a `human` record is never dispatched or on the frontier.

The retro's guardrail health reads:

- `guardrail-fired` (`guardrail`, `area?`, `gate?`, `tickets?`; or from `sweep.sh` on a criterion-2 question finding, `guardrail: "scope-floor"`, `ticket`, `areas`, `question`; or from `verify.sh judge`, `ticket`, `attempt`, `criterion`, `by: "verifier"`; or for an open decision, from `questions.sh file --criterion 8 --run` or `sweep.sh` on its finding, `guardrail: "open-decision"`, `ticket`, `raised_by`, `case`, `question`, `areas`, `from?`)
- `guardrail-bypassed` (`guardrail`, `area?`, `gate?`, `reason`, `by`)
- `gate-decision` (its `outcome`, `redirect` and `areas`)
- `bug-found` (`ticket`, `areas`, `where: "gate"`, `gate`, `by`, `why?`: a bug the Artisan flagged at a review gate)
- an older run's `shipped-bug` (`area`, `ticket`)
- and `spot-check` (`ticket`, `card`, `answer`: `same` or `differently`, `area?`, written by `guardrail-health.sh spot-check-record`)
- as `references/guardrail-health.md` says.

A top-level `provisional_shown` lists the tickets whose provisional cards a packet has shown. `seq` counts from 1; `at` is epoch seconds.

A state file from before the log has no `events`; the first event starts it.

Reading the log is how anyone checks that a ticket went dispatch, result, verify, verified, merge, closed, in that order.

The retro's merge gate figures (`retro.py facts`, `merge_gates` and `artisan_wait`, #199) are read from `merge-gate`, `ci-wait`, `merge-gate-skipped`, `parked` (`reason: "base"`), `failed`, `blocked`, `merge`, `gate-opened` and the events that close a gate; `skills/retro/SKILL.md` says which figure comes from which.
The retro's balance (`retro.py facts`, `rubber_stamp`, `leverage` and `open_decision_wait`, #234) counts each `ruled` event as one of the Artisan's actions, by its `took_recommendation`, and times each open decision from its first `guardrail-fired` (`guardrail: "open-decision"`) or `asked` event, else its `questions` entry, to its first `ruled` event. The selection figures (`selection`, #847) read `misses`, `shadow_misses` and each ticket's `shadow` record (one per gate, by its `ticket`): `minutes_saved` sums the `time` of results whose file is outside the record's `selection`, and is null ("not measured") when no ticket has a `measured: true` record.

## The sweep

`sweep.sh <run-dir>`, on every wake. The orchestrator wakes at least every ten minutes (`wait-any.sh --timeout 570`, one turn per wait, #175), so a worker past its deadline is stopped within that; the chats sweep on the wakes they already have, with no recurring wake-up. For each `in_flight` ticket, reading only the current attempt's files (n = `attempts`), first match wins:

1. A result file, once the worker has ended (above, under `result`): recorded. `complete` → `returned`; `blocked` → `blocked`; `failed` → a failed attempt.
2. An exit record and no result file: a failed attempt.
3. Past `deadline_at`: the worker, every process descended from it and its session's process group are stopped (TERM, then KILL after `ARTISAN_STOP_GRACE` seconds, default 5) and it is a failed attempt.
4. The runner pid is not alive and no process of the session's group is (#792): a failed attempt (a crash that wrote nothing), unless the run's latest orchestrator is `vanished` or `crashed` too (a host restart, #824): the ticket is requeued, no attempt used, with a `requeued` event (`reason: host-restart`) and the lost attempt kept in `requeues`. An empty `runner.pid` (the folder truncated) requeues it too, whatever the orchestrator did (`reason: empty-attempt-folder`).

A failed attempt appends to `failures` and sends the ticket back to `queued`, or, once `attempts` reaches `attempts_per_ticket`, to `blocked` with an `exception` decision queued for the Artisan. The sweep then logs new complete lines of every findings file and recomputes `costs`.

After the state is written, the sweep tries again every board add that failed when its issue was opened (`tracker.sh board-retry`, `references/tracker-board.md`, #146); the queue is the project's, not the run's, so nothing in the state file changes.

Then it files each open decision a verifier named (#230; `verifications[].open_decisions` with `question: null`) through `questions.sh file --criterion 8 --split --raised-by verifier --run`, which logs `guardrail-fired`, and records the question's number on it, so the next sweep files nothing. One the same ticket's verifiers already filed (same case and harm) takes that number. It never blocks the ticket or changes its verdict; a filing that fails is tried again at the next sweep.

**Repair (#151).** Plugin 0.4.0 found a session's `result` event by the start of its line, and current `claude -p` writes `"type"` after other keys, so `output.json` came out empty: every finished worker was judged `failed crashed`, its cost was lost, and after two such attempts an exception gate opened. `sweep.sh repair <run-dir>` mends such a run, once, under the lock:

1. For every ended session (an exit record) whose `output.json` holds no `result` event, it rebuilds `output.json` from the saved `stream.jsonl` (the last whole `result` event, found by its parsed type).
2. Every attempt in a ticket's `failures` that now classifies as `completed` with a result file saying `complete` is taken back: its entries move from `failures` to `repaired`, the attempt it used is given back (`extra_attempts` + 1, as a retry grants one, so a real failure afterwards is a retry, not a new exception), its cost goes into `attempt_costs` (the result file's `cost_usd` or `total_cost_usd` first, else the session's, as the sweep reads it), and an event `repaired` (`ticket`, `attempt`, `cost_usd`, `failures_taken_back`) is logged. When it is the ticket's latest attempt and the ticket is `queued`, `blocked` by its failures (no `blocked_reason`) or `deferred` at its exception gate (no `cut`), the ticket is `returned` with its `result`, as the sweep would have left it, and goes on to verify and merge. An `exception` decision the miscount queued that no gate carries yet is decided (`choice: "resolved by repair"`, `by: "sweep.sh repair"`).
3. An ended orchestrator with no `cost_usd` gets its session's cost; then `costs` are recomputed.

An exception gate the miscount already opened is printed with the command that closes it: `gate-action.sh repaired <run-dir> <issue>` (`references/gate-actions.md`). Running the repair again changes nothing.

**Dry-run first (#154).** `sweep.sh repair <run-dir> --dry-run` takes no lock and writes nothing (no `output.json`, no state, no tracker call; it repairs a scratch copy, so a live run's lock doesn't stop it, and copying the run folder yourself carries that lock). Per attempt it prints the ticket, attempt, the rebuilt result status and cost, the failure that moves to `repaired`, the attempt given back, and the `gate-action.sh repaired` line for each exception gate it would make closable, then `dry run: nothing written`. The real repair afterwards prints exactly those lines. Check the dry-run, then repair.

## The reconciler

`reconcile.sh <run-dir>` is the first thing a new orchestrator runs, crashed predecessor or not. Under one lock:

1. **Git.** A ticket whose branch was merged into the integration branch is `merged`, with the merge commit. Merges are `--no-ff`, so the merge commit sits on the integration branch's first-parent line; a ticket branch still on that line (dispatched, nothing merged) does not count. This comes before the sweep, so a worker whose branch was merged before a crash is not counted as a failed attempt.
2. **Sweep.** As above.
3. **Tracker.** For each ticket in scope, `gh api repos/<repo>/issues/<n>` (open or closed, labels) and `gh api repos/<repo>/issues/<n>/dependencies/blocked_by` (native blockers). A failed read exits 1 with git's merges and the sweep kept and the frontier not recomputed. The responses carry whole issue bodies, so they reach jq on stdin, however long the tickets are (#208). A `queued` ticket the tracker has closed becomes `closed`.
4. **Frontier.** Every `queued` ticket in scope, open on the tracker, not labelled `ready-for-human`, not a Human check (a body marker records `human_check.for`; a Human check in the run is never waited on as a blocker either), whose blockers are all merged into the integration branch (blockers in the run) or closed (blockers outside it, such as a `review-gate` issue), and none of whose blockers is in a slice or risk gate, not containing the ticket itself, that is not yet answered (`gate_holds(blocker; ticket)`: from plan approval, not only once the gate is due; a gate none of whose tickets merged holds nothing, #170). A `queued` ticket held that way through a merged blocker gets `gate_waits`; any other loses it. A `queued` ticket labelled `ready-for-human`, not a Human check, gets `ready_for_human: true`; any other loses it. Printed one per line and stored in `frontier`.

Wave width (Max Agents, the ready tickets, overlapping file sets) is applied to the frontier by `scripts/wave-width.sh pick`, not by the reconciler; see `skills/implement-plan/references/parallel-waves.md`.

## Known limits

- A pid can be reused after its process dies; the sweep and the lock then see a live process. Deadlines bound how long that can mislead the sweep.
- Merged tickets are found by ticket branch. A merged branch that has since been deleted is found only through `merge_commit` already in the state file.
