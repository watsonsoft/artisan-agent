# The GitHub Actions adapter behind scripts/ci-provider.sh (#539) passes the
# provider contract (ci-provider-contract.sh) against the fake gh, and the
# dispatcher picks the provider from ci_gate.provider, github-actions when a
# project names none.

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
  export PATH
  CONTRACT_ARGS=(--provider github-actions --repo local/sample --workflow ci.yml)
  printf '%s\t\t%s\n' "bash 5.2" "not ok 1 contract test fails" >"$FAKE_GH_DIR/ci-log-failed"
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

# shellcheck source=ci-provider-contract.sh
source "$TESTS_DIR/ci-provider-contract.sh"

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
