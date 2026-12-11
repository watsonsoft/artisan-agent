# built-screenshot.sh (#333): a journey-step ticket's built screenshot,
# captured from the worker's build with the product's capture command and
# stored in the run folder beside the evidence record. Stub capture commands
# only.

BUILT="$PLUGIN_ROOT/scripts/built-screenshot.sh"

bs_config() { # capture_command -> a config file holding it
  local q=
  q=$(printf '%s' "$1" | sed "s/'/''/g")
  printf "capture_command: '%s'\n" "$q" >"$TEST_TMPDIR/config.yml"
}

test_a_built_screenshot_is_captured_into_the_run_folder_as_a_record_entry() {
  bs_config 'printf BUILT >"$ARTISAN_CAPTURE_DIR/$ARTISAN_CAPTURE_STEP.png"'
  local run="$TEST_TMPDIR/runs/r1" out=
  mkdir -p "$run"
  out=$("$BUILT" capture --run-dir "$run" --ticket 7 --attempt 2 --step pick-plan --file "$TEST_TMPDIR/config.yml")
  assert_eq '{"step":"pick-plan","files":["screenshots/7.2/pick-plan.png"],"captured_with":"capture_command"}' "$(jq -c . <<<"$out")"
  assert_eq BUILT "$(cat "$run/screenshots/7.2/pick-plan.png")"
}

test_a_journey_prefix_on_the_step_is_dropped_for_the_capture() {
  bs_config 'printf BUILT >"$ARTISAN_CAPTURE_DIR/$ARTISAN_CAPTURE_STEP.png"'
  local run="$TEST_TMPDIR/runs/r1" out=
  mkdir -p "$run"
  out=$("$BUILT" capture --run-dir "$run" --ticket 7 --attempt 1 --step "Checkout: pick-plan" --file "$TEST_TMPDIR/config.yml")
  assert_eq 'Checkout: pick-plan screenshots/7.1/pick-plan.png' "$(jq -r '"\(.step) \(.files[0])"' <<<"$out")"
}

test_a_failed_capture_fails_and_records_nothing() {
  bs_config 'echo "no browser" >&2; exit 3'
  local run="$TEST_TMPDIR/runs/r1" st=0
  mkdir -p "$run"
  "$BUILT" capture --run-dir "$run" --ticket 7 --attempt 1 --step home --file "$TEST_TMPDIR/config.yml" >"$TEST_TMPDIR/out" 2>"$TEST_TMPDIR/err" || st=$?
  assert_eq 1 "$st"
  assert_eq "" "$(cat "$TEST_TMPDIR/out")"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "no browser"
}

test_stored_keeps_only_screenshots_whose_files_are_in_the_run_folder() {
  local run="$TEST_TMPDIR/runs/r1"
  mkdir -p "$run/screenshots/7.1"
  printf X >"$run/screenshots/7.1/home.png"
  printf X >"$TEST_TMPDIR/outside.png"
  jq -n --arg o "$TEST_TMPDIR/outside.png" '{built_screenshots: [
      {step: "home", files: ["screenshots/7.1/home.png"]},
      {step: "gone", files: ["screenshots/7.1/gone.png"]},
      {step: "escape", files: ["../../outside.png"]},
      {step: "abs", files: [$o]}]}' >"$run/rec.json"
  assert_eq '[{"step":"home","files":["screenshots/7.1/home.png"]}]' \
    "$("$BUILT" stored --run-dir "$run" --record "$run/rec.json" | jq -c .)"
}

test_stored_is_empty_for_a_record_without_built_screenshots() {
  local run="$TEST_TMPDIR/runs/r1"
  mkdir -p "$run"
  echo '{}' >"$run/rec.json"
  assert_eq '[]' "$("$BUILT" stored --run-dir "$run" --record "$run/rec.json" | jq -c .)"
  assert_eq '[]' "$("$BUILT" stored --run-dir "$run" --record "$run/missing.json" | jq -c .)"
}
