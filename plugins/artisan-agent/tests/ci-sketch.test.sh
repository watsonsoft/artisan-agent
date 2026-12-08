# whole-tree rule: README.md lists /artisan-agent:ci and its SKILL.md follows the journey step
# ci-sketch.sh (#553): the architecture sketch /artisan-agent:ci shows. It
# scans fixture repos (fixtures/ci-sketch) into one row per component, leaves
# a cell blank when no file states it, and round-trips .artisan-agent/ci.md.

SKETCH="$PLUGIN_ROOT/skills/ci/scripts/ci-sketch.sh"
FIX="$TESTS_DIR/fixtures/ci-sketch"

# One fixture copied into the test's tmpdir, so a write never lands in the tree.
repo() { # fixture
  cp -R "$FIX/$1" "$TEST_TMPDIR/$1"
  R="$TEST_TMPDIR/$1"
}

rows() { # dir
  "$SKETCH" scan --repo "$1" | jq -c '.[]'
}

test_two_components_get_a_row_each_with_what_their_files_state() {
  repo two-components
  assert_eq '{"component":"api","path":"api","stack":"Go","io":"PostgreSQL","journeys":"","deploy":""}
{"component":"shop-web","path":"web","stack":"Node.js, TypeScript","io":"","journeys":"Check out","deploy":"Vercel"}' "$(rows "$R")"
}

test_one_service_at_the_root_serves_every_journey_and_deploys_from_its_workflow() {
  repo one-service
  assert_eq '{"component":"notes","path":".","stack":"Node.js","io":"HTTP API, Redis","journeys":"Take a note","deploy":"Fly.io"}' "$(rows "$R")"
}

test_a_repo_with_only_a_dockerfile_gets_its_stack_and_nothing_guessed() {
  repo bare
  assert_eq '{"component":"bare","path":".","stack":"Python","io":"","journeys":"","deploy":""}' "$(rows "$R")"
}

# Deploy cells come only from content that states the target (#553 attempt 3).
node_repo() { # name
  R="$TEST_TMPDIR/$1"
  mkdir -p "$R" && printf '{"name":"%s"}' "$1" >"$R/package.json"
}

deploy_of() { # dir
  "$SKETCH" scan --repo "$1" | jq -r '.[0].deploy'
}

test_an_app_yaml_that_is_not_app_engine_config_leaves_deploy_blank() {
  node_repo settings
  printf 'name: my-settings\nlog_level: debug\n' >"$R/app.yaml"
  assert_eq "" "$(deploy_of "$R")"
}

test_an_app_yaml_with_a_runtime_is_app_engine() {
  node_repo gae
  printf 'runtime: nodejs20\n' >"$R/app.yaml"
  assert_eq "Google App Engine" "$(deploy_of "$R")"
}

test_serverless_yml_names_its_provider_or_stays_blank() {
  node_repo gcf
  printf 'service: x\nprovider:\n  name: google\n' >"$R/serverless.yml"
  assert_eq "" "$(deploy_of "$R")"
  node_repo lam
  printf 'service: x\nprovider:\n  name: aws\n  runtime: nodejs20.x\n' >"$R/serverless.yml"
  assert_eq "AWS Lambda" "$(deploy_of "$R")"
}

test_a_deploy_command_in_a_comment_or_a_dry_run_is_not_a_deploy_target() {
  node_repo quiet
  mkdir -p "$R/.github/workflows"
  printf 'jobs:\n  b:\n    steps:\n      # we do not run fly deploy any more\n      - run: npm publish --dry-run\n' \
    >"$R/.github/workflows/ci.yml"
  assert_eq "" "$(deploy_of "$R")"
}

test_a_deploy_command_quoted_or_in_a_step_name_is_not_a_deploy_target() {
  node_repo chatty
  mkdir -p "$R/.github/workflows"
  printf 'jobs:\n  b:\n    steps:\n      - name: Later we fly deploy\n        run: echo "npm publish later"\n' \
    >"$R/.github/workflows/ci.yml"
  assert_eq "" "$(deploy_of "$R")"
}

test_a_dependency_maps_to_io_only_in_its_own_ecosystem() {
  node_repo rocketish
  printf '{"name":"rocketish","dependencies":{"rocket":"1.0.0","pg":"8"}}' >"$R/package.json"
  assert_eq "PostgreSQL" "$("$SKETCH" scan --repo "$R" | jq -r '.[0].io')"
}

test_a_repo_with_nothing_to_read_has_no_rows() {
  mkdir -p "$TEST_TMPDIR/empty"
  assert_eq '[]' "$("$SKETCH" scan --repo "$TEST_TMPDIR/empty" | jq -c .)"
}

# The round trip: what write puts in ci.md, read gives back.
test_write_then_read_gives_back_the_rows() {
  repo two-components
  "$SKETCH" scan --repo "$R" | "$SKETCH" write --repo "$R"
  assert_eq "$("$SKETCH" scan --repo "$R" | jq -c .)" "$("$SKETCH" read --repo "$R" | jq -c .)"
  assert_contains "$(cat "$R/.artisan-agent/ci.md")" "## Architecture sketch

| Component | Path | Stack | I/O it owns | User journeys | Deploy target |
|---|---|---|---|---|---|
| api | api | Go | PostgreSQL |  |  |
| shop-web | web | Node.js, TypeScript |  | Check out | Vercel |"
}

test_a_pipe_in_a_cell_survives_the_round_trip() {
  repo bare
  printf '%s' '[{"component":"bare","path":".","stack":"Python","io":"S3 | SQS","journeys":"","deploy":""}]' | "$SKETCH" write --repo "$R"
  assert_eq "S3 | SQS" "$("$SKETCH" read --repo "$R" | jq -r '.[0].io')"
}

test_write_keeps_the_other_sections_of_ci_md() {
  repo bare
  mkdir -p "$R/.artisan-agent"
  printf '# CI\n\n## Architecture sketch\n\nold\n\n## CI plan\n\n| Check |\n|---|\n| lint |\n' >"$R/.artisan-agent/ci.md"
  "$SKETCH" scan --repo "$R" | "$SKETCH" write --repo "$R"
  local md=
  md=$(cat "$R/.artisan-agent/ci.md")
  assert_contains "$md" "## CI plan

| Check |
|---|
| lint |"
  assert_not_contains "$md" "old"
  assert_eq 1 "$(grep -c '^## Architecture sketch' "$R/.artisan-agent/ci.md")"
}

test_read_with_no_ci_md_exits_3() {
  repo bare
  assert_status 3 "$SKETCH" read --repo "$R"
}

# A rerun: diff compares a fresh scan with the recorded sketch.
test_diff_with_no_recorded_sketch_says_so() {
  repo bare
  assert_eq '{"recorded":false,"added":[],"removed":[],"changed":[]}' "$("$SKETCH" diff --repo "$R" | jq -c .)"
}

test_diff_after_write_shows_nothing_changed() {
  repo two-components
  "$SKETCH" scan --repo "$R" | "$SKETCH" write --repo "$R"
  assert_eq '{"recorded":true,"added":[],"removed":[],"changed":[]}' "$("$SKETCH" diff --repo "$R" | jq -c .)"
}

test_diff_keeps_the_artisans_corrections_and_shows_what_the_repo_changed() {
  repo two-components
  # The Artisan filled api's blank journeys and renamed shop-web; the repo
  # then gained a worker component and dropped the Vercel config.
  "$SKETCH" scan --repo "$R" \
    | jq -c 'map(if .path=="api" then .journeys="Check out" else .component="storefront" end)' \
    | "$SKETCH" write --repo "$R"
  mkdir -p "$R/worker" && printf '[package]\nname = "mailer"\n' >"$R/worker/Cargo.toml"
  rm "$R/web/vercel.json"
  assert_eq '{"recorded":true,"added":[{"component":"mailer","path":"worker","stack":"Rust","io":"","journeys":"","deploy":""}],"removed":[],"changed":[{"path":"web","column":"deploy","recorded":"Vercel","scanned":""}]}' \
    "$("$SKETCH" diff --repo "$R" | jq -c .)"
}

test_diff_names_a_component_the_repo_dropped() {
  repo two-components
  "$SKETCH" scan --repo "$R" | "$SKETCH" write --repo "$R"
  rm -r "$R/api"
  assert_eq '[{"component":"api","path":"api","stack":"Go","io":"PostgreSQL","journeys":"","deploy":""}]' \
    "$("$SKETCH" diff --repo "$R" | jq -c .removed)"
}

# The skill (static, names not wording): listed in the README, and its text
# follows the journey step "Correct the architecture sketch".
SKILL="$PLUGIN_ROOT/skills/ci/SKILL.md"

test_the_skill_is_listed_in_the_readme() {
  grep -q '^- `/artisan-agent:ci`: ' "$PLUGIN_ROOT/../../README.md" || fail "README lists no /artisan-agent:ci"
  assert_eq "name: ci" "$(sed -n 2p "$SKILL")"
}

test_the_skill_follows_the_journey_step() {
  local text=
  text=$(cat "$SKILL")
  assert_contains "$text" "## Correct the architecture sketch"
  assert_contains "$text" "ci-sketch.sh scan"
  assert_contains "$text" "ci-sketch.sh diff"
  assert_contains "$text" "ci-sketch.sh write"
  assert_contains "$text" ".artisan-agent/ci.md"
  assert_contains "$text" "Approve the CI plan"
}

# The journey step reads the sketch from personas, ADRs and the README too:
# the skill reads them and fills a blank only where one states the cell.
test_the_skill_reads_personas_adrs_and_the_readme_for_stated_cells() {
  local text=
  text=$(cat "$SKILL")
  assert_contains "$text" "DESIGN_STANDARDS.md"
  assert_contains "$text" "docs/adr/"
  assert_contains "$text" "README"
  assert_contains "$text" "states it outright"
  assert_not_contains "$text" "Don't fill one from the README"
}
