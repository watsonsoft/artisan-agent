#!/usr/bin/env bash
# templates/ci/dependency-audit.sh (#557): the check a project copies to audit
# the dependencies a change adds or bumps at the gate, and all of them on a timer.

AUDIT="$PLUGIN_ROOT/templates/ci/dependency-audit.sh"

# A stand-in for OSV-Scanner on PATH, with its JSON shape and exit statuses
# (v2: 1 when it found something). A deps.lock holds "name version" lines and
# $FEED the advisories known today as "name version" lines.
toy_project() {
  export FEED="$TEST_TMPDIR/feed"
  : >"$FEED"
  mkdir "$TEST_TMPDIR/bin"
  cat >"$TEST_TMPDIR/bin/osv-scanner" <<'TOOL'
#!/usr/bin/env bash
find "$PWD" -name deps.lock | sort | while read -r lock; do
  grep -x -F -f "$FEED" "$lock" | jq -R -s --arg path "$lock" '{source: {path: $path, type: "lockfile"},
    packages: [split("\n")[] | select(. != "") | split(" ")
      | {package: {name: .[0], version: .[1], ecosystem: "npm"}, groups: [{ids: ["GHSA-\(.[0])"]}]}]}'
done | jq -s '{results: map(select(.packages != []))}' >"$FEED.out"
cat "$FEED.out"
jq -e '.results == []' "$FEED.out" >/dev/null || exit 1
TOOL
  chmod +x "$TEST_TMPDIR/bin/osv-scanner"
  PATH="$TEST_TMPDIR/bin:$PATH"
  git init -q -b main repo
  cd repo || fail "no repo"
  git config user.email t@example.com
  git config user.name t
  printf 'left-pad 1.0.0\n' >deps.lock
  git add deps.lock
  git commit -q -m base
  git checkout -q -b change
}

commit() { git add -A && git commit -q -m "$1"; }

test_a_change_adding_a_known_vulnerable_dependency_fails_the_gate() {
  local out=""
  toy_project
  echo 'lodash 4.17.15' >"$FEED"
  echo 'lodash 4.17.15' >>deps.lock
  commit add
  assert_status 1 "$AUDIT" gate --base main
  out=$("$AUDIT" gate --base main 2>&1) || true
  assert_contains "$out" "lodash 4.17.15"
  assert_contains "$out" "GHSA-lodash"
}

test_a_new_advisory_against_an_existing_dependency_does_not_fail_the_gate() {
  toy_project
  echo 'left-pad 1.0.0' >"$FEED"
  echo 'is-odd 3.0.0' >>deps.lock
  commit add
  assert_status 0 "$AUDIT" gate --base main
}

test_a_bump_to_a_vulnerable_version_fails_uncommitted_too() {
  toy_project
  echo 'left-pad 1.1.0' >"$FEED"
  echo 'left-pad 1.1.0' >deps.lock
  assert_status 1 "$AUDIT" gate --base main
}

test_the_same_vulnerable_dependency_added_to_another_lockfile_fails() {
  toy_project
  echo 'left-pad 1.0.0' >"$FEED"
  mkdir web
  cp deps.lock web/deps.lock
  commit web
  assert_status 1 "$AUDIT" gate --base main
}

test_the_gate_compares_with_origins_default_branch_or_the_pull_requests_base() {
  toy_project
  echo 'lodash 4.17.15' >"$FEED"
  echo 'lodash 4.17.15' >>deps.lock
  commit add
  git update-ref refs/remotes/origin/main main
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  assert_status 1 env -u GITHUB_BASE_REF "$AUDIT" gate
  git update-ref refs/remotes/origin/release HEAD
  echo 'is-odd 3.0.0' >>deps.lock
  commit later
  assert_status 0 env GITHUB_BASE_REF=release "$AUDIT" gate
}

# actions/checkout sets no origin/HEAD, and on a push to main the tree is its
# own merge base.
test_a_push_to_main_audits_what_its_last_commit_added() {
  toy_project
  echo 'lodash 4.17.15' >"$FEED"
  git checkout -q main
  echo 'lodash 4.17.15' >>deps.lock
  commit add
  git update-ref refs/remotes/origin/main HEAD
  assert_status 1 env -u GITHUB_BASE_REF "$AUDIT" gate
}

test_a_renamed_lockfile_adds_no_dependency() {
  toy_project
  echo 'left-pad 1.0.0' >"$FEED"
  mkdir web
  git mv deps.lock web/deps.lock
  commit move
  assert_status 0 "$AUDIT" gate --base main
}

test_a_lockfile_left_out_of_archives_is_still_compared() {
  toy_project
  echo 'left-pad 1.0.0' >"$FEED"
  echo 'deps.lock export-ignore' >.gitattributes
  commit attributes
  git branch -f main HEAD
  echo 'is-odd 3.0.0' >>deps.lock
  commit add
  assert_status 0 "$AUDIT" gate --base main
}

test_an_audit_that_cannot_run_is_never_a_pass() {
  toy_project
  assert_status 2 "$AUDIT" gate --base no-such-ref
  printf '#!/usr/bin/env bash\nexit 127\n' >"$TEST_TMPDIR/bin/osv-scanner"
  assert_status 2 "$AUDIT" gate --base main
  assert_status 2 "$AUDIT" full
}

# AC3: the scheduled check is the full audit under ci-provider.sh's timer (#552),
# run here step by step as the runner would.
test_the_scheduled_full_audit_files_a_ticket_when_red() {
  local workflow="" status=0
  toy_project
  echo 'left-pad 1.0.0' >"$FEED"
  assert_status 0 "$AUDIT" gate --base main
  assert_status 1 "$AUDIT" full
  mkdir ci
  cp "$AUDIT" ci/
  workflow=$("$PLUGIN_ROOT/scripts/ci-provider.sh" schedule-check . dependency-audit '17 5 * * 1' 'bash ci/dependency-audit.sh full')
  step() { awk -v name="- name: $1" 'index($0, name) { on = 1; next } on && /- name:/ { exit }
    on && body { sub(/^          /, ""); print } on && /run: \|/ { body = 1 }' "$workflow"; }
  bash -e -c "$(step 'Run the check')" 2>/dev/null || status=$?
  assert_eq 1 "$status" "the check step is red"
  printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *--paginate*) ;; *) echo "$*" >>"$TEST_TMPDIR/calls" ;; esac' >"$TEST_TMPDIR/bin/gh"
  chmod +x "$TEST_TMPDIR/bin/gh"
  TEST_TMPDIR="$TEST_TMPDIR" GITHUB_REPOSITORY=o/n RUN_URL=u RUNNER_TEMP="$TEST_TMPDIR" \
    GITHUB_STEP_SUMMARY="$TEST_TMPDIR/summary" bash -e -c "$(step 'File a ticket')"
  assert_contains "$(cat "$TEST_TMPDIR/calls")" "title=Scheduled check red: dependency-audit"
}

# A runner with no osv-scanner: the download gets $SERVED, whatever it asks for.
no_scanner() {
  toy_project
  mv "$TEST_TMPDIR/bin/osv-scanner" "$TEST_TMPDIR/served"
  export SERVED="$TEST_TMPDIR/served" REAL_PYTHON=""
  REAL_PYTHON=$(command -v python3)
  printf '%s\n' '#!/usr/bin/env bash' 'exec "$REAL_PYTHON" "$1" "$2" "$3" "file://$SERVED" "${@:5}"' >"$TEST_TMPDIR/bin/python3"
  chmod +x "$TEST_TMPDIR/bin/python3"
  PATH="$TEST_TMPDIR/bin:/usr/bin:/bin" # so an installed osv-scanner is not found
}

test_a_download_that_is_not_the_pinned_release_is_never_run() {
  local out="" status=0
  no_scanner
  printf '#!/usr/bin/env bash\ntouch "%s/ran"\n' "$TEST_TMPDIR" >"$SERVED"
  out=$("$AUDIT" full 2>&1) || status=$?
  assert_eq 2 "$status"
  assert_contains "$out" "checksum"
  [ ! -e "$TEST_TMPDIR/ran" ] || fail "ran an unchecked download"
}
