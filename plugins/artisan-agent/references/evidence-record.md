# Evidence record

The result file a worker writes when it finishes a ticket: each acceptance criterion with its evidence, what the worker was unsure of, the decisions it made alone, and the review it ran. The verifier checks it against the diff, and the evidence contract built from both goes into the state file and onto the ticket (`references/evidence-contract.md`); the packet is built from it. None of them read the worker's transcript.

Skills cite this file rather than copying it: "write the evidence record as in `${CLAUDE_PLUGIN_ROOT}/references/evidence-record.md`".

`/artisan-agent:implement` writes it. It is one JSON object, written even when the worker fails or is blocked, because a missing file is indistinguishable from a crash.

## Fields

| Field | Required | Values |
|---|---|---|
| `ticket` | yes | The ticket's id, as the orchestrator named it |
| `status` | yes | `complete` (committed, suite green, review ran), `blocked` (can't be finished as written; `findings` or `unsure` says why) or `failed` (the worker errored; `notes` says where) |
| `branch` | yes | The worker's branch |
| `commit` | yes | The branch tip the record describes; `null` only if nothing was committed |
| `base` | yes | The commit the branch started from |
| `integration_merge` | yes | The integration commit the worker merged into its branch before hand-in (#269): `{"branch": "run/p12-1114", "commit": "<sha>"}`, the integration branch's tip at that merge, with `tests`, `checks` and `ci_runs` rerun after it; `null` when the integration branch had not moved since `base`. The verifier compares it (or `base`, when null) with the integration tip it saw as it started, and the evidence contract's `integration` says whether it was current and, when not, how many commits behind (a note, not a failed criterion) |
| `acceptance` | yes | One entry per acceptance criterion, in the ticket's order (below) |
| `tests` | yes | `{"suite_passed": true, "files": ["tests/test_export.py"], "full_suite": {…}, "command": "...", "summary": "..."}`: the test files the worker ran (`tests.files`, non-empty: the ones covering its change), whether they passed (`suite_passed`, kept under that name for the readers of the state file), the command and its result line, and `full_suite`: what ran before hand-in beyond those files, `${CLAUDE_PLUGIN_ROOT}/scripts/worker-suite.sh run`'s output as it is (#406). With test selection on, it holds the floor's run instead, with `selection: {base, files}` and no `ledger`; an empty floor is `{"where": "selection", "ran": false, "passed": true, "skipped": "no tests selected"}` (#838). On the suite host it is `{"where": "build-box", "ran": true, "commit": "<sha>", "command": "python3 -m unittest", "passed": true, "counts": {"passed": 212, "failed": 0}, "summary": "212 passed, 0 failed", "log": "/tmp/artisan-worker-suite.Ab12Cd", "seconds": 95, "ledger": "<run dir>/ledger/<key>.json"}`: the full suite on the worker's commit, its pass and fail counts, and its entry in the run's results ledger (#546). When `checks.sh run --worker` already ledgered every check the suite joins for this tree, nothing runs twice: `{"where": "ledger", "ran": true, "commit", "command", "passed", "summary", "ledger": [<entries>]}`. With no suite host it is `{"where": "ci", "ran": true, "commit", "command", "passed", "counts", "summary", "ci_run"}`. A suite-host run stopped at `--timeout-minutes` (#763) is `{"where", "ran": true, "commit", "command", "passed": null, "timed_out": true, "counts", "why", "instead", "log", "seconds"}`: no verdict, so a record with it is never `complete`. When nothing ran it is `{"where": "local", "ran": false, "commit", "command", "why", "instead": "the guard tests and the covering tests, here"}`: nothing more than `tests.files` ran. A check needing a capability the suite host lacks is left out and listed in `left_out: [{"command", "needs", "missing"}]` (#575); when that leaves nothing to run, the record is `{"where", "ran": false, "commit", "command", "why", "left_out"}`. A record with `status: "complete"` never has a full suite that ran and failed (`ran: true, passed: false`): the worker fixes it first, or finishes `failed`. The merge gate (`wave.sh merge` / `wave.sh resolved`) still runs the suite after the merge; its record is the ticket's `suite` in the state file (`references/checks.md`, "The merge gate on CI"). `tests.files` includes the project's guard tests (the ones that check the whole tree, such as `tests/run.sh --guard` runs), and `tests.not_run` (`[{"test", "why"}]`) lists any test the worker could not run and why. A verifier reads `tests.files` and `tests.full_suite` to know what was and wasn't checked. Add a `<check>_passed` boolean per other check (`typecheck_passed`, `lint_passed`) the project has |
| `checks` | yes | The output of `${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh run`, as it is: `{"recorded": true, "results": [{"command", "passed", "exit_code", "result", "ledger"}], "not_run": [...], "ledger": {"dir", "tree", "commit"}}` with the project's recorded checks, exactly those, each result naming its entry in the run's results ledger (#546); with none recorded, `{"recorded": false, "fallback": "no recorded checks (<reason>): found <commands>", "results": [...]}`. See `${CLAUDE_PLUGIN_ROOT}/references/checks.md` |
| `ci_runs` | when `checks.ci_only` is non-empty | The worker's CI runs on its own branch (#194), one per `${CLAUDE_PLUGIN_ROOT}/scripts/worker-ci.sh run`, each its JSON output as it is: `{"workflow", "branch", "sha", "tree", "run_id", "url", "conclusion", "jobs", "inputs", "full", "checks", "started_at", "finished_at", "minutes"}`, red ones included, in order. The last must be green (`conclusion: "success"`) for `commit`; the verifier fails the attempt otherwise. They are what the branch's CI cost the attempt: `minutes` is each run's own time, `started_at`/`finished_at` how long the worker waited. On a machine whose merge gate is `local`, or with every check `always`, there are none and the field is left out. See `${CLAUDE_PLUGIN_ROOT}/references/checks.md`, "A worker's CI run". With no suite host, `worker-suite.sh`'s CI run (`tests.full_suite.ci_run`) is listed here too, even with no CI-only check (#543) |
| `unsure` | yes | What the worker was unsure of, one sentence each; `[]` if nothing |
| `decisions` | yes | The notable decisions the worker made alone, each a decision card (below); `[]` if none |
| `review` | yes | `{"ran": true, "remarks": [...]}`, every `mattpocock-skills:code-review` remark with what was done about it (below) |
| `plugin_version` | yes | The version of the plugin whose scripts and skills the worker ran, as `plugin.json` says (the version directory in `${CLAUDE_PLUGIN_ROOT}`'s path): `"0.15.0"`. The verifier fails the attempt when it isn't the plugin version of the run's wave, naming both (`evidence-contract.md`, "Process checks") |
| `skills` | yes | The skills the worker invoked through the Skill tool, by full name: `["mattpocock-skills:tdd", "mattpocock-skills:code-review"]`. The verifier fails the attempt when `mattpocock-skills:tdd` or `mattpocock-skills:code-review` is missing. List only skills you called; naming one you didn't is a false record |
| `findings` | yes | Work found outside the ticket: `{"title", "why", "blocks": [ticket ids]}`; `[]` if none |
| `environment` | no | On a `failed` record only: `{"why": "what is broken"}` when the attempt stopped on the machine it depends on, not its code (#423): the suite host's build fails before any test runs (a tool not on PATH for a non-interactive ssh shell, a dependency missing there). The sweep parks the ticket `blocked` with an exception decision (reason `environment`) instead of queuing another attempt, and counts none; the Artisan fixes the host and retries it. Never for a failure your change causes or could fix |
| `built_screenshots` | when the ticket changes a journey step | One entry per changed step (#333), each `${CLAUDE_PLUGIN_ROOT}/scripts/built-screenshot.sh capture`'s output as it is: `{"step": "Checkout: pick-plan", "files": ["screenshots/<ticket>.<attempt>/pick-plan.png"], "captured_with": "capture_command"}`, the step captured from the worker's build with the product's capture command and stored in the run folder (paths relative to it). The judge counts a stored one as the evidence for the ticket's built-screenshot criterion; a step without one leaves that criterion unmet. The verifier lists what differs from the design screenshot, and each difference goes to the ticket's Human check. Leave it out on a ticket that changes no journey step |
| `unmeetable` | no | Criteria no worker could meet in this environment, whatever it did (#186): `[{"criterion": "verbatim", "why": "what stands in the way"}]`, each also `"met": false` in `acceptance`. Only for real impossibility (recorded fixtures that don't exist yet, outside access the run doesn't have), never for running out of time or a criterion that is hard. The verifier says whether it agrees; if it does, `verify.sh judge` sends the ticket to an exception gate (`${CLAUDE_PLUGIN_ROOT}/references/gate-actions.md`, "A criterion no worker can meet") instead of another attempt; if not, the attempt fails as usual and the retry is told why. Leave it out when there are none |
| `design_question` | no | On a `blocked` record that stopped for a design or interface change another ticket owns: `{"question": "...", "recommendation": "..."}`. The sweep queues it as a `design` decision for the Artisan and notes a slicing lesson (`references/findings.md`) |
| `notes` | no | Free text for late facts: anything the orchestrator should know that fits nowhere else. One paragraph |

Cost is not written by the worker. Whoever reads the session's `--output-format json` output adds the session's `total_cost_usd` as `cost_usd`.

### `acceptance` entries

```json
{
  "criterion": "The criterion's text, verbatim from the ticket",
  "met": true,
  "evidence": {
    "tests": ["tests/test_text.py: test_slugify_lowercases_and_hyphenates"],
    "checks": [{ "command": "python3 -m unittest", "result": "Ran 9 tests ... OK" }],
    "diff": "text.py +14 -0, tests/test_text.py +22 -0"
  }
}
```

`evidence` holds the tests that prove the criterion, the checks run and their result lines, and the diff stats for the files that meet it. Leave out a key that has nothing in it. A criterion not met says why in `evidence.why`. A criterion only a person can verify (play, eyes, a real device, outside access) is `"met": false` in a worker's record, with `evidence.why` saying so; the verifier marks it `"met": "human"` in its verdict, and it moves to a Human check instead of failing the ticket (`${CLAUDE_PLUGIN_ROOT}/references/evidence-contract.md`, "Needs a human check"). One about CI, the merge gate or the PR is `"met": false` in a worker's record too, with `evidence.why` saying the merge gate checks it; the verifier marks it `"met": "gate"` (the same file, "Checked by the merge gate").

### Decision cards

Each entry in `decisions` is a decision in the shape in `${CLAUDE_PLUGIN_ROOT}/references/decision-record.md` (`job`, `choice`, `by`, and its optional fields, `confidence` among them), with four card fields the packet needs:

| Field | Required | Values |
|---|---|---|
| `question` | yes | What had to be decided, as a question |
| `alternative` | yes | The strongest alternative the worker rejected |
| `kind` | yes | `product taste`, `engineering taste` or `engineering` |
| `criterion` | yes | The controversy criterion it meets, by number from `${CLAUDE_PLUGIN_ROOT}/references/controversy-criteria.md`, or `none` |

For a worker's decision, `by` is `worker <ticket>`. `job` is the job the decision would have been if a person had made it: a seam or other design question is job 3; a review remark left as is is job 13. A decision made alone is `provisional` unless a guardrail settles it. A card naming criterion 8 is never `provisional`: an open decision is filed, not picked for now (`${CLAUDE_PLUGIN_ROOT}/references/open-decisions.md`); `questions.sh provisional` shows only criteria 4, 6 and 7, and the checker refuses a provisional criterion-8 card.

```json
{
  "job": 3,
  "question": "Where should CSV export be tested?",
  "choice": "Add a public to_csv(invoices) function in export.py and test at it",
  "alternative": "Test through the CLI's stdout",
  "by": "worker 07",
  "why": "The ticket names no seam, and a pure function is the narrowest boundary that shows the format",
  "kind": "engineering taste",
  "criterion": "4",
  "reach": "ticket",
  "confidence": "provisional"
}
```

### `review.remarks` entries

| Field | Values |
|---|---|
| `axis` | `standards` or `spec` |
| `severity` | `bug`, `violation` (of a documented standard, naming the file and rule), `missing`, `scope` or `judgement` |
| `note` | The remark, in one sentence |
| `disposition` | `fixed`, `decision` (left unchanged; a card in `decisions` records it) or `not_acted` |
| `why` | Required for `not_acted`: why the remark was left |

## Example

```json
{
  "ticket": "07",
  "status": "complete",
  "branch": "agent/07",
  "commit": "a1b2c3d",
  "base": "9f8e7d6",
  "integration_merge": { "branch": "run/p12-1114", "commit": "3c4d5e6" },
  "acceptance": [
    {
      "criterion": "Invoices export as CSV with a header row",
      "met": true,
      "evidence": {
        "tests": ["tests/test_export.py: test_header_row_comes_first"],
        "checks": [{ "command": "python3 -m unittest", "result": "Ran 12 tests ... OK" }],
        "diff": "export.py +31 -0, tests/test_export.py +40 -0"
      }
    }
  ],
  "tests": { "suite_passed": true, "files": ["tests/test_export.py"], "full_suite": {"where": "build-box", "ran": true, "commit": "4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f", "command": "python3 -m unittest", "passed": true, "counts": {"passed": 212, "failed": 0}, "summary": "212 passed, 0 failed", "log": "/tmp/artisan-worker-suite.Ab12Cd", "seconds": 95}, "command": "python3 -m unittest tests/test_export.py", "summary": "Ran 4 tests ... OK" },
  "checks": {
    "recorded": true,
    "file": "/work/repo/CODING_STANDARDS.md",
    "results": [{ "command": "python3 -m unittest", "passed": true, "exit_code": 0, "result": "OK" }],
    "not_run": []
  },
  "ci_runs": [
    { "workflow": "ci.yml", "branch": "agent/07", "sha": "a1b2c3d", "tree": "5e6f7a8", "run_id": 9001,
      "url": "https://github.com/o/n/actions/runs/9001", "conclusion": "success", "jobs": [{ "name": "e2e", "conclusion": "success" }],
      "inputs": {}, "full": true, "checks": ["npx playwright test"],
      "started_at": "2026-11-14T10:00:00Z", "finished_at": "2026-11-14T10:09:30Z", "minutes": 9.1 }
  ],
  "unsure": ["Whether amounts should export in pence or pounds; the ticket doesn't say, so pence matches storage"],
  "decisions": [
    {
      "job": 3,
      "question": "Where should CSV export be tested?",
      "choice": "Add a public to_csv(invoices) function in export.py and test at it",
      "alternative": "Test through the CLI's stdout",
      "by": "worker 07",
      "kind": "engineering taste",
      "criterion": "4",
      "confidence": "provisional"
    }
  ],
  "plugin_version": "0.15.0",
  "skills": ["mattpocock-skills:tdd", "mattpocock-skills:code-review"],
  "review": {
    "ran": true,
    "remarks": [
      { "axis": "standards", "severity": "violation", "note": "CODING_STANDARDS.md: library code must not print", "disposition": "fixed" }
    ]
  },
  "findings": [],
  "notes": "Export reads every invoice into memory; fine at today's volumes."
}
```
