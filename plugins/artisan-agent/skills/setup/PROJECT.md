# Project-level setup

How `/artisan-agent:setup` prepares one project. Setup is a skill, not a template repo: it works on new and existing repos, reads what's there, **never overwrites**, lands its changes as **one PR**, and a rerun after that PR merges changes nothing.

Wherever you put something in front of the Artisan, follow `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md`. Every list of tickets, labels, checks or defaults you show is a markdown table.

The script is `${CLAUDE_PLUGIN_ROOT}/skills/setup/scripts/project-setup.sh` (run it with `bash`; `--help`-style usage is at its top). File edits go through `${CLAUDE_PLUGIN_ROOT}/skills/setup/scripts/project_edit.py`, which only ever adds: a missing file, a missing section, a missing line, a missing JSON key or array entry. A value the project already set is kept and reported as `kept:`.

## What a project gets

| Item | Where | Notes |
|---|---|---|
| Plugins enabled, our marketplace registered | `.claude/settings.json` | `enabledPlugins` for `artisan-agent@artisan-agent` and `mattpocock-skills@claude-plugins-official`; `extraKnownMarketplaces.artisan-agent`. Never a project-scope install. |
| `Skill(...)` deny rules | `.claude/settings.json` `permissions.deny` | from `${CLAUDE_PLUGIN_ROOT}/guard/guard.sh deny-json`, so they match the replaced-skill list |
| Automatic compaction for the Run chat | `.claude/settings.json` `env.CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` | `"40"`, read from `chat_context.compact_percent` in the new config. A value the project set is kept. The window (`CLAUDE_CODE_AUTO_COMPACT_WINDOW`) is never written: `env` reaches every session, workers on smaller windows included. See `skills/implement-plan/references/context-drain.md`. |
| Replaced-skill hook (fallback only) | `.claude/settings.json` `hooks`, `.claude/hooks/artisan-agent-block-replaced.sh` | only when `hook-probe` says plugin hooks are `silent`; generated from `guard.sh settings-json` with a self-contained hook script referenced by `"$CLAUDE_PROJECT_DIR"/...` (`${CLAUDE_PLUGIN_ROOT}` doesn't exist outside plugin hooks) |
| Config with every default | `.artisan-agent/config.yml` | a copy of `${CLAUDE_PLUGIN_ROOT}/templates/config.yml`; question 3 fills `agent_standards_repo` only in a new copy. When a standards repo is named, the copy has every default commented out, so only keys the Artisan sets count as the project's and the rest fall through to the standards repo (#568). `.artisan-agent/runs/` and `.artisan-agent/designs/` are added to `.gitignore`. |
| Product and coding standards | `PRODUCT_STANDARDS.md`, `CODING_STANDARDS.md` | created if missing; each gets an `## Always ask` section, seeded from question 2 |
| PR boundaries guardrail | `CODING_STANDARDS.md` `## Guardrails`, line `` - `pr-boundaries`: one PR per <slice\|plan\|ticket\|run> `` | product level (the project's own `CODING_STANDARDS.md`). `end-gate.sh` reads the levels in this order and takes the first that has the line: product; team (the same `## Guardrails` line in `CODING_STANDARDS.md` at the root of the Agent standards repo, `agent_standards_repo` in `.artisan-agent/config.yml`); individual (the same line in `CODING_STANDARDS.md` in the Artisan's individual home, `~/.claude/artisan-agent/`). Question 1 says which level the answer goes to |
| Upstream's setup, when it never ran | `docs/agents/issue-tracker.md`, `triage-labels.md`, `domain.md`; the `## Agent skills` block in `CLAUDE.md` (or `AGENTS.md`) | `project-setup.sh upstream` writes what `/mattpocock-skills:setup-matt-pocock-skills` writes, from that skill's own seed templates in the installed plugin, read live rather than copied into this plugin, and the `## Agent skills` block in the shape its `SKILL.md` gives (ADR 0001); that skill is typed-only, so setup can't call it. It installs `mattpocock-skills@claude-plugins-official` at user scope first when this machine lacks it. A repo where upstream ran is left alone |
| The project's checks | `CODING_STANDARDS.md` `## Checks` and `## Waivers` | only checks proven to fail, with the date and the break used, and each unproven one with its waiver; the worker, verifier and plan step read them through `${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh` (`references/checks.md`) |
| The architecture sketch and CI plan | `.artisan-agent/ci.md` | written by `/artisan-agent:ci` at question 4, in the setup worktree, so it lands in this PR; on a new repo the harness it builds on `artisan/ci-harness` joins this PR too (`apply` and `finish` fast-forward it onto the setup branch) |
| The eleven labels | the tracker, and `docs/agents/triage-labels.md` | upstream's five (the strings the doc maps them to) plus `review-gate`, `plan`, `in-run`, `urgent`, `deferred`, `design` |
| The project's board (#146) | `tracker.board` in `.artisan-agent/config.yml` | learnt from `docs/agents/issue-tracker.md`: a linked GitHub Project (`github.com/users\|orgs/<owner>/projects/<number>`) and the fields a table row says whoever files the issue sets (`scan` prints them on a `board` line). Recorded only when the config has none; a doc without a board records nothing. Then every issue the plugin opens that outlives a run goes on that board with those fields copied from its source ticket (`${CLAUDE_PLUGIN_ROOT}/references/tracker-board.md`) |
| Who the Artisan is; agent tickets carry `needs-triage` | `docs/agents/issue-tracker.md` `## Conventions` | GitHub: `gh api user --jq .login` and the login at setup; local markdown: `git config user.name`, no `gh` call; GitLab: `glab api user` |
| Front-door pointer | `CLAUDE.md` (or `AGENTS.md` if only that exists) | "Start with `/artisan-agent:craft`." |
| Product voice standards | `VOICE_STANDARDS.md` at the repo root; `@VOICE_STANDARDS.md` on the line after the front-door pointer | a copy of `${CLAUDE_PLUGIN_ROOT}/templates/VOICE_STANDARDS.md` (the `voice-default` block and an empty "Your own rules" section), made only when the file is missing and never overwritten. The import is how every session in the repo, upstream skills and plain chats included, sees it. No question: `apply` prints one `tune:` line saying where to tune the voice |
| The capture command (#323) | `capture_command` in `.artisan-agent/config.yml` | how to capture one journey step from a running build; recorded only after `apply` ran it once and it captured a file; read through `${CLAUDE_PLUGIN_ROOT}/scripts/capture.sh` |
| Product design standards | `DESIGN_STANDARDS.md` at the repo root; "A change to a user journey" in `PRODUCT_STANDARDS.md` `## Always ask` | a copy of `${CLAUDE_PLUGIN_ROOT}/templates/DESIGN_STANDARDS.md` (personas, where the design system lives, UX conventions, accessibility floor, Always ask; empty except a marked `design-default` block setting the floor at WCAG 2.2 AA), made only when missing and never overwritten. `scan` prints a `design-doc` line for each art bible, style guide or components folder it finds; offer them in the defaults summary (not a sixth question) and put the accepted paths in the answers as `design_pointers`, which `apply` adds as pointers under "Where the design system lives" when absent. Never imported into `CLAUDE.md` or `AGENTS.md`: it is read at point of use. The journey line is added unless a line there already names a user journey |
| What each ADR governs (#739) | `docs/adr/subjects.json` | only in a project with ADRs in `docs/adr/`. `scan` prints an `adr-subject` line for each ADR with no entry, with a drafted entry: its title and the names and existing paths it quotes. Step 7 shows them for approval; an `adr-subjects unreadable` line means the file is malformed, to fix by hand. `apply` adds the approved ones and never changes an entry the project has. `adr-check.sh govern` reads the file, so a brief names each ADR whose subject the ticket touches, not only the ones it cites |
| Main-checkout protection fallback | the repo's git hooks dir | `${CLAUDE_PLUGIN_ROOT}/guard/install-pre-commit.sh`; local to the clone, not in the PR |

`GLOSSARY.md`, `docs/adr/` and `.out-of-scope/` are created only when needed, by the skills that first need them; setup doesn't create them.

The motivation never goes in the PR: it is committed to the individual home (`motivations/<repo>.md`, private, one per product identified by its `origin`).

## Steps

1. **Machine first.** If `scan` says `individual-home missing`, do the machine-level part (`SKILL.md`) first.
2. **Scan:** `bash "$ps" scan` (`ps` as in step 9). Note what's present, the tracker, the board (a `board` line: owner/number and the fields set at filing), the candidate `check` lines and whether a motivation is recorded. When the tracker doc plainly describes a board that `scan` printed no `board` line for (or got wrong), read it yourself and put it in the answers as `tracker_board`; show it in the defaults summary (step 7) either way.
3. **Open the setup worktree,** so everything after this lands in the one PR: `wt=$(bash "$ps" begin)` (branch `artisan-agent/setup` in `<repo>-wt/artisan-agent-setup`). `begin` refuses while an earlier setup PR is still open: merge or close it, then rerun. When `scan` said `upstream missing`, carry out upstream's setup there; don't stop and send the Artisan elsewhere. Say in one line which tracker it records (the origin's host, GitHub or GitLab, else local markdown) and run `bash "$ps" upstream "$wt"`, adding `--tracker github|gitlab|local` when the Artisan names another. It installs `mattpocock-skills` at user scope if this machine lacks it (a `changed: installed` line), then adds only the missing upstream files.
4. **Ask the five questions** (below), conversationally, one at a time, each with your recommendation. Nothing else is a question.
5. **Prove each chosen check fails** before anything trusts it (below).
   **Then prove the test selection (#848)**, once the suite check is proven. `scan` prints `selection` lines for what is still missing, so a rerun on a set-up project offers only those: `selected-tests-command` (with a `draft` made from the recorded suite, or none: the pipeline never guesses a runner), `test-results`, `area-risk` (per area, `recorded` or a `draft`) and `tests-input` (the gate workflow). Skip each one recorded.
   - **`selected_tests_command`.** Show the draft (`{tests}` takes the shell-quoted test files, else they are appended; this repo's is `bash plugins/artisan-agent/tests/run.sh --files {tests}`). Pick two test files and a break that fails one test file, using `$TEST_FILE` (the file the break is run for), then `bash "$ps" prove-selection [--prepare CMD] --test A --other B --break "<edit of $TEST_FILE>" -- <command>`. It proves two things in a throwaway worktree: a broken test inside a selection fails the command, and a selection of one test passes while another test is broken, so it ran only that test. Outcomes: `proven` (0), `cannot-fail` (1), `already-failing` (3), `no-break` (4), `prepare-failed` (5) and `over-selects` (6): the command runs more than it was given, such as the whole suite for one test. Never record `over-selects`; ask for another command.
   - **`test_results`.** Ask where the full suite writes JUnit XML. `bash "$ps" prove-results [--prepare CMD] --test A --results '<glob>' --break "<edit>" -- <suite command>` breaks a test, runs the suite, and reads the files: the broken test must show as failed, under its file. Outcomes add `no-results` (7: nothing readable, or no failure shown) and `unattributed` (8: a failure with no file, so shadow mode can't compare).
   - **Risk floors.** Show each `area-risk ... draft` line (low for docs and content, high for billing, auth, security, migrations and deploys, else medium) in a table for approval. Only approved ones go in `risk_floors`.
   - **The `tests` input.** A `tests-input ... missing` line means the gate workflow takes no `tests` input, so the merge gate always runs the full suite. Offer the change (`tests_input: true`); `apply` adds an optional input to `workflow_dispatch`, and the workflow's test step still has to run the selection when it is not empty. `manual` means the workflow isn't one `apply` edits: say what to add by hand.
6. **Probe the hook:** `bash "$ps" hook-probe`. `fires` means plugin hooks work here and no hook goes in project settings; `silent` sets `hook_fallback`. It runs one headless `claude -p` capped at `--max-turns 1 --max-budget-usd 0.05` with stream-json hook events; the guard redirects, so the run costs a model turn, and `fires` means a `UserPromptExpansion` hook event carried the redirect's `additionalContext`.
7. **Show one defaults summary**, a single table: every setting from `${CLAUDE_PLUGIN_ROOT}/scripts/config.sh defaults` with its value, plus the items in the table above that need no answer. Under it, the checks as `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh" json --dir "$wt"` reads them, one table: each check, proven (with its break) or unproven (with why), and its waiver; and the drift line `ci.sh plan` printed at question 4 (the Agent standards repo moved since the starter workflow was copied), or "no drift" when it printed none. The Artisan may change any of them, but this is not a sixth question; don't ask item by item. When `scan` printed `adr-subject` lines, show their drafts under it in a second table (ADR, title, drafted terms and paths) for the Artisan to approve, edit or drop; only what they approve goes in the answers as `adr_subjects`.
8. **Approve changes outside the repo.** With the answers file written (below), run `bash "$ps" outside show . answers.json`. It reads, and changes nothing. Show what it prints, one table per part:
   - `repo`: on a folder with no remote (`no-remote`), the `create-repo` change offers a repo in the team's organization (`team_org` in the answers), private unless `team_defaults.visibility` says `public`. On a repo outside the organization (`outside-org`), show `transfer_command` as it is, for the Artisan to run if they choose. Setup never runs it.
   - `changes`: the default-branch `ruleset` (PR required, the gate workflow's blocking jobs as required checks, force-push and deletion blocked, `team_defaults.required_approvals` approvals, 0 when unset), current against wanted; and `pr-settings`, only the team PR defaults that differ (merge commits allowed, delete branch on merge, auto-merge off).
   - `secrets`: each secret the workflows read, with the command that sets it ("Secrets" below).
   - `flags`: each workflow job that runs fork pull requests on a self-hosted runner, deploys on one, or deploys with no environment or one with no protection rule. Say what each needs; setup changes no workflow.

   The Artisan approves each change by its id. Put the approved ids in the answers as `outside_approved`, then run `bash "$ps" outside apply . answers.json`: it applies exactly those, through `${CLAUDE_PLUGIN_ROOT}/scripts/ci-provider.sh`, and prints `not applied:` for the rest. With none approved, nothing outside the repo changes. After `create-repo`, run `outside show` again for the new repo's ruleset and PR settings.
9. **Write the answers file** (below), then:
   ```bash
   ps="${CLAUDE_PLUGIN_ROOT}/skills/setup/scripts/project-setup.sh"
   bash "$ps" apply "$wt" answers.json   # takes in the CI harness branch; proves each check again; records only the proven ones
   bash "$ps" labels "$wt"         # GitHub only; creates just the missing labels
   bash "$ps" pre-commit
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh" unrecorded-jobs --dir "$wt"   # 16: no gate workflow
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh" unwaived --dir "$wt"
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checks.sh" unrunnable --dir "$wt"
   bash "$ps" finish "$wt"         # push and open the PR, or "unchanged" and clean up
   ```
   `unrecorded-jobs` names each gate-workflow job that can block a merge and runs no recorded check, `unwaived` each unproven check with no waiver line, `unrunnable` each check this machine can't run on a project with no gate workflow, with its three fixes: record a gate workflow, record the check as unproven with a waiver, or declare the capability on a machine (never `ci`). All three only name: put every line they print in the step 10 report (`references/checks.md`). If the motivation was answered: `printf '%s' "<their words>" | bash "$ps" motivation set`. If question 1 chose the individual level: ``bash "$ps" individual Guardrails '- `pr-boundaries`: one PR per <choice> (set at setup).'``.
10. **Report** in one table: what was created (upstream's files among them, when `upstream` ran), what was kept (`kept:` lines, such as a plugin the project disabled on purpose, or a foreign pre-commit hook), which checks were proven, which are unproven with their waivers and which were not trusted, the outside changes applied and not applied, the flagged jobs, the secrets still to set ("Secrets" below), the PR link, and where the motivation went. Under the table, give `apply`'s `tune:` line as it is: the one line saying where to tune the voice.

## Secrets

The secrets the project's CI needs. List each one that applies, with the command that sets it. The Artisan runs the command and types the value at its prompt; setup never asks for, reads, prints or writes a secret's value.

| Secret | Needed when | Command |
|---|---|---|
| `PROJECT_TOKEN` | the config names a board (`tracker.board`) and a scheduled check files tickets: the job's `GITHUB_TOKEN` can't write a user or organization Project | `gh secret set PROJECT_TOKEN --repo <owner>/<name>`, with a classic personal access token that has the `project` scope, plus `repo` for a private repository |

Without it a scheduled check still files its `needs-triage` ticket, and the run's step summary says the ticket isn't on the board.

`schedule-check` writes the board into the workflow. After adding or changing `tracker.board`, delete the scheduled check's workflow and set it up again.

## The five questions

Ask exactly these five. Recommend an answer for each (ARTISAN.md rule 2).

1. **How are PRs cut: per slice, per plan, per ticket, or one per run (the integration branch as one PR to `main`)?** Recommend per slice. Then ask at what level it holds: product (this repo, in the PR), individual (every project of theirs, committed to the individual home) or team (the team guardrails repo: draft the line and tell the Artisan to land it there by PR; setup never edits another repo).
2. **What should always come back to you?** Seeds the `## Always ask` sections: product taste goes to `PRODUCT_STANDARDS.md`, engineering taste to `CODING_STANDARDS.md`. Offer examples from the project (pricing, schema changes, new dependencies, public APIs).
3. **Which Agent standards repo does the team use?** `owner/name`, or none (the default: the plugin's neutral starter catalogue). It holds the team's check picks, which `/artisan-agent:ci` plans from at question 4. Once it's answered, write the answers so far and run `bash "$ps" apply "$wt" answers.json` once: it records the repo as `agent_standards_repo` in the worktree's config, where the CI skill reads it. `apply` adds only what is missing, so running it again at step 9 is safe.
4. **What CI does the project need?** Hand off to `/artisan-agent:ci` inline: call it with the Skill tool and run it in the setup worktree (`cd "$wt"`). It corrects the architecture sketch, gets the CI plan approved (one row per check, waivers and unproven checks as rows of their own, the drift line first when there is one), and then, on a new repo, builds the harness on `artisan/ci-harness`, proves each check and records it, or, on a repo with its own CI, lists recommendations. Skip its `ci.sh pr`: setup's PR carries the branch, and `apply` takes it in. Keep the drift line it printed for the defaults summary (step 7). On a repo with its own CI, the CI skill records none of the checks the repo already runs, so also show the `check` lines from `scan` as a table (command, where it was found), recommending which to keep. Each one chosen is then proven to fail. For each, also ask **what it needs** (`needs`): nothing (the default; recommend it unless the check can't run on every machine), or capability names such as `macos`, `linux`, `windows`, `docker`, `gpu`, `unity` or `ksp`, or `ci` for a check only CI runs (such as a long browser suite). Put them in the check's answer as `needs`, a list; they end its `## Checks` line as `(needs: a, b)`, and a worker on a machine lacking one runs that check on CI on its branch (`references/checks.md`, "A worker's CI run"). When the repo has workflows in `.github/workflows`, also ask, within this question, which one is the **gate workflow**: the one a machine whose merge gate runs on CI (`machine-setup.sh merge-gate`) dispatches after each merge instead of running the suite itself. Recording one also puts the gate on CI on every machine left at `auto` (#544). Recommend the workflow that runs the full suite; it needs a `workflow_dispatch` trigger, and `apply` refuses one without it, naming it. For a worker's branch run to be reused as the merge gate's run, the workflow also needs a `run-name` that shows, as `key=value`, the dispatch inputs that decide which jobs run; without it every merge is gated (`references/checks.md`, "The gate workflow's run name carries its inputs"). Say so when the chosen workflow has none. Put its file name in the answers as `ci_gate_workflow`; it is recorded as `ci_gate.workflow` in `.artisan-agent/config.yml` (added to a config that has none; a different one already there is kept).
   Also within this question, once the checks are chosen and proven, print the **CI checklist** (`${CLAUDE_PLUGIN_ROOT}/references/ci.md`): `bash "${CLAUDE_PLUGIN_ROOT}/skills/setup/scripts/ci-checklist.sh" <repo>` reads the workflows, test configs and config and prints a table, each item present, missing or n/a, with a one-line how-to and its reference entry (sharding, caching, fail-fast, cancelling superseded runs, skipping a passed tree, retries with a quarantine list, one gate command, no second run on main, docs-only changes, per-test timings, the merge-gate time limit). Show it as it is, say which missing items you'd do first, and stop: it changes nothing. Only when the Artisan names items, file each as a `needs-triage` ticket in the project's own tracker, in the conventions of `docs/agents/issue-tracker.md`; with no answer, file nothing. It is not a sixth question.
   Also within this question, ask for the **capture command**: how the design stage and build capture one step of a user journey from a running build. `scan` prints a `capture-command` line: `recorded` means one is in the config already, so skip it; `proposed` gives the project type (`web` from a Playwright config, `cli` from a `package.json` `bin` or a `Cargo.toml`) and a command to recommend; with no line (a game, say), ask for the command that drives its e2e harness. The command runs in the repo root with `ARTISAN_CAPTURE_STEP` and `ARTISAN_CAPTURE_DIR` set. A screenshot command writes its file into that folder (a Playwright spec calling ``page.screenshot({ path: `${process.env.ARTISAN_CAPTURE_DIR}/${process.env.ARTISAN_CAPTURE_STEP}.png` })``); a CLI command just prints, and its output becomes a transcript. Prove it before recording it, as with the checks: `bash "$ps" prove-capture '<command>'` runs it once into a throwaway folder and prints `proven<TAB><file>` (show the Artisan that file: Read an image, print a transcript) or `failed<TAB><why>`. Put the proven command in the answers as `capture_command`; `apply` proves it again and records it only if it captured something (otherwise it prints `not recorded: capture_command failed: <why>`, and you tell the Artisan why). A different one already recorded is kept. Other scripts capture a step with `${CLAUDE_PLUGIN_ROOT}/scripts/capture.sh <step> <folder>`, never the command itself.
   Also within this question, when `scan` prints a `node-setup` line (it found `package-lock.json`, `pnpm-lock.yaml` or `yarn.lock`), offer its command as the project's **worktree setup**: a shell command run once in every new worker, verifier, hands-on and end-gate worktree, with `ARTISAN_MAIN` set to the main checkout, because a worktree is a bare checkout without `node_modules`. Recommend it for a Node project. Put the command in the answers as `worktree_setup`; it is recorded as `worktree_setup` in `.artisan-agent/config.yml` (a different one already there is kept; none means nothing runs). An alternative that reuses the main checkout's install: `ln -s "$ARTISAN_MAIN/node_modules" node_modules`.
5. **Why does this product matter to you?** In their own words. Say it stays private in their individual home and never goes in the PR, and that skipping is fine. Skip the question entirely when `scan` says `motivation recorded`; a skip never blocks setup, and a skipped answer is simply asked again on a later run.

## Proving a check fails

```bash
bash "$ps" prove-check [--prepare "npm ci"] --break "<shell edit>" -- <check command>
```

It makes a throwaway detached worktree, runs the check (it must pass first), runs the break, and runs the check again. Pick a break that the check exists to catch, in the code the check covers. Never edit the check's own definition (the `Makefile` target, the `package.json` script, the CI file, the linter's config): a check that fails because its command was rewritten proves nothing. The live run of this skill did exactly that once for `make lint` (defined as `true`), caught it, and re-proved it honestly as `cannot-fail`.

| Check kind | Deliberate break |
|---|---|
| tests | flip the expected value in one existing assertion |
| typecheck | assign a string to a number-typed variable in a file the typecheck covers |
| lint | add an unused variable, or whatever rule the config enforces |
| CI | break what the CI job runs, by the same rules |

| Outcome (first column, exit status) | Meaning | What to do |
|---|---|---|
| `proven` (0) | failed after the break | add it to `checks` with the break command and a one-line description |
| `cannot-fail` (1) | still passed after the break | report it to the Artisan as **not trusted** (for example, a typecheck over an empty program); leave it out of `checks` |
| `already-failing` (3) | failed before any break | report it; it can't be proven until it passes |
| `no-break` (4) | the break changed no file | pick a real break and retry |
| `prepare-failed` (5) | `--prepare` failed | fix the preparation (dependencies) and retry |

The worktree is removed afterwards whatever happens; the main checkout is never touched.

## Answers file

```json
{
  "pr_boundary": "slice",
  "pr_level": "product",
  "always_ask": { "product": ["Pricing changes"], "coding": ["New dependencies"] },
  "team_repo": "",
  "checks": [{ "command": "npm test",
               "break_cmd": "sed -i.bak 's/toBe(3)/toBe(4)/' cart.test.ts && rm cart.test.ts.bak",
               "break": "flipped the expected total in cart.test.ts",
               "prepare": "npm ci", "needs": [] }],
  "hook_fallback": false,
  "ci_gate_workflow": "ci.yml",
  "worktree_setup": "npm ci --prefer-offline",
  "capture_command": "npx playwright test --grep \"$ARTISAN_CAPTURE_STEP\"",
  "design_pointers": ["docs/ART_BIBLE.md"],
  "adr_subjects": { "0001": { "terms": ["run lock", "run-lock.sh"], "paths": ["scripts/run-lock.sh"] } },
  "tracker_board": { "owner": "your-login", "number": 1, "fields_at_filing": ["Area"] },
  "team_org": "acme",
  "team_defaults": { "visibility": "private", "required_approvals": 0 },
  "outside_approved": ["ruleset", "pr-settings"],
  "selected_tests_command": "bash tests/run.sh --files {tests}",
  "selection_proof": { "test": "tests/a.test.sh", "other": "tests/b.test.sh", "break_cmd": "echo 'test_x() { false; }' >>\"$TEST_FILE\"", "prepare": "" },
  "test_results": "reports/junit/*.xml",
  "results_proof": { "suite": "npm test", "test": "tests/a.test.sh", "break_cmd": "...", "prepare": "" },
  "risk_floors": { "billing": "high" },
  "tests_input": true
}
```

Every key is optional. `apply` proves the capture command again by running it once, and each check again with its `break_cmd` (and `prepare`) before recording it, so a check is never recorded on the agent's say-so; an entry without `break_cmd`, or one that isn't `proven`, is reported and left out. `pr_boundary` is written to the PR only when `pr_level` is `product`. `tracker_board` is needed only when `scan`'s `board` line is missing or wrong: without it, `apply` records the board the tracker doc describes, or none. `team_org`, `team_defaults` and `outside_approved` are read only by `outside`; an id missing from `outside_approved` is never applied. `apply` proves `selected_tests_command` (with `selection_proof`) and `test_results` (with `results_proof`; its `suite` defaults to the recorded suite) again before recording either, and only when the config has none: a different one already there is kept. `risk_floors` adds `risk:` to the named areas that exist and have none, and `tests_input` adds the input to the recorded gate workflow. The motivation is never in this file.

## Rerun

A rerun reads what's there: questions whose answers are already recorded aren't asked again (the motivation, an existing `pr-boundaries` line), `apply` adds nothing that's present, `labels` creates nothing that exists, the pre-commit hook is left as it is, and `finish` sees no new commit, removes its worktree and branch, and reports `unchanged`. A check line is matched by its command, so re-proving a check doesn't add it twice. `apply` also rewrites the old keys a project still carries (`migrate`, #561): `team_guardrails_repo` becomes `agent_standards_repo`, a `runs_locally:` on a check line becomes its `needs:`, and `ci_gate.fallback_host` is removed from the config and recorded as this machine's `suite_host` when it names none (it says `kept:` when it does). With an Agent standards repo named, `migrate` also removes the top-level keys whose value equals the plugin default, since they would mask the standards repo's value (#568); the removal is a commit in the PR to accept or revert. Until a rerun, the old keys read as before.

## Tests

`${CLAUDE_PLUGIN_ROOT}/tests/project-setup.test.sh` runs only against throwaway repos under the test's scratch directory, with a local bare repo as `origin`, a stub `gh` (`GH_BIN`) that records label and PR calls, a stub `claude` (`ARTISAN_CLAUDE_BIN`), a fake `HOME`/`CLAUDE_CONFIG_DIR` and a fake installed `mattpocock-skills` holding upstream's seed templates. It covers a fresh repo (one PR, every item, main checkout untouched), an existing repo with its own standards and settings (the diff only adds lines), a rerun after merging (no change, no tracker call), an open setup PR, upstream's setup carried out in setup's PR (the tracker from the remote, the plugin installed when missing, a repo where it ran left alone, `apply` refusing until it has run), the CI skill's harness branch taken into setup's PR, deny rules equal to the replaced-skill list, the eleven labels including a renamed upstream one, the hook fallback (the generated project hook blocks a replaced skill), the hook probe, the motivation (individual home only, asked once, skippable), an individual-level guardrail, recorded checks, `prove-check`'s outcomes, the pre-commit hook, a local-markdown tracker, check discovery, the product voice file and its import (seeded on a fresh repo; on a rerun, added only when missing, an edited file never overwritten), and the drafted ADR subjects (one per ADR with no entry, written only when approved, no step without `docs/adr/`). `${CLAUDE_PLUGIN_ROOT}/tests/setup-selection.test.sh` covers `prove-selection`, `prove-results` and the `selection` scan lines; `run-files.test.sh` covers `tests/run.sh --files`; `project-setup.test.sh` covers what `apply` records. `${CLAUDE_PLUGIN_ROOT}/tests/voice-default.test.sh` checks the template: the resolution order, the marked versioned block, the empty own-rules section, the unslop credit and the cap.

`${CLAUDE_PLUGIN_ROOT}/tests/outside-changes.test.sh` covers the changes outside the repo with a fake `gh`: nothing applied without an approval in the answers, the transfer printed and never run, the ruleset and PR settings applied through the adapter, secrets listed with no value handled, and the runner flags.

`${CLAUDE_PLUGIN_ROOT}/tests/ci-checklist.test.sh` covers the CI checklist on fixtures under `tests/fixtures/ci-checklist/`: a riley-like repo (every item missing), a claudia-like one (every item present), a repo with no workflow (every item n/a), the partial cases, and that nothing in the repo changes.
