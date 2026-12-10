# No file under tests/ pipes printf or echo into grep -q (#737). grep -q exits
# at its first match; printf or echo still writing then takes SIGPIPE, and
# under set -o pipefail the pipeline fails though grep matched. The test that
# does it passes or fails by timing. Use a here-string: grep -q PAT <<<"$x".
# whole-tree rule: every file under tests/

# piped_greps file... -> "file:line:text" for each line that pipes printf or
# echo, through any number of stages, into grep with -q (also in -qF style
# flag groups), --quiet or --silent. Comment lines are skipped.
piped_greps() {
  grep -HnIE '(^|[[:space:];&|({!`])(printf|echo)[[:space:]][^|]*\|([^|]*\|)*[[:space:]]*grep[[:space:]][^|]*(-[A-Za-z]*q|--quiet|--silent)' "$@" \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true
}

test_the_detector_flags_printf_or_echo_piped_into_grep_q() {
  # Fixtures are built with $p so this file doesn't trip its own guard.
  local p='|'
  printf '%s\n' "  printf '%s\n' \"\$x\" $p grep -q y || fail z" >"$TEST_TMPDIR/bad.sh"
  assert_contains "$(piped_greps "$TEST_TMPDIR/bad.sh")" "bad.sh:1:"
  printf '%s\n' "  if echo \"\$x\" $p sed 1p $p grep -Eq y; then :; fi" >"$TEST_TMPDIR/bad2.sh"
  assert_contains "$(piped_greps "$TEST_TMPDIR/bad2.sh")" "bad2.sh:1:"
  printf '%s\n' "  x=\$(printf a $p grep --quiet a)" >"$TEST_TMPDIR/bad3.sh"
  assert_contains "$(piped_greps "$TEST_TMPDIR/bad3.sh")" "bad3.sh:1:"
}

test_the_detector_passes_here_strings_comments_and_greps_that_read_everything() {
  local p='|'
  {
    printf '%s\n' "  grep -q y <<<\"\$x\" || fail z"
    printf '%s\n' "  # printf x $p grep -q x is the race"
    printf '%s\n' "  printf '%s\n' \"\$x\" $p grep -c y"
  } >"$TEST_TMPDIR/ok.sh"
  assert_eq "" "$(piped_greps "$TEST_TMPDIR/ok.sh")" "here-string, comment and grep -c"
}

test_no_file_under_tests_pipes_printf_or_echo_into_grep_q() {
  local hits=
  hits=$(piped_greps -r "$TESTS_DIR")
  [ -z "$hits" ] || fail "printf or echo piped into grep -q (use a here-string): $hits"
}
