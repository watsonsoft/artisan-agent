# The pipeline reaches CI only through a provider seam

The merge gate, a worker's CI run and `/artisan-agent:ci` talk to CI only through one provider dispatcher, with one adapter per CI provider. GitHub Actions is the first adapter. The contract has three parts:

- **Required of every provider (run operations):** start a run on a ref with parameters and return a handle; read a run as green, red or no verdict, and whether it has started; cancel; list failed jobs; read a log; list recent runs with SHA, result and timestamps; read a run's parameters.
- **Optional provider features, each with the gate's current safe path as its fallback:** rerun only the failed work, a structured test report, infrastructure and runner-shortage signals, an API budget.
- **Setup operations, for the CI skill:** detect the provider, install a starter, set up scheduled checks, run the CI checklist's items, apply rulesets and repo settings.

GitHub-only details stay inside the GitHub adapter: annotations, step names, inputs read from the run name, the attempt counter and the `ci/*` branch lookup.

The merge gate had been written against GitHub Actions throughout, so teams on Jenkins or GitLab CI could not use it. Research against both found they can meet the required core, and both do better than GitHub on run handles, run parameters and failure reasons (#510, #516). Decided on #517, map #508, spec #538.

## Considered Options

- **Keep GitHub calls throughout the gate (status quo):** least work, but every other provider means rewriting the gate.
- **A seam for the merge gate only:** smaller, but the CI skill's setup work would stay GitHub-shaped, so a new provider would need changes in two places.
- **One adapter per provider, with run and setup operations and a shared contract test suite (chosen):** a new provider is one adapter plus one starter folder in the Agent standards repo, proven by the same tests.

## Consequences

- A provider missing a provider feature gives slower or blunter verdicts, never wrong ones.
- The config names the provider (`ci_gate.provider`), and a project with none is read as `github-actions`.
