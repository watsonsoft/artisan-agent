# Check tools by category for common stacks

Research for #511 (map #508). Question: for TypeScript/Node, Python, Bash, Kotlin/Java with Gradle and C# (Unity and Kerbal Space Program mods), which tool is the current standard for each check category, what it catches, what it costs on a CI provider, how to prove it fails on a deliberate break, and how it runs on GitHub Actions. Checked 2026-12-05 against each tool's own docs and GitHub's docs.

## Answer

Use the stack's own compiler and linter for lint and types, a free cross-stack CLI for SAST (Semgrep CE), dependency audit (OSV-Scanner) and secrets (gitleaks CLI), and the stack's standard test runner with a coverage threshold. GitHub's own CodeQL, secret scanning and dependency review are the stronger picks for public repos, where they are free, but on an organisation's private repos each needs a paid GitHub Code Security or Secret Protection licence ([GitHub](https://docs.github.com/en/get-started/learning-about-github/about-github-advanced-security), [codeql-action](https://github.com/github/codeql-action), [dependency-review-action](https://github.com/actions/dependency-review-action)). So the default set below runs on any repo at no licence cost, and each GitHub-native tool is named as the alternative.

## Default picks

One default per stack and category, strongest alternative in brackets. "n/a" means the category has no meaningful tool for that stack.

| Category | TypeScript/Node | Python | Bash | Kotlin/Java (Gradle) | C# Unity | C# KSP mod |
|---|---|---|---|---|---|---|
| Static analysis and lint | ESLint + typescript-eslint, typed (Biome) | Ruff check + format (Pylint) | ShellCheck (shfmt for format) | detekt 1.23 (Kotlin), Error Prone (Java) (ktlint; SpotBugs/PMD) | .NET analyzers + Microsoft.Unity.Analyzers (Roslynator) | .NET analyzers + `dotnet format --verify-no-changes` (Roslynator) |
| Type checking | `tsc --noEmit`, `strict` | mypy `--strict` (pyright; ty 1.0) | n/a | compiler with `allWarningsAsErrors` / `-Werror` | compiler, `TreatWarningsAsErrors`, `<Nullable>enable` | same as Unity |
| SAST | Semgrep CE (CodeQL) | Semgrep CE (CodeQL; Bandit) | ShellCheck covers it (Semgrep CE) | Semgrep CE (CodeQL) | Semgrep CE (CodeQL) | CodeQL `build-mode: none` on public repos, else Semgrep CE |
| Dependency audit | `npm audit --audit-level=high` (OSV-Scanner) | pip-audit (OSV-Scanner) | n/a | OSV-Scanner on `gradle.lockfile` (Dependabot + dependency-submission) | gap: UPM packages have no advisory feed; NuGetAudit for any NuGet | NuGetAudit with NU1903/NU1904 as errors (OSV-Scanner) |
| Secret scanning | gitleaks CLI (all stacks) | gitleaks CLI | gitleaks CLI | gitleaks CLI | gitleaks CLI | gitleaks CLI |
| Test runner | Vitest (Jest; `node:test`) | pytest | bats-core (ShellSpec) | JUnit Jupiter via Gradle `test` (Kotest) | Unity Test Framework via GameCI | NUnit/xUnit on logic assemblies that don't load UnityEngine |
| Coverage | Vitest v8 + `coverage.thresholds` | coverage.py / pytest-cov `--cov-fail-under` | kcov (ShellSpec's kcov mode) | Kover `koverVerify` (JaCoCo for pure Java) | Unity Code Coverage via GameCI `coverageEnabled` | coverlet with `Threshold` |
| e2e | Playwright Test | Playwright for Python, or pytest driving the CLI | bats running the whole script in a clean container | Testcontainers in JUnit, Playwright for Java for web UI | PlayMode / Standalone tests via GameCI | no hosted option: needs a machine with KSP installed |

## Cross-stack tools

| Tool | Categories | Stacks | Licence / private-repo cost | GitHub Actions | Prove-fail plant | Notes |
|---|---|---|---|---|---|---|
| [Semgrep CE](https://docs.semgrep.dev/semgrep-pro-vs-oss) | SAST | all five (Bash limited) | CE is LGPL-2.1 ([FAQ](https://semgrep.dev/docs/faq/overview)); Semgrep Code adds cross-file analysis, free up to 10 contributors | `semgrep scan --config p/default --error` in the `semgrep/semgrep` container | `eval(req.query.x)`, `subprocess.run(x, shell=True)`, `Runtime.exec(input)` | CE is single-function only, so more false positives and misses than Semgrep Code or CodeQL |
| [CodeQL](https://github.com/github/codeql-action) | SAST | JS/TS, Python, Java, Kotlin, C#, GitHub Actions workflows; no shell ([languages](https://codeql.github.com/docs/codeql-overview/supported-languages-and-frameworks/)) | Free on public repos; org private repos need GitHub Code Security | `github/codeql-action/init` + `analyze` (v4); `build-mode: none` for interpreted languages and C#/Java, `autobuild`/`manual` for compiled; Kotlin needs a build | Needs a taint source: plant a request parameter flowing into a SQL string or `exec`. Code with no source raises nothing | Alerts land in code scanning; to make the check fail, set a ruleset's code-scanning merge protection. Slowest SAST here: several minutes, longer for compiled builds |
| [gitleaks](https://github.com/gitleaks/gitleaks) | secrets | all | CLI is MIT. The [gitleaks-action](https://github.com/gitleaks/gitleaks-action) needs a `GITLEAKS_LICENSE` key for organisation repos (free, by sign-up form), so run the CLI binary instead | `gitleaks git --log-opts=<range>` on PRs, `gitleaks dir .` for a tree; `actions/checkout` with `fetch-depth: 0` for history | A random string in a known format, e.g. `ghp_` + 36 random characters. Avoid vendor example keys such as AWS's `...EXAMPLE`, which the default rules allowlist | Exits 1 on leaks. Baseline (`--baseline-path`) and `gitleaks:allow` handle existing findings. Seconds per run |
| [TruffleHog](https://github.com/trufflesecurity/trufflehog) | secrets (alternative) | all | AGPL-3.0 | `trufflesecurity/trufflehog` action, `--fail` exits 183 | A fake secret is never verified, so the proof needs `--results=verified,unverified,unknown`; with verified-only it can't be proven on a planted key | Strength: tests whether a found credential is live |
| GitHub secret scanning + push protection | secrets (alternative) | all | Free on public repos; org private repos need GitHub Secret Protection ([about](https://docs.github.com/en/code-security/secret-scanning/introduction/about-secret-scanning)) | Repo setting, no workflow | Push a provider-format token; push protection blocks it | Runs at push, not as a workflow check |
| [OSV-Scanner](https://github.com/google/osv-scanner-action) | dependency audit | npm/pnpm/yarn/bun lockfiles, requirements/poetry/uv/pylock, `gradle.lockfile`, `verification-metadata.xml`, `pom.xml`, NuGet `packages.lock.json` ([list](https://google.github.io/osv-scanner/supported-languages-and-lockfiles/)) | Apache-2.0, free | `google/osv-scanner-action` reusable workflows: a PR scan that fails on newly introduced vulnerabilities, a full scan for push/schedule/release | Pin a known-vulnerable version (table below) | Needs a lockfile; Gradle needs dependency locking switched on. Under a minute |
| Dependabot alerts + [dependency review](https://github.com/actions/dependency-review-action) | dependency audit (alternative) | all GitHub-supported ecosystems; Gradle via [dependency-submission](https://github.com/gradle/actions/blob/main/docs/dependency-submission.md) | Dependabot alerts are free; dependency-review-action on org private repos needs the Advanced Security / Code Security licence | `actions/dependency-review-action` with `fail-on-severity` (default `low`) | Same as OSV-Scanner | Also checks licences of new dependencies |
| [Trivy](https://github.com/aquasecurity/trivy-action) | dependency audit, secrets, IaC misconfig, containers | all, plus Dockerfiles and images | Apache-2.0 | `aquasecurity/trivy-action`, `scan-type: fs`, `exit-code: '1'` (default 0 never fails) | Same as OSV-Scanner; a Dockerfile `USER root` for misconfig | Pin by commit SHA. On 2026-03-19 an attacker force-pushed malicious code to nearly all trivy-action version tags and stole CI secrets ([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23), [Aqua](https://www.aquasec.com/blog/trivy-supply-chain-attack/)). Worth it only where containers or IaC exist |

## Known-vulnerable plants for dependency-audit proofs

| Ecosystem | Plant | Advisory |
|---|---|---|
| npm | `lodash@4.17.20` | CVE-2021-23337 (command injection, high) |
| PyPI | `PyYAML==5.3.1` | CVE-2020-14343 (critical) |
| Maven/Gradle | `org.apache.logging.log4j:log4j-core:2.14.1` | CVE-2021-44228 (Log4Shell, critical) |
| NuGet | `Newtonsoft.Json` 12.0.1 | GHSA-5crp-9r3c-p9vr (high) |

The plant goes on a throwaway branch, the check must go red, then the branch is deleted.

## Per stack

Cost is wall time on a standard GitHub-hosted Linux runner for a small to medium repo, before caching. "Plant" is the deliberate break that must turn the check red.

### TypeScript/Node

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint | [ESLint + typescript-eslint](https://typescript-eslint.io/getting-started/typed-linting/), `recommendedTypeChecked` with `projectService: true` | Bugs that need types: floating promises, unsafe `any`, misused promises | Seconds; typed rules add a `tsc`-sized build | Unawaited promise, unused variable | MIT | `npx eslint . --max-warnings=0` |
| Lint alt | Biome | Lint + format in one fast binary | Seconds | Same | MIT/Apache-2.0 | `biome ci .` |
| Types | `tsc --noEmit` with `"strict": true` | Type errors | Seconds to a minute | `const n: number = "x"` | Apache-2.0 | `npx tsc --noEmit` |
| SAST | Semgrep CE / CodeQL `javascript-typescript` | Injection, XSS, unsafe eval | ~1 min / 3–5 min | `eval(req.query.code)` | see cross-stack | see cross-stack |
| Dep audit | [`npm audit`](https://docs.npmjs.com/cli/v11/commands/npm-audit) | Advisories in the lockfile tree | Seconds | `lodash@4.17.20` | Artistic-2.0, free | `npm audit --audit-level=high --omit=dev`; `--audit-level` sets the exit threshold and doesn't filter output. `npm audit signatures` checks registry signatures and provenance |
| Tests | Vitest | Behaviour | Seconds | A wrong expected value; a test file with no tests also fails (no `passWithNoTests`) | MIT | `npx vitest run` |
| Coverage | Vitest `v8` provider, [`coverage.thresholds`](https://vitest.dev/config/coverage) | Untested code | Small overhead | Delete a test so lines drop below the threshold | MIT | `npx vitest run --coverage` |
| e2e | Playwright Test | User journeys in real browsers | Browser install 1–2 min, then per-test seconds | Change a button label the test clicks | Apache-2.0 | `npx playwright install --with-deps && npx playwright test` |

### Python

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint + format | [Ruff](https://docs.astral.sh/ruff/integrations/) | Pyflakes, pycodestyle, isort, bugbear, Bandit-derived `S` rules and more | Seconds | `import os` unused; `assert` in code with `S101` on | MIT | `astral-sh/ruff-action@v3` (runs `ruff check`); add a step with `args: format --check` |
| Types | mypy `--strict` | Type errors | Seconds to minutes; cache `.mypy_cache` | `x: int = "a"` | MIT | `mypy --strict src` |
| Types alt | pyright; [ty](https://astral.sh/blog/ty-1.0) | Same, faster | Seconds | Same | MIT | `pyright` / `ty check`. ty reached 1.0 on 2026-12-01; too new to default to |
| SAST | Semgrep CE / CodeQL `python` (Bandit) | Injection, `shell=True`, unsafe deserialisation | ~1 min / 2–4 min | `subprocess.run(user_input, shell=True)` | see cross-stack | see cross-stack |
| Dep audit | [pip-audit](https://github.com/pypa/pip-audit) | PyPI advisories (PyPA DB or OSV) | Seconds | `PyYAML==5.3.1` | Apache-2.0 | `pypa/gh-action-pip-audit`, or `pip-audit -r requirements.txt`; exits 1 on any finding and has no flag to soften it |
| Tests | pytest | Behaviour | Seconds | Wrong expected value. pytest exits 5 when it collects no tests, so a renamed test dir also fails | MIT | `pytest` |
| Coverage | coverage.py via pytest-cov | Untested code | Small overhead | Delete a test | Apache-2.0 / MIT | `pytest --cov=src --cov-fail-under=85` |
| e2e | Playwright for Python (web) or pytest invoking the CLI end to end | Journeys | As TS | As TS | Apache-2.0 | `playwright install --with-deps && pytest e2e/` |

### Bash

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint | [ShellCheck](https://github.com/koalaman/shellcheck) | Quoting, word splitting, unset variables, portability, common injection patterns | Seconds | Unquoted `$var` in `rm $var` (SC2086) | GPL-3.0 (running it in CI places no licence duty on your code) | Preinstalled on GitHub's Linux runners; `shellcheck -S warning scripts/*.sh`. Its README advises pinning a version so new warnings don't break builds |
| Format | shfmt | Formatting drift | Seconds | Mis-indent a block | BSD-3 | `shfmt -d .` |
| Types | n/a | | | | | |
| SAST | ShellCheck already covers the shell-specific classes; Semgrep CE has Bash rules as an extra | | | | | |
| Dep audit | n/a: scripts call system tools. If scripts run in a container, Trivy on the image | | | | | |
| Tests | bats-core | Script behaviour | Seconds | Change an exit code the test asserts | MIT | `bats test/` (install via `bats-core/bats-action`) |
| Coverage | kcov (ShellSpec has a kcov mode) | Untested lines | Slow: kcov traces every line | Delete a test; kcov has no threshold flag, so a small script compares its JSON total to a floor | GPL-2.0 | `kcov --include-path=scripts out bats test/` |
| e2e | bats running the full entry point in a clean container | Real environment behaviour | Container start + run | Remove a dependency the script needs | | `docker run ... bats test/e2e` |

### Kotlin/Java with Gradle

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint (Kotlin) | [detekt](https://detekt.dev/docs/gettingstarted/gradle/) 1.23.x; 2.0 is still alpha | Code smells, complexity, style; `detektMain` adds type-resolved rules | Under a minute; type resolution adds a compile | Empty `catch` block | Apache-2.0 | `./gradlew detekt` (also runs under `check`); `failOnSeverity` defaults to `Error` |
| Lint (Java) | Error Prone (compile-time bug patterns) | Real bugs at compile time | Adds to compile | `String.format` arg mismatch | Apache-2.0 | `net.ltgt.errorprone` plugin, runs in `compileJava` |
| Lint alt | ktlint (style); SpotBugs or PMD for Java | | | | | |
| Types | kotlinc / javac | Type errors and warnings | Compile time | Unchecked cast warning with warnings as errors | | `kotlin { compilerOptions { allWarningsAsErrors = true } }`; `options.compilerArgs.add("-Werror")` |
| SAST | Semgrep CE / CodeQL `java-kotlin` | Injection, deserialisation | ~1 min / 5–15 min (CodeQL builds; Kotlin can't use `build-mode: none`) | `Runtime.getRuntime().exec(param)` from a request | see cross-stack | see cross-stack |
| Dep audit | OSV-Scanner on `gradle.lockfile` | Maven Central advisories | Under a minute | `log4j-core:2.14.1` | Apache-2.0 | Needs `dependencyLocking { lockAllConfigurations() }` and `./gradlew dependencies --write-locks` |
| Dep audit alt | Dependabot via [`gradle/actions/dependency-submission`](https://github.com/gradle/actions/blob/main/docs/dependency-submission.md) + dependency review | Same, plus licence check | A Gradle resolve | Same | Dependency review needs the paid licence on org private repos | `gradle/actions/dependency-submission@v4` |
| Tests | JUnit Jupiter on the Gradle `test` task (Kotest for Kotlin-first suites) | Behaviour | Gradle start + tests | Wrong expected value | EPL-2.0 | `gradle/actions/setup-gradle` then `./gradlew test` |
| Coverage | [Kover](https://kotlin.github.io/kotlinx-kover/gradle-plugin/) (Kotlin and mixed); JaCoCo for pure Java | Untested code | Small | Delete a test below `minBound` | Apache-2.0 / EPL-2.0 | `./gradlew koverVerify`; JaCoCo: `jacocoTestCoverageVerification` |
| e2e | Testcontainers in JUnit for service-level journeys; Playwright for Java for web UI | Integration with real databases and services | Container pulls, minutes | Break a migration | MIT / Apache-2.0 | Needs Docker on the runner |

### C#: Unity

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint | .NET analyzers + Microsoft.Unity.Analyzers, loaded as Roslyn analyzers in the editor build | General .NET issues and Unity-specific misuse (empty `Update`, tag comparison) | Part of the Unity build | Empty `Update()` | MIT | Runs inside the GameCI build; promote rules to errors in `.editorconfig` |
| Types | C# compiler with warnings as errors, nullable on | Type errors, null misuse | Part of the build | Assign `null` to a non-nullable | | `-warnaserror` via `csc.rsp` |
| SAST | Semgrep CE (CodeQL `csharp` on public repos) | Injection, unsafe deserialisation | ~1 min | `BinaryFormatter.Deserialize` on input | see cross-stack | see cross-stack |
| Dep audit | Gap. Unity Package Manager packages have no advisory database that OSV or GitHub reads; NuGetAudit only covers NuGet | | | | | Track UPM versions by hand or with Dependabot version updates |
| Tests | Unity Test Framework run by [GameCI unity-test-runner](https://game.ci/docs/github/test-runner/) | EditMode and PlayMode behaviour | Heavy: multi-GB editor image, activation, often 10+ min | Wrong expected value | Unity licence required: `UNITY_LICENSE` + `UNITY_EMAIL` + `UNITY_PASSWORD` for Personal (one-time manual activation), `UNITY_SERIAL` for Pro. GameCI is MIT | `game-ci/unity-test-runner@v4` with `testMode`; `All` runs EditMode and PlayMode only, `Standalone` must be named |
| Coverage | Unity Code Coverage package | Untested code | Included in test run | Delete a test; no built-in threshold, so a step reads the summary and compares | | `coverageEnabled: true` (default), results in `CodeCoverage/` |
| e2e | PlayMode or Standalone tests driving scenes | Scene-level journeys | Heaviest | Break a scene reference | | Same action, `testMode: Standalone` |

### C#: Kerbal Space Program mods

KSP mods are .NET Framework class libraries built against the game's own assemblies, which are proprietary. [KSPBuildTools](https://kspbuildtools.readthedocs.io/en/latest/actions/index.html) supplies a reusable build workflow that downloads a reference-assembly zip (default KSP 1.12.5, override with `ksp-zip-url`).

| Category | Tool | Catches | Cost | Plant | Licence | GitHub Actions |
|---|---|---|---|---|---|---|
| Lint | .NET analyzers (in the SDK) with `EnforceCodeStyleInBuild`, plus `dotnet format --verify-no-changes` | Code quality and style | Part of the build | Unused private field with the rule at error | MIT | KSPBuildTools build workflow, then `dotnet format --verify-no-changes` |
| Types | Compiler, `TreatWarningsAsErrors`, `<Nullable>enable` | Type errors | Part of build | Non-nullable assigned `null` | | Same build |
| SAST | CodeQL `csharp` with `build-mode: none` builds without the KSP assemblies, but needs a public repo or the paid licence; otherwise Semgrep CE | | 2–5 min | `Process.Start` on config input | | |
| Dep audit | [NuGetAudit](https://learn.microsoft.com/en-us/nuget/concepts/auditing-packages) in `dotnet restore` | NuGet advisories (GitHub Advisory Database) | Free with restore | `Newtonsoft.Json` 12.0.1 | | `<WarningsAsErrors>$(WarningsAsErrors);NU1903;NU1904</WarningsAsErrors>`; `NuGetAuditMode` is `all` only from `net10.0`, so set `all` for older targets. Mods referencing other mods by DLL (via CKAN) are invisible to it |
| Tests | NUnit or xUnit on assemblies that don't touch `UnityEngine` or KSP types | Pure logic | Seconds | Wrong expected value | MIT/Apache-2.0 | `dotnet test`. Code that calls game APIs can't run without the game, so logic has to sit behind a seam to be testable |
| Coverage | coverlet | Untested logic | Small | Delete a test | MIT | `dotnet test /p:CollectCoverage=true /p:Threshold=80` (coverlet.msbuild; the `XPlat Code Coverage` collector has no threshold) |
| e2e | None on hosted runners: the game can't be redistributed. Needs a self-hosted runner with KSP installed | | | | | |

## Cost and licence summary for private repos

| Tool | Public repo | Organisation private repo |
|---|---|---|
| CodeQL / code scanning | free | GitHub Code Security, per active committer ([billing](https://docs.github.com/en/billing/concepts/product-billing/github-advanced-security)) |
| Secret scanning, push protection | free | GitHub Secret Protection, per active committer |
| Dependency review action | free | Advanced Security / Code Security licence |
| Dependabot alerts | free | free |
| gitleaks CLI | free | free |
| gitleaks-action | free | free licence key by sign-up |
| Semgrep CE | free | free; Semgrep Code free up to 10 contributors |
| OSV-Scanner, pip-audit, npm audit, NuGetAudit, Trivy | free | free |
| Unity (GameCI) | Unity licence | Unity licence |

## What "prove it fails" needs per category

- Lint, types, tests: one bad line on a throwaway branch. Exit code must be non-zero and the job red.
- Coverage: only fails when a threshold is configured. Vitest, coverage.py, Kover, JaCoCo and coverlet.msbuild have one; kcov and Unity Code Coverage need a small comparison step.
- SAST: CodeQL needs a source-to-sink path, so a bare `eval("x")` proves nothing. Semgrep CE needs `--error` to exit non-zero. CodeQL alerts only block a merge through a ruleset's code-scanning protection.
- Dependency audit: a pinned known-vulnerable version (table above). Results change as advisories are published, so a check proven today can turn red later with no code change.
- Secrets: a random token in a recognised provider format. Vendor example keys are allowlisted. TruffleHog's verified-only mode can't be proven with a fake.
- e2e: break a selector, route or scene the test depends on.

## Sources

- GitHub Advanced Security products and availability: https://docs.github.com/en/get-started/learning-about-github/about-github-advanced-security
- GitHub Advanced Security billing: https://docs.github.com/en/billing/concepts/product-billing/github-advanced-security
- Secret scanning availability: https://docs.github.com/en/code-security/secret-scanning/introduction/about-secret-scanning
- CodeQL action, build modes and licence: https://github.com/github/codeql-action
- CodeQL supported languages: https://codeql.github.com/docs/codeql-overview/supported-languages-and-frameworks/
- Dependency review action: https://github.com/actions/dependency-review-action
- Gradle dependency submission: https://github.com/gradle/actions/blob/main/docs/dependency-submission.md
- Semgrep CE vs AppSec Platform: https://docs.semgrep.dev/semgrep-pro-vs-oss ; licence FAQ: https://semgrep.dev/docs/faq/overview
- gitleaks: https://github.com/gitleaks/gitleaks ; action: https://github.com/gitleaks/gitleaks-action
- TruffleHog: https://github.com/trufflesecurity/trufflehog
- OSV-Scanner action: https://github.com/google/osv-scanner-action ; lockfiles: https://google.github.io/osv-scanner/supported-languages-and-lockfiles/
- Trivy action: https://github.com/aquasecurity/trivy-action ; incident: https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23 , https://www.aquasec.com/blog/trivy-supply-chain-attack/
- npm audit: https://docs.npmjs.com/cli/v11/commands/npm-audit
- typescript-eslint typed linting: https://typescript-eslint.io/getting-started/typed-linting/
- Vitest coverage: https://vitest.dev/config/coverage
- Ruff integrations: https://docs.astral.sh/ruff/integrations/
- ty 1.0: https://astral.sh/blog/ty-1.0
- pip-audit: https://github.com/pypa/pip-audit
- ShellCheck: https://github.com/koalaman/shellcheck
- detekt Gradle: https://detekt.dev/docs/gettingstarted/gradle/
- Kover: https://kotlin.github.io/kotlinx-kover/gradle-plugin/
- NuGet auditing: https://learn.microsoft.com/en-us/nuget/concepts/auditing-packages
- GameCI test runner: https://game.ci/docs/github/test-runner/
- KSPBuildTools actions: https://kspbuildtools.readthedocs.io/en/latest/actions/index.html

Facts not checked against a fetched page this session (tool behaviour stated from the tools' standard usage): the dependency-plant CVE numbers, pytest exit code 5, Vitest failing on no tests, coverlet's `Threshold`, Error Prone, Biome, bats-core, kcov, shfmt, Testcontainers and Playwright commands, and the per-run time estimates. Verify these when a check is first proven.
