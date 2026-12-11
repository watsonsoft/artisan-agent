# Machine-level setup, tested only against a fake HOME / CLAUDE_CONFIG_DIR under $TEST_TMPDIR.

SCRIPT="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh"

seed_machine() { # builds a fake machine: stale installs, copies, overrides
  export HOME="$TEST_TMPDIR/home"
  export CLAUDE_CONFIG_DIR="$HOME/.claude"
  export ARTISAN_CLAUDE_BIN="$TEST_TMPDIR/claude-stub"
  export GIT_CONFIG_GLOBAL=/dev/null
  mkdir -p "$CLAUDE_CONFIG_DIR/skills/tdd" "$CLAUDE_CONFIG_DIR/skills/implement-plan" \
    "$CLAUDE_CONFIG_DIR/skills/debate-me" "$CLAUDE_CONFIG_DIR/skills/mine" \
    "$CLAUDE_CONFIG_DIR/plugins" "$TEST_TMPDIR/proj"
  echo tdd >"$CLAUDE_CONFIG_DIR/skills/tdd/SKILL.md"
  echo ip >"$CLAUDE_CONFIG_DIR/skills/implement-plan/SKILL.md"
  echo dm >"$CLAUDE_CONFIG_DIR/skills/debate-me/SKILL.md"
  echo mine >"$CLAUDE_CONFIG_DIR/skills/mine/SKILL.md"
  cat >"$CLAUDE_CONFIG_DIR/settings.json" <<JSON
{"theme": "dark", "skillOverrides": {"tdd": "off", "mine": "off", "other": "name-only"}}
JSON
  cat >"$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" <<JSON
{"version": 2, "plugins": {
  "artisan-agent@artisan-agent": [
    {"scope": "user", "installPath": "/x", "version": "0.1.0"},
    {"scope": "project", "projectPath": "$TEST_TMPDIR/proj", "installPath": "/y", "version": "1.2.3"}]}}
JSON
  cat >"$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" <<JSON
{"claude-plugins-official": {"source": {"source": "github", "repo": "anthropics/claude-plugins-official"}, "autoUpdate": true},
 "artisan-agent": {"source": {"source": "github", "repo": "watsonsoft/artisan-agent"}}}
JSON
  printf '#!/bin/sh\necho "$PWD $*" >>"%s/claude-calls"\n' "$TEST_TMPDIR" >"$ARTISAN_CLAUDE_BIN"
  chmod +x "$ARTISAN_CLAUDE_BIN"
}

snapshot() { (cd "$HOME" && find . -type f -not -path './.claude/artisan-agent/.git/*' | sort | xargs cksum); }

test_init_creates_individual_home_as_git_repo_and_is_a_noop_on_rerun() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local h="$CLAUDE_CONFIG_DIR/artisan-agent"
  [ -d "$h/.git" ] || fail "no git repo"
  [ -f "$h/CODING_STANDARDS.md" ] && [ -f "$h/PRODUCT_STANDARDS.md" ] || fail "standards missing"
  [ -f "$h/satisfaction.jsonl" ] && [ ! -s "$h/satisfaction.jsonl" ] || fail "satisfaction record not empty"
  assert_contains "$(cat "$h/CODING_STANDARDS.md")" "## Always ask"
  assert_eq "" "$(git -C "$h" status --porcelain)" "home committed"
  local before= after= out=
  before=$(snapshot); out=$("$SCRIPT" init); after=$(snapshot)
  assert_eq "$before" "$after" "rerun changed files"
  assert_contains "$out" "unchanged: individual home"
}

test_init_never_overwrites_existing_standards() {
  seed_machine
  mkdir -p "$CLAUDE_CONFIG_DIR/artisan-agent"
  echo "my taste" >"$CLAUDE_CONFIG_DIR/artisan-agent/CODING_STANDARDS.md"
  "$SCRIPT" init >/dev/null
  assert_eq "my taste" "$(cat "$CLAUDE_CONFIG_DIR/artisan-agent/CODING_STANDARDS.md")"
}

test_auto_update_off_for_official_and_on_for_ours() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local s="$CLAUDE_CONFIG_DIR/settings.json" k="$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json"
  assert_eq "False True dark" "$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1]));e=d["extraKnownMarketplaces"]
print(e["claude-plugins-official"]["autoUpdate"],e["artisan-agent"]["autoUpdate"],d["theme"])' "$s")"
  assert_eq "False True" "$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1]));print(d["claude-plugins-official"]["autoUpdate"],d["artisan-agent"]["autoUpdate"])' "$k")"
}

test_scan_offers_each_seeded_item_and_changes_nothing() {
  seed_machine
  local before= after= out=
  before=$(snapshot); out=$("$SCRIPT" scan); after=$(snapshot)
  assert_eq "$before" "$after" "scan modified files"
  assert_contains "$out" "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj"
  assert_contains "$out" "stale-skill:tdd"
  assert_contains "$out" "override:tdd"
  assert_contains "$out" "plugin-skill:implement-plan"
  assert_contains "$out" "plugin-skill:debate-me"
  case "$out" in *skill:mine*|*override:mine*|*override:other*|*:user:*) fail "offered something that is not stray: $out" ;; esac
}

test_nothing_is_removed_without_a_yes() {
  seed_machine
  "$SCRIPT" scan >/dev/null
  "$SCRIPT" remove >/dev/null 2>&1
  [ -d "$CLAUDE_CONFIG_DIR/skills/tdd" ] || fail "tdd removed with no ids"
  [ ! -e "$TEST_TMPDIR/claude-calls" ] || fail "uninstall ran with no ids"
}

test_remove_moves_skills_to_trash_drops_override_and_uninstalls() {
  seed_machine
  "$SCRIPT" remove stale-skill:tdd plugin-skill:implement-plan plugin-skill:debate-me \
    override:tdd "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj" >/dev/null
  local t="$CLAUDE_CONFIG_DIR/skills/.trash"
  [ ! -e "$CLAUDE_CONFIG_DIR/skills/tdd" ] || fail "tdd still in skills"
  [ -f "$(ls -d "$t"/tdd.*)/SKILL.md" ] || fail "tdd not in trash"
  [ -f "$(ls -d "$t"/implement-plan.*)/SKILL.md" ] || fail "implement-plan not in trash"
  [ -f "$(ls -d "$t"/debate-me.*)/SKILL.md" ] || fail "debate-me not in trash"
  [ -d "$CLAUDE_CONFIG_DIR/skills/mine" ] || fail "unrelated skill touched"
  assert_eq "other mine dark" "$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1]));print(*sorted(d["skillOverrides"],reverse=True),d["theme"])' "$CLAUDE_CONFIG_DIR/settings.json")"
  assert_contains "$(cat "$TEST_TMPDIR/claude-calls")" "$TEST_TMPDIR/proj plugin uninstall artisan-agent@artisan-agent --scope project"
}

# A stub claude that records whether CLAUDE_CONFIG_DIR was in its environment, and its value.
stub_recording_config_dir() {
  printf '#!/bin/sh\nif [ "${CLAUDE_CONFIG_DIR+set}" = set ]; then echo "set:$CLAUDE_CONFIG_DIR"; else echo unset; fi >"%s/claude-env"\n' "$TEST_TMPDIR" >"$ARTISAN_CLAUDE_BIN"
}

test_remove_runs_the_cli_without_config_dir_when_the_caller_never_set_it() {
  seed_machine
  stub_recording_config_dir
  local cfg="$CLAUDE_CONFIG_DIR"
  unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID
  # The script reads plugin records from the default $HOME/.claude, which is where seed_machine put them.
  local out=""
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj") || fail "remove failed: $out"
  assert_contains "$out" "uninstalled:"
  assert_eq unset "$(cat "$TEST_TMPDIR/claude-env")" "the CLI must not see CLAUDE_CONFIG_DIR"
  [ "$cfg" = "$HOME/.claude" ] || fail "seed layout changed"
}

test_remove_passes_config_dir_through_when_the_caller_set_it() {
  seed_machine
  stub_recording_config_dir
  unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID
  local out=""
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj") || fail "remove failed: $out"
  assert_contains "$out" "uninstalled:"
  assert_eq "set:$CLAUDE_CONFIG_DIR" "$(cat "$TEST_TMPDIR/claude-env")"
}

test_rescan_after_removal_offers_nothing() {
  seed_machine
  "$SCRIPT" remove stale-skill:tdd plugin-skill:implement-plan plugin-skill:debate-me override:tdd >/dev/null
  assert_eq "project-install" "$("$SCRIPT" scan | cut -f2 | tr '\n' ' ' | sed 's/ $//')" "only the install left"
}

# The stub models the real CLI (checked against claude 2.x in an isolated CLAUDE_CONFIG_DIR):
# a project-scope uninstall succeeds only when run from inside the recorded project path.
seed_gone_project() { # leaves an install whose project folder (two levels deep, one with a space) is gone
  seed_machine
  GONE="$TEST_TMPDIR/deleted parent/proj"
  printf '#!/bin/sh\n[ -d "%s" ] || { echo "not installed in project scope" >&2; exit 1; }\n[ "$PWD" = "%s" ] || { echo "not installed in project scope" >&2; exit 1; }\necho "$PWD $*" >>"%s/claude-calls"\n' "$GONE" "$GONE" "$TEST_TMPDIR" >"$ARTISAN_CLAUDE_BIN"
  python3 -I -c '
import json,sys
p=sys.argv[1]; d=json.load(open(p))
d["plugins"]["artisan-agent@artisan-agent"][1]["projectPath"]=sys.argv[2]
json.dump(d,open(p,"w"))' "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" "$GONE"
}

test_remove_uninstalls_when_project_path_is_gone_and_leaves_no_folder_behind() {
  seed_gone_project
  local out=
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$GONE") || fail "remove failed: $out"
  assert_contains "$out" "uninstalled: artisan-agent@artisan-agent (project)"
  case $out in *"kept: enabledPlugins"*) fail "recreated-folder case must not report a restore" ;; esac
  assert_contains "$(cat "$TEST_TMPDIR/claude-calls")" "$GONE plugin uninstall artisan-agent@artisan-agent --scope project"
  [ ! -e "$GONE" ] || fail "recreated project folder left behind"
  [ ! -e "$TEST_TMPDIR/deleted parent" ] || fail "recreated parent folder left behind"
  [ -d "$TEST_TMPDIR" ] || fail "existing folders must stay"
}

test_remove_keeps_recreated_folder_that_the_uninstall_filled_and_reports_failure_honestly() {
  seed_gone_project
  printf '#!/bin/sh\nmkdir .claude && echo x >.claude/settings.json\n' >"$ARTISAN_CLAUDE_BIN"
  "$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$GONE" 2>"$TEST_TMPDIR/err" >/dev/null || fail "remove failed"
  assert_contains "$(cat "$TEST_TMPDIR/err")" "kept: $GONE is not empty"
  [ -f "$GONE/.claude/settings.json" ] || fail "files the CLI wrote were removed"
  printf '#!/bin/sh\nexit 1\n' >"$ARTISAN_CLAUDE_BIN"
  rm -rf "$GONE"
  if "$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$GONE" >/dev/null 2>&1; then fail "a failing uninstall must fail"; fi
  [ ! -e "$GONE" ] || fail "folder left behind after a failed uninstall"
}

# The real CLI deletes the plugin's enabledPlugins key (and reformats the file) on a project-scope
# uninstall. This stub does the same, from inside the project.
stub_claude_deleting_enabled_key() {
  printf '#!/bin/sh\npython3 -I -c '"'"'import json,sys\nf=sys.argv[1]\nd=json.load(open(f))\nd["enabledPlugins"].pop(sys.argv[2],None)\njson.dump(d,open(f,"w"),indent=4,sort_keys=True)'"'"' "$PWD/.claude/%s" "$3"\n' "$1" >"$ARTISAN_CLAUDE_BIN"
}

test_remove_re_adds_the_enabled_plugins_key_the_uninstall_deleted() {
  seed_machine
  mkdir -p "$TEST_TMPDIR/proj/.claude"
  printf '{"enabledPlugins": {"artisan-agent@artisan-agent": true, "mattpocock-skills@claude-plugins-official": true}, "zeta": 1, "alpha": 2}\n' >"$TEST_TMPDIR/proj/.claude/settings.json"
  stub_claude_deleting_enabled_key settings.json
  local out=
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj") || fail "remove failed: $out"
  assert_contains "$out" "kept: enabledPlugins.artisan-agent@artisan-agent in $TEST_TMPDIR/proj/.claude/settings.json"
  assert_contains "$out" "uninstalled: artisan-agent@artisan-agent (project)"
  assert_eq "True True 1 2" "$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1]));e=d["enabledPlugins"]
print(e["artisan-agent@artisan-agent"],e["mattpocock-skills@claude-plugins-official"],d["zeta"],d["alpha"])' "$TEST_TMPDIR/proj/.claude/settings.json")"
}

# The CLI leaves "enabledPlugins": {} in its own formatting; the restore adds one line and no more.
test_remove_restore_changes_nothing_but_the_added_key() {
  seed_machine
  mkdir -p "$TEST_TMPDIR/proj/.claude"
  printf '#!/bin/sh\nprintf '"'"'{\\n    "zeta": 1,\\n    "enabledPlugins": {},\\n    "alpha": 2\\n}\\n'"'"' >.claude/settings.json\n' >"$ARTISAN_CLAUDE_BIN"
  printf '{"enabledPlugins": {"artisan-agent@artisan-agent": true}}\n' >"$TEST_TMPDIR/proj/.claude/settings.json"
  "$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj" >/dev/null || fail "remove failed"
  assert_eq '{
    "zeta": 1,
    "enabledPlugins": {
        "artisan-agent@artisan-agent": true
    },
    "alpha": 2
}' "$(cat "$TEST_TMPDIR/proj/.claude/settings.json")"
}

test_remove_does_not_add_a_key_the_project_never_had() {
  seed_machine
  mkdir -p "$TEST_TMPDIR/proj/.claude"
  printf '{"enabledPlugins": {"other@x": true}}\n' >"$TEST_TMPDIR/proj/.claude/settings.json"
  stub_claude_deleting_enabled_key settings.json
  local out=
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:project:$TEST_TMPDIR/proj") || fail "remove failed"
  case $out in *"kept: enabledPlugins"*) fail "reported a restore for a key that was never there" ;; esac
  assert_eq "other@x" "$(python3 -I -c 'import json,sys;print(*json.load(open(sys.argv[1]))["enabledPlugins"])' "$TEST_TMPDIR/proj/.claude/settings.json")"
}

test_remove_restores_the_key_in_settings_local_for_local_scope() {
  seed_machine
  mkdir -p "$TEST_TMPDIR/proj/.claude"
  printf '{"enabledPlugins": {"artisan-agent@artisan-agent": true}}\n' >"$TEST_TMPDIR/proj/.claude/settings.local.json"
  stub_claude_deleting_enabled_key settings.local.json
  local out=
  out=$("$SCRIPT" remove "project-install:artisan-agent@artisan-agent:local:$TEST_TMPDIR/proj") || fail "remove failed"
  assert_contains "$out" "kept: enabledPlugins.artisan-agent@artisan-agent in $TEST_TMPDIR/proj/.claude/settings.local.json"
}

# A directory holding only the named tools (as stubs), to stand in for PATH,
# plus the real dirname: the script finds its own directory with it, and
# bash 5.3 (Ubuntu 26.04) refuses the `cd ""` a missing dirname leaves (#406).
path_with() { # dir tool...
  local d=$1 t=; shift; mkdir -p "$d"
  ln -s "$(command -v dirname)" "$d/dirname"
  for t in "$@"; do printf '#!/bin/sh\nexit 0\n' >"$d/$t"; chmod +x "$d/$t"; done
}

test_check_passes_when_jq_and_perl_are_present() {
  path_with "$TEST_TMPDIR/bin" jq perl
  out=$(PATH="$TEST_TMPDIR/bin" /bin/bash "$SCRIPT" check) || fail "check failed with both present"
  assert_contains "$out" "ok: jq and perl"
}

test_check_reports_each_missing_tool_clearly() {
  path_with "$TEST_TMPDIR/nojq" perl
  rc=0; out=$(PATH="$TEST_TMPDIR/nojq" /bin/bash "$SCRIPT" check) || rc=$?
  assert_eq 1 "$rc" "exit status"
  assert_contains "$out" "missing: jq"
  case $out in *"missing: perl"*) fail "perl is present" ;; esac
  path_with "$TEST_TMPDIR/noperl" jq
  rc=0; out=$(PATH="$TEST_TMPDIR/noperl" /bin/bash "$SCRIPT" check) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" "missing: perl"
  path_with "$TEST_TMPDIR/empty"
  out=$(PATH="$TEST_TMPDIR/empty" /bin/bash "$SCRIPT" check) || true
  assert_contains "$out" "missing: jq"
  assert_contains "$out" "missing: perl"
}

test_init_still_sets_up_but_exits_non_zero_when_a_tool_is_missing() {
  seed_machine
  path_with "$TEST_TMPDIR/nojq" perl git python3
  for t in mkdir cat tr sort grep date mv basename; do ln -s "$(command -v $t)" "$TEST_TMPDIR/nojq/$t"; done
  rc=0; out=$(PATH="$TEST_TMPDIR/nojq" /bin/bash "$SCRIPT" init 2>&1) || rc=$?
  assert_contains "$out" "missing: jq"
  [ "$rc" != 0 ] || fail "init must exit non-zero when jq is missing"
  [ -f "$CLAUDE_CONFIG_DIR/artisan-agent/CODING_STANDARDS.md" ] || fail "init must still create the individual home"
}

# ---- merge-batch (#180): host.json's merge_batch, as merge-gate writes merge_gate

test_merge_batch_on_and_off_write_host_json_and_a_second_call_changes_nothing() {
  seed_machine
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json" out=""
  unset ARTISAN_MERGE_BATCH
  out=$("$SCRIPT" merge-batch off)
  assert_contains "$out" "changed: merge_batch is off"
  assert_eq off "$(jq -r .merge_batch "$f")"
  cksum "$f" >"$TEST_TMPDIR/before"
  out=$("$SCRIPT" merge-batch off)
  assert_contains "$out" "unchanged: merge_batch is off"
  cksum "$f" >"$TEST_TMPDIR/after"
  assert_eq "$(cat "$TEST_TMPDIR/before")" "$(cat "$TEST_TMPDIR/after")"
  "$SCRIPT" merge-batch on >/dev/null
  assert_eq on "$(jq -r .merge_batch "$f")"
}

test_merge_batch_keeps_the_other_host_json_keys() {
  seed_machine
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  mkdir -p "$(dirname "$f")"
  echo '{"merge_gate": "local", "x": 1}' >"$f"
  unset ARTISAN_MERGE_BATCH
  "$SCRIPT" merge-batch off >/dev/null
  assert_eq "local 1 off" "$(jq -r '"\(.merge_gate) \(.x) \(.merge_batch)"' "$f")"
}

test_merge_batch_with_an_invalid_value_exits_2_with_usage_and_writes_nothing() {
  seed_machine
  local rc=0 out=""
  out=$("$SCRIPT" merge-batch maybe 2>&1) || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$out" "usage: machine-setup.sh merge-batch [on|off]"
  [ ! -e "$CLAUDE_CONFIG_DIR/artisan-agent/host.json" ] || fail "an invalid value must not write host.json"
  rc=0; "$SCRIPT" merge-batch on off >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

test_merge_batch_with_no_value_prints_the_setting_and_its_source() {
  seed_machine
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json" out=""
  unset ARTISAN_MERGE_BATCH
  out=$("$SCRIPT" merge-batch)
  assert_eq "on default" "$(jq -r '"\(.batch) \(.source)"' <<<"$out")"
  "$SCRIPT" merge-batch off >/dev/null
  out=$("$SCRIPT" merge-batch)
  assert_eq "off $f" "$(jq -r '"\(.batch) \(.source)"' <<<"$out")"
  out=$(ARTISAN_MERGE_BATCH=on "$SCRIPT" merge-batch)
  assert_eq "on ARTISAN_MERGE_BATCH" "$(jq -r '"\(.batch) \(.source)"' <<<"$out")"
}

# ---- local_suite_priority (#248): machine setup leaves it unset (default background)

test_machine_setup_leaves_local_suite_priority_unset() {
  seed_machine
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  unset ARTISAN_MERGE_BATCH ARTISAN_LOCAL_SUITE_PRIORITY
  "$SCRIPT" init >/dev/null 2>&1 || true
  "$SCRIPT" merge-gate local >/dev/null
  "$SCRIPT" merge-batch off >/dev/null
  assert_eq null "$(jq '.local_suite_priority' "$f")"
  assert_eq "background default" "$(ARTISAN_MERGE_GATE=local "$PLUGIN_ROOT/scripts/merge-gate.sh" show | jq -r '"\(.priority) \(.priority_source)"')"
}

# ---- individual voice file and its import (#275)

VOICE_IMPORT_LINE() { echo "@$CLAUDE_CONFIG_DIR/artisan-agent/VOICE_STANDARDS.md"; }
voice_state() { "$SCRIPT" voice-import state | jq -r '"\(.due) \(.state)"'; }

test_init_seeds_the_individual_voice_file_with_the_marked_block_and_commits_it() {
  seed_machine
  local h="$CLAUDE_CONFIG_DIR/artisan-agent"
  "$SCRIPT" init >/dev/null
  [ -f "$h/VOICE_STANDARDS.md" ] || fail "no individual voice file"
  assert_contains "$(cat "$h/VOICE_STANDARDS.md")" "voice-default v1 start"
  assert_eq "" "$(git -C "$h" status --porcelain)" "voice file committed"
  git -C "$h" ls-files --error-unmatch VOICE_STANDARDS.md >/dev/null || fail "voice file not tracked"
}

test_init_leaves_an_existing_voice_file_untouched() {
  seed_machine
  local h="$CLAUDE_CONFIG_DIR/artisan-agent"
  mkdir -p "$h"
  echo "my voice" >"$h/VOICE_STANDARDS.md"
  "$SCRIPT" init >/dev/null
  assert_eq "my voice" "$(cat "$h/VOICE_STANDARDS.md")"
}

test_voice_import_state_is_due_only_with_no_import_line_and_no_decline() {
  seed_machine
  "$SCRIPT" init >/dev/null
  assert_eq "true due" "$(voice_state)"
  printf '@/some/other/VOICE_STANDARDS.md\n' >"$CLAUDE_CONFIG_DIR/CLAUDE.md"
  assert_eq "true due" "$(voice_state)" "another file's import is not ours"
  VOICE_IMPORT_LINE >>"$CLAUDE_CONFIG_DIR/CLAUDE.md"
  assert_eq "false imported" "$(voice_state)"
}

test_voice_import_yes_adds_the_line_once_and_keeps_the_other_content() {
  seed_machine
  "$SCRIPT" init >/dev/null
  printf '# Mine\n\nbe nice\n' >"$CLAUDE_CONFIG_DIR/CLAUDE.md"
  "$SCRIPT" voice-import yes >/dev/null
  "$SCRIPT" voice-import yes >/dev/null
  local f="$CLAUDE_CONFIG_DIR/CLAUDE.md"
  assert_eq 1 "$(grep -cxF "$(VOICE_IMPORT_LINE)" "$f")" "import line count"
  assert_contains "$(cat "$f")" "be nice"
  assert_eq "# Mine" "$(head -1 "$f")"
  assert_eq "false imported" "$(voice_state)"
}

test_voice_import_yes_creates_the_user_claude_md_when_missing() {
  seed_machine
  "$SCRIPT" init >/dev/null
  "$SCRIPT" voice-import yes >/dev/null
  assert_eq "$(VOICE_IMPORT_LINE)" "$(cat "$CLAUDE_CONFIG_DIR/CLAUDE.md")"
}

test_voice_import_no_records_the_decline_keeps_host_json_and_leaves_claude_md_alone() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  echo '{"merge_gate": "local", "x": 1}' >"$f"
  printf 'keep me\n' >"$CLAUDE_CONFIG_DIR/CLAUDE.md"
  "$SCRIPT" voice-import no >/dev/null
  assert_eq "local 1 true" "$(jq -r '"\(.merge_gate) \(.x) \(.voice_import_declined)"' "$f")"
  assert_eq "keep me" "$(cat "$CLAUDE_CONFIG_DIR/CLAUDE.md")"
  assert_eq "false declined" "$(voice_state)"
}

test_voice_import_rejects_an_unknown_argument() {
  seed_machine
  local rc=0
  "$SCRIPT" voice-import maybe >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

test_setup_skill_makes_the_voice_offer_with_its_reach_and_recommends_yes() {
  local s=
  s=$(cat "$PLUGIN_ROOT/skills/setup/SKILL.md")
  assert_contains "$s" "voice-import state"
  assert_contains "$s" "every repo on the machine"
  assert_contains "$s" "repos without Artisan Agent"
  assert_contains "$s" "Recommend yes"
  assert_contains "$s" "voice-import no"
}

test_voice_import_no_fails_and_leaves_no_temp_file_when_host_json_is_invalid() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local d="$CLAUDE_CONFIG_DIR/artisan-agent" rc=0 out=
  echo 'not json' >"$d/host.json"
  out=$("$SCRIPT" voice-import no 2>/dev/null) || rc=$?
  [ "$rc" != 0 ] || fail "reported success on invalid host.json"
  assert_not_contains "$out" "changed:"
  assert_eq "not json" "$(cat "$d/host.json")"
  assert_eq 1 "$(ls "$d" | grep -c '^host.json')" "temp file left behind"
}

# ---- idle compaction offer (#260)

idle_state() { "$SCRIPT" idle-compaction state | jq -r '"\(.due) \(.state)"'; }

test_idle_compaction_state_is_due_when_unset_and_not_declined() {
  seed_machine
  "$SCRIPT" init >/dev/null
  assert_eq "true due" "$(idle_state)"
  echo '{"theme": "dark"}' >"$CLAUDE_CONFIG_DIR/settings.json"
  assert_eq "true due" "$(idle_state)"
}

test_idle_compaction_yes_sets_false_keeps_other_keys_and_repeats_unchanged() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local f="$CLAUDE_CONFIG_DIR/settings.json"
  echo '{"theme": "dark", "env": {"A": "1"}}' >"$f"
  "$SCRIPT" idle-compaction yes >/dev/null
  assert_eq "false dark 1" "$(jq -r '"\(.idleCompaction) \(.theme) \(.env.A)"' "$f")"
  local before=; before=$(cat "$f")
  "$SCRIPT" idle-compaction yes >/dev/null
  assert_eq "$before" "$(cat "$f")"
  assert_eq "false off" "$(idle_state)"
}

test_idle_compaction_yes_creates_settings_json_when_missing() {
  seed_machine
  "$SCRIPT" init >/dev/null
  "$SCRIPT" idle-compaction yes >/dev/null
  assert_eq false "$(jq -r '.idleCompaction' "$CLAUDE_CONFIG_DIR/settings.json")"
}

test_idle_compaction_no_records_decline_keeps_host_json_and_leaves_settings_alone() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local h="$CLAUDE_CONFIG_DIR/artisan-agent/host.json" s="$CLAUDE_CONFIG_DIR/settings.json"
  echo '{"merge_gate": "local", "x": 1}' >"$h"
  echo '{"theme":"dark"}' >"$s"
  "$SCRIPT" idle-compaction no >/dev/null
  assert_eq "local 1 true" "$(jq -r '"\(.merge_gate) \(.x) \(.idle_compaction_declined)"' "$h")"
  assert_eq '{"theme":"dark"}' "$(cat "$s")"
  assert_eq "false declined" "$(idle_state)"
}

test_idle_compaction_explicit_values_are_no_offer_and_never_changed() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local s="$CLAUDE_CONFIG_DIR/settings.json"
  echo '{"idleCompaction": true}' >"$s"
  assert_eq "false on" "$(idle_state)"
  "$SCRIPT" idle-compaction yes >/dev/null
  assert_eq true "$(jq -r '.idleCompaction' "$s")"
  echo '{"idleCompaction": false}' >"$s"
  assert_eq "false off" "$(idle_state)"
  "$SCRIPT" idle-compaction no >/dev/null
  assert_eq false "$(jq -r '.idleCompaction' "$s")"
}

test_idle_compaction_a_non_boolean_value_is_unset_and_yes_replaces_it() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local s="$CLAUDE_CONFIG_DIR/settings.json"
  echo '{"idleCompaction": null, "k": 1}' >"$s"
  assert_eq "true due" "$(idle_state)"
  "$SCRIPT" idle-compaction yes >/dev/null
  assert_eq "false 1" "$(jq -r '"\(.idleCompaction) \(.k)"' "$s")"
}

test_idle_compaction_rejects_an_unknown_argument() {
  seed_machine
  local rc=0
  "$SCRIPT" idle-compaction maybe >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

test_idle_compaction_fails_without_touching_an_invalid_settings_json() {
  seed_machine
  "$SCRIPT" init >/dev/null
  local s="$CLAUDE_CONFIG_DIR/settings.json" rc=0
  echo 'not json' >"$s"
  "$SCRIPT" idle-compaction yes >/dev/null 2>&1 || rc=$?
  [ "$rc" != 0 ] || fail "reported success on invalid settings.json"
  assert_eq "not json" "$(cat "$s")"
}

test_setup_skill_and_drain_reference_name_the_idle_compaction_offer() {
  local s= d=
  s=$(cat "$PLUGIN_ROOT/skills/setup/SKILL.md")
  d=$(cat "$PLUGIN_ROOT/skills/implement-plan/references/context-drain.md")
  assert_contains "$s" "idle-compaction state"
  assert_contains "$s" "idleCompaction"
  assert_contains "$s" "without the cache"
  assert_contains "$s" "while its workers are still running"
  assert_contains "$s" "the idle compaction offer"
  assert_contains "$s" "Recommend yes"
  assert_contains "$s" "idle-compaction no"
  assert_contains "$d" "idleCompaction"
}

# ---- design standards at the individual and team levels (#330)

test_init_seeds_an_empty_individual_design_file_and_commits_it() {
  seed_machine
  local h="$CLAUDE_CONFIG_DIR/artisan-agent" t=
  "$SCRIPT" init >/dev/null
  [ -f "$h/DESIGN_STANDARDS.md" ] || fail "no individual design file"
  t=$(cat "$h/DESIGN_STANDARDS.md")
  assert_contains "$t" "Individual level"
  assert_contains "$t" "## Always ask"
  assert_not_contains "$t" "## Personas"   # personas live at product level only
  assert_eq "" "$(git -C "$h" status --porcelain)" "design file committed"
  git -C "$h" ls-files --error-unmatch DESIGN_STANDARDS.md >/dev/null || fail "design file not tracked"
}

test_init_never_overwrites_an_individual_design_file() {
  seed_machine
  local h="$CLAUDE_CONFIG_DIR/artisan-agent"
  mkdir -p "$h"
  echo "my design" >"$h/DESIGN_STANDARDS.md"
  "$SCRIPT" init >/dev/null
  "$SCRIPT" init >/dev/null
  assert_eq "my design" "$(cat "$h/DESIGN_STANDARDS.md")"
}

test_init_drafts_a_team_design_file_and_says_where_to_land_it_by_pr() {
  seed_machine
  local out= d="$CLAUDE_CONFIG_DIR/artisan-agent-drafts/DESIGN_STANDARDS.md"
  out=$("$SCRIPT" init)
  [ -f "$d" ] || fail "no team draft at $d"
  assert_contains "$(cat "$d")" "Team level"
  assert_not_contains "$(cat "$d")" "## Personas"
  assert_contains "$out" "$d"
  assert_contains "$out" "Agent standards repo"
  assert_contains "$out" "by PR"
  # a rerun neither overwrites the draft nor repeats the offer
  echo "edited draft" >"$d"
  out=$("$SCRIPT" init)
  assert_eq "edited draft" "$(cat "$d")"
  assert_not_contains "$out" "land it"
}

# The starter Agent standards repo (#560): drafted beside the team design file, only when missing.
check_lines() { # the "- " lines under the check headings of a standards file
  awk '/^## /{on=($0=="## Check categories"||$0=="## Check tools")} on&&/^- /' "$1"
}

test_init_drafts_a_starter_agent_standards_repo_and_prints_where() {
  seed_machine
  local out= d="$CLAUDE_CONFIG_DIR/artisan-agent-drafts/agent-standards"
  out=$("$SCRIPT" init)
  [ -d "$d" ] || fail "no starter Agent standards repo at $d"
  assert_contains "$out" "$d"
  assert_contains "$out" "by PR"
  # the catalogue: every starter category and pick, in the sections ci.sh plan reads
  assert_eq "$(check_lines "$PLUGIN_ROOT/templates/ci/starter-standards.md")" "$(check_lines "$d/CODING_STANDARDS.md")"
  assert_contains "$(cat "$d/CODING_STANDARDS.md")" "- any, secrets: \`gitleaks CLI\`"
  # the runner rules
  assert_contains "$(cat "$d/CODING_STANDARDS.md")" "## Runner rules"
  assert_contains "$(cat "$d/CODING_STANDARDS.md")" "Deploy jobs never run on a shared self-hosted pool"
  assert_contains "$(cat "$d/CODING_STANDARDS.md")" "Fork pull requests never run on self-hosted runners"
  # the GitHub Actions starter, where ci.sh build looks for it
  assert_eq "$(cat "$PLUGIN_ROOT/templates/ci/github-actions/ci.yml")" "$(cat "$d/ci/github-actions/ci.yml")"
  # team config defaults: offered, readable by config.sh, and pinning nothing until the team sets a key
  local cfg="$d/.artisan-agent/config.yml"
  assert_contains "$(cat "$cfg")" "# merge_gate_minutes_limit: 6"
  assert_not_contains "$(cat "$cfg")" "host_configured"
  assert_eq "$("$PLUGIN_ROOT/scripts/config.sh" defaults)" "$("$PLUGIN_ROOT/scripts/config.sh" show --file "$cfg" --project-only)"
  # the line formats a team needs to edit its picks
  assert_contains "$(cat "$d/CODING_STANDARDS.md")" "A pick line is"
  # a rerun neither overwrites the draft nor repeats the offer
  echo "edited" >"$d/CODING_STANDARDS.md"
  out=$("$SCRIPT" init)
  assert_eq "edited" "$(cat "$d/CODING_STANDARDS.md")"
  assert_not_contains "$out" "$d"
}

test_init_leaves_an_existing_standards_draft_folder_alone() {
  seed_machine
  local d="$CLAUDE_CONFIG_DIR/artisan-agent-drafts/agent-standards"
  mkdir -p "$d"
  echo "mine" >"$d/README.md"
  "$SCRIPT" init >/dev/null
  [ ! -e "$d/CODING_STANDARDS.md" ] || fail "init wrote into an existing draft folder"
}

# Alias skills (#374): the bare name of a replaced upstream skill runs the artisan-agent version.
seed_alias_list() { # one real replacement, one that does not exist, one a personal skill may hold
  ALIAS_LIST="$TEST_TMPDIR/replaced.list"
  printf '# comment\nretro /artisan-agent:retro\nghost /artisan-agent:no-such-skill\ntriage /artisan-agent:triage\n' >"$ALIAS_LIST"
  export ARTISAN_REPLACED_SKILLS_LIST="$ALIAS_LIST"
}

test_aliases_install_one_per_replaced_skill_whose_replacement_exists() {
  seed_machine; seed_alias_list
  local out=""
  out=$("$SCRIPT" aliases) || fail "aliases failed: $out"
  assert_contains "$out" "installed: retro"
  assert_contains "$out" "installed: triage"
  assert_contains "$out" "skipped: ghost"
  [ ! -e "$CLAUDE_CONFIG_DIR/skills/ghost" ] || fail "alias for a replacement that does not exist"
  assert_contains "$(cat "$CLAUDE_CONFIG_DIR/skills/retro/SKILL.md")" "/artisan-agent:retro"
  assert_contains "$(cat "$CLAUDE_CONFIG_DIR/skills/retro/SKILL.md")" "disable-model-invocation: true"
}

test_aliases_never_overwrite_a_personal_skill_and_a_rerun_changes_nothing() {
  seed_machine; seed_alias_list
  mkdir -p "$CLAUDE_CONFIG_DIR/skills/triage"
  echo "my own triage" >"$CLAUDE_CONFIG_DIR/skills/triage/SKILL.md"
  local out="" before="" after=""
  out=$("$SCRIPT" aliases)
  assert_contains "$out" "skipped: triage"
  assert_eq "my own triage" "$(cat "$CLAUDE_CONFIG_DIR/skills/triage/SKILL.md")"
  before=$(cat "$CLAUDE_CONFIG_DIR/skills/retro/SKILL.md")
  out=$("$SCRIPT" aliases)
  after=$(cat "$CLAUDE_CONFIG_DIR/skills/retro/SKILL.md")
  assert_eq "$before" "$after"
  assert_contains "$out" "unchanged: retro"
}

test_scan_does_not_report_aliases_as_stale_but_still_reports_personal_copies() {
  seed_machine; seed_alias_list
  mkdir -p "$CLAUDE_CONFIG_DIR/skills/to-spec"
  echo "my own to-spec" >"$CLAUDE_CONFIG_DIR/skills/to-spec/SKILL.md"
  "$SCRIPT" aliases >/dev/null
  local out=""
  out=$("$SCRIPT" scan)
  assert_not_contains "$out" "stale-skill:retro"
  assert_not_contains "$out" "stale-skill:triage"
  assert_contains "$out" "stale-skill:to-spec"
}

# ---- capabilities (#542): the OS is detected, the rest declared in host.json

test_capabilities_detects_the_os_and_records_the_declared_ones_keeping_other_keys() {
  seed_machine
  local f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json" out=""
  mkdir -p "$(dirname "$f")"
  echo '{"merge_gate": "local"}' >"$f"
  assert_eq '{"os":"windows","declared":[],"capabilities":["windows"]}' \
    "$(ARTISAN_HOST_OS=windows "$SCRIPT" capabilities)"
  out=$("$SCRIPT" capabilities docker,gpu ksp)
  assert_contains "$out" "changed: capabilities"
  assert_eq 'local ["docker","gpu","ksp"]' "$(jq -r '"\(.merge_gate) \(.capabilities | tojson)"' "$f")"
  assert_contains "$("$SCRIPT" capabilities docker gpu ksp)" "unchanged:"
  assert_eq '["linux","docker","gpu","ksp"]' "$(ARTISAN_HOST_OS=linux "$SCRIPT" capabilities | jq -c .capabilities)"
  "$SCRIPT" capabilities none >/dev/null
  assert_eq '[]' "$(jq -c .capabilities "$f")"
}

test_capabilities_refuses_ci_an_os_name_and_a_bad_name_and_writes_nothing() {
  seed_machine
  local bad="" rc=0
  for bad in ci macos linux windows 'A b' 'x;y'; do
    rc=0
    "$SCRIPT" capabilities docker "$bad" >/dev/null 2>&1 || rc=$?
    assert_eq 2 "$rc" "$bad"
  done
  [ ! -f "$CLAUDE_CONFIG_DIR/artisan-agent/host.json" ] || fail "a refused call wrote host.json"
}

# Apple's bash 3.2 reads [a-z] by the locale's collation, capitals included.
# On Linux, build such a locale and turn off bash 5's ASCII ranges to match it.
test_capabilities_refuses_a_capital_where_ranges_follow_the_locale() {
  seed_machine
  local rc=0 loc="$TEST_TMPDIR/loc"
  mkdir -p "$loc"
  if bash +O globasciiranges -c : 2>/dev/null && command -v localedef >/dev/null 2>&1 \
    && localedef -i en_US -f UTF-8 "$loc/en_US.UTF-8" >/dev/null 2>&1; then
    LOCPATH="$loc" LC_ALL=en_US.UTF-8 bash +O globasciiranges "$SCRIPT" capabilities A >/dev/null 2>&1 || rc=$?
  else
    LC_ALL=en_US.UTF-8 "$SCRIPT" capabilities A >/dev/null 2>&1 || rc=$?
  fi
  assert_eq 2 "$rc"
}

test_capabilities_refuses_a_glob_instead_of_recording_the_file_names_it_matches() {
  seed_machine
  local rc=0
  mkdir -p "$TEST_TMPDIR/cwd" && : >"$TEST_TMPDIR/cwd/stray"
  (cd "$TEST_TMPDIR/cwd" && "$SCRIPT" capabilities '*') >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

test_capabilities_writes_the_host_json_it_reads_when_artisan_home_is_set() {
  seed_machine
  ARTISAN_HOME="$TEST_TMPDIR/ah" "$SCRIPT" capabilities docker >/dev/null
  assert_eq '["docker"]' "$(ARTISAN_HOME="$TEST_TMPDIR/ah" "$SCRIPT" capabilities | jq -c .declared)"
}

# #585: every subcommand that writes host.json writes the one merge-gate.sh reads.
test_merge_gate_and_merge_batch_write_the_host_json_merge_gate_reads_when_artisan_home_is_set() {
  seed_machine
  export ARTISAN_HOME="$TEST_TMPDIR/ah"
  "$SCRIPT" merge-gate ci >/dev/null
  "$SCRIPT" merge-batch off >/dev/null
  local show=
  show=$("$PLUGIN_ROOT/scripts/merge-gate.sh" show)
  assert_eq ci "$(jq -r .merge_gate "$ARTISAN_HOME/host.json")"
  assert_eq off "$(jq -r .merge_batch "$ARTISAN_HOME/host.json")"
  assert_eq off "$(jq -r .batch <<<"$show")"
  [ ! -e "$CLAUDE_CONFIG_DIR/artisan-agent/host.json" ] || fail "wrote the host.json under CLAUDE_CONFIG_DIR"
}

test_declines_go_to_the_host_json_merge_gate_reads_when_artisan_home_is_set() {
  seed_machine
  export ARTISAN_HOME="$TEST_TMPDIR/ah"
  "$SCRIPT" voice-import no >/dev/null
  "$SCRIPT" idle-compaction no >/dev/null
  assert_eq true "$(jq -r .voice_import_declined "$ARTISAN_HOME/host.json")"
  assert_eq true "$(jq -r .idle_compaction_declined "$ARTISAN_HOME/host.json")"
  assert_eq '{"due":false,"state":"declined"}' "$("$SCRIPT" voice-import state)"
  assert_eq '{"due":false,"state":"declined"}' "$("$SCRIPT" idle-compaction state)"
  [ ! -e "$CLAUDE_CONFIG_DIR/artisan-agent/host.json" ] || fail "wrote the host.json under CLAUDE_CONFIG_DIR"
}

test_merge_gate_writes_under_claude_config_dir_without_artisan_home() {
  seed_machine
  unset ARTISAN_HOME
  "$SCRIPT" merge-gate local >/dev/null
  assert_eq local "$(jq -r .merge_gate "$CLAUDE_CONFIG_DIR/artisan-agent/host.json")"
}

# #543: the suite host is a machine setting with no default.
test_suite_host_is_unset_until_recorded_and_none_clears_it() {
  local s="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh" f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  assert_eq '{"suite_host":null,"own_names":[]}' "$("$s" suite-host)"
  "$s" suite-host build-box >/dev/null
  assert_eq '{"suite_host":"build-box","own_names":[]}' "$("$s" suite-host)"
  assert_eq local "$(jq -r .merge_gate "$f")" "other keys are kept"
  "$s" suite-host none >/dev/null
  assert_eq '{"suite_host":null,"own_names":[]}' "$("$s" suite-host)"
}

test_suite_host_goes_where_the_pipeline_reads_it_with_artisan_home_set() {
  export ARTISAN_HOME="$TEST_TMPDIR/ahome"
  "$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh" suite-host build-box >/dev/null
  assert_eq build-box "$(jq -r .suite_host "$ARTISAN_HOME/host.json")"
}

# #570: the names other machines use for this one, recorded at machine setup.
test_suite_host_records_this_machines_own_names_and_none_clears_them() {
  local s="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh"
  "$s" suite-host lab-box --own-names lab-box,pc >/dev/null
  assert_eq '{"suite_host":"lab-box","own_names":["lab-box","pc"]}' "$("$s" suite-host)"
  "$s" suite-host build-box >/dev/null
  assert_eq '{"suite_host":"build-box","own_names":["lab-box","pc"]}' "$("$s" suite-host)" "a new host keeps the names"
  "$s" suite-host --own-names rig >/dev/null
  assert_eq '{"suite_host":"build-box","own_names":["rig"]}' "$("$s" suite-host)" "names alone keep the host"
  "$s" suite-host --own-names none >/dev/null
  assert_eq '{"suite_host":"build-box","own_names":[]}' "$("$s" suite-host)"
}

test_suite_host_refuses_own_names_with_no_name_and_unknown_options() {
  local s="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh"
  assert_status 2 "$s" suite-host --own-names
  assert_status 2 "$s" suite-host --own-names --bogus
  assert_status 2 "$s" suite-host a b
  assert_status 2 "$s" suite-host --bogus
  assert_eq '{"suite_host":null,"own_names":[]}' "$("$s" suite-host)" "nothing was written"
}

test_suite_host_takes_own_names_literally_never_as_a_file_glob() {
  local s="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh"
  mkdir "$TEST_TMPDIR/glob" && touch "$TEST_TMPDIR/glob/a-file"
  (cd "$TEST_TMPDIR/glob" && "$s" suite-host --own-names '*' >/dev/null)
  assert_eq '["*"]' "$("$s" suite-host | jq -c .own_names)"
}

test_suite_host_fails_when_host_json_cannot_be_rewritten() {
  local s="$PLUGIN_ROOT/skills/setup/scripts/machine-setup.sh" f="$CLAUDE_CONFIG_DIR/artisan-agent/host.json"
  mkdir -p "$(dirname "$f")"; echo 'not json' >"$f"
  assert_status 1 "$s" suite-host --own-names rig
  assert_eq 'not json' "$(cat "$f")"
}

test_artisan_home_moves_the_individual_home_for_init_and_the_voice_line() {
  seed_machine
  local ah="$TEST_TMPDIR/elsewhere"
  ARTISAN_HOME="$ah" "$SCRIPT" init >/dev/null
  [ -d "$ah/.git" ] && [ -f "$ah/CODING_STANDARDS.md" ] || fail "init ignored ARTISAN_HOME"
  [ ! -e "$CLAUDE_CONFIG_DIR/artisan-agent/CODING_STANDARDS.md" ] || fail "init also wrote the default home"
  assert_eq "true due" "$(ARTISAN_HOME="$ah" "$SCRIPT" voice-import state | jq -r '"\(.due) \(.state)"')"
  ARTISAN_HOME="$ah" "$SCRIPT" voice-import yes >/dev/null
  grep -qs "^@$ah/VOICE_STANDARDS.md" "$CLAUDE_CONFIG_DIR/CLAUDE.md" || fail "import line not under ARTISAN_HOME"
  assert_eq "false imported" "$(ARTISAN_HOME="$ah" "$SCRIPT" voice-import state | jq -r '"\(.due) \(.state)"')" "the line just added must count as imported"
  ARTISAN_HOME="$ah" "$SCRIPT" voice-import yes >/dev/null
  assert_eq 1 "$(grep -c VOICE_STANDARDS.md "$CLAUDE_CONFIG_DIR/CLAUDE.md")" "a rerun must not add the line again"
}
