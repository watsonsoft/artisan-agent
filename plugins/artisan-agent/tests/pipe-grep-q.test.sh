# Static check: no shell file in the plugin (scripts/, tests/ and the rest)
# pipes echo or printf into grep -q, straight or through middle stages. grep -q
# exits on its first match; a stage still writing takes SIGPIPE, and under
# pipefail the pipeline fails though grep matched (#737, #742, #762). Read the
# text with a here-string instead: grep -q PATTERN <<<"$text".

LINT="$TESTS_DIR/helpers/pipe-grep-q.awk"

# Every shell file under dir: *.sh, plus extensionless files with a shell
# shebang. The case reads the file's name, not its path: a dot in a folder
# name (a worktree such as p717-1210-742.1) would hide every extensionless file.
shell_files() {
  local f= first=
  while IFS= read -r f; do
    case "${f##*/}" in
      *.sh) printf '%s\n' "$f" ;;
      *.*) ;;
      *) IFS= read -r first < "$f" 2>/dev/null || true
         case "$first" in '#!'*bash*|'#!'*/sh|'#!'*/sh' '*|'#!'*'env sh'*) printf '%s\n' "$f" ;; esac ;;
    esac
  done < <(find "$1" -type f ! -path '*/.git/*')
}

# hits dir: the lint's hits over every shell file under dir.
hits() {
  local files=
  files=$(shell_files "$1")
  [ -n "$files" ] || fail "found no shell files under $1"
  tr '\n' '\0' <<<"$files" | xargs -0 awk -f "$LINT"
}

test_no_shell_file_pipes_echo_or_printf_into_grep_q() {
  local hits=
  hits=$(hits "$PLUGIN_ROOT")
  [ -z "$hits" ] || fail "echo or printf piped into grep -q (use grep -q PATTERN <<<\"\$text\"):
$hits"
}

# A planted tree: a .sh script and an extensionless bash script are walked, a
# file of another kind is not.
test_the_walk_finds_a_planted_line_in_a_script_and_a_shebang_file() {
  local root="$TEST_TMPDIR/plugin" p='|' out=
  mkdir -p "$root/scripts" "$root/bin" "$root/docs"
  echo "printf '%s' \"\$x\" $p grep -q y" > "$root/scripts/a.sh"
  { echo '#!/usr/bin/env bash'; echo "echo \"\$x\" $p grep -Eq y"; } > "$root/bin/tool"
  echo "printf x $p grep -q y" > "$root/docs/notes.md"
  out=$(hits "$root" | cut -d: -f1,2 | sort)
  assert_eq "$root/bin/tool:2
$root/scripts/a.sh:1" "$out"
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
    echo "printf '%s' \"\$x\" $p grep --quiet y"
    echo "echo \"\$x\" $p grep -E --silent y"
    echo "echo \"\$x\" $p egrep -q y"
    echo "printf '%s' \"\$x\" $p fgrep -qx y"
  } > "$f"
  out=$(awk -f "$LINT" "$f" | cut -d: -f1,2)
  assert_eq "$f:2
$f:3
$f:4
$f:5
$f:6
$f:7
$f:8
$f:9
$f:10" "$out"
}

# A writer piped into grep -q through middle stages, or across a line
# continuation, takes the same SIGPIPE when the middle stage is cut off (#762).
# A continued line is reported at its first line.
test_the_lint_flags_middle_stages_and_line_continuations() {
  local f="$TEST_TMPDIR/middle.sh" p='|' out=
  {
    echo "ok=1"
    echo "printf '%s\\n' \"\$x\" $p grep -v ROOT= $p grep -q y || exit 1"
    echo "  if echo \"\$x\" $p sed -n 2p $p tr a b $p grep -Eq z; then :; fi"
    echo "printf '%s\\n' \"\$x\" \\"
    echo "  $p grep -q y"
    echo "echo \"\$x\" $p sed 1p \\"
    echo "  $p grep --quiet y"
    echo "echo \"\$x\" $p grep -e pat -q"
    echo "printf x $p grep --regexp=pat -q"
  } > "$f"
  out=$(awk -f "$LINT" "$f" | cut -d: -f1,2)
  assert_eq "$f:2
$f:3
$f:4
$f:6
$f:8
$f:9" "$out"
}

test_the_lint_passes_an_or_list_and_a_continued_line_into_grep_c() {
  local f="$TEST_TMPDIR/good2.sh" p='|' out=
  {
    echo "echo x $p$p grep -q y"
    echo "printf x $p sed 1p $p$p grep -q y"
    echo "printf '%s\\n' \"\$x\" \\"
    echo "  $p grep -c y"
    echo "grep -q y <<<\"\$x\""
  } > "$f"
  out=$(awk -f "$LINT" "$f")
  assert_eq "" "$out"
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
