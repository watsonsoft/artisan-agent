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
#   checks.sh unrunnable [--file F | --dir D] [--json]
#       the checks nothing can run (#576): each recorded check needing a
#       capability this machine lacks, on a project (D's config) with no
#       gate workflow, so no CI run covers it either. One line per check
#       with the fixes; --json: [{command, needs, missing, fixes}]. Prints
#       nothing ([]) when there is none. Exit 0.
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
#   checks.sh in-suite [--file F | --dir D] --suite CMD
#       the recorded checks the run's suite command CMD takes, one per line:
#       all of them when CMD is what `suite` prints (#884), else the one equal
#       to CMD (none when no check is). run --worker leaves these out, and so
#       do verify.sh and verifier-deadline.sh.
#   checks.sh runnable [--file F | --dir D] --command C [--capabilities JSON]
#       what of the suite command C a machine can run (#575): {command,
#       left_out: [{command, needs, missing}]}. A recorded check, or a join of
#       them as `suite` prints, loses those needing a capability the machine
#       lacks (command is "" when none is left); any other command comes back
#       as it is. JSON is the machine's capabilities (default: this one's).
#       The local merge gate and worker-suite.sh run what it gives. Exit 0.
#   checks.sh ci-only [--file F | --dir D]
#       one line per recorded check this machine leaves to CI (#194, #542):
#       one that needs a capability this machine lacks (merge-gate.sh show's
#       capabilities; no machine has ci), whatever its merge gate mode.
#       Prints nothing when there is none or with none recorded. Exit 0.
#   checks.sh run   [--file F | --dir D] [--in DIR] [--out FILE] [--ledger L] [--reuse] [--worker [--suite CMD] | --leave-ci] [-- FOUND...]
#       runs every recorded check (sh -c, in DIR), all of them, in order, and
#       prints the results as JSON (the evidence record's "checks"):
#         {recorded: true, file, results: [{command, passed, exit_code,
#          result, seconds (how long it ran, #347), log}], not_run: [each FOUND command, never run]}
#       With none recorded, runs the FOUND commands instead (what the caller
#       discovered) and says so:
#         {recorded: false, file, reason, fallback: "no recorded checks
#          (<reason>): found `a`, `b`", results: [...]}
#       --worker is for the implementing worker: a recorded check that is part
#       of the run's suite command is not run: it is in the worker's full suite
#       (worker-suite.sh, #406). Without --suite that is the command `checks.sh
#       suite` prints, which joins every recorded check (#873), so none runs.
#       With --suite CMD (the plan's suite_command) it is what in-suite prints
#       for CMD. Each one left out is listed in not_run,
#       "<command>: not run here (it is the run's suite command: the merge
#       gate runs it, and a worker runs it through worker-suite.sh)". A check ci-only lists is not
#       run either: it is listed in not_run, "<command>: runs on CI on the
#       branch (needs: <needs>; this machine lacks <missing>)", and in ci_only (present only when
#       there is one), for the worker's CI run on its branch (worker-ci.sh).
#       The merge gate never passes
#       --worker; the verifier passes it (with --suite) only on a machine whose
#       merge gate runs on CI (merge-gate.sh), otherwise it runs the suite
#       too.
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
#          exit_code, result, seconds, log, written_at, seq, writer}
#       (writer: the session that wrote it, "<ticket>.<attempt>" from its
#       ARTISAN_RESULT_FILE, or null; seq: one more than the highest seq in
#       L, so entries written in the same second still order, #747)
#       and a later run of the same key replaces it. Each result then names
#       its entry in "ledger", and the output adds ledger: {dir, tree,
#       commit}; from a dirty checkout no entry is written and ledger is
#       {dir, written: false, why}. A check that leaves the checkout changed
#       writes no entry, nor does any check after it: each such result says
#       why in ledger_why, as does a result whose entry can't be written (also
#       said on stderr; the run goes on). A FOUND command is never ledgered.
#       --reuse is the verifier's spot check (#547, ADR 0006). When the
#       ledger offers a green entry for DIR's tree for every recorded check this
#       call would run, it runs only one of them, picked at random
#       (ARTISAN_SPOT_SEED pins the pick), and takes the others' results
#       from their entries ("reused": true). The output adds spot_check:
#       {command, seed, agreed, passed, discarded (entries removed), writer}.
#       When the run fails where the entry passed, every entry that entry's
#       writer wrote is discarded (only that entry when it names no writer),
#       spot_check is also written at once to FILE's name with .spot-mismatch,
#       and every other check is run too. Without full cover, or from a
#       checkout that is not clean, or with a ledger that can't be read, every
#       check runs, as without --reuse.
#       Exit 0 every check passed, 7 a check failed, 16 nothing to run.
#   checks.sh ledger [--file F | --dir D] [--ledger L] --tree T --command C
#       the ledger entries offered for reuse here, as a JSON array, oldest
#       first (by seq, then written_at for entries without one): those for
#       tree T and command C, a hermetic one from any environment, a
#       non-hermetic one only from this one (OS plus C's recorded needs; the
#       host a suite ran on is not compared, and an entry from a host whose OS
#       isn't known is never offered). A command joining several checks, as
#       `checks.sh suite` does, is non-hermetic when any check it joins is,
#       and needs what any of them needs. A command that is neither a
#       recorded check nor such a join is non-hermetic.
#       No ledger, or nothing in it: []. An entry that can't be read, or isn't
#       one JSON object, is named on stderr and left out. Exit 0, 1 when the
#       ledger folder can't be read, 2 without T, C or L.
#   checks.sh record [--dir D] [--ledger L] --commit S --command C --exit-code N --log F [--host H] [--seconds N]
#       writes the ledger entry for C run on S in a fresh clone of it (the
#       worker's full suite, worker-suite.sh), so the suite's result is in the
#       ledger too and its environment names the host it ran on ({os, needs,
#       host}; os null unless H is this machine). Prints {ledger: <entry>}, or
#       {ledger: null, ledger_why} with no ledger. Exit 0, 1 unknown S or an
#       entry that can't be written (said on stderr), 2 usage.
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
. "$SCRIPT_DIR/lib/clock-lib.sh"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'checks.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

top() { git rev-parse --show-toplevel 2>/dev/null || pwd; }

FILE= IN= OUT= WORKER=0 LEAVE_CI=0 SUITE= LEDGER=${ARTISAN_RUN_DIR:+$ARTISAN_RUN_DIR/ledger} TREE= WORKFLOW= DIR= COMMAND= CAPS= COMMIT= EXIT_CODE= LOGFILE= HOST= SECONDS_TOOK=0 REUSE=0 JSON=0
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
      --reuse) REUSE=1; shift ;;
      --json) JSON=1; shift ;;
      --leave-ci) LEAVE_CI=1; shift ;;
      --workflow) [ $# -ge 2 ] || usage; WORKFLOW=$2; shift 2 ;;
      --suite) [ $# -ge 2 ] || usage; SUITE=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] || usage; LEDGER=$2; shift 2 ;;
      --tree) [ $# -ge 2 ] || usage; TREE=$2; shift 2 ;;
      --command) [ $# -ge 2 ] || usage; COMMAND=$2; shift 2 ;;
      --commit) [ $# -ge 2 ] || usage; COMMIT=$2; shift 2 ;;
      --capabilities) [ $# -ge 2 ] || usage; CAPS=$2; shift 2 ;;
      --exit-code) [ $# -ge 2 ] || usage; EXIT_CODE=$2; shift 2 ;;
      --log) [ $# -ge 2 ] || usage; LOGFILE=$2; shift 2 ;;
      --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
      --seconds) [ $# -ge 2 ] || usage; SECONDS_TOOK=$2; shift 2 ;;
      --) shift; FOUND=("$@"); break ;;
      *) usage ;;
    esac
  done
  [ -z "$FILE" ] || [ -z "$dir" ] || usage
  [ -z "$SUITE" ] || [ "$WORKER" = 1 ] || [ "$cmd" = in-suite ] || usage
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
  printf '%s' "$json" | jq -r "$JOIN_JQ"'.checks | map(.command) | join_checks'
}

# suite_parts json command: as a JSON array, the recorded checks a run's suite
# command takes: all of them when it is the one `suite` prints (#873, #884),
# else the check equal to it.
suite_parts() {
  printf '%s' "$1" | jq -c --arg s "$2" "$JOIN_JQ"'
    [(.checks // [])[].command] as $all
    | if $all != [] and $s == ([.checks[].command] | join_checks) then $all else [$all[] | select(. == $s)] end'
}

cmd_in_suite() {
  [ -n "$SUITE" ] || usage
  local json=""
  json=$(recorded_json)
  suite_parts "$json" "$SUITE" | jq -r '.[]'
}

# JOIN_JQ: jq definitions. One check runs as it is; several each run in a
# subshell, so a check's own ||, ; or & can't change what the && between them
# means.
JOIN_JQ='def join_checks: if length == 1 then .[0] else map("( " + . + " )") | join(" && ") end;'

# ci_only_json json: the recorded checks this machine leaves to CI, as
# [{command, needs, missing}]: those needing a capability it lacks.
ci_only_json() {
  local caps=""
  if [ "$(printf '%s' "$1" | jq -r '.recorded and any(.checks[]; .needs != [])')" != true ]; then echo '[]'; return 0; fi
  caps=$(machine_capabilities) || exit 1
  printf '%s' "$1" | jq -c --argjson caps "$caps" '
    [.checks[] | {command, needs, missing: (.needs - $caps)} | select(.missing != [])]'
}

cmd_unrunnable() {
  local json="" ci='[]' cfg='{}' found=""
  json=$(recorded_json)
  if [ -f "$DIR/.artisan-agent/config.yml" ]; then
    cfg=$("$SCRIPT_DIR/config.sh" show --file "$DIR/.artisan-agent/config.yml") || die "could not read $DIR/.artisan-agent/config.yml"
  fi
  if [ -z "$(jq -r '.ci_gate.workflow // ""' <<<"$cfg")" ]; then ci=$(ci_only_json "$json"); fi
  # An unproven check still runs and blocks (#550), so that fix drops the
  # needs: too. The OS is detected and ci is no machine's, so neither is declared.
  found=$(printf '%s' "$ci" | jq -c '
    def names: map("`" + . + "`") | join(", ");
    map(. + {fixes: (
      "record a gate workflow (`ci_gate.workflow` in `.artisan-agent/config.yml`) that runs the check" as $gate
      | "record the check as unproven with a waiver, dropping its `needs:` (it then runs on this machine and still blocks)" as $unproven
      | .missing as $m | ["macos", "linux", "windows"] as $os
      | if any($m[]; . == "ci") then "\($gate), or \($unproven). No machine can declare `ci`"
        elif ($m - $os) == $m then "\($gate), \($unproven), or declare \($m | names) on a machine that has it (`machine-setup.sh capabilities`) and run the pipeline there"
        else "\($gate), \($unproven), or run the pipeline on a machine that has \($m | names). The OS is detected, and `machine-setup.sh capabilities` declares the rest" end)})')
  if [ "$JSON" = 1 ]; then printf '%s\n' "$found"; return 0; fi
  printf '%s' "$found" | jq -r '.[] | "`\(.command)` (needs: \(.needs | join(", ")); this machine lacks \(.missing | join(", "))) and the project records no gate workflow, so every attempt of every ticket fails on it. Fixes: \(.fixes)."'
}

machine_capabilities() {
  local show=""
  show=$("$SCRIPT_DIR/merge-gate.sh" show) || die "could not tell this machine's capabilities (merge-gate.sh show)"
  printf '%s' "$show" | jq -c .capabilities
}

cmd_runnable() {
  [ -n "$COMMAND" ] || usage
  local json="" caps=$CAPS
  json=$(recorded_json)
  if [ -z "$caps" ]; then
    caps='[]'
    if [ "$(printf '%s' "$json" | jq -r '.recorded and any(.checks[]; .needs != [])')" = true ]; then
      caps=$(machine_capabilities) || exit 1
    fi
  fi
  printf '%s' "$json" | jq -c --arg c "$COMMAND" --argjson caps "$caps" "$JOINED_JQ$JOIN_JQ"'
    [joined($c)[] | . + {missing: (.needs - $caps)}] as $parts
    | [$parts[] | select(.missing != []) | {command, needs, missing}] as $left
    | {command: (if $left == [] then $c
                 else [$parts[] | select(.missing == []) | .command] | if . == [] then "" else join_checks end end),
       left_out: $left}'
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

# ledger_read: every entry in the ledger as a {file, entry} line. An entry that
# can't be read, or isn't one JSON object, is named on stderr and left out
# (#979). Nothing for no ledger; 1 when the folder can't be read.
ledger_read() {
  local near=$LEDGER
  while [ ! -e "$near" ]; do near=$(dirname "$near"); done
  # no ledger yet, unless a folder on the way to it can't be searched
  [ "$near" = "$LEDGER" ] || [ ! -x "$near" ] || return 0
  if ! { [ -d "$LEDGER" ] && [ -r "$LEDGER" ] && [ -x "$LEDGER" ]; }; then
    printf 'checks.sh: cannot read the ledger %s\n' "$LEDGER" >&2
    return 1
  fi
  local f="" line=""
  for f in "$LEDGER"/*.json; do
    [ -e "$f" ] || [ -L "$f" ] || continue # the glob matched nothing
    if line=$(jq -cs --arg f "$f" 'select(length == 1 and (.[0] | type) == "object") | {file: $f, entry: .[0]}' "$f" 2>/dev/null) \
      && [ -n "$line" ]; then
      printf '%s\n' "$line"
    else
      printf 'checks.sh: skipping the corrupt or unreadable ledger entry %s\n' "$f" >&2
    fi
  done
}

# next_seq: one more than the highest seq in the ledger (0 when none has one).
# written_at has whole seconds, so two entries for one check and tree can
# share it; seq puts the later one last (#747).
next_seq() {
  local entries=""
  entries=$(ledger_read) || return 1
  printf '%s' "$entries" | jq -s 'map(.entry.seq // 0) | max // 0 | . + 1'
}

# LEDGER_ORDER: how ledger entries sort, oldest first: by seq, so a writer's
# clock can't reorder them. An entry from an older ledger has no seq: it sorts
# before every entry that has one, and among its kind by written_at (#747).
LEDGER_ORDER='[(.seq // 0), .written_at]'

# ledger_write json command rc result seconds logfile [environment]: writes
# the entry and prints its path. 1 when it can't be written: each write is
# tested, since errexit doesn't reach inside the caller's $(...) (#974).
ledger_write() {
  local env="${7:-}" key="" hermetic=""
  [ -n "$env" ] || env=$(environment_of "$1" "$2")
  # a joined command is non-hermetic when any check it joins is; a command
  # that is neither a recorded check nor a join of them can't be vouched for
  hermetic=$(printf '%s' "$1" | jq -r --arg c "$2" "$JOINED_JQ"'joined($c) | length > 0 and all(.[]; .hermetic != false)')
  key=$(ledger_key "$LEDGER_TREE" "$2" "$env")
  cp "$6" "$LEDGER/$key.log" || return 1
  local writer="${ARTISAN_RESULT_FILE:-}" seq=""
  writer=${writer##*/}
  seq=$(next_seq) || return 1
  jq -n --argjson seq "$seq" --arg writer "${writer%.result.json}" --arg tree "$LEDGER_TREE" --arg commit "$LEDGER_COMMIT" --arg c "$2" --argjson env "$env" \
    --argjson hermetic "$hermetic" --argjson rc "$3" --arg r "$4" --argjson sec "$5" \
    --arg log "$LEDGER/$key.log" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{tree: $tree, commit: $commit, command: $c, environment: $env, hermetic: $hermetic,
      passed: ($rc == 0), exit_code: $rc, result: $r, seconds: $sec, log: $log, written_at: $at, seq: $seq,
      writer: (if $writer == "" then null else $writer end)}' \
    >"$LEDGER/$key.json.tmp.$$" || { rm -f "$LEDGER/$key.json.tmp.$$"; return 1; }
  mv "$LEDGER/$key.json.tmp.$$" "$LEDGER/$key.json" || return 1
  printf '%s\n' "$LEDGER/$key.json"
}

# offered json tree command: the ledger entries offered for reuse here, as
# [{file, entry}], oldest first.
offered() {
  local env="" entries=""
  env=$(environment_of "$1" "$3")
  entries=$(ledger_read) || return 1
  printf '%s' "$entries" | jq -cs --arg t "$2" --arg c "$3" --argjson env "$env" \
    '[.[] | select(.entry | .tree == $t and .command == $c
       and (.hermetic or (.environment.os == $env.os and .environment.needs == $env.needs)))]
     | sort_by(.entry | '"$LEDGER_ORDER"')'
}

cmd_ledger() {
  [ -n "$TREE" ] && [ -n "$COMMAND" ] && [ -n "$LEDGER" ] || usage
  local json=""
  json=$(recorded_json)
  offered "$json" "$TREE" "$COMMAND" | jq -c 'map(.entry)'
}

# discard writer file: removes every entry that writer wrote (only the entry
# in file when it names none), with its log; prints how many.
discard() {
  local f="" n=0
  for f in "$LEDGER"/*.json; do
    [ -f "$f" ] || continue
    if [ "$f" = "$2" ] || { [ -n "$1" ] && [ "$(jq -r '.writer // ""' "$f")" = "$1" ]; }; then
      rm -f "$f" "${f%.json}.log"
      n=$((n + 1))
    fi
  done
  printf '%s\n' "$n"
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
  local entry=""
  entry=$(ledger_write "$json" "$COMMAND" "$EXIT_CODE" "$last" "$SECONDS_TOOK" "$LOGFILE" "$env") \
    || die "could not write the ledger entry in $LEDGER"
  jq -nc --arg e "$entry" '{ledger: $e}'
}

cmd_run() {
  local json= recorded= logs= i=0 t0=0 took=0 rc= cmd= last= results='[]' out= skipped='[]' ci='[]'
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
  # The checks a worker leaves to the run's suite command: --suite's, or all of
  # them without it (the suite `suite` prints).
  local in_suite='[]'
  if [ "$WORKER" = 1 ] && [ "$recorded" = true ]; then
    if [ -n "$SUITE" ]; then
      in_suite=$(suite_parts "$json" "$SUITE")
    else
      in_suite=$(printf '%s' "$json" | jq -c '[.checks[].command]')
    fi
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
  local todo=()
  for cmd in ${run[@]+"${run[@]}"}; do
    # Before the suite match: a CI-only check is part of the suite too, and the
    # reason it can't run here is what the reader needs.
    local where=""
    where=$(printf '%s' "$ci" | jq -r --arg c "$cmd" '.[] | select(.command == $c) | "needs: \(.needs | join(", ")); this machine lacks \(.missing | join(", "))"')
    if [ -n "$where" ]; then
      skipped=$(printf '%s' "$skipped" | jq -c --arg c "$cmd" --arg w "$where" '. + ["\($c): runs on CI on the branch (\($w))"]')
      continue
    fi
    if [ "$in_suite" != '[]' ] && printf '%s' "$in_suite" | jq -e --arg c "$cmd" 'index($c) != null' >/dev/null; then
      skipped=$(printf '%s' "$skipped" | jq -c --arg c "$cmd" '. + [$c + ": not run here (it is the run'"'"'s suite command: the merge gate runs it, and a worker runs it through worker-suite.sh)"]')
      continue
    fi
    todo+=("$cmd")
  done
  # The spot check (--reuse): with an entry for every check, one is picked,
  # moved to the front and run; the others come from their entries.
  local entries=() seed="" pick=0 spot=null agreed=false found="" order=()
  if [ "$REUSE" = 1 ] && [ -n "$LEDGER_TREE" ] && [ -n "${todo[*]+x}" ]; then
    for cmd in "${todo[@]}"; do
      # a ledger that can't be read offers nothing: every check runs
      found=$(offered "$json" "$LEDGER_TREE" "$cmd" | jq -c 'last // empty | select(.entry.passed)') || break
      [ -n "$found" ] || break
      entries+=("$found")
    done
    if [ "${#entries[@]}" = "${#todo[@]}" ]; then
      seed=${ARTISAN_SPOT_SEED:-$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')}
      pick=$(python3 -I -c 'import random, sys; print(random.Random(sys.argv[1]).randrange(int(sys.argv[2])))' "$seed" "${#todo[@]}") \
        || die "could not pick the spot check"
      order=("${todo[@]}")
      cmd=${todo[0]}; todo[0]=${todo[$pick]}; todo[$pick]=$cmd
      found=${entries[0]}; entries[0]=${entries[$pick]}; entries[$pick]=$found
      spot=pending
    fi
  fi
  local n=0
  for cmd in ${todo[@]+"${todo[@]}"}; do
    n=$((n + 1))
    if [ "$agreed" = true ]; then
      results=$(printf '%s' "$results" | jq -c --argjson e "${entries[$((n - 1))]}" \
        '. + [$e.entry | {command, passed, exit_code, result, seconds, log} + {ledger: $e.file, reused: true}]')
      continue
    fi
    i=$((i + 1))
    rc=0
    t0=$(clock_now)
    (cd "$IN" && priority_run sh -c "$cmd") >"$tmp" 2>&1 </dev/null || rc=$?
    took=$(clock_since "$t0")
    last=$(awk 'NF { l = $0 } END { print l }' "$tmp" | cut -c1-200)
    local log=
    if [ -n "$logs" ]; then cp "$tmp" "$logs/$i.log"; log="$logs/$i.log"; fi
    local entry="" entry_why=""
    # Judged before the fresh entry is written: it may replace the old one.
    if [ "$spot" = pending ]; then
      local writer="" file="" gone=0
      found=${entries[0]}
      writer=$(printf '%s' "$found" | jq -r '.entry.writer // ""')
      file=$(printf '%s' "$found" | jq -r .file)
      if [ "$rc" = 0 ]; then agreed=true; else gone=$(discard "$writer" "$file"); fi
      spot=$(jq -nc --arg c "$cmd" --arg s "$seed" --argjson a "$agreed" --argjson rc "$rc" --argjson d "$gone" --arg w "$writer" \
        '{command: $c, seed: $s, agreed: $a, passed: ($rc == 0), discarded: $d,
          writer: (if $w == "" then null else $w end)}')
      # A mismatch is also kept beside --out at once: a later run overwrites
      # the results, and a session stopped mid-rerun never writes them.
      if [ "$agreed" = false ] && [ -n "$OUT" ]; then printf '%s\n' "$spot" >"${OUT%.json}.spot-mismatch"; fi
    fi
    if [ -n "$LEDGER_TREE" ] && [ -n "$(git -C "$IN" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
      LEDGER_TREE=
      LEDGER_DIRTIED="this check changed the checkout, so neither it nor a check after it is ledgered"
      entry_why=$LEDGER_DIRTIED
    elif [ -n "$LEDGER_TREE" ]; then
      # the check's verdict stands without its entry, so the run carries on
      if ! entry=$(ledger_write "$json" "$cmd" "$rc" "$last" "$took" "$tmp"); then
        entry="" entry_why="could not write the ledger entry in $LEDGER"
        printf 'checks.sh: %s for %s\n' "$entry_why" "$cmd" >&2
      fi
    elif [ -n "$LEDGER_DIRTIED" ]; then
      entry_why="an earlier check changed the checkout"
    fi
    results=$(printf '%s' "$results" | jq -c --arg c "$cmd" --argjson rc "$rc" --arg r "$last" --arg log "$log" --argjson sec "$took" --arg entry "$entry" --arg why "$entry_why" \
      '. + [{command: $c, passed: ($rc == 0), exit_code: $rc, result: $r, seconds: $sec} + (if $log != "" then {log: $log} else {} end)
            + (if $entry != "" then {ledger: $entry} else {} end)
            + (if $why != "" then {ledger_why: $why} else {} end)]')
  done
  rm -f "$tmp"
  # Results are listed in the recorded order, whichever was spot-checked.
  if [ "$spot" != null ]; then
    results=$(printf '%s' "$results" | jq -c '. as $r | [$ARGS.positional[] as $c | $r[] | select(.command == $c)]' --args "${order[@]}")
  fi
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
  [ "$spot" = null ] || out=$(printf '%s' "$out" | jq --argjson s "$spot" '. + {spot_check: $s}')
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
  unrunnable) cmd_unrunnable ;;
  unrecorded-jobs) cmd_unrecorded_jobs ;;
  run) cmd_run ;;
  in-suite) cmd_in_suite ;;
  ci-only) cmd_ci_only ;;
  runnable) cmd_runnable ;;
  ledger) cmd_ledger ;;
  record) cmd_record ;;
  *) usage ;;
esac
