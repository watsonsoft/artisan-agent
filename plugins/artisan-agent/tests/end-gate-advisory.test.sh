# end-gate.sh (#320): end_gate.advisory_skills in the project config name other
# plugins' skills that end-gate.sh open runs headless over the run's
# integration diff, each budgeted and time-limited. Each one's output is a
# numbered advisory section of the packet: it never blocks the gate and records
# no check. A stand-in claude (ARTISAN_CLAUDE_BIN); fake `gh`.

. "$TESTS_DIR/helpers/run-state.sh"

E="$PLUGIN_ROOT/scripts/end-gate.sh"

. "$TESTS_DIR/helpers/end-gate-run.sh"

advisory_config() { # yaml lines under end_gate:
  mkdir -p "$PROJECT/.artisan-agent"
  printf 'end_gate:\n%s\n' "$1" >"$PROJECT/.artisan-agent/config.yml"
}

# A stand-in claude: logs its arguments and working directory, then runs the
# body given for the skill its prompt names (FAKE_ADVISORY_<n> scripts).
fake_claude() { # body
  local bin="$TEST_TMPDIR/fake-advisory-claude"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" CALL "$PWD" "$@" >>"%s/claude-calls.log"\n' "$TEST_TMPDIR"
    printf '%s\n' "$1"
  } >"$bin"
  chmod +x "$bin"
  export ARTISAN_CLAUDE_BIN="$bin"
}

result_json() { # text
  jq -n --arg r "$1" '{type: "result", subtype: "success", is_error: false, result: $r, total_cost_usd: 0.12}'
}

test_open_runs_each_advisory_skill_over_the_integration_diff_into_a_numbered_section() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  fake_claude "jq -n --arg r \$'1. parse() in t1.txt and t3.txt do the same job\n2. two date helpers' '{type: \"result\", subtype: \"success\", is_error: false, result: \$r, total_cost_usd: 0.12}'"
  "$E" open "$RUN_DIR" >/dev/null
  local body= calls=
  body=$(cat "$RUN_DIR/gates/end.md")
  assert_contains "$body" "## Advisory reviews"
  assert_contains "$body" "### Advisory 1: codezempic:thicc-check"
  assert_contains "$body" "1. parse() in t1.txt and t3.txt do the same job"
  assert_contains "$body" "2. two date helpers"
  calls=$(cat "$TEST_TMPDIR/claude-calls.log")
  # Run in the integration worktree, over base...branch, with a budget.
  assert_contains "$calls" "$TEST_TMPDIR/project-wt/run-r1"
  assert_contains "$calls" "/codezempic:thicc-check"
  assert_contains "$calls" "$(state_get .integration.base)...run/r1"
  assert_contains "$calls" "--max-budget-usd"
  assert_contains "$calls" "dontAsk"
}

test_an_advisory_skill_that_fails_or_overruns_is_named_and_the_gate_still_opens() {
  setup_end
  advisory_config '  advisory_skills: [one:hangs, two:breaks, three:works]
  advisory_timeout_minutes: 0.05'
  fake_claude 'case "$*" in
  *one:hangs*) exec sleep 30 ;;
  *two:breaks*) echo "boom" >&2; exit 3 ;;
  *) jq -n '"'"'{type: "result", subtype: "success", is_error: false, result: "1. fine", total_cost_usd: 0.01}'"'"' ;;
esac'
  local start=$SECONDS
  "$E" open "$RUN_DIR" >/dev/null
  [ $((SECONDS - start)) -lt 20 ] || fail "open waited out the hanging skill"
  local body=
  body=$(cat "$RUN_DIR/gates/end.md")
  assert_contains "$body" "### Advisory 1: one:hangs"
  assert_contains "$body" "stopped at its 0.05-minute limit"
  assert_contains "$body" "### Advisory 2: two:breaks"
  assert_contains "$body" "exited 3"
  assert_contains "$body" "### Advisory 3: three:works"
  assert_contains "$body" "1. fine"
  # Never blocks: the gate is open and approval is not held by it.
  assert_eq open "$("$E" status "$RUN_DIR")"
  product_boundary slice
  "$E" approve "$RUN_DIR" >/dev/null
  assert_eq approved "$("$E" status "$RUN_DIR")"
}

test_an_advisory_skill_that_hits_its_budget_is_named() {
  setup_end
  advisory_config '  advisory_skills: [x:costly]
  advisory_budget_usd: 0.25'
  fake_claude 'jq -n '"'"'{type: "result", subtype: "error_max_budget_usd", is_error: true, total_cost_usd: 0.26}'"'"'; exit 1'
  "$E" open "$RUN_DIR" >/dev/null
  assert_contains "$(cat "$RUN_DIR/gates/end.md")" "hit its \$0.25 budget"
  assert_contains "$(cat "$TEST_TMPDIR/claude-calls.log")" "0.25"
}

test_the_packet_before_open_says_the_advisory_reviews_run_when_it_opens() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  fake_claude 'exit 9'
  local body=
  body=$("$E" packet "$RUN_DIR")
  assert_contains "$body" "### Advisory 1: codezempic:thicc-check"
  assert_contains "$body" "runs when the end gate opens"
  [ ! -f "$TEST_TMPDIR/claude-calls.log" ] || fail "packet ran an advisory skill"
}

test_without_advisory_skills_the_packet_has_no_advisory_section_and_runs_nothing() {
  setup_end
  fake_claude 'exit 9'
  "$E" open "$RUN_DIR" >/dev/null
  assert_not_contains "$(cat "$RUN_DIR/gates/end.md")" "Advisory"
  [ ! -f "$TEST_TMPDIR/claude-calls.log" ] || fail "an advisory skill ran with none configured"
}

test_reopening_after_a_crash_does_not_run_a_finished_advisory_again() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  fake_claude "jq -n '{type: \"result\", subtype: \"success\", is_error: false, result: \"1. dup\", total_cost_usd: 0.1}'"
  "$E" open "$RUN_DIR" >/dev/null
  # A crash before the state recorded the issue: open runs again.
  "$SCRIPTS/state.sh" update "$RUN_DIR" 'del(.end_gate)'
  "$E" open "$RUN_DIR" >/dev/null
  assert_eq 1 "$(grep -c '^CALL$' "$TEST_TMPDIR/claude-calls.log")"
}

test_an_advisory_skills_cost_is_counted_in_the_runs_spend() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.costs.workers_usd = 0.5 | .costs.total_usd = 0.5'
  fake_claude "jq -n '{type: \"result\", subtype: \"success\", is_error: false, result: \"1. dup\", total_cost_usd: 0.12}'"
  "$E" open "$RUN_DIR" >/dev/null
  assert_eq 0.62 "$(state_get '.costs.total_usd * 100 | round / 100')"
  assert_eq 0.12 "$(state_get '.costs.orchestrator_usd * 100 | round / 100')"
  assert_eq "done 0.12" "$(state_get '[.events[] | select(.event == "advisory-review")] | last | "\(.status) \(.cost_usd)"')"
  # The sweep's recount of the run's spend keeps it.
  "$SCRIPTS/state.sh" cost "$RUN_DIR" 0
  assert_eq 0.62 "$(state_get '.costs.total_usd * 100 | round / 100')"
}

test_a_skill_the_runs_budget_cannot_cover_is_not_run_and_named() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.costs.workers_usd = 1.25 | .costs.total_usd = 1.25'
  fake_claude 'exit 9'
  "$E" open "$RUN_DIR" >/dev/null
  assert_contains "$(cat "$RUN_DIR/gates/end.md")" "_Not run: the run's budget has \$0 left._"
  [ ! -f "$TEST_TMPDIR/claude-calls.log" ] || fail "a skill ran with the run's budget spent"
  assert_eq open "$("$E" status "$RUN_DIR")"
}

test_a_skill_is_capped_at_what_is_left_of_the_runs_budget() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.costs.workers_usd = 1 | .costs.total_usd = 1'
  fake_claude "jq -n '{type: \"result\", subtype: \"success\", is_error: false, result: \"1. dup\", total_cost_usd: 0.1}'"
  "$E" open "$RUN_DIR" >/dev/null
  assert_contains "$(tr '\n' ' ' <"$TEST_TMPDIR/claude-calls.log")" "--max-budget-usd 0.25"
}

test_the_session_has_the_run_folder() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  fake_claude "jq -n '{type: \"result\", subtype: \"success\", is_error: false, result: \"1. dup\", total_cost_usd: 0.1}'"
  "$E" open "$RUN_DIR" >/dev/null
  assert_contains "$(tr '\n' ' ' <"$TEST_TMPDIR/claude-calls.log")" "--add-dir $RUN_DIR"
}

test_approving_the_end_gate_never_runs_or_reads_an_advisory_review() {
  setup_end
  advisory_config '  advisory_skills: [codezempic:thicc-check]'
  fake_claude "jq -n '{type: \"result\", subtype: \"success\", is_error: false, result: \"1. dup\", total_cost_usd: 0.1}'"
  "$E" open "$RUN_DIR" >/dev/null
  # Its record gone or garbled, and the skill now hanging: approval goes on.
  printf 'not json' >"$RUN_DIR/gates/advisory/1.json"
  fake_claude 'exec sleep 30'
  rm -f "$TEST_TMPDIR/claude-calls.log"
  product_boundary slice
  "$E" approve "$RUN_DIR" >/dev/null
  assert_eq approved "$("$E" status "$RUN_DIR")"
  [ ! -f "$TEST_TMPDIR/claude-calls.log" ] || fail "approve ran an advisory skill"
}

test_the_end_gate_reference_documents_the_advisory_key_and_section() {
  local doc="$PLUGIN_ROOT/references/end-gate.md"
  local key=
  for key in end_gate.advisory_skills end_gate.advisory_budget_usd end_gate.advisory_timeout_minutes advisory-review; do
    grep -qF -- "$key" "$doc" || fail "references/end-gate.md does not name $key"
  done
  grep -qF -- "Advisory <n>: <skill>" "$doc" || fail "references/end-gate.md does not name the advisory section"
}
