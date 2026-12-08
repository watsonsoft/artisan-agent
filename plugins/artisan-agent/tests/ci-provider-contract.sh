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
#   fixture_log_text         a line the red run's log holds, as it reads plain;
#                            the provider's own copy of it is coloured with
#                            terminal escape codes (#572)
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

test_contract_capabilities_names_the_provider_and_each_provider_feature() {
  fixture_setup
  local c=""
  c=$(cp_ capabilities)
  assert_eq "$CONTRACT_PROVIDER" "$(jq -r .provider <<<"$c")"
  assert_eq "true true true true true" \
    "$(jq -r '[.rerun_failed, .test_report, .infra_signals, .runner_signals, .api_budget] | map(type == "boolean") | map(tostring) | join(" ")' <<<"$c")" \
    "every provider feature is answered true or false"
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

test_contract_view_without_the_attempt_still_reads_the_run() {
  fixture_setup
  local id=""
  id=$(contract_start green)
  assert_eq success "$(cp_ view "$id" --no-attempt | jq -r .conclusion)"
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

test_contract_log_strips_terminal_escape_codes() {
  fixture_setup
  local id="" log=""
  id=$(contract_start red )
  log=$(cp_ log "$id")
  assert_contains "$log" "$(fixture_log_text)"
  case "$log" in *$'\x1b'*) fail "the log still holds an escape code" ;; esac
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

# --------------------------------------------------------- setup operations
# Further fixture hooks:
#   fixture_repo uses|plain  a fresh checkout dir that uses the provider, or
#                            one showing no sign of it; prints its path
#   fixture_starter          a starter folder holding one definition,
#                            gate.yml; prints its path

contract_files() { (cd "$1" && find . -type f -not -path './.git/*' | sort | xargs cksum 2>/dev/null); }

test_contract_detect_names_the_provider_only_for_a_repo_that_uses_it() {
  fixture_setup
  assert_eq "$CONTRACT_PROVIDER" "$(cp_ detect "$(fixture_repo uses)")"
  local plain=""
  plain=$(fixture_repo plain)
  assert_status 1 cp_ detect "$plain"
}

test_contract_detect_with_no_provider_named_asks_every_adapter() {
  fixture_setup
  assert_contains "$("$CP" detect "$(fixture_repo uses)")" "$CONTRACT_PROVIDER"
  local plain=""
  plain=$(fixture_repo plain)
  assert_status 1 "$CP" detect "$plain"
}

test_contract_install_starter_copies_the_definition_with_its_source_commit() {
  fixture_setup
  local d="" out=""
  d=$(fixture_repo plain)
  out=$(cp_ install-starter "$d" "$(fixture_starter)" abc1234)
  [ -f "$d/$out" ] || fail "no installed file at $out"
  assert_contains "$(cat "$d/$out")" abc1234
  assert_status 0 cp_ manual-start-check "$d/$out"
  assert_eq "$CONTRACT_PROVIDER" "$(cp_ detect "$d")"
}

test_contract_install_starter_never_overwrites() {
  fixture_setup
  local d="" s="" out="" before=""
  d=$(fixture_repo plain)
  s=$(fixture_starter)
  out=$(cp_ install-starter "$d" "$s" abc1234)
  echo mine >"$d/$out"
  before=$(contract_files "$d")
  assert_status 1 cp_ install-starter "$d" "$s" def5678
  assert_eq "$before" "$(contract_files "$d")"
}

test_contract_install_starter_fails_on_a_folder_with_no_definition() {
  fixture_setup
  local d=""
  d=$(fixture_repo plain)
  mkdir -p "$TEST_TMPDIR/empty-starter"
  assert_status 1 cp_ install-starter "$d" "$TEST_TMPDIR/empty-starter" abc1234
}

test_contract_schedule_check_writes_a_timed_definition_that_can_also_be_started() {
  fixture_setup
  local d="" out=""
  d=$(fixture_repo plain)
  out=$(cp_ schedule-check "$d" dependency-audit '17 5 * * 1' './audit.sh --all "x: y"')
  assert_contains "$(cat "$d/$out")" '17 5 * * 1'
  assert_contains "$(cat "$d/$out")" './audit.sh --all "x: y"'
  assert_status 0 cp_ manual-start-check "$d/$out"
}

test_contract_schedule_check_never_overwrites_and_refuses_a_bad_name_or_timer() {
  fixture_setup
  local d="" before=""
  d=$(fixture_repo plain)
  cp_ schedule-check "$d" audit '0 5 * * *' true >/dev/null
  before=$(contract_files "$d")
  assert_status 1 cp_ schedule-check "$d" audit '0 6 * * *' false
  assert_status 2 cp_ schedule-check "$d" '../audit' '0 5 * * *' true
  assert_status 2 cp_ schedule-check "$d" other 'daily' true
  assert_status 2 cp_ schedule-check "$d" other '0 5 * * *' $'a\nb'
  assert_eq "$before" "$(contract_files "$d")"
}

test_contract_checklist_prints_one_row_per_item_and_changes_nothing() {
  fixture_setup
  local d="" before="" out=""
  d=$(fixture_repo uses)
  before=$(contract_files "$d")
  out=$(cp_ checklist "$d")
  assert_contains "$out" "| Item | Status |"
  assert_eq 13 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "header, rule and 11 items"
  assert_eq "$before" "$(contract_files "$d")"
}
