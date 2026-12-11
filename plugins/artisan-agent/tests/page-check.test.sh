# page-check.sh (#268): a ticket whose diff changes an HTML page has that
# page's scripts loaded; a script that fails fails the check.

PAGE_CHECK="$PLUGIN_ROOT/scripts/page-check.sh"

# new_repo: a repo with one commit; sets BASE to it.
new_repo() {
  rm -rf "$TEST_TMPDIR/repo"
  git init -q "$TEST_TMPDIR/repo"
  git -C "$TEST_TMPDIR/repo" config user.email t@t
  git -C "$TEST_TMPDIR/repo" config user.name t
  echo base >"$TEST_TMPDIR/repo/README.md"
  git -C "$TEST_TMPDIR/repo" add -A
  git -C "$TEST_TMPDIR/repo" commit -qm base
  BASE=$(git -C "$TEST_TMPDIR/repo" rev-parse HEAD)
}
commit_file() { # path content
  mkdir -p "$(dirname "$TEST_TMPDIR/repo/$1")"
  printf '%s' "$2" >"$TEST_TMPDIR/repo/$1"
  git -C "$TEST_TMPDIR/repo" add -A
  git -C "$TEST_TMPDIR/repo" commit -qm "add $1"
}
check() { "$PAGE_CHECK" run --repo "$TEST_TMPDIR/repo" --base "$BASE" --tip HEAD "$@"; }

requires_node() {
  command -v node >/dev/null 2>&1 || { echo "  skipped: node not on PATH"; return 1; }
}

test_a_duplicate_const_fails_with_the_file_and_the_error() {
  requires_node || return 0
  new_repo
  commit_file panel.html '<html><script>const el = 1;
const ago = 2;
const el = 3;</script></html>'
  local out= rc=0
  out=$(check) || rc=$?
  assert_eq 1 "$rc"
  assert_eq false "$(jq -r .passed <<<"$out")"
  assert_eq panel.html "$(jq -r '.errors[0].file' <<<"$out")"
  assert_contains "$(jq -r '.errors[0].message' <<<"$out")" "Identifier 'el' has already been declared"
}

test_valid_pages_pass_and_the_evidence_lists_them() {
  requires_node || return 0
  new_repo
  commit_file a.html '<script>const el = document.getElementById("x"); el.addEventListener("c", () => {}); fetch("/x").then(r => r.json());</script>'
  commit_file sub/b.html '<script>function f() {} f(); localStorage.getItem("k");</script><script>let n = 1;</script>'
  local out=
  out=$(check)
  assert_eq true "$(jq -r .passed <<<"$out")"
  assert_eq true "$(jq -r .checked <<<"$out")"
  assert_eq built-in "$(jq -r .ran <<<"$out")"
  assert_eq "a.html sub/b.html" "$(jq -r '[.pages[].file] | join(" ")' <<<"$out")"
  assert_eq "1 2" "$(jq -r '[.pages[].scripts] | join(" ")' <<<"$out")"
}

test_a_top_level_runtime_error_fails() {
  requires_node || return 0
  new_repo
  commit_file x.html '<script>null.boom();</script>'
  local rc=0 out=
  out=$(check) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(jq -r '.errors[0].message' <<<"$out")" TypeError
}

test_a_ticket_that_touches_no_html_runs_no_page_check() {
  new_repo
  commit_file lib/code.js 'const a = 1; const a = 2;'
  local out=
  out=$(check)
  assert_eq false "$(jq -r .checked <<<"$out")"
  assert_eq true "$(jq -r .passed <<<"$out")"
  assert_eq null "$(jq -r .ran <<<"$out")"
}

test_a_configured_command_runs_instead_of_the_built_in_check() {
  new_repo
  commit_file bad.html '<script>const a = 1; const a = 2;</script>'
  printf "page_check_command: 'echo \"\$ARTISAN_PAGE_FILES\" >%s/seen; exit 0'\n" "$TEST_TMPDIR" >"$TEST_TMPDIR/config.yml"
  local out=
  out=$(check --file "$TEST_TMPDIR/config.yml")
  assert_eq command "$(jq -r .ran <<<"$out")"
  assert_eq true "$(jq -r .passed <<<"$out")"
  assert_eq bad.html "$(cat "$TEST_TMPDIR/seen")"
}

test_a_configured_command_that_fails_fails_the_check_with_its_output() {
  new_repo
  commit_file ok.html '<script>1</script>'
  printf "page_check_command: 'echo page is blank >&2; exit 4'\n" >"$TEST_TMPDIR/config.yml"
  local out= rc=0
  out=$(check --file "$TEST_TMPDIR/config.yml") || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(jq -r '.errors[0].message' <<<"$out")" "page is blank"
}

test_a_configured_command_does_not_run_when_the_diff_has_no_html() {
  new_repo
  commit_file notes.md hi
  printf "page_check_command: 'exit 9'\n" >"$TEST_TMPDIR/config.yml"
  assert_eq false "$(check --file "$TEST_TMPDIR/config.yml" | jq -r .checked)"
}

test_page_check_command_defaults_to_empty() {
  assert_eq null "$("$PLUGIN_ROOT/scripts/config.sh" show --file "$TEST_TMPDIR/none.yml" | jq .page_check_command)"
}

test_a_changed_script_file_checks_the_page_that_loads_it() {
  requires_node || return 0
  new_repo
  commit_file index.html '<script src="app.js"></script>'
  BASE=$(git -C "$TEST_TMPDIR/repo" rev-parse HEAD)
  commit_file app.js 'const a = 1; const a = 2;'
  local rc=0 out=
  out=$(check) || rc=$?
  assert_eq 1 "$rc"
  assert_eq index.html "$(jq -r '.errors[0].file' <<<"$out")"
}
