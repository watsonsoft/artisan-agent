#!/usr/bin/env bash
# The selection module (ADR 0008, #793): what a change's tests are.
#
# Usage:
#   selection.sh floor --base REF [--head REF]   the floor of the change base...head
#   selection.sh index                           the test index
#
# Run inside the project's repo; paths are relative to its root.
#
# floor prints, one per line and sorted, every test file that:
#   - names a changed path: its text holds the path's file name, not as part
#     of a longer name (a changed test file names itself);
#   - is a guard test: a "guard <name>" line in a guard.txt names it, the
#     test file <name> or <name>.<anything> in that guard.txt's folder;
#   - is in the learned floor for a changed path: .artisan-agent/learned-floor.txt
#     at the repo root, one "<path> <test file>" per line (# comments and
#     blank lines skipped), where <path> is a file, or a folder ending in /
#     that covers every path under it.
# The changed paths are git diff --name-only REF...HEAD (head defaults to
# HEAD). Only test files present in the working tree are printed. An empty
# floor prints nothing.
#
# index prints one line per test file, "<path>: <header>", sorted, where the
# header is the first sentence of the file's opening comment (after a #!
# line), joined onto one line with its comment marks taken off; a file that
# opens with code has an empty header.
# The index is cached in the repo's git folder, keyed by the test files'
# names and contents, and rebuilt when any test file is added, removed or
# changed; a rebuild says so on stderr.
#
# A test file is a tracked file whose name matches *.test.*, *.spec.*,
# *_test.*, *_spec.* or test_*.*.
#
# Exit status: 0 ok, 1 not in a git repo or an unknown REF, 2 bad usage.

set -euo pipefail

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'selection.sh: %s\n' "$*" >&2; exit 1; }

LEARNED_FLOOR=.artisan-agent/learned-floor.txt
# floor's temporary files, global so the EXIT trap still sees them.
changed=
tests=

# present: the lines of stdin that name a file in the working tree.
present() {
  local f=
  while IFS= read -r f; do
    if [ -f "$f" ]; then printf '%s\n' "$f"; fi
  done
}

# test_files: every test file in the working tree, one per line, sorted.
test_files() {
  git ls-files | awk '{ b = $0; sub(/.*\//, "", b) }
    b ~ /\.test\.|\.spec\.|_test\.|_spec\.|^test_.*\./ { print }' | present
}

# ere_escape: stdin with every ERE metacharacter escaped.
ere_escape() { sed 's/[][\.*^$+?(){}|/]/\\&/g'; }

# named_tests changed-file tests-file: the test files naming a changed path.
named_tests() {
  local changed=$1 tests=$2 names= t=
  # A changed test file names itself.
  grep -Fxf "$changed" "$tests" || true
  names=$(sed 's|.*/||' "$changed" | sort -u | ere_escape | paste -sd '|' -)
  [ -n "$names" ] || return 0
  while IFS= read -r t; do
    grep -qE "(^|[^A-Za-z0-9_.-])($names)(\$|[^A-Za-z0-9_-])" "$t" && printf '%s\n' "$t"
  done <"$tests"
  return 0
}

# guard_tests tests-file: the test files a guard.txt names.
guard_tests() {
  local tests=$1 list= dir= kind= name= rest=
  { git ls-files | grep -E '(^|/)guard\.txt$' || true; } | while IFS= read -r list; do
    [ -f "$list" ] || continue
    dir=$(dirname "$list")
    [ "$dir" = . ] && dir= || dir="$dir/"
    while read -r kind name rest; do
      [ "$kind" = guard ] && [ -n "$name" ] || continue
      awk -v d="$dir" -v n="$name" 'index($0, d) == 1 {
          b = substr($0, length(d) + 1)
          if (b !~ /\// && (b == n || index(b, n ".") == 1)) print
        }' "$tests"
    done <"$list"
  done
}

# learned_tests changed-file: the learned floor's test files for the changed paths.
learned_tests() {
  local changed=$1
  [ -f "$LEARNED_FLOOR" ] || return 0
  awk 'NR == FNR { changed[$0] = 1; next }
    /^[[:space:]]*(#|$)/ { next }
    {
      p = $1; t = $2
      if (t == "") next
      if (p in changed) { print t; next }
      if (p ~ /\/$/) for (c in changed) if (index(c, p) == 1) { print t; next }
    }' "$changed" "$LEARNED_FLOOR"
}

cmd_floor() {
  local base= head=HEAD
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
      --head) [ $# -ge 2 ] || usage; head=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$base" ] || usage
  changed=$(mktemp "${TMPDIR:-/tmp}/selection-changed.XXXXXX")
  tests=$(mktemp "${TMPDIR:-/tmp}/selection-tests.XXXXXX")
  trap 'rm -f "$changed" "$tests"' EXIT
  git diff --name-only --no-renames "$base...$head" -- >"$changed" 2>/dev/null \
    || die "can't diff $base...$head"
  test_files >"$tests"
  { named_tests "$changed" "$tests"; guard_tests "$tests"; learned_tests "$changed"; } \
    | sort -u | present
}

# header file: the first sentence of the file's opening comment (after a #!
# line), its lines joined into one and their comment marks taken off.
header() {
  awk 'NR == 1 && /^#!/ { next }
    /^[[:space:]]*$/ { if (text != "") exit; next }
    {
      line = $0
      if (line !~ /^[[:space:]]*(#|\/\/|--|;|\/\*|\*|"""|'"'''"')/) exit
      sub(/^[[:space:]]*(#+|\/\/+|--+|;+|\/\*+|\*+|"""|'"'''"')[[:space:]]*/, "", line)
      sub(/[[:space:]]*(\*\/|"""|'"'''"')[[:space:]]*$/, "", line)
      if (line == "") { if (text != "") exit; next }
      text = (text == "") ? line : text " " line
      if (match(text, /\.( |$)/)) { text = substr(text, 1, RSTART); exit }
    }
    END { print text }' "$1"
}

cmd_index() {
  [ $# -eq 0 ] || usage
  local tests= key= dir= cache= tmp= f=
  tests=$(test_files)
  key=$( { printf '%s\n' "$tests"; [ -z "$tests" ] || printf '%s\n' "$tests" | git hash-object --stdin-paths; } \
    | git hash-object --stdin)
  dir="$(git rev-parse --path-format=absolute --git-common-dir)/artisan-agent/test-index"
  cache="$dir/$key.txt"
  if [ ! -f "$cache" ]; then
    mkdir -p "$dir"
    tmp=$(mktemp "$dir/.build.XXXXXX")
    [ -z "$tests" ] || printf '%s\n' "$tests" | while IFS= read -r f; do
      printf '%s: %s\n' "$f" "$(header "$f")"
    done >"$tmp"
    mv "$tmp" "$cache"
    # Only the newest index is kept.
    for f in "$dir"/*.txt; do [ "$f" = "$cache" ] || rm -f "$f"; done
    printf 'selection.sh: built the test index (%s test files)\n' "$(grep -c . "$cache" || true)" >&2
  fi
  cat "$cache"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
top=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
cd "$top"
case "$cmd" in
  floor) cmd_floor "$@" ;;
  index) cmd_index "$@" ;;
  *) usage ;;
esac
