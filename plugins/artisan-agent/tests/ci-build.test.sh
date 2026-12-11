# ci.sh build and ci.sh pr (#555): the harness /artisan-agent:ci installs on a
# new repo, proves, and offers as one PR. Runs on a fixture repo with a local
# bare origin, stub scanners, node and npm on PATH, and a stub gh.

CI="$PLUGIN_ROOT/skills/ci/scripts/ci.sh"
SKETCH="$PLUGIN_ROOT/skills/ci/scripts/ci-sketch.sh"
CHECKS="$PLUGIN_ROOT/scripts/checks.sh"

setup() {
  R="$TEST_TMPDIR/shop"
  BIN="$TEST_TMPDIR/bin"
  mkdir -p "$R" "$BIN"
  # Stub tools: each fails when the deliberate break's marker is in the tree.
  stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$BIN/$1"; chmod +x "$BIN/$1"; }
  tree_has() { printf 'grep -rqE --exclude-dir=node_modules --exclude-dir=.git %s . && { echo "%s: found"; exit 1; }; exit 0' "'$1'" "$2"; }
  stub eslint "$(tree_has 'unusedBreak' eslint)"
  stub tsc "$(tree_has 'brokenType' tsc)"
  stub semgrep "$(tree_has 'eval\(' semgrep)"
  stub gitleaks "$(tree_has 'AKIA[A-Z0-9]{16}' gitleaks)"
  stub npm 'case "$1" in install|i) echo "{}" > package-lock.json ;; esac; exit 0'
  stub npx 'while [ "${1:-}" = --no-install ]; do shift; done; exec "$@"'
  # node is a stub too: the CI image has no Node. It passes unless the smoke test's assertion was inverted.
  stub node 'grep -q ", 3)" test/smoke.test.js 2>/dev/null && { echo "node --test: assertion failed"; exit 1; }; exit 0'
  export PATH="$BIN:$PATH"
  git -C "$R" init -q -b main
  git -C "$R" config user.email t@example.com
  git -C "$R" config user.name t
  git init -q --bare "$TEST_TMPDIR/origin.git"
  git -C "$R" remote add origin "$TEST_TMPDIR/origin.git"
  echo '# shop' >"$R/README.md"
  echo '[{"component":"shop","path":".","stack":"Node.js","io":"","journeys":""}]' | "$SKETCH" write --repo "$R"
  git -C "$R" add -A
  git -C "$R" commit -qm init
  export ARTISAN_TEAM_CACHE="$TEST_TMPDIR/teamcache"
}

build() { OUT=$("$CI" build --repo "$R" 2>"$TEST_TMPDIR/err") || { cat "$TEST_TMPDIR/err" >&2; fail "ci.sh build exited $?"; }; }

status_of() { # tool-or-command fragment -> status
  jq -r --arg c "$1" '(.installed[] | select(.command | contains($c)) | .status) // "absent"' <<<"$OUT" | head -1
}

test_on_a_fixture_new_repo_every_planned_check_is_installed_and_proven() {
  setup
  build
  assert_eq proven "$(status_of 'eslint')"
  assert_eq proven "$(status_of 'tsc')"
  assert_eq proven "$(status_of 'node --test')"
  assert_eq proven "$(status_of 'semgrep')"
  assert_eq proven "$(status_of 'gitleaks')"
  assert_eq proven "$(status_of 'quarantine-check.sh')"
  for f in test/smoke.test.js eslint.config.js tsconfig.json quarantine.txt .artisan-agent/coverage-floor \
    .artisan-agent/ci/coverage-ratchet.sh .artisan-agent/ci/quarantine-check.sh .github/workflows/ci.yml; do
    [ -f "$R/$f" ] || fail "no $f in the new repo"
  done
  assert_eq 80 "$(cat "$R/.artisan-agent/coverage-floor")"
  assert_eq artisan/ci-harness "$(git -C "$R" rev-parse --abbrev-ref HEAD)"
  [ -z "$(git -C "$R" status --porcelain)" ] || fail "the harness left uncommitted changes"
  # Every check is recorded, and the recorded checks parse.
  (cd "$R" && "$CHECKS" json) >"$TEST_TMPDIR/checks.json" || fail "checks.sh can't read what build wrote"
  assert_eq 0 "$(jq '.unwaived | length' "$TEST_TMPDIR/checks.json")"
  jq -e '.checks | map(select(.proven_on != null)) | length >= 6' "$TEST_TMPDIR/checks.json" >/dev/null || fail "proven checks not recorded"
}

test_a_check_that_cannot_be_proven_here_is_unproven_and_waived_never_dropped() {
  setup
  build
  # No osv-scanner on this machine's PATH.
  assert_eq unproven "$(status_of 'dependency-audit.sh gate')"
  jq -e '.checks[] | select(.command | contains("dependency-audit.sh gate")) | .unproven and .waiver' \
    <(cd "$R" && "$CHECKS" json) >/dev/null || fail "the audit isn't recorded unproven with a waiver"
  [ -f "$R/.github/workflows/scheduled-dependency-audit.yml" ] || fail "no scheduled full audit"
}

test_an_empty_repo_gets_the_no_code_yet_coverage_waiver() {
  setup
  build
  assert_eq unproven "$(status_of 'experimental-test-coverage')"
  assert_eq "no code yet" "$(jq -r '.installed[] | select(.command | contains("experimental-test-coverage")) | .because' <<<"$OUT")"
  jq -e '.checks[] | select(.command | contains("experimental-test-coverage")) | .waiver == "no code yet"' \
    <(cd "$R" && "$CHECKS" json) >/dev/null || fail "coverage has no \"no code yet\" waiver"
  assert_eq "[]" "$(jq -c .tickets <<<"$OUT")"
}

test_existing_code_without_tests_becomes_ready_for_agent_tickets() {
  setup
  mkdir -p "$R/src"
  echo 'exports.add = (a, b) => a + b;' >"$R/src/add.js"
  git -C "$R" add -A && git -C "$R" commit -qm code
  build
  assert_eq "Tests for src/add.js" "$(jq -r '.tickets[].title' <<<"$OUT")"

}

test_the_starter_pins_every_third_party_action_by_sha() {
  setup
  build
  local uses=""
  uses=$(grep -hE '^[[:space:]]*-?[[:space:]]*uses:' "$R"/.github/workflows/*.yml || true)
  [ -n "$uses" ] || fail "the starter uses no action at all"
  grep -vqE 'uses: [^@ ]+@[0-9a-f]{40}( |$)' <<<"$uses" && fail "an action isn't pinned by SHA: $uses"
  grep -q 'node --test' "$R/.github/workflows/ci.yml" || fail "the gate doesn't run the recorded checks"
}

test_run_alone_the_skill_opens_its_own_pr() {
  setup
  build
  local gh="$TEST_TMPDIR/gh"
  printf '#!/usr/bin/env bash\necho "$@" >>"%s/gh.log"\necho https://example.com/pr/1\n' "$TEST_TMPDIR" >"$gh"
  chmod +x "$gh"
  local out=""
  out=$(GH_BIN="$gh" "$CI" pr --repo "$R") || fail "ci.sh pr failed"
  assert_contains "$out" "https://example.com/pr/1"
  git -C "$TEST_TMPDIR/origin.git" rev-parse --verify -q artisan/ci-harness >/dev/null || fail "the branch wasn't pushed"
  grep -q 'pr create' "$TEST_TMPDIR/gh.log" || fail "no PR was opened"
}

test_the_pr_a_rerun_opens_rewrites_old_config_keys() {
  setup
  build
  printf 'max_agents: 3\nci_gate:\n  fallback_host: build-box\n' >"$R/.artisan-agent/config.yml"
  git -C "$R" add -A && git -C "$R" commit -qm "old key"
  local gh="$TEST_TMPDIR/gh"
  printf '#!/usr/bin/env bash\necho https://example.com/pr/1\n' >"$gh"; chmod +x "$gh"
  export HOME="$TEST_TMPDIR/home" CLAUDE_CONFIG_DIR="$TEST_TMPDIR/home/.claude"; mkdir -p "$HOME"
  GH_BIN="$gh" "$CI" pr --repo "$R" >/dev/null || fail "ci.sh pr failed"
  assert_eq "max_agents: 3
ci_gate:" "$(git -C "$TEST_TMPDIR/origin.git" show artisan/ci-harness:.artisan-agent/config.yml)"
}

test_the_gate_has_a_lockfile_for_npm_ci_even_with_no_dev_dependencies() {
  setup
  build
  [ -f "$R/package-lock.json" ] || fail "no package-lock.json, so the workflow's npm ci fails"
}

test_a_test_folder_file_is_not_existing_code_and_a_tested_file_gets_no_ticket() {
  setup
  mkdir -p "$R/src" "$R/tests"
  echo 'exports.a = 1;' >"$R/src/a.js"
  echo 'exports.b = 1;' >"$R/src/b.ts"
  echo "require('../src/a');" >"$R/src/a.test.js"
  echo 'helper' >"$R/tests/helper.js"
  git -C "$R" add -A && git -C "$R" commit -qm code
  build
  assert_eq "Tests for src/b.ts" "$(jq -r '.tickets[].title' <<<"$OUT")"
}
