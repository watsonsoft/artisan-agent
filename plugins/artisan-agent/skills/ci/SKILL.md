---
name: ci
description: CI planning skill. Scans the repo's build files, workflows, Dockerfiles, deploy configs and journeys, reads its personas, ADRs and README, shows one architecture sketch (a row per component with its stack, the I/O it owns, the user journeys it serves and its deploy target, blank where nothing states it), lets the Artisan correct it once, and keeps it in .artisan-agent/ci.md; a rerun shows what the repo changed since. Use when project setup hands off to it, when the Artisan says "set up CI", "plan CI", "show the architecture sketch" or runs /artisan-agent:ci, or after a yes to the CI question at craft.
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

The next journey step is Approve the CI plan. This skill doesn't build it yet: after writing the sketch, tell the Artisan it is recorded in `.artisan-agent/ci.md` and stop.
