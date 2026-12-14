# Changelog

Every release of the `artisan-agent` plugin bumps `version` in `.claude-plugin/plugin.json` (semver) and adds an entry here, newest first. The script tests check that the two agree.

## 0.27.0 (2026-12-14)

CI test selection split across the shards, worktree and retry fixes, and a finish estimate, from run p994-1213 (9 tickets).

- **CI:** a dispatch with a `tests` input spreads the named files over the three shards on Linux and macOS, running each once, and a selection smaller than the shard count leaves no shard red (#994). The README describes the Script tests workflow as it runs (#1002).
- **Worktrees:** a `.claude/settings.json` that Claude Code reordered but left JSON-equal is restored from HEAD and logged at every `wave.sh` worktree removal, merge and retry, instead of blocking them; a changed value still refuses (#984, #1000). `human.sh setup` moves an `agent/<t>` branch left by an earlier run aside, through the same code as dispatch (#980).
- **Retries:** a retry after a blocked worker left uncommitted files commits them as a work-in-progress commit and dispatches, instead of blocking again (#982).
- **Plan step:** `plan.sh build` and `lever.sh add` flag tickets that change the same behaviour, with a recommendation to fold them, add a blocking edge or run both (#995).
- **Status:** `wave.sh status` gives an estimated finish time and what it rests on (#996).
- **Checks:** `checks.sh ledger` names each corrupt or unreadable entry, and exits non-zero when the ledger folder can't be read (#979).

## 0.26.0 (2026-12-13)

Run levers you can pull mid-wave, and throughput and reliability fixes, from run p920-1213 (18 tickets).

- **Run levers:** `lever.sh decide` answers a waiting decision while the orchestrator holds the state lock: the answer waits in `levers/` and the next sweep applies it (#920). `lever.sh hold`, `release`, `set` and `files` steer one ticket, a run number or a ticket's expected files mid-wave (#912). `lever.sh pause` and `resume` stop dispatch while in-flight work finishes (#909). `lever.sh fast-track` pauses the run, ships a blocking fix to main on the urgent slot and resumes the run on it, finished by `lever.sh fast-track-finish` (#911).
- **Decisions:** answering a design decision puts its ticket back in the queue with the ruling as its steering note, no attempt used (#976).
- **Workers:** a Stop hook keeps a headless worker's session open until its result file exists, so it can't end while its background suite runs (#902). Attempt 1 of a ticket in a new run moves an `agent/<t>` branch left by an earlier run aside to `stale/agent-<t>-<run>` and starts fresh from the integration branch (#977).
- **Clock:** durations and `last_event_at` come from a clock that never steps back, so the WSL2 clock stepping back no longer fails tests or records (#872).
- **Status:** `wave.sh status` explains slowness when something is slow (#907), names a verified ticket waiting for its merge gate instead of `returned`, and lists every ticket that isn't queued or merged in its stage table (#978).
- **Selection:** the change-risk judgement's input is capped to fit its budget, and a budget hit is recorded and shown (#889). The floor and the judge's extra tests skip `tests/fixtures/` (#877).
- **Checks:** a failed ledger write or lookup is reported instead of passing silently (#974), and the flaky same-tree rerun and joined-rerun ledger tests are fixed (#879, #915). A suite test fails on a committed merge-conflict marker in any tracked file (#981).
- **Cost:** capped one-turn headless steps load no MCP server they don't use, and the single-call ones turn prompt caching off (#975).
- **End gate:** with `end_gate.release_version_file` and `end_gate.release_changelog` set, 'approve, merge and release' commits the version bump and changelog entry to the run's PR before it is cut (#913).

## 0.25.0 (2026-12-13)

A testing ladder that follows ADR 0008 and ADR 0006 on CI, from run p952-1213, plus plan-step fixes from run p886-1213.

- **Hand-in:** in a project with a gate workflow and `test_selection` on, a worker's CI run is the selection floor, sent as the workflow's `tests` input; an empty floor dispatches nothing (#952). A project that records a CI-only check still gets the full suite, since that run is the check's only evidence (#959). The merge gate never reuses or skips on a run that ran a selection (#952).
- **End gate:** `end-gate.sh suite` reuses a passed full gate-workflow run on the integration tip's tree, and otherwise runs the suite on CI when the project has a gate workflow; it runs locally only without one (#953).
- **CI timing:** gate and worker CI records carry each job's `queued_seconds` and `run_seconds`, and the retro's facts show their medians, so a slow suite can be traced to runner contention or to the tests (#954).
- **Plans:** `plan.sh build` flags a measured criterion that names no proof command, as `to-plan.sh check` does, and `state.sh init` refuses the plan until it is fixed or overridden with `--override-proof` (#886). to-plan's screenshot flag says where a ticket's criteria live, so following it keeps them all (#897).
- **Setup:** the drafted `selected_tests_command` keeps the suite's `-j N`, `--jobs N` or `-n N` (#883).
- **Prices:** `claude-mythos-5-2` is priced at $8 / $40 per million tokens, with a $2.00 default minimum estimate (#957).

## 0.24.0 (2026-12-13)

Run levers, a release script and suite fixes, from run p867-1212 (wound down early; its blocking fixes shipped as 0.23.1).

- **Run levers:** `wave.sh relaunch` stops the orchestrator between merges and relaunches it on the loaded plugin, with no restart counted (#910).
- **Gates:** an attempts gate whose verdict was wrong offers rewrite and rejudge of the same commit, with no attempt used (#906).
- **Verifier:** on a CI merge gate, every check the suite joins is left to the gate, and the verifier agrees with the worker about it (#884).
- **Worker suite:** a suite stopped at its time limit exits with the clone timer's own code, so it is never read as red, however slow the clone or the clock (#880, #914).
- **Chats:** `chats.sh sweep` reads a plan's body tickets as well as its sub-issues (#867).
- **This repo:** `scripts/release.sh` tags and publishes the version in `plugin.json` from its changelog entry, recorded as `end_gate.release_command` (#890).

## 0.23.1 (2026-12-13)

Fixes for the verifier and the guard tests, built outside run p867-1212 after they blocked it.

- **Verifier:** on a CI merge gate, a high-risk change runs no full suite in the verifier; the merge gate runs it on CI after the verdict (#934). The verifier's deadline includes the suite's recent duration whenever it may run the full suite, and a verifier stopped at its deadline with no unmet criterion is replaced by a fresh one without charging the ticket an attempt (#893).
- **Guard tests:** `run.sh --guard` no longer fails on a quarantine entry for a test outside the guard list. A full run still fails an entry that names no test (#932).

## 0.23.0 (2026-12-12)

Worker and verifier fixes, the CI checklist in `/artisan-agent:ci`, and a one-approval end gate, from run p815-1212.

- **End gate:** with no slice gate, the end gate offers one approval for one PR and, when `end_gate.release_command` is recorded, merges the PR and runs the release once every check passes (#861).
- **Plugin version:** `/artisan-agent:implement-plan` and `/artisan-agent:craft` say when the loaded plugin is behind the latest release (#862).
- **Verifier:** a high-risk change runs the suite once, through the recorded checks, not a second time in the risk step (#851).
- **Workers:** a host restart no longer charges in-flight workers an attempt (#824). A vanished worker's retry starts from its committed branch and can go straight to verification (#833). The worker brief names the tdd skill call the process check requires (#834).
- **Plans:** `resolve-scope.sh` finds plan tickets that stayed under their spec (#818). A measured criterion must name its proof command (#815). A ticket with a `Steps:` line needs a built-screenshot criterion (#825). `lever.sh add` refuses a directory in `--expected-files` and warns when an added ticket overlaps most of the queue (#835).
- **CI:** the CI checklist moves into `/artisan-agent:ci` as the GitHub adapter's setup operations (#826). Runner flags see a pool reached by a custom label or a runner-picker expression (#819). Automatic quarantine matches the names the project command writes (#820).
- **Tests:** a lint catches GNU-only `sed` and `awk` forms on Linux (#864). The verifier's two-starts test no longer flakes under load (#856).
- **This repo:** the recorded suite runs the repo-level workflow tests (#821), and selected tests run with `-j 8` (#875).

## 0.22.1 (2026-12-12)

A fix for workers in projects that record two or more checks, shipped from run p815-1212 as an urgent ticket.

- **Hand-in checks:** `checks.sh run --worker` no longer runs the full suite in the worker's foreground once a project records a second check. The suite `checks.sh suite` builds joins every recorded check, so each one is left out and listed in `not_run`; the worker's full suite still runs through `worker-suite.sh`. Before, a worker ran every check itself, often past the 600-second limit of a Bash call (#873).

## 0.22.0 (2026-12-12)

Test selection by change risk (spec #793, ADR 0008), from run p850-1211. A change runs the tests it can affect, not the full suite, unless its risk is high. The end gate runs the full suite before anything reaches main.

- **The floor:** `selection.sh` lists the tests that name a changed path, the guard tests and the learned floor, and keeps a cached one-line index of the test files. The config gains `test_selection` (`on`, `shadow` or `off`; default `on`) and `selected_tests_command` (#837).
- **Hand-in:** with a selection command recorded, the worker runs the floor in place of the full suite. An empty selection is recorded as "no tests selected" (#838).
- **Change risk:** the verifier judges each change low, medium or high on Sonnet within a $0.25 cap, and adds tests for indirect effects. A high risk runs the full suite. Area `risk:` floors and the docs-only default raise the risk and never lower it (#839).
- **Merge gates:** a batch whose tickets are all low risk runs the union of their selections, on a local gate (#841) or through the CI workflow's `tests` input (#842). Any other batch runs the full suite.
- **End gate:** runs the full suite on the integration branch, and `cut` refuses a red result or one from an earlier commit (#840).
- **Misses fixed forward:** a red end gate (#843), or a red base after selection-only merges (#844), splits the merges to find the ticket and files a high-risk rework ticket in the run. After a miss, the run judges every later change at least medium risk, and the missed test joins the learned floor (#845).
- **Shadow mode:** `test_selection: shadow` runs the full suite and records what the selection would have missed, read from `test_results` (JUnit XML) (#846). The retro reports misses, the miss rate and the minutes saved (#847).
- **Setup:** project setup drafts and proves `selected_tests_command` and `test_results`, drafts area risk floors, and offers the `tests` input on the gate workflow. `tests/run.sh --files` runs a given list of test files (#848). This repo now uses test selection (#849).
- **Fixes:** three timing-sensitive tests no longer flake under load (#852). A miss split cleans up untracked suite output so the next merge isn't refused (#853).

## 0.21.0 (2026-12-11)

Project setup that reaches outside the repo, build proof for the design stage, and runs that survive a host restart, from run p567-1211.

- **Changes outside the repo:** project setup shows the GitHub settings, branch ruleset, secrets and runner flags it would change, and applies only the ones you approve by id. It manages one ruleset of its own, can create the repo and push to it, and flags unprotected deploy jobs (#558).
- **Setup hands off to CI:** project setup writes upstream's setup files itself, runs `/artisan-agent:ci` in the setup worktree so the CI harness lands in the same PR, and asks question 4 after the Agent standards repo is known (#559). A rerun rewrites old config keys, moving `ci_gate.fallback_host` to this machine's `host.json` (#561). With an Agent standards repo named, it trims keys equal to the plugin default (#568).
- **Machine setup:** drafts a starter Agent standards repo (#560) and honours `ARTISAN_HOME` for the individual home (#803).
- **CI work flagged early:** the pipeline marks CI tickets as it writes them, so they go first in every plan (#562).
- **Build proof:** a UI ticket stores a built screenshot for each changed journey step, and the verifier counts it for its criterion (#333). The slice gate shows each design screenshot beside the built one (#334). `design.sh capture` commits a design's screenshots (#382), and `design.sh` opens its ticket through `tracker.sh` (#368). The verifier runs a UI ticket's page scripts when node is present (#268).
- **Advisory reviews at the end gate:** skills from other plugins can review the run's diff read-only, within a budget, and their findings appear as sections of the end gate packet (#320).
- **One chat by default:** the Run chat no longer runs a recurring sweep (#321).
- **Runs that survive a restart:** an orchestrator parked on CI exits once nothing in flight can progress, so the park can be cleared without killing it (#823). Workers killed along with their orchestrator are requeued without using an attempt (#824). Scripts judge a worker ended by its runner pid (#805).
- **Merge gates:** automatic quarantine writes the template quarantine format (#806), and a flaky gate on an urgent merge is reported (#807).
- **Fixes:** tests hold a lock without a fixed `sleep 60` (#804); owner-specific text and tests are gone from the plugin (#563); the config trim runs on macOS, where it used GNU-only `sed` and `awk -v` (#568).

## 0.20.0 (2026-12-11)

Merge gates and tests that hold up under load, from run p567-1210.

- **Merge gates land only when green:** a batch's merge is built on a detached HEAD and its `ci/*` branch, and the integration branch fast-forwards to it once the gate is green. A red gate leaves the integration branch untouched, so a worker that merged the branch during the gate is no longer blocked (#788). The urgent main sync follows the same rule.
- **Flaky tests quarantined automatically:** when a gate goes red and passes on its rerun, each failing test is added to the quarantine file with its run, ticket and CI run, and gets one fix ticket; a second flake comments on it. Quarantined tests still run and report but can't fail a gate, and the end gate packet lists them. Opt in with `ci_gate.quarantine_file` (#791).
- **Workers judged by their session:** the sweep keeps a ticket in flight while any process of its session's group lives, not only while its runner pid does (#792).
- **Flaky tests fixed:** the ci-fallbacks poll test uses a fake `sleep` (#790), verify's concurrent-start test passes under a loaded suite (#798), and main-checkout's lock holder lives as long as its test (#574).
- **Fixes:** `machine-setup.sh merge-gate` and `merge-batch` write the `host.json` the gate reads (#585); the evidence checker accepts a lone check that ran on CI (#781); `gate-plan.sh render` no longer prints "the slice null" (#779); the end gate reads the team `CODING_STANDARDS.md` at the fetched commit (#569); the bare-local and pipe-grep-q guards share one `shell_files` helper (#780).

## 0.19.0 (2026-12-11)

A run you can see into: where each ticket is and what it waits on, findings as they happen, and the bookkeeping fixes run p717-1210 turned up.

- **Status view:** `wave.sh status` shows each open ticket's stage, the minutes it has spent there and what it waits on (a gate issue, a CI run, a worker pid). A summary line totals the run's time by stage, and the wave report and the retro carry the same totals. The retro also gets the share of tickets whose first attempt passed the verifier (#710).
- **Findings as they happen:** a finding logged mid-wave wakes the Run chat's wait, and findings that arrive together are reported together. The wave digest and the end gate packet list every finding with its ticket and triage state (#603). A finding with the same cause as an earlier one in the run is added as a comment on the first ticket instead of filing another (#615), and worker briefs list the run's findings so a worker can name one in `same_as` (#738). A finding from an orchestrator or verifier files once (#592), without a `#` before its source (#735), with wording that fits a non-worker source (#749), and is shown as agent-filed by the sweep (#750, #766).
- **Notifications:** the sweep sends one push notification for each decision a run waits on at every `next: decide`, whether or not the terminal is idle, and never twice for the same decision (#701).
- **Plan changes mid-run:** `state.sh set-plan` changes a ticket's `expected_files` or the plan's gates under the run lock and logs the change (#700). It refuses to drop a gate that is open or that a ticket waits on, and checks each gate's fields (#733).
- **ADRs in briefs:** worker and verifier briefs name every ADR whose subject a ticket touches, including ADRs written after the ticket, from `docs/adr/subjects.json` (#613). Project setup drafts subject entries for you to approve, and the plan step flags an ADR without one (#739).
- **Hand-in and the sweep:** a red ledger entry is never reused, so a flaky suite can be rerun on the same tree (#723). A joined rerun records an entry per check (#740), and entries written in the same second no longer tie (#747). A suite-host run honours `--timeout-minutes` (#763), and workers run the full suite as a background task (#746, #758). The sweep takes a worker's result only once the worker has exited, so a result rewritten before exit no longer blocks verification (#745, #760). `check-evidence-record.sh` accepts a record whose only recorded check is the suite (#769).
- **Handoff:** `drain.sh handoff` launches an orchestrator only when a queued ticket can dispatch (#721), counting a `ready-for-human` ticket as held (#736), and `human.sh parked` and `status.json` report it (#744).
- **Flaky tests fixed:** guard-time (#724), guard-list (#722), voice-default, and every pipe into `grep -q` under `pipefail`, in scripts and tests, now caught by one guard (#737, #742, #762). The bare-local guard lints extensionless files under a path with a dot (#761).
- **Plan step and docs:** `gate-plan.sh propose` no longer prints a jq error, and the skill proposes gates before building the plan (#732). `gate-plan.sh render` handles a draft with no scope (#743) and a slice gate with no ticket (#759). The references describe the batched merge gate (#719, #734).

## 0.18.0 (2026-12-10)

Faster runs: one merge gate for every ticket waiting, risk gates reviewed at the end gate, and orchestrators that restart themselves.

- **Merge gate as a queue:** when the gate is free, `wave.sh merge` takes every verified ticket waiting as one batch and runs one gate on it. A red batch is split and retested, and only the ticket that caused the failure is charged an attempt. A ticket that conflicts with the batch is left out and merges alone at the next gate. Each gate records the tickets it covered (#703). A merge the gate undid can no longer come back into the integration branch through a sibling that had merged it (#573).
- **Risk gates after the fact:** a risk gate no longer holds its dependents. They are dispatched on the provisional choice, and the gate's cards go to the end gate with the tickets built on them. A card changed there opens a rework ticket naming those tickets. `blocking_risk_gates: true` in the project config restores blocking, and the retro counts gates reviewed after the fact (#705).
- **Orchestrator restarts:** an orchestrator that exits non-zero, or leaves a ticket without a verdict, is relaunched for the same wave without asking, up to `orchestrator_restarts` per wave (default 2). Each restart is recorded and counted in the wave report, and a parked run is never restarted (#707). `drain.sh handoff` launches no orchestrator when every queued ticket is held by a gate or an overrun gate (#581).
- **Wider waves:** only a ticket in flight holds back tickets whose expected files overlap it. A merged, blocked, failed or gated ticket holds nothing (#708). `lever.sh add --approve` requires `--expected-files`, a redirect's rework ticket inherits its gate ticket's expected files, and `wave.sh status` shows why each held ticket is held (#660).
- **End gate:** "end gate only" (`gates: []`) keeps the end gate, a raised overrun gate no longer stops `end-gate.sh approve`, and `end-gate.sh boundary --set` changes the PR boundary between approval and the first PR cut (#614).

## 0.17.0 (2026-12-09)

CI reached through a provider seam, a skill that plans and builds a project's CI, checks that run once per tree, and machine settings that no longer assume the author's PC.

- **CI through a provider seam (ADR 0007):** the merge gate and a worker's CI run reach CI only through the provider dispatcher (`ci-provider.sh`), with GitHub Actions as its first adapter (#539, #540). The run shape uses provider-neutral fields and `start` returns the run's handle (#582). A provider that lacks a feature gets a stated fallback (#541), and the adapter gains setup operations (#552, #656). The glossary keeps "capability" for machines and calls a provider's optional operations "provider features" (#590).
- **`/artisan-agent:ci`:** a new skill shows a project's CI architecture sketch (#553) and its CI plan table (#554), builds CI on a new repo (#555) and recommends checks on a repo that has its own (#556). Unproven checks, waivers and scheduled checks are recorded (#550). A coverage ratchet and quarantine expiry are part of the plan (#551), and a dependency audit runs at the gate and on a schedule (#557).
- **A check runs once per tree (ADR 0006):** `checks.sh` writes each result to a results ledger, keyed by tree, command and environment, only from a clean committed checkout; a worker's hand-in runs each recorded check once (#546). The verifier reuses the ledger and reruns one check chosen at random (#547). The merge gate never reuses a ledger entry, only a run the CI provider confirms for the same tree (#548). Each ticket's record carries seconds per stage (#549).
- **Checks say what they need:** a recorded check names what it needs (`needs:`), and a machine declares its capabilities (#542). The local merge gate and `worker-suite.sh` leave out a check whose needs the machine lacks (#575), and a `needs:` check with no gate workflow no longer fails every attempt (#576).
- **Machine settings without the author's defaults:** the suite host is a machine setting with no default (#543), and `worker-suite.sh` runs locally when the suite host is one of this machine's own names (#570). `merge_gate: auto` follows the project (#544). Team config defaults come from the Agent standards repo (#545).
- **Merge gate:** the gate reads a failed job's log that holds terminal escapes, so it names the failing test (#572), and it no longer leaves a dispatched run going when its start times out (#591).
- **Run cleanup:** the end gate closes a run and cleans up its worktrees and branches (#649), and a new run reports leftovers from earlier runs and recommends a cleanup (#652).
- **This repo's CI:** a dispatch of `script-tests.yml` leaves macOS out by default, so a merge gate waits for Linux only; a pull request still runs macOS (#704).

**Upgrading:** set each machine's suite host after installing, with `machine-setup.sh suite-host <name> --own-names <names>`. With none set, a worker's full suite goes to CI on its branch. Old config keys (`ci_gate.fallback_host`, `runs_locally`, `team_guardrails_repo`) keep working.

## 0.16.0 (2026-12-02)

Merge gates that never merge without a CI verdict and name what failed, workers that see their siblings' changes and run the full suite on the home PC, and run bookkeeping that records what happened.

- **No merge without a CI verdict:** with the merge gate on CI, a gate that gets no verdict (no runner started, a failed dispatch, no conclusion by the deadline) parks the run and merges nothing; the local fallback is gone (#461). A run a runner has started is never cancelled as "no runner", and an empty lookup counts as unknown (#455). The gate polls less often, backs off near GitHub's API limit and parks when a dispatch fails for rate limiting (#460). A red gate overrides an earlier reconcile `merge`, and `end-gate.sh open` refuses a merged ticket whose merge commit isn't on the integration tip (#443). The plan step warns when a local merge gate would skip checks that only run on CI (#462).
- **Failing tests named:** the gate reads run attempts and failed job logs through the REST API, so it works on any `gh` version (#437). A failure neither side can name gives `unchecked`, never a red base (#436). Playwright failures are read from check-run annotations, and a ticket held behind a base-red park can be retried with a note (#457). A park with no test names names the failed job and step and marks network or runner errors flaky (#458). A red merge gate wakes `wave.sh wait` with the failing test and the ticket named (#447).
- **Suite on the PC:** on the suite host, `worker-suite.sh` runs the suite locally in a fresh clone, with no ssh hop, and the worker brief names the machine (#438). The suite clone runs the project's `worktree_setup` first and reports a setup failure as setup (#479).
- **Worker hand-in:** a worker merges the current integration branch and reruns its checks before handing in, and the evidence record names the commit it merged (`integration_merge`) (#269). The whole-tree rule tests run as guard tests (#439). The worker brief requires `worker-ci.sh` for a check with `runs_locally: never` (#476). A not-completed attempt gets an automatic WIP commit and one automatic retry before an exception gate (#464). A max-turns exit with a complete result and its commits goes to the verifier (#474). A ticket with no readable criteria gets a decision naming the cause, and the orchestrator carries on (#480). The verifier checks the evidence record's plugin version and that the tdd and review skills ran (#453).
- **Planning and design:** the design stage starts on a product with no running app, with a step's screenshot taken from a design tool (`design.sh screenshot`), and ADR 0004 is amended for it (#450). UI tickets sliced from a spec with a prototype carry the chosen variant (#451). The plan step turns a ticket's playtest checklist into Human checks (#459). Dispatch honours a ticket's `blocked_by` in the run state, and the plan step flags criteria that cite another ticket with no blocking edge (#470).
- **Run bookkeeping:** gate changes given while an orchestrator holds the lock count as changes (#452). An ended run releases its lock (#454). Findings that block no ticket reach triage (#467). A smell-only rework folds its risk gate into the next gate (#468). A card bundled into a rework is recorded as changed (`gate.sh bundle`) (#469). `gate.sh change` works on the cards folded into the end gate (#471).
- **watsonsoft:** the repo moved to the watsonsoft organization; its CI picks a runner from the org pool through the shared runner picker, and the plugin's source is watsonsoft/artisan-agent.

## 0.15.0 (2026-11-27)

Merge gates that read CI failures correctly, runs whose record survives a lost machine, plan-step checks that catch problems before dispatch, and an end gate that does the routine work.

- **CI failures read correctly:** the merge gate tells an infrastructure failure (set-up, upload, checkout or a lost runner) from a test failure, and parks it on CI with no attempt charged and no base check (#420). Launch probes the suite host with `worker-suite.sh preflight` and refuses (24) when the suite fails within seconds; a worker can mark a failed result as an environment failure, which parks the ticket and gives the attempt back (#423). The per-file timing test no longer orders files by whole seconds, which made it flaky on macOS (#418). `script-tests.yml` queues on the home PC when its runners are busy and falls back only when none is online (#419).
- **Runs survive a lost machine:** `run-lock.sh check` also looks on the remote for an unmerged `run/<id>` branch, a `runs/<id>` snapshot or open `in-run` tickets, and exits 4 (`--local` keeps hooks and sweeps to this machine; `--override` records why) (#430). A closed plan is done only when its tickets' work is on main (`plan-done.sh`) (#431). Each wave pushes the run's state snapshot to `runs/<run-id>` (`move.sh snapshot`) (#429). ADR 0005 records that GitHub, not one machine, holds the record of an open run.
- **Tidy sweep:** once a run's PRs have merged, `tidy.sh` (called by `end-gate.sh finish`) fast-forwards a clean main checkout that is only behind, and removes the run's integration, PR and retro worktrees and their merged branches. Dirty work and unmerged branches are kept and named (#427).
- **Plan step:** `plan.sh build` warns when tickets share a folder in `expected_files` (#415) and sets each ticket's priority from its plan order, CI tickets first (#416). `to-plan.sh graph --rulings` reads a map's rulings, and `check` flags a ticket that names a ruled concept without the ruled value (#378). The sweep flags acceptance criteria a headless worker can't meet before dispatch (#424).
- **End gate:** a small clean run carries its slice and risk gates to the end gate, and the retro counts them (#407). Approving the end gate files one ticket listing each kept decision card, by area (#426). With `auto_merge` on, `finish` merges the PR stack in order, retargeting before it deletes branches; it is off by default (#393).
- **Setup:** machine setup offers to turn off Claude Code's idle compaction, so a Run chat waiting on dispatched work isn't compacted mid-run (`machine-setup.sh idle-compaction`) (#260).
- **Coding standards:** `CODING_STANDARDS.md` lists the conventions the repo's tests enforce, each with its test, so workers meet them before the merge gate.

## 0.14.0 (2026-11-22)

A design stage before the spec, CI and merge gates that don't wait on a missing runner, workers that run the full suite before handing in, and end gates that finish every way a run can end.

- **Design stage:** `/artisan-agent:design` starts, shows and resumes a design: a design ticket, a feature branch, a prototype branch and "before" screenshots of each journey step, captured from origin's main (#324). Project setup seeds the design standards, read at product, team and individual level (#322, #330), and records how to capture a journey step (#323). Journeys live in `docs/journeys/`, one file per journey (#325, #375). A prototype worker builds the prototype on its branch from real components, after the project's `worktree_setup` (#326, #371). Approving records the design package and refuses while the prototype is behind main (#327).
- **Design through the pipeline:** craft's route asks the design question and grill adds an experience pass (#329). to-spec writes an Experience section and brings the journey diff back to you (#328), and to-plan refuses a plan where a changed journey step has no ticket (#332). Design tweaks are allowed during build (#336), designs are retired once their PRs have merged (#335, #396), and the retro writes design lessons to the design standards (#331). With Figma's MCP server connected, the design skill reads and writes Figma designs, otherwise it falls back to screenshots and links (#337, #384). Setup git-ignores `.artisan-agent/designs/` (#367).
- **CI on the home PC:** `script-tests.yml` runs Linux first on a free `home-wsl` runner and falls back to GitHub-hosted; fork PRs never run on the PC (#385). A job picked for the PC that hasn't started in 10 minutes moves to `ubuntu-latest` (#399). The Linux job runs as 3 shards, and `tests/run.sh` prints each file's duration (#380).
- **Merge gate:** a base run that lost jobs to a runner shortage is rerun, then left unjudged, never red (#261). A gate run that never starts, or whose dispatch fails, falls back to the recorded checks on the home PC over ssh, or on this machine, unless `ci_gate.local_fallback` is off; the gate's record names which tier gave the verdict (#386). Orchestrator deadlines are sized from measured gate time, and local suites run under `nice` (#312).
- **Workers:** before handing in, a worker runs the full suite on the home PC when it's reachable (`scripts/worker-suite.sh`), and otherwise the guard tests plus its covering tests (#406, #376). The evidence checker accepts a record whose only recorded check is the suite (#412). The verifier's deadline fits a full-suite check (#347).
- **Runs:** `wave.sh start` fetches and cuts the integration branch from `origin/<default branch>` (#377). Rewriting, splitting or dropping a criterion starts a fresh verifier for the same attempt (#400). The run digest treats a run as ended when only deferred Human checks remain (#390).
- **End gate:** deferred overrun gates can be approved or bypassed at the end gate (#362). `pr-boundaries` accepts `run`, one PR from the integration branch; groups already on main are left out (#363). `finish` ends a run whose integration branch merged as one PR (#364). Stacked PRs come with merge steps that keep each branch and retarget the next PR (#271).
- **Retro and setup:** retro deliver checks the kept voice lessons together before writing any (#302), refuses a lesson that edits a file missing from its base (#315), and counts a card changed at a gate as changed (#379). Removing a stray project-scope install keeps the project's `enabledPlugins` (#301), and setup's hook probe reads the guard's current output (#383). Typing a replaced skill's bare name runs the artisan-agent version (#374).
- **Decision chat and scripts:** the sweep lists incoming triage tickets, open decisions first, and notifies for open decisions (#316). `sweep.sh` reads findings from a file, not a jq argument (#264). `plan.sh build` checks the draft's spec shape (#270), and `config.sh get` on an empty setting exits 0 (#358).

## 0.13.0 (2026-11-21)

Voice standards for everything the pipeline writes, a merge gate each project can place, and a suite that passes inside a Claude session.

- **Voice standards:** project setup seeds `VOICE_STANDARDS.md` from the plugin's default template (`voice-default v1`: rules R1–R19 and protections P1–P4, from unslop, MIT) and imports it beside the front-door pointer; a rerun adds only what's missing (#273). `ARTISAN.md` rule 7 says all prose a person reads follows the voice standards, resolved by who reads it (ADR 0003), and `implement`, `implement-plan` and `triage` cite them (#274). Machine setup seeds the individual voice file and offers its import in the user `CLAUDE.md` (#275).
- **Tuning the voice:** the retro proposes voice lessons and writes kept ones at the level you pick, in your own section, within a cap of about 1,500 tokens; the cap counts only kept lessons (#276, #300). Rule 5's "make this a guardrail?" can write a wording correction to the voice standards (`guardrails.sh voice`) (#278). A newer default arrives at the retro as one move per file, keeping rules you edited (#279). The upstream check covers rule 7 and flags upstream skills that now cover a default voice rule (#277).
- **Merge gate per project:** `merge_gate: local | ci` in a project's `.artisan-agent/config.yml` overrides the machine's `host.json`. `merge-gate.sh show` and the plan step name where the mode came from; a project `ci` with no gate workflow is refused (#343).
- **Suite inside a Claude session:** the test runner clears `CLAUDE_CODE_SESSION_ID` and `CLAUDE_SESSION_ID` for every test, three timing tests hold on work they control instead of wall-clock seconds, and no test writes outside its temp folder (#283).
- **Setup:** a section insert puts a list item after the section's list (#266), and setup passes `CLAUDE_CONFIG_DIR` to `claude` only when the caller set it (#267).

## 0.12.0 (2026-11-18)

Merge gates that ride out GitHub runner shortages, headless sessions kept out of `.claude/`, and run scripts that start half as many `jq` processes.

- **Runner shortages:** a CI merge gate whose only non-green jobs were cancelled because GitHub never assigned a runner ("not acquired by Runner") is no verdict. The gate reruns just those jobs after 15 minutes, then 30 (`ci_gate.runner_wait_minutes`), with no failed attempt charged and no base check. A shortage that outlasts both reruns parks the run on CI, naming the shortage and the jobs, instead of reading as a red suite. The suite record names the reruns (#258).
- **Write targets:** headless sessions can't write under a `.claude/` folder, so a run folder there would fail late. `state.sh init` now refuses one up front, `run-ticket.sh` checks every `--add-dir` it passes on, and the retro checks its work folder, each naming the protected folder. Reading under `.claude/` is still allowed (#249).
- **Fewer processes:** the run scripts read state with one `jq` call per step, not one per field or per ticket: `wave.sh` dispatch, merge, launch and status, `verify.sh`, `gate.sh sync`, `guardrails.sh wave-start`, `budget.sh guard`, `classify-worker.sh`, `reconcile.sh` and `sweep.sh`. Each state write is one `jq` call that checks, writes and makes the status line. On the ten slowest tests, `jq` starts fall by half and wall time by about 28%. Behaviour is unchanged; `tests/helpers/measure-procs.sh` measures it (#185).
- **Docs:** `scripts/README.md` says `wave.sh start` runs `worktree_setup` and exits 6 when it fails (#257).

## 0.11.0 (2026-11-18)

Runs that don't stall on overage-only accounts, setup that follows the run, a status file for the cockpit, and to-spec checking the spec against your motivation.

- **Usage guard:** on an account with no plan windows (overage billing only, or an API key), a worker's rate-limit events that carry no five-hour or seven-day window are recorded as a fresh "no plan windows" reading. `budget.sh verdict` is then ok, and the budget limits spend, instead of parking every wave down to one ticket at a time. A fresh plan-window reading from any source is still judged as before, and a worker that has seen a plan window never claims none (#251).
- **Worktree setup:** `worktree_setup` and its timeout come from the run's `plan.config`, so a `state.sh override` counts, and fall back to the project config. Dispatch, the verifier, hands-on, the end gate and now `wave.sh start` all read it in one place. `wave.sh start` sets up the integration worktree; a failing setup exits 6 and leaves no worktree or branch behind. The plan warns under Needs your attention when a project with a `package.json` has an empty `worktree_setup` (#252).
- **Run status file:** every state write and lock hand-over rewrites `status.json` in the run folder: wave, counts, cost against budget, `next`, waiting on the Artisan, the last event's time, the owning chat and the lock holder, and a text line under 100 characters. It is for display (the Agent Cockpit); nothing in the plugin reads it back. `wave.sh status` and the file share one chain for `next` (#192).
- **to-spec:** before showing the draft, to-spec reads the "Always ask" lines and, if present, `motivations/<repo>.md` in the individual home. Conflicts and sharpening points go under their own Motivation check heading beside the additions, answered in the same batch. The spec never carries text from the motivation, and scope never widens to match it without your yes (#250).

## 0.10.0 (2026-11-16)

Fewer gates that hold nothing, criteria a run can read and judge, a Run chat that wakes when a wave ends, working retro sessions, and local suites at background priority.

- **Folded risk gates:** a risk gate whose ticket no unmerged ticket in scope depends on opens no issue of its own. Its section goes into the next slice gate covering its ticket, else the end gate, and answering that gate answers it. The events still record it for guardrail health and the retro. At the plan step the gate table shows it as "folded into <gate>", and `gate-plan.sh keep` keeps it as its own gate (#241).
- **Criteria:** more wordings of a CI outcome for the merged work ("CI check job is green on the merged commit") are left to the merge gate. A fact measured on the run's PR or CI run after merge (a wall time, a run id) is flagged at the plan step as a Human check and never fails a verifier attempt (#244). The criteria reader takes a triage brief headed `Agent brief (…)` with or without the disclaimer, and the plan step refuses a ticket whose criteria it can't read (#225).
- **Run chat wake-up:** `wave.sh launch` prints the wait step. `wave.sh status` and the run digest say when an orchestrator runs with no `wave.sh wait` on it, so a chat holding older skill text still starts the wait (#237).
- **Retro:** the prices agent is granted the prices file, the pricing page and its answer file, and a check that writes nothing reports "price check failed" with the denied calls. The preparer reads the Artisan's turns from the run folder, and a denied tool marks the focus shares incomplete (#245).
- **Guardrail health:** the backstop limits PRs by `--since` and counts a run's own gate, plan, end-gate, urgent and retro issues and PRs as the run's (#246). The open-decision guardrail's loosen evidence counts only rulings on open decisions (#239).
- **Background priority:** every suite and recorded check the pipeline starts on this machine (`checks.sh run`, the local merge gate, `end-gate.sh urgent-finish`) runs at background priority: `taskpolicy -b` on macOS, `nice -n 10` (inside `ionice -c 3` where it works) on Linux. `local_suite_priority: normal` in `host.json` opts a machine out. A missing priority tool runs the command at normal priority with a note (#248).

## 0.9.0 (2026-11-15)

Open decisions: a worker, the verifier, the plan step or a gate can file a decision no ticket should settle on its own, and it reaches you in the Decision chat. The two chats are renamed the Decision chat and the Run chat.

- **Filing open decisions:** criterion 8 lets a worker file an open decision with its case, harm and recommendation (`questions.sh file --criterion 8`; `references/open-decisions.md`). A worker's own is blocking or split, never non-blocking (#227). The verifier names open decisions in its verdict without changing the outcome, and the sweep files each one split, once (#230). One a worker finds in another ticket sits on that ticket without blocking it (#231).
- **Rulings:** triage can rule Answer, Reject, Add ticket, Defer or Discard, and each ruling records both verdicts. An "Add the block:" ruling adds the blocking edge (#228, #231). A Defer or Discard on a non-blocking decision never pulls or redirects a ticket that already merged (#238).
- **Plan step and gates:** the plan step flags each draft ticket's open decisions under Needs your attention, and `state.sh init` refuses while one stands; `--override-open-decision` keeps a ticket with a reason, and `plan.sh drop` files its decisions and removes it with its dependents (#229). A gate packet numbers its uncertainties; `gate-action.sh triage` files a card or uncertainty as an open decision, and the end gate cuts no PR until each is ruled (#232).
- **Guardrail health:** a built-in open-decision guardrail. Decisions raised at a gate or after merge tighten it (#233).
- **Retro:** the balance between autonomous throughput and your leverage: each ruling counts as one of your actions, one that took the recommendation is a rubber stamp, and gate and open-decision waits are shown side by side, with a trend over five runs (#234).
- **Decision chat and Run chat:** every skill, reference, script message, template and the README use the new names. `chats.sh --chat decision|run` still accepts the old names, and a static test catches them (#235). The glossary and ADR 0002 define them.

## 0.8.1 (2026-11-15)

Fixes for large runs, leftover worktrees and branches, criteria in triage comments, merge-gate reuse, and named sessions.

- **Large runs:** JSON that grows with the run reaches jq on stdin, never as an argument past Linux's 128 KiB limit, with no temporary files left in the checkout or run folder (#208). A gate packet over GitHub's 65,536-character body limit opens as one issue whose body and numbered comments hold it whole, and every lookup for an existing issue reads all of them, not the first 30 (#209).
- **Criteria where they live:** `to-plan.sh graph`, `split-human-check`, `wave.sh close` and the unmeetable gate read and write a ticket's criteria in its body or its triage comment (#215). Criteria changed at an unmeetable gate show on the closed ticket: rewritten, or struck through as dropped or moved with the gate's number (#220). The plan step flags criteria that need CI, a PR or the full suite, which the merge gate already checks, and rework tickets no longer add "The full suite passes" (#213).
- **Cleanup:** a dispatch stopped after making its worktree leaves one the retry reuses, or blocks on if it holds work (#210). Ticket branches the plugin pushes are deleted from the remote once their ticket is done, unless someone else pushed to them; a failed delete is retried by the next sweep (#211).
- **Merge gate:** reusing a worker's green CI run checks the run itself: the gate workflow, dispatched with default inputs shown in its run name, on the same tree (#212).
- **Orchestrator:** its dollar cap scales with its turn limit (`orchestrator_usd_per_turn`, default 0.025: $2.00 at 40 turns, $6.50 at 130; #216). Orchestrator and verifier sessions are named by repo, wave and plan, such as "claudia-kerman · Wave 3 · Contract integration" (#189).
- **Headless steps:** the retro's upstream judge and price check launch with the headless permission arguments, and a test fails any `claude -p` launch without them (#214).
- **Docs:** README's Script tests section matches `tests/run.sh` and the CI jobs; the glossary defines merge-gate and unmeetable criteria; a tracked `.pyc` file is gone and ignored (#217).

## 0.8.0 (2026-11-15)

Headless steps that never hang on a prompt, exception gates for criteria no worker can meet, project boards for plugin issues, and setup and end-gate fixes.

- **Headless steps:** every headless `claude -p` step (orchestrator, workers, verifier, retro preparer) launches through one helper in `--permission-mode dontAsk` with its allowlist, so a tool outside the list is denied at once instead of waiting on a prompt, even under a `claude` wrapper with hooks (the cmux shim). The exit record counts `permission_denials`. The retro preparer's allowlist covers its read-only commands (#187).
- **Unmeetable criteria:** a worker may list a criterion no worker can meet. If the verifier agrees, the ticket goes to an exception gate instead of using another attempt: `split --human` or `--ticket`, `rewrite --as`, `drop-criterion --why`, or `retry`. After a change, a fresh verifier judges the same commit (#186).
- **Project boards:** one helper, `tracker.sh new-issue`, opens every plugin issue. With `tracker.board` set (setup reads it from the tracker doc), Human checks, findings, rework, plan and split tickets go on the project with the source ticket's Area. A board failure leaves the issue created and the next sweep adds it (#146).
- **`worktree_setup`:** a `worktree_setup_timeout` kills a hung setup command and its process group, failing the attempt with `setup timeout` (#181). At the end gate, a setup failure is recorded as a decision you can retry (#182).
- **Orchestrator exits:** `run-ticket.sh`'s exit hook records an unclean orchestrator exit itself, once, whether or not `wave.sh wait` is running (#184).
- **Main-checkout guard:** `main_checkout_runtime` lists folders sessions may write in the main checkout (this repo lists `.claude/orchestrator/`); `..` and symlinks can't escape them (#191).
- **Fixes:** `split-human-check` and `to-plan.sh graph` read criteria under the triage template's `**Acceptance criteria:**` label as well as the heading (#202). An unpark message says "merge batch" (#183). `state-file.md` and `scripts/README.md` keep one entry per line, with a test, so parallel tickets stop conflicting (#207).

## 0.7.1 (2026-11-14)

Fixes from riley's run p266-1114, and CI work: faster tests, flaky-test handling, smarter red merge gates and cheaper worker CI.

- **Fixes from riley's run:** a review gate is recorded however large the run state is; it was passed to jq as one argument, which Linux refuses over 128 KiB. `gate.sh sync` records a gate whose issue is already open without opening another (#203). `findings.sh pending` and `mark` skip a finding with no `blocks` list instead of failing for every finding (#204). An urgent ticket is dispatched when nothing else is in flight (#205), and reconcile no longer records it merged as soon as it is dispatched (#206).
- **Red merge gate:** reruns the failed jobs and runs the base. A rerun that passes merges and files a flaky finding; a base that fails the same tests parks the run (`base-red`, `wave.sh unpark-base`); only new failures cost an attempt. Each gate logs its CI wait (#195).
- **Worker CI:** each check says whether workers can run it (`runs_locally`: `always`, `mac`, `never`). A worker gets CI green on its branch for a check it can't run, and the merge gate reuses that run when the merged tree is the same (#194). The workflow has a `macos` input, so a worker's branch run can be Linux only (#197).
- **Costs and limits:** the retro and run summary show what the merge gates cost: gates per merged ticket, CI minutes, reds by cause, and time waiting on the Artisan (#199). A `merge_gate_minutes_limit` (default 6) adds a line to the plan approval and the retro when gates run over it (#200). Setup offers a read-only CI checklist, with each item's trade-off in `references/ci.md` (#196).
- **Tests:** settable poll intervals make the script tests 37% faster (CI Linux 6.3 to 3.2 minutes; #169). `tests/run.sh --rerun-failed` reports a test that passes on rerun as `FLAKY`, and `tests/quarantine.txt` lists tests that can't fail the suite while their issue is open (#198). The macOS deadline test no longer races a whole-second clock, and a deadline never fires early (#190).

## 0.7.0 (2026-11-14)

Fixes from riley's run on 0.5.0, merge batches, faster CI, and Human check and gate follow-ups.

- **Never fails silently:** an orchestrator that exits leaving tickets without a verdict (non-zero exit, max turns, budget, deadline, unmerged) queues an `orchestrator-exit` decision, wakes the chat and pushes a notification naming the cause; status never says launch (#171).
- **Criteria:** taken from the triage Agent Brief comment when the body has none, with the source recorded; a plan with a ticket that has no criteria anywhere is not approvable (#172). A criterion only the merge gate can show (PR or CI green) is `"met": "gate"`, checked by the merge gate, and the templates stop writing PR criteria (#174).
- **`worktree_setup`:** a project command (such as `npm ci`) runs in every worker, verifier, hands-on and end-gate worktree; a failure is reason `setup` (#173).
- **CI and the merge gate:** one-turn waits on CI gates and an orchestrator turn budget that scales with tickets and CI gates (#175); a red CI gate is a failed attempt, retried with the failing tests named, and an exception gate only when attempts run out (#176); a run halts only when a whole wave failed and none of it passed verification (#177).
- **Merge batches:** tickets ready together are gated with one CI run and split on red (`merge_batch`, default on; #167), set with `machine-setup.sh merge-batch` (#180); a release commit that only changes version and changelog files over a green commit skips CI (`merge_gate_skip_paths`; #168). Merge batch is in the glossary (#179).
- **Gates:** a slice gate holding a ticket that left the run comes due, or closes as empty (#164); a slice gate holds its outside dependents from plan approval (#170); the end gate's Human checks name their agent ticket (#163); a failed Human check refuses another answer until its rework merges (#165), and `defer-check` and the slice gates honour that (#178).
- **CI:** the macOS job runs as three shards, cutting a run from 10-12.5 to about 6 minutes (#166).

## 0.6.1 (2026-11-14)

Human checks follow-ups and a config fix.

- `plan.sh build` reads a ticket's acceptance criteria from its issue when the draft has none, so Human check flags see every ticket; a draft's own list wins, and an issue that can't be read is named on stderr as unchecked (#160).
- A Human check leaves the run with its dropped or resliced agent ticket: it goes back to needs-triage with a comment naming that ticket, the Impact line names it, the gates no longer list it, and `stranded`/`send-back` handle one left behind (#161).
- `state.sh init` records a planned Human check from the plan graph, so it is one from the first moment of the run; an end-to-end test fails a Human check at the end gate, with and without `--not-bug` (#162).
- `config.sh` outside a git repository, with no `--file`, exits 1 with nothing on stdout instead of printing `{}`; `plan.sh build` uses the defaults there (#159).

## 0.6.0 (2026-11-14)

Human checks: an acceptance criterion only a person can confirm no longer fails an agent's attempts.

- The plan step flags agent criteria that need a person; `split-human-check` moves them into a Human check ticket (ready-for-human) linked to its agent ticket, and an override with a reason keeps one on the agent ticket. Human check is in the glossary (#156).
- A run never dispatches or waits on a Human check. Slice gates list the open ones; answer with `gate.sh check <run> <n|all> pass|fail|later`. The end gate will not approve while one is open, and `defer-check` defers one there (#157).
- The verifier has a third state, "human", for a criterion only a person can verify: the judge passes the ticket on the rest and splits those criteria into one Human check in the run, and a retry worker is told which criteria are not its to meet. A hands-on ticket's verdict names its Human check, which it never waits on (#158).

## 0.5.1 (2026-11-14)

Pilot fixes for a run in progress.

- The run-start hook lets the chat that holds the run carry on with it, whatever it asks; another session's "continue", "carry on", "resume" or "pick up" the run passes as a resume, and a request naming the running run is never filed as a plan issue (#153).
- `sweep.sh repair --dry-run` shows what the repair would change without taking the lock or writing anything, so it runs on a live run (#154).
- A gate closed by hand on the tracker logs one keep decision, the same as "keep all"; tests now pin it (#155).

## 0.5.0 (2026-11-14)

Wave 5: review gates, budgets and guardrail health, steering a running run, and a merge gate that can wait on CI.

- Review gates (#65, #70, #71): a slice gate is a `review-gate` issue with a decisions-first packet; gate actions (approve, redirect, bypass, defer) and the exception gate for a run giving up; risk gates, gate placement, the end gate and PRs to `main`. The 50% context risk gate opens a real review issue (#132); the end gate lists and waits on deferred overrun gates (#131); a deferred gate closed by hand is picked up at the next sync (#117).
- Budget and usage (#72): run budget, the overrun gate, the usage guard and status-line capture. `wave.sh status` only reads, and `park raise` is one write (#120). Model prices for estimates are kept current (#91); a small plan estimate no longer starves workers (#95).
- Steering (#76): add work to a running run, steer a worker, and urgent tickets, which ship through their own end gate and PR. An urgent ticket's end gate packet names the escalation tests it meets (#144); a conflict in `urgent-finish` gets one resolve try, then a decision (#143).
- Areas (#77): a ticket's expected files place it in areas, which set its gates. The plan step asks for expected files (#100) and records `blocked_by` (#113).
- Hands-on tickets (#66), plan approval's ADR and guardrail check (#67), and two chats working through the tracker (#73).
- Retro (#68, #74): lessons into their homes, the satisfaction record, and guardrail health, moves and audits. Guardrails now emit `guardrail-fired`, `guardrail-bypassed`, `gate-decision` (outcome, redirect, areas) and `bug-found`: a bug the Artisan catches at any review gate counts as tighten evidence, the same as a shipped one (#122). The scope floor fires on a worker's scope question (#148); "keep all" logs one decision per gate (#149).
- Host mode (#69): the login-expiry check and moving a run between machines. `move.sh out` is crash-safe (#107) and waits for a running merge gate (#150); a host is detected by `host.json` alone (#108).
- Merge gate on CI (#139): on a CI machine a merge waits for the CI run on that exact commit instead of the local suite; red blocks the ticket, no verdict parks the run. The gate runs detached, so no call outlives the orchestrator's time cap, and a cut-off gate resumes on the same CI run (#142).
- Wave start asks before merging `main` into a run whose base `main` lacks: merge, keep the base's guardrails, or halt (#152).
- Upstream-updates check (#75).
- Fixes: evidence records quote acceptance criteria exactly (#94); setup's checks and PR-boundary guardrail are read (#98); hook commands are escaped (#99) and quote the plugin path, so a path with a space works (#147); conflicted paths with spaces (#101); `gh api` failures surface (#102, #103); the Engineering chat's drain no longer asks the Artisan to type `/compact` (#104); a worker that waits on a background command (#111); a finished worker reported as vanished (#114); a dropped ticket's dependents say why they wait (#116).
- Tests and CI: tests get no `ARTISAN_*` variable from the caller (#121); the fake `gh` handles an empty tracker (#125); every `local` is declared with a value (#127); `state_is_uint` everywhere (#128); duplicated gate tables and filters have one definition (#118); setup cleanups (#133); tests cannot reach the main checkout's scripts or leave processes behind (#137, #145); live tests run with plugin hooks (#105); CI runs on pull requests and on demand (#141). Schema rule for additive state fields (#96).

## 0.4.1 (2026-11-14)

Pilot fix: workers were all counted as crashed, because stream-json events were found by line prefix.

- `run-ticket.sh` finds stream-json events by parsed type, not by the start of the line, so a result event with `type` after other keys is read (#151).
- `sweep.sh repair` and `gate-action.sh repaired` (#151): the repair rebuilds `output.json` from the saved stream and takes back the attempts the miscount failed; `repaired` closes the exception gate the miscount opened as resolved.
- The fake `claude`'s rate-limit reset dates move to 2100, so the usage guard no longer reads the window as already reset.
- This release also carries the work merged to main since 0.4.0 (#116 to #150); its full notes come with 0.5.0.

## 0.4.0 (2026-11-11)

Wave 4: parallel waves, independent verification, worker questions and the context drain.

- Fresh verifier (#57): a separate session judges each result against the ticket's own criteria, posts the evidence on the ticket and adds it to the wave digest.
- Parallel waves (#58): tickets in a wave run side by side and merge one at a time; conflicts go through `/artisan-agent:resolve-conflicts`, and each ticket gets two attempts.
- Context drain (#59): the orchestrator never compacts. Its `PreCompact` blocks compaction and hands off to a fresh orchestrator, which finishes the wave from the state file. The chat gets the run digest back after compacting, on `/resume`, and in a new session. `verify.sh start` is idempotent per attempt (#106).
- Shared findings (#60): workers' findings reach the other workers, and a design question stops the worker and becomes a decision.
- Worker questions (#61): a decision a worker may not make is filed as a question; the ticket waits while the wave carries on, then goes out again with the answer.
- Guardrail levels (team, product, individual) are read at the point of use (#62).
- `/artisan-agent:to-plan` (#63) files plans as `plan` issues.
- `/artisan-agent:setup` for a project (#64), including proving each check can fail.

## 0.3.0 (2026-11-10)

Wave 3: the first two-tier run, the plan step and main-checkout protection.

- Tracer bullet: `/artisan-agent:implement-plan` runs a ticket end to end. The Engineering chat launches a detached orchestrator (`scripts/wave.sh`, `orchestrator.md`), which dispatches a worker, merges `--no-ff` into the run's own integration worktree, closes the ticket and logs each event in the state file. Ticket listings are tables.
- Project config (`templates/config.yml`) and the plan step (`scripts/plan.sh`): one approval with estimates and every setting. Overrides apply to one run only, and a ticket outside the approved set never dispatches.
- Main-checkout protection and the one-run-per-repo lock, with the pre-commit and lock-check fallbacks and `scripts/doc-change.sh` for doc edits.
- The worker skill stops only for an interface another ticket owns; a new seam becomes a decision card.
- The evidence record uses `findings` and `review.remarks`.
- Kept upstream skills are named in full where a built-in shares the name (`mattpocock-skills:code-review`).
- Triage defects fixed; machine setup removes stray installs whose folder is gone and checks for `jq` and `perl`.

## 0.2.0 (2026-11-10)

Wave 2: the parts a run is built from, and the Understand, Specify and Product-chat skills.

- `/artisan-agent:implement`: the worker skill. Builds one ticket test-first at its named seams, turns new seams and judgement-call smells into decision cards, and hands back an evidence record (`references/evidence-record.md`).
- Ticket runner, wait and classify scripts: workers launch detached with budget, turn and deadline caps, always leave an exit record, and are judged by their result text, never the exit code alone.
- Run state file (`references/state-file.md`): versioned, locked, rewritten in one step, with an idempotent sweep and a reconciler that recovers the frontier from git and the tracker.
- Replaced-skill guard: one list generates the `UserPromptExpansion` hook, the `Skill(...)` deny rules and the upstream flag watch.
- `/artisan-agent:triage`: uncontroversial items first, each naming its controversy criterion; every outcome approved; discard, defer with a return condition, misses recorded; the backlog-review prompt.
- `/artisan-agent:grill` and `/artisan-agent:to-spec`: replace `grill-with-docs` and `to-spec`.
- `/artisan-agent:craft`: the front door, proposing a route and naming the next command.
- `/artisan-agent:setup`: machine-level setup (individual home, marketplace auto-update, offered clean-ups).

## 0.1.0 (2026-11-10)

First release: the plugin skeleton.

- `artisan-agent` is served from its own private marketplace, `artisan-agent`, and depends on `mattpocock-skills@claude-plugins-official` (unversioned; compatibility is ensured by the upstream check, not a version range).
- `/artisan-agent:implement-plan` moves in from personal skills. It is Claude-callable, runs any defined set of work including a single ticket, and names skills by their pipeline names.
- `/artisan-agent:debate-me` moves in from personal skills as the Understand-stage skill. It ends with the decision, the trade-offs to manage and what each side conceded.
- Shared references for later skills to cite: `ARTISAN.md`, the job inventory, the decision-record shape and the seven controversy criteria.
- A script test harness for the pipeline's scripts, run on macOS and Linux.
