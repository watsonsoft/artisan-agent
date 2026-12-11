#!/usr/bin/env bash
# Two chats through the tracker: what the Run chat and the Decision chat
# do for each other, and only through issues. The rules and the ownership
# table: ${CLAUDE_PLUGIN_ROOT}/references/two-chats.md.
#
# Usage (repo: --repo OWNER/NAME, else $ARTISAN_REPO, else `gh repo view`):
#   chats.sh send --repo R <issue>...
#       Decision chat: "send #N and #M to engineering". Creates a `plan` issue
#       with those tickets as sub-issues, for the Run chat's plan
#       step. Refuses (6) a ticket that is `in-run`, closed or missing; reuses
#       the open plan issue with the same title. Prints the plan's number.
#   chats.sh guard --repo R <issue>
#       Decision chat, before it triages, edits or relabels a ticket: exit 0 if
#       the ticket is free to touch, 6 (and a line naming the run) if it is
#       `in-run`.
#   chats.sh label-run --repo R <run-dir>
#       Run chat, once a run starts: every ticket in scope gets the
#       `in-run` label and one comment naming the run id (once). Exit 1 if any
#       ticket could not be marked.
#   chats.sh approve-envelope --repo R <plan-issue>
#       Run chat: records on the plan issue that the Artisan approved
#       the run envelope before the plan was queued (so a queued plan skips
#       the approval when its turn comes).
#   chats.sh gates --repo R [--role ROLE]
#       the open `review-gate` issues, read from the tracker, batched by job
#       and role, as a Markdown table. Works across both chats and every run.
#       --role keeps one role's gates (a pair splitting the roles by convention).
#   chats.sh sweep --repo R [--chat run|decision] [--role ROLE] [--idle]
#                  [--no-fetch] [--project DIR]
#       The cheap check each chat makes on the wakes that already happen
#       (never a recurring wake-up): gates (above), gates closed by hand, guardrail changes,
#       a new plugin version, board adds that failed (tracker.sh board-retry,
#       #146), and (Run chat) the plan to start now
#       when the run lock is free. Prints Markdown, then `ACTION <verb> ...`
#       lines for the chat to act on, then `notify: <text>` when --idle (the
#       terminal is idle) and a gate, plan or triage item is waiting that no
#       earlier sweep notified. A run decision waiting for the Artisan (budget,
#       usage reserve, gate, an orchestrator that exited without finishing its
#       wave) gets its own `notify:` line at once, idle or not, naming the run,
#       the decision and the answer it needs, and only on the first sweep that
#       sees it (#171, #701). A chat sends each `notify:` line as a push
#       notification.
#   chats.sh due [--chat C] [--project DIR]
#       exit 0 if the chat's last sweep was at least sweep_minutes ago (or
#       never), else 1.
#
# The sweep's own memory (last sweep, versions seen, what it announced) is the
# chat's own: .artisan-agent/runs/.chat/<chat>.json (git-ignored). Nothing
# else passes between the chats. --chat is run (the default) or decision; the
# names from before the rename, engineering and product, still work, and a
# record kept under one of them moves to the new name on the next sweep.
#
# Exit status: 0 ok, 1 error, 2 usage, 6 refused.
# Portable to bash 3.2 (macOS) and Linux. Needs jq, python3 and gh.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=lib/state-lib.sh
. "$SCRIPT_DIR/lib/state-lib.sh"
# shellcheck source=lib/gate-lib.sh
. "$SCRIPT_DIR/lib/gate-lib.sh"
state_require_jq

usage() { state_usage "$0"; }
die() { state_die 1 "chats.sh: $*"; }

REPO=${ARTISAN_REPO:-}
CHAT=run
IDLE=0
ROLE=
FETCH=1
PROJECT=.
ARGS=()
parse() {
  ARGS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) [ $# -ge 2 ] || usage; REPO=$2; shift 2 ;;
      --chat) [ $# -ge 2 ] || usage; CHAT=$2; shift 2 ;;
      --project) [ $# -ge 2 ] || usage; PROJECT=$2; shift 2 ;;
      --role) [ $# -ge 2 ] || usage; ROLE=$2; shift 2 ;;
      --idle) IDLE=1; shift ;;
      --no-fetch) FETCH=0; shift ;;
      --*) usage ;;
      *) ARGS+=("$1"); shift ;;
    esac
  done
  # The names from before the rename (#235) still work: product is the
  # Decision chat, engineering the Run chat.
  case "$CHAT" in
    decision|product) CHAT=decision ;;
    run|engineering) CHAT=run ;;
    *) usage ;;
  esac
}

# The chat's name in a message: Decision chat or Run chat.
chat_name() { case "$CHAT" in decision) echo "Decision chat" ;; *) echo "Run chat" ;; esac; }

need_repo() {
  [ -n "$REPO" ] || REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null) \
    || die "no repository: pass --repo OWNER/NAME"
}

# The repo's main checkout, where .artisan-agent/ lives.
main_checkout() {
  local common=
  common=$(git -C "$PROJECT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || die "not inside a git repository: $PROJECT"
  dirname "$common"
}

RUN_MARK='artisan-agent:run '
ENVELOPE_MARK='artisan-agent:envelope-approved'

issue_json() { # n: number,title,state,labels,body,comments
  gh issue view "$1" -R "$REPO" --json number,title,state,labels,body,comments 2>/dev/null
}

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# The run id an in-run ticket's comment names, or empty.
run_id_of() { # issue-json
  jq -r --arg m "$RUN_MARK" '[(.comments // [])[] | .body // "" | capture("<!-- " + $m + "(?<id>[^ ]+) -->")? | .id] | last // ""' <<<"$1"
}

is_in_run() { jq -e 'any((.labels // [])[]; .name == "in-run")' <<<"$1" >/dev/null; }

# ------------------------------------------------------------------- guard

cmd_guard() {
  [ ${#ARGS[@]} -eq 1 ] || usage
  need_repo
  local n=${ARGS[0]#\#} j= run=
  j=$(issue_json "$n") || die "could not read #$n"
  if is_in_run "$j"; then
    run=$(run_id_of "$j")
    echo "#$n is in run ${run:-(unknown)}: the Decision chat doesn't triage, edit or relabel it. Comment on it, or file a new ticket."
    exit 6
  fi
  exit 0
}

# -------------------------------------------------------------------- send

# link_sub plan child-id: make the child a sub-issue of the plan. A failed link
# never fails the send: the plan issue exists, the sweep finds it by its label,
# and the link is only for navigation (the sweep retries it: link_missing_subs).
link_sub() {
  gh api --method POST "repos/$REPO/issues/$1/sub_issues" -F "sub_issue_id=$2" >/dev/null 2>&1
}

# link_missing_subs plan body subs-json: a plan sent from the Decision chat whose
# body lists tickets that are not its sub-issues gets them linked now; a link
# that fails again stays quiet until the next sweep.
link_missing_subs() {
  local plan="$1" body="$2" subs="$3" t= id=
  case "$body" in *"artisan-agent:sent-from-product"*) ;; *) return 0 ;; esac
  for t in $(printf '%s\n' "$body" | sed -n 's/^- \[ \] #\([0-9][0-9]*\) .*/\1/p'); do
    jq -e --argjson t "$t" 'index($t)' <<<"$subs" >/dev/null && continue
    id=$(gh api "repos/$REPO/issues/$t" 2>/dev/null | jq -er .id 2>/dev/null) || continue
    link_sub "$plan" "$id" || true
  done
}

cmd_send() {
  [ ${#ARGS[@]} -ge 1 ] || usage
  need_repo
  local n= j= state= title= list="" plan= url= num= pid= existing= t= id= out=
  local nums=()
  for n in "${ARGS[@]}"; do
    n=${n#\#}
    state_is_uint "$n" || usage
    j=$(issue_json "$n") || state_die 6 "chats.sh: #$n was not found on the tracker"
    is_in_run "$j" && state_die 6 "chats.sh: #$n is already in run $(run_id_of "$j"); it can't be sent again"
    state=$(lower "$(jq -r .state <<<"$j")")
    [ "$state" = open ] || state_die 6 "chats.sh: #$n is $state, not open"
    nums+=("$n")
    title=$(jq -r .title <<<"$j")
    list="$list- [ ] #$n $title
"
  done
  title="Plan: send $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') to engineering"
  existing=$(gh issue list -R "$REPO" --limit 10000 --state open --label plan --json number,title,labels \
    | jq -r --arg t "$title" '[.[] | select(.title == $t and any((.labels // [])[]; .name == "plan"))] | first | .number // empty')
  if [ -n "$existing" ]; then
    echo "$existing"
    return 0
  fi
  url=$("$SCRIPT_DIR/tracker.sh" new-issue --kind plan --from "${nums[0]}" --project "$PROJECT" -- -R "$REPO" --title "$title" --label plan --body-file - <<<"Sent from the Decision chat for the Run chat's plan step. It waits here until the Run chat plans it.

$list
<!-- artisan-agent:sent-from-product -->") || die "could not create the plan issue"
  plan=${url##*/}
  for t in "${nums[@]}"; do
    out=$(gh api "repos/$REPO/issues/$t") || die "could not read #$t"
    id=$(jq -er .id <<<"$out") || die "no id for #$t"
    link_sub "$plan" "$id" \
      || echo "chats.sh: #$t could not be made a sub-issue of #$plan (it may already have a parent); the plan's body lists it; the next sweep tries again" >&2
  done
  echo "$plan"
}

# --------------------------------------------------------------- label-run

cmd_label_run() {
  [ ${#ARGS[@]} -eq 1 ] || usage
  need_repo
  local run_dir=${ARGS[0]} file= run= t= j= bad=0
  file=$(state_file "$run_dir")
  state_valid_file "$file" || die "unreadable or wrong schema version: $file"
  run=$(jq -r .run_id "$file")
  for t in $(jq -r '.plan.scope[]' "$file"); do
    j=$(issue_json "$t") || { echo "chats.sh: could not read #$t" >&2; bad=1; continue; }
    is_in_run "$j" || gh issue edit "$t" -R "$REPO" --add-label in-run >/dev/null 2>&1 \
      || { echo "chats.sh: could not label #$t in-run" >&2; bad=1; continue; }
    if [ "$(run_id_of "$j")" != "$run" ]; then
      gh issue comment "$t" -R "$REPO" --body "In run \`$run\`. The Decision chat won't triage, edit or relabel this ticket while it is in the run.

<!-- ${RUN_MARK}$run -->" >/dev/null 2>&1 || { echo "chats.sh: could not comment on #$t" >&2; bad=1; }
    fi
  done
  [ "$bad" -eq 0 ] || exit 1
}

cmd_approve_envelope() {
  [ ${#ARGS[@]} -eq 1 ] || usage
  need_repo
  local n=${ARGS[0]#\#} j=
  j=$(issue_json "$n") || die "could not read #$n"
  if jq -e --arg m "$ENVELOPE_MARK" 'any((.comments // [])[]; (.body // "") | contains($m)) or ((.body // "") | contains($m))' <<<"$j" >/dev/null; then
    return 0
  fi
  gh issue comment "$n" -R "$REPO" --body "The Artisan approved this plan's run envelope (waves, models, estimates, budget) before it was queued; it starts without asking again.

<!-- $ENVELOPE_MARK -->" >/dev/null || die "could not comment on #$n"
}

# ------------------------------------------------------------------- gates

# One JSON line per open review-gate issue: number, kind, role, job, run, title.
gate_lines() {
  gh issue list -R "$REPO" --limit 10000 --state open --label review-gate --json number,title,body,labels \
    | jq -c --arg header "$(python3 -I "$SCRIPT_DIR/lib/packet.py" header)" '.[] | select(any((.labels // [])[]; .name == "review-gate"))
      | (.body // "" | split("\n")) as $l
      | ($l | index($header)) as $i
      | (if $i == null then [] else ($l[$i + 2] // "" | split("|")) end) as $row
      | ((.title | capture("^(?<k>[A-Za-z]+) gate")? | .k) // "Review") as $kind
      | {number, title,
         kind: $kind,
         role: (if ($row | length) > 2 then ($row[2] | gsub("^ +| +$"; "")) else "" end),
         run: ((.title | capture("\\(run (?<r>[^)]+)\\)")? | .r) // null)}
      | .role = (if .role == "" or .role == "-" then "unassigned" else .role end)
      | .job = (if (.kind | ascii_downcase) == "slice" then "13 Check a finished slice at a review gate" else "unassigned" end)
      | .what = (.title | sub("^[A-Za-z]+ gate: "; "") | sub(" \\(run [^)]+\\)$"; ""))' | jq -s --arg role "$ROLE" 'map(select($role == "" or (.role | ascii_downcase | contains($role | ascii_downcase)))) | sort_by(.number)'
}

render_gates() { # gate-lines-json
  local g=$1
  if [ "$(jq length <<<"$g")" -eq 0 ]; then
    echo "No review gate is open."
    return 0
  fi
  echo "| Role | Job | Gates | Waiting |"
  echo "|---|---|---|---|"
  jq -r 'group_by([.role, .job])[]
    | "| \(.[0].role) | \(.[0].job) | \(map("#\(.number) (\(.kind | ascii_downcase): \(.what)\(if .run then ", run " + .run else "" end))") | join("; ")) | \(length) |"' <<<"$g"
}

cmd_gates() {
  need_repo
  render_gates "$(gate_lines)"
}

# ------------------------------------------------------------- chat memory

chat_dir() { printf '%s/.artisan-agent/runs/.chat\n' "$(main_checkout)"; }
chat_file() { printf '%s/%s.json\n' "$(chat_dir)" "$CHAT"; }
# The record a chat kept under its name from before the rename (#235).
old_chat_file() {
  local old=engineering
  [ "$CHAT" = decision ] && old=product
  printf '%s/%s.json\n' "$(chat_dir)" "$old"
}
# A record from before the rename moves to the chat's new name, once.
adopt_old_record() {
  local f="" old=""
  f=$(chat_file)
  old=$(old_chat_file)
  [ ! -e "$f" ] && [ -s "$old" ] || return 0
  mv "$old" "$f"
}

mem_get() { # jq filter [args]
  local f=
  adopt_old_record
  f=$(chat_file)
  if [ -s "$f" ]; then jq -r "$@" "$f"; else echo ""; fi
}
mem_set() { # jq filter [args]: one-step rewrite
  local f= d=
  adopt_old_record
  f=$(chat_file)
  d=$(dirname "$f")
  mkdir -p "$d"
  [ -s "$f" ] || echo '{}' >"$f"
  jq "$@" "$f" >"$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}

sweep_minutes() {
  local v=
  v=$("$SCRIPT_DIR/config.sh" get sweep_minutes 2>/dev/null) || v=5
  state_is_uint "$v" || v=5
  echo "$v"
}

cmd_due() {
  local last= now= mins=
  last=$(mem_get '.last_sweep // ""')
  [ -n "$last" ] || exit 0
  now=$(state_now)
  mins=$(cd "$PROJECT" && sweep_minutes)
  [ $((now - last)) -ge $((mins * 60)) ] && exit 0
  exit 1
}

# --------------------------------------------------------------- the sweep

# The highest plugin version installed beside the running one (the cache keeps
# one folder per version), else the running one.
plugin_versions() {
  local own= dir=
  own=$(jq -r '.version // "0"' "$PLUGIN_DIR/.claude-plugin/plugin.json" 2>/dev/null || echo 0)
  dir=${ARTISAN_PLUGIN_VERSIONS_DIR:-$(dirname "$PLUGIN_DIR")}
  python3 -I - "$own" "$dir" <<'PY'
import os, re, sys
own, d = sys.argv[1], sys.argv[2]
def key(v):
    return tuple(int(x) if x.isdigit() else 0 for x in re.split(r"[.+-]", v))
vs = [own]
try:
    vs += [n for n in os.listdir(d) if re.match(r"^\d+\.\d+", n)]
except OSError:
    pass
print(own, max(vs, key=key))
PY
}

sweep_gates() {
  local g= nums=
  g=$(gate_lines)
  echo "## Review gates"
  echo
  render_gates "$g"
  nums=$(jq -r 'map("#\(.number)") | join(" ")' <<<"$g")
  [ -z "$nums" ] || echo "ACTION gates $nums" >>"$ACTIONS"
  WAITING_KEYS="$WAITING_KEYS$(jq -r '.[] | "gate-\(.number)"' <<<"$g" | tr '\n' ' ')"
  [ "$(jq length <<<"$g")" -eq 0 ] || WAITING_TEXT="$WAITING_TEXT$(jq length <<<"$g") review gate(s) waiting; "
}

# Gates closed by hand. The Run chat's runs record the approval
# (gate.sh sync, which comments on the issue); both chats read the line from
# the tracker.
sweep_closed_gates() {
  local main= run_dir= closed= n= j= line= carried= seen= out=""
  main=$(main_checkout)
  if [ "$CHAT" = run ]; then
    for run_dir in "$main"/.artisan-agent/runs/*/; do
      [ -f "$run_dir/state.json" ] || continue
      jq -e '(.review_gates // []) | any(.status == "open" or .status == "deferred")' "$run_dir/state.json" >/dev/null 2>&1 || continue
      "$SCRIPT_DIR/gate.sh" sync "${run_dir%/}" >/dev/null 2>&1 || true
    done
  fi
  closed=$(gh issue list -R "$REPO" --limit 10000 --state closed --label review-gate --json number,labels \
    | jq -r '.[] | select(any((.labels // [])[]; .name == "review-gate")) | .number')
  for n in $closed; do
    seen=$(mem_get --arg n "$n" '(.closed_announced // []) | index($n | tonumber) // empty')
    [ -z "$seen" ] || continue
    j=$(issue_json "$n") || continue
    line=$(jq -r --arg m "$GATE_CLOSED_MARK" '[(.comments // [])[] | .body // "" | select(contains($m))] | last // ""' <<<"$j" \
      | grep -v "^<!--" | sed '/^$/d' | head -n 1 || true)
    [ -n "$line" ] || continue
    out="$out$line
"
    mem_set --argjson n "$n" '.closed_announced = (((.closed_announced // []) + [$n]) | unique)'
  done
  if [ -n "$out" ]; then
    echo "## Gates closed on GitHub"
    echo
    printf '%s\n' "$out"
  fi
}

sweep_changes() {
  local src= old= new= k= out="" own= latest= have=
  src=$("$SCRIPT_DIR/guardrails.sh" sources $([ "$FETCH" = 1 ] || echo --no-fetch) 2>/dev/null \
        | jq -c '{team: (.team.commit // null), product: (.product.commit // null), individual: (.individual.commit // null)}') \
    || src='{"team":null,"product":null,"individual":null}'
  [ -n "$src" ] || src='{"team":null,"product":null,"individual":null}'
  old=$(mem_get '.guardrails // empty')
  if [ -n "$old" ]; then
    for k in team product individual; do
      new=$(jq -r --arg k "$k" '.[$k] // ""' <<<"$src")
      have=$(jq -r --arg k "$k" '.[$k] // ""' <<<"$old")
      [ "$new" = "$have" ] || out="$out- The $k guardrails changed (${have:0:7} → ${new:0:7}); they apply from the next wave.
"
    done
  fi
  mem_set --argjson g "$src" '.guardrails = $g'
  read -r own latest <<<"$(plugin_versions)"
  have=$(mem_get '.plugin_version // ""')
  [ -n "$have" ] || have=$own
  [ "$latest" = "$have" ] || out="$out- A new plugin version is installed: $latest (was $have); it applies from the next wave.
"
  mem_set --arg v "$latest" '.plugin_version = $v'
  if [ -n "$out" ]; then
    echo "## Changes"
    echo
    printf '%s\n' "$out"
    echo "ACTION announce-changes" >>"$ACTIONS"
  fi
}

# Open plan issues, oldest first, that haven't started: not in-run, not
# blocked by an open plan, with at least one ticket not yet in a run.
plan_rows() {
  gh issue list -R "$REPO" --limit 10000 --state open --label plan --json number,title,body,labels \
    | jq -c '.[] | select(any((.labels // [])[]; .name == "plan")) | select(any((.labels // [])[]; .name == "in-run") | not) | {number, title, body}' \
    | jq -s 'sort_by(.number)[]' | jq -c .
}

sweep_plans() {
  local rows= p= n= t= j= total= title= blockers= subs= tickets= open_tickets= approved= first="" locked= held= rows_out="" waiting=""
  rows=$(plan_rows)
  [ -n "$rows" ] || return 0
  locked=0
  held=$("$SCRIPT_DIR/run-lock.sh" check "$PROJECT" --local 2>/dev/null) || locked=1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    n=$(jq -r .number <<<"$p")
    title=$(jq -r .title <<<"$p")
    blockers=$(gh api "repos/$REPO/issues/$n/dependencies/blocked_by" 2>/dev/null \
      | jq -r '[.[] | select((.state // "open" | ascii_downcase) == "open") | "#\(.number)"] | join(", ")') || blockers=""
    subs=$(gh api "repos/$REPO/issues/$n/sub_issues" 2>/dev/null | jq -c '[.[].number]') || subs="[]"
    [ -n "$subs" ] || subs="[]"
    link_missing_subs "$n" "$(jq -r '.body // ""' <<<"$p")" "$subs"
    if [ "$subs" = "[]" ]; then
      subs=$(jq -c '[.body // "" | scan("- \\[ \\] #([0-9]+)") | .[0] | tonumber]' <<<"$p")
    fi
    # Only open tickets count; any already in a run mean the plan has started.
    total=0 open_tickets=0 tickets=""
    for t in $(jq -r '.[]' <<<"$subs"); do
      j=$(issue_json "$t") || continue
      [ "$(lower "$(jq -r .state <<<"$j")")" = open ] || continue
      total=$((total + 1))
      tickets="$tickets${tickets:+, }#$t"
      is_in_run "$j" || open_tickets=$((open_tickets + 1))
    done
    [ -n "$tickets" ] || tickets="none (a request, not tickets)"
    if [ "$total" -gt 0 ] && [ "$open_tickets" -eq 0 ]; then continue; fi
    approved=no
    gh issue view "$n" -R "$REPO" --json body,comments 2>/dev/null \
      | jq -e --arg m "$ENVELOPE_MARK" 'any((.comments // [])[]; (.body // "") | contains($m)) or ((.body // "") | contains($m))' >/dev/null && approved=yes
    if [ -n "$blockers" ]; then
      rows_out="$rows_out| #$n ($title) | $tickets | waits for $blockers |
"
    elif [ -n "$first" ]; then
      rows_out="$rows_out| #$n ($title) | $tickets | queued behind #$first |
"
    elif [ "$locked" -eq 1 ]; then
      rows_out="$rows_out| #$n ($title) | $tickets | queued behind the run lock (held by ${held:-another run}) |
"
      first=$n
    else
      first=$n
      if [ "$approved" = yes ]; then
        rows_out="$rows_out| #$n ($title) | $tickets | **start the plan step now**; its envelope was approved before it was queued |
"
        echo "ACTION start-plan $n envelope-approved" >>"$ACTIONS"
      else
        rows_out="$rows_out| #$n ($title) | $tickets | **start the plan step now**; ask the Artisan to approve the run envelope (waves, models, estimates, budget) |
"
        echo "ACTION start-plan $n approve-envelope" >>"$ACTIONS"
        WAITING_KEYS="$WAITING_KEYS""plan-$n "
        WAITING_TEXT="$WAITING_TEXT""plan #$n needs its run envelope approved; "
      fi
    fi
  done <<EOF
$rows
EOF
  [ -n "$rows_out" ] || return 0
  echo "## Plans waiting for Engineering"
  echo
  echo "| Plan | Tickets | Status |"
  echo "|---|---|---|"
  printf '%s' "$rows_out"
  echo
}

sweep_decisions() { # Run chat only: decisions waiting in a live run's state file
  local main= f= run= n=
  main=$(main_checkout)
  for f in "$main"/.artisan-agent/runs/*/state.json; do
    [ -f "$f" ] || continue
    run=$(jq -r '.run_id // empty' "$f" 2>/dev/null) || continue
    n=$(jq -r '[(.decisions // [])[] | select(.status == "waiting")] | length' "$f" 2>/dev/null) || continue
    [ "${n:-0}" -gt 0 ] || continue
    echo "- Run $run has $n decision(s) waiting for the Artisan (\`wave.sh status\`)."
    sweep_run_decisions "$f" "$run"
  done
}

# A run parked on the Artisan (budget, usage reserve, gate, an orchestrator's
# unclean exit, #171) is never left for an idle terminal (#701): each waiting
# decision notifies at once, idle or not, in its own line naming the decision
# and the answer it needs, and only once (the chat's record keeps its key).
sweep_run_decisions() { # state-file run-id
  local id="" kind="" text="" answer="" lines="" tab=
  tab=$(printf '\t')
  lines=$(jq -r '(.decisions // [])[] | select(.status == "waiting")
    | "\(.id)\t\(.kind // "none")\t"
      + (if .kind == "orchestrator-exit" then
           "the orchestrator for wave \(.wave) exited without finishing it (\(.cause)"
           + (if ((.tickets // []) | length) > 0 then ": " + (.tickets | map("#" + tostring) | join(", ")) else "" end) + ")."
         else ([.question, .kind, "a decision"] | map(select(. != null) | tostring | split("\n")[0] // "" | gsub("\t"; " "))
               | map(select(. != "")) | first
               | if test("[.?!]$") then . else . + "." end) end)
      + "\t"
      + (((.options // []) | map(tostring)) as $o
         | if ($o | length) == 0 then "see wave.sh status"
           elif ($o | length) == 1 then $o[0]
           else ($o[:-1] | join(", ")) + " or " + $o[-1] end)' "$1" 2>/dev/null) || return 0
  while IFS="$tab" read -r id kind text answer; do
    [ -n "$id" ] || continue
    [ "$kind" != orchestrator-exit ] || echo "- Run $2: $text"
    DECISION_NOTIFY="$DECISION_NOTIFY""decision-$2-$id${tab}run $2 needs decision $id: $text Answer: $answer
"
  done <<<"$lines"
}

# Incoming `needs-triage` tickets (#316): the Decision chat's own section.
# Open decisions and worker questions come first (they can hold a run), then
# the rest, each oldest first. A ticket is listed once per chat (the chat's
# record keeps `triage_announced`) and forgotten when it leaves needs-triage.
# Every open decision or worker question still in needs-triage is a waiting
# key, so --idle notifies for it once, like a gate.
sweep_triage() {
  local rows= current= announced= fresh= out= n= urgent=
  rows=$(gh issue list -R "$REPO" --limit 10000 --state open --label needs-triage --json number,title,body,labels \
    | jq -c '[.[] | select(any((.labels // [])[]; .name == "needs-triage"))
      | (.title // "") as $t | (.body // "") as $b
      | {number, title: $t,
         urgent: ($t | test("^(Open decision in|Question from) #")),
         who: (if ($b | test("^> \\*Filed by ")) then ($b | split("\n")[0] | sub("^> \\*Filed by "; "") | sub(":.*$"; ""))
               elif ($t | test("^Finding from #")) then ((if ($b | test("^Found by the verifier of #")) then "the verifier of #" else "the worker of #" end) + ($t | sub("^Finding from #"; "") | sub(":.*$"; "")) + " (a finding)")
               elif ($t | test("^Finding from [^#\\s:][^:]*:")) then (($t | sub("^Finding from "; "") | sub(":.*$"; "")) + " (a finding)")
               elif ($t | test("^Retro")) then "a retro"
               else "a person" end),
         run: (($b | capture("\\(run (?<r>[^)]+)\\)") | .r) // "")}]
      | sort_by([(if .urgent then 0 else 1 end), .number])' 2>/dev/null) || return 0
  [ -n "$rows" ] || rows='[]'
  current=$(jq -c '[.[].number]' <<<"$rows")
  announced=$(mem_get '(.triage_announced // []) | tojson')
  [ -n "$announced" ] || announced='[]'
  fresh=$(jq -c --argjson a "$announced" 'map(select(.number as $n | $a | index($n) | not))' <<<"$rows")
  mem_set --argjson cur "$current" --argjson fresh "$fresh" \
    '.triage_announced = (((.triage_announced // []) + ($fresh | map(.number))) | map(select(. as $n | $cur | index($n))) | unique)'
  WAITING_KEYS="$WAITING_KEYS$(jq -r '.[] | select(.urgent) | "triage-\(.number)"' <<<"$rows" | tr '\n' ' ')"
  urgent=$(jq '[.[] | select(.urgent)] | length' <<<"$rows")
  [ "$urgent" -eq 0 ] || WAITING_TEXT="$WAITING_TEXT$urgent open decision(s) or worker question(s) waiting for triage; "
  [ "$(jq length <<<"$fresh")" -gt 0 ] || return 0
  echo
  echo "## Incoming for triage"
  echo
  jq -r '.[] | "- #\(.number) \(.title) (filed by \(.who)\(if .run != "" then ", run " + .run else "" end))\(if .urgent then " **open decision or worker question**" else "" end)"' <<<"$fresh"
  echo "ACTION triage $(jq -r 'map("#\(.number)") | join(" ")' <<<"$fresh")" >>"$ACTIONS"
}

cmd_sweep() {
  need_repo
  ACTIONS=$(mktemp "${TMPDIR:-/tmp}/chats-actions.XXXXXX")
  WAITING_KEYS="" WAITING_TEXT="" DECISION_NOTIFY=""
  trap 'rm -f "$ACTIONS"' EXIT
  local key= fresh="" notified= text=
  echo "# Sweep ($(chat_name))"
  echo
  sweep_gates
  echo
  sweep_closed_gates
  sweep_changes
  [ "$CHAT" != decision ] || sweep_triage
  if [ "$CHAT" = run ]; then
    sweep_plans
    sweep_decisions
  fi
  [ ! -s "$ACTIONS" ] || { cat "$ACTIONS"; }
  # Board adds that failed when their issue was opened (#146), such as a plan
  # sent from the Decision chat, are tried again.
  "$SCRIPT_DIR/tracker.sh" board-retry --project "$PROJECT" || echo "chats.sh: the board retry failed; the next sweep tries again" >&2
  # A push notification, once per waiting decision, when the terminal is idle.
  notified=$(mem_get '(.notified // []) | join(" ")')
  for key in $WAITING_KEYS; do
    case " $notified " in
      *" $key "*) ;;
      *) fresh="$fresh $key" ;;
    esac
  done
  if [ "$IDLE" = 1 ] && [ -n "$fresh" ]; then
    echo "notify: Artisan Agent: ${WAITING_TEXT%; }"
  fi
  [ "$IDLE" = 1 ] || fresh=""
  # A run parked on the Artisan notifies at once, idle or not, one line per
  # decision (#171, #701).
  while IFS="$(printf '\t')" read -r key text; do
    [ -n "$key" ] || continue
    WAITING_KEYS="$WAITING_KEYS$key "
    case " $notified " in
      *" $key "*) ;;
      *) echo "notify: Artisan Agent: $text"
         fresh="$fresh $key" ;;
    esac
  done <<<"$DECISION_NOTIFY"
  [ -z "$fresh" ] || mem_set --arg add "$fresh" '.notified = (((.notified // []) + ($add | split(" ") | map(select(. != "")))) | unique)'
  mem_set --argjson now "$(state_now)" --arg keys "$WAITING_KEYS" '.last_sweep = $now | .notified = ((.notified // []) | map(select(. as $k | ($keys | split(" ") | index($k)))))
'
}

[ $# -ge 1 ] || usage
cmd=$1
shift
parse "$@"
case "$cmd" in
  send) cmd_send ;;
  guard) cmd_guard ;;
  label-run) cmd_label_run ;;
  approve-envelope) cmd_approve_envelope ;;
  gates) cmd_gates ;;
  sweep) cmd_sweep ;;
  due) cmd_due ;;
  *) usage ;;
esac
