# Worker scripts

How an orchestrator starts a worker, waits on it and judges it. Files are the truth: each script is tested through the files it writes and reads (`tests/run-ticket.test.sh`, `tests/wait-any.test.sh`, `tests/classify-worker.test.sh`), with a fake `claude` in `tests/fixtures/fake-claude/`. Skills cite them as `${CLAUDE_PLUGIN_ROOT}/scripts/<name>`.

One entry per line: a command, flag or exit code gets a table row or a list line of its own, and a row that grows long continues as a list under its table, so two tickets that add different entries touch different lines.

| Script | Does | Returns |
|---|---|---|
| `run-ticket.sh` | Launches one capped headless worker (or, with `--role orchestrator`, a wave's orchestrator; with `--role verifier`, a ticket's verifier) detached; always leaves an exit record. An orchestrator's runner judges its exit (`wave.sh judge-exit`) just before its exit record lands (#184). `--name` names an orchestrator's or verifier's session (`claude --name`, kept in its exit record, #189); a worker is always `worker-<ticket>`. Refuses to launch into a run folder with no state file (exit 4) | the runner's PID, at once |
| `wait-any.sh` | Blocks in the foreground until a run's files change, or a timeout (`--timeout`, default 110, at most 590 seconds: one orchestrator turn waits on every worker, verifier and merge gate at once) | `new`, `grew` or `changed <path>` lines; 124 on timeout, 2 on bad usage |
| `classify-worker.sh` | Judges one attempt from its files; `--exit-record PATH` reads the exit record from PATH (an orchestrator's runner judging its exit before the record lands, #184) | `<status> <reason>` |
| `sweep.sh repair <run-dir> [--dry-run]` | Mends a run hit by the stream-json miscount (#151), where every finished worker was judged crashed: rebuilds an empty `output.json` from the saved `stream.jsonl`, takes back each failed attempt that now classifies as completed (the failure moves to `tickets.<t>.repaired`, the attempt is given back, its cost recorded, the ticket returned with its result), decides a queued exception "resolved by repair", and names the command that closes an open exception gate (`gate-action.sh repaired`). Running it again changes nothing; it never runs the guard. `--dry-run` (#154) takes no lock and writes nothing (it repairs a scratch copy), prints the lines the real repair would, ends "dry run: nothing written": run it first, then repair | lines; 0 ok, 1 error, 2 usage, 3 the lock is held |
| `stages.sh json\|status\|summary <run-dir>` | The status view (#710), read-only: each open ticket's stage (queued, building, hand-in checks, worker CI, verifying, waiting for the gate, in the gate, waiting on a review), minutes in it and what it waits on (a worker pid, a CI run URL, a gate issue); the run's time by stage; the first-attempt verifier pass share; tool calls workers were denied and suite hosts that did not answer, per ticket. `wave.sh status` prints `status`, `wave.sh report` and `retro.sh facts` carry `json` | JSON or lines; 0 ok, 2 usage, 4 no state file |
| `lever.sh` | The levers on a running run (#76): `steer` (stop a worker and redispatch it with the Artisan's notes, recorded as steering, not a failed attempt), `add` (a ticket joins the run after a one-line approval of model, estimate and new budget, ahead of lower-priority work) and `urgent` (its own approval; one extra slot above Max Agents, from `main`, its own end gate and PR through `end-gate.sh urgent-*`) ([`references/run-levers.md`](../references/run-levers.md); `tests/levers.test.sh`) | lines; 3 the state lock is held (the request is kept for the sweep), 6 refused |
| `tracker.sh new-issue --kind K [--from T] [--field NAME=VALUE]... [--run-dir D] -- <gh issue create args>` | Creates every issue the plugin opens in a project (#146), its body from `--body-file F` (`-` for stdin; `--body TEXT` still works, but no plugin script passes a body as an argument), split when over GitHub's limit (#209); then puts the ones that outlive the run on the project's board (list below) | the issue's URL, as `gh` prints it; gh's status when the issue or a part's comment can't be created, 2 usage |
| `tracker.sh board-retry [--run-dir D] [--project DIR]` | Tries the queued board adds again; `sweep.sh` and `chats.sh sweep` run it | lines; 0 |
| `questions.sh` | A worker's filed question, an open decision from any raiser (criterion 8, [`references/open-decisions.md`](../references/open-decisions.md); `tests/open-decisions.test.sh`), the ticket that waits on it, the answer's way back, Reject and Add ticket rulings and both verdicts of each ruling (`tests/open-decisions.test.sh`), the block a ruling adds to a ticket another worker's open decision named (`tests/finding-open-decisions.test.sh`), pull-or-carry-on for a deferral, provisional cards ([`references/worker-questions.md`](../references/worker-questions.md); `tests/questions.test.sh`) | a ticket number, or lines and tables |
| `checks.sh` | The one reader of the recorded checks (`CODING_STANDARDS.md` `## Checks`): `json` (each check's `needs`; 1 for one that can't be read), `list`, `suite` (the plan's `suite_command`), `run` (the evidence's `checks`; `--worker` skips the check that is the suite, left to the merge gate, and any check `ci-only` lists), `ci-only` (the checks this machine leaves to CI: those needing a capability it lacks, #542), `unwaived` (unproven checks with no `## Waivers` line) and `unrecorded-jobs` (gate-workflow jobs that run no recorded check, #550). Worker, verifier and plan step read checks only through it ([`references/checks.md`](../references/checks.md); `tests/checks.test.sh`) | JSON or lines; 7 a check red, 16 none recorded / nothing to run |
| `checks.sh` (ledger) | The results ledger's one writer (#546, ADR 0006): `run` writes an entry per recorded check from a clean committed checkout (`--ledger`, default `$ARTISAN_RUN_DIR/ledger`), `record` writes the worker's full suite run in a fresh clone, `ledger` lists the entries offered for reuse here (a non-hermetic one only in its own environment) | JSON |
| `checks.sh runnable` | What of a suite command a machine can run: the checks it lacks a capability for are left out and listed (#575). The local merge gate and `worker-suite.sh` run what it gives | JSON |
| `checks.sh unrunnable` | Names each check this machine can't run on a project with no gate workflow, with the fixes (#576). Setup reports its lines and `plan.sh build` reads `--json` | lines or JSON; 0 |
| `checks.sh run --reuse` | The verifier's spot check (#547, ADR 0006): when green ledger entries cover every check, it runs one picked at random (`ARTISAN_SPOT_SEED` pins it); on a mismatch it discards the writing session's entries and runs the rest, and `verify.sh judge` files a `needs-triage` finding | JSON with `spot_check` |
| `checks.sh run --leave-ci` | The verifier on a local merge gate: leaves out only the checks `ci-only` lists, and runs the suite (#542) | as `run` |
| `built-screenshot.sh` | A journey-step ticket's built screenshot (#333): `capture --run-dir D --ticket T --attempt N --step S` runs `capture.sh` from the worker's build into `D/screenshots/T.N/` and prints the evidence record's `built_screenshots` entry; `stored --run-dir D --record F` lists the entries whose files are in the run folder, which `verify.sh judge` counts for the built-screenshot criterion | JSON; 1 capture failed, 16 no capture command |
| `gate-screens.sh` | A slice gate's journey steps (#334): `build D T... [--upload]` gives, per built step of the tickets, the design screenshot link (`docs/journeys/screenshots/<step>.<ext>` on the integration tip), the built files (committed through the contents API to the run's `ci/<run-id>-screenshots` branch with `--upload`) and the verifier's differences, for the packet's "Journey steps" section; `tick D T...` ticks the "Built screenshot of … matches its design screenshot by eye" items on those tickets' Human checks, which `gate.sh approve` runs | JSON; 1 error |
| `capture.sh` | Captures one named journey step into a folder with the project's `capture_command` (#323): `capture.sh <step> <folder>`. The one entry point, so no other script knows the kind of capture; how it tells a screenshot from a transcript is in its header (`tests/capture.test.sh`) | the captured paths; 1 failed or captured nothing, 16 none recorded |
| `ci-provider.sh` | The CI provider dispatcher (ADR 0007, #539): the one way to CI for the merge gate and a worker's CI run. `provider` prints the project's provider (`ci_gate.provider`, `github-actions` when it names none, an error when the config can't be read); `--provider P --repo O/N --workflow FILE <operation>` runs a run operation (start, which prints the run's handle, find-run, view, started, cancel, failed-jobs, log, list-runs, run-params, param-defaults, push-branch, delete-branch, repo-id, manual-start-check, capabilities) or a provider feature (GLOSSARY.md) on that provider's adapter, `lib/ci-provider-<provider>.sh`, which maps its provider's runs into the neutral shape `{id, sha, status, conclusion, url}` (`tests/ci-provider-contract.sh`, the contract every adapter passes; `tests/ci-provider-github-actions.test.sh`) | the operation's output; 2 no adapter or an unreadable config, 64 an operation the provider does not support, 75 a start refused for the API limit |
| `ci-provider.sh` setup operations | For the CI skill (#552): `detect [DIR]` names the providers a repo uses; `--provider P` then `detect DIR`, `install-starter DIR STARTER_DIR COMMIT`, `schedule-check DIR NAME CRON COMMAND` (a workflow that files a `needs-triage` ticket when red, on the project's board when it names one and has a `PROJECT_TOKEN` secret), `gate-jobs DIR WORKFLOW` (the gate workflow's jobs and their shell scripts, #550) and `checklist DIR` (the CI checklist). For changes outside the repo (#558), called by `project-setup.sh outside`: `repo-settings`, `apply-repo-settings`, `branch-ruleset`, `apply-ruleset`, `create-repo`, `transfer-command` (prints, never runs), `secrets` (names and set commands, no value) and `runner-flags`. A write never overwrites | the paths written, or the table; 1 refused or not detected, 2 usage |
| `worker-ci.sh` | A worker's CI run on its own branch for the checks `checks.sh ci-only` lists (#194): `run` pushes the branch, dispatches the gate workflow with `ci_gate.worker_inputs` and waits for that run (`--wait-run ID` waits on one an earlier call dispatched); `check` says whether a run is green for exactly a commit (the verifier's check). Both reach CI only through `ci-provider.sh` (#540). No PR ([`references/checks.md`](../references/checks.md), "A worker's CI run"; `tests/worker-ci.test.sh`) | JSON; 7 red, 16 nothing to run on CI, 19 no verdict |
| `worker-suite.sh` | A worker's full suite before hand-in (#406): `run` sends the worker's commit to the suite host (`suite_host` in `host.json`, no default) and runs the recorded suite there in a fresh clone; with no suite host it runs the gate workflow on the worker's branch (`worker-ci.sh run --full-suite`, #543); on the suite host itself (hostname, `own_names` in `host.json`, or `ARTISAN_SUITE_HOST_NAMES`) it clones and runs here with no ssh (#438) (`lib/remote-suite-lib.sh`); the clone runs `worktree_setup` first, and a failing one is `reason: "setup"`, not a red suite (#479); with neither, or when the host doesn't answer, it runs nothing and the worker runs the guard and covering tests ([`references/checks.md`](../references/checks.md), "A worker's full suite"; `tests/worker-suite.test.sh`) | JSON for `tests.full_suite`; 7 red, 17 not run (no suite host and no gate workflow, unreachable, link failed), 19 no verdict (CI, or past `--timeout-minutes`, #763), 16 no recorded checks |
| `worker-suite.sh` (ledger) | A worker's hand-in runs each recorded check once (#546, ADR 0006): `run` first reads the run's results ledger, and checks `checks.sh run --worker` already ledgered green for the commit's tree aren't run again (all of them: `where: "ledger"`; some: the rest run, listed in `ledger_reused`); a check whose newest entry is red runs again, so a flaky failure reruns on the same tree (#723), unless the host can't run it, when its red entry stands; a suite that runs is ledgered through `checks.sh record` (`ledger` in its record), and a green joined run under each check's own command too (#740) | JSON for `tests.full_suite` |
| `worker-suite.sh preflight [--dir D] [--host H] [--command CMD] [--seconds N] [--log FILE]` | The suite host's check before a wave dispatches anyone (#423, from `wave.sh launch`): starts the recorded suite on the host against D's HEAD and gives it N seconds (default 10), timed by `timeout` or, on a host without one (macOS), by a watcher of its own; failing in them is a broken host, with `reason` `setup` (the clone's `worktree_setup` failed) or `missing-tool` (a command-not-found line, naming the tool; #479) (`tests/worker-suite.test.sh`) | JSON; 0 working, 7 failed within its seconds, 17 nothing run, 16 no recorded checks |
| `selection.sh` | The selection module (ADR 0008, #837; `tests/selection.test.sh`): `floor --base REF [--head REF]` prints the floor of a change, every test file that names a changed path (its file name), the guard tests (`guard <name>` lines in a `guard.txt`) and the learned floor's entries for the changed paths (`.artisan-agent/learned-floor.txt`, `<path> <test file>` per line); `index` prints the test index, `<path>: <header>` per test file, cached in the git folder until a test file changes; `risk --base REF [--head REF] --ticket FILE --out FILE [--suite CMD] [--config FILE]` is the verifier's change-risk step (#839): a judgment on claude-sonnet-5-5 capped at $0.25 (none for a docs-only change, low by default), raised by the areas' `risk:` floors, then the extra tests through `selected_tests_command` or the full suite when high; its record to FILE | lines; 0, 1 no repo or bad ref, 2 usage |
| `selection.sh` flags after a miss (#845) | `floor` and `risk` take `--learned FILE`, a second learned-floor file (the run's `learned-floor.txt`, not yet in the repo's `.artisan-agent/learned-floor.txt`); `risk` takes `--risk-floor RISK` and `--tighten REASON`, which raises a low judgement to medium and records the reason in `reason` and `floors` (`{tightened, risk}`). `end-gate.sh` writes the run's file when it records a miss; `verify.sh` and `wave.sh` pass it; `retro.sh deliver` lands it in the retro PR | as above |
| `verify.sh`, `evidence.sh` | A fresh verifier per ticket, and the evidence contract shown on the ticket and in the wave digest ("Verification and evidence", below); open decisions a verdict names are kept for the sweep, which files them split (#230) | one verdict line; Markdown |
| `verifier-deadline.sh` | The verifier's deadline: the recorded checks' measured time plus a criteria allowance, the fixed 30 minutes without history (#347); `verify.sh start` and `plan.sh build` call it | one JSON object |
| `plan-done.sh` | Whether a plan's work is on main (#431): every ticket closed, and for each one a run of the repo merged, the run's integration branch or the ticket's `merge_commit` is an ancestor of origin's main, fetched now. The one check for closing or reporting a plan done (`skills/implement-plan/references/plan-issues.md`) and for `resolve-scope.sh`'s blocker plans (`tests/plan-done.test.sh`) | one JSON object `{plan, done, main, open, not_on_main: [{ticket, branch, run}], unrecorded}`; exit 0 done, 3 not done |
| `page-check.sh` | The page-script check for a UI ticket (#268): `page-check.sh run --repo DIR --base B --tip T [--file CONFIG] [--command CMD]`. When `git diff B...T` changes an `.html`/`.htm` page it loads each page's inline scripts (and local `src` scripts) in node against a stub document and window, no browser, and fails on a syntax or top-level error (a duplicate `const`); the project's `page_check_command` runs instead when set, with the pages in `ARTISAN_PAGE_FILES`. No HTML in the diff runs nothing; no node on PATH skips the built-in check and says so. `verify.sh start` runs it and `judge` fails every criterion on a red one (`tests/page-check.test.sh`) | one JSON object `{checked, ran, passed, pages, errors, skipped?}`; 1 a page script failed, 2 usage |
| `pushed.sh` | The ticket branches the plugin pushes (#211): `note` records a branch `worker-ci.sh run` pushed for a run's worker (a file under `pushed/`, no lock); `prune` folds the notes into the state's `pushed` and deletes on the remote each branch whose ticket is closed or has left the run, only when its tip is the commit pushed or one already merged; `wave.sh close` and every sweep run it (`references/state-file.md`; `tests/pushed-branches.test.sh`) | `deleted <branch>` lines; a branch someone else pushed to is left and a failed delete kept for the next sweep, each with a warning on stderr |
| `move.sh` | Moves an idle run between laptop and always-on host through its `runs/<id>` branch; the run lock travels with the state; `out` marks the local copy moved before the push and undoes it if the push fails, so the run is never live twice; `snapshot` pushes the same snapshot without moving the run, which `wave.sh report` does after every wave (`skills/implement-plan/references/host-and-move.md`; `tests/move.test.sh`) | lines; 3 not live here, 4 not idle, 5 live elsewhere, 6 a push refused, 7 `snapshot` with no remote |
| `upstream-check.sh` | The retro's upstream-updates check: refresh, compare, mechanical check, judgement agent (`dontAsk`, only Read, Glob, Grep, Write and `diff`, #214), report, port tickets (`skills/retro/SKILL.md`, "Upstream check"; `tests/upstream-check.test.sh`) | lines and tables; 10 moved |
| `model-prices.sh` | The retro's price check (#91): a capped agent (`dontAsk`, #214; only a Read of the prices file, a Write of its answer file and WebFetch on the pricing page's hosts, #245) reads Anthropic's published pricing, compare against `references/model-prices.json`, offer the update; nothing changes until `apply` (`skills/retro/PRICES.md`; `tests/model-prices.test.sh`) | "no price change"; a table, 10 differ; 1 "price check failed" with the denied calls |
| `login-check.sh` | The login-expiry check before a run on the host; `stamp` records the login in `login.json` (never `host.json`); `legacy` and `cleanup` fix a `host.json` an old stamp made (`skills/setup/HOST.md`; `tests/host.test.sh`) | 15 refused |
| `host-notice.sh` | Before a run starts: does this project's `host_configured` send it to a host this machine is not? Prints the one-line notice and offer (`skills/setup/HOST.md`; `tests/host.test.sh`) | 0 run here, 10 offer the host first (this script's own; not `wave.sh`'s 10) |

`tracker.sh` ([`references/tracker-board.md`](../references/tracker-board.md); `tests/tracker.test.sh`):

- With `tracker.board` set and a kind that outlives the run (`plan`, `finding`, `human-check`, `rework`, `split`, `recommendation`, `design`), `new-issue` adds the issue to the board and sets each `fields_at_filing` field from `--field`, else from ticket T's value on the board.
- `gate` and `question` issues never go on the board.
- A failed board step warns, queues the add in `.artisan-agent/runs/.board/pending.jsonl` and, with a run, records `board-add-failed`; the issue stands.
- `board-retry` gives an add up, with a warning, after `ARTISAN_BOARD_TRIES` failed retries (default 10).
- A body over GitHub's 65,536-character limit is posted whole: the issue body holds what fits and says it continues in the comments, and each further part follows as a comment, in order, each under the limit.
- Parts break between lines (a line too long for one part is cut between characters); a code fence cut by a break is closed and opened again.
- No script passes an issue body to `gh` as an argument, and every `gh issue list` that looks for an issue a crashed call may have opened passes `--limit 10000` (`gh` lists 30 otherwise; both checked by `tests/tracker.test.sh`).

Each script's header has its full usage.

## Files in a run folder

All paths are inside `.artisan-agent/runs/<run-id>/`. `<t>` is the ticket, `<n>` the attempt (1 unless `--attempt` says otherwise).

| Path | Written by | What |
|---|---|---|
| `results/<t>.<n>.exit.json` | runner, last, atomically | the exit record |
| `results/<t>.<n>.result.json` | the worker (path in `$ARTISAN_RESULT_FILE`) | the worker's result file; its shape belongs to the worker skill |
| `results/findings/<t>.jsonl` | the worker (path in `$ARTISAN_FINDINGS_FILE`) | one finding per line, appended across attempts |
| `results/merge-<t>.<n>.g<k>.json` | the merge gate's runner (`merge-gate.sh start`), atomically | the outcome of gate `<k>` for attempt `<n>`: `{exit_code, record, finished_at}`; `wave.sh merge` acts on it. A merge batch's: `results/merge-batch-<b>.g<k>.json` (its runner's files `merges/batch-<b>.g<k>.*`, suite `merges/batch-<b>.g<k>.suite.log`) |
| `merges/<t>.<n>.g<k>.gate.pid`, `.gate.log`; `merges/<t>.<n>.suite.log` | the gate's runner; the local suite | the runner's pid and log; the suite's output |
| `workers/<t>.<n>/runner.pid` | runner | the runner's PID, for the sweep |
| `workers/<t>.<n>/session.pgid` | runner | the session's process group id: the sweep keeps the ticket in flight while any process of the group lives, even after the runner is gone (#792) |
| `workers/<t>.<n>/output.json` | the runner | the stream's final `result` event (what `--output-format json` printed), including its result text |
| `workers/<t>.<n>/stream.jsonl` | `claude --output-format stream-json --verbose` | the session's whole event stream |
| `workers/<t>.<n>/usage.json` | the runner | the latest `rate_limit_event`, per window, with the time the runner received it (the usage guard reads it); `rate_limits: null` and `no_plan_windows: true` when the events carry no five-hour or seven-day window (an account with no plan windows, #251) |
| `workers/<t>.<n>/prompt.md`, `stderr.log`, `runner.log` | runner | the full prompt as sent, and logs |
| `results/verify-<t>.<v>.result.json`, `.exit.json` | the verifier, the runner | the verdict and the verifier's exit record |
| `prompts/verify-<t>.<v>.md`, `.criteria.json` | `verify.sh start` | the verifier's prompt and the criteria it was given |
| `verify/claims/<t>.<v>/` | `verify.sh start` | the claim on verifier `<v>`: one start launches it, however many run at once |
| `verify/checks/<t>.<v>.json`, `.logs/` | the verifier, through `checks.sh run --out` | the checks it ran (recorded, or its fallback) and their full output |
| `verify/<t>.<n>.evidence.json`, `.comment.md` | `verify.sh judge` | the evidence contract as built (also in the state file), and the comment posted on a fail |
| `steering/<t>.<n>.json` | `lever.sh steer` | the Artisan stopped attempt n and gave notes; the sweep records it as steering, not a failure |
| `pushed/<at>.<pid>.json` | `pushed.sh note` (from `worker-ci.sh run`, in a worker), renamed into place | a branch the worker pushed, `{branch, sha, remote, by, at}`; `pushed.sh prune` folds it into the state's `pushed` and removes it |
| `levers/<kind>-<t>.json` | `lever.sh add`, `urgent` | an approved addition or urgent ticket; the sweep puts it in the scope |
| `.wait-any.seen` | `wait-any.sh` | what the waiting caller has already seen |

`wait-any.sh` watches only `results/`. Anything starting with a dot is a write in progress and is skipped.

The exit record:

```json
{"ticket":"46","attempt":1,"exit_code":0,"reason":"exited","runner_pid":123,
 "started_at":"2026-11-10T19:38:48Z","finished_at":"2026-11-10T19:39:14Z",
 "max_budget_usd":"3.00","max_turns":60,"deadline_seconds":3600,"permission_denials":0,
 "output":"workers/46.1/output.json","result_file":"results/46.1.result.json"}
```

`reason` is `exited` (claude ended by itself, including a crash or being killed from outside), `deadline` (the runner stopped it at its deadline, never before it, or on ALRM, which brings the deadline forward to now), `stopped` (the runner got TERM or INT and stopped it) or `runner-error` (the runner itself failed). `exit_code` is claude's, so 128 + the signal number when it was killed (137 for SIGKILL, 139 for SIGSEGV). If the runner itself gets SIGKILL, it can't write the record; `classify-worker.sh` reports that as `failed vanished`, because the runner PID is gone and there is still no exit record on a second look (the runner writes the record in its exit trap and then exits, so a dead PID alone proves nothing). A runner pid file that is empty or unreadable is an error, exit 3, never `vanished`: callers (`verify.sh`, `wave.sh`, `sweep.sh`) stop and run again instead of treating it as a dead session.

A session that outlives its killed runner is `running`, not `vanished` (#805): `state_session_alive` in `lib/state-lib.sh` is the one check `sweep.sh`, `classify-worker.sh`, `budget.sh`, `lever.sh` and `move.sh` share, and `lever.sh steer` stops such a group itself.

`permission_denials` counts the tool calls the session was denied, from its final result event (the calls themselves are in `output.json`). Every headless session starts with `lib/headless-lib.sh`'s `headless_args`: `--permission-mode dontAsk` and its allowlist, so a tool outside the allowlist is denied at once and never waits on a prompt, whichever `claude` is on PATH (#187). The retro's two other headless steps, `upstream-check.sh run` and `model-prices.sh fetch`, start the same way with allowlists of their own and report a denial in the error when the agent wrote no answer (#214). `model-prices.sh fetch` grants exactly the prices file, its answer file (each by its absolute `//` path) and the pricing page's hosts, and says "price check failed" with each denied call (`headless_denied_calls`) when the agent gave no usable answer (#245). `tests/headless-args.test.sh` fails if any script launches `claude -p` without `headless_args` (the setup hook probe is the one listed exception).

A headless session can't write under a `.claude/` folder (Claude Code protects every one, whatever `--add-dir` grants), so `lib/headless-lib.sh`'s `headless_check_write_target` refuses a write target with a `.claude` path component, naming the protected folder: `state.sh init` for the run folder, `run-ticket.sh` for every `--add-dir` it passes on (workers, orchestrators, verifiers) and `retro.sh` for its work folder; reading under `.claude/` stays allowed (#249; `tests/headless-args.test.sh`).

## Caps

| Cap | Value | Override |
|---|---|---|
| `--max-budget-usd` | twice `--estimate-usd` | none |
| `--max-turns` | 40 per estimated dollar, rounded up, at least 20 | `--max-turns` |
| wall-clock deadline | twice `--expected-minutes` | `--deadline-seconds` |

Because `--max-turns` limits each turn rather than the whole run, the budget cap and the deadline are what really bound a worker. Hitting any cap is a failed attempt.

## Completion

A worker's session is judged by its result text, never by its exit code alone: a session blocked by a hook exits 0 with `is_error: false`. The runner adds notes to every prompt that give the worker its file paths, tell it not to leave background commands running, and ask it to end its final reply with this line, only once the ticket is done and the result file is written:

```
ARTISAN-WORKER: complete
```

An attempt is `completed` only when the JSON output is a `success` with `is_error: false`, the last non-empty line of its result text is the completion line, and the result file exists. A clean exit without the line is `not-completed`. Every `failed` reason (`deadline`, `stopped`, `budget`, `turns`, `error`, `crashed`, `vanished`) is a failed attempt.

## Detachment

The runner starts a new session (`setsid`, or perl's `POSIX::setsid` on macOS, which has no `setsid` command) under `nohup`, with stdin from `/dev/null`. It doesn't belong to the launcher's process group or terminal, so the launcher exiting, a hang-up, or the Bash tool's 2-hour cap on background commands won't stop it. The worker runs in its own process group under the runner, so the runner can stop it, and anything it left running, without stopping itself. When the worker exits, the runner stops anything still running in that group.

## Needs

`bash` 3.2 or later, `awk`, `perl` (macOS, where `setsid` is missing) and `jq` (`classify-worker.sh`). All ship with macOS and with GitHub's Ubuntu runners.

## JSON that grows with the run

- JSON that grows with the run or the tracker (a `gh api` or `gh issue view` response carrying issue bodies, a map built over the scope, a gate recorded in the state) never reaches jq as a `--arg` or `--argjson` value: Linux refuses one argument over 128 KiB, and macOS all of them together over 1 MiB (#203, #208).
- It reaches jq on stdin (`jq '. as $x | …' <<<"$json"`, or `--slurpfile x /dev/stdin <<<"$json"` beside a file input), or from the file that already holds it (`--slurpfile`, `--rawfile`).
- A map built over the scope is kept as one JSON object per line and merged inside jq (`reduce $xs[] as $e ({}; . + $e)`).
- Temporary data stays out of the checkout and the run folder: where a new file is the only way, it is made with `mktemp` under `${TMPDIR:-/tmp}` and a trap removes it whether the command succeeds or fails.
- `tests/jq-args.test.sh` fails on each form; `tests/large-json.test.sh` and `tests/gate-actions.test.sh` run reconcile, parking and the gate actions on data over the limits and check that nothing is left in `TMPDIR`.

## Hand check

Not covered by the script tests; to do once by hand on the machine that will run workers:

1. In a throwaway repo, launch a real logged-in worker with `run-ticket.sh --estimate-usd 1 --expected-minutes 150 --max-turns 60 -- --no-session-persistence --model haiku`. Use a prompt that keeps it busy cheaply for more than 2 hours, for example a foreground `sleep 540` repeated about 15 times with a file check between each. That gives a $2.00 budget and 60 turns, enough room that neither cap ends the run before the 2 hours.
2. Close the launching terminal or chat at once.
3. After 2 hours, check that `workers/<t>.1/runner.pid` is still alive. When it ends, check that `results/<t>.1.exit.json` exists and that `classify-worker.sh` gives the expected status.

# Config and the plan step

How the plan step reads the project config, estimates a run and records the numbers the Artisan approved. Tested in `tests/config-plan.test.sh`.

| Script | Does | Returns |
|---|---|---|
| `config.sh` | Reads `.artisan-agent/config.yml` with every missing key filled from its default | the effective config as JSON, or one setting |
| `plan.sh build` | Turns a draft plan into the run envelope: config with this run's overrides, estimates, caps, total and budget | the plan JSON for `state.sh init` |
| `plan.sh build` (shared folders) | Lists each `expected_files` entry ending in `/` that two or more tickets in scope share, naming the tickets (`shared_folder_warnings`, #415): the wave picker treats them as overlapping and runs them one at a time. `plan.sh render` shows one line per entry under "Needs your attention"; never blocks approval | the plan JSON |
| `plan.sh build` (local gate) | On a local merge gate with a gate workflow, lists each recorded check this machine can't run (`local_gate_skipped_checks`, #462): a warning that the gate can't run it here. `plan.sh render` names the check and where the mode was set (project config, host.json, environment or default) under "Needs your attention"; never blocks approval | the plan JSON |
| `plan.sh build` (no gate workflow) | Lists each recorded check this machine can't run when no gate workflow can run it either (`unrunnable_checks`, from `checks.sh unrunnable --json`, #576). `plan.sh render` names each with its fixes under "Needs your attention"; never blocks approval | the plan JSON |
| `plan.sh build --override-human-check <t> "<criterion>" --why TEXT` | Flags each criterion in a ticket's optional `acceptance` list that reads as needing a person, or is measured on the run's PR or CI run after merge (`human_check_flags`, `after_merge: true`; `lib/criteria.py after_merge_criterion`, #244); records the Artisan's overrides (`human_check_overrides`). `state.sh init` refuses a plan with a flag left (`references/human-checks.md`) | the plan JSON |
| `plan.sh build --override-merge-gate <t> "<criterion>" --why TEXT` | Flags each criterion, read as for Human checks, that reads as needing CI, a PR or the full suite in a form the verifier wouldn't leave to the merge gate (`merge_gate_flags`, `lib/criteria.py needs_merge_gate`); records the Artisan's overrides (`merge_gate_overrides`). `state.sh init` refuses a plan with a flag left (`references/human-checks.md`, "Merge-gate flags") | the plan JSON |
| `plan.sh build --override-open-decision <t> --why TEXT` | Lists each open decision the draft's `open_decisions` records (`open_decision_flags`, first under "Needs your attention"); records the Artisan's reason for keeping the ticket in (`open_decision_overrides`). `state.sh init` refuses a plan with a flag left (`references/open-decisions.md`) | the plan JSON |
| `plan.sh drop --draft F <t>` | Files each open decision the draft records on the ticket and its dependents through `questions.sh` (criterion 8, `--raised-by plan`, `--non-blocking`, no run), then takes them out of the draft's scope, waves, tickets and gates and records them in `dropped`; a retry files only what failed | one line per filing and the tickets dropped; 1 with no open decision on the ticket or a failed filing |
| `plan.sh render` | Prints the one approval: waves, model, estimate and expected files per ticket (a warning for each ticket with none, which runs alone), total, Max Agents, the suite command (the recorded checks, a change from them, or the fallback) and every config number | Markdown |

**The draft's shape.** At the top, `plans` and `spec`, copied from `resolve-scope.sh`'s output (they name the orchestrators, #189; leave them out when the Artisan named no issue). Per ticket in scope: `title`, `model`, `blocked_by`, `expected_output` and `expected` (`input_tokens`, `output_tokens`, `minutes`), and optionally `acceptance` (its criteria, which the build checks for ones needing a person).

Optionally `ci: true` on a CI ticket: the build sets each ticket's `priority` from scope order (plan order, then listed order) with `ci` tickets first, `0` for the first and one lower for each next, so the wave picker follows the approved order; `lever.sh add` tickets (1, urgent 2) stay above (#416).

At the top, optionally `open_decisions`: `[{ticket, case, harm, recommendation}]`, the plan step's criterion-8 check (`references/open-decisions.md`). `blocked_by` is required: the ticket numbers of its open blockers, copied from `resolve-scope.sh`'s `tickets[].blocked_by` (native dependencies, or the body's "Blocked by" line where the tracker has none; a blocker outside the scope is kept). `[]` is valid; a ticket with no `blocked_by` field makes `plan.sh build` exit 1. The critical path, a hands-on pick's delay and parking all read it. `plan.sh` makes no tracker calls.

## The project config

`.artisan-agent/config.yml` is committed. Every setting and its default is in `templates/config.yml`, the one place defaults are written; `/artisan-agent:setup` copies it into a project. A key left out or left empty falls back to its default; a value of the wrong type stops the read with the key named. The file is plain YAML: maps, scalars, `[flow, lists]` and `- item` lists of scalars (`scripts/lib/yaml-subset.py`, standard-library `python3`).

With an `agent_standards_repo`, a key left out or left empty takes the value in that repo's `.artisan-agent/config.yml` before the plugin default (`config.sh` reads a cached clone at its default branch; `plan.sh build` fetches it first).

| Setting (ticket #55) | Key | Default |
|---|---|---|
| Max Agents | `max_agents` | 5 |
| sweep (minutes before `chats.sh due` says sweep again; no recurring wake-up) | `sweep_minutes` | 5 |
| context drain | `context.drain_percent` | 30 |
| context review | `context.review_percent` | 50 |
| chat warning | `chat_context.warn_percent` | 30 |
| chat automatic compaction | `chat_context.compact_percent` | 40 |
| chat expected window (tokens) | `chat_context.window_tokens` | 1000000 |
| overrun allowance | `overrun_allowance_percent` | 25 |
| usage reserve | `usage_reserve.five_hour_reserve_percent`, `usage_reserve.seven_day_ceiling_percent` | 20, 90 |
| stale usage reading | `stale_usage_minutes` | 10 |
| attempts per ticket | `attempts_per_ticket` | 2 |
| small run, its gates carried to the end gate (#407; 0 off) | `small_run_tickets` | 3 |
| risk gates hold their dependents instead of being reviewed after the fact (#705) | `blocking_risk_gates` | false |
| deferral review | `deferral_review_days` | 30 |
| evidence threshold | `evidence_threshold` | 3 |
| hands-on nudge | `hands_on_nudge_runs` | 5 |
| orchestrator turn budget (#175) | `orchestrator_turns.base`, `orchestrator_turns.per_ticket`, `orchestrator_turns.per_ci_gate` | 20, 12, 10: `wave.sh launch` gives each wave's orchestrator `--max-turns` base + per_ticket x T + per_ci_gate x G, T the scope's tickets not merged or blocked (at most Max Agents, at least 1), G = T when the merge gate runs on CI, else 0 (source in `templates/config.yml`) |
| orchestrator dollar cap (#216) | `orchestrator_usd_per_turn` | 0.025: with no estimate from `--estimate-usd` or the plan's `orchestrator.estimate_usd`, `wave.sh launch` estimates a wave's orchestrator at its `--max-turns` x this rate and `run-ticket.sh` caps it at twice that, so a 40-turn wave gets $1.00 ($2.00 cap) and a 130-turn wave $3.25 ($6.50 cap); recorded waves cost about $0.30-0.60 at 40 turns, at most $0.015 a turn; the plan's approval shows each wave's orchestrator turns, estimate and cap (source in `templates/config.yml`) |
| orchestrator restarts (#707) | `orchestrator_restarts` | 2 per wave: an orchestrator that exits non-zero, or cleanly with a ticket left without a verdict (not while the run is parked on CI: that ticket stays `returned` for the next orchestrator and the exit counts no restart, #823), is relaunched for the same wave with no decision (`wave.sh status` says `next: launch` and logs an `orchestrator-restart` event; `wave.sh report` counts them); a park on usage, CI, the base or a review holds the restart until it lifts; the exit past the cap, or an `unmerged`-only exit, opens the `orchestrator-exit` decision; 0 switches restarts off; source: run p565-1207, where every orchestrator exit was answered "resume" and one waited 5.4 hours (source in `templates/config.yml`) |
| a worker's CI run inputs (#194) | `ci_gate.worker_inputs` (a map; each passed to the provider's `start` as `key=value`) | none: a worker's branch run is the gate's own run, which the merge gate may reuse; set, it never reuses it |
| merge gate with no CI verdict (#386, #461) | `ci_gate.start_wait_minutes` (`wave.sh` passes it as `merge-gate.sh ci --start-minutes`) | 10: a gate run no runner took (dispatch failed, or still queued after 10 minutes) gives no CI verdict, so the gate parks the run on CI naming the commit; it never runs the suite here instead (source in `templates/config.yml`) |
| flaky merge gate (#791) | `ci_gate.quarantine_file` (`wave.sh`'s `quarantine_flaky`) | empty: a test that fails a gate and passes on the rerun is a flaky-test finding; set, it is quarantined in that file on the integration branch (in `tests/run.sh`'s format, or `quarantine-check.sh`'s with a 30-day expiry when the file names an expiry, #806) with one fix ticket, and the end gate packet lists it (source in `templates/config.yml`) |
| merge gate stays under the GitHub API limit (#460) | `ci_gate.poll_seconds`, `ci_gate.rate_limit_threshold` (`wave.sh` passes them as `merge-gate.sh ci --poll-seconds` and `--rate-threshold`; `ARTISAN_CI_POLL_SECONDS` overrides the interval, `ARTISAN_CI_RATE_CHECK_SECONDS` sets how often the limit is read) | 60, 300: the gate polls CI every 60 seconds at first (it was 20), the interval growing by half each poll up to four times that; it reads `gh api rate_limit` (no call used) before dispatching and about once a minute, and with fewer than 300 calls left it logs a `rate-limited` event (`wave.sh status` shows it) and waits for the reset; a reset past its deadline, or a dispatch that fails for the limit, parks the run on CI with reason `rate limited: …` (source in `templates/config.yml`) |
| merge gate waits for a runner (#258) | `ci_gate.runner_wait_minutes` (a list of whole minutes; `wave.sh` passes it as `merge-gate.sh ci --runner-waits`) | 15, 30: a gate run whose only jobs that did not pass were cancelled for want of a runner is rerun after each wait; `[]` parks it at once (source in `templates/config.yml`) |
| areas, per-area gates | `areas` (`<name>: {paths, gates}`) | none |
| Agent standards repo (#545), whose `.artisan-agent/config.yml` fills a key the project leaves empty | `agent_standards_repo` (`team_guardrails_repo` is an alias) | none |
| the project's board (#146) | `tracker.board` (`{owner, number, fields_at_filing: [field names]}`; `references/tracker-board.md`) | none: no issue goes on a board |
| worktree setup command (run once in every new integration, worker, verifier, hands-on, end-gate and `design.sh prototype` worktree; `ARTISAN_MAIN` is the main checkout; the run's `plan.config` value, overrides included, else this one, #252; a failure is reason `setup`; at `wave.sh start`, exit 6 and an `integration-setup-failed` event, with no worktree left; at the end gate, an `end-gate-setup` decision, #182; empty in a project with a `package.json`, a warning under "Needs your attention" in `plan.sh render`) | `worktree_setup` | none |
| worktree setup time limit (#181), in seconds (the run's `plan.config` value, else this one, #252) | `worktree_setup_timeout` | 900: a setup still running then has its process group killed and fails with reason `setup`, `setup timeout after <n>s` and its stderr tail |
| estimate multipliers | `estimate_multipliers` (`<model id>` or `all`: number) | none |
| minimum estimates | `minimum_estimates` (`<model id>` or `all`: dollars) | Fable $2.00, Opus $1.00, Sonnet $0.50, Haiku $0.10, all $0.50 (source in `templates/config.yml`) |
| host configured | `host_configured` | false |
| extra Human check phrases | `human_check_phrases` (a list, added to `references/human-checks.md`'s) | none |
| phrases that make a criterion read as needing the running app (#424) | `running_app_phrases` (a list) | none: the plan step lists a matching criterion as a warning, never blocking |
| where this project's merge gate runs (#343) | `merge_gate` (`local` or `ci`) | empty: the machine's `merge_gate` in `host.json` decides, and unpinned (`auto`) it is `ci` with a recorded `ci_gate.workflow`, else `local`; `ci` needs `ci_gate.workflow` (the plan step says so otherwise); the plan names the mode and its source (source in `templates/config.yml`) |
| merge gate time limit (#200), in minutes | `merge_gate_minutes_limit` | 6: the plan step on a CI machine says so in one line when the expected CI minutes per merge are over it; the retro says so when the run's median merge gate was, and proposes a ticket to bring it back under. Nothing refuses, blocks or fails over it (source in `templates/config.yml`) |
| runtime folders the main-checkout guard lets sessions write (#191) | `main_checkout_runtime` (a list of folders relative to the repo root, each ending in `/`; runtime files only, never source; `references/main-checkout.md`) | none; this repo lists `.claude/orchestrator/` |
| release skip on the CI merge gate | `merge_gate_skip_paths` (a list of globs, `*` crossing `/`; the last match wins, a leading `!` means never skip) | none (every merge runs CI); this repo lists its version files, the plugin's changelog and `*.md` outside `plugins/` (the plugin's own files come after `!plugins/*`, which would otherwise deny them) |
| test selection (ADR 0008, #793) | `test_selection` (`on`, `shadow` or `off`; any other value is refused naming the key) | `on`: a change runs its test selection in place of the full suite; `shadow` computes it and compares it with the full suite's results; `off` always runs the full suite. It takes effect only with a `selected_tests_command`; `plan.sh render` says in one line when none is recorded. A worker's hand-in (`worker-suite.sh run`, #838) runs the floor in place of the full suite, and skips an empty floor as "no tests selected" |
| the command that runs a list of test files (#837) | `selected_tests_command` (the test files, each shell-quoted, replace `{tests}`, or are appended when it has none) | none: every stage runs the full suite; project setup drafts and proves one |

## Overrides are for this run only

`plan.sh build --set key=value` and, once the run has started, `state.sh override <run-dir> <key> <value>` change a number in the plan's `config` and record `{value, project}` in its `overrides`. Neither writes `config.yml`; a lasting change is job 23, made by PR. The key must be a setting above (dotted), or `estimate_multipliers.<model>` or `minimum_estimates.<model>`, and the value must have the setting's type. `max_agents` and `attempts_per_ticket` are kept in step at the top of the plan, where `state.sh` and the sweep read them.

Once the run has started, a ticket's `expected_files` and the plan's `gates` change through `state.sh set-plan <run-dir> [--by NAME] <ticket> expected_files [path...]` and `state.sh set-plan <run-dir> [--by NAME] gates <gates-json>` (#700), never by editing `state.json`: it replaces the field under the run lock and logs one `plan-set` event with the old and new value, who asked and the writer pid. It refuses another field or a gate whose kind is not slice, risk or end (2), a ticket not in the plan (4) and a lock another writer holds (3). It also refuses a slice gate with neither `slice` nor `after`, or a risk gate without `after` and `tests` (2). A slice or risk gate whose review is open, or that a ticket's `gate_waits` names, can't be dropped or moved to another place in the list, since its id is its kind and position (6, #733).

## Estimates

In estimated dollars, per ticket, then summed; the budget is the total plus the overrun allowance.

- **History.** When state files of other runs (`.artisan-agent/runs/*/state.json`, or `--history DIR`) hold merged tickets on the same model with a logged `cost_usd`: their mean cost, times `estimate_multipliers.<model>`, else `estimate_multipliers.all`, else 1.
- **Price.** Otherwise: the model's price in `references/model-prices.json` times the ticket's expected size (`expected.input_tokens`, `expected.output_tokens`). There are no per-tier defaults: a model missing from the price table, with no history, is refused. Keep the table current; it says the date its prices were taken.
- **Minimum.** Whichever of the two gives an estimate below `minimum_estimates.<model>` (else `.all`) is raised to it, before caps, total and budget are derived. The ticket's `estimate_basis` becomes `{mode: "minimum", model, minimum_usd, estimated_usd, was}` and the approval table's From column reads "minimum for <model>". The defaults cover every model in `references/model-prices.json`; their source is the comment in `templates/config.yml`. Override for one run with `plan.sh build --set minimum_estimates.<model>=N`.

Caps follow `run-ticket.sh`: `max_budget_usd` twice the estimate, `max_turns` 40 per estimated dollar (at least 20), `deadline_seconds` twice `expected.minutes`.

## Scope

The run's scope is exactly the approved `scope`. `state.sh in-scope <run-dir> <ticket>` exits 0 or 4; `state.sh dispatch` and `run-ticket.sh` (whenever its run folder holds a state file) refuse a ticket outside it with exit status 4 before anything starts.

## Run lock and doc changes

| Script | Does | Returns |
| :- | :- | :- |
| `run-lock.sh check [dir] [--local] [--override WHO]` | one run per repo: looks for a `runs/*/state.lock` naming a live pid in the repo's main checkout (stale locks ignored: a dead pid, or a run that has ended, #454), then for a run open on another machine (below) | 0 free; 3 held, printing `<run-id> <pid>`; 4 maybe open elsewhere (below); 1 not a repo |
| `doc-change.sh start <name>` / `finish <name>` | a chat's doc change: a short-lived `doc/<name>` branch worktree beside the repo, then a fast-forward of the main checkout (rebasing first if it moved) | the worktree path / 0; 1 when refused (dirty main, empty branch, conflict) |
| `tidy.sh <run-dir>` | once the run has ended, PRs open or not: removes its worker, verifier and hands-on worktrees and its merged worker branches. Once every PR it cut is merged into the default branch: fast-forwards a clean main checkout that is only behind (never a merge; otherwise one `left alone:` line), removes the integration, PR and retro worktrees and merged branches and, as approved at the end gate (`end_gate.remote_cleanup`), deletes the run's merged branches on origin and its `runs/<id>` snapshot. Uncommitted work and unmerged branches are kept and named with why | 0 |
| `tidy.sh --pending [dir]` | the same for every ended run in the repo that recorded `remote_cleanup` and still has a branch of its own; run by the next wake and the next run's start check | 0 |
| `leftovers.sh report [dir]`, `leftovers.sh clean [dir] [--remote] [--also NAME]...` | before a run starts: one table of the worktrees, branches, remote branches and `runs/<id>` snapshots earlier runs left, each `remove`, `suggestion` (safe but not the pipeline's) or `keep` with why; unmerged or uncommitted work and anything of a run not ended are kept. `clean` deletes only what the last report offered, at the commit it showed; on origin only with `--remote` (the Artisan's yes), a suggestion only when named with `--also` | 0, 1, 2 |

`run-lock.sh check`, continued (#430):

- Open elsewhere: with no lock held here, an unmerged `run/<id>` branch or a not-ended `runs/<id>` snapshot on origin, or an open `in-run` ticket, prints `branch run/<id>`, `snapshot runs/<id>` or `ticket #<n> <title>` lines and exits 4. Runs whose folder is live here don't count.
- An unreachable remote or tracker is skipped, with `remote not checked: …` or `tracker not checked: …` on stderr.
- `--local`: only the lock here, no network (the run-start hook and the sweep).
- `--override WHO`: what was found elsewhere passes (exit 0) and is appended to `.artisan-agent/runs/run-lock-overrides.jsonl` as `{at, by, machine, found}`.

The rules, the plugin hook and the fallbacks: `references/main-checkout.md`, `guard/README.md`. Tests: `tests/main-checkout.test.sh`.

# Plans: `/artisan-agent:to-plan` and plan issues

`to-plan.sh` is the arithmetic and the tracker calls behind `skills/to-plan/SKILL.md`; `resolve-scope.sh` is how `implement-plan` reads plan issues back. Tested in `tests/to-plan.test.sh`, with the fake `gh` (which also answers `issue create`, sub-issue and blocked-by writes).

| Command | Does | Exit status |
| :- | :- | :- |
| `to-plan.sh graph --repo <o/n> <ticket>...` | reads the tickets: title, acceptance criteria (by `lib/criteria.py ticket`'s rule, as the verifier reads them: the body's, else the newest triage comment's) and where they came from (`acceptance_source`), blockers within the set, open blockers outside it as `external_blockers` | 0, 1 |
| `to-plan.sh propose --graph F --budget USD` | proposes plans (JSON) | 0, 1 |
| `to-plan.sh split\|merge\|reorder\|move <plans> --graph F ...` | edits the plans file in place, renumbering; refused, file untouched, when a blocker would follow its dependent | 0, 1 |
| `to-plan.sh check <plans> --graph F [--override-human-check\|--override-merge-gate <t> "<criterion>" --why TEXT]...` | every ticket in exactly one plan, no blocker in a later plan, a Human check in its agent ticket's plan; then refuses approval (flags printed under "Needs your attention") while an agent criterion reads as needing a person, or as needing CI, a PR or the full suite in a form the verifier wouldn't leave to the merge gate. Overrides are recorded in the plans file | 0, 1 |
| `to-plan.sh split-human-check --repo <o/n> [--graph F [--plans P]] [--add] <t> "<criterion>"` | with `--add`, puts an item that is no criterion of the ticket (a built screenshot's difference from its design, #333) into its Human check as written and takes nothing off the ticket; without it, moves the criterion off the agent ticket (where its criteria live: the body, or the triage comment, edited in place; `lib/criteria-lib.sh`) into its Human check ticket (created, or the open one added to), with title, marker, `ready-for-human` and the blocking edge; the graph and plans follow. A repeat changes nothing (`references/human-checks.md`) | 0, 1 |
| `to-plan.sh render <plans> --graph F` | the approval view: a table of plans, then each plan's tickets with blockers, estimates and acceptance criteria, then warnings | 0, 1 |
| `to-plan.sh publish <plans> --graph F --repo <o/n> --approved [--replace-parent] [--override-human-check ...] [--override-merge-gate ...]` | creates the `plan` issues, sub-issues and blocking, after `check`; overrides are listed in the plan issue's body | 0, 1 |
| `resolve-scope.sh --repo <o/n> <issue>...` | plan issues and tickets in, the run's tickets out, each with its open `blocked_by` (a failed blocker read exits 1 naming the ticket), plus `plans` (`[{number, title}]`) and `spec` (the first named issue's parent, past its plan; `null` when there is none or it can't be read), which name the run's orchestrators (#189) | 0, 1, 2, 3 |

**The graph** is a JSON file the chat completes after `graph`: per ticket `slice` (what reviewable thing it helps make; none means its own slice) and an estimate, either `estimate_usd` or `model` with `expected.input_tokens` and `expected.output_tokens` priced from `references/model-prices.json` (the plan step's method). No estimate is refused; there are no defaults. The budget has no default either.

**How a proposal is cut.** Tickets are grouped by slice; slices that block each other both ways become one unit; units are put in order, blockers first (ties by lowest ticket number); then packed in that order, starting a new plan when the next unit would take the plan over the budget. So a plan boundary is only ever between slices, every blocker is in the same or an earlier plan, and a single slice bigger than the budget gets a plan of its own, flagged in the view. A cycle in the tickets is refused with the cycle named. Edits may split a slice (the Artisan's call); the view then warns that neither plan ends at a slice reviewable end to end.

**Human checks.** A graph ticket with `human_check_for: "<agent ticket>"` is a Human check: it needs no estimate, goes into its agent ticket's slice and plan (an edit that separates them is refused) and shows as "not estimated". The plans file may carry `human_check_overrides: [{ticket, criterion, why}]`, and `merge_gate_overrides` in the same shape.

**Plans file** (`plans.json`): `{"schema_version": 1, "budget_usd": 6, "plans": [{"slice": "...", "tickets": ["1", "2"], "issue": 71}]}`. A plan's number is its position. `issue` appears once published; published plans refuse edits, and a repeat `publish` skips plans that already have an issue, so a failed publish resumes without duplicates.

**Plan issues.** Labelled `plan`, titled `Plan <n>: <slice>`, the body listing its tickets as a task list. Each ticket is added as a sub-issue (`POST issues/<plan>/sub_issues`); a plan depending on earlier plans (through its tickets' blockers, with implied dependencies removed) is blocked natively by them (`dependencies/blocked_by`). GitHub allows one parent per issue: a ticket already under its spec is kept there, with a notice, unless `--replace-parent` is given, and stays in its plan's body either way. `resolve-scope.sh` reads sub-issues first and the body's task list second.

# Waves: the two-tier run

`wave.sh` is the run's own steps, split by tier as `skills/implement-plan/SKILL.md` describes. Tested in `tests/wave.test.sh`, end to end, with the fake `claude` running a scripted orchestrator and worker (`FAKE_CLAUDE_MODE=script`) and a fake `gh` over a folder tracker.

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `wave.sh start <run-dir> [--base REF]` | Run chat | creates the integration branch (from `REF`; with no `REF` and an origin, from `origin/<default branch>` after fetching it, and a failed fetch is exit 1, #377) and the run's integration worktree, `<repo>-wt/run-<run-id>`, and runs `worktree_setup` in the new worktree (#252); a failed setup is exit 6 and an `integration-setup-failed` event, with no worktree left (nor the branch, if this start made it), so run `start` again once it is fixed | 0, 1, 6 |
| `wave.sh launch <run-dir> [--resume] [--handoff]` | Run chat (`--handoff`: the orchestrator, through `drain.sh handoff`) | refuses while the run is halted (12) unless `--resume` records the Artisan's decision to carry on; launches the next wave's orchestrator detached (`run-ticket.sh --role orchestrator --lock-from <chat pid>`), in the integration worktree, briefed by `skills/implement-plan/references/orchestrator.md` and named by repo, wave and plan (#189, `lib/wave-lib.sh`); the next wave once the last orchestrator completed, the same wave again if it failed. First judges the last orchestrator's exit as `status` does and carries out the Artisan's answer to an `orchestrator-exit` decision (`resume`; `retry`: its returned tickets back to `queued`, no attempt used; `halt`: the run halts) | 3 while an orchestrator runs; 6 a `--handoff` from anyone but the running orchestrator that recorded it; 23 an `orchestrator-exit` decision waits (`--resume` answers it `resume`) |
| `wave.sh launch` (its preflight, #423) | Run chat | before dispatching anyone (not on `--handoff`), prints the gh version (#437), starts the recorded suite on the suite host against the integration tip (`worker-suite.sh preflight`) and gives it 10 seconds; failing in them refuses the launch with the reason and the log's last lines, and a `preflight-failed` event. A host that doesn't answer, or no recorded checks, is no refusal | 24 the suite host failed its preflight, nothing launched |
| `wave.sh status <run-dir>` | Run chat | the orchestrator's state from its exit record; once it has ended, takes the lock back, reconciles and says what's next (`launch`, `wait`, `halted`, `decide`, `parked`, `blocked`, `done`), with a ticket table. An urgent ticket still to dispatch is work as the frontier is: `next` is `launch`, with an `urgent:` line for each, pending or waiting for the extra slot (#205). It judges the ended orchestrator's exit once (#171): anything but a clean end to its wave (every ticket it dispatched merged, blocked with a decision, parked or requeued) queues an `orchestrator-exit` decision and says `decide` with an `orchestrator-exit:` line naming the cause and tickets. The orchestrator's runner has usually judged it already (`judge-exit`, #184): whichever judges first, one exit gives one decision and one event | 0 |
| `wave.sh judge-exit <run-dir> <id> <attempt> --exit-record PATH` | the orchestrator's runner (`run-ticket.sh`'s exit hook) | sweeps, then judges that orchestrator's exit as `status` does, from its exit record at PATH (the runner's temp file, moved into place after), writing as the runner's pid, which holds the lock (#184); prints the `orchestrator-exit:` line if a decision waits. The not-judged-yet test is repeated inside the locked write, so one exit gives one decision and one event whichever path judges first; nothing for an orchestrator already judged or handed off | 0 |
| `wave.sh wait <run-dir> [--timeout SECONDS]` | Run chat, as a background task | returns once the last orchestrator has ended, printing its state, so its exit wakes the chat. It also returns with the orchestrator still running at a red merge gate (#447), and once a finding or question has been logged: after `ARTISAN_FINDINGS_SETTLE` seconds it prints one `finding from #<t>: <title> (why: <why>)` or `question from #<t>: <title> (why: <why>)` line each, each once across waiters (`findings.seen`, #603) | 0, 3 still running after the timeout (default 6600) |
| `wave.sh dispatch <run-dir> <ticket>` | orchestrator | refuses a Human check (1; `references/human-checks.md`), and unless in scope (4), queued, every blocker merged into the integration branch or closed (5), a slot free under Max Agents (9), its expected files overlap no ticket in flight or returned (10, #708) and `budget.sh guard` passes (12, 17, 18); then a worktree from the integration tip and a worker running `/artisan-agent:implement`. A retry waits for the failed session to end (8) and carries its failure evidence. The previous attempt's worktree is removed first, and the ticket blocked (6) if it has uncommitted work. This attempt's worktree left by a dispatch that stopped before recording it (#210) is made again on the same branch when clean, and blocks the ticket (6) when it has uncommitted work; one this attempt's worker was launched in (8), or a path that isn't the ticket's worktree on its branch (1), is never touched | 0, 1, 4, 5, 6, 8, 9, 10, 12, 17, 18 |
| `wave.sh merge <run-dir> <ticket>...` | orchestrator | several tickets ready together are a merge batch (#167, `merge_batch` on): merged in order and gated once, a red gate split until the red ticket is found (only it gets the red handling, 7; the rest merge), | 6 refused or conflict after its try, 7 suite red (both undo; a red local suite blocks, a red CI gate is a failed attempt of kind `ci`: requeued with the failing tests, blocked after the last, #176), 8 worker still running, 11 conflict left for its one try, 13 not verified, 19 parked on CI (undone, not blocked), 20 the gate is still running (or another ticket's is in progress) |
| `wave.sh resolved <run-dir> <ticket> [--gave-up WHY]` | orchestrator | after `/artisan-agent:resolve-conflicts`: aborts and blocks if anything is still conflicted, marked or unstaged (or it gave up), else commits the merge and runs the gate as `merge` does (`--wait` too) | 0, 6, 7, 19, 20 (then `merge` finishes it) |
| `wave.sh unpark-base <run-dir> [--by NAME]` | Run chat, on the Artisan's word, once the base is fixed | clears a park on a red base (#195): the `base-red` decision is decided and the parked tickets, still verified, are merged afresh by the next `merge` | 6 not parked on a red base |
| `state.sh decide <run-dir> <id> retry --note TEXT` | Run chat, on the Artisan's word, for a waiting `base-red` decision | sends the parked tickets (still `returned`) back to `queued` with the note as steering, uses no attempt, clears the park (#457); `--note` is required (2) | 2 no note, 6 decision not waiting |
| `wave.sh park-idle <run-dir>` | the orchestrator | asks whether it may finish while parked on CI (#823): idle when parked, no worker in flight and no merge gate running; prints the returned tickets still to verify, which it verifies before it reports and exits (a clean exit, `exit.parked: "ci"`, no restart) | 0 idle, 1 not idle |
| `wave.sh unpark-ci <run-dir> [--by NAME]` | Run chat, on the Artisan's word | clears a park on CI: the parked ticket's next `merge` retries the gate on the same merge commit, and dispatch carries on | 0, 6 not parked on CI |
| `merge-gate.sh mode\|show` | `wave.sh`, `verify.sh`, `plan.sh` | this project's merge gate here, `local` or `ci`: `merge_gate` in the project config (#343), else in `host.json`, else `auto` (ci with a recorded `ci_gate.workflow`, else local, on any OS); `show` says where it came from (the project config's path, or host.json's), and the batch setting | 0, 1 |
| `merge-gate.sh batch` | `wave.sh` | `on` or `off`: whether tickets ready together are gated as one merge batch, from `merge_batch` in `host.json` (default `on`) | 0, 1 |
| `machine-setup.sh capabilities [name...\|none]` | the Artisan, setup | (`init`, `voice-import` and every `host.json` write use `ARTISAN_HOME` as the individual home when set, #803) prints `{os, declared, capabilities}`, or records the declared `capabilities` in `host.json` (other keys kept; `ci` and OS names refused, #542) | JSON or one line; 2 a refused name |
| `machine-setup.sh suite-host [NAME\|none] [--own-names NAME...\|none]` | the Artisan, setup | records `suite_host` in `host.json` (other keys kept), the machine a worker's full suite runs on, and `own_names`, the names other machines use for this one (#570); with no argument prints `{suite_host, own_names}` (#543) | 0, 2 |
| `machine-setup.sh merge-batch [on\|off]` | the Artisan, setup | records `merge_batch` in `host.json` (other keys kept; a repeat changes nothing; anything else exits 2 with usage); with no argument prints `{batch, source}`: host.json, `ARTISAN_MERGE_BATCH` or `default` (#180) | 0, 1, 2 |
| `merge-gate.sh start --result --pid-file --log -- local\|ci ARGS` | `wave.sh merge`, `resolved` | runs the gate detached (`lib/detach-lib.sh`, as `run-ticket.sh` does), prints its runner's pid; the runner writes `{exit_code, record, finished_at}` to the result file under `results/` when the gate ends, nothing if it is stopped | 0, 1 |
| `merge-gate.sh local --dir --command --log` | the gate's runner | the plan's suite in the integration worktree, at background priority (`lib/priority-lib.sh`, #248) | 0 green, 7 red, 1 a bad `local_suite_priority` |
| `lib/priority-lib.sh` `priority_run` | `checks.sh run`, `merge-gate.sh local`, `end-gate.sh urgent-finish` | the one wrapper every local suite and recorded check starts through (#248): `nice -n 10` on macOS (never `taskpolicy -b`, #312), `ionice -c 3 nice -n 10` on Linux (`nice -n 10` without ionice), directly with `local_suite_priority: normal` in `host.json`; a missing tool runs the command at normal priority with a one-line note on stderr; `merge-gate.sh show` names the setting (`priority`, `priority_source`) and `start` refuses a local gate with a bad one | 1 a value not `background` or `normal` |
| `merge-gate.sh ci --repo --workflow --branch --sha --dir [--timeout-minutes M \| --deadline EPOCH] [--resume] [--skip-path GLOB]... [--base SHA] [--reuse-run ID --reuse-sha W] [--runner-waits "M..."]` | the gate's runner | pushes the merge commit to a `ci/*` branch, dispatches the gate workflow, waits for the `workflow_dispatch` run whose head SHA is that commit, deletes the branch; | 0 green, 7 red (`failure`, `timed_out`), 19 no verdict (none in time, unreachable, or any other conclusion) |
| `merge-gate.sh failed-tests --repo --run-id [--max N]` | the gate's runner (on red), or anyone | the tests a red run failed, from the failed jobs' logs, read through the REST API so any gh version works (#437): `{tests: [{job, name, where, message}], total, truncated}` (Playwright, `tests/run.sh`, pytest, Go and TAP output; a log that names none falls back to the failed jobs' check-run annotations, where a project whose reporter step ignores Playwright's exit code prints `[project] › file:line:col › title` (#457); with none it can name, `excerpt`, the log's last error lines; with no log, an empty list and `why`). `merge-gate.sh ci` puts it in a red record as `failing_tests` | 0 whether or not it names a test, 2 bad arguments |
| `merge-gate.sh infra-failure --repo --run-id` | anyone | whether a red run failed only in infrastructure steps (#420): `{infrastructure, failed_steps: [{job, step, error}]}`, the step from `gh run view --json jobs` and the error from the job's check-run annotations. `merge-gate.sh ci` runs it on a red run that names no failing test; when true it gives `kind: "infrastructure"`, `failed_steps` and `why`, skips the base check and exits 19 | 0, 2 bad arguments, 1 the run could not be read |
| `merge-gate.sh find --repo --workflow --branch --sha` | `wave.sh merge` | the dispatched run for that commit on that branch, any status | 0, 1 none |
| `merge-gate.sh sweep --prefix ci/<run>- [--dir D]` | `wave.sh merge`, `end-gate.sh open` | deletes a run's leftover `ci/*` branches on `origin` | 0 |
| `merge-gate.sh minutes --repo --workflow` / `workflow-check FILE` | `plan.sh build` / project setup | expected CI minutes per merge from recent runs (mean, and slowest for the orchestrator deadline, #312); whether a workflow has a `workflow_dispatch` trigger | 0, 1 |
| `wave-width.sh pick <run-dir>` / `check <run-dir> <ticket>` | orchestrator | the tickets to dispatch now: the smallest of Max Agents less those in flight, the frontier, and tickets with non-overlapping `expected_files`, after one pending urgent ticket while the extra slot above Max Agents is free (#205); `check` is dispatch's overlap refusal | 0, 10 |
| `wave.sh block <run-dir> <ticket> <reason>` | orchestrator | blocks a returned ticket it won't merge (the diff misses its expected output): an exception decision for the Artisan and a `blocked` event | 0, 4 |
| `wave.sh close <run-dir> <ticket>` | orchestrator | merged tickets only: posts the evidence contract (`evidence.sh comment`), ticks the criteria the verifier found met where they live, the body or the triage comment (`lib/criteria.py tick`, `lib/criteria-lib.sh`), closes the ticket | 0, 1 |
| `wave.sh report <run-dir>` | orchestrator | halts the run if every ticket dispatched in the wave ended blocked and none passed verification, then the wave report, JSON, for its result file (`restarts` counts the wave's automatic orchestrator restarts, #707) | 0 |
| `human.sh suggest --draft F` / `annotate --draft F` | Run chat (`annotate`: `plan.sh build`) | the one hands-on candidate table, off the critical path; the plan's `hands_on` with its focus and delay (1: more than one, outside the scope, no focus) | 0, 1 |
| `human.sh sync\|setup\|start\|take <run-dir>` | orchestrator, chat | worktrees from the integration tip for `ready-for-human` tickets (never a Human check), which are never dispatched; takes the ones the Artisan finished as `returned` | 0, 1, 4, 5 |
| `human.sh done <run-dir> <ticket>` | chat | the Artisan says it's done: refused (6) with uncommitted work or no commit; filed, and taken unless the lock is held (3) | 0, 3, 6 |
| `human.sh verdict\|status <run-dir>` | chat | the verifier's feedback as a table; every hands-on ticket and where it stands | 0, 1 |
| `human.sh parked <run-dir> [--record]` | `wave.sh status` | 0 and a line when only a hands-on ticket and its dependents are left (`next: parked`); 1 otherwise | 0, 1 |

The rest of the `merge-gate.sh ci` row, one clause per line:

- prints the gate's record (JSON). `--base` (`wave.sh` passes the integration tip before the merge, #195): a red run's failed jobs are rerun while the workflow runs on the base
- and the record's `base_check.verdict` says `flaky` (the rerun passed: exit 0), `base-red` (the base fails the same named tests), `new` (`failing_tests` only those new against a red base) or `unchecked` (no verdict, or the failing tests couldn't be named on one side: never `base-red`). `--resume` waits on the run already dispatched there
- with no push or dispatch. `--skip-path` (`wave.sh` passes `merge_gate_skip_paths`, #168): when the newest green run of the workflow on an ancestor of the commit is followed only by changes to those paths
- nothing is pushed or dispatched and the record is green with `skipped: true` and `relied_on {run_id, url, sha}`; `wave.sh` then logs a `merge-gate-skipped` event.
- No green ancestor, or any other path changed, dispatches as usual. `--reuse-run ID --reuse-sha W` (`wave.sh` passes the verified worker's branch run, #194)
- checked first: when run ID concluded `success` for exactly W and W's tree is the merge commit's tree, nothing is pushed or dispatched and the record is green with `reused: ID` and `relied_on`; `wave.sh` logs `merge-gate-reused`; a reused run is green, so it never enters the base check
- the run is read from GitHub (#212): it must be a `workflow_dispatch` run of the gate workflow
- and its name must show at least one `key=value` input, each at the default the workflow file declares at W
- otherwise the gate logs `not reusing run ID: <why>` on stderr and runs CI
- The run `wave.sh` offers is the worker's CI-only checks' run, else its full suite's (#548); it never offers a results ledger entry, and a local gate always runs the suite, less any check the machine lacks a capability for (#575).
- A run short of runners (#258): its only jobs that did not pass are `cancelled` with GitHub's "not acquired by Runner" annotation (`gh api repos/O/N/check-runs/<job id>/annotations`) and every job that ran passed. That is no verdict yet: no base check, no attempt
- the gate waits each of `--runner-waits` minutes (default `15 30`), reruns only those jobs on the same run (`gh run rerun --failed`), waits up to a fresh M minutes for that attempt and judges it again; the record gains `runner_reruns: [{attempt, waited_minutes, jobs, conclusion}]`
- with the waits used up and runners still missing it exits 19, its `why` starting `no runner:` and naming the jobs; a cancel without the annotation, or beside a failed job, is judged as before

The rest of the `wave.sh close <run-dir> <ticket>` row, one clause per line:

- before ticking, it writes the Artisan's changes at an unmeetable-criterion gate onto the criteria again, so a ticket answered before the gate wrote them (#220) closes the same way: a rewritten one takes its new wording and ticks when met; a dropped or moved one loses its box and is struck through with the gate's number (`lib/criteria.py mark`, the number from the change's `criterion-changed` event); one already written is left as it is

The rest of the `wave.sh merge <run-dir> <ticket>...` row, one clause per line:

- a ticket that conflicts left out for its own merge; prints `#<t> merged <commit>`, `#<t> red` or `#<t> left out: ...` per ticket; 20 while a gate runs (naming any of its tickets carries the merge batch on), 19 parked on CI.
- One ticket: refuses unless the record's commit is the branch tip and a fresh verifier passed this attempt at that commit (13, nothing changed; `verify.sh`); an attempt that didn't complete is a failed attempt (retried, or blocked after the last)
- Like `verify.sh start`, reads the exited worker's final result file (#745): the sweep takes a result only once the worker has ended (#760), so this re-read is a safeguard: a commit the worker rewrote replaces the recorded one, and a final result that no longer says complete is a failed attempt
- merges `--no-ff` in the integration worktree, runs the merge gate (`plan.suite_command` here, or on a machine whose merge gate runs on CI, the project's gate workflow on the merge commit: `references/checks.md`, "The merge gate on CI"), records the merge with the gate's record, removes the worker's worktree.
- The gate runs detached (`merge-gate.sh start`) and the call waits for it at most `--wait` seconds (default 60), then exits 20; the next call finishes it, waits again, resumes a CI gate whose runner died on its same run, or undoes a dead gate and gates again

Hands-on tickets: `skills/implement-plan/references/hands-on.md`. Tested in `tests/human.test.sh`.

Wave width, serial merges, the one conflict try, two attempts and the halt are described in `skills/implement-plan/references/parallel-waves.md` and tested end to end in `tests/parallel-waves.test.sh`, with a scripted orchestrator that follows that page and a stand-in for the resolve skill.

The orchestrator's files sit beside its workers' in the run folder, named `orchestrator-w<wave>.<attempt>`: `results/…exit.json`, `results/…result.json` (the wave report) and `workers/…/`. So `classify-worker.sh <run-dir> orchestrator-w<wave> <attempt>` judges it, and `wait-any.sh` wakes on its exit record.

**The lock passes with the work.** The chat holds the state lock between waves with its own session's pid. `wave.sh launch` records the orchestrator, then `run-ticket.sh --lock-from` makes the orchestrator's runner take the lock over before its session starts and export its pid to the session as `ARTISAN_WRITER_PID`. When the orchestrator exits, the lock is stale, and `wave.sh status` takes it back for the chat. A worker never gets a writer pid.

**Environment for trials.** `ARTISAN_CLAUDE_ARGS` (split on whitespace) is added to every orchestrator and worker session, for example `--plugin-dir …`, the flags from `tests/helpers/live-hooks.sh` and `--no-session-persistence`. `ARTISAN_MAX_BUDGET_USD` caps any one session's `--max-budget-usd`. `ARTISAN_HOOK_PROOF` (a file path) makes `compact-hook.sh` append one line per hook run, so a live harness can prove a plugin hook fired (#105). `ARTISAN_WAIT_INTERVAL` (seconds, default 5) is how often `wave.sh wait` looks at the orchestrator. `ARTISAN_FINDINGS_SETTLE` (seconds, default 30) is how long it waits after a finding for the ones that come with it (#603).

**Poll intervals.** How often the scripts look while they wait, each documented in its script's header: `ARTISAN_RUNNER_POLL_SECONDS` (`run-ticket.sh`'s runner watching its session, default 1), `ARTISAN_WAIT_ANY_POLL_SECONDS` (`wait-any.sh`'s default `--interval`, 1), `ARTISAN_MERGE_POLL_SECONDS` (`wave.sh merge` and `resolved` waiting on the merge gate, 0.5), `ARTISAN_VERIFIER_UP_SECONDS` (how long `verify.sh start` waits for a verifier's pid, whole seconds, 10) and `ARTISAN_CI_POLL_SECONDS` (`merge-gate.sh` reading CI, 20). For the first four, a value that is not a number is a usage error (2). `tests/lib.sh` sets the first three to 0.1 for every test; production never needs to set them (#169). `TESTS_TIMES=1 tests/run.sh` prints each test's seconds after the summary, slowest first.

## Exit status

Every exit code `wave.sh` and `verify.sh` use (and `checks.sh`'s 7 and 16, `budget.sh`'s 17 and 18, `merge-gate.sh`'s 7 and 19, `end-gate.sh`'s 22), in one table: a number means the same thing in both, so an orchestrator can act on it without knowing which script it came from. Codes 0 to 12 are as they were before the verifier; 13 and 14 are the verifier's (#57).

| Code | Means | From | Do |
| :- | :- | :- | :- |
| 0 | done | all | carry on |
| 1 | error (a missing file, a bad state, a tracker that can't be read) | all | read the one-line message |
| 2 | bad usage | all | fix the call |
| 3 | the state lock is held, or an orchestrator is still running | `launch`, `status`, `wait` (still running after its timeout), any write | wait (`wave.sh wait`: start it again) |
| 4 | the ticket is outside the approved scope | `dispatch`, `block`, `verify.sh start` | nothing: it isn't this run's |
| 5 | a blocker is not merged into the integration branch, or merged under a risk gate not yet cleared (`drain.sh gate`), or in a slice whose review gate is not yet approved (`gate.sh`) | `dispatch` | leave it for a later wave |
| 6 | refused: blocked, or a failed attempt (`queued` again if it has attempts left); for `launch --handoff`, not the orchestrator that recorded a hand-off | `dispatch`, `merge`, `resolved`, `verify.sh start`, `verify.sh judge`, `launch --handoff` | if `queued`, dispatch the retry; if blocked, leave it for the Artisan; `launch --handoff` only through `drain.sh handoff` |
| 7 | the suite went red after the merge (undone, blocked), or on a machine whose merge gate runs on CI, the gate workflow's run concluded `failure` or `timed_out` (undone, a failed attempt: requeued with the failing tests, or blocked after the last, #176); for `checks.sh run`, a check failed | `merge`, `resolved`, `checks.sh run`, `merge-gate.sh ci`, `worker-ci.sh run` (its branch run red), `worker-ci.sh check` (not green for the commit) | carry on with the rest |
| 8 | a worker or verifier is still running or ending (from `verify.sh start`, also: another call's verifier could not launch or has not come up yet) | `dispatch`, `merge`, `verify.sh start`, `verify.sh judge` | wait, then call again |
| 9 | no free slot under Max Agents | `dispatch` | wait for a ticket to finish |
| 10 | its expected files overlap a ticket in flight or returned and not yet merged | `dispatch`, `wave-width.sh check` | leave it until that ticket merges, blocks or fails |
| 11 | a merge conflict, left in progress for its one try | `merge` | `/artisan-agent:resolve-conflicts`, then `wave.sh resolved` |
| 12 | the run is halted | `launch` | the Artisan decides; `launch --resume` |
| 13 | not verified: no passing verdict for this attempt at this commit | `merge` | `verify.sh start`, then `judge` |
| 14 | the verifier itself failed (no attempt used) | `verify.sh judge` | `verify.sh start` once more |
| 15 | the claude.ai login would expire mid-run, or the host has no login stamp | `launch` (a wave launch, on a host) | log in again, `login-check.sh stamp` |
| 16 | no checks recorded (`list`, `suite`), or nothing to run (`run`); for `worker-ci.sh run`, nothing to run on CI (this machine meets every check's `needs:`) | `checks.sh`, `worker-ci.sh` | fall back to discovery and say so (`references/checks.md`) |
| 17 | the overrun gate holds new dispatch: the projection crossed the budget | `dispatch`, `budget.sh guard` | dispatch nothing new; finish what is in flight; the Artisan answers the gate |
| 18 | parked on plan usage: a window near its limit, or the reading unknown | `dispatch`, `budget.sh guard`, `budget.sh usage` | dispatch nothing new; finish what is in flight; the Artisan resumes, raises the ceiling or stops |
| 19 | parked on CI: the merge gate on CI got no verdict, or went red with no test failed and only infrastructure steps failed (#420: artifact upload, runner lost, setup; the park question names the step and error and recommends fixing CI; charges no ticket), or (#195, "the base is red") its red tests fail on the base too, which parks merging only (`base_park`; cleared with `wave.sh unpark-base`) and charges no ticket. No verdict (CI unreachable, none in `ci_gate.timeout_minutes`, or a run concluded neither green nor red, such as `cancelled`); the merge was undone, the ticket is not blocked | `merge`, `resolved`, `dispatch`, `merge-gate.sh ci`, `worker-ci.sh run` (the worker runs it again, or reports it) | merge and dispatch nothing new; finish what is in flight, then exit (`wave.sh park-idle`, #823); the Artisan clears the park (`wave.sh unpark-ci`), and that ticket's next merge retries the gate |
| 20 | the merge gate is still running (or another ticket's gate is in progress, named); nothing undone | `merge`, `resolved` | `wait-any.sh`, then `wave.sh merge` again: it finishes, waits on or resumes the same gate |
| 21 | main changed a product guardrail but the run's base is not in it; a `guardrail-base` decision is waiting, nothing launched (`guardrails.sh wave-start` exit 9) | `launch` | the Artisan answers `state.sh decide <run-dir> <id> merge\|keep-base\|halt`; `halt` makes the next `launch` exit 12 (`guardrails.sh` exit 10) |
| 22 | a Human check is still open and not deferred: no PR is cut | `end-gate.sh approve` | answer it (`gate.sh check`) or defer it past the run (`end-gate.sh defer-check`) |
| 23 | the last orchestrator exited without finishing its wave (#171): an `orchestrator-exit` decision is waiting, nothing launched | `launch` | the Artisan answers `state.sh decide <run-dir> <id> resume\|retry\|halt`, or `launch --resume` |
| 24 | the suite host failed its preflight (#423, `worker-suite.sh preflight`): the recorded suite failed there within seconds, so its build is broken and every worker would fail the same way; nothing launched, a `preflight-failed` event logged | `launch` | the Artisan fixes the host (a tool on PATH for non-interactive ssh, a missing dependency), then launches again |

`dispatch` (through `budget.sh guard`) also refuses with 12 while the run is halted.

# Verification and evidence

A fresh verifier per returned ticket, and the evidence contract it produces: in the state file, on the ticket, and in the chat's wave digest. The flow, the verdict and the contract: `references/evidence-contract.md`; the verifier's brief: `skills/implement-plan/references/verifier.md`. Tested in `tests/verify.test.sh` (and end to end in `tests/wave.test.sh` and `tests/parallel-waves.test.sh`), with the fake `claude` scripting the verifier (`FAKE_CLAUDE_SCRIPT_VERIFIER`).

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `verify.sh start <run-dir> <ticket>` | orchestrator | for a returned ticket whose attempt completed and whose record names its branch tip (the same check as `wave.sh merge`, in `lib/wave-lib.sh`): reads its criteria (`lib/criteria.py extract` over the tracker body, or `ticket_path`), checks out the worker's commit in a detached worktree, `<repo>-wt/<run-id>-verify-<t>.<v>`, and launches the verifier there (`run-ticket.sh --role verifier`, id `verify-<t>`, named `Verify #<t> · <repo> · Wave <n>` and recorded so on its verification, #189). Idempotent per attempt: while the attempt has a verifier running, ended but not judged, or passed, or another call is starting one (claimed with `mkdir verify/claims/<t>.<v>`, cleared if that start ends before recording the verifier), it launches nothing and prints that verifier's pid; only after judge's 14 does it start the next. No criteria (#480): blocked with a `no-criteria` decision, exit 6 | 0, 1, 4, 6, 8 |
| `verify.sh judge <run-dir> <ticket>` | orchestrator | once the verifier has ended: lines its verdict up with the criteria (`lib/criteria.py align`), builds the evidence contract and writes it (`tickets.<t>.evidence`, event `verified`), logs the worker's and verifier's cost, removes the verifier's worktree. | 0, 1, 6, 8, 14 |
| `evidence.sh comment <run-dir> <ticket>` | orchestrator (via `wave.sh close`, `verify.sh judge`) | the ticket's evidence comment, from the state file's contract, ending in the contract as JSON | 0, 1 no contract |
| `evidence.sh digest <run-dir> [--wave N \| --all]` | Run chat | the wave digest: one table row per ticket dispatched in the wave (default the last), then cost against the budget | 0 |

The rest of the `verify.sh judge <run-dir> <ticket>` row, one clause per line:

- A fail is a failed attempt (retried with the verifier's findings, or blocked after the last) and posts the contract on the ticket.
- A criterion the worker's record lists in `unmeetable` that the verifier agrees no worker can meet (#186) is not a failed attempt: the ticket is `blocked` with an `exception` decision (`reason: "unmeetable"`), its exception gate opens at the next `gate-action.sh sync`, and judge prints `fail m/n unmeetable: <criterion>` (6). One the verifier disagrees with fails as any unmet criterion, and the retry's prompt says why. Every listed one logs `criterion-unmeetable`.
- The criteria are read through the Artisan's changes at that gate (`tickets.<t>.criteria_changes`, `lib/criteria.py change`).
- A criterion the verifier marks `"human"` never fails it: on a pass they move to the agent ticket's Human check (`to-plan.sh split-human-check`), which joins the run's scope, event `human-check-split` (`references/evidence-contract.md`, "Needs a human check").
- A criterion about CI, the merge gate or the PR (marked `"gate"`, or read as one by `lib/criteria.py`) never fails it either: the `verified` event lists them as `gate`, and `wave.sh merge`'s gate is what satisfies them (`references/evidence-contract.md`, "Checked by the merge gate").
- Prints one line: `pass m/n`, `pass m/n, k to Human check #h`, either with `, g to the merge gate` added (`pass m/n, k need a human check (…)` for a ticket with a `ticket_path`, which has no tracker ticket to split), `fail m/n retry: <first unmet>`, `fail m/n blocked: <first unmet>`, `fail m/n unmeetable: <criterion>` or `error <reason>`.
- Judging again repeats the line and writes nothing

`run-ticket.sh --role verifier` launches like a worker (detached, capped, always an exit record) but needs an id starting `verify-`, skips the scope check and never gets a writer pid. A verifier is not a ticket and takes no slot under Max Agents.

## Findings

`findings.sh` relays what one worker found to the workers it concerns, and files it when they have finished. The flow: `references/findings.md`. Tested in `tests/findings.test.sh`. `run-ticket.sh` starts every worker with `--name worker-<ticket>` and `--settings '{"crossSessionInbound":"accept"}'` so a relay reaches it.

| Command | Does | Exit status |
| :- | :- | :- |
| `findings.sh pending <run-dir>` | one JSON line per (finding, ticket in its `blocks`) not yet handled; a finding with empty, missing or null `blocks` is one line with `target` `""` and action `triage` (#467): `relay` (target in flight; has `name` and `message` for `SendMessage`), `comment` (queued or blocked) or `triage` (finished or outside the run) | 0, 1 |
| `findings.sh mark <run-dir> <from> <seq> <target> <action>` | comments on the source ticket (none for a source that is not a ticket, such as `orchestrator-w1`) and the target (or files a `needs-triage` ticket; a finding with the same cause as one this run already filed, by `same_as` or the same `script` and `error`, comments on that ticket instead and its relay records `same_as`, #615), then records it in `relays` and the event log; once | 0, 1, 3 |
| (the `needs-triage` ticket) | filed through `tracker.sh new-issue --kind finding --from <from>`: with `tracker.board` set it goes on the board, its fields from the finding's own `fields` or from `<from>` | |
| `findings.sh known <run-dir>` | one JSON line per ticket this run filed for triage, in filing order: `{issue, url, title, from, script?, error?}`; a finding added to an earlier ticket as another occurrence is not listed again. `run-ticket.sh` lists these in a worker's brief so it can name one in `same_as` (#738) | 0, 1 |
| `findings.sh table <run-dir> [--wave N]` | a markdown table of the findings and questions logged in wave N (the wave digest) or the whole run (the end gate packet): who found it, finding or question, its title and what became of it; one line when there are none (#603) | 0, 1, 2 |
| `findings.sh add [--source S] <run-dir> <from> <title> <why> [target...]` | a late fact from a worker's result notes (or, with `--source spot-check`, the verifier's disagreeing spot check), appended to its findings file once per title, then swept | 0, 1, 3 |

The sweep also reads a blocked result's `design_question`: a `design` decision for the Artisan and a `slicing` entry in `lessons`.

## Guardrails

`guardrails.sh` reads the three guardrail levels at the point of use; the rules are `references/guardrails.md`. Tested in `tests/guardrails.test.sh` with a local team repo and a throwaway individual home (`ARTISAN_HOME`, `ARTISAN_TEAM_CACHE`, `ARTISAN_TEAM_URL_BASE`; `ARTISAN_HEALTH_DIR` for the recorded health report).

| Command | Does | Returns |
|---|---|---|
| `guardrails.sh wave-start <run-dir> <wave>` | called by `wave.sh launch`: fetches the team, product and individual sources, brings `main` into the integration branch if a product guardrail changed, records the plugin version and each source's commit in the state file | one JSON line; 6 on a conflict (decision queued, wave not recorded); 9 the run's base is not in `main`, so nothing is merged and a decision (merge, keep the base's guardrails, halt) is queued or still waiting; 10 the Artisan answered halt |
| `guardrails.sh resolve [--run-dir D] [--role R] [--ticket T,T] [--areas A,A]` | the guardrails in force by the stated precedence, read at the commits the latest wave recorded | JSON: `applied`, `own_reviews`, `overridden`, `conflicts` |
| `guardrails.sh table [--run-dir D] [--ticket T,T] [--areas A,A]` | the packet's "Guardrails applied" section | a markdown table |
| `guardrails.sh tighten --level L --who NAME --reason TEXT ...` | writes or tightens a guardrail with its origin or move: individual by commit, product and team as a branch (`--pr` opens the PR) | 5 on a loosening, 2 on a `--who` that names an agent |
| `guardrails.sh loosen --level L --who NAME --reason TEXT --id ID --strict N --evidence TEXT` | the retro's loosening path: lowers an existing guardrail's strictness and records a `loosen` move with its evidence, who and run | 2 with no evidence or an agent `--who`, 5 when `--strict` isn't lower, 7 for the scope floor (`key: scope-floor`) or a defer-only gate (`defer_only: true`), 8 when the latest `health --record` report doesn't propose it (or there is none); `--override-reason TEXT [--run-dir D]` proceeds and records the reason and who as a bypass |
| `guardrail-health.sh health\|spot-check\|spot-check-record\|audit\|hands-on\|backstop\|bugs\|bug-confirm --runs DIR...` | the retro's guardrail health (fired, bypassed or never fired, with origin; `--bugs` reads the confirmed bug list; the built-in `open-decision` guardrail with its own evidence and its plan-step line), loosen and tighten proposals at the threshold, the spot-check, miss and discard audits, the hands-on question and nudge, the backstop scan, and the candidate bugs from the tracker (`bugs`). Reads run history, changes nothing but the `spot-check` event, the bug list `bug-confirm` appends to (`retro/bugs.jsonl`) and, with `health --record`, the latest report `loosen` follows (`ARTISAN_HEALTH_DIR`). Rules and event shapes: `references/guardrail-health.md`; tested in `tests/guardrail-health.test.sh` | JSON, or a markdown table with `--table`; `bug-confirm` 6 when no run closed the ticket |
| `guardrails.sh sources` | each source's current commit | JSON |

## Slice gates

`gate.sh` opens a slice's review gate once every ticket of the slice has merged, and takes the Artisan's answers; `lib/packet.py` renders the packet. The rules, the packet and the answers: `references/review-gates.md`. Tested in `tests/gate.test.sh`, end to end with the fake `claude` and the fake `gh`.

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `gate.sh sync <run-dir>` | both (`wave.sh close`, `wave.sh status`) | folds in answers given while the lock was held, approves a gate closed by hand on the tracker, opens every gate that is due: `opened #<issue> <gate-id>` | 0, 1, 3 |
| `gate.sh due <run-dir>` / `open <run-dir> <gate-id>` | orchestrator | the gates due; open one: the packet, the `review-gate` issue natively blocking only the slice's dependents, a `review-gate` decision; prints the issue (again, on a repeat) | 0, 1, 6 not due |
| `gate.sh holds <run-dir> <ticket> [<dependent>]` | `wave.sh dispatch` | `held` when the ticket is in a slice or risk gate not yet answered (approved, bypassed, deferred or redirected) and the dependent is not in that gate (none named: one outside it), from plan approval on (#170); a gate none of whose tickets merged holds nothing; else `free`. Dispatch refuses the dependent (5) on anything but `free`, so an error holds | 0, 1, 2 |
| `gate.sh chat <run-dir> [<issue>]` / `packet` / `list` | Run chat | the compressed packet; the full one; a table of the run's gates | 0 |
| `gate.sh approve <run-dir> <issue>` | Run chat | "keep all": the remaining cards kept, the decisions posted, the issue closed | 0, 1, 6 |
| `gate.sh change <run-dir> <issue> <card> <choice> [--bug]` | Run chat | a rework ticket in the run; prints its number. `--bug` logs `bug-found` for the card's ticket | 0, 1, 2, 6 |
| `gate.sh bug <run-dir> <ticket> --gate <id>` | either chat | logs `bug-found`: a bug the Artisan found at a gate with no card to change (the end gate, an urgent end gate) | 0, 1, 2, 4 |
| `gate.sh guardrail <run-dir> <issue> <card> <level> <reach>` | Run chat | keeps the card as a guardrail to make, noted for the retro | 0, 1, 2, 6 |
| `gate.sh check <run-dir> <n\|all> pass\|fail\|later [--gate <issue\|end>] [--notes T] [--why W] [--not-bug] [--by NAME]` | either chat | a Human check on its gate (a slice gate's packet lists it; the end gate while open): `pass` closes it with the result; `fail --why` opens a rework ticket on its agent ticket and logs `bug-found` (not with `--not-bug`), printing the rework's number; `later` carries it to the next gate; `all pass --gate <issue>` passes every one on that gate (`references/human-checks.md`). Tested in `tests/human-checks.test.sh` | 0, 1, 2, 6 not an open Human check, or on no open gate |

## Gate actions, exception gates and parking

`gate-action.sh` answers a gate (approve, redirect, bypass, defer), opens an exception gate for a ticket the run gave up on or a check that won't go green (retry with notes, reslice, take it myself, drop), and parks the run when everything left waits behind open reviews; `state.sh decide` answers any waiting decision. The rules and what each action leaves behind: `references/gate-actions.md`. Tested in `tests/gate-actions.test.sh`, end to end with the fake `claude` and the fake `gh`.

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `gate-action.sh approve <run-dir> <issue>` | either chat | a review gate: `gate.sh approve`, with optional `--why`, `--confidence`, `--level`, `--reach`, `--area`; an exception gate is refused | 0, 1, 2, 6 |
| `gate-action.sh redirect <run-dir> <issue> --notes T \| --mine [--bug]` | either chat | a rework ticket in the run (`ready-for-agent`, or `ready-for-human` with `--mine`), natively blocking the dependents; the gate closes; prints the ticket. `--bug` logs `bug-found` for the gate's tickets | 0, 1, 2, 3, 6 |
| `gate-action.sh bypass\|defer <run-dir> <issue>` | either chat | bypass: closed unreviewed, who recorded; defer: the dependents go ahead, the gate stays open until the end gate. Either kind of gate | 0, 1, 2, 3, 6 |
| `gate-action.sh triage <run-dir> <issue> --card N\|--uncertainty N --case C --harm H --recommendation R [--non-blocking]` | either chat | a review gate: the card or numbered uncertainty goes to the Decision chat as an open decision raised at the gate (`questions.sh file --criterion 8 --raised-by gate --at …`, naming the gate and the item), recorded on the item's ticket's `questions` (`raised_at: "gate"`) and the gate's `triaged`; `gate-triaged`. The gate stays open and approvable; nothing is reverted. The same item again prints the same number (#232) | 0, 1, 2, 3, 6 |
| `gate-action.sh retry <run-dir> <issue> --notes T`, `reslice`, `take`, `drop` | either chat | an exception gate: the ticket queued with the notes and one more attempt, or out of the run (`needs-triage`), or `ready-for-human`, or dropped; the gate closes. `retry` and `take` take `--bug` (`bug-found` for the ticket). reslice and drop print the impact first, and their dependents leave the run with them (`sent_back`, `needs-triage`). `send-back <run-dir>` does that for tickets stranded by an older run; `stranded <run-dir>` lists them | 0, 1, 2, 3, 6 |
| `gate-action.sh split <run-dir> <issue> --human\|--ticket`, `rewrite … --as T`, `drop-criterion … --why W` | either chat | an exception gate for criteria no worker can meet (`reason: "unmeetable"`, #186), each taking `--criterion C` (text or number in the gate's list; repeatable, default all; rewrite takes one): into the ticket's Human check (which joins the scope) or a new `needs-triage` ticket outside the run, new wording, or dropped with the reason. Kept in `tickets.<t>.criteria_changes`; the ticket goes back to `returned` for a fresh verifier on the same commit (no attempt used); the gate closes. On this gate `retry` ("retry anyway") takes `--notes` as optional. Refused (6) on any other gate | 0, 1, 2, 3, 6 |
| `gate-action.sh repaired <run-dir> <issue> [--by NAME] [--why W]` | either chat | an exception gate the miscount (#151) opened, for a ticket `sweep.sh repair` has since returned: closes it as resolved by the repair, not bypassed, and frees its dependents. Refused when the ticket was not returned by the repair | 0, 1, 2, 3, 6 |
| `gate-action.sh sync <run-dir>` | `wave.sh status` | opens an exception gate per `exception` decision waiting without one; bypasses one closed by hand: `opened #<issue> <gate-id>` | 0, 1, 3 |
| `gate-action.sh parked <run-dir> [--record]` | `wave.sh status` | 0 and `parked: waiting on N reviews: …` when every ticket left waits behind an open gate (`next: parked`); 1 otherwise | 0, 1 |
| `gate-action.sh chat\|list\|deferred <run-dir>` | either chat | the open exception gates with their choices; every gate; the deferred gates, for the end gate | 0 |
| `state.sh decide <run-dir> <id> <choice> [options]` | either chat | a waiting decision decided as a decision record | 0, 1, 2, 3, 6 |

## The fake tracker

`tests/fixtures/fake-gh/gh` answers the `gh` calls the run makes (`api` issue and blocked-by reads, `issue view`, `list`, `comment`, `edit`, `close`) from a folder (`FAKE_GH_DIR`) of `issue-<n>.json` and `blocked_by-<n>.json` files, so tests and live trials never reach GitHub.

## Live proof

`tests/live-run/live.sh` runs the whole two-tier run for real (a chat, an orchestrator and a worker, each a capped `claude -p` loading the plugin with `--plugin-dir` under the normal login) in a throwaway repo with the fake tracker. See `tests/live-run/README.md` for what it proves and its last result.

# Context drain and resume

Neither tier ever stops to compact (#59); the chat is compacted by Claude Code at 40% and never asks the Artisan to (#104). `drain.sh` reads a session's context and applies the drain bands, the orchestrator hands its wave to a fresh orchestrator, and `run-digest.sh` puts the run in front of a compacted, resumed or new chat. The rules for both tiers: `skills/implement-plan/references/context-drain.md`. Tested in `tests/drain.test.sh`, the hand-off end to end with the fake `claude` (an orchestrator compacted with its worker in flight; the next one finishes the wave).

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `drain.sh percent --transcript F [--window N]` | either | the context used, from the transcript's last main-thread usage record against the model's window: `<percent> <used> <window>`, or `unknown` | 0, 2 |
| `drain.sh decide --tier T --percent P --outstanding N [--marker] [--drain P] [--review P]` | either | the bands alone: `<band> <percent>% <dispatch\|process\|handoff>[ risk-gate]` | 0, 2 |
| `drain.sh check <run-dir> [--tier orchestrator\|chat] [--transcript F]` | either | `decide` from the run's files: the thresholds in `plan.config.context`, the orchestrator's transcript and marker in its `workers/` folder, its workers in flight and verifiers not yet judged; for the chat tier, a running orchestrator (the chat itself uses `drain.sh chat`) | 0, 1 |
| `drain.sh chat <run-dir> --transcript F` | chat | the chat's context: `ok <percent>%` (30 or under), `warn <percent>%` (the chat ends its message with a one-line warning), `warn ask <percent>%` (past 55% with no compaction: also the one fallback `/compact` ask, printed once; the marker `chat-compact-asked` in the run folder is cleared by a reading back under the line), `unknown -`. Thresholds and window: `chat_context.*` in the plan config (defaults 30, 40, 1,000,000) | 0, 2 |
| `drain.sh handoff <run-dir>` | orchestrator | records the hand-off, launches the next orchestrator for the same wave (`wave.sh launch --handoff`), writes the hand-off report as the result file: `handed-off <id> <attempt> <pid>`, or `none` when nothing is left, or `none held: <reason>` (launches nothing, event `handoff-held`) when nothing is in flight or returned and no queued ticket could be dispatched (halted, parked on CI or usage, the overrun gate or a projection over budget, only Human checks, or each ticket held by a review gate, the hands-on ticket or a blocked ticket) | 0, 1, 6 not the running orchestrator |
| `drain.sh gate <run-dir> <ticket> <percent>` | orchestrator | a merge processed at the review band: records `context_risk` and opens a risk gate issue (`gate.sh open`, id `risk-context-<t>`) that blocks only its dependents, its packet saying the merge happened at N% context; a `review-gate` decision | 0, 4, 6 not merged |
| `drain.sh gate-cleared <run-dir> <ticket> [--by NAME]` | chat | the Artisan cleared it | 0, 6 no gate waiting |
| `run-digest.sh [--repo D \| --run-dir D] [--line] [--peek]` | chat, hooks | the open run's digest: where it is, what's waiting, what changed since last shown; nothing when no run is open; read-only on the state file | 0, 2 |
| `compact-hook.sh pre-compact\|session-start` | hooks | below | 0, 2 (the orchestrator's block) |

**The hooks** (`hooks/hooks.json`, generated by `guard/guard.sh hooks-json`). Who a session is comes from `ARTISAN_ROLE`, which `run-ticket.sh` sets (and `design.sh prototype`, as `prototype`, for the prototype worker it dispatches); a session without it is a chat.

| Hook | Session | Does |
|---|---|---|
| `PreCompact` | orchestrator | writes the hand-off marker `workers/<id>.<n>/handoff.json` and blocks the compaction (exit 2). Autocompact (about 70%) is blocked the same way, marker written |
| `PreCompact` | chat, a run open | prints the instructions that steer the summary (Claude Code adds a `PreCompact` hook's output to the compaction's instructions) |
| `SessionStart` (`startup\|resume\|compact\|clear`) | orchestrator | records its transcript's path in `workers/<id>.<n>/transcript.path` |
| `SessionStart` | chat, in a repo with `.artisan-agent/` | names the chat's transcript; with a run open, the run digest after `compact` or `resume`, one line at `startup` |
| either | worker, verifier | nothing |

**The fallback for the context percentage** (pilot prerequisite 6). Claude Code gives a session's context percentage only to the interactive status line; a headless `claude -p` has no way to ask. So the percentage is computed: the last main-thread assistant record in the session's transcript that carries `usage`, summing `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens` and `output_tokens`, over the window (200,000; 1,000,000 for a `[1m]` model id or once the sum passes 200,000; `ARTISAN_CONTEXT_WINDOW` overrides). Subagent (sidechain) records are skipped. A session without a transcript (`--no-session-persistence`) reads `unknown`, treated as normal: the `PreCompact` marker is its only backstop.

**Resuming past the run lock.** `guard/protect.sh run-start` lets `/artisan-agent:implement-plan` through with no arguments, `resume` or the open run's id, so a new or resumed chat can open the run's digest while an orchestrator holds the lock. Anything else is still a second run: refused and left as a `plan` issue.

# The ADR and guardrail check at plan approval

`adr-check.sh` is the mechanical half of the check that opens plan approval, in `/artisan-agent:to-plan` and in `implement-plan`'s plan step when the route skipped `to-plan`; the procedure and the ADR adjustment loop are `references/adr-check.md`. An agent judges (which ADRs a ticket touches, where there is tension, which decisions no ADR covers) and writes `adr-check.json`; the script validates it against the ADR files and prints the view. Tested in `tests/adr-check.test.sh`.

| Command | Does | Exit status |
| :- | :- | :- |
| `adr-check.sh list [--adr-dir D]` | the ADRs as JSON: number, file, title | 0, 1, 2 |
| `adr-check.sh refs [--adr-dir D]` | reads text on stdin; prints the number of each existing ADR it cites | 0, 1, 2 |
| `adr-check.sh render <check.json> [--adr-dir D] [--guardrails resolve.json]` | the approval view: plan compliance, each ticket's ADRs with `TENSION` flagged, ADR gaps, the ADRs with no `D/subjects.json` entry and a drafted entry each (only when D holds ADRs, #739), then guardrail conflicts and the level that applies (from `guardrails.sh resolve`); an ADR number with no file is refused | 0, 1, 2 |
| `adr-check.sh affected <check.json> --adr N` | the tickets citing ADR N: the ones to re-check after it is edited | 0, 1, 2 |
| `adr-check.sh unmapped [--adr-dir D]` | the ADRs with no `D/subjects.json` entry as JSON, each with a drafted entry (its title and the names and existing paths it quotes) for the Artisan to approve or edit; writes nothing; `[]` with no ADRs (#739). Setup's `scan` prints them as `adr-subject` lines | 0, 1, 2 |
| `adr-check.sh subjects-add <entries.json> [--adr-dir D]` | adds the approved entries to `D/subjects.json`, creating it; an ADR that has an entry keeps it, and an entry for an ADR with no file is refused. Setup's `apply` (answers key `adr_subjects`) and the plan step run it only after the Artisan's yes | 0, 1, 2 |
| `adr-check.sh govern [--adr-dir D] [--files F]...` | reads a ticket's text on stdin; prints the ADRs that govern it as JSON: each it cites, and each whose subject in `D/subjects.json` its text or an expected file touches. `wave.sh dispatch` and `verify.sh start` name them in the worker's and verifier's briefs, read from the main checkout's `docs/adr` at that moment, so an ADR written after the ticket counts (#613) | 0, 1, 2 |

The edit itself is not scripted: the Artisan approves a drafted diff, it lands by a short PR (`doc-change.sh`, upstream `pr`) before dispatch, then `affected` names the tickets to re-check.

# Cost and usage limits

`budget.sh` holds back new dispatch when the projected spend crosses the budget (the overrun gate) or plan usage nears its limits (the plan-window guard); `statusline.sh` is the status-line capture that writes the usage reading and the context window. Never stops work in flight. The rules, the packet and the answers: `references/cost-and-usage.md`. Tested in `tests/budget.test.sh` (seeded costs and readings, the fake `gh`) and `tests/statusline.test.sh` (an isolated `CLAUDE_CONFIG_DIR`).

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `budget.sh guard <run-dir>` | both (`wave.sh dispatch`, `wave.sh status`) | the plan-window guard, then the budget: records a park (`usage` decision, `parked`) or opens the overrun gate (`review-gate` issue with the packet, `overrun` decision, `overrun-gate`) the first time | 0, 12, 17, 18 |
| `budget.sh usage <run-dir>` / `project <run-dir>` / `packet <run-dir>` | either | read-only: the plan-window verdict; the projection as JSON; the latest overrun gate's packet | 0, 18 / 0 / 0, 1 |
| `budget.sh overrun <run-dir> raise <usd> \| cut <t>... \| stop` | Run chat | the overrun gate's answer, one card; the gate is deferred, its only action (`--action` anything else: 6) | 0, 2, 6 |
| `budget.sh park <run-dir> resume \| raise <percent> \| stop` | Run chat | the answer to a usage park | 0, 2, 6 |
| `statusline.sh` | Claude Code's status line | writes `<home>/usage.json` and `<home>/sessions/<id>.json`, prints the line (a chained one's, if any) | 0 |
| `statusline.sh install [--refresh S]` | setup | copies the capture into the individual home and points the user's `statusLine` at it, every 60 seconds, chaining a status line already there | 0, 1 |
| `statusline.sh window --transcript F` / `path` | `drain.sh chat`, `budget.sh` | the window captured for that session; the usage file's path | 0, 1 |

`ARTISAN_USAGE_FILE` overrides the usage file (`tests/lib.sh` points every test at a fresh, low reading of its own).

# Two chats

`chats.sh` is how the Run chat and the Decision chat work through the tracker alone; the rules and the ownership table are in `${CLAUDE_PLUGIN_ROOT}/references/two-chats.md`. Tested in `tests/chats.test.sh` (and `tests/gate.test.sh` for closing a gate by hand), with the fake `gh`.

| Command | Chat | Does | Exit status |
| :- | :- | :- | :- |
| `chats.sh send --repo R <issue>...` | Decision chat | "send #N and #M to engineering": a `plan` issue with those tickets as sub-issues | 0, 6 a ticket is `in-run`, closed or missing |
| `chats.sh guard --repo R <issue>` | Decision chat | before triaging, editing or relabelling: refuses an `in-run` ticket, naming its run | 0 free, 6 in a run |
| `chats.sh label-run --repo R <run-dir>` | Run chat | labels every ticket in scope `in-run`, with one comment naming the run | 0, 1 |
| `chats.sh approve-envelope --repo R <plan>` | either | records on a plan that its run envelope was approved, so queued behind the lock it starts without asking again | 0, 1 |
| `chats.sh gates --repo R [--role R]` | either | open `review-gate` issues from the tracker, batched by job and role (`gate.sh list` calls it) | 0 |
| `chats.sh sweep --repo R [--chat run\|decision] [--idle]` | either | gates, gates closed by hand, guardrail and plugin-version changes, the plan to start when the lock is free, waiting decisions; `ACTION` lines, idle a `notify:` line for gates, plans and triage, and idle or not one `notify:` line per run decision no earlier sweep notified (#701) | 0, 1 |
| `chats.sh due [--chat run\|decision]` | either | exit 0 when the last sweep was at least `sweep_minutes` ago | 0 due, 1 not yet |
| `gate.sh carried <run-dir>` | Run chat | the cards left undecided on gates closed by hand, for the end gate | 0 |

# Gate placement, risk gates and the end gate

`gate-plan.sh` places the run's gates at the plan step; `gate.sh` opens risk gates as it opens slice gates; `end-gate.sh` runs the end gate, cuts the PRs to `main` and ends the run. The rules: `references/end-gate.md`. Tested in `tests/gate-plan.test.sh`, `tests/risk-gates.test.sh` and `tests/end-gate.test.sh`, with the fake `gh` (which also answers `pr create`).

| Command | Tier | Does | Exit status |
| :- | :- | :- | :- |
| `gate-plan.sh propose <draft> [--config FILE]` | Run chat | applies per-area gate settings (the strictest wins) and names each ticket's `areas`, from its `expected_files` (none declared: every area); writes the draft's `gates`: a slice gate per slice, a risk gate per ticket with an `escalation`, the end gate (doubling as the slice gate for a `small-change` or `bug` route); prints the table | 0, 1, 2 |
| `gate-plan.sh render\|remove\|move <draft> ...` | Run chat | the table; remove a slice, risk or end gate; move a slice or risk gate (`--after T`, `--tickets T,T`). An exception gate, or moving the end gate, is refused | 0, 1, 2, 6 |
| `gate-plan.sh keep <draft> <risk-gate-id>` | Run chat | keeps a risk gate as its own gate (`own: true`): it never folds. The table shows a risk gate whose ticket nothing in scope depends on as "folded into <gate>" (#241, the rule `GATE_FOLD_JQ` in `lib/gate-lib.sh`, which `gate.sh open` shares: a folded risk gate opens no issue, its section goes into that gate's packet and its answer answers it). Any other gate is refused (6) |
| `gate.sh sync\|due\|open` | both | as for slice gates; also opens a risk gate (`risk-<n>` from the plan, `risk-seam-<t>` from a new-seam card) once its ticket merges | as above |
| `end-gate.sh status <run-dir>` | Run chat | `not-due`, `due`, `open`, `removed`, `approved` or `ended` | 0 |
| `end-gate.sh packet\|open <run-dir>` | Run chat | the packet (failing test first for a bug, deferred gates, open decisions raised at gates not yet ruled on, carried cards, PR boundary); the `review-gate` issue and an `end-gate` decision | 0, 1, 6 |
| `end-gate.sh boundary <run-dir>` | Run chat | the PR boundary as JSON: from the `pr-boundaries` guardrail (product, team, individual), approved, or proposed | 0 |
| `end-gate.sh boundary <run-dir> --set slice\|plan\|ticket\|run [--by NAME] [--why W]` | Run chat | changes the approved boundary between approval and the first PR cut (#614): a `pr-boundary` decision (job 17) and event `pr-boundary-changed`; refused (6) before approval or once a PR is cut | 0, 1, 2, 3, 6 |
| `end-gate.sh approve <run-dir> [--boundary B]` | Run chat | refused while a gate other than an overrun gate is deferred (a deferred overrun gate is resolved by the approval, #614), while an open decision raised at a gate is not ruled on (it runs `questions.sh sync` first), or with no boundary recorded and none given; refused (22) while a Human check is open and not deferred; decides the end gate (job 13) and the boundary (job 17) | 0, 1, 2, 3, 6, 22 |
| `end-gate.sh defer-check <run-dir> <n> --why W [--by NAME] [--return CONDITION]` | Run chat | a Human check deferred past the run: open, labelled `deferred` with a return condition; `human-check-deferred` | 0, 1, 2, 3, 6 |
| `end-gate.sh prs <run-dir> [--json]` / `cut <run-dir> <n> --body-file F` | Run chat | the stacked PRs (one per slice, plan, ticket or run; a group already on `main` is left out with the reason; a warning on stderr when one PR per slice gives one PR per ticket); builds `pr/<run-id>/<n>` (one PR per run: the integration branch itself), pushes it when there is an `origin`, opens the PR with the body upstream `pr` wrote; refused (6) while an open decision raised at a gate is not ruled on; a failed `worktree_setup` in the PR's worktree records `end-gate-setup-failed` and a waiting `end-gate-setup` decision (retry or bypass) and refuses (6) | 0, 1, 6 |
| `end-gate.sh suite <run-dir>` | Run chat, `end-gate.sh open` | runs the plan's full suite on the integration tip in the integration worktree and records `end_gate.suite` (#840); skips a tip already green; `cut` is refused (6) until it is green for the current tip; red after selection merges is a miss (#843): it splits the merges to the ticket, records `misses[]` and files a high-risk rework that `approve` and `cut` wait for | 0 green, 6 not due, 7 red |
| `end-gate.sh finish <run-dir>` | Run chat | every PR cut: with `end_gate.auto_merge: true`, first merges the stack in order (retarget, merge, branches deleted last; a failed merge stops it with `auto-merge-stopped`, exit 1, and the run goes on); `in-run` off every ticket in scope, `run-ended`, the retro offer. Once the run has ended it releases the run's state lock the chat held (#454). | 0, 1, 6 |
