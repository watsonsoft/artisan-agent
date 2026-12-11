# The status view (#710): each open ticket's stage, the minutes in it and what
# it waits on; the run's time by stage; tool failures worked around.

. "$TESTS_DIR/helpers/run-state.sh"

set_state() { # jq filter [jq args]: the test writes the run state it needs as it is
  jq "$@" "$RUN_DIR/state.json" >"$RUN_DIR/state.json.tmp" && mv "$RUN_DIR/state.json.tmp" "$RUN_DIR/state.json"
}

stages() { ARTISAN_NOW=${NOW:-4000} "$SCRIPTS/stages.sh" "$@" "$RUN_DIR"; }

test_a_dispatched_ticket_is_building_and_waits_on_its_worker() {
  init_run
  set_state '.events = [{seq: 1, at: 1000, event: "integration"},
      {seq: 2, at: 1600, event: "dispatch", ticket: "10", attempt: 1, pid: 4242}]
    | .tickets["10"] += {status: "in_flight", attempts: 1, pid: 4242, dispatched_at: 1600}'
  local out=
  out=$(stages json)
  assert_eq building "$(jq -r '.tickets["10"].stage' <<<"$out")"
  assert_eq 40 "$(jq -r '.tickets["10"].minutes' <<<"$out")"
  assert_eq "worker pid 4242" "$(jq -r '.tickets["10"].waits_on' <<<"$out")"
}

# A merged ticket's path through the run, with #549's seconds per stage
# splitting its build: 600s queued, 900s attempt 1 (100 checking, 200 on CI),
# 60s verifying, 240s waiting for the gate, 600s in the gate.
merged_ticket_events() {
  set_state '.events = [{seq: 1, at: 1000, event: "integration"},
      {seq: 2, at: 1600, event: "dispatch", ticket: "10", attempt: 1, pid: 1},
      {seq: 3, at: 2500, event: "result", ticket: "10", attempt: 1, status: "complete"},
      {seq: 4, at: 2510, event: "verify", ticket: "10", attempt: 1, verifier: 1},
      {seq: 5, at: 2560, event: "verified", ticket: "10", attempt: 1, verifier: 1, verdict: "pass"},
      {seq: 6, at: 2800, event: "merge-gate", ticket: "10", tickets: ["10"], attempt: 1, mode: "ci"},
      {seq: 7, at: 3400, event: "ci-wait", ticket: "10", outcome: "success", minutes: 10},
      {seq: 8, at: 3400, event: "merge", ticket: "10", commit: "abc"},
      {seq: 9, at: 3410, event: "closed", ticket: "10"}]
    | .tickets["10"] += {status: "merged", attempts: 1,
        stage_seconds: {"1": {worker_build: 600, hand_in_checks: 100, worker_ci: 200}}}'
}

test_the_summary_totals_the_runs_time_by_stage_with_gate_and_ci_waits_apart() {
  init_run '["10"]'
  merged_ticket_events
  local out=
  out=$(stages json)
  assert_eq '{"building":600,"hand_in_checks":100,"in_gate":600,"queued":600,"verifying":60,"waiting_for_gate":240,"worker_ci":200}' \
    "$(jq -cS '.totals_seconds' <<<"$out")"
  assert_eq '{}' "$(jq -c '.tickets' <<<"$out")"
  assert_eq "Time by stage: queued 10m, building 10m, hand-in checks 1m, worker CI 3m, verifying 1m, waiting for the gate 4m, in the gate 10m" \
    "$(stages summary)"
}

test_a_ticket_in_a_ci_merge_gate_waits_on_its_run() {
  init_run '["10"]'
  merged_ticket_events
  set_state '.events |= .[:6] | .tickets["10"].status = "returned"
    | .merge_gate = {ticket: "10", attempt: 1, mode: "ci", workflow: "gate.yml", branch: "ci/x",
        url: "https://github.com/o/r/actions/runs/7"}'
  local out=
  out=$(stages json)
  assert_eq in_gate "$(jq -r '.tickets["10"].stage' <<<"$out")"
  assert_eq 20 "$(jq -r '.tickets["10"].minutes' <<<"$out")"
  assert_eq https://github.com/o/r/actions/runs/7 "$(jq -r '.tickets["10"].waits_on' <<<"$out")"
  # Before the gate knows its run: the gate workflow's runs on its branch.
  set_state '.repo = "o/r" | del(.merge_gate.url)'
  assert_eq "https://github.com/o/r/actions/workflows/gate.yml?query=branch%3Aci%2Fx" \
    "$(stages json | jq -r '.tickets["10"].waits_on')"
}

test_a_blocked_ticket_waits_on_a_review_and_names_its_gate_issue() {
  init_run '["10"]'
  set_state '.events = [{seq: 1, at: 1000, event: "integration"},
      {seq: 2, at: 1100, event: "dispatch", ticket: "10", attempt: 1, pid: 1},
      {seq: 3, at: 1700, event: "failed", ticket: "10", attempt: 1, reason: "x", next: "blocked"}]
    | .tickets["10"] += {status: "blocked", attempts: 1}
    | .exception_gates = [{id: "exception-10", ticket: "10", issue: 91, status: "open"}]'
  local out=
  out=$(stages json)
  assert_eq waiting_on_review "$(jq -r '.tickets["10"].stage' <<<"$out")"
  assert_eq 38 "$(jq -r '.tickets["10"].minutes' <<<"$out")"
  assert_eq "gate issue #91" "$(jq -r '.tickets["10"].waits_on' <<<"$out")"
}

test_a_ticket_back_from_an_unparked_ci_gate_waits_for_the_gate_again() {
  init_run '["10"]'
  merged_ticket_events
  set_state '.events |= .[:6] + [{seq: 7, at: 3000, event: "parked", reason: "ci", ticket: "10"},
      {seq: 8, at: 3600, event: "unparked", reason: "ci", ticket: "10"}]
    | .tickets["10"].status = "returned"'
  assert_eq waiting_for_gate "$(stages json | jq -r '.tickets["10"].stage')"
}

test_tool_failures_a_worker_worked_around_are_counted_per_ticket() {
  init_run '["10", "11"]'
  set_state '.events = [{seq: 1, at: 1000, event: "integration"}]'
  printf '{"ticket":"10","attempt":1,"permission_denials":2}' >"$RUN_DIR/results/10.1.exit.json"
  printf '{"ticket":"10","attempt":2,"permission_denials":0}' >"$RUN_DIR/results/10.2.exit.json"
  jq -n '{ticket: "10", status: "complete",
      tests: {full_suite: {ran: false, why: "suite-box did not answer ssh within 10 seconds"}}}' \
    >"$RUN_DIR/results/10.2.result.json"
  jq -n '{ticket: "11", status: "complete", tests: {full_suite: {ran: false, why: "no suite host is set"}}}' \
    >"$RUN_DIR/results/11.1.result.json"
  local out=
  out=$(stages json)
  assert_eq 3 "$(jq -r '.tickets["10"].tool_failures' <<<"$out")"
  assert_eq 0 "$(jq -r '.tickets["11"].tool_failures' <<<"$out")"
  assert_eq 3 "$(jq -r '.tool_failures' <<<"$out")"
  assert_contains "$(stages status)" "| #10 | queued | 50 | a free slot | 3 |"
}

test_the_first_attempt_pass_share_counts_each_tickets_first_verdict() {
  init_run '["10", "11", "12"]'
  set_state '.events = [{seq: 1, at: 1000, event: "integration"},
      {seq: 2, at: 1100, event: "verified", ticket: "10", attempt: 1, verifier: 1, verdict: "pass"},
      {seq: 3, at: 1200, event: "verified", ticket: "11", attempt: 1, verifier: 1, verdict: "fail"},
      {seq: 4, at: 1300, event: "verified", ticket: "11", attempt: 1, verifier: 2, verdict: "pass"},
      {seq: 5, at: 1400, event: "verified", ticket: "12", attempt: 2, verifier: 1, verdict: "pass"}]'
  assert_eq '{"judged":2,"passed":1,"share":0.5}' "$(stages json | jq -c '.first_attempt')"
}

test_wave_status_and_report_carry_the_stage_view() {
  trap kill_workers EXIT
  init_run '["10"]'
  local pid=
  pid=$(start_worker)
  set_state '.events = [{seq: 1, at: 1000, event: "integration"},
      {seq: 2, at: 1600, event: "dispatch", ticket: "10", attempt: 1, pid: $p}]
    | .tickets["10"] += {status: "in_flight", attempts: 1, pid: $p, dispatched_at: 1600, deadline_at: 99999}' \
    --argjson p "$pid"
  local out=
  out=$(ARTISAN_NOW=4000 "$SCRIPTS/wave.sh" status "$RUN_DIR" 2>/dev/null || true)
  assert_contains "$out" "Time by stage: queued 10m, building 40m"
  assert_contains "$out" "| #10 | building | 40 | worker pid $pid | 0 |"
  out=$(ARTISAN_NOW=4000 "$SCRIPTS/wave.sh" report "$RUN_DIR" 2>/dev/null)
  assert_eq "Time by stage: queued 10m, building 40m" "$(jq -r '.stages.summary' <<<"$out")"
}
