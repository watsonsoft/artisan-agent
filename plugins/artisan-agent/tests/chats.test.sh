# chats.sh: the Run and Decision chats through the tracker (#73).
# A fake `gh` over a folder tracker; nothing reaches GitHub.

. "$TESTS_DIR/helpers/run-state.sh"
. "$TESTS_DIR/helpers/holder.sh"

C="$SCRIPTS/chats.sh"

setup_chats() {
  init_run '["1","2"]' '{"1": {"caps": {"deadline_seconds": 3600}}, "2": {"caps": {"deadline_seconds": 3600}}}'
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  export PATH
  # Guardrails and the plugin cache are throwaway, never the machine's.
  export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/cfg" ARTISAN_HOME="$TEST_TMPDIR/home" ARTISAN_TEAM_CACHE="$TEST_TMPDIR/teamcache"
  export ARTISAN_PLUGIN_VERSIONS_DIR="$TEST_TMPDIR/plugin-cache"
  mkdir -p "$ARTISAN_HOME" "$ARTISAN_PLUGIN_VERSIONS_DIR"
  git_quiet -C "$ARTISAN_HOME" init
  git -C "$ARTISAN_HOME" symbolic-ref HEAD refs/heads/main
  : >"$ARTISAN_HOME/guardrails.jsonl"
  git_quiet -C "$ARTISAN_HOME" add -A
  git_quiet -C "$ARTISAN_HOME" commit -m "home init"
  cd "$PROJECT"
  export ARTISAN_REPO=local/sample
}

ticket() { # number [label...]
  local n=$1 labels='[]' l=
  shift
  for l in "$@"; do labels=$(jq -c --arg l "$l" '. + [{name: $l}]' <<<"$labels"); done
  jq -n --argjson n "$n" --argjson l "$labels" '{number: $n, title: "Ticket \($n)", state: "open", labels: $l, body: "body"}' >"$FAKE_GH_DIR/issue-$n.json"
}

gate_issue() { # number title role
  jq -n --argjson n "$1" --arg t "$2" --arg r "$3" '{number: $n, title: $t, state: "open", labels: [{name: "review-gate"}],
    body: "# \($t)\n\n| Gate | Role needed | Slice | Tickets blocked |\n|---|---|---|---|\n| slice | \($r) | #1 | #2 |\n\nbody"}' >"$FAKE_GH_DIR/issue-$1.json"
}

sweep() { "$C" sweep --no-fetch "$@"; }

test_send_to_engineering_creates_a_plan_issue_with_those_sub_issues() {
  setup_chats
  ticket 345
  ticket 346
  local plan=
  plan=$("$C" send 345 346)
  assert_eq 347 "$plan"
  assert_contains "$(jq -r '.labels[].name' "$FAKE_GH_DIR/issue-347.json")" plan
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-347.json")" "#345, #346"
  assert_eq "[345,346]" "$(jq -c . "$FAKE_GH_DIR/sub_issues-347.json")"
  # A repeat does not pile up a second plan.
  assert_eq 347 "$("$C" send 345 346)"
  # What resolve-scope reads back.
  assert_contains "$("$SCRIPTS/resolve-scope.sh" --repo local/sample 347)" '"number": 345'
}

test_a_send_whose_link_fails_warns_then_the_next_sweep_links_it() {
  setup_chats
  ticket 345
  ticket 346
  # 345 already has a parent, so the link fails like GitHub's.
  echo 99 >"$FAKE_GH_DIR/parent-345"
  local plan= err="$TEST_TMPDIR/send.err" st=0
  plan=$("$C" send 345 346 2>"$err") || st=$?
  assert_eq 0 "$st" "a failed link does not fail the send"
  assert_eq 347 "$plan"
  assert_contains "$(cat "$err")" "#345 could not be made a sub-issue of #347"
  assert_eq "[346]" "$(jq -c . "$FAKE_GH_DIR/sub_issues-347.json")"
  # The parent goes away; the next sweep links the message issue's missing sub-issue.
  rm "$FAKE_GH_DIR/parent-345"
  sweep >/dev/null
  assert_eq "[346,345]" "$(jq -c . "$FAKE_GH_DIR/sub_issues-347.json")"
}

test_send_refuses_a_ticket_already_in_a_run() {
  setup_chats
  ticket 345 in-run
  local st=0
  "$C" send 345 >"$TEST_TMPDIR/out" 2>&1 || st=$?
  assert_eq 6 "$st"
  assert_contains "$(cat "$TEST_TMPDIR/out")" "already in run"
}

test_the_run_chat_picks_up_a_sent_plan_on_its_next_sweep() {
  setup_chats
  ticket 345
  "$C" send 345 >/dev/null
  local out=
  out=$(sweep)
  assert_contains "$out" "## Plans waiting for Engineering"
  assert_contains "$out" "#346 (Plan: send #345 to engineering)"
  assert_contains "$out" "ACTION start-plan 346 approve-envelope"
}

test_the_decision_chat_refuses_to_triage_edit_or_relabel_an_in_run_ticket() {
  setup_chats
  ticket 1
  ticket 2 needs-triage
  "$C" guard 2
  "$C" label-run "$RUN_DIR"
  assert_contains "$(jq -r '.labels[].name' "$FAKE_GH_DIR/issue-1.json")" in-run
  # The run id is in a comment, once, even if the label step is repeated.
  "$C" label-run "$RUN_DIR"
  assert_eq 1 "$(grep -c "artisan-agent:run r1" "$FAKE_GH_DIR/comments-1.md")"
  local st=0 out=
  out=$("$C" guard 1 2>&1) || st=$?
  assert_eq 6 "$st"
  assert_contains "$out" "#1 is in run r1"
  assert_contains "$out" "doesn't triage, edit or relabel"
}

test_a_plan_approved_before_it_was_queued_starts_without_asking_again() {
  setup_chats
  ticket 345
  local plan= out=
  plan=$("$C" send 345)
  "$C" approve-envelope "$plan"
  "$C" approve-envelope "$plan"
  assert_eq 1 "$(grep -c "envelope-approved" "$FAKE_GH_DIR/comments-$plan.md")"
  out=$(sweep)
  assert_contains "$out" "ACTION start-plan $plan envelope-approved"
  case "$out" in *"approve-envelope"*) fail "asked for an approval already given" ;; esac
}

test_queued_plans_wait_for_the_lock_then_start_oldest_first() {
  setup_chats
  ticket 345
  ticket 346
  local a= b= out= holder=
  a=$("$C" send 345)
  b=$("$C" send 346)
  start_holder holder
  printf '%s\n' "$holder" >"$TEST_TMPDIR/.holder"
  ln -s "$holder" "$RUN_DIR/state.lock"
  out=$(sweep)
  assert_contains "$out" "queued behind the run lock"
  case "$out" in *"ACTION start-plan"*) fail "started a plan while the lock was held" ;; esac
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  out=$(sweep)
  assert_contains "$out" "ACTION start-plan $a approve-envelope"
  assert_contains "$out" "queued behind #$a"
  case "$out" in *"ACTION start-plan $b"*) fail "started the younger plan first" ;; esac
}

test_a_plan_blocked_by_an_open_plan_does_not_start() {
  setup_chats
  ticket 345
  ticket 346
  local a= b=
  a=$("$C" send 345)
  b=$("$C" send 346)
  echo "[$a]" >"$FAKE_GH_DIR/blocked_by-$b.json"
  # Only the earlier plan may start; the later one names its blocker.
  assert_contains "$(sweep)" "ACTION start-plan $a"
}

test_a_sweep_lists_open_gates_batched_by_job_and_role() {
  setup_chats
  gate_issue 20 "Slice gate: export (run r1)" "Engineering (QA)"
  gate_issue 21 "Slice gate: billing (run r2)" "Engineering (QA)"
  gate_issue 22 "Slice gate: design (run r2)" "Product"
  local out=
  out=$(sweep)
  assert_contains "$out" "| Role | Job | Gates | Waiting |"
  assert_contains "$out" "| Engineering (QA) | 13 Check a finished slice at a review gate | #20 (slice: export, run r1); #21 (slice: billing, run r2) | 2 |"
  assert_contains "$out" "| Product | 13 Check a finished slice at a review gate | #22 (slice: design, run r2) | 1 |"
  # A pair splitting the roles: each sees only their role's gates.
  out=$(sweep --role Product)
  assert_contains "$out" "#22 (slice: design, run r2)"
  case "$out" in *"#20 (slice"*) fail "the Product role saw an Engineering gate" ;; esac
  # Both chats see the same gates, from the tracker.
  assert_contains "$(sweep --chat decision)" "#20 (slice: export, run r1)"
  # And `gate.sh list` reads the tracker too, with no run folder at all.
  assert_contains "$("$SCRIPTS/gate.sh" list)" "#22 (slice: design, run r2)"
}

test_a_sweep_announces_a_guardrail_change_and_a_new_plugin_version_once() {
  setup_chats
  mkdir -p "$ARTISAN_PLUGIN_VERSIONS_DIR/$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
  local out=
  out=$(sweep)
  case "$out" in *"## Changes"*) fail "announced a change on the first sweep" ;; esac
  printf '{"id":"ind-1"}\n' >"$ARTISAN_HOME/guardrails.jsonl"
  git_quiet -C "$ARTISAN_HOME" add -A
  git_quiet -C "$ARTISAN_HOME" commit -m "tighten"
  mkdir -p "$ARTISAN_PLUGIN_VERSIONS_DIR/99.0.0"
  out=$(sweep)
  assert_contains "$out" "The individual guardrails changed"
  assert_contains "$out" "apply from the next wave"
  assert_contains "$out" "A new plugin version is installed: 99.0.0"
  out=$(sweep)
  case "$out" in *"## Changes"*) fail "announced the same change twice" ;; esac
}

test_a_gate_closed_on_github_is_announced_in_one_line_by_either_chat() {
  setup_chats
  jq -n '{number: 30, title: "Slice gate: export (run r1)", state: "closed", labels: [{name: "review-gate"}], body: "x"}' >"$FAKE_GH_DIR/issue-30.json"
  printf 'Gate #30 closed on GitHub: treated as approved; 3 undecided cards carried to the end gate\n\n<!-- artisan-agent:gate-closed-by-hand carried=3 -->' >"$FAKE_GH_DIR/comments-30.md"
  local out=
  out=$(sweep --chat decision)
  assert_contains "$out" "Gate #30 closed on GitHub: treated as approved; 3 undecided cards carried to the end gate"
  out=$(sweep --chat decision)
  case "$out" in *"Gate #30 closed"*) fail "announced twice" ;; esac
  # The Run chat keeps its own memory.
  assert_contains "$(sweep)" "Gate #30 closed on GitHub"
}

test_a_waiting_decision_notifies_only_when_the_terminal_is_idle_and_only_once() {
  setup_chats
  gate_issue 20 "Slice gate: export (run r1)" "Engineering (QA)"
  case "$(sweep)" in *"notify:"*) fail "notified while the Artisan was at the terminal" ;; esac
  assert_contains "$(sweep --idle)" "notify: Artisan Agent: 1 review gate(s) waiting"
  case "$(sweep --idle)" in *"notify:"*) fail "notified twice for the same gate" ;; esac
  gate_issue 21 "Slice gate: billing (run r1)" "Engineering (QA)"
  assert_contains "$(sweep --idle)" "notify: Artisan Agent: 2 review gate(s) waiting"
}

test_a_plan_waiting_for_its_envelope_notifies_when_idle() {
  setup_chats
  ticket 345
  "$C" send 345 >/dev/null
  assert_contains "$(sweep --idle)" "needs its run envelope approved"
}

test_the_decision_chat_never_reads_a_run_state_file() {
  setup_chats
  "$SCRIPTS/state.sh" decision "$RUN_DIR" <(echo '{"id":1,"kind":"exception","question":"q","status":"waiting"}') >/dev/null
  assert_contains "$(sweep)" "Run r1 has 1 decision(s) waiting"
  case "$(sweep --chat decision --idle)" in *"decision(s) waiting"*) fail "the Decision chat read the run's state file" ;; esac
}

test_an_orchestrators_unclean_exit_notifies_at_once_naming_its_cause() {
  setup_chats
  echo '{"kind":"orchestrator-exit","cause":"error_max_turns","wave":2,"tickets":["217"],"question":"q","options":["resume","retry","halt"]}' >"$TEST_TMPDIR/d.json"
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d.json" >/dev/null
  local out=""
  # At the terminal, not idle: still notified (#171).
  out=$(sweep)
  assert_contains "$out" "- Run r1: the orchestrator for wave 2 exited without finishing it (error_max_turns: #217)."
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 1: the orchestrator for wave 2 exited without finishing it (error_max_turns: #217). Answer: resume, retry or halt"
  case "$(sweep --idle)" in *"notify:"*) fail "notified twice for the same exit" ;; esac
}

test_each_waiting_run_decision_notifies_once_idle_or_not_naming_its_answer() {
  setup_chats
  echo '{"kind":"budget","question":"The run has spent $24 of its $25 budget. Raise it?\nmore detail","options":["raise","cut","stop"]}' >"$TEST_TMPDIR/d1.json"
  echo '{"kind":"usage","question":"Dispatch is parked: the 5-hour window is at its reserve (91% used). Resume after the reset (14:00), raise the ceiling, or stop?","options":["resume","raise","stop"]}' >"$TEST_TMPDIR/d2.json"
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d1.json" >/dev/null
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d2.json" >/dev/null
  local out=""
  # At the terminal, not idle: a run parked on the Artisan notifies at once (#701).
  out=$(sweep)
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 1: The run has spent \$24 of its \$25 budget. Raise it? Answer: raise, cut or stop"
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 2: Dispatch is parked: the 5-hour window is at its reserve (91% used). Resume after the reset (14:00), raise the ceiling, or stop? Answer: resume, raise or stop"
  [ "$(grep -c '^notify:' <<<"$out")" -eq 2 ] || fail "expected one notify: line per decision: $out"
  # A repeat sweep, idle or not, is quiet: once per park, not once per poll.
  case "$(sweep)" in *"notify:"*) fail "notified again on a repeat sweep" ;; esac
  case "$(sweep --idle)" in *"notify:"*) fail "notified again on an idle repeat sweep" ;; esac
  # A new park notifies for itself alone.
  echo '{"kind":"exception","ticket":"217","question":"#217 is out of attempts."}' >"$TEST_TMPDIR/d3.json"
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d3.json" >/dev/null
  out=$(sweep)
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 3: #217 is out of attempts. Answer: see wave.sh status"
  [ "$(grep -c '^notify:' <<<"$out")" -eq 1 ] || fail "notified for an old decision again: $out"
  # A decision with an empty question, or a tab in it, never silences the others.
  printf '%s\n' '{"kind":"end-gate","question":""}' >"$TEST_TMPDIR/d4.json"
  printf '%s\n' '{"kind":"exception","question":"a\tb","options":["retry"]}' >"$TEST_TMPDIR/d5.json"
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d4.json" >/dev/null
  "$SCRIPTS/state.sh" decision "$RUN_DIR" "$TEST_TMPDIR/d5.json" >/dev/null
  out=$(sweep)
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 4: end-gate. Answer: see wave.sh status"
  assert_contains "$out" "notify: Artisan Agent: run r1 needs decision 5: a b. Answer: retry"
}

triage_ticket() { # number title body [label...]
  local n=$1 title=$2 body=$3 labels='[{"name":"needs-triage"}]' l=
  shift 3
  for l in "$@"; do labels=$(jq -c --arg l "$l" '. + [{name: $l}]' <<<"$labels"); done
  jq -n --argjson n "$n" --arg t "$title" --arg b "$body" --argjson l "$labels" '{number: $n, title: $t, state: "open", labels: $l, body: $b}' >"$FAKE_GH_DIR/issue-$n.json"
}

test_a_new_needs_triage_ticket_is_in_the_decision_sweep_once() {
  setup_chats
  triage_ticket 50 "Add a thing" "body"
  local out=""
  out=$(sweep --chat decision)
  assert_contains "$out" "## Incoming for triage"
  assert_contains "$out" "- #50 Add a thing (filed by a person)"
  assert_contains "$out" "ACTION triage #50"
  case "$(sweep --chat decision)" in *"Incoming for triage"*) fail "announced #50 twice" ;; esac
}

test_a_finding_from_the_orchestrator_names_the_orchestrator_as_its_filer() {
  setup_chats
  triage_ticket 52 "Finding from orchestrator-w1: the merge gate timed out" "Found by orchestrator-w1. It blocks no ticket, so it was not relayed.

Needs triage before it can join any run."
  triage_ticket 53 "Finding from #9: a stale lock" "Found by the worker on #9 while building."
  local out=""
  out=$(sweep --chat decision)
  assert_contains "$out" "- #52 Finding from orchestrator-w1: the merge gate timed out (filed by orchestrator-w1 (a finding))"
  assert_contains "$out" "- #53 Finding from #9: a stale lock (filed by the worker of #9 (a finding))"
  case "$out" in *"timed out (filed by a person)"*) fail "the orchestrator's finding shows as filed by a person" ;; esac
}

test_a_spot_check_finding_names_the_verifier_as_its_filer() {
  setup_chats
  triage_ticket 54 "Finding from #9: the check passes by construction" "Found by the verifier of #9. It blocks no ticket.

Needs triage before it can join any run."
  local out=""
  out=$(sweep --chat decision)
  assert_contains "$out" "- #54 Finding from #9: the check passes by construction (filed by the verifier of #9 (a finding))"
  case "$out" in *"construction (filed by the worker of #9"*) fail "the spot-check finding shows as filed by the worker" ;; esac
}

test_open_decisions_and_worker_questions_come_before_other_incoming_tickets() {
  setup_chats
  triage_ticket 50 "Add a thing" "body"
  triage_ticket 51 "Open decision in #7: the export is incomplete" "> *Filed by the worker of #7: an open decision, not yet triaged.*

Raised at: worker, by the worker of #7 (run r9)."
  triage_ticket 52 "Question from #8: which format?" "> *Filed by a worker during a run: an agent-filed question, not yet triaged.*"
  local out="" l50="" l51="" l52=""
  out=$(sweep --chat decision)
  l50=$(printf '%s\n' "$out" | grep -n "^- #50 " | cut -d: -f1)
  l51=$(printf '%s\n' "$out" | grep -n "^- #51 " | cut -d: -f1)
  l52=$(printf '%s\n' "$out" | grep -n "^- #52 " | cut -d: -f1)
  [ "$l51" -lt "$l52" ] && [ "$l52" -lt "$l50" ] || fail "order was: 50 at $l50, 51 at $l51, 52 at $l52"
  assert_contains "$out" "(filed by the worker of #7, run r9)"
}

test_idle_notifies_once_per_open_decision_and_never_for_a_plain_ticket() {
  setup_chats
  triage_ticket 50 "Add a thing" "body"
  case "$(sweep --chat decision --idle)" in *"notify:"*) fail "notified for a plain ticket" ;; esac
  triage_ticket 51 "Open decision in #7: incomplete" "> *Filed by the worker of #7: an open decision, not yet triaged.*"
  assert_contains "$(sweep --chat decision --idle)" "notify: Artisan Agent: 1 open decision(s) or worker question(s) waiting for triage"
  case "$(sweep --chat decision --idle)" in *"notify:"*) fail "notified twice for #51" ;; esac
}

test_a_non_idle_sweep_does_not_use_up_the_open_decisions_notification() {
  setup_chats
  triage_ticket 51 "Open decision in #7: incomplete" "> *Filed by the worker of #7: an open decision, not yet triaged.*"
  case "$(sweep --chat decision)" in *"notify:"*) fail "notified at the terminal" ;; esac
  assert_contains "$(sweep --chat decision --idle)" "notify: Artisan Agent: 1 open decision(s)"
}

test_a_ticket_that_leaves_needs_triage_is_dropped_from_the_sweep_record() {
  setup_chats
  triage_ticket 50 "Add a thing" "body"
  triage_ticket 51 "Other" "body"
  sweep --chat decision >/dev/null
  assert_eq "[50,51]" "$(jq -c '.triage_announced' "$PROJECT/.artisan-agent/runs/.chat/decision.json")"
  triage_ticket 50 "Add a thing" "body" ready-for-agent
  jq 'del(.labels[] | select(.name == "needs-triage"))' "$FAKE_GH_DIR/issue-50.json" >"$TEST_TMPDIR/i.json" && mv "$TEST_TMPDIR/i.json" "$FAKE_GH_DIR/issue-50.json"
  sweep --chat decision >/dev/null
  assert_eq "[51]" "$(jq -c '.triage_announced' "$PROJECT/.artisan-agent/runs/.chat/decision.json")"
}

test_the_run_chat_sweep_has_no_incoming_section_and_keeps_no_triage_record() {
  setup_chats
  triage_ticket 51 "Open decision in #7: incomplete" "> *Filed by the worker of #7: an open decision, not yet triaged.*"
  local out=""
  out=$(sweep --idle)
  case "$out" in *"Incoming for triage"*|*"notify:"*|*"ACTION triage"*) fail "the Run chat swept triage" ;; esac
  assert_eq "null" "$(jq -c '.triage_announced' "$PROJECT/.artisan-agent/runs/.chat/run.json")"
}

test_two_chats_reference_lists_the_incoming_for_triage_section() {
  assert_contains "$(cat "$SCRIPTS/../references/two-chats.md")" "| Incoming for triage | Decision chat only |"
  assert_contains "$(cat "$SCRIPTS/../references/two-chats.md")" '`triage <issues>`'
  assert_contains "$(cat "$SCRIPTS/../references/two-chats.md")" "Waiting on you: triage the incoming queue"
}

test_due_follows_the_sweep_interval() {
  setup_chats
  ARTISAN_NOW=1000 "$C" due
  ARTISAN_NOW=1000 sweep >/dev/null
  assert_status 1 env ARTISAN_NOW=1200 "$C" due
  assert_status 0 env ARTISAN_NOW=1301 "$C" due
}

test_a_run_started_through_implement_plan_labels_every_ticket_once() {
  setup_chats
  ticket 1
  ticket 2
  "$C" label-run "$RUN_DIR"
  "$C" label-run "$RUN_DIR"
  for t in 1 2; do
    assert_contains "$(jq -r '.labels[].name' "$FAKE_GH_DIR/issue-$t.json")" in-run
    assert_eq 1 "$(grep -c "artisan-agent:run r1" "$FAKE_GH_DIR/comments-$t.md")"
  done
}

test_a_plan_started_at_once_records_no_envelope_approval() {
  # Nothing but approve-envelope writes the mark, and a started plan never calls it.
  setup_chats
  ticket 345
  local plan= out=
  plan=$("$C" send 345)
  assert_eq 0 "$(cat "$FAKE_GH_DIR"/comments-"$plan".md 2>/dev/null | grep -c "envelope-approved" || true)"
  out=$(sweep)
  assert_contains "$out" "ACTION start-plan $plan approve-envelope"
}

test_the_skills_name_each_call_inside_the_step_that_makes_it() {
  local ip= tp= step3= step6= step5=
  ip="$PLUGIN_ROOT/skills/implement-plan/SKILL.md"
  tp="$PLUGIN_ROOT/skills/to-plan/SKILL.md"
  step3=$(awk '/^### 3\./{f=1;next} /^### 4\./{f=0} f' "$ip")
  assert_contains "$step3" "chats.sh approve-envelope"
  assert_contains "$step3" "ACTION start-plan <issue> envelope-approved"
  assert_contains "$step3" "chats.sh label-run"
  assert_contains "$step3" "before the first wave launches"
  step5=$(awk '/^### 5\. Get approval/{f=1;next} /^### 6\./{f=0} f' "$tp")
  assert_contains "$step5" "chats.sh approve-envelope"
}

test_the_new_and_the_old_chat_names_sweep_the_same() {
  # --chat decision|run, and the names from before the rename (#235).
  setup_chats
  "$SCRIPTS/state.sh" decision "$RUN_DIR" <(echo '{"id":1,"kind":"exception","question":"q","status":"waiting"}') >/dev/null
  local out=""
  # The first sweep notifies for the decision (#701); later ones are alike.
  assert_contains "$(sweep --chat run)" "notify: Artisan Agent: run r1 needs decision 1"
  out=$(sweep --chat run)
  assert_contains "$out" "# Sweep (Run chat)"
  assert_contains "$out" "Run r1 has 1 decision(s) waiting"
  assert_eq "$out" "$(sweep --chat engineering)"
  assert_eq "$out" "$(sweep)"
  out=$(sweep --chat decision)
  assert_contains "$out" "# Sweep (Decision chat)"
  case "$out" in *"decision(s) waiting"*) fail "the Decision chat read the run's state file" ;; esac
  assert_eq "$out" "$(sweep --chat product)"
  # The old and the new name are one chat with one memory.
  ARTISAN_NOW=1000 sweep --chat decision >/dev/null
  assert_status 1 env ARTISAN_NOW=1200 "$C" due --chat product
  assert_eq 1000 "$(jq .last_sweep "$PROJECT/.artisan-agent/runs/.chat/decision.json")"
  [ "$(jq .last_sweep "$PROJECT/.artisan-agent/runs/.chat/run.json")" != 1000 ] || fail "the Decision chat's sweep wrote the Run chat's record"
  assert_status 2 "$C" due --chat triage
}

test_a_sweep_record_from_before_the_rename_is_still_read() {
  setup_chats
  gate_issue 20 "Slice gate: export (run r1)" "Engineering (QA)"
  local d="$PROJECT/.artisan-agent/runs/.chat"
  mkdir -p "$d"
  echo '{"last_sweep": 1000, "notified": ["gate-20"]}' >"$d/engineering.json"
  echo '{"last_sweep": 1000}' >"$d/product.json"
  assert_status 1 env ARTISAN_NOW=1200 "$C" due --chat run
  assert_status 1 env ARTISAN_NOW=1200 "$C" due --chat decision
  case "$(sweep --chat run --idle)" in *"notify:"*) fail "notified again for a gate the old record had notified" ;; esac
  # The record moves to the new name; nothing is left under the old one.
  assert_eq '["gate-20"]' "$(jq -c .notified "$d/run.json")"
  [ ! -e "$d/engineering.json" ] || fail "the old record was left beside the new one"
}
