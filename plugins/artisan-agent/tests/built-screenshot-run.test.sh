# Build proof in a run (#333): a journey-step ticket's brief names its
# built-screenshot criterion, the judge counts a built screenshot stored in
# the run folder as that criterion's evidence, and the differences the
# verifier sees from the design screenshot go to the ticket's Human check as
# unsure items. Built on verify.test.sh's run (fake `claude`, fake `gh` over a
# folder tracker); nothing reaches GitHub.

. "$TESTS_DIR/verify.test.sh"
# Only this file's tests run here; verify.test.sh's run in their own file.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_bs_/ {print $3}'); do unset -f "$_f"; done
unset _f

# Ticket 1 changes the journey step pick-plan: its plan entry carries the
# step (from its Steps line) and its criteria include the built screenshot.
journey_ticket() {
  setup_wave
  jq '.plan.tickets["1"].steps = ["Checkout: pick-plan"]' "$RUN_DIR/state.json" >"$TEST_TMPDIR/s" && mv "$TEST_TMPDIR/s" "$RUN_DIR/state.json"
  jq '.body = "Steps: Checkout: pick-plan\n\n## Acceptance criteria\n- [ ] hello.txt exists\n- [ ] A built screenshot of pick-plan is in the evidence"' \
    "$FAKE_GH_DIR/issue-1.json" >"$TEST_TMPDIR/i" && mv "$TEST_TMPDIR/i" "$FAKE_GH_DIR/issue-1.json"
}

test_bs_the_brief_for_a_journey_step_ticket_names_the_built_screenshot_criterion() {
  journey_ticket
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  local brief=
  brief=$(cat "$RUN_DIR/prompts/1.1.md")
  assert_contains "$brief" "built-screenshot criterion"
  assert_contains "$brief" "Checkout: pick-plan"
  assert_contains "$brief" "built-screenshot.sh capture --run-dir $RUN_DIR --ticket 1 --attempt 1 --step"
  assert_contains "$brief" "built_screenshots"
}

test_bs_the_brief_for_a_ticket_without_steps_names_no_built_screenshot() {
  setup_wave
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  assert_not_contains "$(cat "$RUN_DIR/prompts/1.1.md")" "built-screenshot"
}

# The worker captures pick-plan from its build (when WORKER_BUILT_SCREENSHOT
# is set by the test) and the verifier finds every criterion met.
judge_journey() {
  journey_ticket
  printf "capture_command: 'printf BUILT >\"\$ARTISAN_CAPTURE_DIR/\$ARTISAN_CAPTURE_STEP.png\"'\n" >"$TEST_TMPDIR/capture.yml"
  export WORKER_CAPTURE_CONFIG="$TEST_TMPDIR/capture.yml"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
}

test_bs_the_judge_counts_a_stored_built_screenshot_as_its_criterions_evidence() {
  export WORKER_BUILT_SCREENSHOT="Checkout: pick-plan"
  judge_journey
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq BUILT "$(cat "$RUN_DIR/screenshots/1.1/pick-plan.png")"
  assert_eq '["screenshots/1.1/pick-plan.png"]' \
    "$(state_get '.tickets["1"].evidence.acceptance[1].evidence.screenshots | tojson')"
}

test_bs_without_a_stored_built_screenshot_its_criterion_is_unmet() {
  unset WORKER_BUILT_SCREENSHOT
  judge_journey
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "fail 1/2"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[1].evidence.why')" "no built screenshot stored in the run folder for Checkout: pick-plan"
}

DIFF='[{"step": "Checkout: pick-plan", "difference": "the plan cards stack instead of sitting side by side"}]'

test_bs_differences_from_the_design_arrive_as_unsure_items_in_the_human_check() {
  export WORKER_BUILT_SCREENSHOT="Checkout: pick-plan" VERIFIER_DIFFERENCES="$DIFF"
  judge_journey
  assert_eq 0 "$JUDGE_STATUS"
  assert_eq "pass 2/2, 1 screenshot difference to Human check #3" "$JUDGE_OUT"
  assert_contains "$(state_get '.tickets["1"].evidence.unsure | join("\n")')" \
    "Built screenshot of Checkout: pick-plan differs from its design screenshot: the plan cards stack instead of sitting side by side"
  assert_eq 3 "$(state_get '.tickets["1"].evidence.human_check')"
  local hc="$FAKE_GH_DIR/issue-3.json"
  [ -f "$hc" ] || fail "no Human check ticket"
  assert_contains "$(jq -r .body "$hc")" \
    "- [ ] Built screenshot of Checkout: pick-plan matches its design screenshot by eye (the verifier saw: the plan cards stack instead of sitting side by side)"
  # The agent ticket keeps its own criteria: nothing was taken off it.
  assert_contains "$(jq -r .body "$FAKE_GH_DIR/issue-1.json")" "- [ ] A built screenshot of pick-plan is in the evidence"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-1.md")" "Human check #3"
}

test_bs_differences_on_a_failed_attempt_stay_unsure_and_open_no_human_check() {
  export VERIFIER_DIFFERENCES="$DIFF"
  unset WORKER_BUILT_SCREENSHOT
  judge_journey
  assert_contains "$JUDGE_OUT" "fail 1/2"
  assert_contains "$(state_get '.tickets["1"].evidence.unsure | join("\n")')" "differs from its design screenshot"
  [ ! -f "$FAKE_GH_DIR/issue-3.json" ] || fail "a failed attempt opened a Human check"
}

test_bs_the_verifier_is_told_to_list_differences_from_the_design_screenshot() {
  export WORKER_BUILT_SCREENSHOT="Checkout: pick-plan"
  judge_journey
  local p=
  p=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$p" "screenshot_differences"
  assert_contains "$p" "Checkout: pick-plan: screenshots/1.1/pick-plan.png"
  assert_contains "$p" "design screenshot"
}
