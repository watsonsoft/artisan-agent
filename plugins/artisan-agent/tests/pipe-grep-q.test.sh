# Static check: no shell file in the plugin pipes echo or printf into grep -q.
# grep -q exits on its first match; a writer still writing takes SIGPIPE, and
# under pipefail the pipeline fails though grep matched (#737, #742). Read the
# text with a here-string instead: grep -q PATTERN <<<"$text".

LINT="$TESTS_DIR/helpers/pipe-grep-q.awk"

# Every shell file under dir: *.sh, plus extensionless files with a shell shebang.
shell_files() {
  local f= first=
  while IFS= read -r f; do
    case "$f" in
      *.sh) printf '%s\n' "$f" ;;
      *.*) ;;
      *) IFS= read -r first < "$f" 2>/dev/null || true
         case "$first" in '#!'*bash*|'#!'*/sh|'#!'*/sh' '*|'#!'*'env sh'*) printf '%s\n' "$f" ;; esac ;;
    esac
  done < <(find "$1" -type f ! -path '*/.git/*')
}

test_no_shell_file_pipes_echo_or_printf_into_grep_q() {
  local files= hits=
  files=$(shell_files "$PLUGIN_ROOT")
  [ -n "$files" ] || fail "found no shell files under $PLUGIN_ROOT"
  hits=$(tr '\n' '\0' <<<"$files" | xargs -0 awk -f "$LINT")
  [ -z "$hits" ] || fail "echo or printf piped into grep -q (use grep -q PATTERN <<<\"\$text\"):
$hits"
}

# The bad lines are built from parts, so this file holds none of them itself.
test_the_lint_flags_each_shape_with_file_and_line() {
  local f="$TEST_TMPDIR/bad.sh" p='|' out=
  {
    echo "ok=1"
    echo "printf '%s\\n' \"\$x\" $p grep -q y || exit 1"
    echo "  echo \"\$x\" $p grep -Eq '^[0-9]+\$' && n=1"
    echo "if printf '%s' \"\$e\" $p grep -Eiq 'rate limit'; then :; fi"
    echo "printf '%s\\n' \"\$t\" $p grep -E -q x"
    echo "sh -c 'b=\$(cat); echo \"\$b\" $p grep -qiwF z'"
  } > "$f"
  out=$(awk -f "$LINT" "$f" | cut -d: -f1,2)
  assert_eq "$f:2
$f:3
$f:4
$f:5
$f:6" "$out"
}

test_the_lint_passes_here_strings_comments_and_other_writers() {
  local f="$TEST_TMPDIR/good.sh" p='|' out=
  {
    echo "grep -q y <<<\"\$x\" || exit 1"
    echo "  # printf '%s' \"\$x\" $p grep -q y: never do this"
    echo "git log $p grep -q y"
    echo "printf '%s\\n' \"\$x\" $p grep -c y"
    echo "printf '%s\\n' \"\$x\" $p grep -o y $p sort"
    echo "printf_all $p grep -q y"
  } > "$f"
  out=$(awk -f "$LINT" "$f")
  assert_eq "" "$out"
}
