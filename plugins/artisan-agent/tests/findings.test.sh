# Findings shared between workers: relay, triage, late facts, design stops.

. "$TESTS_DIR/helpers/run-state.sh"

setup() {
  trap kill_workers EXIT
  init_run
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"
  export PATH
  local n=
  for n in 10 11 12; do
    printf '{"number":%s,"title":"T%s","body":"","state":"open","labels":[]}\n' "$n" "$n" >"$FAKE_GH_DIR/issue-$n.json"
  done
  worker10=$(start_worker)
  worker11=$(start_worker)
  "$SCRIPTS/state.sh" dispatch "$RUN_DIR" 10 "$worker10"
  "$SCRIPTS/state.sh" dispatch "$RUN_DIR" 11 "$worker11"
}

finding() { # from json
  printf '%s\n' "$2" >>"$RUN_DIR/results/findings/$1.jsonl"
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
}

test_a_finding_about_an_in_flight_ticket_is_relayed_and_logged_on_both_tickets() {
  setup
  finding 10 '{"title":"parse() drops blanks","why":"Callers must trim first.","blocks":["11"]}'
  local line=
  line=$("$SCRIPTS/findings.sh" pending "$RUN_DIR")
  assert_eq 1 "$(printf '%s\n' "$line" | wc -l | tr -d ' ')"
  assert_eq relay "$(printf '%s' "$line" | jq -r .action)"
  assert_eq worker-11 "$(printf '%s' "$line" | jq -r .name)"
  assert_contains "$(printf '%s' "$line" | jq -r .message)" "Callers must trim first."
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 11 relay
  assert_contains "$(cat "$FAKE_GH_DIR/comments-10.md")" "parse() drops blanks"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-11.md")" "parse() drops blanks"
  assert_eq relay "$(state_get '.relays[0].action')"
  assert_eq finding "$(state_get '.events[-1].event')"
  # Handled once: nothing pending, and marking again posts nothing more.
  assert_eq "" "$("$SCRIPTS/findings.sh" pending "$RUN_DIR")"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 11 relay
  assert_eq 1 "$(state_get '.relays | length')"
  assert_eq 1 "$(grep -c 'parse() drops' "$FAKE_GH_DIR/comments-11.md")"
}

test_a_finding_about_a_finished_ticket_becomes_a_needs_triage_ticket() {
  setup
  # 11's worker finishes and its work is merged.
  printf '{"ticket":"11","status":"complete","commit":"abc"}' >"$RUN_DIR/results/11.1.result.json"
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  "$SCRIPTS/state.sh" merge "$RUN_DIR" 11 deadbeef
  finding 10 '{"title":"11 left a stale cache","why":"Reads are wrong.","blocks":["11"]}'
  assert_eq triage "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r .action)"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 11 triage
  assert_contains "$(cat "$FAKE_GH_DIR/issue-13.json")" needs-triage
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-13.json")" "11 left a stale cache"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-10.md")" "filed for triage"
  [ ! -e "$FAKE_GH_DIR/comments-11.md" ] || fail "a finished ticket was commented on as if relayed"
  assert_eq triage "$(state_get '.relays[0].action')"
  assert_contains "$(state_get '.relays[0].issue')" "/issues/13"
}

test_a_finding_about_a_queued_ticket_is_a_comment_and_names_no_worker() {
  setup
  finding 10 '{"title":"Use the shared parser","why":"12 should too.","blocks":["12"]}'
  local line=
  line=$("$SCRIPTS/findings.sh" pending "$RUN_DIR")
  assert_eq comment "$(printf '%s' "$line" | jq -r .action)"
  assert_eq null "$(printf '%s' "$line" | jq -r .name)"
}

# #467: a finding that blocks no ticket (empty, missing or null "blocks") is
# listed once with target "" and filed for triage, then not listed again.
test_a_finding_that_blocks_no_ticket_is_listed_once_and_filed_for_triage() {
  setup
  finding 10 '{"title":"Add a retry","why":"Flaky.","blocks":[]}'
  finding 10 '{"title":"Recorded with no blocks","why":"As the verifier records them."}'
  finding 10 '{"title":"Null blocks","why":"x","blocks":null}'
  local out=
  out=$("$SCRIPTS/findings.sh" pending "$RUN_DIR")
  assert_eq 3 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  assert_eq "triage triage triage" "$(printf '%s\n' "$out" | jq -r .action | tr '\n' ' ' | sed 's/ $//')"
  assert_eq "|||" "$(printf '%s\n' "$out" | jq -r .target | tr '\n' '|')"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  assert_contains "$(cat "$FAKE_GH_DIR/issue-13.json")" needs-triage
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-13.json")" "Add a retry"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-10.md")" "filed for triage"
  assert_eq 2 "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | wc -l | tr -d ' ')"
  # Marking again files nothing more.
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  assert_eq 1 "$(state_get '.relays | length')"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 2 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 3 "" triage
  assert_eq "" "$("$SCRIPTS/findings.sh" pending "$RUN_DIR")"
}

test_a_fact_in_result_notes_is_logged_once_as_a_finding() {
  setup
  "$SCRIPTS/findings.sh" add "$RUN_DIR" 10 "Config is read twice" "Noted in 10's notes, not acted on." 11
  "$SCRIPTS/findings.sh" add "$RUN_DIR" 10 "Config is read twice" "Noted in 10's notes, not acted on." 11
  assert_eq 1 "$(state_get '.findings | length')"
  assert_eq result-notes "$(state_get '.findings[0].source')"
  assert_eq relay "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r .action)"
}

test_a_fact_added_after_a_worker_line_without_a_newline_keeps_both() {
  setup
  printf '{"title":"A","why":"a","blocks":["12"]}' >"$RUN_DIR/results/findings/10.jsonl"
  "$SCRIPTS/findings.sh" add "$RUN_DIR" 10 "B" "b" 12
  assert_eq 2 "$(state_get '.findings | length')"
  assert_eq A "$(state_get '.findings[0].title')"
}

test_a_design_question_blocks_the_ticket_queues_it_and_notes_a_slicing_lesson() {
  setup
  jq -n '{ticket: "10", status: "blocked", notes: "stopped",
          design_question: {question: "Should Store.get() return a Result?", recommendation: "Yes, in a ticket that owns Store"}}' \
    >"$RUN_DIR/results/10.1.result.json"
  printf '{"ticket":"10","exit_status":0}' >"$RUN_DIR/results/10.1.exit.json"
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  assert_eq blocked "$(state_get '.tickets["10"].status')"
  assert_eq design "$(state_get '.decisions[-1].kind')"
  assert_eq 10 "$(state_get '.decisions[-1].ticket')"
  assert_contains "$(state_get '.decisions[-1].question')" "Store.get()"
  assert_eq slicing "$(state_get '.lessons[0].kind')"
  assert_contains "$(state_get '.lessons[0].note')" "design"
  # Sweeping again changes nothing.
  local before=
  before=$(state_sum)
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  assert_eq "$before" "$(state_sum)"
}

test_a_plain_blocked_result_is_not_a_design_stop() {
  setup
  printf '{"ticket":"10","status":"blocked","notes":"x"}' >"$RUN_DIR/results/10.1.result.json"
  "$SCRIPTS/sweep.sh" "$RUN_DIR"
  assert_eq 0 "$(state_get '.lessons | length')"
}

test_a_finding_with_blocks_is_listed_and_marked_beside_one_with_no_blocks() {
  setup
  finding 10 '{"title":"Recorded with no blocks","why":"As the verifier records them."}'
  finding 10 '{"title":"Use the shared parser","why":"12 should too.","blocks":["12"]}'
  local out= rc=0
  out=$("$SCRIPTS/findings.sh" pending "$RUN_DIR") || rc=$?
  assert_eq 0 "$rc"
  assert_eq 2 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  out=$(printf '%s\n' "$out" | jq -c 'select(.seq == 2)')
  assert_eq comment "$(printf '%s' "$out" | jq -r .action)"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 2 12 comment
  assert_contains "$(cat "$FAKE_GH_DIR/comments-10.md")" "Use the shared parser"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-12.md")" "Use the shared parser"
  assert_eq comment "$(state_get '.relays[0].action')"
  assert_eq 2 "$(state_get '.relays[0].seq')"
  assert_eq finding "$(state_get '.events[-1].event')"
}

test_an_open_decision_question_line_with_no_blocks_is_not_listed_again() {
  setup
  finding 10 '{"kind":"question","criterion":8,"ticket":50,"title":"Q","blocks":[]}'
  assert_eq "" "$("$SCRIPTS/findings.sh" pending "$RUN_DIR")"
}

test_a_finding_whose_blocks_is_not_a_list_is_skipped() {
  setup
  finding 10 '{"title":"String blocks","why":"x","blocks":"12"}'
  finding 10 '{"title":"Object blocks","why":"x","blocks":{"12":true}}'
  finding 10 '{"title":"Use the shared parser","why":"12 should too.","blocks":["12"]}'
  local out= rc=0
  out=$("$SCRIPTS/findings.sh" pending "$RUN_DIR") || rc=$?
  assert_eq 0 "$rc"
  assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  assert_eq 3 "$(printf '%s' "$out" | jq -r .seq)"
}

# #146: with tracker.board set, a finding filed for triage goes on the board
# with its source ticket's Area, or the one its worker named.
test_with_a_board_a_finding_for_triage_goes_on_it_with_its_source_tickets_area() {
  setup
  . "$TESTS_DIR/helpers/board.sh"
  add_board "$PROJECT" owner/repo 10=UI
  export FAKE_GH_REPO=owner/repo
  finding 10 '{"title":"99 is stale","why":"x","blocks":["99"]}'
  finding 10 '{"title":"98 is stale","why":"y","blocks":["98"],"fields":{"Area":"Test & Tooling"}}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 99 triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 2 98 triage
  assert_eq '{"Area":"UI"}' "$(on_board 13 owner/repo)" "the source ticket's Area"
  assert_eq '{"Area":"Test & Tooling"}' "$(on_board 14 owner/repo)" "the Area the worker named"
}

# #592: a finding from a source that is not a ticket (the orchestrator, here
# orchestrator-w1) is filed once for triage and recorded, with no comment on
# the source, so no later orchestrator files it again.
test_a_finding_from_the_orchestrator_is_filed_once_without_a_source_comment() {
  setup
  finding orchestrator-w1 '{"title":"Merge gate is slow","why":"Serial CI.","blocks":[]}'
  assert_eq triage "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r .action)"
  local rc=0
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" orchestrator-w1 1 "" triage || rc=$?
  assert_eq 0 "$rc"
  assert_contains "$(cat "$FAKE_GH_DIR/issue-13.json")" needs-triage
  assert_eq "Finding from orchestrator-w1: Merge gate is slow" "$(jq -r .title "$FAKE_GH_DIR/issue-13.json")"
  [ ! -e "$FAKE_GH_DIR/issue-14.json" ] || fail "filed more than one ticket"
  [ ! -e "$FAKE_GH_DIR/comments-orchestrator-w1.md" ] || fail "commented on a source that is not a ticket"
  assert_eq triage "$(state_get '.relays[0].action')"
  assert_contains "$(state_get '.relays[0].issue')" "/issues/13"
  assert_eq "" "$("$SCRIPTS/findings.sh" pending "$RUN_DIR")"
}

# #735: a source that is not a ticket is named without a "#", so the relay
# message and the target's comments don't read as a link to an issue that
# doesn't exist. A ticket source keeps its "#".
test_a_finding_from_the_orchestrator_names_its_source_without_a_hash() {
  setup
  finding orchestrator-w1 '{"title":"Gate is slow","why":"Serial CI.","blocks":["11","12"]}'
  local relay=
  relay=$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r 'select(.action == "relay") | .message')
  assert_contains "$relay" "FINDING from orchestrator-w1: Gate is slow."
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" orchestrator-w1 1 11 relay
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" orchestrator-w1 1 12 comment
  assert_contains "$(cat "$FAKE_GH_DIR/comments-11.md")" "Finding from orchestrator-w1: Gate is slow."
  assert_contains "$(cat "$FAKE_GH_DIR/comments-12.md")" "Finding from orchestrator-w1: Gate is slow."
  ! grep -q '#orchestrator' "$FAKE_GH_DIR/comments-11.md" "$FAKE_GH_DIR/comments-12.md" || fail "named the orchestrator as an issue"
  finding 10 '{"title":"Ticket source","why":"x","blocks":["11"]}'
  assert_contains "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r .message)" "FINDING from #10: Ticket source."
}

# #749: a relay from the orchestrator has no other worker to negotiate with,
# so its closing line names the orchestrator; a ticket source keeps the
# "other worker" line.
test_a_relay_from_the_orchestrator_does_not_mention_another_worker() {
  setup
  finding orchestrator-w1 '{"title":"Gate is slow","why":"Serial CI.","blocks":["11"]}'
  local relay=
  relay=$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r 'select(.action == "relay") | .message')
  assert_contains "$relay" "do not reply to the orchestrator."
  case "$relay" in *"other worker"*) fail "orchestrator relay mentions another worker: $relay" ;; esac
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" orchestrator-w1 1 11 relay
  finding 10 '{"title":"Ticket source","why":"x","blocks":["11"]}'
  assert_contains "$("$SCRIPTS/findings.sh" pending "$RUN_DIR" | jq -r .message)" "do not reply or negotiate with the other worker."
}

# #615: a finding with the same cause as one already filed for triage in the
# run (same "script" and "error", or a "same_as" naming its ticket) is added
# to that ticket as another occurrence; a different cause still files.
test_a_finding_with_the_same_script_and_error_comments_on_the_first_ticket() {
  setup
  finding 10 '{"title":"worker-suite.sh ssh to itself","why":"ssh suite-box fails on the PC.","blocks":[],"script":"worker-suite.sh","error":"ssh: connect to host suite-box port 22: Connection refused"}'
  finding 11 '{"title":"Suite host unreachable","why":"Same on 11.","blocks":[],"script":"worker-suite.sh","error":"ssh: connect to host suite-box  port 22: Connection refused "}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  [ ! -e "$FAKE_GH_DIR/issue-14.json" ] || fail "filed a second ticket for the same cause"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-13.md")" "Seen again by the worker on #11"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-13.md")" "Same on 11."
  assert_contains "$(cat "$FAKE_GH_DIR/comments-11.md")" "same cause as"
  assert_contains "$(state_get '.relays[1].issue')" "/issues/13"
  assert_contains "$(state_get '.relays[1].same_as')" "/issues/13"
  assert_eq "" "$("$SCRIPTS/findings.sh" pending "$RUN_DIR")"
  # Marking again adds nothing more.
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  assert_eq 1 "$(grep -c 'Seen again' "$FAKE_GH_DIR/comments-13.md")"
}

test_a_finding_naming_same_as_comments_on_that_ticket() {
  setup
  finding 10 '{"title":"Gate is slow","why":"x","blocks":[]}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  finding 11 '{"title":"Gate slow again","why":"y","blocks":[],"same_as":13}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  [ ! -e "$FAKE_GH_DIR/issue-14.json" ] || fail "filed a second ticket for a same_as finding"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-13.md")" "Gate slow again"
}

test_a_finding_with_a_different_cause_still_files_its_own_ticket() {
  setup
  finding 10 '{"title":"ssh to itself","why":"x","blocks":[],"script":"worker-suite.sh","error":"ssh refused"}'
  finding 11 '{"title":"Other error","why":"y","blocks":[],"script":"worker-suite.sh","error":"git clone failed"}'
  finding 11 '{"title":"Other script","why":"z","blocks":[],"script":"checks.sh","error":"ssh refused"}'
  finding 11 '{"title":"same_as outside the run","why":"w","blocks":[],"same_as":"99"}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 2 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 3 "" triage
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-14.json")" "Other error"
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-15.json")" "Other script"
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-16.json")" "same_as outside the run"
  [ ! -e "$FAKE_GH_DIR/comments-13.md" ] || fail "a different cause was added to the first ticket"
}

test_same_as_matches_with_stray_spaces_but_not_a_ticket_in_another_repo() {
  setup
  finding 10 '{"title":"Gate is slow","why":"x","blocks":[]}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  finding 11 '{"title":"Other repo 13","why":"y","blocks":[],"same_as":"https://github.com/other/repo/issues/13"}'
  finding 11 '{"title":"Padded 13","why":"z","blocks":[],"same_as":" #13 "}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 2 "" triage
  assert_contains "$(jq -r .title "$FAKE_GH_DIR/issue-14.json")" "Other repo 13"
  [ ! -e "$FAKE_GH_DIR/issue-15.json" ] || fail "a padded same_as filed a new ticket"
  assert_contains "$(cat "$FAKE_GH_DIR/comments-13.md")" "Padded 13"
}

# #738: `known` lists the findings this run filed for triage, one line per
# ticket filed (not per occurrence), so a worker brief can name them and a
# worker can give "same_as".
test_known_lists_each_ticket_the_run_filed_for_triage_once() {
  setup
  assert_eq "" "$("$SCRIPTS/findings.sh" known "$RUN_DIR")"
  finding 10 '{"title":"ssh to itself","why":"x","blocks":[],"script":"worker-suite.sh","error":"ssh refused"}'
  finding 11 '{"title":"Seen again","why":"y","blocks":[],"script":"worker-suite.sh","error":"ssh refused"}'
  finding 11 '{"title":"Gate is slow","why":"z","blocks":[]}'
  finding 10 '{"title":"Not yet filed","why":"w","blocks":[]}'
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 1 "" triage
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 11 2 "" triage
  local out=
  out=$("$SCRIPTS/findings.sh" known "$RUN_DIR")
  assert_eq 2 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  assert_eq "13|ssh to itself|worker-suite.sh|ssh refused|10" \
    "$(printf '%s\n' "$out" | head -1 | jq -r '[.issue, .title, .script, .error, .from] | join("|")')"
  assert_eq "14|Gate is slow|null|null" \
    "$(printf '%s\n' "$out" | tail -1 | jq -r '[.issue, .title, (.script | tostring), (.error | tostring)] | join("|")')"
}

# #603: the wave digest and the end gate packet list the findings and the
# questions logged in a wave, each with what became of it.
set_wave() { # n
  jq --argjson w "$1" '.orchestrators = [{id: "orchestrator-w\($w)", wave: $w, attempt: 1}]' \
    "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
}

test_table_lists_a_waves_findings_and_questions_with_what_became_of_them() {
  setup
  set_wave 1
  finding 10 '{"title":"an old fact","why":"w","blocks":["11"]}'
  set_wave 2
  finding 10 '{"title":"parse() drops blanks","why":"w","blocks":["11"]}'
  finding 11 '{"kind":"question","ticket":"88","asked_by":"11","criterion":"3","title":"Question #88: which copy?","why":"q","blocks":[]}'
  assert_eq 2 "$(state_get '.findings[1].wave')" "the sweep stamps the wave it logged in"
  "$SCRIPTS/findings.sh" mark "$RUN_DIR" 10 2 11 relay
  local out=""
  out=$("$SCRIPTS/findings.sh" table "$RUN_DIR" --wave 2)
  assert_contains "$out" "| From | Kind | Title | What became of it |"
  assert_contains "$out" "| #10 | finding | parse() drops blanks | relayed to the worker on #11 |"
  assert_contains "$out" "| #11 | question | Question #88: which copy? | filed as #88 for the Decision chat |"
  assert_not_contains "$out" "an old fact"
  out=$("$SCRIPTS/findings.sh" table "$RUN_DIR")
  assert_contains "$out" "| #10 | finding | an old fact | not handled yet |"
}

test_table_says_so_when_a_wave_logged_none() {
  setup
  set_wave 3
  assert_eq "No findings or questions were logged in wave 3." "$("$SCRIPTS/findings.sh" table "$RUN_DIR" --wave 3)"
  assert_eq "No findings or questions were logged in this run." "$("$SCRIPTS/findings.sh" table "$RUN_DIR")"
}

# #603: a finding swept after the next wave launched still belongs to the
# wave its ticket was dispatched in.
test_a_finding_swept_late_is_stamped_with_its_tickets_wave() {
  setup
  jq '.tickets["10"].wave = 1' "$RUN_DIR/state.json" >"$RUN_DIR/state.tmp" && mv "$RUN_DIR/state.tmp" "$RUN_DIR/state.json"
  set_wave 2
  finding 10 '{"title":"late","why":"w","blocks":[]}'
  assert_eq 1 "$(state_get '.findings[0].wave')"
}
