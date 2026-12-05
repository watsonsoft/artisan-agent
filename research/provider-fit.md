# Can Jenkins and GitLab CI meet the provider contract?

Research for #516 (map #508). It checks the 14 provider operations and the four GitHub-specific ideas from the provider contract (#510, `research/provider-contract.md` on branch `research/provider-contract`) against Jenkins' and GitLab CI's own docs and source. Sources were read on 2026-12-05 and are cited by URL. Where Jenkins documents a behaviour only in code, the source file on `jenkinsci` GitHub is the citation.

## The answer

Both providers can meet the contract. Neither needs the GitHub workarounds the gate carries today, and on four points both do better than GitHub:

- Starting a run returns a handle. GitLab's create-pipeline call returns the pipeline id. Jenkins answers `201 Created` with the queue item's URL, and the queue item names the build once it starts. The find-by-branch-and-SHA lookup (P2) and the unique `ci/*` branch per gate stop being needed for identification.
- A run's parameters can be read back. Jenkins exports `ParametersAction` on every build and GitLab has a pipeline-variables endpoint, so the reuse check (P12) needs no run-name convention.
- Infrastructure failure and runner shortage are reported by the provider. GitLab gives every failed job a `failure_reason` (`runner_system_failure`, `stuck_pending_no_matching_runners`, `runner_interrupted` and others). Jenkins' queue item carries a `why` string while a build waits for an executor. The gate's text matching on GitHub step names and annotations (P13, P17) becomes a lookup.
- Failing test names come from a structured report. GitLab has a pipeline test-report endpoint and Jenkins' JUnit plugin exports each case's name and status. Log parsing (P8) stays as the fallback for projects that publish no JUnit XML.

The gaps are on Jenkins: no partial rerun of failed jobs (only a Declarative "restart from stage", which starts a new build), no stage, job or SHA data in core (each needs a plugin), and no API budget to read. GitLab's main gap is the attempt counter: a retry keeps the pipeline id and nothing counts attempts.

## Fit table

Native: the provider's core API does it. Plugin or workaround: possible, and the cell names how. Missing: neither. "Better" marks a point where the provider does more than GitHub.

| # | Operation | Jenkins | GitLab CI |
|---|---|---|---|
| P1 | Dispatch the gate on a ref, with inputs | Native, better. `POST /job/NAME/buildWithParameters` [J1]. It answers `201` with the queue item URL [J2]. The ref is a job parameter, so no push to a special branch is needed beyond making the commit fetchable. A multibranch job is the poor fit: it does not index new branches until a scan [J8] | Native, better. `POST /projects/:id/pipeline` with `ref`, `variables`, `inputs` returns the pipeline `id` [L1]. It takes a ref, not a SHA. A push also starts its own pipeline unless the push uses `-o ci.skip` or `workflow:rules` exclude `push` [L6] |
| P2 | Find the run a dispatch started | Native. Poll the queue item: its exported `executable` names the build once it leaves the queue, `cancelled` says it never will [J3] | Native, and unneeded: P1 returns the id. Listing by `ref`, `sha`, `source=api` exists for resuming a dead gate [L1] |
| P3 | Read a run (status, conclusion, SHA, URL, jobs and steps, timestamps) | Native in part. Build JSON exports `result`, `building`, `inProgress`, `timestamp`, `duration`, `queueId` [J4]. Results are `SUCCESS`, `UNSTABLE`, `FAILURE`, `NOT_BUILT`, `ABORTED` [J5]. Head SHA needs the Git plugin's `BuildData.lastBuiltRevision` [J10]. Stages and their status need Pipeline Stage View's `wfapi/describe` [J9] | Native. `GET /projects/:id/pipelines/:pipeline_id` gives `status`, `sha`, `web_url`, `name`, timestamps [L1]. Jobs with `status`, `stage`, `started_at`, `runner` come from the pipeline jobs endpoint [L2]. Status words differ from GitHub's (`failed`, `canceled`, `manual`, `waiting_for_resource`) [L1] |
| P4 | Attempt number on a rerun | Workaround. A restart or rebuild is a new build number. The new build's cause records the origin; track the new number instead of an attempt [J7] | Workaround. A pipeline retry keeps the pipeline id [L1] and no attempt counter is documented. Retried jobs are hidden unless `include_retried=true` [L2], so counting a job name's entries gives an attempt |
| P5 | Rerun failed jobs | Plugin, coarse. Declarative Pipeline only: restart from a top-level stage, which skips earlier stages and runs every later one as a new build [J6]. The endpoint redirects to the job page and returns no build handle [J7]. No rerun of only the failed parallel branches | Native. `POST /projects/:id/pipelines/:pipeline_id/retry` retries failed or canceled jobs in the same pipeline [L1]. Single-job retry also exists [L2] |
| P6 | Cancel a run | Native. `POST /job/NAME/N/stop` [J11]. A build still queued is cancelled with `POST /queue/cancelItem?id=` [J3] | Native. `POST .../pipelines/:pipeline_id/cancel` [L1] |
| P7 | List a run's failed jobs | Plugin. Pipeline Stage View's `wfapi/describe` lists stages with `status` `FAILED` and an `error` object [J9] | Native. `GET .../pipelines/:pipeline_id/jobs?scope=failed` [L2] |
| P8 | Read a job's log | Native for the whole build (`consoleText`) [J4]. Per stage needs the plugin's `execution/node/:id/wfapi/log` [J9]. Failing test names: JUnit plugin exports each case's `name`, `className`, `status` (`FAILED`, `REGRESSION`), `errorDetails` [J12], better than log parsing | Native. `GET /projects/:id/jobs/:job_id/trace` [L2]. Failing test names: `GET .../pipelines/:pipeline_id/test_report` lists each case's `name`, `classname`, `status`, `stack_trace` [L1], better than log parsing |
| P9 | Read a job's annotations | Plugin. No annotation channel. The nearest is the `error` object (`message`, `type`) on a failed flow node [J9] | Missing, and not needed: `failure_reason` covers the runner and infrastructure uses, the test report covers the test-name use |
| P10 | List recent runs | Native. `/job/NAME/api/json` with `builds` and the build fields [J4] | Native. `GET /projects/:id/pipelines` filtered by `ref`, `sha`, `source`, `status`, `updated_after` [L1] |
| P11 | Green ancestor run | Native for result, plugin for SHA: P10 plus `BuildData` [J10]. Ancestry stays in git | Native: P10 with `status=success`, each with `sha` [L1] |
| P12 | Can a worker's run be reused | Native, better. `ParametersAction` is exported with the build's parameter values [J13] | Native, better. `GET .../pipelines/:pipeline_id/variables` [L1]. `source` tells an API pipeline from a push [L5] |
| P13 | Classify a red run as infrastructure | Workaround. In-pipeline, `retry(conditions: [agent()])` reruns a block on agent loss [J14]. From outside, match the failed node's `error.type` (plugin, [J9]) | Native, better. Job `failure_reason` with values such as `runner_system_failure`, `runner_interrupted`, `runner_external_dependency_failure`, `scheduler_failure`, `script_failure` [L4] |
| P14 | Minutes per gate run | Native, better. `duration` and Jenkins' own `estimatedDuration` [J4] | Native, better. Pipeline `duration` and `queued_duration` separate run time from queue time [L1] |
| P15 | Read the API budget | Missing. Core documents no API rate limit [J1] | Workaround. No budget endpoint; every response carries `RateLimit-Remaining` and related headers [L3] |
| P16 | Recognise a rate-limit refusal | Not applicable (no limit in core) | Native. `429 Too Many Requests` with `Retry-After` [L3]. Pipeline creation is limited to 25 a minute per project, commit and user on GitLab.com [L7] |
| P17 | Detect a runner shortage | Native, better. A waiting queue item exports `why` (the cause of blockage, such as waiting for an executor with a label), before any build exists [J3] | Native, better. Jobs stay `pending` with no `runner` [L2]. GitLab drops them with `stuck_pending_no_matching_runners` after 1 hour or `stuck_pending_with_matching_runners` after 24 [L8] |

The four GitHub ideas built into the gate:

| Idea | Jenkins | GitLab CI |
|---|---|---|
| Runner-shortage annotation ("not acquired by Runner") | Replaced by the queue item's `why` [J3] | Replaced by `pending` status and the `stuck_pending_*` failure reasons [L4, L8] |
| Infrastructure step names (`Set up job`, `actions/checkout`, `Post ...`) | No fixed step names. Workaround: classify by the failed node's `error.type` [J9] | Replaced by `failure_reason` [L4] |
| Dispatch inputs read from the run name | Replaced by the build's exported parameters [J13] | Replaced by the pipeline-variables endpoint [L1]. `workflow:name` can still name a pipeline [L5] |
| Attempt counter on a rerun | No counter; a rerun is a new build number [J6] | No counter; same pipeline id [L1], retried jobs listed with `include_retried` [L2] |

Two facts under every call change too. Repo identity is a Jenkins job URL or a GitLab project id or path on any host, so `worker-ci.sh`'s `github.com` URL parsing would move behind the seam. And S1, the static check for `workflow_dispatch`, has no Jenkins equivalent (a parameterized job can always be started) and on GitLab becomes "`workflow:rules` admit `source == api`" [L5].

## Conclusion for the seam

Provider-neutral, required of every provider:

- G1 push and G2 delete branch.
- Start a run on a ref with parameters and get a handle back (P1 with P2 folded in). GitHub's adapter keeps the branch-and-SHA lookup inside itself.
- Read a run as one of green, red, no verdict, plus "has anything started" (P3). Each adapter maps its own status words.
- Cancel (P6), list failed jobs (P7), read a log (P8), list recent runs with SHA, result and timestamps (P10), which serve P11 and P14.
- Read a run's parameters (P12). GitHub cannot, so its adapter keeps the run-name parsing.

Optional, as capabilities a provider declares:

- Rerun only the failed work (P5). Without it the base check's flaky test and the runner-shortage retry fall back to a new full run, and the contract's rerun returns the handle of the run to watch rather than relying on an attempt number.
- Structured failing tests (a new operation, test report). GitLab and Jenkins-with-JUnit have it; the log parser stays the fallback.
- Classify a red run as infrastructure, and detect a runner shortage (P13, P17), as provider-supplied classifiers. GitLab and Jenkins answer from fields, GitHub's adapter from annotations and step names.
- API budget and rate-limit refusal (P15, P16). Absent on Jenkins.

GitHub-only, kept inside the GitHub adapter: the attempt counter (P4), check-run annotations (P9), dispatch inputs in the run name, the infrastructure step names, the `rate_limit` endpoint shape, the `workflow_dispatch` file check (S1) and the unique `ci/*` branch as a way to find a run.

## Things found along the way

- On GitLab a push starts a pipeline of its own. A gate that pushes a `ci/*` branch and then calls the API would get two runs unless the push passes `-o ci.skip` or the project's `workflow:rules` drop `push` sources [L6]. The push option `ci.variable` could start the gate pipeline with variables in the push itself, but that path returns no pipeline id.
- GitLab's create-pipeline call takes a ref, not a SHA [L1]. The gate would still read `sha` back from the pipeline to prove it ran the merge commit.
- Jenkins' "restart from stage" redirects to the job page and does not return the new build, because the build may not have started [J7]. A Jenkins adapter would find the restarted build by listing builds, the same lookup problem P2 solves on GitHub.
- GitLab 19.1 split `stuck_or_timeout_failure` and `runner_system_failure` into finer reasons [L4]. An adapter written against older docs would miss `runner_interrupted` and `runner_external_dependency_failure`.

## Sources

- [J1] Jenkins Remote Access API: https://www.jenkins.io/doc/book/using/remote-access-api/
- [J2] `ParametersDefinitionProperty.buildWithParameters` (201 to the queue item URL): https://github.com/jenkinsci/jenkins/blob/master/core/src/main/java/hudson/model/ParametersDefinitionProperty.java and `ParameterizedJobMixIn.doBuild`: https://github.com/jenkinsci/jenkins/blob/master/core/src/main/java/jenkins/model/ParameterizedJobMixIn.java
- [J3] `Queue` (`Item.getWhy`, `getParams`, `LeftItem.getExecutable`, `isCancelled`, `doCancelItem`): https://github.com/jenkinsci/jenkins/blob/master/core/src/main/java/hudson/model/Queue.java
- [J4] `Run` exported fields and `doConsoleText`: https://github.com/jenkinsci/jenkins/blob/master/core/src/main/java/hudson/model/Run.java
- [J5] `Result`: https://javadoc.jenkins.io/hudson/model/Result.html
- [J6] Restart from a Stage: https://www.jenkins.io/doc/book/pipeline/running-pipelines/
- [J7] `RestartDeclarativePipelineAction`: https://github.com/jenkinsci/pipeline-model-definition-plugin/blob/master/pipeline-model-definition/src/main/java/org/jenkinsci/plugins/pipeline/modeldefinition/actions/RestartDeclarativePipelineAction.java
- [J8] Branches and Pull Requests (multibranch indexing): https://www.jenkins.io/doc/book/pipeline/multibranch/
- [J9] Pipeline Stage View REST API: https://github.com/jenkinsci/pipeline-stage-view-plugin/blob/master/rest-api/README.md
- [J10] Git plugin `BuildData`: https://github.com/jenkinsci/git-plugin/blob/master/src/main/java/hudson/plugins/git/util/BuildData.java
- [J11] `WorkflowRun.doStop`: https://github.com/jenkinsci/workflow-job-plugin/blob/master/src/main/java/org/jenkinsci/plugins/workflow/job/WorkflowRun.java
- [J12] JUnit plugin `CaseResult`: https://github.com/jenkinsci/junit-plugin/blob/master/src/main/java/hudson/tasks/junit/CaseResult.java
- [J13] `ParametersAction`: https://github.com/jenkinsci/jenkins/blob/master/core/src/main/java/hudson/model/ParametersAction.java
- [J14] Pipeline basic steps, `retry` conditions: https://www.jenkins.io/doc/pipeline/steps/workflow-basic-steps/
- [L1] GitLab Pipelines API: https://docs.gitlab.com/api/pipelines/
- [L2] GitLab Jobs API: https://docs.gitlab.com/api/jobs/
- [L3] GitLab.com rate limits: https://docs.gitlab.com/user/gitlab_com/rate_limits/
- [L4] `retry:when` failure types: https://docs.gitlab.com/ci/yaml/#retrywhen
- [L5] `CI_PIPELINE_SOURCE` values: https://docs.gitlab.com/ci/jobs/job_rules/#ci_pipeline_source-predefined-variable and `workflow:name`: https://docs.gitlab.com/ci/yaml/#workflowname
- [L6] Push options for GitLab CI/CD: https://docs.gitlab.com/topics/git/commit/#push-options-for-gitlab-cicd
- [L7] GitLab.com settings, CI/CD limits: https://docs.gitlab.com/user/gitlab_com/
- [L8] Job troubleshooting, stuck jobs: https://docs.gitlab.com/ci/jobs/job_troubleshooting/
