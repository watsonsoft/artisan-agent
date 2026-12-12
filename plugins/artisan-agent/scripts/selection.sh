#!/usr/bin/env bash
# The selection module (ADR 0008, #793): what a change's tests are.
#
# Usage:
#   selection.sh floor --base REF [--head REF] [--learned FILE]
#                                                the floor of the change base...head
#   selection.sh index                           the test index
#   selection.sh risk --base REF [--head REF] --ticket FILE --out FILE
#                     [--suite CMD] [--config FILE] [--risk-floor RISK]
#                     [--tighten REASON] [--learned FILE]
#                                                the change risk, and the tests
#                                                it runs (the verifier's step)
#   selection.sh shadow --base REF [--head REF] --ticket T --out FILE
#                       [--root DIR] [--results GLOB] [--also TEST]...
#                       [--mode MODE] [--config FILE] [--learned FILE]
#                                                shadow mode's comparison
#                                                (a stage's selection against
#                                                the full suite's results)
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
#     that covers every path under it. --learned FILE names a second file in
#     the same form (a run's misses, not yet in the repo's file, #845).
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
# risk (#839) judges the change risk of base...head (low, medium or high) and
# runs what that risk calls for, as the verifier's step. It reads
# test_selection, selected_tests_command and areas from the project config
# (config.sh, or FILE). With test_selection off or no selected_tests_command
# it judges nothing and runs nothing. Otherwise:
#   - the judgment: claude-sonnet-5-5, capped at $0.25,
#     gets the diff, the ticket (FILE) and the test index, and answers a risk,
#     a one-line reason and the extra tests for effects the floor can't see.
#     A docs-only change (every changed path a .md, .markdown, .rst or .adoc
#     file, or under docs/) is low by the generic default, with no judgment.
#     A judgment that fails or can't be read is medium, saying why.
#   - the floors: an area (areas.<name>) with a risk: of low, medium or high,
#     and a path the change touches (one of its paths, or under one), raises
#     the risk to it, never lowers it. So does --risk-floor (low, medium or
#     high), the ticket's own floor (plan.tickets.<t>.risk_floor: a miss's
#     rework is high, #843). So does --tighten REASON: after a miss in the run
#     every judgement is at least medium (#845), the reason recorded.
#   - what runs: high runs the full suite (CMD); otherwise the extra tests,
#     less the floor and any that aren't test files, through
#     selected_tests_command; none when there are none. In shadow mode
#     nothing runs.
# It writes one JSON record to --out (and prints it): mode, risk, reason,
# judged ({risk, reason, tests, model, cost_usd}, or null), floors (the ones
# that applied: {area | default | ticket | tightened, risk}), floor, tests (the extra tests),
# ran (tests, suite or none), why (when none ran), command, exit_code, passed
# and log (the run's output, beside --out). A red run exits 0: the record
# says so.
#
# shadow (#846) is shadow mode's comparison, run after a stage's full suite.
# The selection it would have run is the floor of base...head plus each
# --also TEST. The full suite's per-test results are the JUnit XML files
# matching test_results in the project config (--results GLOB instead),
# a glob relative to --root (default: the repo's root, where the suite ran).
# Each testcase gives a file (its file attribute, else its testsuite's), a
# name, an outcome (passed, failed, skipped; a failure or error is failed)
# and a time in seconds. A failed test whose file is outside the selection is
# a miss, {test, ticket}. A failure with no file can't be placed: it is
# listed in unattributed, and counts as no miss. With no test_results, no
# file matching, or a file that isn't JUnit XML, nothing is compared: measured
# is false and why starts "not measured". With test_selection not shadow (the
# config's, or --mode MODE, a run's override of it) it records mode only
# (measured null). The record, to --out and printed:
# mode, ticket, measured, why, selection, files (the results files read),
# results ([{file, name, outcome, time}]), failed (the test files that
# failed), misses, unattributed. Exit status as for the others.
#
# A test file is a tracked file whose name matches *.test.*, *.spec.*,
# *_test.*, *_spec.* or test_*.*.
#
# Exit status: 0 ok, 1 not in a git repo or an unknown REF, 2 bad usage.

set -euo pipefail

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'selection.sh: %s\n' "$*" >&2; exit 1; }

LEARNED_FLOOR=.artisan-agent/learned-floor.txt
# A second learned-floor file (--learned): a run's misses, not yet in the repo.
EXTRA_LEARNED=
# floor's temporary files, global so the EXIT trap still sees them.
changed=
tests=
floor_file=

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
  local files=() f=
  for f in "$LEARNED_FLOOR" "$EXTRA_LEARNED"; do
    if [ -n "$f" ] && [ -f "$f" ]; then files+=("$f"); fi
  done
  [ "${#files[@]}" -gt 0 ] || return 0
  awk 'NR == FNR { changed[$0] = 1; next }
    /^[[:space:]]*(#|$)/ { next }
    {
      p = $1; t = $2
      if (t == "") next
      if (p in changed) { print t; next }
      if (p ~ /\/$/) for (c in changed) if (index(c, p) == 1) { print t; next }
    }' "$changed" "${files[@]}"
}

# set_learned file: the --learned file, as an absolute path (the command cds to
# the repo's root).
set_learned() {
  case "$1" in /*) EXTRA_LEARNED=$1 ;; *) EXTRA_LEARNED="$PWD_AT_START/$1" ;; esac
}

cmd_floor() {
  local base= head=HEAD
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
      --head) [ $# -ge 2 ] || usage; head=$2; shift 2 ;;
      --learned) [ $# -ge 2 ] || usage; set_learned "$2"; shift 2 ;;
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

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/headless-lib.sh
. "$SCRIPT_DIR/lib/headless-lib.sh"
# The judgment needs no tool: its prompt holds the diff, the ticket and the
# index. Read is the one it may use, so a look at a file is never a prompt.
headless_args Read
RISK_MODEL=claude-sonnet-5-5
RISK_BUDGET_USD=0.25
# The diff the judgment sees is cut at this many bytes, so its prompt fits the cap.
RISK_DIFF_BYTES=120000

# docs_only changed-file: whether every changed path is documentation.
docs_only() {
  [ -s "$1" ] || return 1
  ! grep -Ev '\.(md|markdown|rst|adoc)$|^docs/' "$1" >/dev/null
}

# judge base head ticket-file floor-file: asks claude for the judgment and
# prints it as {risk, reason, tests, model, cost_usd}, or with error and
# risk medium when it fails or can't be read.
judge() {
  local base=$1 head=$2 ticket=$3 floor=$4 out= rc=0
  out=$( {
    printf 'You judge the change risk of one change, for test selection (ADR 0008). The worker already runs the floor: the tests that name a changed file, and the guard tests. Name the extra tests that could catch an effect the floor cannot see, such as one script reading another'"'"'s output or a field another script parses. Pick them from the test index only. Judge the risk: low (the change cannot break anything the floor and your extra tests do not cover), medium (it might), or high (it changes something many tests depend on: a shared library, a format, the test harness; the full suite runs). Answer with one JSON object and nothing else: {"risk": "low|medium|high", "reason": "<one line>", "tests": ["<test file>", ...]}.\n\n'
    printf '## The ticket\n\n'; cat "$ticket"
    printf '\n\n## The floor\n\n'; cat "$floor"
    printf '\n## The test index\n\n'; cmd_index 2>/dev/null
    printf '\n## The diff\n\n'
    git diff --no-renames "$base...$head" -- | head -c "$RISK_DIFF_BYTES"
  } | claude -p --model "$RISK_MODEL" --max-budget-usd "$RISK_BUDGET_USD" --output-format json \
        "${HEADLESS_ARGS[@]}" 2>/dev/null) || rc=$?
  printf '%s' "$out" | python3 -I -c '
import json, sys
model, rc = sys.argv[1], sys.argv[2]
def fail(why):
    print(json.dumps({"risk": "medium", "reason": "the judgment failed (%s), so medium" % why,
                      "tests": [], "model": model, "cost_usd": cost, "error": why}))
    sys.exit(0)
cost = None
try:
    session = json.loads(sys.stdin.read())
    cost = session.get("total_cost_usd")
    text = session.get("result") or ""
except Exception:
    fail("claude exited %s with no readable output" % rc)
if session.get("is_error") or session.get("subtype", "success") != "success":
    fail("claude ended %s" % session.get("subtype", "in error"))
dec = json.JSONDecoder()
for i, ch in enumerate(text):
    if ch != "{":
        continue
    try:
        j, _ = dec.raw_decode(text[i:])
    except ValueError:
        continue
    if isinstance(j, dict) and j.get("risk") in ("low", "medium", "high"):
        tests = [t for t in (j.get("tests") or []) if isinstance(t, str)]
        print(json.dumps({"risk": j["risk"], "reason": " ".join(str(j.get("reason") or "no reason given").split()),
                          "tests": tests, "model": model, "cost_usd": cost}))
        sys.exit(0)
fail("no risk of low, medium or high in its answer")
' "$RISK_MODEL" "$rc"
}

# area_floors changed-file config-json: the areas whose risk floor applies,
# [{area, risk}], an area applying when a changed path is one of its paths
# or under one, as gate-plan.sh places a ticket in its areas.
area_floors() {
  jq -c --rawfile ch "$1" '[($ch | split("\n") | map(select(. != ""))) as $c
    | (.areas // {}) | to_entries[] | select((.value.risk // "") | IN("low", "medium", "high"))
    | select(any(.value.paths // [] | .[] | tostring | sub("/+$"; ""); . as $p
        | any($c[]; . == $p or startswith($p + "/"))))
    | {area: .key, risk: .value.risk}]' <<<"$2"
}

cmd_risk() {
  local base= head=HEAD ticket= out= suite= config= tfloor= tighten= cfg= mode= stc= judged=null floors='[]' risk= reason=
  while [ $# -gt 0 ]; do
    case "$1" in
      --base|--head|--ticket|--out|--suite|--config|--risk-floor|--tighten|--learned)
        [ $# -ge 2 ] || usage
        case "$1" in
          --base) base=$2 ;; --head) head=$2 ;; --ticket) ticket=$2 ;;
          --out) out=$2 ;; --suite) suite=$2 ;; --config) config=$2 ;;
          --tighten) tighten=$2 ;; --learned) set_learned "$2" ;;
          --risk-floor) case "$2" in low|medium|high) tfloor=$2 ;; *) usage ;; esac ;;
        esac
        shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$base" ] && [ -n "$ticket" ] && [ -n "$out" ] || usage
  [ -f "$ticket" ] || die "no ticket file $ticket"
  case "$out" in /*) ;; *) out="$PWD_AT_START/$out" ;; esac
  cfg=$("$SCRIPT_DIR/config.sh" show ${config:+--file "$config"}) || die "could not read the project config"
  mode=$(jq -r '.test_selection | tostring' <<<"$cfg")
  stc=$(jq -r '.selected_tests_command // "" | tostring' <<<"$cfg")
  if [ "$mode" = off ] || [ "$mode" = false ] || [ -z "$stc" ]; then
    local why="test selection is off"
    [ -n "$stc" ] || why="no selected_tests_command is recorded"
    jq -n --arg m "$mode" --arg why "$why" '{mode: $m, risk: null, reason: "not judged: \($why)", judged: null,
      floors: [], floor: [], tests: [], ran: "none", why: "not judged: \($why)"}' | tee "$out"
    return 0
  fi
  changed=$(mktemp "${TMPDIR:-/tmp}/selection-changed.XXXXXX")
  tests=$(mktemp "${TMPDIR:-/tmp}/selection-tests.XXXXXX")
  floor_file=$(mktemp "${TMPDIR:-/tmp}/selection-floor.XXXXXX")
  trap 'rm -f "$changed" "$tests" "$floor_file"' EXIT
  git diff --name-only --no-renames "$base...$head" -- >"$changed" 2>/dev/null || die "can't diff $base...$head"
  ( cmd_floor --base "$base" --head "$head" ) >"$floor_file"
  test_files >"$tests"
  if docs_only "$changed"; then
    risk=low reason="a docs-only change is low risk (the generic default)"
    floors='[{"default": "docs-only", "risk": "low"}]'
  else
    judged=$(judge "$base" "$head" "$ticket" "$floor_file")
    risk=$(jq -r .risk <<<"$judged") reason=$(jq -r .reason <<<"$judged")
  fi
  floors=$(jq -c --argjson a "$(area_floors "$changed" "$cfg")" --arg tf "$tfloor" --arg tg "$tighten" \
    '. + $a + (if $tf == "" then [] else [{ticket: "risk_floor", risk: $tf}] end)
      + (if $tg == "" then [] else [{tightened: $tg, risk: "medium"}] end)' <<<"$floors")
  # A floor raises the risk, never lowers it.
  local rec=
  rec=$(jq -n --arg m "$mode" --arg r "$risk" --arg why "$reason" --argjson j "$judged" --argjson fl "$floors" \
    --rawfile floor "$floor_file" --rawfile all "$tests" '
    def rank: {low: 0, medium: 1, high: 2}[.];
    ($floor | split("\n") | map(select(. != ""))) as $floor
    | ([$fl[] | select((.risk | rank) > ($r | rank))] | max_by(.risk | rank)) as $up
    | {mode: $m,
       risk: (if $up then $up.risk else $r end),
       reason: (if $up then "\($why); raised to \($up.risk) by \(if $up.area then "the area \($up.area)'"'"'s risk floor" elif $up.tightened then "a miss earlier in the run: \($up.tightened)" else "the ticket'"'"'s risk floor" end)" else $why end),
       judged: $j, floors: $fl, floor: $floor,
       tests: [($j.tests // [])[] | select(. as $t | ($all | split("\n") | index($t)) and ($floor | index($t) | not))] | unique}')
  local ran=none why= command= rc=0 log="${out%.json}.log"
  if [ "$mode" = shadow ]; then
    why="shadow mode: nothing extra runs"
  elif [ "$(jq -r .risk <<<"$rec")" = high ]; then
    if [ -n "$suite" ]; then ran=suite command=$suite; else why="the risk is high, and no suite command was given"; fi
  elif [ "$(jq '.tests | length' <<<"$rec")" -gt 0 ]; then
    ran=tests command=$(jq -r --arg c "$stc" '(.tests | map(@sh) | join(" ")) as $t
      | if ($c | contains("{tests}")) then $c | gsub("\\{tests\\}"; $t) else "\($c) \($t)" end' <<<"$rec")
  else
    why="no extra tests: the floor covers the change"
  fi
  if [ "$ran" != none ]; then
    bash -c "$command" >"$log" 2>&1 || rc=$?
  fi
  jq --arg ran "$ran" --arg why "$why" --arg c "$command" --argjson rc "$rc" --arg log "$log" '
    . + {ran: $ran}
    + (if $ran == "none" then {why: $why}
       else {command: $c, exit_code: $rc, passed: ($rc == 0), log: $log} end)' <<<"$rec" | tee "$out"
}

# read_junit files...: the testcases of each JUnit XML file as one JSON
# object, {results: [{file, name, outcome, time}]}, or {error} naming the file
# that is not readable.
read_junit() {
  python3 -I -c '
import json, sys
import xml.etree.ElementTree as ET
root = sys.argv[1].rstrip("/") + "/"
def norm(f):
    if not f:
        return None
    if f.startswith(root):
        f = f[len(root):]
    while f.startswith("./"):
        f = f[2:]
    return f
out = []
for path in sys.argv[2:]:
    try:
        tree = ET.parse(path)
    except Exception:
        print(json.dumps({"error": "%s is not readable as JUnit XML" % norm(path)}))
        sys.exit(0)
    def walk(node, suite_file):
        if node.tag == "testsuite":
            suite_file = node.get("file") or suite_file
        if node.tag == "testcase":
            kids = {c.tag for c in node}
            outcome = "failed" if kids & {"failure", "error"} else "skipped" if "skipped" in kids else "passed"
            try:
                secs = float(node.get("time") or 0)
            except ValueError:
                secs = 0
            out.append({"file": norm(node.get("file") or suite_file), "name": node.get("name"),
                        "outcome": outcome, "time": secs})
        for c in node:
            walk(c, suite_file)
    walk(tree.getroot(), None)
print(json.dumps({"results": out}))
' "$@"
}

cmd_shadow() {
  local base= head=HEAD ticket= out= root= results= config= cfg= mode= modeflag= sel= rec= read= why=
  local -a also=() files=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --base|--head|--ticket|--out|--root|--results|--config|--also|--learned|--mode)
        [ $# -ge 2 ] || usage
        case "$1" in
          --base) base=$2 ;; --head) head=$2 ;; --ticket) ticket=$2 ;; --out) out=$2 ;; --mode) modeflag=$2 ;;
          --root) root=$2 ;; --results) results=$2 ;; --config) config=$2 ;;
          --also) also+=("$2") ;; --learned) set_learned "$2" ;;
        esac
        shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$base" ] && [ -n "$ticket" ] && [ -n "$out" ] || usage
  case "$out" in /*) ;; *) out="$PWD_AT_START/$out" ;; esac
  case "$root" in "") root=$PWD ;; /*) ;; *) root="$PWD_AT_START/$root" ;; esac
  cfg=$("$SCRIPT_DIR/config.sh" show ${config:+--file "$config"}) || die "could not read the project config"
  mode=${modeflag:-$(jq -r '.test_selection | tostring' <<<"$cfg")}
  if [ "$mode" != shadow ]; then
    jq -n --arg m "$mode" --arg t "$ticket" '{mode: $m, ticket: $t, measured: null, why: "not in shadow mode"}' | tee "$out"
    return 0
  fi
  sel=$( { cmd_floor --base "$base" --head "$head" ${EXTRA_LEARNED:+--learned "$EXTRA_LEARNED"}
           [ "${#also[@]}" -eq 0 ] || printf '%s\n' "${also[@]}"; } | sort -u | sed '/^$/d' | jq -Rsc 'split("\n") | map(select(. != ""))')
  [ -n "$results" ] || results=$(jq -r '.test_results // "" | tostring' <<<"$cfg")
  if [ -z "$results" ]; then
    why="not measured: no test_results is recorded, so there are no per-test results to compare"
  else
    # shellcheck disable=SC2206
    files=($(cd "$root" && shopt -s nullglob && printf '%s\n' $results))
    if [ "${#files[@]}" -eq 0 ]; then
      why="not measured: no test results found at $results"
    else
      read=$(cd "$root" && read_junit "$root" "${files[@]}")
      why=$(jq -r '.error // ""' <<<"$read")
      [ -z "$why" ] || why="not measured: $why"
    fi
  fi
  if [ -n "$why" ]; then
    rec=$(jq -nc --arg t "$ticket" --argjson s "$sel" --arg why "$why" \
      '{mode: "shadow", ticket: $t, measured: false, why: $why, selection: $s, files: [], results: [], failed: [], misses: [], unattributed: []}')
  else
    rec=$(jq -c --arg t "$ticket" --argjson s "$sel" --argjson files "$(printf '%s\n' "${files[@]}" | jq -Rsc 'split("\n") | map(select(. != ""))')" '
      [.results[] | select(.outcome == "failed")] as $f
      | {mode: "shadow", ticket: $t, measured: true, selection: $s, files: $files, results: .results,
         failed: ([$f[] | .file | select(. != null)] | unique),
         misses: ([$f[] | .file | select(. != null and (. as $x | $s | index($x) | not))] | unique | map({test: ., ticket: $t})),
         unattributed: [$f[] | select(.file == null) | .name]}' <<<"$read")
  fi
  printf '%s\n' "$rec" | tee "$out"
}

[ $# -ge 1 ] || usage
cmd=$1
PWD_AT_START=$PWD
shift
top=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
cd "$top"
case "$cmd" in
  floor) cmd_floor "$@" ;;
  index) cmd_index "$@" ;;
  risk) cmd_risk "$@" ;;
  shadow) cmd_shadow "$@" ;;
  *) usage ;;
esac
