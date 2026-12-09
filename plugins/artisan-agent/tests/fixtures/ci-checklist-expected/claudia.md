| Item | Status | What the files show, or how | Reference |
|---|---|---|---|
| Shard the slow suite | present | a shard matrix or --shard is in use | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#shard` |
| Cache dependencies and browsers | present | a cache step or a setup action's cache: is set | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#cache` |
| Cheap checks first, fail fast | present | a job needs an earlier job, or the runner stops at the first failures | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#fail-fast` |
| Cancel superseded runs | present | concurrency cancels in-progress runs | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#cancel-superseded` |
| Skip a tree that already passed | present | looks up an artifact by name through the API | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#skip-passed-trees` |
| Retry in the job, with a quarantine list | present | retries and a quarantine list are both set | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#retries-and-quarantine` |
| One gate command | present | the workflow runs a script in the repo or a recorded check, the command a person runs | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#one-gate-command` |
| No second run on main | present | the push run can skip a tree that passed (artifact lookup) | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#no-second-run-on-main` |
| Docs-only changes run nothing | present | a workflow path filter and merge_gate_skip_paths are both set | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#docs-only` |
| Per-test timings kept | present | a report with durations is uploaded as an artifact | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#timings` |
| The merge-gate time limit is recorded | present | merge_gate_minutes_limit is set in .artisan-agent/config.yml | `${CLAUDE_PLUGIN_ROOT}/references/ci.md#merge-gate-limit` |
