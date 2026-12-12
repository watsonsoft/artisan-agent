# verify.sh and evidence.sh: a fresh verifier per returned ticket, its
# verdict in the evidence format, the evidence contract in the state file and
# on the ticket, and the wave digest. Built on wave.test.sh's run (fake
# `claude` scripted per role, fake `gh` over a folder tracker).

. "$TESTS_DIR/wave.test.sh"
# Only this file's tests run here; wave.test.sh's run in their own file.
for _f in $(declare -F | awk '$3 ~ /^test_/ && $3 !~ /^test_v_/ {print $3}'); do unset -f "$_f"; done
unset _f

# Ticket 1 dispatched, its worker done and swept: returned.
returned_ticket() {
  "$SCRIPTS/wave.sh" start "$RUN_DIR" >/dev/null
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.1.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  assert_eq returned "$(state_get '.tickets["1"].status')"
}

JUDGE_OUT= JUDGE_STATUS=
judge_verifier() { # verifier-attempt
  wait_for "$RUN_DIR/results/verify-1.$1.exit.json" 30
  JUDGE_STATUS=0
  JUDGE_OUT=$("$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 2>"$TEST_TMPDIR/judge.err") || JUDGE_STATUS=$?
}

test_v_the_verifier_is_a_fresh_session_in_its_own_checkout_of_the_commit() {
  setup_wave
  returned_ticket
  export FAKE_CLAUDE_ENV="$TEST_TMPDIR/verifier.env"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  local env= wt= commit=
  env=$(cat "$FAKE_CLAUDE_ENV")
  wt="$TEST_TMPDIR/project-wt/r1-verify-1.1"
  commit=$(git -C "$PROJECT" rev-parse agent/1)
  assert_contains "$env" "ARTISAN_ROLE=verifier"
  assert_contains "$env" "ARTISAN_WRITER_PID=" "no writer pid"
  case "$env" in *"ARTISAN_WRITER_PID=$CHAT"*) fail "the verifier inherited the writer pid" ;; esac
  assert_eq "$wt" "$(cat "$TEST_TMPDIR/project/.artisan-agent/runs/verifier-dirs")" "its own worktree, not the worker's"
  assert_eq "$commit" "$(state_get '.tickets["1"].verifications[0].commit')"
  [ ! -d "$wt" ] || fail "the verifier's worktree was left behind"
  # The prompt names the brief, the diff and the criteria verbatim, in order.
  local prompt=
  prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "skills/implement-plan/references/verifier.md"
  assert_contains "$prompt" "...$commit"
  assert_contains "$prompt" "  1. hello.txt exists
  2. It says hi"
  case "$prompt" in *"not a criterion"*) fail "a checkbox outside the criteria reached the verifier" ;; esac
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq 0 "$JUDGE_STATUS"
}

test_v_a_ticket_that_misses_a_criterion_is_not_merged() {
  setup_wave
  export VERIFIER_UNMET="It says hi"
  # One attempt, so the miss goes straight to the Artisan (retries: below).
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.attempts_per_ticket = 1'
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].failures[-1].reason')" "the verifier found 1 of 2 criteria unmet, first: It says hi"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)" "nothing merged"
  assert_eq open "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")"
  assert_eq exception "$(state_get '.decisions[0].kind')"
  assert_contains "$(state_get '.decisions[0].question')" "failed 1 attempts (last: the verifier found 1 of 2"
  # The worker claimed it; the verifier says otherwise, and both are kept.
  assert_eq "false true" "$(state_get '.tickets["1"].evidence.acceptance[1] | "\(.met) \(.claimed)"')"
  assert_eq "fail 1/2 blocked: It says hi" "$(cat "$TEST_TMPDIR/project/.artisan-agent/runs/verdicts")"
  assert_eq fail "$(jq -r '.tickets[0].verdict' "$RUN_DIR/results/orchestrator-w1.1.result.json")"
  # The failed work is on the audit trail too.
  assert_contains "$(cat "$FAKE_GH_DIR/comments-1.md")" "| It says hi | no | not in the diff |"
}

test_v_merge_refuses_work_without_a_passing_verdict() {
  setup_wave
  returned_ticket
  assert_status 13 "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1
  assert_eq returned "$(state_get '.tickets["1"].status')" "refusing is not blocking"
  assert_eq "$MAIN_HEAD" "$(git -C "$PROJECT" rev-parse run/r1)"
  # A pass for an earlier commit doesn't count either.
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].evidence.commit = "0000000"'
  assert_status 13 "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].evidence.commit = $c' --arg c "$(git -C "$PROJECT" rev-parse agent/1)"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null
  assert_eq merged "$(state_get '.tickets["1"].status')"
}

test_v_a_verdict_that_leaves_out_a_criterion_counts_it_unmet() {
  setup_wave
  returned_ticket
  # This verifier answers only the first criterion.
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'EOF'
jq -n '{verdict: "pass", acceptance: [{criterion: "HELLO.TXT  exists", met: true}]}' >"$ARTISAN_RESULT_FILE"
EOF
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq 6 "$JUDGE_STATUS"
  assert_eq "fail 1/2 retry: It says hi" "$JUDGE_OUT"
  assert_eq "hello.txt exists" "$(state_get '.tickets["1"].evidence.acceptance[0].criterion')" "the ticket's wording, not the verifier's"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[1].evidence.why')" "no verdict"
  assert_eq queued "$(state_get '.tickets["1"].status')" "a failed attempt, with one left"
}

test_v_a_verifier_that_fails_is_started_again_once_then_the_ticket_is_blocked() {
  setup_wave
  returned_ticket
  export VERIFIER_MODE=garbage
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq 14 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "error the verdict is not in the evidence format"
  assert_eq returned "$(state_get '.tickets["1"].status')"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 2
  assert_eq 6 "$JUDGE_STATUS"
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "the verifier failed 2 times"
  assert_eq 0 "$(state_get '.tickets["1"].failures | length')" "the worker's attempt is not used up"
  judge_verifier 2
  assert_eq 6 "$JUDGE_STATUS" "judging again says blocked, not start again"
}

test_v_a_classifier_error_does_not_record_an_error_verdict_or_start_a_second_verifier() {
  setup_wave
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/verify-1.1.exit.json" 30
  # Take the exit record away and empty the pid: the classifier can't read
  # the verifier's state, which must not look like a dead verifier.
  mv "$RUN_DIR/results/verify-1.1.exit.json" "$TEST_TMPDIR/exit.json"
  : >"$RUN_DIR/workers/verify-1.1/runner.pid"
  JUDGE_STATUS=0
  "$SCRIPTS/verify.sh" judge "$RUN_DIR" 1 >"$TEST_TMPDIR/judge.out" 2>"$TEST_TMPDIR/judge.err" || JUDGE_STATUS=$?
  assert_eq 1 "$JUDGE_STATUS" "an error, not exit 14 (verifier failed, start again)"
  assert_contains "$(cat "$TEST_TMPDIR/judge.err")" "could not classify"
  assert_eq 1 "$(state_get '.tickets["1"].verifications | length')" "no second verifier"
  assert_eq "null" "$(state_get '.tickets["1"].verifications[0].verdict')" "no error verdict"
  # Its pid never comes: start waits ARTISAN_VERIFIER_UP_SECONDS for it, then gives up (#169).
  local began=$SECONDS
  if ARTISAN_VERIFIER_UP_SECONDS=1 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null 2>&1; then fail "start launched another verifier over an unclassifiable one"; fi
  [ $((SECONDS - began)) -lt 5 ] || fail "start waited $((SECONDS - began))s for a pid, not the 1s set"
  assert_eq 1 "$(state_get '.tickets["1"].verifications | length')"
}

test_v_judging_twice_says_the_same_and_writes_nothing() {
  setup_wave
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  cp "$RUN_DIR/state.json" "$TEST_TMPDIR/before.json"
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  cmp -s "$TEST_TMPDIR/before.json" "$RUN_DIR/state.json" || fail "a second judge rewrote the state file"
  # Verified work is not verified again: starting again is a no-op.
  local pid=
  pid=$("$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>/dev/null)
  assert_eq "$(cat "$RUN_DIR/workers/verify-1.1/runner.pid")" "$pid" "the first verifier's pid"
  cmp -s "$TEST_TMPDIR/before.json" "$RUN_DIR/state.json" || fail "a second start rewrote the state file"
}

test_v_starting_a_verifier_twice_for_one_attempt_launches_one() {
  setup_wave
  returned_ticket
  export VERIFIER_SLEEP=2   # still running for the second call
  local first= second= third=
  first=$("$SCRIPTS/verify.sh" start "$RUN_DIR" 1)
  second=$("$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>/dev/null)
  assert_eq "$first" "$second" "the running verifier's pid, not a new one"
  judge_verifier 1
  third=$("$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>/dev/null)
  assert_eq "$first" "$third" "ended and judged pass: still that verifier"
  assert_eq 1 "$(state_get '.tickets["1"].verifications | length')"
  assert_eq 1 "$(state_get '[.events[] | select(.event == "verify")] | length')"
  [ ! -e "$RUN_DIR/workers/verify-1.2" ] || fail "a second verifier was launched"
}

test_v_two_starts_at_once_launch_one_verifier() {
  setup_wave
  returned_ticket
  local i= pids=
  for i in 1 2 3 4; do
    "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >"$TEST_TMPDIR/start.$i" 2>/dev/null &
    pids="$pids $!"
  done
  for i in $pids; do wait "$i" || fail "a concurrent start failed"; done
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq 1 "$(cat "$TEST_TMPDIR"/start.* | sort -u | wc -l | tr -d ' ')" "every call names the same verifier"
  assert_eq 1 "$(state_get '.tickets["1"].verifications | length')"
  [ ! -e "$RUN_DIR/workers/verify-1.2" ] || fail "a second verifier was launched"
}

test_v_a_start_that_fails_before_launching_does_not_wedge_the_attempt() {
  setup_wave
  returned_ticket
  # The first start dies before recording a verifier: its claim is cleared.
  mkdir -p "$TEST_TMPDIR/project-wt/r1-verify-1.1"
  assert_status 1 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1
  [ ! -e "$RUN_DIR/verify/claims/1.1" ] || fail "a failed start left its claim"
  rmdir "$TEST_TMPDIR/project-wt/r1-verify-1.1"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
}

test_v_a_claim_whose_start_was_killed_is_cleared() {
  setup_wave
  returned_ticket
  # A start killed (no trap ran) between claiming and recording.
  local dead=
  sh -c 'exit 0' & dead=$!; wait "$dead"
  mkdir -p "$RUN_DIR/verify/claims/1.1"
  echo "$dead" >"$RUN_DIR/verify/claims/1.1/pid"
  assert_status 8 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1
  [ ! -e "$RUN_DIR/verify/claims/1.1" ] || fail "the dead start's claim was kept"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq 1 "$(state_get '.tickets["1"].verifications | length')"
}

test_v_the_ticket_comment_is_the_contract_in_the_state_file() {
  setup_wave
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq closed "$(jq -r .state "$FAKE_GH_DIR/issue-1.json")"
  local comment=
  comment=$(cat "$FAKE_GH_DIR/comments-1.md")
  # Every criterion with its evidence, what the worker was unsure of, its
  # cost and the decisions it made alone.
  assert_contains "$comment" "the verifier says **pass**, 2 of 2 criteria met"
  assert_contains "$comment" "| hello.txt exists | yes | sh check.sh: suite ok |"
  assert_contains "$comment" "| It says hi | yes | sh check.sh: suite ok |"
  assert_contains "$comment" "- **Tests the worker ran:** \`sh check.sh\` → suite ok (the full suite runs at the merge gate)"
  assert_contains "$comment" "- Whether hi needs a newline"
  assert_contains "$comment" "| Which file? | hello.txt | HELLO | engineering taste | provisional |"
  assert_contains "$comment" "- **Cost:** \$0.02 (worker \$0.01, verifier \$0.01) against an estimate of \$0.25"
  assert_contains "$comment" "- **Diff:** 1 file changed, 1 insertion(+)"
  # The JSON in the comment is the state file's contract, exactly.
  printf '%s\n' "$comment" | awk '/^```json$/ {on = 1; next} /^```$/ {on = 0} on' >"$TEST_TMPDIR/posted.json"
  assert_eq "$(state_get '.tickets["1"].evidence' | jq -cS .)" "$(jq -cS . "$TEST_TMPDIR/posted.json")"
  for k in acceptance unsure decisions cost tests diff verdict; do
    assert_eq true "$(state_get ".tickets[\"1\"].evidence | has(\"$k\")")" "contract has $k"
  done
}

test_v_the_digest_names_each_ticket_in_a_few_lines() {
  setup_wave '["1","2"]'
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  "$SCRIPTS/wave.sh" status "$RUN_DIR" >/dev/null
  export WORKER_FILE=goodbye.txt
  "$SCRIPTS/wave.sh" launch "$RUN_DIR" >/dev/null
  wait_for "$RUN_DIR/results/orchestrator-w2.1.exit.json" 60
  "$SCRIPTS/wave.sh" status "$RUN_DIR" >/dev/null
  local d1= d2= all=
  d1=$("$SCRIPTS/evidence.sh" digest "$RUN_DIR" --wave 1)
  d2=$("$SCRIPTS/evidence.sh" digest "$RUN_DIR")
  all=$("$SCRIPTS/evidence.sh" digest "$RUN_DIR" --all)
  assert_contains "$d1" "| #1 (Add hello) | merged as "
  assert_contains "$d1" ", closed | 2/2 verified | 1 unsure, 1 decision | \$0.02 of \$0.25 |"
  case "$d1" in *"#2 (Add goodbye)"*) fail "wave 1's digest shows wave 2's ticket" ;; esac
  assert_contains "$d2" "Wave 2 of run r1: 1 ticket."
  assert_contains "$d2" "| #2 (Add goodbye) | merged as "
  assert_contains "$all" "#1 (Add hello)"
  assert_contains "$all" "#2 (Add goodbye)"
  # A few lines per ticket: a header, the table and one line of cost.
  [ "$(printf '%s\n' "$all" | wc -l)" -le 8 ] || fail "digest too long: $all"
}

test_v_the_digest_shows_a_blocked_ticket_and_why() {
  setup_wave
  export VERIFIER_UNMET="It says hi"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.attempts_per_ticket = 1'
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  local d=
  d=$("$SCRIPTS/evidence.sh" digest "$RUN_DIR")
  assert_contains "$d" "| #1 (Add hello) | blocked: the verifier found 1 of 2 criteria unmet, first: It says hi | 1/2 verified |"
  assert_contains "$d" "Blocked: #1, each with a decision waiting"
}

test_v_criteria_come_from_the_acceptance_section_or_every_checkbox() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  assert_eq '["A thing","B | pipes","still in"]' "$(printf '## Acceptance criteria\n- [ ] A thing\n- [x] B | pipes\n### Sub\n- [ ] still in\n## Spec\n- [ ] out' | python3 -I "$py" extract | jq -c .)"
  assert_eq '["one","two"]' "$(printf -- '- [ ] one\n* [X] two\n- plain' | python3 -I "$py" extract | jq -c .)"
}

BRIEF=$'> *This was generated by AI during triage.*\n\n## Agent Brief\n\n**Acceptance criteria:**\n- [ ] brief one\n- [ ] brief two\n'

test_v_ticket_criteria_fall_back_to_the_newest_agent_brief_comment_and_body_wins() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py" old=$'> *This was generated by AI during triage.*\n\n## Agent Brief\n- [ ] stale'
  # No checkboxes in the body: the newest triage comment with an Agent Brief heading.
  assert_eq '{"criteria":["brief one","brief two"],"source":"https://x/c2"}' "$(jq -nc --arg o "$old" --arg b "$BRIEF" \
    '{body: "no boxes", comments: [{body: $o, url: "https://x/c1"}, {body: "chatter - [ ] no", url: "https://x/c3"}, {body: $b, url: "https://x/c2"}]}' | python3 -I "$py" ticket | jq -c .)"
  # A comment without the disclaimer or without the heading is no brief.
  assert_eq '{"criteria":[],"source":null}' "$(jq -nc '{body: "", comments: [{body: "## Agent Brief\n- [ ] x"}, {body: "> *This was generated by AI during triage.*\n- [ ] y"}]}' | python3 -I "$py" ticket | jq -c .)"
  # The body's criteria win over the comment.
  assert_eq '{"criteria":["from body"],"source":"body"}' "$(jq -nc --arg b "$BRIEF" '{body: "- [ ] from body", comments: [{body: $b}]}' | python3 -I "$py" ticket | jq -c .)"
}

# #225: a hand-written triage brief, "## Agent brief (triage, <date>)" with no
# disclaimer line, is still a brief; its criteria are the ones under its
# **Acceptance criteria:** label.
DATED_BRIEF=$'## Agent brief (triage, 2026-11-14)\n\n**Summary:** x\n\n**Acceptance criteria:**\n- [ ] dated one\n- [ ] dated two\n\n**Hand checks:**\n- [ ] not a criterion\n'

test_v_ticket_criteria_read_a_dated_agent_brief_heading_without_the_disclaimer() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  assert_eq '{"criteria":["dated one","dated two"],"source":"https://x/c2"}' "$(jq -nc --arg b "$DATED_BRIEF" \
    '{body: "no boxes", comments: [{body: "chatter", url: "https://x/c1"}, {body: $b, url: "https://x/c2"}]}' | python3 -I "$py" ticket | jq -c .)"
  # Any case, any suffix in brackets, with the disclaimer too.
  assert_eq '["y"]' "$(jq -nc '{body: "", comments: [{body: "> *This was generated by AI during triage.*\n\n### AGENT BRIEF (rerun)\n- [ ] y"}]}' | python3 -I "$py" ticket | jq -c .criteria)"
  # The newest brief wins over an older one; the body still wins over both.
  assert_eq '["dated one","dated two"]' "$(jq -nc --arg b "$DATED_BRIEF" --arg o "$BRIEF" \
    '{body: "", comments: [{body: $o}, {body: $b}]}' | python3 -I "$py" ticket | jq -c .criteria)"
  assert_eq '{"criteria":["from body"],"source":"body"}' "$(jq -nc --arg b "$DATED_BRIEF" \
    '{body: "## Acceptance criteria\n- [ ] from body", comments: [{body: $b}]}' | python3 -I "$py" ticket | jq -c .)"
  # A heading that only starts with the words is no brief.
  assert_eq '[]' "$(jq -nc '{body: "", comments: [{body: "## Agent briefing notes\n- [ ] z"}]}' | python3 -I "$py" ticket | jq -c .criteria)"
}

test_v_verify_reads_a_dated_agent_brief_without_the_disclaimer() {
  setup_wave
  jq '.body = "## What\nno boxes here"' "$FAKE_GH_DIR/issue-1.json" >"$TEST_TMPDIR/i" && mv "$TEST_TMPDIR/i" "$FAKE_GH_DIR/issue-1.json"
  printf '%s' "$DATED_BRIEF" >"$FAKE_GH_DIR/comments-1.md"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  assert_eq '["dated one","dated two"]' "$(jq -c . "$RUN_DIR"/prompts/*.criteria.json)"
}

test_v_criteria_under_an_acceptance_criteria_label_stop_at_the_next_label() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  assert_eq '["a","b"]' "$(printf -- '- [ ] before\n**Acceptance criteria:**\n- [ ] a\n\n- [x] b\n**Out of scope:**\n- [ ] after\n' | python3 -I "$py" extract | jq -c .)"
  assert_eq '["a"]' "$(printf -- '**Acceptance criteria**\n- [ ] a\n## Notes\n- [ ] after\n' | python3 -I "$py" extract | jq -c .)"
}

test_v_verify_reads_a_comment_only_tickets_criteria_from_its_agent_brief() {
  setup_wave
  jq '.body = "## What\nno boxes here"' "$FAKE_GH_DIR/issue-1.json" >"$TEST_TMPDIR/i" && mv "$TEST_TMPDIR/i" "$FAKE_GH_DIR/issue-1.json"
  printf '%s' "$BRIEF" >"$FAKE_GH_DIR/comments-1.md"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  assert_eq '["brief one","brief two"]' "$(jq -c . "$RUN_DIR"/prompts/*.criteria.json)"
}

# #480: a ticket whose tracker body has no checkboxes is blocked with a
# decision naming the cause; the orchestrator has no reason to exit.
test_v_start_blocks_a_ticket_with_no_criteria_and_names_the_cause() {
  setup_wave
  jq '.body = "## What\n**Done when:** prose only"' "$FAKE_GH_DIR/issue-1.json" >"$TEST_TMPDIR/i" && mv "$TEST_TMPDIR/i" "$FAKE_GH_DIR/issue-1.json"
  returned_ticket
  assert_status 6 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1
  assert_eq blocked "$(state_get '.tickets["1"].status')"
  assert_contains "$(state_get '.tickets["1"].blocked_reason')" "no acceptance criteria on #1: add checkbox criteria to the ticket, then retry"
  assert_eq exception "$(state_get '.decisions[-1].kind')"
  assert_contains "$(state_get '.decisions[-1].question')" "no acceptance criteria on #1"
  assert_eq no-criteria "$(state_get '.decisions[-1].reason')"
  assert_eq 0 "$(state_get '[.tickets["1"].verifications // [] | .[]] | length')" "no verifier launched"
  assert_eq 1 "$(state_get '[.decisions[] | select(.reason == "no-criteria")] | length')"
}

test_v_align_matches_by_text_then_position_and_keeps_the_claim() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  echo '["A thing", "B thing"]' >c.json
  echo '{"acceptance": [{"criterion": "b  THING", "met": true, "evidence": {"diff": "b +1"}}, {"criterion": "other", "met": true}]}' >v.json
  echo '{"acceptance": [{"criterion": "A thing", "met": true}]}' >r.json
  # By text first; the counts agree, so "A thing" takes the entry in its position.
  assert_eq '[{"criterion":"A thing","met":true,"claimed":true},{"criterion":"B thing","met":true,"claimed":null}]' \
    "$(python3 -I "$py" align c.json v.json r.json | jq -c 'map(del(.evidence))')"
  # A verdict with fewer entries leaves the missing one unmet; a missing record is no claims.
  echo '{"acceptance": [{"criterion": "B thing", "met": true}]}' >v.json
  assert_eq 'false null' "$(python3 -I "$py" align c.json v.json missing.json | jq -r '.[0] | "\(.met) \(.claimed)"')"
}

test_v_paraphrased_claims_follow_position_only_when_the_counts_agree() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  echo '["A thing", "B thing"]' >c.json
  echo '{"acceptance": [{"criterion": "A thing", "met": true}, {"criterion": "B thing", "met": true}]}' >v.json
  echo '{"acceptance": [{"criterion": "the first, reworded", "met": true}, {"criterion": "the second, reworded", "met": false}]}' >r.json
  assert_eq "true false" "$(python3 -I "$py" align c.json v.json r.json | jq -r 'map(.claimed | tostring) | join(" ")')"
  # With the counts differing, a paraphrased claim stays null: no guessing.
  echo '{"acceptance": [{"criterion": "the first, reworded", "met": true}]}' >r.json
  assert_eq "null null" "$(python3 -I "$py" align c.json v.json r.json | jq -r 'map(.claimed | tostring) | join(" ")')"
  # Exact text still wins when the counts differ.
  echo '{"acceptance": [{"criterion": "b THING", "met": true}]}' >r.json
  assert_eq "null true" "$(python3 -I "$py" align c.json v.json r.json | jq -r 'map(.claimed | tostring) | join(" ")')"
}

test_v_a_ticket_the_verifier_fails_is_retried_by_a_fresh_worker_given_its_findings() {
  setup_wave
  returned_ticket
  export VERIFIER_UNMET="It says hi"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "6 fail 1/2 retry: It says hi" "$JUDGE_STATUS $JUDGE_OUT"
  assert_eq queued "$(state_get '.tickets["1"].status')"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-1.md")" "| It says hi | no | not in the diff |"
  # The retry: a fresh worker told what the verifier found.
  unset VERIFIER_UNMET
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  local prompt=
  prompt=$(cat "$RUN_DIR/prompts/1.2.md")
  assert_contains "$prompt" "The last attempt failed: the verifier found 1 of 2 criteria unmet, first: It says hi"
  assert_contains "$prompt" "- Unmet (verifier): It says hi (not in the diff)"
  # Judging again, with the retry under way, still says what happened.
  judge_verifier 1
  assert_eq "6 fail 1/2 retry: It says hi" "$JUDGE_STATUS $JUDGE_OUT"
  wait_for "$RUN_DIR/results/1.2.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  # Attempt 1's verdict doesn't let attempt 2 merge unverified.
  assert_status 13 "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 2
  assert_eq "0 pass 2/2" "$JUDGE_STATUS $JUDGE_OUT"
  assert_eq 2 "$(state_get '.tickets["1"].evidence.attempt')"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null
  assert_eq merged "$(state_get '.tickets["1"].status')"
}

test_v_the_orchestrator_brief_reads_verdicts_not_transcripts_or_diffs() {
  local brief="$PLUGIN_ROOT/skills/implement-plan/references/orchestrator.md"
  assert_contains "$(cat "$brief")" "verify.sh start"
  assert_contains "$(cat "$brief")" "verify.sh judge"
  ! grep -q 'git -C .* diff' "$brief" || fail "the orchestrator is told to read a diff itself"
  local v="$PLUGIN_ROOT/skills/implement-plan/references/verifier.md"
  [ -f "$v" ] || fail "no verifier brief"
  assert_contains "$(cat "$v")" "evidence-contract.md"
  assert_contains "$(cat "$PLUGIN_ROOT/skills/implement-plan/SKILL.md")" "evidence.sh digest"
}

# ------------------------------------------- the process claims (#453)
# The verifier fails an attempt whose record names another plugin version than
# the run's, or shows no tdd or code-review skill run. Red-first order is not
# checked.

RUN_PLUGIN_VERSION=0.15.0
process_verdict() { # runs a returned ticket through start and judge
  # A run whose wave started on RUN_PLUGIN_VERSION (the worker reads it from the state).
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.waves = [{wave: 1, plugin_version: "'"$RUN_PLUGIN_VERSION"'"}]'
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
}

test_v_a_record_from_another_plugin_version_fails_the_attempt_naming_both_versions() {
  setup_wave
  export WORKER_PLUGIN_VERSION=0.12.0
  process_verdict
  local run_version=$RUN_PLUGIN_VERSION
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "fail 2/2 retry:"
  assert_contains "$JUDGE_OUT" "0.12.0"
  assert_contains "$JUDGE_OUT" "$run_version"
  assert_eq fail "$(state_get '.tickets["1"].evidence.verdict')"
  assert_contains "$(state_get '.tickets["1"].failures[-1].reason')" "plugin version 0.12.0"
  assert_contains "$(state_get '.tickets["1"].failures[-1].reason')" "$run_version"
}

test_v_the_retry_note_names_a_process_failure_beside_an_unmet_criterion() {
  setup_wave
  export WORKER_PLUGIN_VERSION=0.12.0 VERIFIER_UNMET="It says hi"
  process_verdict
  assert_eq 6 "$JUDGE_STATUS"
  local reason=
  reason=$(state_get '.tickets["1"].failures[-1].reason')
  assert_contains "$reason" "1 of 2 criteria unmet, first: It says hi"
  assert_contains "$reason" "plugin version 0.12.0, the run's is $RUN_PLUGIN_VERSION"
}

test_v_a_record_with_no_plugin_version_fails_the_attempt() {
  setup_wave
  export WORKER_PLUGIN_VERSION=""
  process_verdict
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "no plugin version"
}

test_v_a_record_with_no_tdd_invocation_fails_the_attempt() {
  setup_wave
  export WORKER_SKILLS="mattpocock-skills:code-review"
  process_verdict
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "mattpocock-skills:tdd"
  assert_eq fail "$(state_get '.tickets["1"].evidence.verdict')"
}

test_v_a_record_with_no_review_invocation_fails_the_attempt() {
  setup_wave
  export WORKER_SKILLS="mattpocock-skills:tdd code-review"
  process_verdict
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "mattpocock-skills:code-review"
}

test_v_a_record_with_no_skills_fails_the_attempt() {
  setup_wave
  export WORKER_SKILLS=none
  process_verdict
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$JUDGE_OUT" "mattpocock-skills:tdd"
}

test_v_a_complete_record_passes_the_process_checks() {
  setup_wave
  process_verdict
  assert_eq 0 "$JUDGE_STATUS"
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq "[]" "$(state_get '.tickets["1"].evidence.process_failures')"
}

# ------------------------------------------------ the recorded checks (#98)

# record_checks: the project records `sh check.sh` (fails when BROKEN exists)
# in CODING_STANDARDS.md `## Checks`, as setup writes it, before the run starts.
record_checks() {
  printf '# Coding standards\n\n## Checks\n\n- `sh check.sh`: proven to fail on 2026-11-01, breaking: created BROKEN\n' \
    >"$PROJECT/CODING_STANDARDS.md"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "checks"
}

# A verifier that runs the command its prompt gives ("    $ ..."), with
# VERIFIER_FOUND after -- when set, then answers like the default one, citing
# `sh check.sh` on the criteria VERIFIER_CITES names (default: every one).
write_checking_verifier() {
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'EOF2'
set -e
key=$(basename "$ARTISAN_RESULT_FILE" .result.json)
cmd=$(sed -n 's/^    \$ //p' "$ARTISAN_RUN_DIR/prompts/$key.md")
if [ -n "${VERIFIER_FOUND:-}" ]; then eval "$cmd"' -- "$VERIFIER_FOUND"' >/dev/null || true
else eval "$cmd" >/dev/null || true; fi
jq --arg cites "${VERIFIER_CITES:-}" '{verdict: "pass", acceptance: [.[] | {criterion: ., met: true,
    evidence: (if $cites == "" or . == $cites then {checks: [{command: "sh check.sh", result: "suite ok"}]} else {diff: "hello.txt +1 -0"} end)}],
  unsure: [], notes: "checked by behaviour"}' "$ARTISAN_RUN_DIR/prompts/$key.criteria.json" >"$ARTISAN_RESULT_FILE"
EOF2
}

test_v_with_checks_recorded_the_verifier_runs_exactly_them_and_the_evidence_shows_them() {
  setup_wave
  record_checks
  write_checking_verifier
  # The worker's branch rewrites the standards: the checks still come from the run.
  export WORKER_FILE=CODING_STANDARDS.md
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  local prompt=
  prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "The recorded checks ("
  assert_contains "$prompt" '    - `sh check.sh`'
  assert_contains "$prompt" "scripts/checks.sh run --file"
  assert_eq true "$(state_get '.tickets["1"].evidence.checks.recorded')"
  assert_eq "sh check.sh:true" "$(state_get '.tickets["1"].evidence.checks.results | map("\(.command):\(.passed)") | join(" ")')"
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" \
    '- **Checks:** the recorded checks, run by the verifier: `sh check.sh` passed (suite ok)'
}

test_v_a_recorded_check_seeded_red_makes_the_criteria_that_cite_it_unmet() {
  setup_wave
  record_checks
  write_checking_verifier
  export WORKER_FILE=BROKEN VERIFIER_CITES="It says hi"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq 6 "$JUDGE_STATUS"
  assert_eq "fail 1/2 retry: It says hi" "$JUDGE_OUT"
  assert_eq "true false" "$(state_get '[.tickets["1"].evidence.acceptance[].met] | map(tostring) | join(" ")')"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[1].evidence.why')" 'recorded check `sh check.sh` is red'
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" '`sh check.sh` **red**'
}

test_v_a_red_recorded_check_no_criterion_cites_leaves_none_met() {
  setup_wave
  record_checks
  write_checking_verifier
  export WORKER_FILE=BROKEN VERIFIER_CITES="nothing cites it"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "fail 0/2 retry: hello.txt exists" "$JUDGE_OUT"
}

test_v_a_verifier_that_skips_the_recorded_checks_has_failed() {
  setup_wave
  record_checks
  returned_ticket   # the default verifier runs no checks
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq 14 "$JUDGE_STATUS"
  assert_eq "error the verifier did not run the recorded checks" "$JUDGE_OUT"
}

test_v_with_no_checks_recorded_the_verifier_falls_back_and_says_what_it_found() {
  setup_wave
  write_checking_verifier
  export VERIFIER_FOUND="sh check.sh"
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" "No recorded checks (no CODING_STANDARDS.md)"
  assert_eq 'no recorded checks (no CODING_STANDARDS.md): found `sh check.sh`' "$(state_get '.tickets["1"].evidence.checks.fallback')"
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" \
    '- **Checks:** no recorded checks (no CODING_STANDARDS.md): found `sh check.sh`: `sh check.sh` passed'
}

test_v_a_verifier_that_reports_no_fallback_is_still_named_as_one() {
  setup_wave
  returned_ticket   # no checks recorded, and the default verifier runs none
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq 'no recorded checks (no CODING_STANDARDS.md): the verifier ran none it found' "$(state_get '.tickets["1"].evidence.checks.fallback')"
}

test_v_the_contract_flags_a_worker_that_listed_other_checks_than_the_recorded_ones() {
  setup_wave
  record_checks
  write_checking_verifier
  # The default worker's record lists no checks at all.
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq false "$(state_get '.tickets["1"].evidence.checks.worker_matches')"
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" "**The worker's evidence listed other checks:**"
}

test_v_results_that_are_not_exactly_the_recorded_checks_are_not_a_run_of_them() {
  setup_wave
  record_checks
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'EOF2'
key=$(basename "$ARTISAN_RESULT_FILE" .result.json)
mkdir -p "$ARTISAN_RUN_DIR/verify/checks"
echo '{"recorded": true, "results": [{"command": "true", "passed": true, "result": ""}]}' >"$ARTISAN_RUN_DIR/verify/checks/1.1.json"
jq '{verdict: "pass", acceptance: [.[] | {criterion: ., met: true}]}' "$ARTISAN_RUN_DIR/prompts/$key.criteria.json" >"$ARTISAN_RESULT_FILE"
EOF2
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "error the verifier did not run the recorded checks" "$JUDGE_OUT"
}

# ------------------------------------------- guardrail-fired (#122)

test_v_an_unmet_criterion_naming_a_guardrail_logs_guardrail_fired() {
  setup_wave
  export VERIFIER_UNMET="It says hi" VERIFIER_GUARDRAIL="greeting-tone"
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.attempts_per_ticket = 1'
  start_and_launch
  wait_for "$ORCH_EXIT" 60
  assert_eq '[{"guardrail":"greeting-tone","ticket":"1","criterion":"It says hi","by":"verifier"}]' \
    "$(state_get '[.events[] | select(.event == "guardrail-fired") | {guardrail, ticket, criterion, by}]' | jq -c .)"
  assert_eq greeting-tone "$(state_get '.tickets["1"].evidence.acceptance[1].guardrail')"
}

test_v_align_keeps_a_guardrail_only_on_an_unmet_criterion() {
  local py="$PLUGIN_ROOT/scripts/lib/criteria.py"
  echo '["A thing", "B thing"]' >c.json
  echo '{"acceptance": [{"criterion": "A thing", "met": true, "guardrail": "g1"}, {"criterion": "B thing", "met": false, "guardrail": "g2"}]}' >v.json
  assert_eq '[null,"g2"]' "$(python3 -I "$py" align c.json v.json missing.json | jq -c 'map(.guardrail)')"
}

test_v_a_bad_verifier_up_wait_is_a_usage_error() {
  setup_wave
  returned_ticket
  local status=0 out=
  out=$(ARTISAN_VERIFIER_UP_SECONDS=soon "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>&1) || status=$?
  assert_eq 2 "$status" "a bad ARTISAN_VERIFIER_UP_SECONDS: $out"
  assert_contains "$out" "ARTISAN_VERIFIER_UP_SECONDS"
  # A leading zero is whole seconds, not octal: 08 launches as 8 would.
  status=0
  out=$(ARTISAN_VERIFIER_UP_SECONDS=08 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>&1) || status=$?
  assert_eq 0 "$status" "ARTISAN_VERIFIER_UP_SECONDS=08: $out"
}

# Open decisions a verifier names (#230; references/open-decisions.md): the
# verdict is judged as without them, and the sweep files each one split,
# raised by the verifier, once, never blocking the ticket.
OPEN_HARM="The Export button offers PDF, and nothing can render a PDF yet"

# A verifier that meets every criterion but VERIFIER_UNMET and names one
# open decision, plus one with a blank harm that can't be filed.
write_open_decision_verifier() {
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'SCRIPT'
key=$(basename "$ARTISAN_RESULT_FILE" .result.json)
jq --arg unmet "${VERIFIER_UNMET:-}" '{verdict: "pass",
  acceptance: [.[] | {criterion: ., met: (. != $unmet), evidence: {why: "checked by behaviour"}}],
  open_decisions: [
    {case: "incomplete", harm: "The Export button offers PDF, and nothing can render a PDF yet",
     recommendation: "Hide the PDF option until the renderer lands"},
    {case: "invented", harm: "  ", recommendation: "Ask the Decision chat"}]}' \
  "$ARTISAN_RUN_DIR/prompts/$key.criteria.json" >"$ARTISAN_RESULT_FILE"
SCRIPT
}

issue_count() { ls "$FAKE_GH_DIR" | grep -c '^issue-' || true; }
verifier_open_decision_events() {
  state_get '[.events[] | select(.event == "guardrail-fired" and .guardrail == "open-decision")]'
}

test_v_an_open_decision_in_a_verdict_leaves_a_pass_a_pass() {
  setup_wave
  returned_ticket
  write_open_decision_verifier
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT" "the same line as without it"
  assert_eq 0 "$JUDGE_STATUS"
  assert_eq returned "$(state_get '.tickets["1"].status')"
  assert_eq "incomplete|$OPEN_HARM|Hide the PDF option until the renderer lands" \
    "$(state_get '.tickets["1"].evidence.verifier.open_decisions[] | "\(.case)|\(.harm)|\(.recommendation)"')"
  assert_eq "1 null" "$(state_get '.tickets["1"].verifications[0].open_decisions | "\(length) \(.[0].question)"')" \
    "kept on the verification, not filed yet"
  assert_contains "$(state_get '.tickets["1"].evidence.verifier.unsure[]')" "not filed: no harm given"
  assert_eq 2 "$(issue_count)" "judge files nothing"
}

test_v_an_open_decision_in_a_verdict_leaves_a_fail_a_fail() {
  setup_wave
  returned_ticket
  write_open_decision_verifier
  export VERIFIER_UNMET="It says hi"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "fail 1/2 retry: It says hi" "$JUDGE_OUT" "the same line as without it"
  assert_eq 6 "$JUDGE_STATUS"
  assert_eq queued "$(state_get '.tickets["1"].status')" "a failed attempt, with one left"
  assert_eq 1 "$(state_get '.tickets["1"].failures | length')"
}

test_v_the_sweep_files_a_verdicts_open_decision_split_raised_by_the_verifier_once() {
  setup_wave
  returned_ticket
  write_open_decision_verifier
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  "$SCRIPTS/sweep.sh" "$RUN_DIR" 2>"$TEST_TMPDIR/sweep.err"
  "$SCRIPTS/sweep.sh" "$RUN_DIR" 2>>"$TEST_TMPDIR/sweep.err"
  assert_eq 3 "$(issue_count)" "one ticket, filed once"
  local body=
  body=$(jq -r .body "$FAKE_GH_DIR/issue-3.json")
  assert_eq '["needs-triage"]' "$(jq -c '[.labels[] | if type == "object" then .name else . end]' "$FAKE_GH_DIR/issue-3.json")"
  assert_contains "$body" "Raised at: verifier, by the verifier of #1 (run r1)."
  assert_contains "$body" "$OPEN_HARM"
  assert_contains "$body" "Hide the PDF option until the renderer lands"
  assert_contains "$body" "this open decision was split off"
  assert_eq 3 "$(state_get '.tickets["1"].verifications[0].open_decisions[0].question')"
  assert_eq "1 verifier incomplete 3" \
    "$(verifier_open_decision_events | jq -r 'length as $n | .[0] | "\($n) \(.raised_by) \(.case) \(.question)"')"
  assert_contains "$(cat "$TEST_TMPDIR/sweep.err")" "filed as #3, split"
}

test_v_a_ticket_whose_verdict_names_an_open_decision_is_never_blocked_by_it() {
  setup_wave
  returned_ticket
  write_open_decision_verifier
  export VERIFIER_UNMET="It says hi"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  "$SCRIPTS/sweep.sh" "$RUN_DIR" 2>/dev/null
  assert_eq queued "$(state_get '.tickets["1"].status')" "a retry, not blocked"
  [ ! -f "$FAKE_GH_DIR/blocked_by-1.json" ] || assert_eq '[]' "$(cat "$FAKE_GH_DIR/blocked_by-1.json")"
  assert_eq 0 "$(state_get '[.decisions[] | select(.kind == "question")] | length')"
  # Its next attempt passes; that verifier names the same open decision, and
  # it is not filed again. The ticket merges.
  unset VERIFIER_UNMET
  "$SCRIPTS/wave.sh" dispatch "$RUN_DIR" 1 >/dev/null
  wait_for "$RUN_DIR/results/1.2.exit.json" 30
  "$SCRIPTS/sweep.sh" "$RUN_DIR" 2>/dev/null
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 2
  assert_eq "pass 2/2" "$JUDGE_OUT"
  "$SCRIPTS/sweep.sh" "$RUN_DIR" 2>/dev/null
  assert_eq 3 "$(issue_count)" "the same open decision is filed once"
  assert_eq "3 3" "$(state_get '[.tickets["1"].verifications[].open_decisions[0].question] | join(" ")')"
  "$SCRIPTS/wave.sh" merge "$RUN_DIR" 1 >/dev/null
  assert_eq merged "$(state_get '.tickets["1"].status')"
  [ ! -f "$FAKE_GH_DIR/blocked_by-1.json" ] || assert_eq '[]' "$(cat "$FAKE_GH_DIR/blocked_by-1.json")"
}

test_v_the_verifier_brief_and_the_orchestrator_reference_cite_criterion_8s_reference() {
  local doc=
  for doc in skills/implement-plan/references/verifier.md skills/implement-plan/references/orchestrator.md; do
    assert_contains "$(cat "$PLUGIN_ROOT/$doc")" '${CLAUDE_PLUGIN_ROOT}/references/open-decisions.md' "$doc"
  done
  assert_contains "$(cat "$PLUGIN_ROOT/skills/implement-plan/references/verifier.md")" '"open_decisions"'
}

# --- #347: the verifier's deadline is the recorded checks' measured time plus
# room for the criteria, not a fixed 30 minutes.

# vd_standards file cmd...: a standards file recording each cmd.
vd_standards() {
  local f=$1; shift
  { printf '# Coding standards\n\n## Checks\n\n'
    for c in "$@"; do printf -- '- `%s`: proven to fail on 2026-11-01, breaking: x\n' "$c"; done; } >"$f"
}
# vd_history runs-dir run command seconds: an earlier verifier's checks output.
vd_history() {
  mkdir -p "$1/$2/verify/checks"
  jq -n --arg c "$3" --argjson s "$4" '{recorded: true, results: [{command: $c, passed: true, exit_code: 0, result: "ok", seconds: $s}]}' \
    >"$1/$2/verify/checks/1.$RANDOM.json"
}
vd() { "$SCRIPTS/verifier-deadline.sh" "$@"; }

test_v_the_deadline_is_the_measured_check_time_plus_the_criteria_allowance() {
  local s="$TEST_TMPDIR/vd.md" h="$TEST_TMPDIR/vdruns" out=
  vd_standards "$s" "sh suite.sh"
  vd_history "$h" r1 "sh suite.sh" 300
  vd_history "$h" r2 "sh suite.sh" 420
  out=$(vd --file "$s" --history "$h" --criteria 8)
  # Slowest measured run (420) + 8 criteria x 180 s (above the 900 s floor).
  assert_eq measured "$(jq -r .source <<<"$out")"
  assert_eq 420 "$(jq -r .measured_seconds <<<"$out")"
  assert_eq 1440 "$(jq -r .allowance_seconds <<<"$out")"
  assert_eq 1860 "$(jq -r .deadline_seconds <<<"$out")"
  assert_eq 2 "$(jq -r .runs <<<"$out")"
}

test_v_the_criteria_allowance_has_a_floor() {
  local s="$TEST_TMPDIR/vd.md" h="$TEST_TMPDIR/vdruns" out=
  vd_standards "$s" "sh suite.sh"
  vd_history "$h" r1 "sh suite.sh" 100
  out=$(vd --file "$s" --history "$h" --criteria 2)
  assert_eq 900 "$(jq -r .allowance_seconds <<<"$out")"
  assert_eq 1000 "$(jq -r .deadline_seconds <<<"$out")"
}

test_v_without_history_the_deadline_is_the_fixed_thirty_minutes_and_says_so() {
  local s="$TEST_TMPDIR/vd.md" out=
  vd_standards "$s" "sh suite.sh"
  out=$(vd --file "$s" --history "$TEST_TMPDIR/none" --criteria 20)
  assert_eq default "$(jq -r .source <<<"$out")"
  assert_eq 1800 "$(jq -r .deadline_seconds <<<"$out")"
  assert_contains "$(jq -r .note <<<"$out")" "no measured time for sh suite.sh"
  # A check with no measured time among measured ones is the same: fixed.
  vd_standards "$s" "sh suite.sh" "sh lint.sh"
  vd_history "$TEST_TMPDIR/vdruns" r1 "sh suite.sh" 300
  out=$(vd --file "$s" --history "$TEST_TMPDIR/vdruns" --criteria 3)
  assert_eq default "$(jq -r .source <<<"$out")"
  assert_eq 1800 "$(jq -r .deadline_seconds <<<"$out")"
}

test_v_a_suite_the_verifier_leaves_to_the_merge_gate_adds_no_time() {
  local s="$TEST_TMPDIR/vd.md" h="$TEST_TMPDIR/vdruns" out=
  vd_standards "$s" "sh suite.sh" "sh lint.sh"
  vd_history "$h" r1 "sh suite.sh" 600
  vd_history "$h" r1 "sh lint.sh" 20
  out=$(vd --file "$s" --history "$h" --criteria 1 --leave "sh suite.sh")
  assert_eq 20 "$(jq -r .measured_seconds <<<"$out")"
  out=$(vd --file "$s" --history "$h" --criteria 1)
  assert_eq 620 "$(jq -r .measured_seconds <<<"$out")"
}

test_v_start_gives_the_verifier_the_measured_deadline_and_the_no_full_suite_rule() {
  setup_wave
  record_checks
  write_checking_verifier
  returned_ticket
  # An earlier run measured the recorded check at 700 s; this ticket has 2 criteria.
  vd_history "$(dirname "$RUN_DIR")" earlier "sh check.sh" 700
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>"$TEST_TMPDIR/start.err" >/dev/null
  judge_verifier 1
  assert_eq $((700 + 900)) "$(jq -r .deadline_seconds "$RUN_DIR/results/verify-1.1.exit.json")"
  assert_contains "$(cat "$TEST_TMPDIR/start.err")" "verifier deadline 1600 s, measured"
  local prompt=
  prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "Your deadline is 27 minutes"
  assert_contains "$prompt" "Never rerun the full suite by hand"
}

test_v_start_without_history_keeps_the_fixed_deadline() {
  setup_wave
  record_checks
  write_checking_verifier
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>"$TEST_TMPDIR/start.err" >/dev/null
  judge_verifier 1
  assert_eq 1800 "$(jq -r .deadline_seconds "$RUN_DIR/results/verify-1.1.exit.json")"
  assert_contains "$(cat "$TEST_TMPDIR/start.err")" "default:"
}

test_v_a_plans_own_verifier_minutes_still_set_the_deadline() {
  setup_wave
  record_checks
  write_checking_verifier
  returned_ticket
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.verifier.minutes = 3' >/dev/null
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 2>"$TEST_TMPDIR/start.err" >/dev/null
  judge_verifier 1
  assert_eq 360 "$(jq -r .deadline_seconds "$RUN_DIR/results/verify-1.1.exit.json")"
}

test_v_checks_run_records_how_long_each_check_took() {
  local s="$TEST_TMPDIR/vd.md" out=
  vd_standards "$s" "sleep 2"
  out=$("$SCRIPTS/checks.sh" run --file "$s" --in "$TEST_TMPDIR")
  [ "$(jq -r '.results[0].seconds' <<<"$out")" -ge 1 ] || fail "no seconds recorded: $out"
}

# #269: the verifier compares the integration commit the worker last merged
# with the integration tip it saw, and notes a stale one.
test_v_the_verifier_notes_a_worker_whose_integration_commit_is_behind_the_tip() {
  setup_wave
  returned_ticket
  local iwt= tip= base=
  base=$(git -C "$PROJECT" rev-parse run/r1)
  iwt=$(state_get '.integration.worktree')
  echo sibling >"$iwt/sibling.txt"
  git_quiet -C "$iwt" add -A
  git_quiet -C "$iwt" commit -m "a sibling lands"
  tip=$(git -C "$PROJECT" rev-parse run/r1)
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT" "a stale commit is noted, not failed"
  assert_eq "$tip $base false 1" "$(state_get '.tickets["1"].evidence.integration | "\(.tip) \(.merged) \(.current) \(.behind)"')"
  assert_contains "$(state_get '.tickets["1"].evidence.integration.note')" "1 commit(s) behind the tip ${tip:0:7}"
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" "- **Integration:** The worker last merged run/r1"
}

test_v_a_worker_that_merged_the_integration_tip_is_current() {
  setup_wave
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "true 0 null" "$(state_get '.tickets["1"].evidence.integration | "\(.current) \(.behind) \(.note)"')"
}

# An urgent ticket branches from main and merges main before hand-in, so the
# verifier compares it with main's tip, not the integration branch's (#269).
test_v_an_urgent_tickets_integration_commit_is_compared_with_main() {
  setup_wave
  returned_ticket
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["1"].urgent = true'
  local iwt=
  iwt=$(state_get '.integration.worktree')
  echo sibling >"$iwt/sibling.txt"
  git_quiet -C "$iwt" add -A
  git_quiet -C "$iwt" commit -m "a sibling lands"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "$(git -C "$PROJECT" symbolic-ref --short HEAD) true" "$(state_get '.tickets["1"].evidence.integration | "\(.branch) \(.current)"')"
}

# ------------------------------------- the ledger and the spot check (#547)

# two_checks: the project records two checks. Each notes that it ran in
# $TEST_TMPDIR/ran, and both are red once $TEST_TMPDIR/red exists, which
# changes nothing in the tree (so the ledger can disagree with a rerun).
two_checks() {
  printf '# Coding standards\n\n## Checks\n\n' >"$PROJECT/CODING_STANDARDS.md"
  local n=
  for n in one two; do
    printf -- '- `echo %s >>%s/ran; [ ! -e %s/red ] && echo "%s ok"`: proven to fail on 2026-11-01, breaking: made it red\n' \
      "$n" "$TEST_TMPDIR" "$TEST_TMPDIR" "$n" >>"$PROJECT/CODING_STANDARDS.md"
  done
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "two checks"
}

# hand_in ref writer ledger: run the recorded checks on a clean checkout of
# ref, as the session whose result file is <writer>.result.json would.
hand_in() {
  local wt="$TEST_TMPDIR/hand-in-$2"
  git_quiet -C "$PROJECT" worktree add --detach "$wt" "$1"
  ARTISAN_RESULT_FILE="$TEST_TMPDIR/$2.result.json" "$SCRIPTS/checks.sh" run --dir "$wt" --in "$wt" --ledger "$3" >/dev/null
  : >"$TEST_TMPDIR/ran"
}

ran() { tr '\n' ' ' <"$TEST_TMPDIR/ran" | sed 's/ $//'; }

test_v_a_covering_ledger_leaves_the_verifier_one_check_to_run() {
  setup_wave
  two_checks
  write_checking_verifier
  returned_ticket
  hand_in agent/1 1.1 "$RUN_DIR/ledger"
  ARTISAN_SPOT_SEED=1 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  case "$(ran)" in one | two) ;; *) fail "not exactly one check ran: $(ran)" ;; esac
  assert_eq "true true" "$(state_get '[.tickets["1"].evidence.checks.results[].passed] | map(tostring) | join(" ")')"
  assert_eq 1 "$(state_get '[.tickets["1"].evidence.checks.results[] | select(.reused == true)] | length')"
  assert_eq "true 1" "$(state_get '.tickets["1"].evidence.checks.spot_check | "\(.agreed) \(.seed)"')"
  assert_contains "$("$SCRIPTS/evidence.sh" comment "$RUN_DIR" 1)" "from the results ledger"
}

test_v_the_spot_check_is_random_and_a_seed_pins_it() {
  make_project
  two_checks
  hand_in HEAD 1.1 "$TEST_TMPDIR/ledger"
  local wt="$TEST_TMPDIR/hand-in-1.1" seed= first= again= seen=
  for seed in 1 2 3 4 5 6 7 8; do
    : >"$TEST_TMPDIR/ran"
    ARTISAN_SPOT_SEED=$seed "$SCRIPTS/checks.sh" run --reuse --dir "$wt" --in "$wt" --ledger "$TEST_TMPDIR/ledger" >/dev/null
    first=$(ran)
    : >"$TEST_TMPDIR/ran"
    ARTISAN_SPOT_SEED=$seed "$SCRIPTS/checks.sh" run --reuse --dir "$wt" --in "$wt" --ledger "$TEST_TMPDIR/ledger" >/dev/null
    again=$(ran)
    assert_eq "$first" "$again" "seed $seed picked two different checks"
    seen="$seen$first
"
  done
  assert_eq "one two" "$(printf '%s' "$seen" | sort -u | tr '\n' ' ' | sed 's/ $//')"
}

test_v_a_ledger_that_does_not_cover_the_commit_leaves_every_check_to_run() {
  make_project
  two_checks
  hand_in HEAD 1.1 "$TEST_TMPDIR/ledger"
  local wt="$TEST_TMPDIR/hand-in-1.1" out=
  out=$("$SCRIPTS/checks.sh" run --reuse --dir "$wt" --in "$wt" --ledger "$TEST_TMPDIR/empty-ledger")
  assert_eq "one two" "$(ran)" "an empty ledger covers nothing"
  : >"$TEST_TMPDIR/ran"
  rm "$(grep -l '"command": "echo two' "$TEST_TMPDIR/ledger"/*.json)"
  out=$("$SCRIPTS/checks.sh" run --reuse --dir "$wt" --in "$wt" --ledger "$TEST_TMPDIR/ledger")
  assert_eq "one two" "$(ran)"
  assert_eq null "$(jq -c .spot_check <<<"$out")"
  # Only a green entry is reused: a red one leaves every check to run too.
  local f=
  f=$(grep -l '"command": "echo two' "$TEST_TMPDIR/ledger"/*.json)
  jq '.passed = false | .exit_code = 1' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  : >"$TEST_TMPDIR/ran"
  out=$("$SCRIPTS/checks.sh" run --reuse --dir "$wt" --in "$wt" --ledger "$TEST_TMPDIR/ledger")
  assert_eq "one two" "$(ran)"
  assert_eq null "$(jq -c .spot_check <<<"$out")"
}

test_v_a_spot_check_that_disagrees_discards_the_attempts_entries_reruns_all_and_files_a_finding() {
  setup_wave
  two_checks
  write_checking_verifier
  returned_ticket
  hand_in HEAD 9.1 "$RUN_DIR/ledger"   # another attempt's, on another tree
  hand_in agent/1 1.1 "$RUN_DIR/ledger"
  # An entry the same attempt wrote for another tree.
  local other=
  other=$(grep -l '"writer": "1.1"' "$RUN_DIR/ledger"/*.json | head -1)
  jq '.tree = "0000"' "$other" >"$RUN_DIR/ledger/other.json"
  touch "$TEST_TMPDIR/red"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "fail 0/2 retry: hello.txt exists" "$JUDGE_OUT"
  assert_eq "one two" "$(tr ' ' '\n' <<<"$(ran)" | sort | tr '\n' ' ' | sed 's/ $//')" "every check rerun, once"
  assert_eq "0 false" "$(state_get '.tickets["1"].evidence.checks | "\([.results[] | select(.reused == true)] | length) \(.spot_check.agreed)"')"
  assert_eq "" "$(cat "$RUN_DIR/ledger"/*.json | jq -r 'select(.writer == "1.1") | .command')" "the attempt's entries are gone"
  assert_eq 2 "$(cat "$RUN_DIR/ledger"/*.json | jq -s '[.[] | select(.writer == "9.1")] | length')" "another attempt's stay"
  local issue=
  issue=$(grep -l "Spot check disagreed" "$FAKE_GH_DIR"/issue-*.json)
  assert_eq needs-triage "$(jq -r '[.labels[] | .name? // .] | join(",")' "$issue")"
  assert_contains "$(jq -r .body "$issue")" "Found by the verifier of #1"
}

test_v_a_spot_check_mismatch_is_filed_though_the_verifier_runs_the_checks_again() {
  setup_wave
  two_checks
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<'EOF2'
key=$(basename "$ARTISAN_RESULT_FILE" .result.json)
cmd=$(sed -n 's/^    \$ //p' "$ARTISAN_RUN_DIR/prompts/$key.md")
eval "$cmd" >/dev/null || true
eval "$cmd" >/dev/null || true   # the second run finds no cover, and overwrites the results
jq '{acceptance: [.[] | {criterion: ., met: true, evidence: {diff: "hello.txt"}}]}' \
  "$ARTISAN_RUN_DIR/prompts/$key.criteria.json" >"$ARTISAN_RESULT_FILE"
EOF2
  returned_ticket
  hand_in agent/1 1.1 "$RUN_DIR/ledger"
  touch "$TEST_TMPDIR/red"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  grep -q "Spot check disagreed" "$FAKE_GH_DIR"/issue-*.json || fail "the mismatch was not filed"
}

# #613: the verifier's brief names the ADRs that govern the ticket and has it
# judge the work against them.
test_v_the_verifier_brief_names_the_adrs_that_govern_the_ticket() {
  setup_wave
  seed_ci_adr
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  local prompt=; prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "- ADRs that govern this ticket"
  assert_contains "$prompt" "judge the work against each"
  assert_contains "$prompt" "  - $PROJECT/docs/adr/0007-ci-provider-seam.md: CI goes through a provider seam (its subject: merge gate + CI)"
  case "$prompt" in *0001-unrelated*) fail "an ADR the ticket doesn't touch was named" ;; esac
}

# #745: a worker can move its branch and rewrite the result after the sweep
# took it (#760 narrows this to a runner that died early). Verification reads
# the final one.
move_worker_branch() {
  local tip=
  tip=$(git -C "$PROJECT" commit-tree -p agent/1 -m "merge the integration branch" "agent/1^{tree}")
  git -C "$PROJECT" update-ref refs/heads/agent/1 "$tip"
  printf '%s\n' "$tip"
}

test_v_a_result_rewritten_before_the_worker_exits_is_verified_on_its_final_commit() {
  setup_wave
  returned_ticket
  local tip=
  tip=$(move_worker_branch)
  jq --arg c "$tip" '.commit = $c' "$RUN_DIR/results/1.1.result.json" >"$TEST_TMPDIR/r.json"
  mv "$TEST_TMPDIR/r.json" "$RUN_DIR/results/1.1.result.json"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  assert_eq returned "$(state_get '.tickets["1"].status')" "not blocked"
  assert_eq "$tip" "$(state_get '.tickets["1"].verifications[0].commit')"
  assert_eq "$tip" "$(state_get '.tickets["1"].result.commit')" "the state takes the final result's commit"
}

test_v_a_result_that_does_not_name_the_branch_tip_after_exit_is_still_refused() {
  setup_wave
  returned_ticket
  move_worker_branch >/dev/null
  assert_status 6 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1
  assert_eq blocked "$(state_get '.tickets["1"].status')"
}

test_v_a_result_rewritten_to_failed_before_the_worker_exits_is_a_failed_attempt() {
  setup_wave
  returned_ticket
  jq '.status = "failed" | .notes = "the suite went red after the merge"' "$RUN_DIR/results/1.1.result.json" >"$TEST_TMPDIR/r.json"
  mv "$TEST_TMPDIR/r.json" "$RUN_DIR/results/1.1.result.json"
  assert_status 6 "$SCRIPTS/verify.sh" start "$RUN_DIR" 1
  assert_eq queued "$(state_get '.tickets["1"].status')" "retried by a fresh worker"
  assert_contains "$(state_get '.tickets["1"].failures[-1].reason')" "final result says failed"
  assert_eq 0 "$(state_get '.tickets["1"].verifications // [] | length')"
}

# ---- the change risk (#839, ADR 0008) ----

# risk_project judgment-json: test selection on in the project, with a
# command that records the test files it runs in ran.txt and fails when one
# is tests/red.test.sh; a tracked test file beside the suite; a stub `claude`
# for the judgment, answering judgment-json; and a verifier that runs the
# change-risk command its prompt gives it before its usual verdict.
risk_project() {
  printf 'selected_tests_command: sh %s/runner.sh {tests}\n' "$TEST_TMPDIR" >>"$PROJECT/.artisan-agent/config.yml"
  printf 'printf "%%s\\n" "$@" >>%s/ran.txt\ncase "$*" in *red.test.sh*) exit 1 ;; esac\n' "$TEST_TMPDIR" >"$TEST_TMPDIR/runner.sh"
  mkdir -p "$PROJECT/tests"
  printf '# greet: says hi\ntrue\n' >"$PROJECT/tests/greet.test.sh"
  printf '# red: always fails\nfalse\n' >"$PROJECT/tests/red.test.sh"
  git_quiet -C "$PROJECT" add -A
  git_quiet -C "$PROJECT" commit -m "tests"
  mkdir -p "$TEST_TMPDIR/judge-bin"
  printf '%s\n' "$1" >"$TEST_TMPDIR/judgment.json"
  cat >"$TEST_TMPDIR/judge-bin/claude" <<STUB
#!/usr/bin/env bash
printf '[%s]\n' "\$@" >"$TEST_TMPDIR/judge.args"
cat >/dev/null
jq -n --rawfile j "$TEST_TMPDIR/judgment.json" '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.03, result: \$j}'
STUB
  chmod +x "$TEST_TMPDIR/judge-bin/claude"
  local usual="$FAKE_CLAUDE_SCRIPT_VERIFIER"
  export FAKE_CLAUDE_SCRIPT_VERIFIER="$TEST_TMPDIR/risk-verifier.sh"
  cat >"$FAKE_CLAUDE_SCRIPT_VERIFIER" <<EOF2
key=\$(basename "\$ARTISAN_RESULT_FILE" .result.json)
line=\$(grep -A1 'The change risk' "\$ARTISAN_RUN_DIR/prompts/\$key.md" | sed -n 's/^    \\\$ //p')
[ -z "\$line" ] || PATH="$TEST_TMPDIR/judge-bin:\$PATH" eval "\$line" >/dev/null
. "$usual"
EOF2
}

test_v_the_verifier_judges_the_change_risk_runs_its_extra_tests_and_records_them() {
  setup_wave
  risk_project '{"risk": "low", "reason": "adds one file", "tests": ["tests/greet.test.sh"]}'
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  assert_eq "tests/greet.test.sh" "$(cat "$TEST_TMPDIR/ran.txt")"
  assert_eq 'low|adds one file|tests|tests/greet.test.sh|true' \
    "$(state_get '.tickets["1"].evidence.risk | [.risk, .reason, .ran, (.tests | join(" ")), .passed] | map(tostring) | join("|")')"
  assert_contains "$(cat "$TEST_TMPDIR/judge.args")" "[--model]
[claude-sonnet-5-5]
[--max-budget-usd]
[0.25]"
  assert_eq 0.03 "$(state_get '.tickets["1"].attempt_costs["verify.1.risk"]')" "the judgment's cost is the verifier's"
}

test_v_a_red_extra_test_fails_every_criterion() {
  setup_wave
  risk_project '{"risk": "medium", "reason": "touches the greeting", "tests": ["tests/red.test.sh"]}'
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq 6 "$JUDGE_STATUS"
  assert_contains "$(state_get '.tickets["1"].evidence.acceptance[0].evidence.why')" "the change-risk step's extra tests failed"
}

test_v_a_high_risk_change_runs_the_full_suite_in_the_verifier() {
  setup_wave
  risk_project '{"risk": "high", "reason": "rewrites the suite", "tests": ["tests/greet.test.sh"]}'
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_eq "pass 2/2" "$JUDGE_OUT"
  [ ! -e "$TEST_TMPDIR/ran.txt" ] || fail "the selection ran for a high-risk change"
  assert_eq 'high|suite|sh check.sh|true' \
    "$(state_get '.tickets["1"].evidence.risk | [.risk, .ran, .command, .passed] | map(tostring) | join("|")')"
}

test_v_a_miss_rework_is_high_risk_by_its_risk_floor_and_runs_the_full_suite() {
  setup_wave
  risk_project '{"risk": "low", "reason": "one line", "tests": []}'
  returned_ticket
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.plan.tickets["1"].risk_floor = "high"'
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" "--risk-floor high"
  assert_eq 'high|low|suite|true' \
    "$(state_get '.tickets["1"].evidence.risk | [.risk, .judged.risk, .ran, .passed] | map(tostring) | join("|")')"
}

test_v_after_a_miss_the_verifier_tightens_and_reads_the_runs_learned_floor() { # #845
  setup_wave
  risk_project '{"risk": "low", "reason": "one line", "tests": []}'
  returned_ticket
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.misses = [{ticket: "9", test: "tests/x.test.sh"}]'
  printf 'a.txt tests/x.test.sh\n' >"$RUN_DIR/learned-floor.txt"
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  local prompt=; prompt=$(cat "$RUN_DIR/prompts/verify-1.1.md")
  assert_contains "$prompt" "--tighten"
  assert_contains "$prompt" "#9\\ missed\\ tests/x.test.sh"
  assert_contains "$prompt" "--learned $RUN_DIR/learned-floor.txt"
  assert_eq 'medium|low' "$(state_get '.tickets["1"].evidence.risk | [.risk, .judged.risk] | join("|")')"
}

test_v_without_a_selected_tests_command_the_verifier_is_not_asked_for_the_change_risk() {
  setup_wave
  returned_ticket
  "$SCRIPTS/verify.sh" start "$RUN_DIR" 1 >/dev/null
  judge_verifier 1
  assert_not_contains "$(cat "$RUN_DIR/prompts/verify-1.1.md")" "The change risk"
  assert_eq null "$(state_get '.tickets["1"].evidence.risk')"
}
