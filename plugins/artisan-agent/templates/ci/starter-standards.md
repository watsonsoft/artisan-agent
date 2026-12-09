# Starter standards

The neutral starter `/artisan-agent:ci` plans from where a team has no pick (#554). It has the shape of an Agent standards repo's `CODING_STANDARDS.md`, so a team can copy a line into theirs and change it. Every coverage pick runs under the coverage ratchet (`coverage-ratchet.sh`), which is its threshold.

A category line is `- <category>: <the deliberate break that proves its check fails>`. A pick line is ``- <stack>, <category>: `<tool>`, over `<alternative>`: <why it lost>``, ending with `(needs: a, b)` or `(scheduled)` where they apply. The stack is a name the architecture sketch uses, or `any` for one check over the whole repo. The test levels (`unit tests`, `integration tests`, `e2e tests`) are planned from the sketch whatever the categories say.

## Check categories

- lint: a lint violation added to a source file
- type check: a type error added to a source file
- unit tests: an assertion in a unit test inverted
- integration tests: an assertion in an integration test inverted
- e2e tests: an assertion in a user journey's test inverted
- coverage: untested code added until coverage falls below the floor coverage-ratchet.sh holds
- SAST: a call to `eval` on user input added
- dependency audit: a dependency with a known advisory added
- secrets: a fake access key committed

## Check tools

- any, SAST: `Semgrep CE`, over `CodeQL`: GitHub charges for it on private repos
- any, dependency audit: `OSV-Scanner`, over `GitHub dependency review`: GitHub charges for it on private repos
- any, dependency audit: `OSV-Scanner`, over `Dependabot alerts`: they can't be run or broken as a check (scheduled)
- any, secrets: `gitleaks CLI`, over `GitHub secret scanning`: GitHub charges for it on private repos

- Node.js, lint: `ESLint`, over `Biome`: fewer framework plugins
- Node.js, type check: `tsc --checkJs`, over `Flow`: far fewer libraries ship its types
- Node.js, unit tests: `node --test`, over `Vitest`: a dependency the runtime makes unnecessary
- Node.js, integration tests: `node --test`, over `Vitest`: a dependency the runtime makes unnecessary
- Node.js, e2e tests: `Playwright`, over `Cypress`: it drives fewer browser engines
- Node.js, coverage: `node --test --experimental-test-coverage`, over `c8`: a second tool for what the runner reports
- TypeScript, type check: `tsc`, over `a bundler's type stripping`: it checks no types

- Python, lint: `Ruff`, over `Pylint`: much slower
- Python, type check: `mypy`, over `Pyright`: it needs Node.js beside Python
- Python, unit tests: `pytest`, over `unittest`: weaker failure reports and fixtures
- Python, integration tests: `pytest`, over `unittest`: weaker failure reports and fixtures
- Python, e2e tests: `Playwright`, over `Selenium`: it needs hand-written waits
- Python, coverage: `coverage.py`, over `SlipCover`: far less used

- Go, lint: `golangci-lint`, over `go vet`: it runs a small set of the checks
- Go, type check: `go build`, over `gopls check`: the compiler is what ships the code
- Go, unit tests: `go test`, over `Ginkgo`: a second test vocabulary to learn
- Go, integration tests: `go test`, over `Ginkgo`: a second test vocabulary to learn
- Go, e2e tests: `go test`, over `Ginkgo`: a second test vocabulary to learn
- Go, coverage: `go test -cover`, over `gocover-cobertura`: it only converts the report

- Rust, lint: `Clippy`, over `rustc lints alone`: they catch far less
- Rust, type check: `cargo check`, over `cargo build`: slower for the same errors
- Rust, unit tests: `cargo test`, over `cargo-nextest`: a second tool to install
- Rust, integration tests: `cargo test`, over `cargo-nextest`: a second tool to install
- Rust, e2e tests: `cargo test`, over `cargo-nextest`: a second tool to install
- Rust, coverage: `cargo-llvm-cov`, over `cargo-tarpaulin`: weaker support off Linux

- Java (Maven), lint: `Checkstyle`, over `PMD`: it has no style rules
- Java (Maven), type check: `mvn compile`, over `Checker Framework`: annotations to add before it helps
- Java (Maven), unit tests: `JUnit`, over `TestNG`: less used
- Java (Maven), integration tests: `JUnit`, over `TestNG`: less used
- Java (Maven), e2e tests: `Playwright`, over `Selenium`: it needs hand-written waits
- Java (Maven), coverage: `JaCoCo`, over `Cobertura`: no longer maintained

- JVM (Gradle), lint: `Checkstyle`, over `PMD`: it has no style rules
- JVM (Gradle), type check: `gradle compileJava`, over `Checker Framework`: annotations to add before it helps
- JVM (Gradle), unit tests: `JUnit`, over `TestNG`: less used
- JVM (Gradle), integration tests: `JUnit`, over `TestNG`: less used
- JVM (Gradle), e2e tests: `Playwright`, over `Selenium`: it needs hand-written waits
- JVM (Gradle), coverage: `JaCoCo`, over `Cobertura`: no longer maintained

- Ruby, lint: `RuboCop`, over `Standard`: its rules can't be adjusted
- Ruby, type check: `Steep`, over `Sorbet`: annotations inside the code
- Ruby, unit tests: `Minitest`, over `RSpec`: a second language to learn
- Ruby, integration tests: `Minitest`, over `RSpec`: a second language to learn
- Ruby, e2e tests: `Playwright`, over `Capybara with Selenium`: it needs a driver kept in step
- Ruby, coverage: `SimpleCov`, over `Coverage from the standard library`: it has no threshold

- PHP, lint: `PHP_CodeSniffer`, over `PHP-CS-Fixer`: it is built to rewrite, not report
- PHP, type check: `PHPStan`, over `Psalm`: less used
- PHP, unit tests: `PHPUnit`, over `Pest`: a layer over PHPUnit
- PHP, integration tests: `PHPUnit`, over `Pest`: a layer over PHPUnit
- PHP, e2e tests: `Playwright`, over `Codeception`: its browser tests need Selenium
- PHP, coverage: `PHPUnit with PCOV`, over `Xdebug`: much slower

- .NET, lint: `dotnet format`, over `StyleCop`: a package to add per project
- .NET, type check: `dotnet build`, over `Roslynator`: it adds analysis, not type checking
- .NET, unit tests: `dotnet test`, over `NUnit console`: a second runner to install
- .NET, integration tests: `dotnet test`, over `NUnit console`: a second runner to install
- .NET, e2e tests: `Playwright`, over `Selenium`: it needs hand-written waits
- .NET, coverage: `Coverlet`, over `dotCover`: it is paid
