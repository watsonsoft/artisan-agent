# adr-check.sh: the ADR and guardrail check at plan approval (#67), seeded with
# ADRs and, for the guardrail half, real guardrail files at two levels.

. "$TESTS_DIR/helpers/run-state.sh"

AC="$PLUGIN_ROOT/scripts/adr-check.sh"
REF="$PLUGIN_ROOT/references/adr-check.md"

seed_adrs() {
  ADRS="$TEST_TMPDIR/adr"
  mkdir -p "$ADRS"
  printf '# Layer on upstream skills\n\nbody\n' >"$ADRS/0001-layer-on-upstream.md"
  printf '# Scripts are bash 3.2-safe\n\nbody\n' >"$ADRS/0002-bash-three.md"
  CHECK="$TEST_TMPDIR/check.json"
  cat >"$CHECK" <<'JSON'
{"plan_adrs": [
   {"adr": "0001", "compliance": "complies", "note": "adds skills beside upstream"},
   {"adr": "0002", "compliance": "complies", "note": "all scripts bash"}],
 "tickets": [
   {"ticket": "12", "title": "Fork the grill skill", "adrs": [{"adr": "0001", "tension": true, "note": "copies upstream | not layering"}]},
   {"ticket": "13", "title": "Add a script", "adrs": [{"adr": "0002", "tension": false, "note": ""}]},
   {"ticket": "14", "title": "Docs only", "adrs": []}],
 "gaps": [{"decision": "Which queue library", "tickets": ["13", "14"], "suggestion": "record an ADR"}]}
JSON
}

test_approval_opens_with_plan_compliance_ticket_tension_and_gaps() {
  seed_adrs
  local out=; out=$("$AC" render "$CHECK" --adr-dir "$ADRS")
  assert_contains "$out" "### The plan against its ADRs"
  assert_contains "$out" "| 0001 | Layer on upstream skills | complies | adds skills beside upstream |"
  assert_contains "$out" "| #12 (Fork the grill skill) | 0001 | TENSION | copies upstream \\| not layering |"
  assert_contains "$out" "| #13 (Add a script) | 0002 | none |  |"
  assert_contains "$out" "| #14 (Docs only) | none | none |"
  assert_contains "$out" "| Which queue library | #13, #14 | record an ADR |"
  # plan compliance comes first, then tickets, then gaps
  local a= b= c=
  a=$(printf '%s\n' "$out" | grep -n 'The plan against' | cut -d: -f1)
  b=$(printf '%s\n' "$out" | grep -n 'Each ticket against' | cut -d: -f1)
  c=$(printf '%s\n' "$out" | grep -n 'no ADR covers' | cut -d: -f1)
  [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] || fail "sections out of order"
}

test_an_adr_with_no_file_is_refused() {
  seed_adrs
  jq '.tickets[0].adrs[0].adr = "0099"' "$CHECK" >"$CHECK.2"
  assert_status 1 "$AC" render "$CHECK.2" --adr-dir "$ADRS"
  assert_contains "$("$AC" render "$CHECK.2" --adr-dir "$ADRS" 2>&1 || true)" "0099"
}

test_no_gaps_and_no_adrs_say_so() {
  seed_adrs
  echo '{"plan_adrs": [], "tickets": [], "gaps": []}' >"$CHECK"
  local out=; out=$("$AC" render "$CHECK" --adr-dir "$ADRS")
  assert_contains "$out" "No ADR applies to this plan."
  assert_contains "$out" "No gaps found."
  assert_contains "$out" "Guardrails not checked."
}

test_refs_finds_the_adrs_a_ticket_cites_and_ignores_unknown_ones() {
  seed_adrs
  local out=
  out=$(printf 'Must respect ADR 0001 and ADR-2; see docs/adr/0002-bash-three.md, not ADR 0077.\n' | "$AC" refs --adr-dir "$ADRS")
  assert_eq "0001
0002" "$out"
  assert_eq "" "$(printf 'nothing here\n' | "$AC" refs --adr-dir "$ADRS")"
}

test_list_names_each_adr() {
  seed_adrs
  assert_eq "0001 Layer on upstream skills" "$("$AC" list --adr-dir "$ADRS" | jq -r '.[0] | "\(.number) \(.title)"')"
}

test_affected_names_the_tickets_to_recheck_after_an_adr_changes() {
  seed_adrs
  assert_eq "12" "$("$AC" affected "$CHECK" --adr 1 --adr-dir "$ADRS")"
  assert_eq "13" "$("$AC" affected "$CHECK" --adr 0002 --adr-dir "$ADRS")"
}

# Real guardrail files at the product and individual levels, in conflict.
test_a_seeded_conflict_between_levels_is_flagged_with_the_level_that_applies() {
  seed_adrs
  make_project
  export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/cfg" ARTISAN_HOME="$TEST_TMPDIR/home"
  mkdir -p "$ARTISAN_HOME"
  git_quiet -C "$ARTISAN_HOME" init
  git -C "$ARTISAN_HOME" symbolic-ref HEAD refs/heads/main
  jq -nc '{id: "i1", key: "pr-boundary", value: "per-ticket", strict: false, rule: "one PR per ticket", origin: {date: "2026-01-01T00:00:00Z", reason: "seed"}, moves: []}' >"$ARTISAN_HOME/guardrails.jsonl"
  git_quiet -C "$ARTISAN_HOME" add -A; git_quiet -C "$ARTISAN_HOME" commit -m ind
  jq -nc '{id: "p1", key: "pr-boundary", value: "per-slice", strict: false, rule: "one PR per slice", origin: {date: "2026-01-01T00:00:00Z", reason: "seed"}, moves: []}' >"$PROJECT/.artisan-agent/guardrails.jsonl"
  git_quiet -C "$PROJECT" add -A; git_quiet -C "$PROJECT" commit -m prod
  (cd "$PROJECT" && "$PLUGIN_ROOT/scripts/guardrails.sh" resolve >"$TEST_TMPDIR/resolve.json")
  local out=; out=$("$AC" render "$CHECK" --adr-dir "$ADRS" --guardrails "$TEST_TMPDIR/resolve.json")
  assert_contains "$out" "| pr-boundary | product: per-slice | individual: per-ticket |"
}

test_no_conflicts_is_said_plainly() {
  seed_adrs
  echo '{"applied": [], "own_reviews": [], "overridden": [], "conflicts": []}' >"$TEST_TMPDIR/r.json"
  assert_contains "$("$AC" render "$CHECK" --adr-dir "$ADRS" --guardrails "$TEST_TMPDIR/r.json")" "No conflicts between the three levels."
}

# The skills carry the check and the loop; the reference defines it.
test_both_plan_approval_paths_and_the_reference_carry_the_check_and_the_loop() {
  assert_contains "$(cat "$PLUGIN_ROOT/skills/implement-plan/SKILL.md")" 'references/adr-check.md'
  assert_contains "$(cat "$PLUGIN_ROOT/skills/to-plan/SKILL.md")" 'references/adr-check.md'
  local r=; r=$(cat "$REF")
  assert_contains "$r" "guardrails.sh resolve"
  assert_contains "$r" "adr-check.sh render"
  assert_contains "$r" "adr-check.sh affected"
  assert_contains "$r" "doc-change.sh start"
  assert_contains "$r" "before dispatch"
  assert_contains "$r" "Small change"
  assert_contains "$r" "adr-check.sh subjects-add"
  assert_contains "$(cat "$PLUGIN_ROOT/skills/setup/PROJECT.md")" "adr_subjects"
}

# #613: the ADRs that govern a ticket, from the ADRs on disk at dispatch (so
# one written after the ticket counts): the ones its text cites, and the ones
# whose subject (docs/adr/subjects.json) its text or expected files touch.
REPO_ADRS="$PLUGIN_ROOT/../../docs/adr"

test_a_merge_gate_ci_ticket_is_governed_by_adr_0007() {
  # whole-tree rule: docs/adr/subjects.json gives ADR 0007 the merge gate's CI calls
  local out=
  out=$(printf '%s\n' "The merge gate reads the CI run's conclusion twice; read it once." \
    | "$AC" govern --adr-dir "$REPO_ADRS")
  assert_eq "0007" "$(printf '%s' "$out" | jq -r '[.[].number] | join(",")')"
  assert_eq "0007-ci-goes-through-a-provider-seam.md" "$(printf '%s' "$out" | jq -r '.[0].file')"
  assert_contains "$(printf '%s' "$out" | jq -r '.[0].why')" "merge gate"
}

test_govern_names_cited_adrs_and_ones_whose_paths_an_expected_file_matches() {
  seed_adrs
  printf '{"0002": {"terms": ["bash 3.2"], "paths": ["scripts/*.sh"]}}\n' >"$ADRS/subjects.json"
  local out=
  out=$(printf 'Follow ADR-1.\n' | "$AC" govern --adr-dir "$ADRS" --files docs/x.md --files scripts/run.sh)
  assert_eq "0001:the ticket cites it 0002:its subject: scripts/run.sh" \
    "$(printf '%s' "$out" | jq -r 'map("\(.number):\(.why)") | join(" ")')"
}

test_govern_names_an_adr_written_after_the_ticket() {
  seed_adrs
  printf '{"0002": {"terms": ["bash 3.2"], "paths": []}}\n' >"$ADRS/subjects.json"
  local text="Keep the new script BASH 3.2 safe."
  assert_eq "0002" "$(printf '%s' "$text" | "$AC" govern --adr-dir "$ADRS" | jq -r '[.[].number] | join(",")')"
  # A later ADR, written once the ticket was published, governs it too.
  printf '# Every script runs under set -u\n\nbody\n' >"$ADRS/0003-set-u.md"
  jq '. + {"0003": {"terms": ["new script"], "paths": []}}' "$ADRS/subjects.json" >"$ADRS/s.tmp" && mv "$ADRS/s.tmp" "$ADRS/subjects.json"
  assert_eq "0002,0003" "$(printf '%s' "$text" | "$AC" govern --adr-dir "$ADRS" | jq -r '[.[].number] | join(",")')"
}

test_govern_needs_every_word_of_a_listed_term_and_whole_words() {
  seed_adrs
  printf '{"0001": {"terms": [["merge gate", "CI"]], "paths": []}}\n' >"$ADRS/subjects.json"
  assert_eq "[]" "$(printf 'The merge gate holds a lock.\n' | "$AC" govern --adr-dir "$ADRS")"
  assert_eq "[]" "$(printf 'The merge gate is a decision.\n' | "$AC" govern --adr-dir "$ADRS")"
  assert_eq "0001" "$(printf 'The merge gate polls ci.\n' | "$AC" govern --adr-dir "$ADRS" | jq -r '.[0].number')"
}

test_govern_without_a_subjects_file_names_only_cited_adrs() {
  seed_adrs
  assert_eq "0002" "$(printf 'See docs/adr/0002-bash-three.md\n' | "$AC" govern --adr-dir "$ADRS" | jq -r '[.[].number] | join(",")')"
}

# Every ADR in this repo says what it governs, so a ticket touching it gets it
# named whether or not the ticket cites it.
test_every_adr_in_the_repo_has_a_subject() {
  # whole-tree rule: every ADR in docs/adr has an entry in docs/adr/subjects.json
  local missing=
  missing=$("$AC" list --adr-dir "$REPO_ADRS" \
    | jq -r --slurpfile s "$REPO_ADRS/subjects.json" '.[] | select(($s[0][.number].terms // []) | length == 0) | .file')
  assert_eq "" "$missing" "ADRs with no terms in docs/adr/subjects.json"
}

# #739: a project with ADRs and no subjects entry for them gets a drafted
# entry per ADR, to show the Artisan; nothing is written until a yes.
seed_repo_adrs() {
  RROOT="$TEST_TMPDIR/proj"
  RADRS="$RROOT/docs/adr"
  mkdir -p "$RADRS" "$RROOT/scripts"
  : >"$RROOT/scripts/run-lock.sh"
  printf '# One run at a time\n\nTake the lock with `run-lock.sh` in `scripts/run-lock.sh`; see `scripts/gone.sh` and `docs/`.\n' >"$RADRS/0001-one-run.md"
  printf '# Bash 3.2 scripts\n\nbody\n' >"$RADRS/0002-bash.md"
}

test_unmapped_drafts_an_entry_for_each_adr_without_one() {
  seed_repo_adrs
  local out=
  out=$("$AC" unmapped --adr-dir "$RADRS")
  assert_eq "0001 0002" "$(jq -r 'map(.number) | join(" ")' <<<"$out")"
  assert_eq '{"terms":["One run at a time","run-lock.sh"],"paths":["scripts/run-lock.sh"]}' "$(jq -c '.[0].draft' <<<"$out")"
  assert_eq '{"terms":["Bash 3.2 scripts"],"paths":[]}' "$(jq -c '.[1].draft' <<<"$out")"
  assert_eq "0001-one-run.md" "$(jq -r '.[0].file' <<<"$out")"
  # an ADR that has an entry is not listed; the drafts are not written
  printf '{"0001": {"terms": ["run lock"], "paths": []}}\n' >"$RADRS/subjects.json"
  assert_eq "0002" "$("$AC" unmapped --adr-dir "$RADRS" | jq -r 'map(.number) | join(" ")')"
  assert_eq '{"0001": {"terms": ["run lock"], "paths": []}}' "$(cat "$RADRS/subjects.json")"
}

test_unmapped_with_no_adr_dir_lists_nothing() {
  assert_eq "[]" "$("$AC" unmapped --adr-dir "$TEST_TMPDIR/none/docs/adr")"
}

test_render_lists_adrs_without_a_subjects_entry_with_a_draft_each() {
  seed_repo_adrs
  printf '{"0001": {"terms": ["run lock"], "paths": []}}\n' >"$RADRS/subjects.json"
  echo '{"plan_adrs": [], "tickets": [], "gaps": []}' >"$TEST_TMPDIR/c.json"
  local out=; out=$("$AC" render "$TEST_TMPDIR/c.json" --adr-dir "$RADRS")
  assert_contains "$out" "### ADRs without a subjects entry"
  assert_contains "$out" '| 0002 | Bash 3.2 scripts | terms: "Bash 3.2 scripts"; paths: none |'
  assert_not_contains "$out" "| 0001 | One run"
  # every ADR mapped: said plainly
  printf '{"0001": {"terms": ["a"]}, "0002": {"terms": ["b"]}}\n' >"$RADRS/subjects.json"
  assert_contains "$("$AC" render "$TEST_TMPDIR/c.json" --adr-dir "$RADRS")" "Every ADR has a subjects entry."
}

test_render_with_no_adr_dir_has_no_subjects_section() {
  echo '{"plan_adrs": [], "tickets": [], "gaps": []}' >"$TEST_TMPDIR/c.json"
  assert_not_contains "$("$AC" render "$TEST_TMPDIR/c.json" --adr-dir "$TEST_TMPDIR/none/docs/adr")" "subjects entry"
}

test_subjects_add_writes_approved_entries_and_keeps_existing_ones() {
  seed_repo_adrs
  printf '{"0001": {"terms": ["run lock"], "paths": []}}\n' >"$RADRS/subjects.json"
  printf '{"0001": {"terms": ["other"], "paths": []}, "0002": {"terms": ["bash 3.2"], "paths": ["scripts/*.sh"]}}\n' >"$TEST_TMPDIR/approved.json"
  local out=; out=$("$AC" subjects-add "$TEST_TMPDIR/approved.json" --adr-dir "$RADRS")
  assert_contains "$out" "changed: docs/adr/subjects.json has 0002"
  assert_contains "$out" "kept: 0001"
  assert_eq '["run lock"]' "$(jq -c '."0001".terms' "$RADRS/subjects.json")"
  assert_eq '["scripts/*.sh"]' "$(jq -c '."0002".paths' "$RADRS/subjects.json")"
  # a rerun changes nothing; an unknown ADR is refused, writing nothing
  assert_not_contains "$("$AC" subjects-add "$TEST_TMPDIR/approved.json" --adr-dir "$RADRS")" "changed:"
  printf '{"0009": {"terms": ["x"]}}\n' >"$TEST_TMPDIR/bad.json"
  assert_status 1 "$AC" subjects-add "$TEST_TMPDIR/bad.json" --adr-dir "$RADRS"
  assert_eq "null" "$(jq -c '."0009"' "$RADRS/subjects.json")"
}

test_subjects_add_creates_the_file_with_its_about_line() {
  seed_repo_adrs
  printf '{"0002": {"terms": ["bash 3.2"], "paths": []}}\n' >"$TEST_TMPDIR/approved.json"
  "$AC" subjects-add "$TEST_TMPDIR/approved.json" --adr-dir "$RADRS" >/dev/null
  assert_eq '_about 0002' "$(jq -r 'keys_unsorted | join(" ")' "$RADRS/subjects.json")"
}

test_an_adr_dir_with_no_adrs_has_no_subjects_section() {
  mkdir -p "$TEST_TMPDIR/empty/docs/adr"
  echo '{"plan_adrs": [], "tickets": [], "gaps": []}' >"$TEST_TMPDIR/c.json"
  assert_not_contains "$("$AC" render "$TEST_TMPDIR/c.json" --adr-dir "$TEST_TMPDIR/empty/docs/adr")" "subjects entry"
}

test_unmapped_refuses_a_subjects_file_that_is_not_an_object() {
  seed_repo_adrs
  echo '[1]' >"$RADRS/subjects.json"
  assert_status 1 "$AC" unmapped --adr-dir "$RADRS"
}
