# The CI provider contract (ADR 0007, #539): the tests every adapter behind
# scripts/ci-provider.sh passes. Not a test file itself: a provider's own test
# file (ci-provider-<name>.test.sh) defines the fixture hooks below and then
# sources this file, which adds the test_contract_* functions.
#
# Fixture hooks the provider's test file defines:
#   fixture_setup            a fresh provider and a git remote with a branch
#                            CONTRACT_REF at commit CONTRACT_SHA; exports what
#                            the dispatcher needs and sets CONTRACT_ARGS (the
#                            dispatcher's --provider/--repo/--workflow args),
#                            CONTRACT_DIR (a checkout holding CONTRACT_SHA)
#                            and CONTRACT_REMOTE (its remote, by name)
#   fixture_repo_url         points CONTRACT_REMOTE at a URL of the provider's
#                            and prints the repo identity it names
#   fixture_workflow KIND    writes a workflow definition and prints its path:
#                            startable (can be started by hand) or not
#   fixture_outcome O        the next started run concludes O: green, red,
#                            or never (it stays running)
#   fixture_params K...      the provider shows the named parameters of a run
#                            (GitHub: a run name carrying them)
#   fixture_log_text         a line the red run's log holds
#
# The run shape every adapter returns: {databaseId, headSha, status,
# conclusion, url}, status "completed" once it has a conclusion, which is
# "success" for green, "failure" for red, and null with no verdict.

CP="$PLUGIN_ROOT/scripts/ci-provider.sh"
cp_() { "$CP" "${CONTRACT_ARGS[@]}" "$@"; }

# contract_start [outcome] [key=value...]: start a run on CONTRACT_REF and
# print its handle (the run's JSON), as find-run lists it.
contract_start() {
  local o="${1:-green}" run=""
  shift || true
  fixture_outcome "$o"
  cp_ start "$CONTRACT_REF" "$@" || fail "start failed"
  run=$(cp_ find-run "$CONTRACT_REF" "$CONTRACT_SHA")
  [ -n "$run" ] || fail "find-run did not list the started run"
  printf '%s\n' "$run"
}

test_contract_capabilities_names_the_provider_and_each_optional_capability() {
  fixture_setup
  local c=""
  c=$(cp_ capabilities)
  assert_eq "$CONTRACT_PROVIDER" "$(jq -r .provider <<<"$c")"
  assert_eq "true true true true true" \
    "$(jq -r '[.rerun_failed, .test_report, .infra_signals, .runner_signals, .api_budget] | map(type == "boolean") | map(tostring) | join(" ")' <<<"$c")" \
    "every optional capability is answered true or false"
}

test_contract_start_returns_a_handle_for_exactly_the_commit() {
  fixture_setup
  local run=""
  run=$(contract_start green)
  assert_eq "$CONTRACT_SHA" "$(jq -r .headSha <<<"$run")"
  [ -n "$(jq -r '.databaseId // empty' <<<"$run")" ] || fail "the handle has no id"
}

test_contract_find_run_lists_nothing_for_a_commit_no_run_has() {
  fixture_setup
  contract_start green >/dev/null
  assert_eq "" "$(cp_ find-run "$CONTRACT_REF" 0000000000000000000000000000000000000000)"
}

test_contract_view_reads_a_green_run_as_completed_success() {
  fixture_setup
  local id="" v=""
  id=$(contract_start green | jq -r .databaseId)
  v=$(cp_ view "$id")
  assert_eq "completed success" "$(jq -r '"\(.status) \(.conclusion)"' <<<"$v")"
  assert_eq "$CONTRACT_SHA" "$(jq -r .headSha <<<"$v")"
}

test_contract_view_without_the_attempt_still_reads_the_run() {
  fixture_setup
  local id=""
  id=$(contract_start green | jq -r .databaseId)
  assert_eq success "$(cp_ view "$id" databaseId,conclusion --no-attempt | jq -r .conclusion)"
}

test_contract_view_reads_a_red_run_as_completed_failure() {
  fixture_setup
  local id=""
  id=$(contract_start red | jq -r .databaseId)
  assert_eq "completed failure" "$(cp_ view "$id" | jq -r '"\(.status) \(.conclusion)"')"
}

test_contract_view_reads_a_running_run_as_no_verdict_yet_and_started() {
  fixture_setup
  local id=""
  id=$(contract_start never | jq -r .databaseId)
  assert_eq "null" "$(cp_ view "$id" | jq -r '.conclusion')"
  assert_status 0 cp_ started "$id"
}

test_contract_cancel_stops_a_running_run_with_no_green_verdict() {
  fixture_setup
  local id=""
  id=$(contract_start never | jq -r .databaseId)
  assert_status 0 cp_ cancel "$id"
  local v=""
  v=$(cp_ view "$id")
  assert_eq completed "$(jq -r .status <<<"$v")"
  [ "$(jq -r .conclusion <<<"$v")" != success ] || fail "a cancelled run read green"
}

test_contract_failed_jobs_lists_the_red_runs_jobs_and_none_for_green() {
  fixture_setup
  local red="" green=""
  red=$(contract_start red | jq -r .databaseId)
  [ -n "$(cp_ failed-jobs "$red")" ] || fail "a red run lists no failed job"
  fixture_setup
  green=$(contract_start green | jq -r .databaseId)
  assert_eq "" "$(cp_ failed-jobs "$green")"
}

test_contract_log_reads_the_failed_jobs_log() {
  fixture_setup
  local id=""
  id=$(contract_start red | jq -r .databaseId)
  assert_contains "$(cp_ log "$id")" "$(fixture_log_text)"
}

test_contract_list_runs_gives_sha_result_and_timestamps() {
  fixture_setup
  local id="" runs=""
  id=$(contract_start green | jq -r .databaseId)
  runs=$(cp_ list-runs --limit 10)
  assert_eq "$CONTRACT_SHA success true" \
    "$(jq -r --arg id "$id" '.[] | select((.databaseId | tostring) == $id) | "\(.headSha) \(.conclusion) \((.createdAt | length > 0) and (.updatedAt | length > 0))"' <<<"$runs")"
}

test_contract_run_params_reads_the_parameters_a_run_was_started_with() {
  fixture_setup
  fixture_params macos
  local id=""
  id=$(contract_start green macos=false | jq -r .databaseId)
  assert_eq false "$(cp_ run-params "$id" | jq -r .macos)"
}

test_contract_list_runs_for_a_ref_lists_only_the_runs_started_on_it() {
  fixture_setup
  local id=""
  id=$(contract_start green | jq -r .databaseId)
  assert_eq "$id" "$(cp_ list-runs --ref "$CONTRACT_REF" --limit 10 | jq -r '[.[].databaseId] | join(" ")')"
  assert_eq 0 "$(cp_ list-runs --ref ci/no-such-ref --limit 10 | jq length)"
}

contract_tip() { git -C "$CONTRACT_DIR" ls-remote "$CONTRACT_REMOTE" "refs/heads/$1" | cut -f1; }

test_contract_push_branch_puts_the_commit_on_the_remote_and_delete_branch_removes_it() {
  fixture_setup
  assert_status 0 cp_ push-branch "$CONTRACT_DIR" "$CONTRACT_REMOTE" "$CONTRACT_SHA" ci/pushed
  assert_eq "$CONTRACT_SHA" "$(contract_tip ci/pushed)"
  assert_status 0 cp_ delete-branch "$CONTRACT_DIR" "$CONTRACT_REMOTE" ci/pushed
  assert_eq "" "$(contract_tip ci/pushed)"
  assert_status 1 cp_ delete-branch "$CONTRACT_DIR" "$CONTRACT_REMOTE" ci/pushed
}

test_contract_push_branch_moves_a_diverged_branch_only_with_force() {
  fixture_setup
  local other=""
  other=$(git -C "$CONTRACT_DIR" -c user.name=t -c user.email=t@t commit-tree "$CONTRACT_SHA^{tree}" -m other)
  assert_status 1 cp_ push-branch "$CONTRACT_DIR" "$CONTRACT_REMOTE" "$other" "$CONTRACT_REF"
  assert_eq "$CONTRACT_SHA" "$(contract_tip "$CONTRACT_REF")"
  assert_status 0 cp_ push-branch "$CONTRACT_DIR" "$CONTRACT_REMOTE" "$other" "$CONTRACT_REF" --force
  assert_eq "$other" "$(contract_tip "$CONTRACT_REF")"
}

test_contract_repo_id_reads_the_repo_a_remote_names() {
  fixture_setup
  local want=""
  want=$(fixture_repo_url)
  assert_eq "$want" "$(cp_ repo-id "$CONTRACT_DIR" "$CONTRACT_REMOTE")"
  assert_status 1 cp_ repo-id "$CONTRACT_DIR" no-such-remote
}

test_contract_manual_start_check_passes_only_a_workflow_that_can_be_started_by_hand() {
  fixture_setup
  assert_status 0 cp_ manual-start-check "$(fixture_workflow startable)"
  local f="" why="" rc=0
  f=$(fixture_workflow not)
  why=$(cp_ manual-start-check "$f") || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$why" "$f"
}

test_contract_an_unknown_operation_fails_as_unsupported() {
  fixture_setup
  assert_status 64 cp_ no-such-operation
}
