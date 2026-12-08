| Item | Status | What the files show, or how | Reference |
|---|---|---|---|
| Shard the slow suite | missing | split the slow suite across runners with a matrix and the runner's --shard flag | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#shard` |
| Cache dependencies and browsers | missing | turn on the setup action's cache: and cache the browser directory | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#cache` |
| Cheap checks first, fail fast | missing | put lint and typecheck in a job the test jobs need | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#fail-fast` |
| Cancel superseded runs | missing | add a concurrency group per ref with cancel-in-progress: true | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#cancel-superseded` |
| Skip a tree that already passed | missing | a passing run publishes an artifact named for its tree; a later run looks it up with actions/artifacts?name= | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#skip-passed-trees` |
| Retry in the job, with a quarantine list | missing | retry failed tests once in the job (retries: 0 today), and keep a quarantine list | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#retries-and-quarantine` |
| One gate command | missing | put the gate in one script (like tests/run.sh) and have the workflow call it | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#one-gate-command` |
| No second run on main | missing | a push runs the suite on a tree its pull request passed; look the tree up (see skip a passed tree) | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#no-second-run-on-main` |
| Docs-only changes run nothing | missing | add paths-ignore for docs to the workflow and the same paths to merge_gate_skip_paths | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#docs-only` |
| Per-test timings kept | missing | write a junit or json report and upload it with actions/upload-artifact | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#timings` |
| The merge-gate time limit is recorded | missing | set merge_gate_minutes_limit in .artisan-agent/config.yml (6 by default) | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#merge-gate-limit` |
