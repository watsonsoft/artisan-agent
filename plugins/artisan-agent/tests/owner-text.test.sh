# whole-tree rule: no plugin file names the owner's login or PC as an example or default
# Static check (#563): the plugin ships to every Artisan, so its examples,
# defaults and test fixtures use placeholders, not this repo owner's GitHub
# login or home PC. The author field in plugin.json and the changelog's history
# are the exceptions. Tests of this repo's own CI workflow live at repo level
# (tests/ at the repo root), not in the plugin.
# Bash 3.2-safe: grep only.

# Built from parts so this file doesn't match itself.
OWNER_TEXT="arathian""evasion|home""-wsl|swifter""zwift|the home ""PC|awa""ts"

# plugin.json's author line is the one place the login belongs.
owner_text_hits() {
  (cd "$PLUGIN_ROOT" && grep -rnIiE "$OWNER_TEXT" . --exclude=CHANGELOG.md || true) \
    | grep -vE '^\./\.claude-plugin/plugin\.json:[0-9]+: +"name": "arathian''evasion"$' || true
}

test_no_plugin_file_names_the_owner_login_or_pc() {
  local hits=
  hits=$(owner_text_hits)
  [ -z "$hits" ] || fail "plugin files name the owner's login or PC:
$hits"
}

test_plugin_json_names_the_owner_only_as_author() {
  local n=
  n=$(grep -ciE "arathian""evasion" "$PLUGIN_ROOT/.claude-plugin/plugin.json" || true)
  assert_eq 1 "$n" "plugin.json names the owner once, as its author"
}

test_this_repo_workflow_tests_are_not_in_the_plugin() {
  local hits=
  hits=$(grep -lE 'script-tests\.yml' "$TESTS_DIR"/*.test.sh || true)
  [ -z "$hits" ] || fail "plugin tests read this repo's gate workflow; they belong in the repo's tests/:
$hits"
}
