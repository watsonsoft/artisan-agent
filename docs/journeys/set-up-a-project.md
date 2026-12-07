# Journey: Set up a project

**Persona:** The Artisan

## Steps

### 1. Start setup
- **Goal:** Start setup
- **Action:** Types /artisan-agent:setup in the repo, new or existing. Setup scans it. On a folder with no remote it offers to create the repo in the team's organization. A repo outside the organization gets the transfer command printed. When the plugins or the upstream setup (tracker, labels, domain docs) are missing, setup puts them in place in the same path instead of stopping.
- **Next:** Answer the setup questions

### 2. Answer the setup questions
- **Goal:** Answer the setup questions
- **Action:** Answers how PRs are cut, what always comes back to them, and which Agent standards repo the team uses (or none, for the plugin's neutral starter). Each question comes with a recommendation.
- **Next:** Correct the architecture sketch

### 3. Correct the architecture sketch
- **Goal:** Correct the architecture sketch
- **Action:** Setup hands off to /artisan-agent:ci, which shows one table: a row per component with its stack, the I/O it owns, the user journeys it serves and its deploy target, read from build files, workflows, infra, personas, ADRs and the README. Cells the scan couldn't fill are left blank for the Artisan. The Artisan corrects it once.
- **Next:** Approve the CI plan

### 4. Approve the CI plan
- **Goal:** Approve the CI plan
- **Action:** Sees one row per check: component, category, tool (the Agent standards repo's pick or the starter's, with the strongest alternative and why it lost), needs, how it's proven, and gate or scheduled. Waivers and unproven checks are rows of their own, with the reason. This table is the guidance for choosing test tools. The Artisan approves or changes rows.
- **Next:** Approve changes outside the repo

### 5. Approve changes outside the repo
- **Goal:** Approve changes outside the repo
- **Action:** Sees each change outside the repo before anything is applied: the default-branch ruleset (PR required, required status checks from the gate workflow), PR settings that differ from the team defaults, and the secrets the starter workflow needs, each with the command that sets it. Approves each change, and nothing outside the repo changes without that approval. Setup never handles a secret's value.
- **Next:** Build or pick recommendations

### 6. Build or pick recommendations
- **Goal:** Build or pick recommendations
- **Action:** On a new repo, /artisan-agent:ci installs the approved harness from the team's templates: test runner with a smoke test, coverage at the floor, linters, scanners, quarantine list, starter workflow. It proves each check fails on a deliberate break. On a repo with its own CI it changes no workflow: it lists each missing check as a recommendation, and the Artisan names the ones to file as tickets.
- **Next:** Review the defaults summary

### 7. Review the defaults summary
- **Goal:** Review the defaults summary
- **Action:** Sees one table of every setting with its value. Alongside: the proven checks, the unproven ones and the waivers, and one line when the Agent standards repo has moved since the starter was copied. The Artisan may change any value.
- **Next:** Open the setup PR

### 8. Open the setup PR
- **Goal:** Open the setup PR
- **Action:** Setup opens one PR holding the config, the standards, the proven checks, the starter workflow and .artisan-agent/ci.md (the sketch and the plan), and reports what was created, kept, proven and not trusted, with the PR link. Run alone later (a rerun, or after a yes to the CI question at craft), /artisan-agent:ci starts at Correct the architecture sketch and ends with a PR of its own.
- **Next:** Done: the project's first run can merge
