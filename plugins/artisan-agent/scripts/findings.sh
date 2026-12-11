#!/usr/bin/env bash
# Findings shared between workers: what to relay, record and file.
# Field meanings: ${CLAUDE_PLUGIN_ROOT}/references/state-file.md
# The flow: ${CLAUDE_PLUGIN_ROOT}/references/findings.md
#
# Usage:
#   findings.sh pending <run-dir>
#       one JSON line per (finding, ticket it names in "blocks") not yet handled:
#       {from, seq, target, action, title, name?, message?}. The action:
#         relay    the target's worker is in flight: send `message` to `name`
#                  with SendMessage, then run `mark`
#         comment  the target has not started (queued) or is with the Artisan
#                  (blocked): it reads the finding on its ticket
#         triage   the target has finished (returned, merged, closed) or is not
#                  in the run: `mark` files a needs-triage ticket
#       A finding whose "blocks" is empty, missing or null concerns no ticket:
#       it is listed once with target "" and action triage (#467). A "blocks"
#       that is not a list is skipped, as is an open-decision question line
#       (kind "question"), which questions.sh has already filed.
#   findings.sh mark <run-dir> <from> <seq> <target> <relay|comment|triage>
#       does the tracker half and records it, once: a comment on both tickets
#       (relay, comment) or a needs-triage ticket plus a comment on the finding's
#       ticket (triage); then `.relays` and a `finding` event in the state file.
#       A finding whose <from> is not a ticket number (orchestrator-w1) gets
#       no comment on its source (#592). Marking again changes nothing.
#       A triage finding with the same cause as one this run already filed
#       (its "same_as" names that ticket, or both give the same "script" and
#       "error") files nothing: it comments on that ticket as another
#       occurrence, and its relay records the ticket in "same_as" (#615).
#   findings.sh known <run-dir>
#       one JSON line per ticket this run filed for triage, in filing order:
#       {issue (its number), url, title, from, script?, error?}. A finding added
#       to an earlier ticket as another occurrence is not listed again. The
#       worker brief lists these so a worker can name one in "same_as" (#738).
#   findings.sh table <run-dir> [--wave N]
#       a markdown table of the findings and questions logged in wave N (the
#       wave digest) or in the whole run (the end gate packet), in the order
#       logged: who found it, finding or question, its title and what became
#       of it (relayed, commented, filed for triage, filed as a question
#       ticket, or not handled yet). One line saying so when there are none (#603).
#   findings.sh add [--source S] <run-dir> <from> <title> <why> [target...]
#       a late fact read from a worker's result notes: appends it to the
#       ticket's findings file (source "result-notes", or S; once per title;
#       "spot-check" is verify.sh judge's, and is filed as the verifier's) and
#       runs the sweep, so it is logged like any finding. Relay it with the rest.
#
# Exit status: 0 ok, 1 error, 2 usage, 3 the state lock is held by another live process.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
state_require_jq

[ $# -ge 2 ] || state_usage "$0"
cmd=$1
shift
SOURCE=result-notes
if [ "$cmd" = add ] && [ "$1" = --source ]; then
  [ $# -ge 3 ] || state_usage "$0"
  SOURCE=$2
  shift 2
fi
RUN_DIR=$1
shift
state_require_run_dir "$RUN_DIR"
FILE=$(state_file "$RUN_DIR")

cmd_pending() {
  jq -c '
    . as $s
    | (.relays // []) as $done
    | .findings[]
    | select(.from != null)
    | select(.kind != "question")
    | select((.blocks | type) as $bt | $bt == "array" or $bt == "null")
    | . as $f
    | (if (($f.blocks // []) | length) == 0 then [""] else $f.blocks | map(tostring) end)[] as $t
    | select($t != $f.from)
    | select(any($done[]; .from == $f.from and .seq == $f.seq and .target == $t) | not)
    | (if $t == "" then "outside" else ($s.tickets[$t].status // "outside") end) as $st
    | (if $st == "in_flight" then "relay"
       elif ($st == "queued" or $st == "blocked") then "comment"
       else "triage" end) as $action
    | {from: $f.from, seq: $f.seq, target: $t, action: $action, title: ($f.title // $f.raw // "untitled")}
      + (if $action == "relay" then {
          name: ("worker-" + $t),
          message: ("FINDING from \($f.from | if test("^[0-9]+$") then "#" + . else . end): \($f.title // "untitled"). \($f.why // "") This concerns your ticket #\($t). Take it as a fact. If it means a design or interface change, stop and record the question; \(if ($f.from | test("^[0-9]+$")) then "do not reply or negotiate with the other worker" else "do not reply to the orchestrator" end).")
        } else {} end)' "$FILE"
}

cmd_mark() {
  [ $# -eq 4 ] || state_usage "$0"
  local from=$1 seq=$2 target=$3 action=$4 repo= title= why= body= issue= line= kv="" by= same= src=$1
  local -a fargs=()
  case "$action" in relay | comment | triage) ;; *) state_usage "$0" ;; esac
  line=$(cmd_pending | jq -c --arg f "$from" --argjson s "$seq" --arg t "$target" \
    'select(.from == $f and .seq == $s and .target == $t)' | head -1)
  [ -n "$line" ] || return 0   # unknown, or already marked
  repo=$(jq -r '.repo' "$FILE")
  title=$(jq -r --arg f "$from" --argjson s "$seq" '.findings[] | select(.from == $f and .seq == $s) | .title // "untitled"' "$FILE")
  why=$(jq -r --arg f "$from" --argjson s "$seq" '.findings[] | select(.from == $f and .seq == $s) | .why // ""' "$FILE")
  # Only a ticket source takes a comment or lends its board fields (#592),
  # and only a ticket source is named with a "#" (#735).
  ! state_is_uint "$from" || src="#$from"
  case "$action" in
    relay)
      ! state_is_uint "$from" || gh issue comment "$from" -R "$repo" --body "Finding from #$from: $title. $why Relayed to the worker on #$target." >/dev/null || state_die 1 "could not comment on #$from"
      gh issue comment "$target" -R "$repo" --body "Finding from $src: $title. $why Relayed to this ticket's worker." >/dev/null || state_die 1 "could not comment on #$target"
      ;;
    comment)
      ! state_is_uint "$from" || gh issue comment "$from" -R "$repo" --body "Finding from #$from: $title. $why Logged on #$target." >/dev/null || state_die 1 "could not comment on #$from"
      gh issue comment "$target" -R "$repo" --body "Finding from $src: $title. $why" >/dev/null || state_die 1 "could not comment on #$target"
      ;;
    triage)
      if state_is_uint "$from"; then by="the worker on #$from while building"; else by="$from"; fi
      same=$(cmd_same_cause "$from" "$seq")
      if [ -n "$same" ]; then
        # Same cause as a ticket this run already filed: another occurrence there (#615).
        gh issue comment "${same##*/}" -R "$repo" --body "Seen again by $(state_is_uint "$from" && echo "the worker on #")$from at $(date -u +%Y-%m-%dT%H:%M:%SZ): $title. $why" >/dev/null \
          || state_die 1 "could not comment on $same"
        ! state_is_uint "$from" || gh issue comment "$from" -R "$repo" --body "Finding from #$from: $title. $why It has the same cause as $same, filed earlier in this run; added there, nothing new filed." >/dev/null || state_die 1 "could not comment on #$from"
        issue=$same
      else
      if [ "$(jq -r --arg f "$from" --argjson s "$seq" '.findings[] | select(.from == $f and .seq == $s) | .source // ""' "$FILE")" = spot-check ]; then
        body="Found by the verifier of #$from. It blocks no ticket.

$why

Needs triage before it can join any run."
      elif [ -z "$target" ]; then
        body="Found by $by. It blocks no ticket, so it was not relayed.

$why

Needs triage before it can join any run."
      else
        body="Found by $by, and about #$target, which has already finished, so it was not relayed.

$why

Needs triage before it can join any run."
      fi
      # A worker may name the finding's own board fields ("fields" in its line).
      fargs=()
      while IFS= read -r kv; do
        [ -z "$kv" ] || fargs+=(--field "$kv")
      done < <(jq -r --arg f "$from" --argjson s "$seq" \
        '.findings[] | select(.from == $f and .seq == $s) | (.fields // {}) | objects | to_entries[] | select(.value | type == "string" and . != "") | "\(.key)=\(.value)"' "$FILE")
      ! state_is_uint "$from" || fargs+=(--from "$from")
      issue=$(ARTISAN_WRITER_PID="$(state_writer_pid)" "$SCRIPT_DIR/tracker.sh" new-issue --kind finding --run-dir "$RUN_DIR" \
        ${fargs[@]+"${fargs[@]}"} -- -R "$repo" --title "Finding from $src: $title" --body-file - <<<"$body" --label needs-triage) \
        || state_die 1 "could not file the finding for triage"
      ! state_is_uint "$from" || gh issue comment "$from" -R "$repo" --body "Finding from #$from: $title. $why $([ -z "$target" ] && echo "Blocks no ticket" || echo "About finished #$target"); filed for triage: $issue" >/dev/null || state_die 1 "could not comment on #$from"
      fi
      ;;
  esac
  state_with_lock "$RUN_DIR" state_apply "$RUN_DIR" "$STATE_JQ_DEFS"'
    .relays = ((.relays // []) + [{from: $from, seq: $seq, target: $t, action: $action, issue: $issue, at: $now}
      + (if $same == "" then {} else {same_as: $same} end)])
    | event({event: "finding", from: $from, seq: $seq, target: $t, action: $action}; $now)' \
    --arg from "$from" --argjson seq "$seq" --arg t "$target" --arg action "$action" \
    --arg issue "$issue" --arg same "$same" --argjson now "$(state_now)"
}

# The ticket this run already filed for triage for a finding with the same
# cause as <from> <seq>, or nothing (#615). Same cause: the finding's
# "same_as" names that ticket (its number or URL), or both findings give the
# same "script" and the same "error" (whitespace aside).
cmd_same_cause() {
  jq -r --arg f "$1" --argjson s "$2" '
    def norm: if type == "string" then gsub("\\s+"; " ") | gsub("^ | $"; "") else "" end;
    def trim: gsub("^\\s+|\\s+$"; "");
    def num: tostring | trim | sub("^.*/"; "") | ltrimstr("#");
    . as $st
    | (.findings[] | select(.from == $f and .seq == $s)) as $new
    | [ (.relays // [])[]
        | select(.action == "triage" and (.issue // "") != "" and (.same_as // "") == "")
        | select(.from != $f or .seq != $s)
        | . as $r
        | ($st.findings[] | select(.from == $r.from and .seq == $r.seq)) as $old
        | select(
            (($new.same_as // "") | tostring | trim) as $sa
            | ($sa != "" and (if ($sa | contains("/")) then ($sa | sub("#.*$"; "")) == $r.issue else ($sa | num) == ($r.issue | num) end))
              or (($new.script | norm) != "" and ($new.error | norm) != ""
                  and ($new.script | norm) == ($old.script | norm)
                  and ($new.error | norm) == ($old.error | norm)))
        | $r.issue ]
    | first // empty' "$FILE"
}

cmd_known() {
  jq -c '
    . as $st
    | (.relays // [])[]
    | select(.action == "triage" and (.issue // "") != "" and (.same_as // "") == "")
    | . as $r
    | ($st.findings[] | select(.from == $r.from and .seq == $r.seq)) as $f
    | {issue: ($r.issue | tostring | sub("^.*/"; "")), url: $r.issue, title: ($f.title // "untitled"), from: $r.from}
      + (if ($f.script // "") != "" then {script: $f.script} else {} end)
      + (if ($f.error // "") != "" then {error: $f.error} else {} end)' "$FILE"
}

cmd_table() {
  local wave="" scope="this run"
  if [ $# -gt 0 ]; then
    [ $# -eq 2 ] && [ "$1" = --wave ] && state_is_uint "$2" || state_usage "$0"
    wave=$2 scope="wave $2"
  fi
  jq -r --arg w "$wave" --arg scope "$scope" '
    def num: tostring | sub("^.*/"; "") | ltrimstr("#") | "#" + .;
    def cell: tostring | gsub("\\|"; "/") | gsub("\n"; " ");
    . as $st
    | [.findings[]? | select(.from != null) | select($w == "" or ((.wave // "") | tostring) == $w)] as $fs
    | if ($fs | length) == 0 then "No findings or questions were logged in \($scope)."
      else
        "| From | Kind | Title | What became of it |",
        "|---|---|---|---|",
        ($fs[] | . as $f
          | [($st.relays // [])[] | select(.from == $f.from and .seq == $f.seq)] as $rs
          | (if $f.kind == "question" then "filed as \($f.ticket | num) for the Decision chat"
             elif ($rs | length) == 0 then "not handled yet"
             else [$rs[] | if .action == "relay" then "relayed to the worker on #\(.target)"
                    elif .action == "comment" then "commented on #\(.target)"
                    elif (.same_as // "") != "" then "added to \(.same_as | num), filed earlier"
                    else "filed for triage as \(.issue | num)" end] | unique | join("; ") end) as $fate
          | "| \($f.from | tostring | if test("^[0-9]+$") then "#" + . else . end) | \(if $f.kind == "question" then "question" else "finding" end) | \(($f.title // $f.raw // "untitled") | cell) | \($fate | cell) |")
      end' "$FILE"
}

cmd_add() {
  [ $# -ge 3 ] || state_usage "$0"
  local from=$1 title=$2 why=$3 f=
  shift 3
  printf '%s' "$from" | grep -Eq '^[A-Za-z0-9_-]+$' || state_die 2 "bad ticket id: $from"
  f=$RUN_DIR/results/findings/$from.jsonl
  mkdir -p "$RUN_DIR/results/findings"
  if [ ! -f "$f" ] || [ -z "$(jq -c --arg t "$title" 'select(.source? == $s and .title? == $t)' --arg s "$SOURCE" "$f" 2>/dev/null)" ]; then
    # A worker's file may end without a newline; start on a fresh line.
    [ ! -s "$f" ] || [ -z "$(tail -c1 "$f")" ] || printf '\n' >>"$f"
    jq -cn --arg title "$title" --arg why "$why" --arg source "$SOURCE" --args \
      '{title: $title, why: $why, blocks: $ARGS.positional, source: $source}' "$@" >>"$f"
  fi
  "$SCRIPT_DIR/sweep.sh" "$RUN_DIR" --no-guard
}

case "$cmd" in
  pending) cmd_pending ;;
  known) cmd_known ;;
  table) cmd_table "$@" ;;
  mark) cmd_mark "$@" ;;
  add) cmd_add "$@" ;;
  *) state_usage "$0" ;;
esac
