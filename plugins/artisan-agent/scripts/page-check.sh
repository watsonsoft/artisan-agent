#!/usr/bin/env bash
# The page-script check for a UI ticket (#268). A ticket whose diff changes a
# served HTML page has that page's scripts loaded, so a script that doesn't
# run (a duplicate `const`, a top-level error) fails before merge, not on the
# Artisan's screen.
#
# Usage:
#   page-check.sh run --repo DIR --base BASE --tip TIP [--file CONFIG] [--command CMD]
#
# Looks at `git diff BASE...TIP` in DIR for .html and .htm files, and the pages
# that name a changed .js or .mjs file. With none it
# runs nothing and prints {"checked": false, ...}. Otherwise:
#   - CMD, or page_check_command from the project config (.artisan-agent/
#     config.yml, or CONFIG), is run instead of the built-in check, with bash
#     in DIR and the changed pages, one per line, in ARTISAN_PAGE_FILES. A
#     non-zero exit is the error, its output tail the message.
#   - With none, the built-in check (lib/page-scripts.js, node, no browser)
#     parses every inline script of each changed page, and the local scripts
#     it loads, and runs them against a stub document and window, in order, in
#     one scope as a browser would. A syntax error or a top-level error is the
#     page's error. Without node on PATH it checks nothing and says so.
#
# Prints one JSON object: {"checked", "ran": "built-in" | "command" | null,
# "passed", "pages": [{"file", "scripts", "error"?}], "errors": [{"file",
# "message"}], "skipped"?: why}. "passed" is true when nothing is red (also
# when nothing was checked), so a reader goes by "checked" for what was looked at.
#
# Exit status: 0 passed or nothing to check; 1 a page script failed; 2 bad usage.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'page-check.sh: %s\n' "$*" >&2; exit 2; }

[ "${1:-}" = run ] || usage
shift
repo= base= tip= cfg= cmd=
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
    --tip) [ $# -ge 2 ] || usage; tip=$2; shift 2 ;;
    --file) [ $# -ge 2 ] || usage; cfg=$2; shift 2 ;;
    --command) [ $# -ge 2 ] || usage; cmd=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$repo" ] && [ -n "$base" ] && [ -n "$tip" ] || usage
command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

# The pages the diff changes (a deleted one has nothing to load).
pages=$(git -C "$repo" diff --name-only --diff-filter=d "$base...$tip" -- '*.html' '*.htm') \
  || die "could not diff $base...$tip in $repo"
# And the pages that load a changed script, by its file name.
for js in $(git -C "$repo" diff --name-only --diff-filter=d "$base...$tip" -- '*.js' '*.mjs'); do
  pages=$(printf '%s\n%s\n' "$pages" "$(git -C "$repo" grep -lF -e "$(basename "$js")" -- '*.html' '*.htm' || true)")
done
pages=$(printf '%s\n' "$pages" | sed '/^$/d' | sort -u)
if [ -z "$pages" ]; then
  echo '{"checked": false, "ran": null, "passed": true, "pages": [], "errors": [], "skipped": "no HTML page in the diff"}'
  exit 0
fi
pages_json=$(printf '%s\n' "$pages" | jq -R . | jq -sc .)

if [ -z "$cmd" ]; then
  if [ -n "$cfg" ]; then
    cmd=$("$SCRIPT_DIR/config.sh" get page_check_command --file "$cfg" 2>/dev/null | jq -r '. // empty') || cmd=
  else
    cmd=$(cd "$repo" && "$SCRIPT_DIR/config.sh" get page_check_command 2>/dev/null | jq -r '. // empty') || cmd=
  fi
fi

if [ -n "$cmd" ]; then
  out=$(cd "$repo" && ARTISAN_PAGE_FILES="$pages" bash -c "$cmd" 2>&1) && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then
    jq -n --argjson p "$pages_json" '{checked: true, ran: "command", passed: true, pages: [$p[] | {file: ., scripts: null}], errors: []}'
    exit 0
  fi
  tail_=$(printf '%s\n' "$out" | tail -n 20)
  jq -n --argjson p "$pages_json" --arg c "$cmd" --arg o "$tail_" --argjson rc "$rc" \
    '{checked: true, ran: "command", passed: false, pages: [$p[] | {file: ., scripts: null}],
      errors: [{file: ($p | join(", ")), message: "page_check_command `\($c)` exited \($rc): \($o)"}]}'
  exit 1
fi

if ! command -v node >/dev/null 2>&1; then
  jq -n --argjson p "$pages_json" '{checked: false, ran: null, passed: true, pages: [$p[] | {file: ., scripts: null}], errors: [],
    skipped: "node was not found on PATH, so the page scripts were not loaded; set page_check_command to check them another way"}'
  exit 0
fi

# The pages are read from DIR's files, so DIR is a checkout of TIP (the
# verifier's worktree is).
res=$(cd "$repo" && printf '%s\n' "$pages" | tr '\n' '\0' | xargs -0 node "$SCRIPT_DIR/lib/page-scripts.js") \
  || die "the page-script loader failed"
out=$(jq -c '{checked: true, ran: "built-in",
    passed: ([.pages[] | select(.error)] | length == 0), pages: .pages,
    errors: [.pages[] | select(.error) | {file, message: .error}]}' <<<"$res")
printf '%s\n' "$out"
[ "$(jq -r .passed <<<"$out")" = true ]
