# The estimated finish (#996): the clock time wave.sh status expects the run to
# end, and one line of what that rests on.

. "$TESTS_DIR/helpers/run-state.sh"

set_state() {
  jq "$@" "$RUN_DIR/state.json" >"$RUN_DIR/state.json.tmp" && mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
}

# 1796000000 is 2026-11-30 00:53:20 UTC.
T=1796000000
estimate() { TZ=UTC ARTISAN_NOW=$((T + ${1:-0})) "$SCRIPTS/stages.sh" estimate "$RUN_DIR"; }

# #10 merged: built in 20m, verified in 2m, gated in 8m. #11 has been building
# for 5m; #12 and #13 are queued, #12 sharing a file with #11.
seeded_run() {
  init_run '["10", "11", "12", "13"]'
  set_state --argjson t "$T" '
      .events = [{at: ($t - 3600), event: "integration"},
        {at: ($t - 2400), event: "dispatch", ticket: "10", attempt: 1},
        {at: ($t - 1200), event: "result", ticket: "10", attempt: 1},
        {at: ($t - 1140), event: "verify", ticket: "10", attempt: 1},
        {at: ($t - 1080), event: "verified", ticket: "10", attempt: 1, verdict: "pass"},
        {at: ($t - 960), event: "merge-gate", ticket: "10", tickets: ["10"], attempt: 1},
        {at: ($t - 480), event: "merge", ticket: "10"},
        {at: ($t - 300), event: "dispatch", ticket: "11", attempt: 1}]
    | .tickets["10"] += {status: "merged", attempts: 1}
    | .tickets["11"] += {status: "in_flight", attempts: 1}
    | .plan.max_agents = 5
    | .plan.tickets["11"].expected_files = ["a.sh"]
    | .plan.tickets["12"].expected_files = ["a.sh"]
    | .plan.tickets["13"].expected_files = ["b.sh"]'
}

test_the_estimate_is_the_longest_chain_at_the_observed_medians() {
  seeded_run
  # #11 has 15m of building, 2m verifying and 8m gating left (25m); #12 waits
  # behind it for another 30m: 55m from now.
  assert_eq "Estimated finish: 01:48 (in 55m)
Based on: median build 20m, verify 2m, merge gate 8m (observed); 3 tickets left; Max Agents 5; longest chain #11 → #12" \
    "$(estimate)"
}

test_wave_status_prints_the_estimate_above_the_ticket_table() {
  trap kill_workers EXIT
  seeded_run
  local out= head= pid=
  pid=$(start_worker)
  set_state --argjson p "$pid" --argjson t "$T" '.tickets["11"] += {pid: $p, dispatched_at: ($t - 300), deadline_at: ($t + 9999)}'
  out=$(TZ=UTC ARTISAN_NOW=$T "$SCRIPTS/wave.sh" status "$RUN_DIR" 2>/dev/null || true)
  head=${out%%| Ticket | Wave*}
  assert_contains "$head" "Estimated finish: 01:48 (in 55m)"
  assert_contains "$head" "Based on: median build 20m"
}

test_with_nothing_left_to_dispatch_the_estimate_is_the_in_flight_work_alone() {
  seeded_run
  set_state '.tickets["12", "13"].status = "merged"'
  assert_eq "Estimated finish: 01:18 (in 25m)
Based on: median build 20m, verify 2m, merge gate 8m (observed); 1 ticket left; Max Agents 5; no ticket held behind another" \
    "$(estimate)"
}

test_with_no_history_the_estimate_uses_the_plans_estimates_and_says_so() {
  init_run '["10", "11"]'
  set_state --argjson t "$T" '.events = [{at: $t, event: "integration"}]
    | .plan.tickets["10"] += {expected_files: ["a.sh"], expected: {minutes: 30}}
    | .plan.tickets["11"] += {expected_files: ["b.sh"], expected: {minutes: 45}, blocked_by: ["10"]}'
  assert_eq "Estimated finish: 02:08 (in 1h15m)
Based on: build from the plan's estimates (no build history); no verify or merge gate history, not counted; 2 tickets left; Max Agents 5; longest chain #10 → #11" \
    "$(estimate)"
}

test_more_building_than_max_agents_can_take_at_once_sets_the_end() {
  seeded_run
  set_state '.plan.max_agents = 1 | .plan.tickets["12"].expected_files = ["c.sh"]'
  # 15m + 20m + 20m of building on one agent, then a verify and a gate.
  assert_contains "$(estimate)" "Estimated finish: 01:58 (in 1h5m)"
}

test_a_ticket_waiting_on_a_review_and_what_it_holds_are_not_counted() {
  seeded_run
  set_state '.tickets["12"].gate_waits = [{kind: "slice", slice: "one"}]
    | .plan.tickets["13"].blocked_by = ["12"]'
  assert_contains "$(estimate)" "1 ticket left (2 more waiting on a review or a blocker, not counted)"
}

test_a_ticket_waiting_behind_the_gate_takes_the_gate_run_ahead_of_it() {
  seeded_run
  set_state --argjson t "$T" '.events += [{at: ($t - 120), event: "result", ticket: "12", attempt: 1},
      {at: ($t - 120), event: "result", ticket: "13", attempt: 1},
      {at: ($t - 120), event: "merge-gate", ticket: "12", tickets: ["12"], attempt: 1}]
    | .tickets["11"].status = "merged"
    | .tickets["12", "13"] += {status: "returned", attempts: 1, evidence: {verdict: "pass", attempt: 1}}
    | .merge_gate = {ticket: "12", attempt: 1, mode: "local"}'
  # 6m left of #12's gate run, then #13's own 8m.
  assert_contains "$(estimate)" "Estimated finish: 01:07 (in 14m)"
}

test_no_unmerged_ticket_means_no_estimate() {
  seeded_run
  set_state '.tickets[].status = "merged"'
  assert_eq "" "$(estimate)"
}

test_status_names_every_unmerged_tickets_stage() {
  seeded_run
  set_state --argjson t "$T" '.events += [{at: ($t - 120), event: "result", ticket: "12", attempt: 1},
      {at: ($t - 120), event: "result", ticket: "13", attempt: 1},
      {at: ($t - 120), event: "result", ticket: "10", attempt: 1},
      {at: ($t - 60), event: "merge-gate", ticket: "12", tickets: ["12"], attempt: 1}]
    | .tickets["10", "12", "13"] += {status: "returned", attempts: 1}
    | .tickets["10", "12"].evidence = {verdict: "pass", attempt: 1}
    | .merge_gate = {ticket: "12", attempt: 1, mode: "local"}'
  local out=
  out=$(ARTISAN_NOW=$T "$SCRIPTS/stages.sh" status "$RUN_DIR")
  assert_contains "$out" "| #11 | building |"
  assert_contains "$out" "| #13 | verifying |"
  assert_contains "$out" "| #10 | waiting for the gate |"
  assert_contains "$out" "| #12 | in the gate |"
}

test_the_gate_run_going_on_also_holds_a_ticket_still_being_verified() {
  seeded_run
  set_state --argjson t "$T" '.events += [{at: ($t - 120), event: "result", ticket: "12", attempt: 1},
      {at: ($t - 60), event: "result", ticket: "13", attempt: 1},
      {at: ($t - 120), event: "merge-gate", ticket: "12", tickets: ["12"], attempt: 1}]
    | .tickets["11"].status = "merged"
    | .tickets["12", "13"] += {status: "returned", attempts: 1}
    | .merge_gate = {ticket: "12", attempt: 1, mode: "local"}'
  # #13 has 1m of verifying left, but the gate is busy for 6m more.
  assert_contains "$(estimate)" "Estimated finish: 01:07 (in 14m)"
}

test_a_ticket_waits_for_a_free_slot_under_max_agents() {
  init_run '["10", "11", "12"]'
  set_state --argjson t "$T" '.events = [{at: $t, event: "integration"}] | .plan.max_agents = 2
    | .plan.tickets["10", "11", "12"] += {expected: {minutes: 20}}
    | .plan.tickets["10"].expected_files = ["a"] | .plan.tickets["11"].expected_files = ["b"]
    | .plan.tickets["12"].expected_files = ["c"]'
  assert_contains "$(estimate)" "(in 40m)"
}

test_the_chain_named_is_the_longest_not_the_last_to_finish() {
  init_run '["10", "11", "12"]'
  set_state --argjson t "$T" '.events = [{at: $t, event: "integration"}]
    | .plan.tickets["10"] += {expected: {minutes: 60}, expected_files: ["a"]}
    | .plan.tickets["11"] += {expected: {minutes: 10}, expected_files: ["b"]}
    | .plan.tickets["12"] += {expected: {minutes: 10}, expected_files: ["b"]}'
  assert_contains "$(estimate)" "longest chain #11 → #12"
}

test_a_ticket_sharing_a_file_with_one_waiting_on_an_urgent_gate_is_not_counted() {
  seeded_run
  set_state '.tickets["11"].status = "returned" | .urgent_gates["11"] = {status: "open"}'
  assert_contains "$(estimate)" "1 ticket left (2 more waiting on a review or a blocker, not counted)"
}

test_an_estimate_that_cannot_be_given_still_says_what_it_rests_on() {
  init_run '["10"]'
  set_state --argjson t "$T" '.events = [{at: $t, event: "integration"}]'
  assert_eq "Estimated finish: unknown (no build history and no plan estimate for #10)
Based on: 1 ticket left; Max Agents 5" "$(estimate)"
  set_state '.tickets["10"].gate_waits = [{kind: "slice", slice: "one"}]'
  assert_eq "Estimated finish: none while every unmerged ticket waits on a review or a blocker
Based on: 0 tickets left (1 more waiting on a review or a blocker, not counted); Max Agents 5" "$(estimate)"
}
