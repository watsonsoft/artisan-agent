#!/usr/bin/env bash
# The project's recorded checks: the one reader of CODING_STANDARDS.md
# `## Checks`, where /artisan-agent:setup records each check it proved can
# fail. The worker, the verifier and the plan step all read checks through
# this script, never on their own. With none recorded, each falls back to
# what it finds and says so: the fallback line always starts
# "no recorded checks". Rules: ${CLAUDE_PLUGIN_ROOT}/references/checks.md.
#
# Usage:
#   checks.sh json  [--file F | --dir D]
#       the recorded checks as JSON: {recorded, file, checks: [{command,
#       proven_on, break, needs, hermetic, unproven, waiver}], scheduled,
#       waivers: [{subject, reason}], unwaived, reason (when none)}. unproven
#       is why a check marked unproven has no proof (null for the others),
#       waiver the reason of its `## Waivers` line (#550); a check marked
#       "(scheduled)" is only in scheduled, so no command here runs it. needs lists the
#       capabilities of "(needs: a, b)" (#542; [] when the line doesn't say;
#       an old runs_locally mac reads as macos, never as ci).
#       Exit 0, or 1 for a needs or runs_locally that can't be read.
#   checks.sh unwaived [--file F | --dir D]
#       one line per unproven check, scheduled or not, that has no waiver
#       line. Exit 0.
#   checks.sh unrecorded-jobs [--file F | --dir D] [--workflow W]
#       one line per job of the gate workflow W (default: D's config,
#       ci_gate.workflow) that can block a merge and runs no recorded check.
#       Exit 0; 1 a workflow that can't be read; 16 no gate workflow; 64 a CI
#       provider that can't list jobs.
#   checks.sh list  [--file F | --dir D]
#       one recorded command per line. 16 when none (the reason on stderr).
#   checks.sh suite [--file F | --dir D]
#       one command for `sh -c` that runs every recorded check in order and
#       fails if any fails: the plan's suite_command. 16 when none.
#   checks.sh ci-only [--file F | --dir D]
#       one line per recorded check this machine leaves to CI (#194, #542):
#       one that needs a capability this machine lacks (merge-gate.sh show's
#       capabilities; no machine has ci), whatever its merge gate mode.
#       Prints nothing when there is none or with none recorded. Exit 0.
#   checks.sh run   [--file F | --dir D] [--in DIR] [--out FILE] [--ledger L] [--worker [--suite CMD] | --leave-ci] [-- FOUND...]
#       runs every recorded check (sh -c, in DIR), all of them, in order, and
#       prints the results as JSON (the evidence record's "checks"):
#         {recorded: true, file, results: [{command, passed, exit_code,
#          result, seconds (how long it ran, #347), log}], not_run: [each FOUND command, never run]}
#       With none recorded, runs the FOUND commands instead (what the caller
#       discovered) and says so:
#         {recorded: false, file, reason, fallback: "no recorded checks
#          (<reason>): found `a`, `b`", results: [...]}
#       --worker is for the implementing worker: a recorded check that is the
#       run's suite command (the command `checks.sh suite` prints, or --suite
#       CMD when the plan's suite_command differs) is not run: it is the
#       worker's full suite (worker-suite.sh, #406) and is listed in not_run,
#       "<command>: not run here (it is the run's suite command: the merge
#       gate runs it, and a worker runs it through worker-suite.sh)". A check ci-only lists is not
#       run either: it is listed in not_run, "<command>: runs on CI on the
#       branch (needs: <needs>; this machine lacks <missing>)", and in ci_only (present only when
#       there is one), for the worker's CI run on its branch (worker-ci.sh).
#       The merge gate never passes
#       --worker; the verifier passes it (with --suite) only on a machine whose
#       merge gate runs on CI (merge-gate.sh), otherwise it runs the suite
#       too. A check is the suite when its command equals that command exactly.
#       --leave-ci leaves out only the ci-only checks, listed the same way, and
#       runs the suite: the verifier's, on a local merge gate.
#       Each check runs at background priority unless host.json says
#       local_suite_priority: normal (lib/priority-lib.sh, #248); a bad value
#       is refused (exit 1) before any check runs.
#       --out also writes the JSON to FILE (atomically) and each check's full
#       output beside it, in FILE's name with .logs/<n>.log.
#       --ledger writes each recorded check's result to the results ledger
#       L (default: ARTISAN_RUN_DIR/ledger when that is set; none otherwise;
#       #546, ADR 0006), and only when DIR is a clean checkout of a committed
#       tree: nothing uncommitted, nothing untracked. An entry,
#       L/<key>.json beside its log L/<key>.log, is keyed by tree, command and
#       environment (this machine's OS plus the check's needs):
#         {tree, commit, command, environment: {os, needs}, hermetic, passed,
#          exit_code, result, seconds, log, written_at}
#       and a later run of the same key replaces it. Each result then names
#       its entry in "ledger", and the output adds ledger: {dir, tree,
#       commit}; from a dirty checkout no entry is written and ledger is
#       {dir, written: false, why}. A check that leaves the checkout changed
#       writes no entry, nor does any check after it: each such result says
#       why in ledger_why. A FOUND command is never ledgered.
#       Exit 0 every check passed, 7 a check failed, 16 nothing to run.
#   checks.sh ledger [--file F | --dir D] [--ledger L] --tree T --command C
#       the ledger entries offered for reuse here, as a JSON array: those for
#       tree T and command C, a hermetic one from any environment, a
#       non-hermetic one only from this one (OS plus C's recorded needs; the
#       host a suite ran on is not compared, and an entry from a host whose OS
#       isn't known is never offered). A command joining several checks, as
#       `checks.sh suite` does, is non-hermetic when any check it joins is,
#       and needs what any of them needs. A command that is neither a
#       recorded check nor such a join is non-hermetic.
#       No ledger, or nothing in it: []. Exit 0, 2 without T, C or L.
#   checks.sh record [--dir D] [--ledger L] --commit S --command C --exit-code N --log F [--host H] [--seconds N]
#       writes the ledger entry for C run on S in a fresh clone of it (the
#       worker's full suite, worker-suite.sh), so the suite's result is in the
#       ledger too and its environment names the host it ran on ({os, needs,
#       host}; os null unless H is this machine). Prints {ledger: <entry>}, or
#       {ledger: null, ledger_why} with no ledger. Exit 0, 1 unknown S, 2 usage.
#
# F defaults to D/CODING_STANDARDS.md; D and DIR default to the top of the
# git checkout holding the current directory (or the current directory).
#
# Exit status: 0 ok, 1 error, 2 bad usage, 7 a check failed (run), 16 no
# checks recorded (list, suite) or nothing to run (run).
#
# Portable to bash 3.2 (macOS) and Linux. Needs python3 and jq.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/priority-lib.sh
. "$SCRIPT_DIR/lib/priority-lib.sh"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'checks.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

top() { git rev-parse --show-toplevel 2>/dev/null || pwd; }

FILE= IN= OUT= WORKER=0 LEAVE_CI=0 SUITE= LEDGER=${ARTISAN_RUN_DIR:+$ARTISAN_RUN_DIR/ledger} TREE= WORKFLOW= DIR= COMMAND= COMMIT= EXIT_CODE= LOGFILE= HOST= SECONDS_TOOK=0
FOUND=()
parse() { # the options shared by every command
  local dir=
  while [ $# -gt 0 ]; do
    case "$1" in
      --file) [ $# -ge 2 ] || usage; FILE=$2; shift 2 ;;
      --dir) [ $# -ge 2 ] || usage; dir=$2; shift 2 ;;
      --in) [ $# -ge 2 ] || usage; IN=$2; shift 2 ;;
      --out) [ $# -ge 2 ] || usage; OUT=$2; shift 2 ;;
      --worker) WORKER=1; shift ;;
      --leave-ci) LEAVE_CI=1; shift ;;
      --workflow) [ $# -ge 2 ] || usage; WORKFLOW=$2; shift 2 ;;
      --suite) [ $# -ge 2 ] || usage; SUITE=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] || usage; LEDGER=$2; shift 2 ;;
      --tree) [ $# -ge 2 ] || usage; TREE=$2; shift 2 ;;
      --command) [ $# -ge 2 ] || usage; COMMAND=$2; shift 2 ;;
      --commit) [ $# -ge 2 ] || usage; COMMIT=$2; shift 2 ;;
      --exit-code) [ $# -ge 2 ] || usage; EXIT_CODE=$2; shift 2 ;;
      --log) [ $# -ge 2 ] || usage; LOGFILE=$2; shift 2 ;;
      --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
      --seconds) [ $# -ge 2 ] || usage; SECONDS_TOOK=$2; shift 2 ;;
      --) shift; FOUND=("$@"); break ;;
      *) usage ;;
    esac
  done
  [ -z "$FILE" ] || [ -z "$dir" ] || usage
  [ -z "$SUITE" ] || [ "$WORKER" = 1 ] || usage
  [ "$LEAVE_CI" = 0 ] || [ "$WORKER" = 0 ] || usage
  [ -n "$dir" ] || dir=$(top)
  DIR=$dir
  [ -n "$FILE" ] || FILE="$dir/CODING_STANDARDS.md"
  case "$FILE" in /*) ;; *) FILE="$(pwd)/$FILE" ;; esac
  [ -n "$IN" ] || IN=$(top)
  [ -d "$IN" ] || die "no directory to run the checks in: $IN"
}

recorded_json() { python3 -I "$SCRIPT_DIR/lib/checks.py" "$FILE" || die "could not read $FILE"; }

commands_or_16() { # json -> the commands, or 16 with the reason
  local json=$1
  if [ "$(printf '%s' "$json" | jq -r .recorded)" != true ]; then
    printf 'checks.sh: no recorded checks (%s)\n' "$(printf '%s' "$json" | jq -r .reason)" >&2
    exit 16
  fi
  printf '%s' "$json" | jq -r '.checks[].command'
}

cmd_suite() {
  local json=
  json=$(recorded_json)
  commands_or_16 "$json" >/dev/null
  # One check runs as it is; several each run in a subshell, so a check's own
  # ||, ; or & can't change what the && between them means.
  printf '%s' "$json" | jq -r '.checks | map(.command)
    | if length == 1 then .[0] else map("( " + . + " )") | join(" && ") end'
}

# ci_only_json json: the recorded checks this machine leaves to CI, as
# [{command, needs, missing}]: those needing a capability it lacks.
ci_only_json() {
  local show="" caps=""
  if [ "$(printf '%s' "$1" | jq -r '.recorded and any(.checks[]; .needs != [])')" != true ]; then echo '[]'; return 0; fi
  show=$("$SCRIPT_DIR/merge-gate.sh" show) || die "could not tell this machine's capabilities (merge-gate.sh show)"
  caps=$(printf '%s' "$show" | jq -c .capabilities)
  printf '%s' "$1" | jq -c --argjson caps "$caps" '
    [.checks[] | {command, needs, missing: (.needs - $caps)} | select(.missing != [])]'
}

cmd_ci_only() {
  local json=""
  json=$(recorded_json)
  ci_only_json "$json" | jq -r '.[].command'
}

# Reads DIR's own config, not the main checkout's: setup runs this on its
# worktree, before the config it writes has landed.
cmd_unrecorded_jobs() {
  local cfg='{}' jobs=""
  if [ -f "$DIR/.artisan-agent/config.yml" ]; then
    cfg=$("$SCRIPT_DIR/config.sh" show --file "$DIR/.artisan-agent/config.yml") || die "could not read $DIR/.artisan-agent/config.yml"
  fi
  [ -n "$WORKFLOW" ] || WORKFLOW=$(printf '%s' "$cfg" | jq -r '.ci_gate.workflow // empty')
  if [ -z "$WORKFLOW" ]; then
    echo "checks.sh: no gate workflow (ci_gate.workflow, or --workflow)" >&2
    exit 16
  fi
  jobs=$("$SCRIPT_DIR/ci-provider.sh" --provider "$(printf '%s' "$cfg" | jq -r '.ci_gate.provider // "github-actions"')" \
    gate-jobs "$DIR" "$WORKFLOW") || exit $?
  printf '%s' "$jobs" | python3 -I "$SCRIPT_DIR/lib/checks.py" "$FILE" --unrecorded || die "could not compare $FILE with $WORKFLOW"
}

# host_os: macos, linux or windows (ARTISAN_HOST_OS stands in for uname, as
# in merge-gate.sh).
host_os() {
  if [ -n "${ARTISAN_HOST_OS:-}" ]; then printf '%s\n' "$ARTISAN_HOST_OS"; return 0; fi
  case "$(uname -s)" in
    Darwin) echo macos ;;
    MINGW* | MSYS* | CYGWIN*) echo windows ;;
    *) echo linux ;;
  esac
}

# JOINED_JQ: jq definitions. joined($c) is the recorded checks command $c
# runs: the one it equals, or those it joins as "( a ) && ( b )" (what
# `checks.sh suite` and worker-suite.sh build); [] for any other command.
JOINED_JQ='
def split_joined($cs):
  . as $s
  | if $s == "" then []
    else first(($cs[] | "( " + . + " )") as $p
      | if $s == $p then [$p]
        elif ($s | startswith($p + " && ")) then
          ($s[(($p + " && ") | length):] | split_joined($cs)) as $rest
          | if $rest == null then empty else [$p] + $rest end
        else empty end) // null
    end;
def joined($c):
  (.checks // []) as $checks
  | [$checks[] | select(.command == $c)] as $exact
  | if $exact != [] then [$exact[0]]
    else ($c | split_joined([$checks[].command])) as $parts
      | if $parts == null then []
        else [$parts[] as $p | first($checks[] | select("( " + .command + " )" == $p))]
        end
    end;
'

# environment_of json command: {os, needs} for a recorded command here; a
# joined command needs every capability any check it joins needs.
environment_of() {
  printf '%s' "$1" | jq -c --arg c "$2" --arg os "$(host_os)" \
    "$JOINED_JQ"'{os: $os, needs: (reduce joined($c)[].needs[] as $n ([]; if any(.[]; . == $n) then . else . + [$n] end))}'
}

# ledger_key tree command environment: the entry's file name, without suffix.
ledger_key() { printf '%s\0%s\0%s' "$1" "$2" "$3" | git hash-object --stdin; }

# ledger_open: sets LEDGER_TREE and LEDGER_COMMIT when IN is a clean
# checkout of a committed tree, else LEDGER_WHY.
LEDGER_TREE= LEDGER_COMMIT= LEDGER_WHY= LEDGER_DIRTIED=
ledger_open() {
  if ! LEDGER_COMMIT=$(git -C "$IN" rev-parse --verify -q HEAD 2>/dev/null); then
    LEDGER_WHY="$IN is not a git checkout with a commit"
  elif [ -n "$(git -C "$IN" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
    LEDGER_WHY="uncommitted or untracked changes in $IN: a ledger entry comes only from a clean checkout of a committed tree"
  else
    LEDGER_TREE=$(git -C "$IN" rev-parse 'HEAD^{tree}')
    mkdir -p "$LEDGER" || die "could not make the ledger $LEDGER"
    LEDGER=$(cd "$LEDGER" && pwd)
    return 0
  fi
  LEDGER_COMMIT=
}

# ledger_write json command rc result seconds logfile [environment]: writes
# the entry and prints its path.
ledger_write() {
  local env="${7:-}" key="" hermetic=""
  [ -n "$env" ] || env=$(environment_of "$1" "$2")
  # a joined command is non-hermetic when any check it joins is; a command
  # that is neither a recorded check nor a join of them can't be vouched for
  hermetic=$(printf '%s' "$1" | jq -r --arg c "$2" "$JOINED_JQ"'joined($c) | length > 0 and all(.[]; .hermetic != false)')
  key=$(ledger_key "$LEDGER_TREE" "$2" "$env")
  cp "$6" "$LEDGER/$key.log"
  jq -n --arg tree "$LEDGER_TREE" --arg commit "$LEDGER_COMMIT" --arg c "$2" --argjson env "$env" \
    --argjson hermetic "$hermetic" --argjson rc "$3" --arg r "$4" --argjson sec "$5" \
    --arg log "$LEDGER/$key.log" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{tree: $tree, commit: $commit, command: $c, environment: $env, hermetic: $hermetic,
      passed: ($rc == 0), exit_code: $rc, result: $r, seconds: $sec, log: $log, written_at: $at}' \
    >"$LEDGER/$key.json.tmp.$$"
  mv "$LEDGER/$key.json.tmp.$$" "$LEDGER/$key.json"
  printf '%s\n' "$LEDGER/$key.json"
}

cmd_ledger() {
  [ -n "$TREE" ] && [ -n "$COMMAND" ] && [ -n "$LEDGER" ] || usage
  local json="" env="" f=""
  json=$(recorded_json)
  env=$(environment_of "$json" "$COMMAND")
  { for f in "$LEDGER"/*.json; do [ -f "$f" ] && cat "$f"; done; } |
    jq -cs --arg t "$TREE" --arg c "$COMMAND" --argjson env "$env" \
      '[.[] | select(.tree == $t and .command == $c
        and (.hermetic or (.environment.os == $env.os and .environment.needs == $env.needs)))]'
}

cmd_record() {
  [ -n "$COMMIT" ] && [ -n "$COMMAND" ] && [ -n "$LOGFILE" ] || usage
  case "$EXIT_CODE$SECONDS_TOOK" in *[!0-9]*) usage ;; esac
  [ -n "$EXIT_CODE" ] || usage
  if [ -z "$LEDGER" ]; then
    jq -nc '{ledger: null, ledger_why: "no ledger: ARTISAN_RUN_DIR is not set and no --ledger was given"}'
    return 0
  fi
  local json="" env="" os=null last=""
  LEDGER_COMMIT=$(git -C "$IN" rev-parse --verify -q "$COMMIT^{commit}") || die "no commit $COMMIT in $IN"
  LEDGER_TREE=$(git -C "$IN" rev-parse "$COMMIT^{tree}")
  mkdir -p "$LEDGER" || die "could not make the ledger $LEDGER"
  LEDGER=$(cd "$LEDGER" && pwd)
  json=$(recorded_json)
  # shellcheck source=lib/remote-suite-lib.sh
  . "$SCRIPT_DIR/lib/remote-suite-lib.sh"
  if [ -z "$HOST" ] || suite_host_is_local "$HOST"; then os=$(jq -nc --arg o "$(host_os)" '$o'); fi
  env=$(environment_of "$json" "$COMMAND" | jq -c --argjson os "$os" --arg h "$HOST" '.os = $os | .host = (if $h == "" then null else $h end)')
  last=$(awk 'NF { l = $0 } END { print l }' "$LOGFILE" | cut -c1-200)
  jq -nc --arg e "$(ledger_write "$json" "$COMMAND" "$EXIT_CODE" "$last" "$SECONDS_TOOK" "$LOGFILE" "$env")" '{ledger: $e}'
}

cmd_run() {
  local json= recorded= logs= i=0 t0=0 took=0 rc= cmd= last= results='[]' out= suite= skipped='[]' ci='[]'
  json=$(recorded_json)
  recorded=$(printf '%s' "$json" | jq -r .recorded)
  local run=()
  if [ "$recorded" = true ]; then
    while IFS= read -r cmd; do run+=("$cmd"); done <<EOF
$(printf '%s' "$json" | jq -r '.checks[].command')
EOF
  else
    run=(${FOUND[@]+"${FOUND[@]}"})
  fi
  # Every check runs at this machine's suite priority (#248), read once,
  # before anything else asks the machine (a bad value is refused here).
  if [ -n "${run[*]+x}" ]; then priority_init || exit 1; fi
  if [ "$WORKER" = 1 ] && [ "$recorded" = true ]; then
    suite=${SUITE:-$(cmd_suite)}
  fi
  if [ "$WORKER$LEAVE_CI" != 00 ] && [ "$recorded" = true ]; then
    ci=$(ci_only_json "$json")
  fi
  if [ -n "$LEDGER" ] && [ "$recorded" = true ]; then ledger_open; fi
  if [ -n "$OUT" ]; then
    logs="${OUT%.json}.logs"
    mkdir -p "$(dirname "$OUT")" "$logs"
  fi
  local tmp=
  tmp=$(mktemp "${TMPDIR:-/tmp}/checks.XXXXXX")
  for cmd in ${run[@]+"${run[@]}"}; do
    # Before the suite match: a lone check is the suite command too, and the
    # reason it can't run here is what the reader needs.
    local where=""
    where=$(printf '%s' "$ci" | jq -r --arg c "$cmd" '.[] | select(.command == $c) | "needs: \(.needs | join(", ")); this machine lacks \(.missing | join(", "))"')
    if [ -n "$where" ]; then
      skipped=$(printf '%s' "$skipped" | jq -c --arg c "$cmd" --arg w "$where" '. + ["\($c): runs on CI on the branch (\($w))"]')
      continue
    fi
    if [ -n "$suite" ] && [ "$cmd" = "$suite" ]; then
      skipped=$(printf '%s' "$skipped" | jq -c --arg c "$cmd" '. + [$c + ": not run here (it is the run'"'"'s suite command: the merge gate runs it, and a worker runs it through worker-suite.sh)"]')
      continue
    fi
    i=$((i + 1))
    rc=0
    t0=$SECONDS
    (cd "$IN" && priority_run sh -c "$cmd") >"$tmp" 2>&1 </dev/null || rc=$?
    took=$((SECONDS - t0))
    last=$(awk 'NF { l = $0 } END { print l }' "$tmp" | cut -c1-200)
    local log=
    if [ -n "$logs" ]; then cp "$tmp" "$logs/$i.log"; log="$logs/$i.log"; fi
    local entry="" entry_why=""
    if [ -n "$LEDGER_TREE" ] && [ -n "$(git -C "$IN" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
      LEDGER_TREE=
      LEDGER_DIRTIED="this check changed the checkout, so neither it nor a check after it is ledgered"
      entry_why=$LEDGER_DIRTIED
    elif [ -n "$LEDGER_TREE" ]; then
      entry=$(ledger_write "$json" "$cmd" "$rc" "$last" "$took" "$tmp")
    elif [ -n "$LEDGER_DIRTIED" ]; then
      entry_why="an earlier check changed the checkout"
    fi
    results=$(printf '%s' "$results" | jq -c --arg c "$cmd" --argjson rc "$rc" --arg r "$last" --arg log "$log" --argjson sec "$took" --arg entry "$entry" --arg why "$entry_why" \
      '. + [{command: $c, passed: ($rc == 0), exit_code: $rc, result: $r, seconds: $sec} + (if $log != "" then {log: $log} else {} end)
            + (if $entry != "" then {ledger: $entry} else {} end)
            + (if $why != "" then {ledger_why: $why} else {} end)]')
  done
  rm -f "$tmp"
  local ledger_info=null
  if [ -n "$LEDGER_COMMIT" ]; then
    ledger_info=$(jq -nc --arg d "$LEDGER" --arg t "$(git -C "$IN" rev-parse "$LEDGER_COMMIT^{tree}")" --arg c "$LEDGER_COMMIT" '{dir: $d, tree: $t, commit: $c}')
  elif [ -n "$LEDGER_WHY" ]; then
    ledger_info=$(jq -nc --arg d "$LEDGER" --arg w "$LEDGER_WHY" '{dir: $d, written: false, why: $w}')
  fi
  out=$(jq -n --argjson ledger "$ledger_info" --argjson j "$json" --argjson res "$results" --argjson skipped "$skipped" --argjson ci "$ci" --args '
    $ARGS.positional as $found
    | if $j.recorded then
        {recorded: true, file: $j.file, results: $res,
         not_run: ($skipped + [$found[] | select(. as $f | [$j.checks[].command] | index($f) | not)])}
        + (if $ci == [] then {} else {ci_only: [$ci[].command]} end)
        + (if $ledger == null then {} else {ledger: $ledger} end)
      else
        {recorded: false, file: $j.file, reason: $j.reason,
         fallback: ("no recorded checks (\($j.reason)): found "
                    + (if ($found | length) == 0 then "nothing" else ($found | map("`" + . + "`") | join(", ")) end)),
         results: $res}
      end' ${FOUND[@]+"${FOUND[@]}"})
  if [ -n "$OUT" ]; then
    printf '%s\n' "$out" >"$OUT.tmp.$$" && mv "$OUT.tmp.$$" "$OUT"
  fi
  printf '%s\n' "$out"
  [ "$i" -gt 0 ] || [ "$skipped" != '[]' ] || exit 16
  [ "$(printf '%s' "$results" | jq 'all(.passed)')" = true ] || exit 7
}

[ $# -ge 1 ] || usage
cmd=$1
shift
parse "$@"
case "$cmd" in
  json) recorded_json ;;
  list) commands_or_16 "$(recorded_json)" ;;
  suite) cmd_suite ;;
  unwaived) recorded_json | jq -r '.unwaived[]' ;;
  unrecorded-jobs) cmd_unrecorded_jobs ;;
  run) cmd_run ;;
  ci-only) cmd_ci_only ;;
  ledger) cmd_ledger ;;
  record) cmd_record ;;
  *) usage ;;
esac
