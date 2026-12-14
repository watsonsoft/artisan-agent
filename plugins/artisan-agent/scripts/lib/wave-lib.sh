# Shared functions for the orchestrator's per-ticket scripts (wave.sh,
# verify.sh): opening a run, reading and writing its state file, blocking a
# ticket, and checking that a returned ticket's attempt can be judged. Sourced
# after lib/state-lib.sh, never run. The sourcing script defines die().
#
# Portable to bash 3.2 (macOS) and Linux. Needs git and jq.

RUN_DIR= FILE= RUN_ID= MAIN= WT_ROOT=
# What open_run read with its check (#185): the run's repo, integration
# branch and worktree, as `get` would print them, while RUN_READ is set.
# apply clears it, so a value this call may have changed is read again.
RUN_READ= RUN_REPO= RUN_IB= RUN_IWT=
#
# open_run run-dir [name... -- filter [jq args...]]: the names are read too,
# from the filter's array, in the same call (state_fields), and RUN_EXTRA is
# set. When it is not set (a state file the read failed on, but the check
# passed), the caller reads them its usual way.
RUN_EXTRA=
open_run() { # run-dir
  [ -n "${1:-}" ] || usage
  state_require_run_dir "$1"
  RUN_DIR=$(cd "$1" && pwd)
  FILE=$(state_file "$RUN_DIR")
  shift
  local ok="" extra="[]" pad="" n=0
  local -a names=() args=()
  if [ $# -gt 0 ]; then
    while [ $# -gt 0 ] && [ "$1" != -- ]; do names+=("$1"); pad="$pad, null"; shift; done
    [ $# -ge 2 ] || usage
    extra=$2
    shift 2
    args=("$@")
  fi
  RUN_READ= RUN_EXTRA=
  if state_fields "$FILE" ok RUN_REPO RUN_IB RUN_IWT ${names[@]+"${names[@]}"} -- 'if type == "object" and .schema_version == $__v
      then [true, .repo, .integration.branch, (.integration.worktree // "")] + ('"$extra"'
      ) else [false, null, null, null'"$pad"'] end' \
      --argjson __v "$ARTISAN_STATE_SCHEMA_VERSION" ${args[@]+"${args[@]}"} 2>/dev/null; then
    [ "$ok" = true ] || die "$(state_version_message "$FILE")"
    RUN_READ=1
    [ "${#names[@]}" -eq 0 ] || RUN_EXTRA=1
  else
    # Not JSON, or a state file these fields can't be read from: the check
    # alone says which.
    state_valid_file "$FILE" || die "$(state_version_message "$FILE")"
  fi
  RUN_ID=$(basename "$RUN_DIR")
  local common=
  common=$(git -C "$RUN_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || die "run folder $RUN_DIR is not inside a git repository"
  MAIN=$(dirname "$common")
  WT_ROOT="$(dirname "$MAIN")/$(basename "$MAIN")-wt"
}

# run_gate_mode: local or ci, the merge gate of the run's project. Asked from
# its main checkout: auto reads that project's config (#544), so a call made
# from elsewhere must not answer for wherever it stands.
run_gate_mode() { (cd "$MAIN" && "$SCRIPT_DIR/merge-gate.sh" mode); }

get() { jq -r "$@" "$FILE"; }

# gate_slowest_seconds: the slowest of the gate workflow's recent runs, in
# seconds (#933); nothing with no workflow or no history.
gate_slowest_seconds() {
  local wf="" repo="" m=""
  wf=$(get '.plan.config.ci_gate.workflow // empty')
  repo=$(get -r '.repo // empty')
  [ -n "$wf" ] && [ -n "$repo" ] || return 0
  m=$("$SCRIPT_DIR/merge-gate.sh" minutes --provider "$(get -r '.plan.config.ci_gate.provider // "github-actions"')" --repo "$repo" --workflow "$wf" 2>/dev/null) || return 0
  jq -r 'if .slowest then .slowest * 60 | ceil else empty end' <<<"$m"
}
# fields name... -- filter [jq args...]: several values in one read (state_fields).
fields() { state_fields "$FILE" "$@"; }

# worktree_setup wt (#173): the worktree_setup command, run once in a new
# worktree, with ARTISAN_MAIN set to the main checkout, so the integration,
# worker, verifier, hands-on or end-gate worktree starts with its dependencies
# (npm ci, a node_modules symlink). The command and worktree_setup_timeout are
# the run's (#252): its state file's plan.config, which carries state.sh
# override; each one the run leaves unset or empty, or with no state file,
# comes from the project config (config.sh show in the main checkout). The one
# place either is read. Unset runs nothing and returns 0. A failing
# command returns 1 with SETUP_ERR = "setup: <command> exited N: <stderr tail>",
# so the caller records a setup failure, not a red test. Not for $(...): it
# sets SETUP_ERR.
#
# The command runs for at most worktree_setup_timeout seconds (#181; default
# 900). It runs in its own session (detach-lib's detach, so no `timeout`
# binary is needed on macOS); past the limit its whole process group gets
# TERM, then KILL two seconds later, and it returns 1 with SETUP_ERR =
# "setup: setup timeout after <n>s: <command> ...: <stderr tail>". A leader
# killed from outside has its group killed too; one that never came up (no
# setsid, perl failed) returns 1 with "... could not start ...", not a timeout.
#
# A failure also sets SETUP_CMD (the command), SETUP_RC (its exit status; 124
# for a timeout; empty when it never started) and SETUP_TAIL (the last lines of its stderr), for a caller
# that records them (end-gate.sh, #182).
SETUP_ERR=
SETUP_CMD=
SETUP_RC=
SETUP_TAIL=
worktree_setup() {
  local wt="$1" run_conf="{}" conf="" cmd="" limit="" dir="" rc="" tail_="" pgid="" bg="" deadline=0 i=0 timed_out="" starting=0 never_started=""
  SETUP_ERR= SETUP_CMD= SETUP_RC= SETUP_TAIL=
  if [ -n "${FILE:-}" ] && [ -f "$FILE" ]; then
    run_conf=$(jq -c '.plan.config | if type == "object" then . else {} end' "$FILE" 2>/dev/null) || run_conf='{}'
  fi
  conf=$( (cd "$MAIN" && "$SCRIPT_DIR/config.sh" show) 2>/dev/null) || conf='{}'
  # Each setting: the run's, else the project's; blank counts as unset. Both
  # in one read (#185); a project config jq can't read counts as none.
  if ! state_fields /dev/stdin cmd limit -- '. as $p
    | def pick($k): [$r[$k], $p[$k]] | map(select(. != null and (tostring | test("^\\s*$") | not))) | first;
      [pick("worktree_setup") // "", pick("worktree_setup_timeout") // ""]' --argjson r "$run_conf" <<<"$conf" 2>/dev/null; then
    cmd= limit=
  fi
  [ -n "$cmd" ] || return 0
  if ! state_is_uint "$limit" || [ "$limit" -eq 0 ]; then limit=900; fi
  declare -F detach >/dev/null || . "$SCRIPT_DIR/lib/detach-lib.sh"
  dir=$(mktemp -d "${TMPDIR:-/tmp}/worktree-setup.XXXXXX")
  # The session leader records its pid (the process group to kill), runs the
  # command and records its exit status.
  (cd "$wt" && ARTISAN_MAIN="$MAIN" detach bash -c \
    'echo $$ >"$1/pid.tmp" && mv "$1/pid.tmp" "$1/pid"; bash -c "$2"; echo $? >"$1/rc"' _ "$dir" "$cmd") \
    </dev/null >/dev/null 2>"$dir/err" &
  bg=$!
  # SECONDS counts whole seconds: the extra one keeps the limit from coming
  # up to a second early.
  deadline=$((SECONDS + limit + 1))
  while [ ! -s "$dir/rc" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then timed_out=1; break; fi
    if [ -s "$dir/pid" ]; then
      # A leader gone without an exit status was killed from outside.
      kill -0 "$(cat "$dir/pid")" 2>/dev/null || break
    elif ! kill -0 "$bg" 2>/dev/null; then
      # detach has returned (setsid forks when the caller leads its process
      # group) but the leader never wrote its pid: give it detach_start's ten
      # seconds, then it never started.
      starting=$((starting + 1))
      [ "$starting" -le 100 ] || { never_started=1; break; }
    fi
    sleep 0.1
  done
  [ -s "$dir/pid" ] || never_started=1
  if [ ! -s "$dir/rc" ] && [ -z "$never_started" ]; then
    # Timed out, or the leader was killed: its whole group goes.
    pgid=$(cat "$dir/pid" 2>/dev/null) || pgid=
    if state_is_uint "$pgid"; then
      kill -TERM "-$pgid" 2>/dev/null || true
      while kill -0 "-$pgid" 2>/dev/null && [ "$i" -lt 20 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      kill -KILL "-$pgid" 2>/dev/null || true
    fi
  fi
  wait "$bg" 2>/dev/null || true
  tail_=$(tail -n 10 "$dir/err" | cut -c1-300)
  if [ -n "$never_started" ] && [ ! -s "$dir/rc" ]; then
    SETUP_ERR="setup: \`$cmd\` could not start in $wt: ${tail_:-no stderr}"
    rc=1
  elif [ -n "$timed_out" ]; then
    SETUP_ERR="setup: setup timeout after ${limit}s: \`$cmd\` in $wt was killed: ${tail_:-no stderr}"
    rc=124
  else
    rc=$(cat "$dir/rc" 2>/dev/null) || rc=
    state_is_uint "$rc" || rc=1
    [ "$rc" -eq 0 ] || SETUP_ERR="setup: \`$cmd\` exited $rc in $wt: ${tail_:-no stderr}"
  fi
  rm -rf "$dir"
  [ "$rc" -ne 0 ] || return 0
  SETUP_CMD=$cmd SETUP_RC=$rc SETUP_TAIL=$tail_
  # One that never started has no exit status of its own.
  [ "${SETUP_ERR#*could not start in }" = "$SETUP_ERR" ] || SETUP_RC=
  return 1
}

writer() { printf '%s\n' "${ARTISAN_WRITER_PID:-$$}"; }

# Session names (#189): the agent panel tells sessions apart by name.
#   orchestrator  "<repo> · Wave <n> · <plan title>[ +N][ (resumed)|(handoff k)]"
#   verifier      "Verify #<t> · <repo> · Wave <n>"
# <repo> is the short name (after the slash). The plan title is the first
# plan issue's title without its "Plan: " prefix (plan.plans), +N for the
# other plans, else the spec's title (plan.spec.title), else "run <id>". The
# title is cut at a word boundary so the whole name is SESSION_NAME_MAX
# characters or less. Workers keep worker-<ticket> (run-ticket.sh).
SESSION_NAME_MAX=60
SESSION_JQ_DEFS="$STATE_TITLE_JQ_DEFS"'
  def cut($n): if length <= $n then . elif $n <= 0 then ""
    else .[0:$n + 1] | (if test(" ") then sub(" +[^ ]*$"; "") else .[0:$n] end) | sub("[ ,;:·-]+$"; "") end;
'
# orchestrator_name wave suffix: the orchestrator's name; suffix is "" or
# " (resumed)" / " (handoff k)".
orchestrator_name() {
  get --argjson w "$1" --arg s "$2" --argjson max "$SESSION_NAME_MAX" "$SESSION_JQ_DEFS"'
    run_title as $t | "\(repo_short) · Wave \($w) · " as $head | ($t.more + $s) as $tail
    | ($max - ($head | length) - ($tail | length)) as $room
    | if $room >= 8 then $head + ($t.title | cut($room)) + $tail
      else $head + $t.title + $tail | cut($max) end'
}
# run_label: "<repo> run <id> (<plan title>)", uncut, for the first line of
# the orchestrator's prompt; just "<repo> run <id>" when the run has no title.
run_label() {
  get "$SESSION_JQ_DEFS"'run_title as $t | "\(repo_short) run \(.run_id)"
    + (if $t.title == "run \(.run_id)" then "" else " (\($t.title)\($t.more))" end)'
}
verifier_name() { # ticket
  get --arg t "$1" --argjson max "$SESSION_NAME_MAX" "$SESSION_JQ_DEFS"'
    "Verify #\($t) · \(repo_short) · Wave \(.tickets[$t].wave // "?")" | cut($max)'
}

# apply filter [jq args]: one locked, one-step event write with the shared defs.
apply() {
  local filter="$1"
  shift
  RUN_READ=
  state_with_lock "$RUN_DIR" state_apply "$RUN_DIR" "$STATE_JQ_DEFS$filter" \
    --argjson now "$(state_now)" "$@"
}

# heal_empty_agent_refs: a host restart can leave a ref under refs/heads/agent/
# as an empty file, which breaks every fetch (#824). Each is named and removed,
# and put back at the last commit its reflog holds, when that commit exists.
# Git renames a ref into place, so an empty one is never a write in progress.
heal_empty_agent_refs() {
  local common="" file="" ref="" last=""
  common=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
  [ -d "$common/refs/heads/agent" ] || return 0
  while IFS= read -r file; do
    ref=${file#"$common"/}
    rm -f "$file" || die "$ref is an empty file, which breaks git fetch; remove it: rm '$file'"
    # packed-refs may still hold the branch, at an older commit than the reflog.
    last=$(awk 'NF > 1 { c = $2 } END { print c }' "$common/logs/$ref" 2>/dev/null) || last=""
    if [ -n "$last" ] && [ "$last" != "$(git -C "$MAIN" rev-parse -q --verify "$ref" 2>/dev/null)" ] \
      && git -C "$MAIN" rev-parse -q --verify "$last^{commit}" >/dev/null 2>&1 \
      && git -C "$MAIN" update-ref "$ref" "$last" 2>/dev/null; then
      echo "wave.sh: removed the empty ref $ref and restored it to $last, from its reflog" >&2
      continue
    fi
    echo "wave.sh: removed the empty ref $ref" >&2
  done < <(find "$common/refs/heads/agent" -type f -size 0 ! -name '*.lock')
}

integration_branch() {
  if [ -n "$RUN_READ" ]; then printf '%s\n' "$RUN_IB"; else get '.integration.branch'; fi
}
# A ci_gate setting (workflow, timeout_minutes): the plan's config, which
# carries this run's overrides, else the project config as it is now.
ci_setting() { # key
  local v=
  v=$(get --arg k "$1" '.plan.config.ci_gate[$k] // empty')
  [ -n "$v" ] || v=$( (cd "$MAIN" && "$SCRIPT_DIR/config.sh" show) | jq -r --arg k "$1" '.ci_gate[$k] // empty')
  printf '%s\n' "$v"
}

# The project's CI provider (ADR 0007, #539): ci_gate.provider, the plan's,
# else the project's; a project that names none is on github-actions.
ci_provider() { local v=""; v=$(ci_setting provider); printf '%s\n' "${v:-github-actions}"; }

# The minutes a gate run may wait for a runner to start it (#461):
# ci_gate.start_wait_minutes, the plan's, else the project's, default 10.
ci_start_minutes() {
  local v=""
  v=$(get -c '.plan.config.ci_gate.start_wait_minutes // empty')
  [ -n "$v" ] || v=$( (cd "$MAIN" && "$SCRIPT_DIR/config.sh" show) 2>/dev/null | jq -r '.ci_gate.start_wait_minutes // empty')
  printf '%s\n' "${v:-10}"
}

# A whole-number ci_gate setting (#460), the plan's else the project's, else
# the default: ci_gate_number poll_seconds 60.
ci_gate_number() { # key default
  local v=""
  v=$(ci_setting "$1" 2>/dev/null) || v=""
  case "$v" in '' | *[!0-9]*) v=$2 ;; esac
  printf '%s\n' "$v"
}

# The merge gate's waits before rerunning jobs no runner picked up (#258):
# ci_gate.runner_wait_minutes, the plan's, else the project's, as "15 30".
runner_waits() {
  local v=""
  v=$(get -c '.plan.config.ci_gate.runner_wait_minutes // empty')
  [ -n "$v" ] || v=$( (cd "$MAIN" && "$SCRIPT_DIR/config.sh" show) | jq -c '.ci_gate.runner_wait_minutes // empty')
  [ -n "$v" ] || v='[15, 30]'
  jq -r 'if type == "array" then map(tostring) | join(" ") else tostring end' <<<"$v"
}

# run_repo: the run's repo, as `get .repo` prints it.
run_repo() {
  if [ -n "$RUN_READ" ]; then printf '%s\n' "$RUN_REPO"; else get '.repo'; fi
}
# The integration branch moves only to a green commit (#788). A merge is built
# and gated with the integration worktree's HEAD detached from the branch (on
# CI the commit also sits on the gate's ci/* branch), so the branch, which
# workers merge before hand-in, never holds a merge its gate has not passed,
# and a red gate leaves it untouched. Between gates the worktree is back on
# the branch, at its tip.
#
# integration_detach worktree: detach HEAD where it is. It works with a merge
# in progress, which `git checkout --detach` refuses.
integration_detach() {
  git -C "$1" update-ref --no-deref HEAD "$(git -C "$1" rev-parse HEAD)"
}

# integration_at worktree commit: put the integration worktree at commit,
# never moving the branch: on the branch when commit is its tip, detached
# otherwise.
integration_at() {
  local wt="$1" c= ib= tip=
  c=$(git -C "$wt" rev-parse --verify "$2^{commit}") || return 1
  ib=$(integration_branch)
  tip=$(git -C "$wt" rev-parse -q --verify "refs/heads/$ib")
  integration_detach "$wt"
  git -C "$wt" reset -q --hard "$c"
  [ "$c" != "$tip" ] || git -C "$wt" symbolic-ref HEAD "refs/heads/$ib"
}

# integration_abort worktree commit: abort any merge in progress (none is
# fine) and put the worktree at commit, as integration_at does.
integration_abort() {
  git -C "$1" merge --abort >/dev/null 2>&1 || true
  integration_at "$1" "$2"
}

# integration_advance worktree commit: a gate passed on commit: fast-forward
# the integration branch to it and put the worktree on the branch. 1 when the
# branch is not an ancestor of commit (nothing moves).
integration_advance() {
  local wt="$1" c= ib= tip=
  c=$(git -C "$wt" rev-parse --verify "$2^{commit}") || return 1
  ib=$(integration_branch)
  tip=$(git -C "$wt" rev-parse -q --verify "refs/heads/$ib")
  if [ "$tip" != "$c" ]; then
    git -C "$wt" merge-base --is-ancestor "$tip" "$c" || return 1
    git -C "$wt" update-ref -m "merge gate green" "refs/heads/$ib" "$c" "$tip" || return 1
  fi
  integration_at "$wt" "$c"
}

# move_branch_aside ticket branch: renames a branch an earlier run left to
# stale/agent-<ticket>-<run id>, keeping its commits, so the caller makes the
# branch afresh: a dispatch (#977) or a hands-on setup (#980). The caller has
# checked that this run didn't make it. Nothing to do when there is none.
move_branch_aside() {
  local t="$1" branch="$2" tip="" to="stale/agent-$1-$RUN_ID"
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$branch") || return 0
  git -C "$MAIN" branch -m "$branch" "$to" >&2 || die "could not move the earlier run's $branch to $to"
  apply 'event({event: "branch-moved", ticket: $t, from: $f, to: $to, commit: $c}; $now)' \
    --arg t "$t" --arg f "$branch" --arg to "$to" --arg c "$tip"
  echo "${0##*/}: #$t: moved $branch to $to: no attempt of this run made it" >&2
}

# The integration branch's gated tip: while a merge gate runs (wave.sh merge,
# merge_gate in the state file) new work branches from the commit before the
# merge it judges; while a merge batch is settling (merge_batch), from its
# last green commit. The branch itself sits at that commit too (#788).
integration_tip() {
  local pre=""
  pre=$(get '.merge_gate.pre // .merge_batch.pre // ""')
  if [ -n "$pre" ]; then printf '%s\n' "$pre"
  else git -C "$MAIN" rev-parse -q --verify "refs/heads/$(integration_branch)"; fi
}
integration_worktree() {
  local wt=
  if [ -n "$RUN_READ" ]; then wt=$RUN_IWT; else wt=$(get '.integration.worktree // ""'); fi
  [ -n "$wt" ] && [ -d "$wt" ] || die "no integration worktree for run $RUN_ID; run wave.sh start first"
  printf '%s\n' "$wt"
}

# The estimate passed to run-ticket.sh, which caps the session at twice it.
clamp_estimate() { # usd
  if [ -n "${ARTISAN_MAX_BUDGET_USD:-}" ]; then
    awk -v e="$1" -v c="$ARTISAN_MAX_BUDGET_USD" 'BEGIN { h = c / 2; printf "%.2f", (e > h ? h : e) }' # portable: numbers only
  else
    printf '%s\n' "$1"
  fi
}

EXTRA=()
read_extra_args() {
  EXTRA=()
  [ -n "${ARTISAN_CLAUDE_ARGS:-}" ] || return 0
  read -r -a EXTRA <<<"$ARTISAN_CLAUDE_ARGS"
}

# block ticket reason: the ticket goes to the Artisan with an exception decision.
block() {
  apply '
    .tickets[$t] |= (.status = "blocked" | .pid = null | .blocked_reason = $r)
    | .decisions += [{id: ((.decisions | length) + 1), kind: "exception", ticket: $t,
                      question: "Ticket \($t) is blocked: \($r). Retry with notes, reslice, take it myself or drop; or bypass or defer its exception gate?",
                      status: "waiting", at: $now}]
    | event({event: "blocked", ticket: $t, reason: $r}; $now)' --arg t "$1" --arg r "$2"
}

# queue_sync_decision urgent-ticket reason: main could not join the
# integration branch after the urgent ticket shipped (a conflict whose one
# resolve try failed or was already used, or a suite gone red). The urgent
# ticket is not blocked (its PR is merged); the Artisan gets a decision.
queue_sync_decision() {
  apply '.decisions += [{id: ((.decisions | length) + 1), kind: "exception", ticket: $t,
      question: "Merging main into the integration branch after urgent #\($t) shipped did not land: \($r). Nothing changed; the integration branch is behind main. Resolve it by hand in the integration worktree (git merge main) and run end-gate.sh urgent-finish again, or take it yourself?",
      status: "waiting", at: $now}]
    | event({event: "main-sync-failed", ticket: $t, reason: $r}; $now)' --arg t "$1" --arg r "$2"
}

# check_returned script ticket what: a returned ticket whose attempt completed
# and whose result file describes its branch tip. Sets ATTEMPT and TIP; takes
# the exited worker's final result commit into the state (#745).
# Otherwise exits: 8 the worker is still running; 6 the attempt did not
# complete (a failed attempt: queued for a fresh worker, or blocked once it
# has used its attempts) or the result describes another commit (blocked).
# "what" ends the refusal: "not merged", "not verified".
ATTEMPT= TIP=
check_returned() {
  local who="$1" t="$2" what="$3" status= cls= branch= claimed= hands_done= named=
  # One read for the checks below (#185). A failed attempt writes, and then
  # the call ends; so do a max-turns exit's event and a final result's commit.
  fields status ATTEMPT hands_done branch claimed -- '.tickets[$t] | [.status // "", .attempts,
    (.human.done_at // null | . != null), .branch, (.result.commit // "")]' --arg t "$t"
  [ "$status" = returned ] || die "#$t is ${status:-not in the run}, not returned; run sweep.sh first"
  # A hands-on ticket the Artisan finished (human.sh) has no worker session.
  if [ "$hands_done" = true ]; then
    cls="completed -"
  else
    # A classifier error is not a dead session: stop, and let the caller run it again.
    cls=$("$SCRIPT_DIR/classify-worker.sh" "$RUN_DIR" "$t" "$ATTEMPT") \
      || state_die 1 "$who: could not classify #$t attempt $ATTEMPT; nothing recorded, run it again"
  fi
  # A max-turns exit goes to the verifier only when the commit its result names
  # is in the repository (#474); otherwise it is a failed attempt.
  if [ "$cls" = "completed max-turns" ]; then
    named=$(jq -r '.commit // ""' "$RUN_DIR/results/$t.$ATTEMPT.result.json" 2>/dev/null) || named=
    if [ -z "$named" ] || ! git -C "$MAIN" rev-parse -q --verify "$named^{commit}" >/dev/null 2>&1; then
      cls="failed turns"
    fi
  fi
  case "$cls" in
    running*) state_die 8 "$who: #$t's worker is still running; wait for its exit record" ;;
    "completed max-turns")
      # Finished work that ran out of turns (#474): the verifier judges it; the exit is recorded.
      apply 'if any(.events // [] | .[]; .event == "max-turns-exit" and .ticket == $t and .attempt == ($n | tonumber)) then . else event({event: "max-turns-exit", ticket: $t, attempt: ($n | tonumber)}; $now) end' --arg t "$t" --arg n "$ATTEMPT" ;;
    completed*) ;;
    *)
      apply 'failed_attempt($t; $r; (if $k == "" then null else $k end); $now)' --arg t "$t" \
        --arg r "attempt $ATTEMPT did not complete ($cls)" --arg k "$([ "${cls#not-completed}" = "$cls" ] || echo not-completed)"
      state_die 6 "$who: #$t $what: attempt $ATTEMPT is $cls; it is now $(get --arg t "$t" '.tickets[$t].status')" ;;
  esac
  # The sweep takes a result once the worker has ended (#760), but a runner
  # that died early can leave its session still moving the branch and
  # rewriting the result (#745). So the final result file stands: a complete
  # one replaces the sweep's commit and notes, and one that no longer says
  # complete is a failed attempt.
  if [ "$hands_done" != true ]; then
    local final="" final_status="" final_notes=""
    final="$RUN_DIR/results/$t.$ATTEMPT.result.json"
    if [ -f "$final" ] && state_fields "$final" final_status named final_notes -- \
        'if type == "object" then [.status // "complete", .commit // "", .notes // ""] else error end' 2>/dev/null; then
      if [ "$final_status" != complete ]; then
        apply 'failed_attempt($t; $r; null; $now)' --arg t "$t" \
          --arg r "attempt $ATTEMPT's final result says $final_status${final_notes:+: $final_notes}"
        state_die 6 "$who: #$t $what: attempt $ATTEMPT's final result says $final_status; it is now $(get --arg t "$t" '.tickets[$t].status')"
      fi
      if [ -n "$named" ] && [ "$named" != "$claimed" ]; then
        apply '.tickets[$t].result.commit = $c | .tickets[$t].result.notes = (if $n == "" then null else $n end)' \
          --arg t "$t" --arg c "$named" --arg n "$final_notes"
        claimed=$named
      fi
    fi
  fi
  TIP=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$branch") || die "no branch $branch"
  if [ -n "$claimed" ] && [ "$(git -C "$MAIN" rev-parse -q --verify "$claimed^{commit}" 2>/dev/null)" != "$TIP" ]; then
    block "$t" "the result describes $claimed but $branch is at $TIP"
    state_die 6 "$who: #$t $what: the result file does not describe the branch tip"
  fi
}

# human_checks_view checks-json: the part of a gate's view packet.py's Human
# checks section reads (references/human-checks.md). checks-json is a list of
# {ticket, for, carried_from?, state?, deferral?}; each gains its title and
# its issue body (what to check, its criteria) from the tracker. The build to
# try is the integration branch's tip and the run's integration worktree.
human_checks_view() {
  local list="$1" t="" issue="" out="" tip="" ib=""
  # Each check carries its issue's whole body, one per line: the issue and
  # the checks reach jq on stdin, never as an argument (#208).
  for t in $(jq -r '.[].ticket' <<<"$list"); do
    issue=$(gh api "repos/$(run_repo)/issues/$t") || die "could not read Human check #$t from the tracker"
    out=$out$(jq -c --argjson l "$list" --arg t "$t" --arg title "$(get --arg t "$t" '.plan.tickets[$t].title // ""')" '
      . as $i | ($l[] | select(.ticket == $t))
      + {title: (if $title == "" then ($i.title // null) else $title end), body: ($i.body // "")}' <<<"$issue")$'\n'
  done
  ib=$(integration_branch)
  tip=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$ib" 2>/dev/null || true)
  jq -sc --arg tip "$tip" --arg wt "$(get '.integration.worktree // ""')" --arg b "$ib" \
    '{human_checks: ., build: {commit: $tip, worktree: $wt, branch: $b}}' <<<"$out"
}

# run_remote_refs: the ref patterns of the branches a run makes on its remote
# (#649): its own names and the ticket branches it pushed, noted ones included.
run_remote_refs() {
  printf 'refs/heads/%s\n' "run/$RUN_ID" "runs/$RUN_ID" "retro/$RUN_ID" "pr/$RUN_ID/*" "ci/$RUN_ID-*"
  {
    get -r '(.pushed // {}) | keys[]'
    cat "$RUN_DIR"/pushed/*.json 2>/dev/null | jq -r '.branch // empty'
  } | sed 's|^|refs/heads/|'
}
