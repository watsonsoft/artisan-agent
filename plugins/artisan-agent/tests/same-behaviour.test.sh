# The same-behaviour check (#995): plan.sh build and lever.sh add ask one
# capped, cheap model call for the pairs of tickets that change the same
# behaviour, each with a recommendation. A warning only. Stub claude and fake
# gh; no model is reached.

. "$TESTS_DIR/helpers/run-state.sh"

plan() { "$SCRIPTS/plan.sh" "$@"; }
L="$PLUGIN_ROOT/scripts/lever.sh"

# stub_claude result-json [subtype]: a claude that records its arguments and
# stdin, and ends with result-json as its reply.
stub_claude() {
  local bin="$TEST_TMPDIR/stub-claude"
  jq -nc --arg r "$1" --arg s "${2:-success}" \
    '{type: "result", subtype: $s, is_error: ($s != "success"), total_cost_usd: 0.02, result: $r}' >"$bin.json"
  printf '#!/bin/sh\nprintf "[%%s]\\n" "$@" >"%s.args"\ncat >"%s.in"\ncat "%s.json"\n' "$bin" "$bin" "$bin" >"$bin"
  chmod +x "$bin"
  export ARTISAN_SAME_BEHAVIOUR_CLAUDE_BIN="$bin"
}

PAIR='{"pairs": [{"tickets": ["10", "11"], "recommendation": "blocking_edge", "why": "both change how a stepped clock is timed"}]}'

build() { # [plan.sh build options]
  jq -n '
    def t($n): {title: "Ticket \($n)", model: "claude-sonnet-5-5", blocked_by: [],
                acceptance: ["t\($n).txt exists"], expected_output: "t\($n).txt", expected_files: ["f\($n).sh"],
                expected: {input_tokens: 100000, output_tokens: 10000, minutes: 10}};
    {run_id: "r1", repo: "owner/repo", integration_branch: "run/r1", scope: ["10", "11"], waves: [["10", "11"]],
     tickets: {"10": t(10), "11": t(11)}}' >"$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" "$@") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err" \
    || fail "build refused the draft: $(cat "$TEST_TMPDIR/err")"
}

# A run over tickets 1 and 2, with 1 to 3 in the fake tracker.
lever_run() {
  make_project
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  local n=
  for n in 1 2 3; do
    jq -n --argjson n "$n" '{number: $n, title: "Ticket \($n)", state: "open", labels: [], body: "## Acceptance criteria\n\n- [ ] criterion of \($n)"}' \
      >"$FAKE_GH_DIR/issue-$n.json"
  done
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  jq -n '{run_id: "r1", repo: "local/sample", integration_branch: "run/r1", scope: ["1", "2"],
    max_agents: 2, attempts_per_ticket: 2, suite_command: "true", estimate_usd: 0.5, budget_usd: 0.625,
    tickets: ([1, 2] | map({key: "\(.)", value: {title: "Ticket \(.)", model: "claude-sonnet-5-5", estimate_usd: 0.25,
      expected: {minutes: 5}, expected_files: ["f\(.).sh"], caps: {max_budget_usd: 0.5, max_turns: 20, deadline_seconds: 120}}}) | from_entries)}' \
    >"$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
}

test_the_plan_shows_a_pair_with_its_recommendation_and_stays_approvable() {
  make_project
  stub_claude "Here they are:
$PAIR"
  build
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Needs your attention"
  assert_contains "$out" "#10 and #11 change the same behaviour"
  assert_contains "$out" "both change how a stepped clock is timed"
  assert_contains "$out" "Recommended: add a blocking edge"
  assert_contains "$out" "Approve as shown"
  assert_contains "$(cat "$TEST_TMPDIR/stub-claude.in")" "t11.txt exists"
  assert_contains "$(cat "$TEST_TMPDIR/stub-claude.in")" "f10.sh"
}

test_the_model_and_cap_come_from_the_config() {
  make_project
  stub_claude '{"pairs": []}'
  build
  local args=; args=$(tr '\n' ' ' <"$TEST_TMPDIR/stub-claude.args")
  assert_contains "$args" "[--model] [claude-haiku-5-5] [--max-budget-usd] [0.1]"
  assert_contains "$args" "[--strict-mcp-config]"
  assert_contains "$args" "[--tools] []"
  build --set same_behaviour.model=claude-sonnet-5-5 --set same_behaviour.budget_usd=0.2
  args=$(tr '\n' ' ' <"$TEST_TMPDIR/stub-claude.args")
  assert_contains "$args" "[--model] [claude-sonnet-5-5] [--max-budget-usd] [0.2]"
}

test_a_check_that_fails_or_hits_its_cap_says_so_in_one_line_and_the_build_succeeds() {
  make_project
  local how= out=
  for how in error_max_budget_usd error_during_execution unreadable missing; do
    case "$how" in
      unreadable) stub_claude "no idea" ;;
      missing) export ARTISAN_SAME_BEHAVIOUR_CLAUDE_BIN="$TEST_TMPDIR/no-such-claude" ;;
      *) stub_claude "" "$how" ;;
    esac
    build
    assert_eq 1 "$(grep -c 'same-behaviour check did not run' "$TEST_TMPDIR/err")" "$how: build's stderr"
    out=$(plan render "$TEST_TMPDIR/plan.json")
    assert_eq 1 "$(grep -c 'same-behaviour check did not run' <<<"$out")" "$how: render"
    assert_contains "$out" "Approve as shown"
  done
}

test_a_pair_naming_no_ticket_of_the_plan_is_dropped() {
  make_project
  stub_claude '{"pairs": [{"tickets": ["10", "99"], "recommendation": "fold"}, {"tickets": ["10", "10"], "recommendation": "fold"}]}'
  build
  assert_eq '[]' "$(jq -c .same_behaviour.pairs "$TEST_TMPDIR/plan.json")"
}

test_lever_add_shows_a_pair_between_the_added_ticket_and_a_queued_one() {
  lever_run
  stub_claude '{"pairs": [{"tickets": ["3", "2"], "recommendation": "fold", "why": "one fix"}, {"tickets": ["1", "2"], "recommendation": "fold"}]}'
  local out=; out=$("$L" add "$RUN_DIR" 3 --model claude-sonnet-5-5 --estimate-usd 0.4 --expected-files c.sh)
  assert_contains "$out" "Add #3"
  assert_contains "$out" "#3 and #2 change the same behaviour (one fix). Recommended: fold them into one ticket"
  case "$out" in *"#1 and #2"*) fail "showed a pair the added ticket is not in: $out" ;; esac
  assert_contains "$(cat "$TEST_TMPDIR/stub-claude.in")" "criterion of 3"
  assert_contains "$(cat "$TEST_TMPDIR/stub-claude.in")" "criterion of 2"
  stub_claude "" error_max_budget_usd
  out=$("$L" add "$RUN_DIR" 3 --model claude-sonnet-5-5 --estimate-usd 0.4 --expected-files c.sh --approve)
  assert_eq 1 "$(grep -c 'same-behaviour check did not run' <<<"$out")"
  assert_contains "$out" "recorded: #3"
}

# A request file the sweep has applied stays in levers/: its ticket is compared
# by its status in the run, never as one still to come.
test_lever_add_compares_only_tickets_that_are_queued_or_in_flight() {
  lever_run
  mkdir -p "$RUN_DIR/levers"
  echo '{"ticket": "1", "title": "Ticket 1", "expected_files": ["f1.sh"]}' >"$RUN_DIR/levers/add-1.json"
  jq '.tickets["1"].status = "merged" | .tickets["2"].status = "returned"' "$RUN_DIR/state.json" >"$TEST_TMPDIR/state.tmp"
  cp "$TEST_TMPDIR/state.tmp" "$RUN_DIR/state.json"
  stub_claude '{"pairs": []}'
  "$L" add "$RUN_DIR" 3 --model claude-sonnet-5-5 --estimate-usd 0.4 --expected-files c.sh >/dev/null
  local in=; in=$(cat "$TEST_TMPDIR/stub-claude.in")
  assert_contains "$in" "## Ticket 2:"
  case "$in" in *"## Ticket 1:"*) fail "compared a merged ticket" ;; esac
}

test_lever_add_says_the_check_did_not_run_when_it_cannot_read_a_request() {
  lever_run
  mkdir -p "$RUN_DIR/levers"
  echo 'not json' >"$RUN_DIR/levers/add-9.json"
  stub_claude '{"pairs": []}'
  local out=; out=$("$L" add "$RUN_DIR" 3 --model claude-sonnet-5-5 --estimate-usd 0.4 --expected-files c.sh 2>/dev/null) \
    || fail "add failed over the check"
  assert_eq 1 "$(grep -c 'same-behaviour check did not run' <<<"$out")"
}
