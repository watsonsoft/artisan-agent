# Static check (#321): one chat is the default, a second chat is optional, and
# the tickets filed during a run reach the Artisan by report or doorbell, never
# a recurring sweep wake-up. Names are tested, not wording.
# whole-tree rule: no skill or reference sets a recurring sweep wake-up
# Bash 3.2-safe: grep only.

TWO="$PLUGIN_ROOT/references/two-chats.md"
PLAN="$PLUGIN_ROOT/skills/implement-plan/SKILL.md"
TRIAGE="$PLUGIN_ROOT/skills/triage/SKILL.md"

test_two_chats_describes_one_chat_as_the_default_and_a_second_as_optional() {
  grep -qi "one chat is the default" "$TWO" || fail "no one-chat default"
  grep -qi "second chat is optional" "$TWO" || fail "second chat not optional"
}

test_two_chats_states_the_doorbell_rule() {
  grep -q "^## The doorbell" "$TWO" || fail "no doorbell section"
  grep -qi "exactly one live session" "$TWO" || fail "no exactly-one rule"
  grep -qi "couldn't ring" "$TWO" || fail "no couldn't-ring line"
}

test_the_wave_report_and_run_report_list_the_tickets_filed() {
  grep -qi "tickets filed during the wave" "$PLAN" || fail "wave report doesn't list filed tickets"
  grep -qi "tickets filed during the run" "$PLAN" || fail "run report doesn't list filed tickets"
}

test_no_skill_or_reference_sets_a_recurring_sweep_wake_up() {
  local hits=
  hits=$(grep -rniE "(recurring wake-up|every .?sweep_minutes|at least every .?sweep_minutes)" \
    "$PLUGIN_ROOT/skills" "$PLUGIN_ROOT/references" --include='*.md' \
    | grep -viE "no (chat sets a )?recurring|never a recurring|no recurring|doesn't set|not set" || true)
  [ -z "$hits" ] || fail "a recurring sweep wake-up is set:
$hits"
}

test_the_doorbell_step_in_implement_plan_and_triage_names_the_lookup_and_the_couldnt_ring_line() {
  local f=
  for f in "$PLAN" "$TRIAGE"; do
    grep -q "Doorbell\.\*\*" "$f" || fail "$f: no doorbell step"
    grep -qi "look up" "$f" || fail "$f: no lookup"
    grep -qi "couldn't ring" "$f" || fail "$f: no couldn't-ring line"
  done
}
