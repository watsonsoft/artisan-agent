#!/usr/bin/env bash
# A journey-step ticket's built screenshot (#333): the step captured from the
# worker's build with the product's capture command (capture.sh), kept in the
# run folder beside the evidence record. The verifier counts it as the
# evidence for the ticket's built-screenshot criterion and compares it with
# the design screenshot from the spec's Experience section; any difference
# goes to the ticket's Human check (verify.sh judge).
#
# Usage:
#   built-screenshot.sh capture --run-dir DIR --ticket T --attempt N --step STEP [--file CONFIG]
#       from the worker's worktree: capture STEP into DIR/screenshots/T.N/
#       and print the entry for the evidence record's built_screenshots,
#       {"step", "files": [paths relative to DIR], "captured_with"}. STEP may
#       carry its journey in front, as a ticket's Steps line cites it
#       ("Checkout: pick-plan"); the capture gets the part after the last ": ".
#   built-screenshot.sh stored --run-dir DIR --record FILE
#       the record's built_screenshots whose files are all inside DIR and
#       exist, as a JSON array of {"step", "files"}; [] for a record that is
#       missing or lists none.
#
# Exit status: 0 done; 1 the capture failed or captured nothing (capture.sh's
# why on stderr), or the record is unreadable; 2 bad usage; 16 no
# capture_command recorded.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'built-screenshot.sh: %s\n' "$*" >&2; exit 1; }

cmd=${1:-}
[ $# -gt 0 ] && shift || usage
run= ticket= attempt= step= file= record=
while [ $# -gt 0 ]; do
  case "$1" in
    --run-dir) [ $# -ge 2 ] || usage; run=$2; shift 2 ;;
    --ticket) [ $# -ge 2 ] || usage; ticket=$2; shift 2 ;;
    --attempt) [ $# -ge 2 ] || usage; attempt=$2; shift 2 ;;
    --step) [ $# -ge 2 ] || usage; step=$2; shift 2 ;;
    --file) [ $# -ge 2 ] || usage; file=$2; shift 2 ;;
    --record) [ $# -ge 2 ] || usage; record=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$run" ] || usage
[ -d "$run" ] || die "no such run folder: $run"
run=$(cd "$run" && pwd)

case "$cmd" in
  capture)
    [ -n "$ticket" ] && [ -n "$step" ] || usage
    case "$attempt" in ''|*[!0-9]*) usage ;; esac
    case "$ticket" in *[!A-Za-z0-9._-]*) die "the ticket must be a file name, got: $ticket" ;; esac
    name=${step##*: }
    rel="screenshots/$ticket.$attempt"
    out=$("$SCRIPT_DIR/capture.sh" "$name" "$run/$rel" ${file:+--file "$file"}) || exit $?
    printf '%s\n' "$out" | jq -R --arg run "$run/" -s --arg step "$step" \
      '{step: $step, files: [split("\n")[] | select(. != "") | ltrimstr($run)], captured_with: "capture_command"}' ;;
  stored)
    [ -n "$record" ] || usage
    if [ ! -f "$record" ]; then echo '[]'; exit 0; fi
    entries=$(jq -c '[(.built_screenshots // []) | if type == "array" then .[] else empty end | objects
        | {step: (.step // "" | tostring), files: [(.files // []) | if type == "array" then .[] else . end | strings]}
        | select(.step != "" and (.files | length) > 0)]' "$record") || die "cannot read the record $record"
    keep='[]'
    while IFS= read -r e; do
      ok=1
      while IFS= read -r f; do
        case "$f" in /* | ../* | */../* | */.. | ..) ok= ; break ;; esac
        [ -f "$run/$f" ] || { ok= ; break; }
      done < <(jq -r '.files[]' <<<"$e")
      [ -z "$ok" ] || keep=$(jq -c --argjson e "$e" '. + [$e]' <<<"$keep")
    done < <(jq -c '.[]' <<<"$entries")
    printf '%s\n' "$keep" ;;
  *) usage ;;
esac
