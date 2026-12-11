# The walk the whole-tree shell lints share (bare-local, pipe-grep-q):
# tests/helpers/shell-files.sh.

. "$TESTS_DIR/helpers/shell-files.sh"

test_shell_files_finds_sh_files_and_shell_shebangs_only() {
  local d="$TEST_TMPDIR/tree" out=
  mkdir -p "$d/scripts" "$d/bin" "$d/docs" "$d/.git"
  printf 'echo a\n' > "$d/scripts/a.sh"
  printf '#!/usr/bin/env bash\n' > "$d/bin/bash-env"
  printf '#!/bin/bash\n' > "$d/bin/bash-abs"
  printf '#!/bin/sh\n' > "$d/bin/sh-abs"
  printf '#!/bin/sh -e\n' > "$d/bin/sh-flag"
  printf '#!/usr/bin/env sh\n' > "$d/bin/sh-env"
  printf '#!/usr/bin/env python3\n' > "$d/bin/py"
  printf 'no shebang\n' > "$d/bin/plain"
  : > "$d/bin/empty"
  printf '#!/bin/bash\n' > "$d/docs/notes.md"
  printf 'echo a\n' > "$d/.git/hook.sh"
  out=$(shell_files "$d" | sort)
  assert_eq "$d/bin/bash-abs
$d/bin/bash-env
$d/bin/sh-abs
$d/bin/sh-env
$d/bin/sh-flag
$d/scripts/a.sh" "$out"
}

# An unreadable file is skipped without a word on stderr, as head 2>/dev/null
# did in bare-local's old copy.
test_shell_files_skips_an_unreadable_file_quietly() {
  local d="$TEST_TMPDIR/locked" out= err="$TEST_TMPDIR/err"
  mkdir -p "$d"
  printf '#!/bin/bash\n' > "$d/tool"
  chmod 000 "$d/tool"
  out=$(shell_files "$d" 2>"$err")
  chmod 644 "$d/tool"
  assert_eq "" "$out"
  assert_eq "" "$(cat "$err")"
}

# The case reads the file's name, not its path: a dot in a folder name (a
# worktree such as p717-1210-761.1) would hide every extensionless file (#761).
test_shell_files_finds_extensionless_scripts_under_a_dotted_folder() {
  local d="$TEST_TMPDIR/p717-1210-761.1" out=
  mkdir -p "$d/bin"
  printf '#!/usr/bin/env bash\nf() { local x; }\n' > "$d/bin/tool"
  printf 'not a script\n' > "$d/notes.txt"
  out=$(shell_files "$d")
  assert_eq "$d/bin/tool" "$out"
}
