# ci.sh plan (#554): the CI plan table /artisan-agent:ci shows, one row per
# check, from the recorded architecture sketch, the Agent standards repo's
# picks (a fixture repo here) or the plugin's starter catalogue, and the
# project's waivers and unproven checks.

CI="$PLUGIN_ROOT/skills/ci/scripts/ci.sh"
SKETCH="$PLUGIN_ROOT/skills/ci/scripts/ci-sketch.sh"

setup() {
  export ARTISAN_TEAM_CACHE="$TEST_TMPDIR/teamcache" ARTISAN_TEAM_URL_BASE="$TEST_TMPDIR/teamsrc/"
  R="$TEST_TMPDIR/shop"
  mkdir -p "$R"
  echo '[{"component":"api","path":"api","stack":"Go","io":"PostgreSQL","journeys":""},
         {"component":"web","path":"web","stack":"Node.js, TypeScript","io":"","journeys":"Check out"}]' |
    "$SKETCH" write --repo "$R"
}

# The Agent standards repo acme/standards, named by the project.
team() { # CODING_STANDARDS.md text
  T="$TEST_TMPDIR/teamsrc/acme/standards"
  mkdir -p "$T" "$R/.artisan-agent"
  [ -d "$T/.git" ] || git -C "$T" init -q -b main
  printf '%s\n' "$1" >"$T/CODING_STANDARDS.md"
  team_commit
  echo 'agent_standards_repo: acme/standards' >"$R/.artisan-agent/config.yml"
}

team_commit() {
  git -C "$T" add -A
  git -C "$T" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m standards
}

plan() { PLAN=$("$CI" plan --repo "$R"); }

# "component|category|tool|source" of the rows a jq filter keeps.
picked() { # filter
  jq -r ".rows[] | select($1) | [.component, .category, .tool, .source] | join(\"|\")" <<<"$PLAN"
}

TEAM='## Check tools

- Go, lint: `staticcheck`, over `golangci-lint`: one tool to pin (needs: docker)
- any, secrets: `trufflehog`, over `gitleaks`: it verifies what it finds'

test_without_a_standards_repo_every_row_comes_from_the_starter_catalogue() {
  setup
  plan
  assert_eq "api|lint|golangci-lint|starter
web|lint|ESLint|starter" "$(picked '.category == "lint"')"
  assert_eq "whole repo|SAST|Semgrep CE|starter
whole repo|dependency audit|OSV-Scanner|starter
whole repo|dependency audit|OSV-Scanner|starter
whole repo|secrets|gitleaks CLI|starter" "$(picked '.component == "whole repo"')"
  assert_eq "gate
scheduled" "$(jq -r '.rows[] | select(.category == "dependency audit") | .when' <<<"$PLAN")"
  assert_eq "web|type check|tsc|starter" "$(picked '.component == "web" and .category == "type check"')"
  assert_eq "[]" "$(jq -c .drafts <<<"$PLAN")"
  assert_eq "" "$(jq -r '.rows[] | select(.alternative == "" or .proof == "") | .tool' <<<"$PLAN")"
}

test_test_levels_follow_the_io_a_component_owns_and_the_journeys_it_serves() {
  setup
  plan
  assert_eq "api|unit tests
api|integration tests
web|unit tests
web|e2e tests" "$(jq -r '.rows[] | select(.category | endswith("tests")) | .component + "|" + .category' <<<"$PLAN")"
}

test_the_team_picks_win_over_the_starter() {
  setup
  team "$TEAM"
  plan
  assert_eq "api|lint|staticcheck|team" "$(picked '.component == "api" and .category == "lint"')"
  assert_eq "whole repo|secrets|trufflehog|team" "$(picked '.category == "secrets"')"
  assert_eq '{"alternative":"golangci-lint: one tool to pin","needs":"docker","when":"gate"}' \
    "$(jq -c '.rows[] | select(.tool == "staticcheck") | {alternative, needs, when}' <<<"$PLAN")"
}

test_the_team_categories_decide_which_checks_are_planned() {
  setup
  team '## Check categories

- licences: a GPL dependency added
- secrets'
  plan
  assert_eq "licences
secrets" "$(jq -r '.rows[] | select(.category | endswith("tests") | not) | .category' <<<"$PLAN" | sort -u)"
  assert_eq "whole repo||none|a GPL dependency added" \
    "$(jq -r '.rows[] | select(.category == "licences") | [.component, .tool, .source, .proof] | join("|")' <<<"$PLAN")"
}

test_a_stack_with_no_team_pick_gets_the_starter_and_a_drafted_pick_line() {
  setup
  team "$TEAM"
  plan
  assert_eq "web|lint|ESLint|starter" "$(picked '.component == "web" and .category == "lint"')"
  assert_contains "$(jq -r '.drafts[]' <<<"$PLAN")" '- Node.js, lint: `ESLint`, over `Biome`: '
  assert_not_contains "$(jq -r '.drafts[]' <<<"$PLAN")" 'Go, lint'
  assert_contains "$(cat "$R/.artisan-agent/ci.md")" '- Node.js, lint: `ESLint`'
  # A draft is a pick line: pasted into the standards repo, it is read back.
  team "$TEAM
$(jq -r '.drafts[]' <<<"$PLAN")"
  plan
  assert_eq "[]" "$(jq -c .drafts <<<"$PLAN")"
}

test_a_pick_line_that_cannot_be_read_is_an_error_not_a_silent_fallback() {
  setup
  team '## Check tools

- Go lint is staticcheck'
  local out= status=0
  out=$("$CI" plan --repo "$R" 2>&1) || status=$?
  assert_eq 1 "$status"
  assert_contains "$out" 'Go lint is staticcheck'
}

test_a_standards_repo_that_cannot_be_read_stops_the_plan() {
  setup
  mkdir -p "$R/.artisan-agent"
  echo 'agent_standards_repo: acme/missing' >"$R/.artisan-agent/config.yml"
  local out= status=0
  out=$("$CI" plan --repo "$R" 2>&1) || status=$?
  assert_eq 1 "$status"
  assert_contains "$out" 'acme/missing'
}

test_waivers_and_unproven_checks_are_rows_of_their_own() {
  setup
  cat >"$R/CODING_STANDARDS.md" <<'MD'
## Checks

- `semgrep ci`: unproven, because: no way to break it offline
- `make licences`: unproven, because: needs the vendor

## Waivers

- coverage: no code yet
- Dependency audit at the gate: the tool audits everything
- `semgrep ci`: reviewed quarterly
MD
  plan
  assert_eq "waiver|coverage|waived: no code yet
waiver|dependency audit at the gate|waived: the tool audits everything
unproven|unproven check|unproven: no way to break it offline; waiver: reviewed quarterly
unproven|unproven check|unproven: needs the vendor; no waiver" \
    "$(jq -r '.rows[] | select(.kind != "check") | [.kind, (.category | ascii_downcase), .proof] | join("|")' <<<"$PLAN")"
  assert_eq "" "$(picked '.kind == "check" and .category == "coverage"')"
  assert_eq "scheduled" "$(jq -r '.rows[] | select(.kind == "check" and .category == "dependency audit") | .when' <<<"$PLAN")"
}

test_one_line_says_the_standards_repo_moved_since_the_starter_was_copied() {
  setup
  team "$TEAM"
  "$CI" copied --repo "$R"
  plan
  assert_eq "" "$(jq -r .drift <<<"$PLAN")"
  team_commit
  plan
  assert_contains "$(jq -r .drift <<<"$PLAN")" 'acme/standards has moved since the starter was copied'
  assert_eq 1 "$(grep -c 'has moved since the starter was copied' "$R/.artisan-agent/ci.md")"
}

test_the_plan_is_written_to_ci_md_beside_the_sketch() {
  setup
  plan
  plan
  local md=
  md=$(cat "$R/.artisan-agent/ci.md")
  assert_eq 1 "$(grep -c '^## CI plan' <<<"$md")"
  assert_contains "$md" '| Component | Category | Tool | Strongest alternative, and why it lost | Needs | How it'"'"'s proven | Gate or scheduled | Pick from |'
  assert_contains "$md" '| api | lint | golangci-lint |'
  assert_eq 2 "$("$SKETCH" read --repo "$R" | jq length)"
  # Rewriting the sketch keeps the plan.
  "$SKETCH" read --repo "$R" | "$SKETCH" write --repo "$R"
  assert_contains "$(cat "$R/.artisan-agent/ci.md")" '## CI plan'
}

test_there_is_no_plan_without_a_sketch() {
  setup
  rm "$R/.artisan-agent/ci.md"
  local status=0
  "$CI" plan --repo "$R" >/dev/null 2>&1 || status=$?
  assert_eq 3 "$status"
}

test_a_stack_nothing_picks_for_keeps_a_blank_row_of_its_own() {
  setup
  echo '[{"component":"jobs","path":".","stack":"Elixir"}]' | "$SKETCH" write --repo "$R"
  plan
  assert_eq "jobs|lint||none" "$(picked '.category == "lint"')"
}

# A coverage tool only reports: the check fails on the floor the ratchet holds.
test_the_starter_coverage_check_holds_a_threshold() {
  setup
  plan
  assert_contains "$(jq -r '.rows[] | select(.category == "coverage") | .proof' <<<"$PLAN")" \
    'below the floor coverage-ratchet.sh holds'
}

# ci.sh recommend and ci.sh file (#556): on a repo with its own CI the plan's
# missing checks are recommendations, filed only when the Artisan names them.

own_ci() { # workflow text: the repo's own CI
  mkdir -p "$R/.github/workflows"
  printf '%s\n' "$1" >"$R/.github/workflows/ci.yml"
}

recommended() { REC=$("$CI" recommend --repo "$R"); }

test_a_repo_without_its_own_ci_gets_no_recommendations() {
  setup
  plan
  local status=0
  REC=$("$CI" recommend --repo "$R") || status=$?
  assert_eq 4 "$status" "exit status"
  assert_eq false "$(jq -r .existing <<<"$REC")"
}

test_recommend_needs_an_approved_plan() {
  setup
  own_ci 'run: npx eslint .'
  local status=0
  "$CI" recommend --repo "$R" 2>"$TEST_TMPDIR/err" >/dev/null || status=$?
  assert_eq 1 "$status" "exit status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "ci.sh plan first"
}

test_each_check_the_workflow_does_not_run_is_a_recommendation_and_no_workflow_changes() {
  setup
  plan
  own_ci 'run: npx eslint .
run: gitleaks detect'
  local before= after=
  before=$(cat "$R/.github/workflows/ci.yml")
  recommended
  after=$(cat "$R/.github/workflows/ci.yml")
  assert_eq "$before" "$after"
  assert_eq "ci.yml" "$(ls "$R/.github/workflows")"
  assert_eq true "$(jq -r .existing <<<"$REC")"
  local tools=
  tools=$(jq -r '.recommendations[].tool' <<<"$REC")
  assert_contains "$tools" "golangci-lint"
  assert_contains "$tools" "Semgrep CE"
  assert_not_contains "$tools" "ESLint"
  assert_not_contains "$tools" "gitleaks CLI"
  assert_eq "1" "$(jq -r '.recommendations[0].id' <<<"$REC")"
  assert_contains "$(cat "$R/.artisan-agent/ci.md")" "## Recommendations"
}

test_nothing_is_filed_without_a_named_recommendation() {
  setup
  plan
  own_ci 'run: npx eslint .'
  recommended
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" FAKE_GH_REPO=owner/repo
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  local status=0
  "$CI" file --repo "$R" 2>/dev/null || status=$?
  assert_eq 1 "$status" "exit status"
  assert_eq 0 "$(ls "$FAKE_GH_DIR"/issue-*.json 2>/dev/null | wc -l | tr -d ' ')"
}

test_only_the_named_recommendations_are_filed_once_in_the_trackers_conventions() {
  setup
  plan
  own_ci 'run: npx eslint .'
  recommended
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" FAKE_GH_REPO=owner/repo
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  local want= tool= out=
  tool=$(jq -r '.recommendations[1].tool' <<<"$REC")
  out=$("$CI" file 2 --repo "$R" --tracker-repo owner/repo)
  assert_eq 1 "$(ls "$FAKE_GH_DIR"/issue-*.json | wc -l | tr -d ' ')"
  want=$(jq -r '.[0].ticket' <<<"$out")
  assert_eq "#1" "$want"
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-1.json")" "$tool"
  assert_eq "ready-for-agent" "$(jq -r '.labels[].name' "$FAKE_GH_DIR/issue-1.json")"
  # Filing it again files nothing; the record keeps the ticket across a rerun.
  "$CI" file 2 --repo "$R" --tracker-repo owner/repo 2>/dev/null
  assert_eq 1 "$(ls "$FAKE_GH_DIR"/issue-*.json | wc -l | tr -d ' ')"
  recommended
  assert_eq "#1" "$(jq -r '.recommendations[] | select(.tool == "'"$tool"'") | .ticket' <<<"$REC")"
}

test_an_unknown_number_files_nothing() {
  setup
  plan
  own_ci 'run: npx eslint .'
  recommended
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" FAKE_GH_REPO=owner/repo
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  local status=0
  "$CI" file 1 99 --repo "$R" --tracker-repo owner/repo 2>/dev/null || status=$?
  assert_eq 1 "$status" "exit status"
  assert_eq 0 "$(ls "$FAKE_GH_DIR"/issue-*.json 2>/dev/null | wc -l | tr -d ' ')"
}

test_a_filing_that_fails_midway_still_reports_what_it_filed() {
  setup
  plan
  own_ci 'run: npx eslint .'
  recommended
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker" FAKE_GH_REPO=owner/repo
  mkdir -p "$FAKE_GH_DIR" "$TEST_TMPDIR/shim"
  # gh fails on its second issue create.
  cat >"$TEST_TMPDIR/shim/gh" <<SH
#!/usr/bin/env bash
if [ "\$1 \$2" = "issue create" ] && [ -e "$TEST_TMPDIR/shim/one" ]; then echo "gh: boom" >&2; exit 1; fi
[ "\$1 \$2" != "issue create" ] || : >"$TEST_TMPDIR/shim/one"
exec "$TESTS_DIR/fixtures/fake-gh/gh" "\$@"
SH
  chmod +x "$TEST_TMPDIR/shim/gh"
  PATH="$TEST_TMPDIR/shim:$PATH"
  local out= status=0
  out=$("$CI" file 1 2 --repo "$R" --tracker-repo owner/repo 2>"$TEST_TMPDIR/err") || status=$?
  assert_eq 1 "$status" "exit status"
  assert_eq "#1" "$(jq -r '.[0].ticket' <<<"$out")"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "recommendation 2"
}
