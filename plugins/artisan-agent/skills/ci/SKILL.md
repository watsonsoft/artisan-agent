---
name: ci
description: CI planning skill. Scans the repo's build files, workflows, Dockerfiles, deploy configs and journeys, reads its personas, ADRs and README, shows one architecture sketch (a row per component with its stack, the I/O it owns, the user journeys it serves and its deploy target, blank where nothing states it), lets the Artisan correct it once, and keeps it in .artisan-agent/ci.md, then proposes the CI plan, one row per check, for approval; a rerun shows what the repo changed since. Use when project setup hands off to it, when the Artisan says "set up CI", "plan CI", "show the architecture sketch" or runs /artisan-agent:ci, or after a yes to the CI question at craft.
---

Wherever you put something in front of the Artisan, follow `${CLAUDE_PLUGIN_ROOT}/ARTISAN.md`. Use the glossary's words: architecture sketch, component, user journey, persona.

Project setup hands off to this skill after the setup questions. Run alone (a rerun, or after a yes to the CI question at craft), it starts at the same step.

The script is `${CLAUDE_PLUGIN_ROOT}/skills/ci/scripts/ci-sketch.sh`; run it with `bash` from the repo root. Each row is `{component, path, stack, io, journeys, deploy}`. The `path` is the component's folder and is how a rerun matches a row, so the Artisan corrects the other cells and leaves the path alone.

## Correct the architecture sketch

1. **Scan.** Run `ci-sketch.sh scan`. It reads build files (`package.json`, `go.mod`, `Cargo.toml`, `pyproject.toml`, `pom.xml`, Gradle, Gemfile and others), Dockerfiles, `docker-compose` images, deploy configs (`vercel.json`, `fly.toml` and others), workflow deploy commands and the journeys in `docs/journeys/`. A cell is filled only when one of those files states it. Repo-wide facts (workflows, compose, journeys) go to a component only when the repo has one component, or, for a journey, when its file names the component.
2. **Rerun only: show what changed.** When `.artisan-agent/ci.md` already holds a sketch, run `ci-sketch.sh diff` first. It prints JSON: `added` components, `removed` ones and `changed` cells (`path`, `column`, the `recorded` value and the `scanned` one), all measured against the scan taken when the sketch was last written, so the Artisan's corrections stand unless the repo itself changed. Show those changes above the table. Start the table from `ci-sketch.sh read`, with the changes applied.
3. **Read the personas, ADRs and README.** The script doesn't parse prose, so read these yourself: the personas in `DESIGN_STANDARDS.md` (product, team and individual, as `${CLAUDE_PLUGIN_ROOT}/scripts/guardrails.sh design` lists them), every ADR in `docs/adr/` and the repo's `README.md`. Fill a blank cell only where one of them states it outright for that component, such as an ADR saying the API deploys to Cloud Run, or the README saying the worker owns the Kafka topic. Name the source in the cell when you show it (`Cloud Run (ADR 0004)`). Leave a scanned cell as the scan gave it, and leave a blank blank when the text only hints, or when you'd be reading it from the code: a guess would look like a fact.
4. **Show the sketch.** One table, a row per component: Component, Path, Stack, I/O it owns, User journeys, Deploy target. Every cell nothing stated stays blank for the Artisan. A repo with no rows gets an empty table for the Artisan to fill.
5. **The Artisan corrects it once.** Take their corrections in one round: fill blanks, fix cells, add or remove rows. Ask about nothing they left alone.
6. **Write it.** Drop the source names you added in step 3, then pipe the corrected rows, as a JSON array, to `ci-sketch.sh write`. It writes the sketch section of `.artisan-agent/ci.md`, keeps every other section of that file, and records the current scan for the next rerun's diff. Check it with `ci-sketch.sh read`. The file is committed with the setup PR, or with this skill's own PR when run alone.

Then go on to the plan.

## Approve the CI plan

The script is `${CLAUDE_PLUGIN_ROOT}/skills/ci/scripts/ci.sh`; run it with `bash` from the repo root.

1. **Plan.** Run `ci.sh plan`. From the recorded sketch it plans one row per check: unit tests for every component, integration tests where it owns I/O, e2e tests where it serves a user journey, and each check category, from the Agent standards repo's picks or the starter catalogue (`${CLAUDE_PLUGIN_ROOT}/templates/ci/starter-standards.md`). It writes the `## CI plan` section of `.artisan-agent/ci.md` and prints the plan as JSON. A standards repo or pick line it can't read stops it: show the error rather than planning without the team's picks.
2. **Show the plan.** When `drift` isn't empty, put that line first. Then one table with the rows as written: component, category, tool, the strongest alternative and why it lost, `needs`, how it's proven, gate or scheduled, and where the pick comes from. Waivers and unproven checks are rows of their own, so keep every one. A row with no tool has no pick anywhere: say so and ask which to use. A waiver skips checks only when it names the category as the table writes it (`e2e tests`, or `dependency audit at the gate`); point out one that reads like a skip but left its rows in.
3. **Show the drafted picks.** When `drafts` isn't empty, list those lines as picks the team hasn't made, for the Artisan to add to the standards repo's `## Check tools`. Don't write to that repo yourself.
4. **Wait for approval.** Nothing is built, installed or filed until the Artisan approves the plan. A change they ask for goes into the table in `.artisan-agent/ci.md`, or into the sketch, a waiver or the team's picks followed by `ci.sh plan` again, which rewrites the table.

## Build or pick recommendations

What follows depends on the repo, after the Artisan approves the plan.

- **A repo with its own CI** (a workflow file or a recorded check) gets recommendations. Run `ci.sh recommend`. It lists each planned check the repo's CI doesn't run, numbered, in the `## Recommendations` section of `.artisan-agent/ci.md`, and prints `{existing, recommendations, unpicked}`. It changes no workflow file. Show the table, and the `unpicked` rows (checks with no tool) as a line under it. The Artisan names which to file, by number. File those with `ci.sh file N...` (add `--tracker-repo OWNER/NAME` when the tracker isn't the clone's remote, and `--label` to replace `ready-for-agent`); it files through `tracker.sh`, so the project's board convention applies, and records each ticket number beside its row. Nothing is filed without a named number, and a rerun of `ci.sh recommend` keeps the tickets already filed. Exit 4 means the repo has no CI of its own: that is the build path, which this skill doesn't have yet.
- **A new repo** is the build path. This skill doesn't build it yet: tell the Artisan the plan is recorded in `.artisan-agent/ci.md` and stop.
