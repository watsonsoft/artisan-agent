# The CI provider contract (ADR 0007, #539): the tests every adapter behind
# scripts/ci-provider.sh passes. Not a test file itself: a provider's own test
# file (ci-provider-<name>.test.sh) defines the fixture hooks below and then
# sources this file, which adds the test_contract_* functions.
#
# Fixture hooks the provider's test file defines:
#   fixture_setup            a fresh provider and a git remote with a branch
#                            CONTRACT_REF at commit CONTRACT_SHA; exports what
#                            the dispatcher needs and sets CONTRACT_ARGS (the
#                            dispatcher's --provider/--repo/--workflow args)
#   fixture_outcome O        the next started run concludes O: green, red,
#                            or never (it stays running)
#   fixture_params K...      the provider shows the named parameters of a run
#                            (GitHub: a run name carrying them)
#   fixture_log_text         a line the red run's log holds
#
# The run shape every adapter returns, in provider-neutral names (ADR 0007):
# {id, sha, status, conclusion, url}, status "completed" once it has a
# conclusion, which is "success" for green, "failure" for red, and null with
# no verdict.

CP="$PLUGIN_ROOT/scripts/ci-provider.sh"
cp_() { "$CP" "${CONTRACT_ARGS[@]}" "$@"; }

# contract_start [outcome] [key=value...]: start a run on CONTRACT_REF and
# print the handle start returns.
contract_start() {
  local o="${1:-green}" id=""
  shift || true
  fixture_outcome "$o"
  id=$(cp_ start "$CONTRACT_REF" "$@") || fail "start failed"
  [ -n "$id" ] || fail "start returned no handle"
  printf '%s\n' "$id"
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

test_contract_start_returns_the_handle_of_the_run_it_started() {
  fixture_setup
  local id="" v=""
  id=$(contract_start green)
  v=$(cp_ view "$id")
  assert_eq "$id $CONTRACT_SHA" "$(jq -r '"\(.id) \(.sha)"' <<<"$v")"
}

test_contract_start_twice_on_one_ref_returns_two_handles() {
  fixture_setup
  local a="" b=""
  a=$(contract_start green)
  b=$(contract_start green)
  [ "$a" != "$b" ] || fail "both starts returned $a"
}

test_contract_find_run_gives_the_started_runs_handle_for_its_commit() {
  fixture_setup
  local id=""
  id=$(contract_start green)
  assert_eq "$id $CONTRACT_SHA" "$(cp_ find-run "$CONTRACT_REF" "$CONTRACT_SHA" | jq -r '"\(.id) \(.sha)"')"
}

test_contract_find_run_lists_nothing_for_a_commit_no_run_has() {
  fixture_setup
  contract_start green >/dev/null
  assert_eq "" "$(cp_ find-run "$CONTRACT_REF" 0000000000000000000000000000000000000000)"
}

test_contract_view_names_the_runs_jobs_with_an_id_and_an_attempt() {
  fixture_setup
  local v=""
  v=$(cp_ view "$(contract_start red)")
  assert_eq "true true" "$(jq -r '"\((.jobs | length > 0) and all(.jobs[]; .id != null and .name != null)) \(.attempt >= 1)"' <<<"$v")"
}

test_contract_view_reads_a_green_run_as_completed_success() {
  fixture_setup
  local id="" v=""
  id=$(contract_start green)
  v=$(cp_ view "$id")
  assert_eq "completed success" "$(jq -r '"\(.status) \(.conclusion)"' <<<"$v")"
  assert_eq "$CONTRACT_SHA" "$(jq -r .sha <<<"$v")"
}

test_contract_view_reads_a_red_run_as_completed_failure() {
  fixture_setup
  local id=""
  id=$(contract_start red )
  assert_eq "completed failure" "$(cp_ view "$id" | jq -r '"\(.status) \(.conclusion)"')"
}

test_contract_view_reads_a_running_run_as_no_verdict_yet_and_started() {
  fixture_setup
  local id=""
  id=$(contract_start never )
  assert_eq "null" "$(cp_ view "$id" | jq -r '.conclusion')"
  assert_status 0 cp_ started "$id"
}

test_contract_cancel_stops_a_running_run_with_no_green_verdict() {
  fixture_setup
  local id=""
  id=$(contract_start never )
  assert_status 0 cp_ cancel "$id"
  local v=""
  v=$(cp_ view "$id")
  assert_eq completed "$(jq -r .status <<<"$v")"
  [ "$(jq -r .conclusion <<<"$v")" != success ] || fail "a cancelled run read green"
}

test_contract_failed_jobs_lists_the_red_runs_jobs_and_none_for_green() {
  fixture_setup
  local red="" green=""
  red=$(contract_start red )
  [ -n "$(cp_ failed-jobs "$red")" ] || fail "a red run lists no failed job"
  fixture_setup
  green=$(contract_start green )
  assert_eq "" "$(cp_ failed-jobs "$green")"
}

test_contract_log_reads_the_failed_jobs_log() {
  fixture_setup
  local id=""
  id=$(contract_start red )
  assert_contains "$(cp_ log "$id")" "$(fixture_log_text)"
}

test_contract_list_runs_gives_sha_result_and_timestamps() {
  fixture_setup
  local id="" runs=""
  id=$(contract_start green )
  runs=$(cp_ list-runs --limit 10)
  assert_eq "$CONTRACT_SHA success true" \
    "$(jq -r --arg id "$id" '.[] | select((.id | tostring) == $id) | "\(.sha) \(.conclusion) \((.created_at | length > 0) and (.updated_at | length > 0))"' <<<"$runs")"
}

test_contract_run_params_reads_the_parameters_a_run_was_started_with() {
  fixture_setup
  fixture_params macos
  local id=""
  id=$(contract_start green macos=false )
  assert_eq false "$(cp_ run-params "$id" | jq -r .macos)"
}

test_contract_an_unknown_operation_fails_as_unsupported() {
  fixture_setup
  assert_status 64 cp_ no-such-operation
}
