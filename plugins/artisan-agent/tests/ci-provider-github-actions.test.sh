# The GitHub Actions adapter behind scripts/ci-provider.sh (#539) passes the
# provider contract (ci-provider-contract.sh) against the fake gh, and the
# dispatcher picks the provider from ci_gate.provider, github-actions when a
# project names none, and errors out when it can't read the config.

CONTRACT_PROVIDER=github-actions

fixture_setup() {
  local p="$TEST_TMPDIR/contract-src" origin="$TEST_TMPDIR/contract-origin.git"
  rm -rf "$p" "$origin"
  export FAKE_GH_DIR="$TEST_TMPDIR/gh-contract-$RANDOM"
  mkdir -p "$FAKE_GH_DIR" "$p"
  git -C "$p" init -q -b main
  echo one >"$p/file"
  git -C "$p" add -A && git -C "$p" -c user.name=t -c user.email=t@t commit -q -m base
  git clone -q --bare "$p" "$origin"
  CONTRACT_REF=ci/contract
  git -C "$p" push -q "$origin" "HEAD:refs/heads/$CONTRACT_REF"
  git -C "$p" remote add origin "$origin"
  CONTRACT_DIR=$p CONTRACT_REMOTE=origin
  CONTRACT_SHA=$(git -C "$p" rev-parse HEAD)
  export FAKE_GH_REMOTE="$origin"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  export PATH ARTISAN_CI_START_POLL_SECONDS=0 ARTISAN_CI_START_FIND_SECONDS=5
  CONTRACT_ARGS=(--provider github-actions --repo local/sample --workflow ci.yml)
  # Colour (CSI), a charset reset and a hyperlink (OSC), as test runners print.
  printf '%s\t\t%s\n' "bash 5.2" $'\e[1;31mnot ok\e(B\e[m 1 \e]8;;file:///t\acontract test\e]8;;\e\\ fails\e[0K' >"$FAKE_GH_DIR/ci-log-failed"
}

fixture_outcome() {
  case "$1" in
    green) echo success ;;
    red) echo failure ;;
    never) echo never ;;
  esac >"$FAKE_GH_DIR/ci-outcome"
}

fixture_params() {
  local k="" name="ci (" sep="" defs='{}'
  for k in "$@"; do
    name="$name$sep$k=\${{ inputs.$k }}" sep=", "
    defs=$(jq -c --arg k "$k" '. + {($k): "true"}' <<<"$defs")
  done
  printf '%s)\n' "$name" >"$FAKE_GH_DIR/ci-run-name"
  printf '%s\n' "$defs" >"$FAKE_GH_DIR/ci-input-defaults"
}

fixture_log_text() { echo "not ok 1 contract test fails"; }

fixture_repo_url() {
  git -C "$CONTRACT_DIR" remote set-url "$CONTRACT_REMOTE" git@github.com:local/sample.git
  echo local/sample
}

fixture_workflow() {
  local f="$TEST_TMPDIR/wf-$1.yml"
  case "$1" in
    startable) printf 'on:\n  workflow_dispatch:\n' ;;
    not) printf 'on:\n  push: # no workflow_dispatch here\n' ;;
  esac >"$f"
  echo "$f"
}

fixture_repo() {
  local d="$TEST_TMPDIR/repo-$1-$RANDOM"
  mkdir -p "$d"
  git -C "$d" init -q -b main
  if [ "$1" = uses ]; then
    mkdir -p "$d/.github/workflows"
    printf 'on:\n  push:\n' >"$d/.github/workflows/ci.yml"
  fi
  echo "$d"
}

fixture_starter() {
  local d="$TEST_TMPDIR/starter"
  mkdir -p "$d"
  printf 'name: gate\non:\n  workflow_dispatch:\n' >"$d/gate.yml"
  echo "$d"
}

# shellcheck source=ci-provider-contract.sh
source "$TESTS_DIR/ci-provider-contract.sh"

# --------------------------------------------------- the GitHub adapter's start

test_ci_provider_github_start_fails_when_no_new_run_is_listed_after_dispatch() {
  fixture_setup
  fixture_outcome green
  echo 0 >"$FAKE_GH_DIR/ci-list-blank-after"
  local rc=0 out="" err=""
  err=$(ARTISAN_CI_START_FIND_SECONDS=1 "$CP" "${CONTRACT_ARGS[@]}" start "$CONTRACT_REF" 2>&1 >/dev/null) || rc=$?
  out=$(ARTISAN_CI_START_FIND_SECONDS=1 "$CP" "${CONTRACT_ARGS[@]}" start "$CONTRACT_REF" 2>/dev/null) || true
  assert_eq 76 "$rc" "dispatched, with no handle: the run may still start"
  assert_eq "" "$out" "no handle"
  assert_contains "$err" "listed no new run"
}

test_ci_provider_github_start_dispatches_nothing_when_it_cannot_list_the_refs_runs_first() {
  fixture_setup
  contract_start green >/dev/null
  # A gh whose run list fails: start can't tell the old run from a new one.
  local wrap="$TEST_TMPDIR/gh-list-fails"
  mkdir -p "$wrap"
  printf '#!/usr/bin/env bash\n[ "$1 $2" != "run list" ] || exit 1\nexec "%s" "$@"\n' "$TESTS_DIR/fixtures/fake-gh/gh" >"$wrap/gh"
  chmod +x "$wrap/gh"
  local rc=0 out=""
  out=$(PATH="$wrap:$PATH" "$CP" "${CONTRACT_ARGS[@]}" start "$CONTRACT_REF" 2>/dev/null) || rc=$?
  assert_eq 1 "$rc"
  assert_eq "" "$out" "no handle, least of all the old run's"
  assert_eq 1 "$(ls "$FAKE_GH_DIR"/run-*.json | wc -l | tr -d ' ')" "no second dispatch"
}

test_ci_provider_github_start_skips_a_run_already_on_the_ref() {
  fixture_setup
  local a="" b=""
  a=$(contract_start green)
  b=$(contract_start red)
  assert_eq failure "$(cp_ view "$b" | jq -r .conclusion)"
  assert_eq success "$(cp_ view "$a" | jq -r .conclusion)"
}

# --------------------------------------------------- the GitHub adapter's log

test_ci_provider_github_log_reads_through_a_gh_with_no_escape_flag() {
  # gh 2.46 prints escape codes as they are and rejects the flag.
  fixture_setup
  touch "$FAKE_GH_DIR/gh-old"
  local id=""
  id=$(contract_start red)
  assert_contains "$(cp_ log "$id")" "$(fixture_log_text)"
}

# --------------------------------------------------- choosing the provider

cp_project() { # config.yml body
  P="$TEST_TMPDIR/project"
  mkdir -p "$P/.artisan-agent"
  git -C "$P" init -q -b main
  printf '%s' "$1" >"$P/.artisan-agent/config.yml"
}

test_ci_provider_a_project_with_a_workflow_and_no_provider_is_github_actions() {
  cp_project $'ci_gate:\n  workflow: ci.yml\n'
  assert_eq github-actions "$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" provider)"
}

test_ci_provider_reads_ci_gate_provider_from_the_config() {
  cp_project $'ci_gate:\n  workflow: ci.yml\n  provider: github-actions\n'
  assert_eq github-actions "$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" provider)"
}

test_ci_provider_a_project_with_no_config_file_is_github_actions() {
  P="$TEST_TMPDIR/project"
  mkdir -p "$P"
  git -C "$P" init -q -b main
  assert_eq github-actions "$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" provider)"
}

test_ci_provider_a_config_it_cannot_read_is_an_error_not_github_actions() {
  cp_project $'ci_gate: [unclosed\n'
  local rc=0 out="" err=""
  err=$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" provider 2>&1 >/dev/null) || rc=$?
  out=$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" provider 2>/dev/null) || true
  assert_eq 2 "$rc"
  assert_eq "" "$out" "no provider printed"
  assert_contains "$err" "could not read the project's config"
}

test_ci_provider_an_operation_with_an_unreadable_config_fails_before_reaching_ci() {
  cp_project $'ci_gate: [unclosed\n'
  local rc=0
  (cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" --repo a/b --workflow ci.yml capabilities >/dev/null 2>&1) || rc=$?
  assert_eq 2 "$rc"
}

test_ci_provider_a_provider_with_no_adapter_fails_naming_it() {
  cp_project $'ci_gate:\n  workflow: ci.yml\n  provider: jenkins\n'
  local rc=0 err=""
  err=$(cd "$P" && "$PLUGIN_ROOT/scripts/ci-provider.sh" --repo a/b --workflow ci.yml capabilities 2>&1 >/dev/null) || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$err" "jenkins"
}

test_ci_provider_repo_id_reads_an_https_github_url() {
  fixture_setup
  git -C "$CONTRACT_DIR" remote set-url origin https://github.com/local/sample.git
  assert_eq local/sample "$(cp_ repo-id "$CONTRACT_DIR" origin)"
}

test_ci_provider_a_sweep_takes_the_provider_of_the_checkout_it_sweeps() {
  fixture_setup
  git -C "$CONTRACT_DIR" push -q origin "HEAD:refs/heads/ci/run1-left"
  cp_project $'ci_gate:\n  workflow: ci.yml\n  provider: jenkins\n'
  assert_eq "deleted ci/run1-left" \
    "$(cd "$P" && "$PLUGIN_ROOT/scripts/merge-gate.sh" sweep --prefix ci/run1- --dir "$CONTRACT_DIR")"
}

# --------------------------------------------------- the merge gate's calls

test_ci_provider_the_merge_gate_makes_no_direct_github_call() {
  # whole-tree rule: merge-gate.sh reaches CI only through ci-provider.sh
  local hits=""
  hits=$(grep -nE '(^|[;&|(`$[:space:]])gh[[:space:]]+(api|run|workflow|pr|repo|release)\b' "$PLUGIN_ROOT/scripts/merge-gate.sh" \
    | grep -vE '^[0-9]+:[[:space:]]*#' | grep -vE '"[^"]*gh (run|workflow) [a-z]+[^"]*"' || true)
  assert_eq "" "$hits" "direct gh calls in merge-gate.sh"
}

test_ci_provider_the_workers_ci_run_and_its_check_make_no_direct_github_call() {
  # whole-tree rule: worker-ci.sh (which verify.sh reads CI through) and the
  # merge gate leave gh, branch pushes and github.com URLs to the adapter
  local hits=""
  hits=$(grep -nE '(^|[;&|(`$[:space:]])gh[[:space:]]+(api|run|workflow|pr|repo|release)\b|github\.com|git[^|]*[[:space:]]push[[:space:]]' \
      "$PLUGIN_ROOT/scripts/worker-ci.sh" "$PLUGIN_ROOT/scripts/merge-gate.sh" \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE '"[^"]*gh (run|workflow) [a-z]+[^"]*"' || true)
  assert_eq "" "$hits" "direct GitHub calls"
}

test_ci_provider_the_workers_ci_run_and_its_check_use_the_projects_provider() {
  cp_project $'ci_gate:\n  workflow: ci.yml\n  provider: jenkins\n'
  local err=""
  err=$(cd "$P" && "$PLUGIN_ROOT/scripts/worker-ci.sh" check --repo a/b --run-id 1 --sha abc 2>&1 >/dev/null) || true
  assert_contains "$err" 'no adapter for CI provider "jenkins"'
}

test_ci_provider_the_merge_gate_reaches_ci_through_the_projects_provider() {
  cp_project $'ci_gate:\n  workflow: ci.yml\n  provider: jenkins\n'
  local err=""
  err=$(cd "$P" && "$PLUGIN_ROOT/scripts/merge-gate.sh" minutes --repo a/b --workflow ci.yml 2>&1 >/dev/null) || true
  assert_contains "$err" 'no adapter for CI provider "jenkins"'
}

# ------------------------------------------- the GitHub adapter's setup operations

test_ci_provider_github_detects_a_github_remote_with_no_workflow_yet() {
  fixture_setup
  local d="" url=""
  d=$(fixture_repo plain)
  git -C "$d" remote add origin https://example.com/github.com/o/n.git
  assert_status 1 cp_ detect "$d"
  git -C "$d" remote set-url origin https://notgithub.com/o/n.git
  assert_status 1 cp_ detect "$d"
  for url in git@github.com:o/n.git https://github.com/o/n ssh://git@github.com/o/n.git https://x-access-token:t@github.com/o/n; do
    git -C "$d" remote set-url origin "$url"
    assert_eq github-actions "$(cp_ detect "$d")" "$url"
  done
}

test_ci_provider_github_scheduled_check_files_one_ticket_only_when_the_check_is_red() {
  fixture_setup
  local d="" y=""
  d=$(fixture_repo plain)
  y=$(cat "$d/$(cp_ schedule-check "$d" audit '0 5 * * *' ./audit.sh)")
  assert_contains "$y" "issues: write"
  assert_contains "$y" "if: failure() && steps.check.outcome == 'failure'"
  # Run the ticket step itself against a stand-in gh.
  local bin="$TEST_TMPDIR/bin" step="$TEST_TMPDIR/step.sh"
  mkdir -p "$bin"
  printf '%s\n' '#!/usr/bin/env bash' \
    'case "$*" in *--paginate*) cat "$OPEN" ;; *) echo "$*" >>"$CALLS" ;; esac' >"$bin/gh"
  chmod +x "$bin/gh"
  printf '%s\n' "$y" | awk '/- name: File a ticket/ { on = 1 } on && body { sub(/^          /, ""); print } on && /run: \|/ { body = 1 }' >"$step"
  export OPEN="$TEST_TMPDIR/open" CALLS="$TEST_TMPDIR/calls"
  : >"$OPEN"; : >"$CALLS"
  (cd "$TEST_TMPDIR" && PATH="$bin:$PATH" GITHUB_REPOSITORY=o/n RUN_URL=u RUNNER_TEMP="$TEST_TMPDIR" bash -e "$step") || fail "the step failed"
  assert_contains "$(cat "$CALLS")" "repos/o/n/issues"
  assert_contains "$(cat "$CALLS")" "title=Scheduled check red: audit"
  assert_contains "$(cat "$CALLS")" "labels[]=needs-triage"
  : >"$CALLS"
  echo "Scheduled check red: audit" >"$OPEN"
  (cd "$TEST_TMPDIR" && PATH="$bin:$PATH" GITHUB_REPOSITORY=o/n RUN_URL=u RUNNER_TEMP="$TEST_TMPDIR" bash -e "$step") || fail "the step failed"
  assert_eq "" "$(cat "$CALLS")" "an open ticket is not filed twice"
}

test_ci_provider_github_checklist_output_is_unchanged_through_the_adapter() {
  fixture_setup
  local f=""
  for f in riley claudia none; do
    assert_eq "$(cat "$TESTS_DIR/fixtures/ci-checklist-expected/$f.md")" \
      "$(cp_ checklist "$TESTS_DIR/fixtures/ci-checklist/$f")" "$f"
  done
}

test_ci_provider_github_detects_the_ssh_over_443_and_capitalised_hosts() {
  fixture_setup
  local d="" url=""
  d=$(fixture_repo plain)
  git -C "$d" remote add origin x
  for url in ssh://git@ssh.github.com:443/o/n.git git@GitHub.com:o/n.git; do
    git -C "$d" remote set-url origin "$url"
    assert_eq github-actions "$(cp_ detect "$d")" "$url"
  done
}

test_ci_provider_github_detect_with_no_directory_reads_the_current_one() {
  fixture_setup
  local d=""
  d=$(fixture_repo uses)
  assert_eq github-actions "$(cd "$d" && cp_ detect)"
}

test_ci_provider_github_setup_writes_never_follow_a_dangling_link() {
  fixture_setup
  local d="" out="$TEST_TMPDIR/outside"
  d=$(fixture_repo plain)
  mkdir -p "$d/.github/workflows"
  ln -s "$out" "$d/.github/workflows/gate.yml"
  ln -s "$out" "$d/.github/workflows/scheduled-audit.yml"
  assert_status 1 cp_ install-starter "$d" "$(fixture_starter)" abc1234
  assert_status 1 cp_ schedule-check "$d" audit '0 5 * * *' true
  [ ! -e "$out" ] || fail "wrote through the link"
}

test_ci_provider_github_scheduled_check_clones_the_whole_history() {
  fixture_setup
  local d="" y=""
  d=$(fixture_repo plain)
  y=$(cat "$d/$(cp_ schedule-check "$d" secrets '0 5 * * *' ./scan.sh)")
  case "$y" in *--depth*) fail "a shallow clone hides history from the check" ;; esac
}
