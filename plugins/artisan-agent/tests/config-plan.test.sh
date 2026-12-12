# The project config and the plan step's run envelope (#55): config fallback,
# per-run overrides kept out of config.yml, both estimate modes, the approval
# text, and the refusal of tickets outside the approved scope.

. "$TESTS_DIR/helpers/run-state.sh"

config() { "$SCRIPTS/config.sh" "$@"; }
plan() { "$SCRIPTS/plan.sh" "$@"; }

# write_draft path: two tickets, one Sonnet and one Opus, in two waves.
write_draft() {
  export FAKE_GH_DIR="$TEST_TMPDIR/tracker"
  mkdir -p "$FAKE_GH_DIR"
  case ":$PATH:" in *":$TESTS_DIR/fixtures/fake-gh:"*) ;; *) PATH="$TESTS_DIR/fixtures/fake-gh:$PATH"; export PATH ;; esac
  jq -n '{
    run_id: "r1", repo: "owner/repo", integration_branch: "run/r1",
    scope: ["10", "11"], waves: [["10"], ["11"]], gates: [{kind: "end"}],
    tickets: {
      "10": {title: "Retry failed uploads", model: "claude-sonnet-5-5", blocked_by: [],
             expected_output: "uploads retry twice",
             expected: {input_tokens: 2000000, output_tokens: 100000, minutes: 30}},
      "11": {title: "Billing tab", model: "claude-opus-5-5", blocked_by: [],
             expected_output: "billing tab shows invoices",
             expected: {input_tokens: 1000000, output_tokens: 50000, minutes: 45}}
    }}' >"$1"
}

# seed_history run-id ticket model cost status: a past run's state file.
seed_history() {
  local dir="$PROJECT/.artisan-agent/runs/$1"
  mkdir -p "$dir"
  jq -n --arg run "$1" --arg t "$2" --arg m "$3" --argjson c "$4" --arg s "$5" '{
    schema_version: 1, run_id: $run,
    plan: {tickets: {($t): {model: $m}}},
    tickets: {($t): {status: $s, cost_usd: $c}}}' >"$dir/state.json.tmp"
  if [ -f "$dir/state.json" ]; then
    jq -s '.[0] * .[1]' "$dir/state.json" "$dir/state.json.tmp" >"$dir/state.json.next"
    mv "$dir/state.json.next" "$dir/state.json"
    rm -f "$dir/state.json.tmp"
  else
    mv "$dir/state.json.tmp" "$dir/state.json"
  fi
}

config_sum() { cksum <"$PROJECT/.artisan-agent/config.yml"; }

# ------------------------------------------------------------------ config

test_defaults_hold_every_setting_from_the_ticket_table() {
  local d=
  d=$(config defaults)
  assert_eq 5 "$(jq .max_agents <<<"$d")" "Max Agents"
  assert_eq 5 "$(jq .sweep_minutes <<<"$d")" "sweep"
  assert_eq 30 "$(jq .context.drain_percent <<<"$d")" "context drain"
  assert_eq 50 "$(jq .context.review_percent <<<"$d")" "context review"
  assert_eq 25 "$(jq .overrun_allowance_percent <<<"$d")" "overrun allowance"
  assert_eq 20 "$(jq .usage_reserve.five_hour_reserve_percent <<<"$d")" "5-hour reserve"
  assert_eq 90 "$(jq .usage_reserve.seven_day_ceiling_percent <<<"$d")" "7-day limit"
  assert_eq 10 "$(jq .stale_usage_minutes <<<"$d")" "stale usage reading"
  assert_eq 6 "$(jq .merge_gate_minutes_limit <<<"$d")" "merge gate time limit"
  assert_eq 2 "$(jq .attempts_per_ticket <<<"$d")" "attempts per ticket"
  assert_eq 30 "$(jq .deferral_review_days <<<"$d")" "deferral review"
  assert_eq 3 "$(jq .evidence_threshold <<<"$d")" "evidence threshold"
  assert_eq 5 "$(jq .hands_on_nudge_runs <<<"$d")" "hands-on nudge"
  assert_eq "20 12 10" "$(jq -r '.orchestrator_turns | "\(.base) \(.per_ticket) \(.per_ci_gate)"' <<<"$d")" "orchestrator turns"
  assert_eq '{}' "$(jq -c .areas <<<"$d")" "areas"
  assert_eq null "$(jq .agent_standards_repo <<<"$d")" "Agent standards repo"
  assert_eq '{}' "$(jq -c .estimate_multipliers <<<"$d")" "estimate multipliers"
  assert_eq false "$(jq .host_configured <<<"$d")" "host configured"
  assert_eq '[]' "$(jq -c .main_checkout_runtime <<<"$d")" "main-checkout runtime folders"
}

# The merge gate's waits before rerunning jobs no runner picked up (#258):
# 15 then 30 minutes; a list of whole minutes, zero allowed (tests run them so).
test_runner_wait_minutes_default_to_15_then_30_and_must_be_whole_minutes() {
  make_project
  assert_eq '[15,30]' "$(config defaults | jq -c .ci_gate.runner_wait_minutes)"
  printf 'ci_gate:\n  runner_wait_minutes: [0, 0]\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_eq '[0,0]' "$(cd "$PROJECT" && config show | jq -c .ci_gate.runner_wait_minutes)"
  local bad="" err=""
  for bad in '[5, 1.5]' '[-1]' '10' '[soon]'; do
    printf 'ci_gate:\n  runner_wait_minutes: %s\n' "$bad" >"$PROJECT/.artisan-agent/config.yml"
    err=$(config show --file "$PROJECT/.artisan-agent/config.yml" 2>&1 || true)
    assert_contains "$err" "ci_gate.runner_wait_minutes must be a list of whole minutes" "refused: $bad"
  done
}

test_a_project_with_no_config_file_gets_every_default() {
  make_project
  rm "$PROJECT/.artisan-agent/config.yml"
  assert_eq "$(config defaults | jq -cS .)" "$(cd "$PROJECT" && config show | jq -cS .)"
}

test_missing_and_empty_keys_fall_back_to_their_defaults() {
  make_project
  printf 'max_agents: 3\ncontext:\n  drain_percent: 40\nsweep_minutes:\n' >"$PROJECT/.artisan-agent/config.yml"
  local c=
  c=$(cd "$PROJECT" && config show)
  assert_eq 3 "$(jq .max_agents <<<"$c")"
  assert_eq 40 "$(jq .context.drain_percent <<<"$c")"
  assert_eq 50 "$(jq .context.review_percent <<<"$c")" "sibling of a set key"
  assert_eq 5 "$(jq .sweep_minutes <<<"$c")" "empty key"
  assert_eq 2 "$(jq .attempts_per_ticket <<<"$c")" "missing key"
  assert_eq 50 "$(cd "$PROJECT" && config get context.review_percent)"
}

test_a_wrongly_typed_or_unsupported_config_is_refused() {
  make_project
  printf 'max_agents: lots\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_status 1 config show --file "$PROJECT/.artisan-agent/config.yml"
  local err=
  err=$(config show --file "$PROJECT/.artisan-agent/config.yml" 2>&1 || true)
  assert_contains "$err" "max_agents must be number"
  printf 'areas:\n  - name: billing\n' >"$PROJECT/.artisan-agent/config.yml"
  err=$(config show --file "$PROJECT/.artisan-agent/config.yml" 2>&1 || true)
  assert_contains "$err" "line 2"
}

test_areas_and_multipliers_are_read() {
  make_project
  cat >"$PROJECT/.artisan-agent/config.yml" <<'EOF'
areas:
  billing:
    paths: [src/billing/, db/]
    gates:
      - risk
estimate_multipliers: {all: 1.1, claude-opus-5-5: 1.3}
team_guardrails_repo: owner/guardrails  # the team's repo
EOF
  local c=
  c=$(cd "$PROJECT" && config show)
  assert_eq '["src/billing/","db/"]' "$(jq -c .areas.billing.paths <<<"$c")"
  assert_eq '["risk"]' "$(jq -c .areas.billing.gates <<<"$c")"
  assert_eq 1.3 "$(jq '.estimate_multipliers["claude-opus-5-5"]' <<<"$c")"
  assert_eq owner/guardrails "$(jq -r .agent_standards_repo <<<"$c")"
}

test_the_committed_project_config_is_valid() {
  local repo_config="$PLUGIN_ROOT/../../.artisan-agent/config.yml"
  [ -f "$repo_config" ] || fail "no committed .artisan-agent/config.yml at the repo root"
  config show --file "$repo_config" >/dev/null
  assert_eq '[".claude/orchestrator/"]' "$(config get main_checkout_runtime --file "$repo_config" | jq -c .)" \
    "this repo's workers write results to .claude/orchestrator/ in the main checkout (#191)"
}

test_main_checkout_runtime_is_read_as_a_list_and_must_be_one() {
  make_project
  printf 'main_checkout_runtime:\n  - .claude/orchestrator/\n  - tmp/out/\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_eq '[".claude/orchestrator/","tmp/out/"]' "$(cd "$PROJECT" && config get main_checkout_runtime | jq -c .)"
  printf 'main_checkout_runtime: .claude/orchestrator/\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_status 1 config show --file "$PROJECT/.artisan-agent/config.yml"
}

# --------------------------------------------------------------- estimates

test_with_no_history_estimates_come_from_model_price_and_expected_size() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  # Sonnet 5.5: 2M in x $2 + 0.1M out x $10 = $5.00. Opus 5.5: 1M x $4 + 0.05M x $20 = $5.00.
  assert_eq 5 "$(jq '.tickets["10"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq price "$(jq -r '.tickets["10"].estimate_basis.mode' "$TEST_TMPDIR/plan.json")"
  assert_eq 5 "$(jq '.tickets["11"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq 10 "$(jq .estimate_usd "$TEST_TMPDIR/plan.json")" "total"
  assert_eq 12.5 "$(jq .budget_usd "$TEST_TMPDIR/plan.json")" "total + 25% overrun allowance"
  # Caps as run-ticket.sh applies them: 2x budget, 40 turns per dollar, 2x minutes.
  assert_eq '{"max_budget_usd":10,"max_turns":200,"deadline_seconds":3600}' \
    "$(jq -c '.tickets["10"].caps' "$TEST_TMPDIR/plan.json")"
}

test_with_history_estimates_come_from_logged_costs_times_the_multiplier() {
  make_project
  printf 'estimate_multipliers:\n  claude-sonnet-5-5: 1.5\n' >"$PROJECT/.artisan-agent/config.yml"
  seed_history old1 20 claude-sonnet-5-5 3 merged
  seed_history old2 21 claude-sonnet-5-5 5 merged
  seed_history old2 22 claude-sonnet-5-5 99 blocked  # not merged: ignored
  seed_history r1 23 claude-sonnet-5-5 77 merged     # this run itself: ignored
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  # mean(3, 5) = 4, x 1.5 = 6.
  assert_eq 6 "$(jq '.tickets["10"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq '{"mode":"history","tickets":2,"mean_usd":4,"multiplier":1.5}' \
    "$(jq -c '.tickets["10"].estimate_basis' "$TEST_TMPDIR/plan.json")"
  # Opus has no history: still from price and size.
  assert_eq price "$(jq -r '.tickets["11"].estimate_basis.mode' "$TEST_TMPDIR/plan.json")"
  assert_eq 11 "$(jq .estimate_usd "$TEST_TMPDIR/plan.json")"
}

test_the_all_multiplier_applies_to_models_without_their_own() {
  make_project
  printf 'estimate_multipliers:\n  all: 2\n' >"$PROJECT/.artisan-agent/config.yml"
  seed_history old1 20 claude-opus-5-5 4 merged
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq 8 "$(jq '.tickets["11"].estimate_usd' "$TEST_TMPDIR/plan.json")"
}

# tiny_draft path: one Sonnet ticket far under any minimum, one Opus ticket above it.
tiny_draft() {
  jq -n '{
    run_id: "r1", repo: "owner/repo", integration_branch: "run/r1",
    scope: ["10", "11"], waves: [["10", "11"]], gates: [],
    tickets: {
      "10": {title: "Typo", model: "claude-sonnet-5-5", blocked_by: [],
             expected: {input_tokens: 100000, output_tokens: 5000, minutes: 10}},
      "11": {title: "Billing tab", model: "claude-opus-5-5", blocked_by: [],
             expected: {input_tokens: 1000000, output_tokens: 50000, minutes: 45}}
    }}' >"$1"
}

test_an_estimate_below_the_models_minimum_is_raised_to_it() {
  make_project
  tiny_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  # Sonnet: 0.1M x $2 + 0.005M x $10 = $0.25, under the $0.50 minimum.
  assert_eq 0.5 "$(jq '.tickets["10"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq minimum "$(jq -r '.tickets["10"].estimate_basis.mode' "$TEST_TMPDIR/plan.json")"
  assert_eq 0.25 "$(jq '.tickets["10"].estimate_basis.estimated_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq 1 "$(jq '.tickets["10"].caps.max_budget_usd' "$TEST_TMPDIR/plan.json")" "twice the minimum"
  assert_eq 20 "$(jq '.tickets["10"].caps.max_turns' "$TEST_TMPDIR/plan.json")"
  # Opus: $5.00, above its $1.00 minimum: unchanged.
  assert_eq 5 "$(jq '.tickets["11"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq price "$(jq -r '.tickets["11"].estimate_basis.mode' "$TEST_TMPDIR/plan.json")"
  # Total and budget use the floored numbers: 0.5 + 5 = 5.5, + 25%.
  assert_eq 5.5 "$(jq .estimate_usd "$TEST_TMPDIR/plan.json")"
  assert_eq 6.88 "$(jq .budget_usd "$TEST_TMPDIR/plan.json")"
  local out=
  out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "| #10 (Typo) | claude-sonnet-5-5 | \$0.50 | minimum for claude-sonnet-5-5 (estimated \$0.25) |"
  assert_contains "$out" "| minimum_estimates.claude-sonnet-5-5 | 0.5 |"
}

test_the_floor_applies_to_history_estimates_and_falls_back_to_all() {
  make_project
  seed_history old1 20 claude-sonnet-5-5 0.1 merged
  tiny_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["11"].model = "claude-other-1"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  seed_history old2 21 claude-other-1 0.2 merged
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq 0.5 "$(jq '.tickets["10"].estimate_usd' "$TEST_TMPDIR/plan.json")"
  assert_eq history "$(jq -r '.tickets["10"].estimate_basis.was.mode' "$TEST_TMPDIR/plan.json")"
  assert_eq 0.5 "$(jq '.tickets["11"].estimate_usd' "$TEST_TMPDIR/plan.json")" "the all minimum"
}

test_a_minimum_can_be_overridden_for_one_run_and_every_priced_model_has_a_default() {
  make_project
  tiny_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" \
    --set minimum_estimates.claude-sonnet-5-5=0.2) >"$TEST_TMPDIR/plan.json"
  assert_eq 0.25 "$(jq '.tickets["10"].estimate_usd' "$TEST_TMPDIR/plan.json")" "above the lowered minimum"
  assert_eq price "$(jq -r '.tickets["10"].estimate_basis.mode' "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "| minimum_estimates.claude-sonnet-5-5 | 0.2 (this run only; project: 0.5) |"
  assert_eq "" "$(git -C "$PROJECT" status --porcelain)" "config.yml untouched"
  assert_status 1 sh -c "cd '$PROJECT' && '$SCRIPTS/plan.sh' build --draft '$TEST_TMPDIR/draft.json' --set minimum_estimates.claude-sonnet-5-5=-1"
  local m=
  for m in $(jq -r '.models | keys[]' "$PLUGIN_ROOT/references/model-prices.json"); do
    [ "$(config defaults | jq --arg m "$m" '.minimum_estimates[$m] > 0')" = true ] || fail "no default minimum for $m"
  done
}

test_a_model_with_no_price_and_no_history_is_refused() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].model = "claude-unknown-1"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  local err=
  err=$(cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json" 2>&1 || true)
  assert_contains "$err" "no price for model claude-unknown-1"
}

# ---------------------------------------------------------------- approval

test_the_approval_shows_waves_models_estimates_max_agents_and_every_number() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  local out= key=
  out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Wave 1"
  assert_contains "$out" "### Wave 2"
  assert_contains "$out" "| #10 (Retry failed uploads) | claude-sonnet-5-5 | \$5.00 |"
  assert_contains "$out" "| #11 (Billing tab) | claude-opus-5-5 | \$5.00 |"
  assert_contains "$out" "Total estimate: \$10.00"
  assert_contains "$out" "Max Agents: 5"
  for key in max_agents sweep_minutes context.drain_percent context.review_percent \
    chat_context.warn_percent chat_context.compact_percent chat_context.window_tokens \
    overrun_allowance_percent usage_reserve.five_hour_reserve_percent \
    usage_reserve.seven_day_ceiling_percent stale_usage_minutes attempts_per_ticket \
    deferral_review_days evidence_threshold hands_on_nudge_runs areas \
    agent_standards_repo estimate_multipliers minimum_estimates.claude-sonnet-5-5 \
    minimum_estimates.all host_configured orchestrator_turns.base orchestrator_turns.per_ticket \
    orchestrator_turns.per_ci_gate merge_gate_minutes_limit; do
    assert_contains "$out" "| $key |" "setting $key in the approval"
  done
}

# Each wave's orchestrator, as wave.sh launch sizes it (#216): two waves of one
# ticket, Max Agents 5, a local merge gate. Wave 1 can take both tickets (20 +
# 2 x 12 = 44 turns), wave 2 the one left (32); at the template's $0.025 a turn.
test_the_approval_shows_each_waves_orchestrator_estimate_and_cap() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Orchestrators"
  assert_contains "$out" "| Orchestrator | Turn limit | Estimate | Cap | From |"
  assert_contains "$out" '| wave 1 | 44 | $1.10 | $2.20 | 44 turns x $0.025 a turn |'
  assert_contains "$out" '| wave 2 | 32 | $0.80 | $1.60 | 32 turns x $0.025 a turn |'
  # The rate is a setting, shown with the others and overridable for the run.
  assert_contains "$out" "| orchestrator_usd_per_turn |"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" --set orchestrator_usd_per_turn=0.05) >"$TEST_TMPDIR/plan2.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan2.json")" '| wave 1 | 44 | $2.20 | $4.40 | 44 turns x $0.05 a turn |'
}

test_the_approval_shows_the_plans_own_orchestrator_estimate_when_it_sets_one() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.orchestrator = {estimate_usd: 0.4}' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "| wave 1 | 44 | \$0.40 | \$0.80 | the plan's orchestrator.estimate_usd |"
  assert_contains "$out" "| wave 2 | 32 | \$0.40 | \$0.80 | the plan's orchestrator.estimate_usd |"
}

test_a_plan_from_before_the_rate_shows_the_templates_rate() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") | jq 'del(.config.orchestrator_usd_per_turn)' >"$TEST_TMPDIR/plan.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" '| wave 1 | 44 | $1.10 | $2.20 | 44 turns x $0.025 a turn |'
}

test_the_approval_shows_expected_files_and_warns_once_per_ticket_without_them() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].expected_files = ["src/up/", "tests/up.sh"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "| Expected files |"
  assert_contains "$out" '| `src/up/`, `tests/up.sh` |'
  assert_contains "$out" "| none declared |"
  # A blank line separates the table from the warning, so it isn't read as a table row.
  assert_eq "" "$(printf '%s\n' "$out" | grep -B1 'runs alone' | head -1)" "blank line before the warning"
  assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'runs alone')" "one warning, for the undeclared ticket"
  assert_contains "$out" "#11 runs alone: no expected files, so it's treated as touching everything. Name its files to let it share a wave."
  # The Wave column is gone; the headings keep the grouping.
  assert_not_contains "$out" "| Wave |"
  assert_contains "$out" "### Wave 2"
  # A fully declared plan prints no warning.
  jq '.tickets["11"].expected_files = ["src/billing/"]' "$TEST_TMPDIR/d2.json" >"$TEST_TMPDIR/d3.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d3.json") >"$TEST_TMPDIR/plan3.json"
  out=$(plan render "$TEST_TMPDIR/plan3.json")
  assert_not_contains "$out" "runs alone"
  assert_not_contains "$out" "none declared"
}

# --------------------------------------------------------------- overrides

test_a_plan_step_override_changes_the_plan_but_not_the_committed_config() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  local before=
  before=$(config_sum)
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" \
    --set max_agents=2 --set context.drain_percent=35) >"$TEST_TMPDIR/plan.json"
  assert_eq 2 "$(jq .max_agents "$TEST_TMPDIR/plan.json")"
  assert_eq 35 "$(jq .config.context.drain_percent "$TEST_TMPDIR/plan.json")"
  assert_eq '{"value":2,"project":5}' "$(jq -c .overrides.max_agents "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "| max_agents | 2 (this run only; project: 5) |"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
  assert_eq 2 "$(state_get .plan.max_agents)"
  assert_eq 35 "$(state_get .plan.config.context.drain_percent)"
  assert_eq "$before" "$(config_sum)" "config.yml unchanged"
  assert_eq "" "$(git -C "$PROJECT" status --porcelain)" "nothing committed changed"
}

test_an_override_during_the_run_changes_the_state_file_but_not_the_config() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
  local before=
  before=$(config_sum)
  "$SCRIPTS/state.sh" override "$RUN_DIR" attempts_per_ticket 3
  "$SCRIPTS/state.sh" override "$RUN_DIR" attempts_per_ticket 4
  assert_eq 4 "$(state_get .plan.attempts_per_ticket)" "the sweep reads this"
  assert_eq 4 "$(state_get .plan.config.attempts_per_ticket)"
  assert_eq '{"value":4,"project":2}' "$(state_get '.plan.overrides.attempts_per_ticket | tojson')"
  "$SCRIPTS/state.sh" override "$RUN_DIR" overrun_allowance_percent 50
  assert_eq 15 "$(state_get .plan.budget_usd)" "budget follows the overrun allowance (10 + 50%)"
  assert_eq "$before" "$(config_sum)" "config.yml unchanged"
  assert_eq 2 "$(cd "$PROJECT" && config get attempts_per_ticket)"
  assert_eq "" "$(git -C "$PROJECT" status --porcelain)" "nothing committed changed"
}

test_an_override_of_an_unknown_key_or_with_the_wrong_type_is_refused() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  assert_status 1 sh -c "cd '$PROJECT' && '$SCRIPTS/plan.sh' build --draft '$TEST_TMPDIR/draft.json' --set nope=1"
  assert_status 1 sh -c "cd '$PROJECT' && '$SCRIPTS/plan.sh' build --draft '$TEST_TMPDIR/draft.json' --set max_agents=many"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
  local before=
  before=$(state_sum)
  assert_status 1 "$SCRIPTS/state.sh" override "$RUN_DIR" max_agents -1
  assert_status 1 "$SCRIPTS/state.sh" override "$RUN_DIR" nope 3
  local err=
  err=$("$SCRIPTS/state.sh" override "$RUN_DIR" max_agents.x 3 2>&1 || true)
  assert_contains "$err" "max_agents.x is not a setting"
  assert_eq "$before" "$(state_sum)" "state file untouched"
}

# ----------------------------------------------------------------- refusal

test_a_ticket_outside_the_approved_scope_is_refused_at_dispatch() {
  trap kill_workers EXIT
  init_run
  local pid= before=
  pid=$(start_worker)
  # Even with an entry slipped into tickets, scope is what was approved.
  "$SCRIPTS/state.sh" update "$RUN_DIR" '.tickets["99"] = .tickets["10"]'
  before=$(state_sum)
  assert_status 4 "$SCRIPTS/state.sh" dispatch "$RUN_DIR" 99 "$pid"
  assert_eq "$before" "$(state_sum)" "state file untouched"
  assert_status 4 "$SCRIPTS/state.sh" in-scope "$RUN_DIR" 99
  assert_status 0 "$SCRIPTS/state.sh" in-scope "$RUN_DIR" 10
  "$SCRIPTS/state.sh" dispatch "$RUN_DIR" 10 "$pid"
  assert_eq in_flight "$(state_get '.tickets["10"].status')"
}

test_run_ticket_never_launches_a_worker_outside_the_approved_scope() {
  init_run
  mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/wt"
  printf '#!/bin/sh\ntouch "%s/claude-ran"\n' "$TEST_TMPDIR" >"$TEST_TMPDIR/bin/claude"
  chmod +x "$TEST_TMPDIR/bin/claude"
  printf 'Build it.\n' >"$TEST_TMPDIR/prompt.md"
  local got=0
  PATH="$TEST_TMPDIR/bin:$PATH" "$SCRIPTS/run-ticket.sh" --run-dir "$RUN_DIR" --ticket 99 \
    --prompt-file "$TEST_TMPDIR/prompt.md" --workdir "$TEST_TMPDIR/wt" \
    --estimate-usd 1 --expected-minutes 10 >/dev/null 2>"$TEST_TMPDIR/err" || got=$?
  assert_eq 4 "$got" "exit status"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "not in the approved scope"
  [ ! -e "$RUN_DIR/workers/99.1" ] || fail "a worker folder was created"
  [ ! -e "$TEST_TMPDIR/claude-ran" ] || fail "claude ran"
}

# ---------------------------------------------- the suite from recorded checks (#98)

# record_checks: CODING_STANDARDS.md as setup leaves it, with two proven checks.
record_checks() {
  cat >"$PROJECT/CODING_STANDARDS.md" <<'MD'
# Coding standards

## Always ask

- New dependencies

## Checks

- `sh test.sh`: proven to fail on 2026-11-01, breaking: flipped an assertion
- `sh lint.sh`: proven to fail on 2026-11-01, breaking: added an unused variable
MD
}

test_with_checks_recorded_the_suite_runs_them_and_the_approval_shows_it() {
  make_project
  record_checks
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq "( sh test.sh ) && ( sh lint.sh )" "$(jq -r .suite_command "$TEST_TMPDIR/plan.json")"
  assert_eq recorded "$(jq -r .suite_source "$TEST_TMPDIR/plan.json")"
  assert_eq '["sh test.sh","sh lint.sh"]' "$(jq -c .recorded_checks.commands "$TEST_TMPDIR/plan.json")"
  local view=
  view=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$view" "### Suite command"
  assert_contains "$view" '`( sh test.sh ) && ( sh lint.sh )`: the recorded checks (`sh test.sh`, `sh lint.sh`'
  # The suite really runs them: red when one is.
  printf 'exit 0\n' >"$PROJECT/test.sh"; printf 'exit 1\n' >"$PROJECT/lint.sh"
  if (cd "$PROJECT" && sh -c "$(jq -r .suite_command "$TEST_TMPDIR/plan.json")"); then fail "the suite ignored a red check"; fi
  # It reaches the state file, where wave.sh merge reads it.
  "$SCRIPTS/state.sh" init "$RUN_DIR" "$TEST_TMPDIR/plan.json"
  assert_eq "( sh test.sh ) && ( sh lint.sh )" "$(jq -r .plan.suite_command "$RUN_DIR/state.json")"
  assert_eq recorded "$(jq -r .plan.suite_source "$RUN_DIR/state.json")"
}

test_a_different_suite_command_is_shown_as_a_change_to_approve() {
  make_project
  record_checks
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.suite_command = "make everything"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq "make everything" "$(jq -r .suite_command "$TEST_TMPDIR/plan.json")"
  assert_eq changed "$(jq -r .suite_source "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" \
    '**Changed from the recorded checks:** this run'"'"'s suite is `make everything`; the recorded checks (`sh test.sh`, `sh lint.sh`) run `( sh test.sh ) && ( sh lint.sh )`. Approve the change'
  # Naming the recorded suite itself is no change.
  jq '.suite_command = "( sh test.sh ) && ( sh lint.sh )"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d3.json"
  assert_eq recorded "$(cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d3.json" | jq -r .suite_source)"
}

test_with_no_checks_recorded_the_plan_says_it_fell_back_and_names_what_was_found() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.suite_command = "npm test" | .suite_found = "package.json scripts.test"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq discovered "$(jq -r .suite_source "$TEST_TMPDIR/plan.json")"
  assert_eq false "$(jq -r .recorded_checks.recorded "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" \
    'No recorded checks (no CODING_STANDARDS.md): found `npm test` in package.json scripts.test.'
  # And with nothing found either, the approval says so rather than staying quiet.
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan2.json"
  assert_eq none "$(jq -r .suite_source "$TEST_TMPDIR/plan2.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan2.json")" "**None.** No recorded checks (no CODING_STANDARDS.md)"
}

test_standards_names_the_file_the_checks_are_read_from() {
  make_project
  record_checks
  mv "$PROJECT/CODING_STANDARDS.md" "$TEST_TMPDIR/standards.md"
  write_draft "$TEST_TMPDIR/draft.json"
  assert_eq recorded "$(cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" --standards "$TEST_TMPDIR/standards.md" | jq -r .suite_source)"
}

test_build_refuses_a_ticket_with_no_blocked_by_and_accepts_an_empty_list() {
  write_draft "$TEST_TMPDIR/draft.json"
  jq 'del(.tickets["11"].blocked_by)' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  local rc=0
  "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/d2.json" >"$TEST_TMPDIR/out" 2>"$TEST_TMPDIR/err" || rc=$?
  assert_eq 1 "$rc" "build exit"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "ticket 11 has no blocked_by"
  "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/draft.json" >/dev/null
}

test_a_tickets_areas_in_the_draft_reach_the_plan() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets |= with_entries(.value.areas = ["billing"])' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '["billing"]' "$(jq -c '[.tickets[].areas] | unique | .[0]' "$TEST_TMPDIR/plan.json")"
}

# Areas through the real plan path (#77): the plan step's draft records
# expected_files; gate-plan.sh propose turns them into areas and gate
# settings; plan.sh build carries both into the plan.
test_a_draft_with_expected_files_lands_its_area_and_gate_setting_in_the_plan() {
  make_project
  printf 'areas:\n  billing:\n    paths: [src/billing/]\n    gates: [risk]\n' >"$PROJECT/.artisan-agent/config.yml"
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].expected_files = ["src/uploads/"] | .tickets["11"].expected_files = ["src/billing/tab.sh", "tests/billing.sh"] | del(.gates)' \
    "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && "$SCRIPTS/gate-plan.sh" propose "$TEST_TMPDIR/d2.json") >/dev/null
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '["billing"]' "$(jq -c '.tickets["11"].areas' "$TEST_TMPDIR/plan.json")"
  assert_eq 'false' "$(jq '.tickets["10"] | has("areas")' "$TEST_TMPDIR/plan.json")"
  assert_eq '[{"kind":"risk","after":"11","tests":["area:billing"]}]' \
    "$(jq -c '[.gates[] | select(.kind == "risk")]' "$TEST_TMPDIR/plan.json")"
}

# ------------------------------------------------------------ Human checks (#156)

test_build_flags_an_agent_criterion_that_needs_a_person_and_the_plan_is_not_approvable() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].acceptance = ["retries twice", "the retry banner looks right in game"]' \
    "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[{"ticket":"10","criterion":"the retry banner looks right in game","phrase":"in game"}]' \
    "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Needs your attention"
  assert_contains "$out" "| #10 (Retry failed uploads) | the retry banner looks right in game | \"in game\" |"
  assert_contains "$out" "Not approvable yet"
  assert_not_contains "$out" "Approve as shown"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
}

test_build_records_an_override_and_the_plan_becomes_approvable() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].acceptance = ["the retry banner looks right in game"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  assert_status 1 "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/d2.json" --config "$PROJECT/.artisan-agent/config.yml" \
    --override-human-check 10 "looks right in game"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json" \
    --override-human-check 10 "looks right in game" --why "a screenshot test covers it") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_eq "the retry banner looks right in game|a screenshot test covers it" \
    "$(jq -r '.human_check_overrides[] | "\(.criterion)|\(.why)"' "$TEST_TMPDIR/plan.json")"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "| #10 | the retry banner looks right in game | a screenshot test covers it |"
  assert_contains "$out" "Approve as shown"
  assert_contains "$out" "| human_check_phrases | none |"
}

# ------------------------------------------------- merge-gate flags (#213)

# Real wordings: the first three need CI, the full suite or a PR and the
# verifier would judge them; the next two the verifier already leaves to the
# merge gate (#174); the rest name CI or the suite only in passing.
MG_CRITERIA='["CI green on this ticket'"'"'s branch", "All tests pass on CI", "The full suite passes",
  "CI is green", "The PR shows the review notes",
  "`merge-gate.sh` prints the CI run'"'"'s URL", "the script'"'"'s CI mode prints the summary",
  "The existing plan, to-plan, gate and gate-action tests pass, changed only where they expect the removed line",
  "No rework ticket the plugin opens contains a full-suite criterion",
  "The merge gate runs the full suite", "The docs describe the whole suite", "The PR is merged at the end gate",
  "Tests pass on the PR", "The pull request description lists the tickets"]'

test_build_flags_a_criterion_that_needs_ci_a_pr_or_the_full_suite_and_the_plan_is_not_approvable() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq --argjson c "$MG_CRITERIA" '.tickets["10"].acceptance = $c' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[["CI green on this ticket'"'"'s branch","CI"],["All tests pass on CI","CI"],["The full suite passes","the full suite"],["Tests pass on the PR","a pull request"]]' \
    "$(jq -c '[.merge_gate_flags[] | select(.ticket == "10") | [.criterion, .needs]]' "$TEST_TMPDIR/plan.json")"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Already checked by the merge gate"
  assert_contains "$out" "| #10 (Retry failed uploads) | The full suite passes | the full suite |"
  assert_contains "$out" "Drop it, or reword it"
  assert_contains "$out" "Not approvable yet: 4 criteria the merge gate already checks (above)."
  assert_not_contains "$out" "Approve as shown"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
}

test_build_clears_merge_gate_flags_reworded_dropped_or_overridden_with_a_reason() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  # Reworded to #174's form, dropped, and kept with a reason.
  jq '.tickets["10"].acceptance = ["CI is green", "retries twice", "All tests pass on CI"]' \
    "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  assert_status 1 "$SCRIPTS/plan.sh" build --draft "$TEST_TMPDIR/d2.json" --config "$PROJECT/.artisan-agent/config.yml" \
    --override-merge-gate 10 "All tests pass on CI"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json" \
    --override-merge-gate 10 "pass on CI" --why "this ticket adds the CI job itself") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .merge_gate_flags "$TEST_TMPDIR/plan.json")"
  assert_eq "All tests pass on CI|this ticket adds the CI job itself" \
    "$(jq -r '.merge_gate_overrides[] | "\(.criterion)|\(.why)"' "$TEST_TMPDIR/plan.json")"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Merge-gate overrides"
  assert_contains "$out" "| #10 | All tests pass on CI | this ticket adds the CI job itself |"
  assert_contains "$out" "Approve as shown"
  (cd "$PROJECT" && "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json") >/dev/null \
    || fail "state.sh init refused a plan whose merge-gate flag was overridden"
}

# ------------------------------------------------- criteria from the tracker (#160)

put_issue() { # n body
  jq -n --argjson n "$1" --arg b "$2" '{number: $n, title: "t", body: $b, state: "open", labels: []}' >"$FAKE_GH_DIR/issue-$1.json"
}

test_build_reads_a_drafts_missing_acceptance_from_the_issue_and_flags_it() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] retries twice\n- [ ] the banner looks right in game\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '[{"ticket":"10","criterion":"the banner looks right in game","phrase":"in game"}]' \
    "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "Not approvable yet"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
  assert_eq "" "$(cat "$TEST_TMPDIR/err")"
}

test_build_uses_a_drafts_acceptance_as_is_and_takes_no_criteria_from_its_issue() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] the banner looks right in game\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  jq '.tickets["10"].acceptance = ["retries twice"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_eq '["retries twice"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
}

# ------------------------------------------------- playtest checklists (#459)

test_build_flags_a_playtest_checklist_item_the_drafts_acceptance_leaves_out() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] retries twice\n\n## Playtest checklist\n- [ ] the door opens\n- [x] the lamp lights\n\n## Notes\n- [ ] unrelated box\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  jq '.tickets["10"].acceptance = ["retries twice"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '[{"ticket":"10","criterion":"the door opens","phrase":"playtest checklist"},{"ticket":"10","criterion":"the lamp lights","phrase":"playtest checklist"}]' \
    "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_eq '["retries twice"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "| #10 (Retry failed uploads) | the door opens | \"playtest checklist\" |"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
}

test_build_flags_a_playtest_item_once_when_the_draft_already_lists_it() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'**Playtest:**\n- [ ] The door  opens in game\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  jq '.tickets["10"].acceptance = ["retries twice", "the door opens in game"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '1' "$(jq '[.human_check_flags[] | select(.ticket == "10")] | length' "$TEST_TMPDIR/plan.json")"
}

test_a_playtest_item_can_be_overridden_with_a_reason() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Playtest\n- [ ] the door opens\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  jq '.tickets["10"].acceptance = ["retries twice"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json" \
    --override-human-check 10 "the door opens" --why "a unit test shows it") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
}

test_build_succeeds_when_an_issue_cant_be_read_and_names_the_unchecked_tickets() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "#10"
  assert_not_contains "$(cat "$TEST_TMPDIR/err")" "#11"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "not checked"
}

# ------------------------------------------------- criteria from the Agent Brief comment (#172)

BRIEF=$'> *This was generated by AI during triage.*\n\n## Agent Brief\n\n**Acceptance criteria:**\n- [ ] retries twice\n- [ ] it shows a banner\n'

test_build_takes_a_comment_only_tickets_criteria_from_its_agent_brief_and_records_the_source() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## What\nno checkboxes'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  printf '%s' "$BRIEF" >"$FAKE_GH_DIR/comments-10.md"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["retries twice","it shows a banner"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
  assert_eq comment "$(jq -r '.tickets["10"].acceptance_source' "$TEST_TMPDIR/plan.json")"
  assert_eq body "$(jq -r '.tickets["11"].acceptance_source' "$TEST_TMPDIR/plan.json")"
  assert_eq '[]' "$(jq -c .criteria_missing "$TEST_TMPDIR/plan.json")"
}

# #225: a hand-written brief headed "## Agent brief (triage, <date>)" with no
# disclaimer is read as the verifier reads it.
test_build_reads_a_dated_agent_brief_without_the_disclaimer() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## What\nno checkboxes'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  printf '%s' $'## Agent brief (triage, 2026-11-14)\n\n**Acceptance criteria:**\n- [ ] retries twice\n- [ ] it shows a banner\n' \
    >"$FAKE_GH_DIR/comments-10.md"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["retries twice","it shows a banner"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
  assert_eq '[]' "$(jq -c .criteria_missing "$TEST_TMPDIR/plan.json")"
}

test_build_prefers_body_criteria_over_the_agent_brief_comment() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] from the body\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  printf '%s' "$BRIEF" >"$FAKE_GH_DIR/comments-10.md"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["from the body"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
}

test_a_ticket_with_no_criteria_anywhere_makes_the_plan_unapprovable_and_is_named() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## What\nno checkboxes'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["10"]' "$(jq -c .criteria_missing "$TEST_TMPDIR/plan.json")"
  local out="" msg=""
  out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "| #10 (Retry failed uploads) |"
  assert_contains "$out" "Not approvable yet: 1 ticket(s) with no acceptance criteria"
  msg=$("$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json" 2>&1) || true
  assert_contains "$msg" "#10"
  assert_contains "$msg" "Acceptance criteria"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
}

# #480: a draft's hand-written acceptance list does not hide a ticket whose
# body has no checkboxes: verify.sh reads the tracker, so it would refuse.
test_a_drafts_own_acceptance_does_not_hide_a_body_with_no_checkboxes() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].acceptance = ["written by hand from prose"]' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  put_issue 10 $'## What\n**Done when:** it retries'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["10"]' "$(jq -c .criteria_missing "$TEST_TMPDIR/plan.json")"
  assert_eq '["written by hand from prose"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")" "the draft's list is kept"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "Not approvable yet: 1 ticket(s) with no acceptance criteria"
}

# #215: a plan built from to-plan.sh graph takes a ticket's criteria from its
# triage comment, so it is not missing criteria and a Human-check criterion
# there is flagged.
test_a_plan_from_the_graph_has_a_comment_only_tickets_criteria_and_flags_them() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## What\nno checkboxes'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  printf '%s' $'> *This was generated by AI during triage.*\n\n## Agent Brief\n\n**Acceptance criteria:**\n- [ ] retries twice\n- [ ] the banner looks right in game\n' \
    >"$FAKE_GH_DIR/comments-10.md"
  "$SCRIPTS/to-plan.sh" graph --repo owner/repo 10 11 >"$TEST_TMPDIR/graph.json"
  jq --slurpfile g "$TEST_TMPDIR/graph.json" \
    '.tickets |= with_entries(.value.acceptance = $g[0].tickets[.key].acceptance)' \
    "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  # From here the issues can't be read: the plan has only what the graph gave.
  rm "$FAKE_GH_DIR"/issue-*.json
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json" 2>"$TEST_TMPDIR/err"
  assert_eq '["retries twice","the banner looks right in game"]' "$(jq -c '.tickets["10"].acceptance' "$TEST_TMPDIR/plan.json")"
  assert_eq '[]' "$(jq -c .criteria_missing "$TEST_TMPDIR/plan.json")"
  assert_eq '[{"ticket":"10","criterion":"the banner looks right in game","phrase":"in game"}]' \
    "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_not_contains "$(plan render "$TEST_TMPDIR/plan.json")" "with no acceptance criteria"
}

# ------------------------------------------------- measured after merge (#244)

# A fact measured on the run's PR or CI run after merge: no one in the run
# can observe it, so it is flagged the way a Human check is.
test_build_flags_a_criterion_measured_after_merge_and_the_plan_is_not_approvable() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  jq '.tickets["10"].acceptance = ["retries twice", "A PR run'"'"'s wall time is <= 8 min. Give the run id.",
    "wave.sh records each worker'"'"'s wall time", "the plan shows the CI duration estimate when merge_gate is ci"]' \
    "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[{"ticket":"10","criterion":"A PR run'"'"'s wall time is <= 8 min. Give the run id.","phrase":"wall time","after_merge":true}]' \
    "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_eq '[]' "$(jq -c .merge_gate_flags "$TEST_TMPDIR/plan.json")"
  local out=; out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Needs your attention"
  assert_contains "$out" "| #10 (Retry failed uploads) | A PR run's wall time is <= 8 min. Give the run id. | \"wall time\" (measured after merge) |"
  assert_contains "$out" "Not approvable yet: 1 criteria need a person (above)."
  assert_not_contains "$out" "Approve as shown"
  assert_status 1 "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json"
  # The override and reason path, as for a Human check.
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json" \
    --override-human-check 10 "wall time is" --why "the ticket's Human check reads the PR") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .human_check_flags "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "Approve as shown"
}

# ------------------------------------------- an empty worktree_setup in a Node project (#252)

test_a_node_project_with_no_worktree_setup_is_warned_and_still_approvable() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] retries twice\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  echo '{}' >"$PROJECT/package.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  local out=""
  out=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$out" "### Needs your attention"
  assert_contains "$out" '**`worktree_setup` is empty in a Node project.**'
  assert_not_contains "$out" "Not approvable"
  "$SCRIPTS/state.sh" init "$PROJECT/.artisan-agent/runs/r1" "$TEST_TMPDIR/plan.json" \
    || fail "state.sh init refused a plan with only the worktree_setup warning"
}

test_no_worktree_setup_warning_when_it_is_set_or_there_is_no_package_json() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  put_issue 10 $'## Acceptance criteria\n- [ ] retries twice\n'
  put_issue 11 $'## Acceptance criteria\n- [ ] lists invoices\n'
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_not_contains "$(plan render "$TEST_TMPDIR/plan.json")" "worktree_setup\` is empty"
  echo '{}' >"$PROJECT/package.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" --set 'worktree_setup=npm ci') >"$TEST_TMPDIR/plan2.json"
  assert_not_contains "$(plan render "$TEST_TMPDIR/plan2.json")" "worktree_setup\` is empty"
  assert_not_contains "$(plan render "$TEST_TMPDIR/plan2.json")" "### Needs your attention"
}

# ------------------------------------------- a project's own merge gate (#343)

set_host_gate() { # ci|local: the machine's merge_gate, in the test's host.json
  jq -n --arg g "$1" '{merge_gate: $g}' >"$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
}

test_a_projects_merge_gate_beats_the_machines_and_without_one_the_machine_decides() {
  make_project
  set_host_gate ci
  assert_eq ci "$(cd "$PROJECT" && "$SCRIPTS/merge-gate.sh" mode)" "no project setting: the machine's ci"
  printf 'merge_gate: local\n' >>"$PROJECT/.artisan-agent/config.yml"
  assert_eq local "$(cd "$PROJECT" && "$SCRIPTS/merge-gate.sh" mode)" "project local over machine ci"
  # The other way round, and from a linked worktree of the project.
  set_host_gate local
  printf 'max_agents: 5\nmerge_gate: ci\n' >"$PROJECT/.artisan-agent/config.yml"
  git_quiet -C "$PROJECT" worktree add -b wt "$TEST_TMPDIR/wt"
  assert_eq ci "$(cd "$TEST_TMPDIR/wt" && "$SCRIPTS/merge-gate.sh" mode)" "project ci over machine local, from a worktree"
  # Left empty means the machine's setting; a bad value is refused naming the file.
  printf 'merge_gate:\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_eq local "$(cd "$PROJECT" && "$SCRIPTS/merge-gate.sh" mode)" "empty: the machine's local"
  printf 'merge_gate: cloud\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_status 1 sh -c "cd '$PROJECT' && '$SCRIPTS/merge-gate.sh' mode"
}

test_merge_gate_show_names_the_project_config_as_the_source_when_the_project_sets_it() {
  make_project
  set_host_gate ci
  assert_eq "ci $CLAUDE_CONFIG_DIR/artisan-agent/host.json" \
    "$(cd "$PROJECT" && "$SCRIPTS/merge-gate.sh" show | jq -r '"\(.mode) \(.source)"')" "the machine"
  printf 'merge_gate: local\n' >>"$PROJECT/.artisan-agent/config.yml"
  assert_eq "local local $PROJECT/.artisan-agent/config.yml" \
    "$(cd "$PROJECT" && "$SCRIPTS/merge-gate.sh" show | jq -r '"\(.mode) \(.setting) \(.source)"')" "the project"
}

test_config_knows_merge_gate_and_its_default_is_empty() {
  assert_eq null "$(config defaults | jq -c .merge_gate)" "default"
  make_project
  printf 'merge_gate: local\n' >>"$PROJECT/.artisan-agent/config.yml"
  assert_eq '"local"' "$(cd "$PROJECT" && config get merge_gate)"
}

test_a_local_merge_gate_warns_of_checks_that_never_run_locally() {
  make_project
  cat >"$PROJECT/CODING_STANDARDS.md" <<'MD'
# Coding standards

## Checks

- `sh test.sh`: proven to fail on 2026-11-01, breaking: flipped an assertion
- `sh e2e.sh`: proven to fail on 2026-11-01, breaking: a wrong label (runs_locally: never)
MD
  write_draft "$TEST_TMPDIR/draft.json"
  set_host_gate local
  printf 'ci_gate:\n  workflow: ci.yml\n' >>"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '["sh e2e.sh"]' "$(jq -c '[.local_gate_skipped_checks[].command]' "$TEST_TMPDIR/plan.json")"
  local view=
  view=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$view" "sh e2e.sh"
  assert_contains "$view" "needs: ci"
  assert_contains "$view" "runs locally, and this machine can"
  assert_contains "$view" "this machine's host.json"
  # On a CI gate those checks run, so there is nothing to warn of.
  set_host_gate ci
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c '.local_gate_skipped_checks' "$TEST_TMPDIR/plan.json")"
  assert_not_contains "$(plan render "$TEST_TMPDIR/plan.json")" "needs: ci"
}

test_the_plan_names_the_merge_gate_mode_and_where_it_came_from() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  set_host_gate ci
  printf 'merge_gate: local\n' >>"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "The merge gate runs locally, set by the project config"
  assert_eq null "$(jq -c .merge_gate "$TEST_TMPDIR/plan.json")" "the ci record is untouched"
  printf 'max_agents: 5\n' >"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "The merge gate runs on CI, set by this machine's host.json"
}

test_the_plan_says_what_auto_chose_without_a_gate_workflow() {
  make_project
  record_checks
  printf -- '- `sh e2e.sh`: x (needs: ci)\n' >>"$PROJECT/CODING_STANDARDS.md"
  write_draft "$TEST_TMPDIR/draft.json"
  rm -f "$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  local view=
  view=$(plan render "$TEST_TMPDIR/plan.json")
  assert_contains "$view" 'The merge gate runs locally, set by the default (`auto`: CI with a recorded gate workflow, else local).'
  assert_contains "$view" 'record a gate workflow (`ci_gate.workflow` in `.artisan-agent/config.yml`)'
}

test_the_plan_flags_a_check_nothing_can_run_with_no_gate_workflow() {
  make_project
  record_checks
  printf -- '- `sh e2e.sh`: x (needs: ci)\n' >>"$PROJECT/CODING_STANDARDS.md"
  write_draft "$TEST_TMPDIR/draft.json"
  local mode= view=
  for mode in local ci; do
    set_host_gate "$mode"
    (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
    assert_eq '[{"command":"sh e2e.sh","needs":["ci"],"missing":["ci"]}]' \
      "$(jq -c '[.unrunnable_checks[] | {command, needs, missing}]' "$TEST_TMPDIR/plan.json")" "$mode gate"
    assert_eq '[]' "$(jq -c .local_gate_skipped_checks "$TEST_TMPDIR/plan.json")" "no CI run covers it"
    view=$(plan render "$TEST_TMPDIR/plan.json")
    assert_contains "$view" "### Needs your attention"
    assert_contains "$view" "can't run \`sh e2e.sh\`"
    assert_contains "$view" "every attempt of every ticket fails"
    assert_contains "$view" 'record a gate workflow (`ci_gate.workflow`'
    assert_contains "$view" "unproven with a waiver"
    assert_contains "$view" 'No machine can declare `ci`'
  done
  printf 'ci_gate:\n  workflow: ci.yml\n' >>"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .unrunnable_checks "$TEST_TMPDIR/plan.json")" "a gate workflow covers it"
}

test_a_project_that_gates_on_ci_with_no_gate_workflow_is_refused_at_the_plan_step() {
  make_project
  write_draft "$TEST_TMPDIR/draft.json"
  set_host_gate local
  printf 'merge_gate: ci\n' >>"$PROJECT/.artisan-agent/config.yml"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "**No gate workflow recorded.**"
}

test_the_approval_shows_the_verifiers_deadline_and_where_it_comes_from() {
  make_project
  record_checks
  write_draft "$TEST_TMPDIR/draft.json"
  # No earlier run measured the checks: the fixed value, said so.
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq default "$(jq -r .verifier_deadline.source "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "### Verifier deadline"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "Each verifier gets 30 minutes"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "source: default"
  # Earlier runs measured both checks: measured time plus the criteria allowance.
  local h="$TEST_TMPDIR/runs"
  mkdir -p "$h/old/verify/checks"
  jq -n '{recorded: true, results: [{command: "sh test.sh", seconds: 240}, {command: "sh lint.sh", seconds: 60}]}' >"$h/old/verify/checks/1.1.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json" --history "$h") >"$TEST_TMPDIR/plan.json"
  assert_eq measured "$(jq -r .verifier_deadline.source "$TEST_TMPDIR/plan.json")"
  assert_eq 300 "$(jq -r .verifier_deadline.measured_seconds "$TEST_TMPDIR/plan.json")"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "source: measured"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "measured checks 300 s"
}

test_the_approval_shows_a_plans_own_verifier_minutes_as_the_deadline_source() {
  make_project
  record_checks
  write_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") | jq '.verifier = {minutes: 20}' >"$TEST_TMPDIR/plan.json"
  assert_contains "$(plan render "$TEST_TMPDIR/plan.json")" "Each verifier gets 40 minutes (source: the plan's own \`verifier.minutes\` of 20, doubled"
}

# #614: "end gate only" stored as gates: [] still places the end gate; only
# gate-plan.sh remove end (end_gate_removed: true) builds a plan without one.
test_a_draft_with_no_gates_builds_a_plan_with_the_end_gate_placed() {
  make_project
  tiny_draft "$TEST_TMPDIR/draft.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/draft.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[{"kind":"end"}]' "$(jq -c .gates "$TEST_TMPDIR/plan.json")"
  jq 'del(.gates) | .route = "bug"' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d2.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d2.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[{"kind":"end","doubles_as_slice":true,"bug":true}]' "$(jq -c .gates "$TEST_TMPDIR/plan.json")"
  jq '.end_gate_removed = true' "$TEST_TMPDIR/draft.json" >"$TEST_TMPDIR/d3.json"
  (cd "$PROJECT" && plan build --draft "$TEST_TMPDIR/d3.json") >"$TEST_TMPDIR/plan.json"
  assert_eq '[]' "$(jq -c .gates "$TEST_TMPDIR/plan.json")"
}

# Test selection (#837, ADR 0008): on by default; shadow and off are the other
# modes, and any other value is refused naming the key. selected_tests_command
# is empty until project setup records a proven one.
test_config_reads_test_selection_and_selected_tests_command() {
  assert_eq '"on"' "$(config defaults | jq -c .test_selection)" "default mode"
  assert_eq null "$(config defaults | jq -c .selected_tests_command)" "no command by default"
  make_project
  printf 'test_selection: shadow\nselected_tests_command: bash tests/run.sh {tests}\n' >>"$PROJECT/.artisan-agent/config.yml"
  assert_eq '"shadow"' "$(cd "$PROJECT" && config get test_selection)"
  assert_eq '"bash tests/run.sh {tests}"' "$(cd "$PROJECT" && config get selected_tests_command)"
  local err=
  printf 'test_selection: sometimes\n' >"$PROJECT/.artisan-agent/config.yml"
  assert_status 1 config show --file "$PROJECT/.artisan-agent/config.yml"
  err=$(config show --file "$PROJECT/.artisan-agent/config.yml" 2>&1 || true)
  assert_contains "$err" "test_selection must be on, shadow or off, not sometimes"
}
