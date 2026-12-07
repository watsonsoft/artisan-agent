# Config defaults from the Agent standards repo (#545): project, else the
# standards repo's .artisan-agent/config.yml, else the plugin default.

. "$TESTS_DIR/helpers/run-state.sh"

config() { "$SCRIPTS/config.sh" "$@"; }

commit_all() { # dir message
  git_quiet -C "$1" add -A
  git_quiet -C "$1" -c user.name=t -c user.email=t@example.com commit -m "$2"
}

# setup_standards [default-branch]: a standards repo and a project config file.
setup_standards() {
  export ARTISAN_TEAM_CACHE="$TEST_TMPDIR/teamcache" ARTISAN_TEAM_URL_BASE="$TEST_TMPDIR/teamsrc/"
  SRC="$TEST_TMPDIR/teamsrc/acme/standards"
  FILE="$TEST_TMPDIR/config.yml"
  mkdir -p "$SRC/.artisan-agent"
  git_quiet -C "$SRC" init
  git -C "$SRC" symbolic-ref HEAD "refs/heads/${1:-main}"
  printf 'max_agents: 9\nsweep_minutes: 7\ncontext:\n  drain_percent: 11\n' >"$SRC/.artisan-agent/config.yml"
  commit_all "$SRC" "standards"
  printf 'agent_standards_repo: acme/standards\nsweep_minutes: 3\nmax_agents:\n' >"$FILE"
}

test_a_key_the_project_leaves_empty_takes_the_standards_value_before_the_default() {
  setup_standards
  local c=
  c=$(config show --file "$FILE")
  assert_eq 9 "$(jq .max_agents <<<"$c")" "empty in the project"
  assert_eq 3 "$(jq .sweep_minutes <<<"$c")" "the project's own wins"
  assert_eq 11 "$(jq .context.drain_percent <<<"$c")" "left out, nested"
  assert_eq 50 "$(jq .context.review_percent <<<"$c")" "neither sets it"
  assert_eq 9 "$(config get max_agents --file "$FILE")"
}

test_team_guardrails_repo_is_read_as_an_alias() {
  setup_standards
  printf 'team_guardrails_repo: acme/standards\n' >"$FILE"
  assert_eq 9 "$(config get max_agents --file "$FILE")"
  assert_eq '"acme/standards"' "$(config get agent_standards_repo --file "$FILE")"
  printf 'agent_standards_repo: acme/standards\n' >"$FILE"
  assert_eq '"acme/standards"' "$(config get team_guardrails_repo --file "$FILE")"
  printf 'agent_standards_repo: acme/standards\nteam_guardrails_repo: acme/old\n' >"$FILE"
  assert_eq '"acme/standards"' "$(config get team_guardrails_repo --file "$FILE")" "the new name wins"
}

test_the_default_branch_is_read_whatever_its_name() {
  setup_standards trunk
  assert_eq 9 "$(config get max_agents --file "$FILE")"
}

test_the_cached_clone_is_read_until_a_fetch() {
  setup_standards
  config show --file "$FILE" >/dev/null
  printf 'max_agents: 2\n' >"$SRC/.artisan-agent/config.yml"
  commit_all "$SRC" "change"
  assert_eq 9 "$(config get max_agents --file "$FILE")" "cached"
  assert_eq 2 "$(config show --fetch --file "$FILE" | jq .max_agents)" "fetched"
}

test_project_only_leaves_the_standards_repo_out() {
  setup_standards
  assert_eq 5 "$(config get max_agents --project-only --file "$FILE")"
}

test_a_standards_repo_without_a_config_changes_nothing() {
  setup_standards
  git_quiet -C "$SRC" rm -r .artisan-agent
  commit_all "$SRC" "no config"
  assert_eq 5 "$(config get max_agents --file "$FILE")"
}

test_an_unreachable_standards_repo_warns_and_uses_the_plugin_default() {
  setup_standards
  printf 'agent_standards_repo: acme/missing\n' >"$FILE"
  local out=
  out=$(config get max_agents --file "$FILE" 2>"$TEST_TMPDIR/err")
  assert_eq 5 "$out"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "acme/missing"
}

test_a_wrong_type_in_the_standards_config_names_the_standards_repo() {
  setup_standards
  printf 'max_agents: many\n' >"$SRC/.artisan-agent/config.yml"
  commit_all "$SRC" "bad"
  assert_status 1 config show --file "$FILE"
  assert_contains "$(config show --file "$FILE" 2>&1 || true)" "acme/standards"
}
