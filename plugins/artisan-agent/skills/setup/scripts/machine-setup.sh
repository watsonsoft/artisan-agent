#!/usr/bin/env bash
# Machine-level setup for /artisan-agent:setup. Run once per machine; a rerun changes nothing.
#
#   machine-setup.sh init           create the individual home, set marketplace auto-update
#   machine-setup.sh scan           list removal offers, one per line: ID<TAB>KIND<TAB>description
#   machine-setup.sh remove ID...   apply only the offers the Artisan said yes to
#   machine-setup.sh check          report any missing tool the pipeline's scripts need (jq, perl)
#   machine-setup.sh merge-gate [auto|local|ci]
#                                   this machine's merge gate (#139), in host.json in the individual
#                                   home: with no argument, print it as merge-gate.sh resolves it; with
#                                   one, record it (other keys kept): where the full suite runs after
#                                   each merge. auto (the default) is ci in a project that records a
#                                   gate workflow and local in one that records none; local or ci
#                                   pins it, unless the project's own merge_gate says otherwise
#   machine-setup.sh merge-batch [on|off]
#                                   whether ready tickets merge as one batch (#167, #180), merge_batch
#                                   in host.json beside merge_gate: with no argument, print the
#                                   setting and its source (host.json, ARTISAN_MERGE_BATCH or default)
#                                   as JSON; with one, record it (other keys kept; a rerun changes nothing)
#   machine-setup.sh suite-host [NAME|none] [--own-names NAME...|none]
#                                   the machine a worker here sends its full suite to (#543), suite_host
#                                   in host.json, reached with plain `ssh NAME`; no default. With no
#                                   argument, print {suite_host, own_names} as JSON (suite_host null
#                                   when none); none records that this machine has none (other keys
#                                   kept). --own-names records the names other machines use for this
#                                   one (spaces or commas), replacing the list; none clears it. A suite
#                                   host among them runs here, with no ssh (#570)
#   machine-setup.sh capabilities [NAME...|none]
#                                   what this machine has, for checks that say needs: (#542). With no
#                                   argument, print {os, declared, capabilities} as JSON: the OS is
#                                   detected, never declared. With names (spaces or commas; docker, gpu,
#                                   unity, ksp, ...), record exactly those as capabilities in host.json
#                                   (other keys kept); none records an empty list. ci and OS names are refused
#   machine-setup.sh voice-import [state|yes|no]
#                                   the offer (#275) to @-import the individual voice file in the user
#                                   CLAUDE.md. state (the default) prints JSON {due, state}: due only when
#                                   no import line exists and no decline is recorded. yes adds the line once
#                                   (other content kept); no records voice_import_declined in host.json
#                                   (other keys kept) and leaves CLAUDE.md alone
#   machine-setup.sh idle-compaction [state|yes|no]
#                                   the offer (#260) to turn off Claude Code's idle compaction, which can
#                                   compact a Run chat while its workers still run. state (the default)
#                                   prints JSON {due, state}: due only when settings.json has no
#                                   idleCompaction and no decline is recorded (state: due, off, on,
#                                   declined). yes sets idleCompaction false in settings.json (other keys
#                                   kept); no records idle_compaction_declined in host.json (other keys
#                                   kept) and leaves settings.json alone. An explicit value is never changed.
#   machine-setup.sh aliases        install an alias skill in $CFG/skills for each replaced upstream
#                                   skill in guard/replaced-skills.list whose replacement exists (#374),
#                                   so the bare /triage runs /artisan-agent:triage. A personal skill that
#                                   is not one of its aliases is never overwritten; a rerun changes nothing.
#                                   Scan does not offer the aliases for removal. ARTISAN_REPLACED_SKILLS_LIST
#                                   overrides the list (tests).
#
# Everything lives under CLAUDE_CONFIG_DIR (default $HOME/.claude), except the individual home, which
# ARTISAN_HOME moves (default $CFG/artisan-agent). Nothing is deleted:
# skill copies move to $CFG/skills/.trash. ARTISAN_CLAUDE_BIN overrides the claude binary.
# Portable to bash 3.2.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
CFG=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
PLUGINS=${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$CFG/plugins}
HOME_DIR=${ARTISAN_HOME:-$CFG/artisan-agent}
# ARTISAN_HOME moves the individual home, host.json included (#542, #585, #803).
HOST_FILE=$HOME_DIR/host.json
TRASH=$CFG/skills/.trash
CLAUDE_BIN=${ARTISAN_CLAUDE_BIN:-claude}
PERSONAL_PLUGIN_SKILLS="implement-plan debate-me"

PLUGIN_ROOT=$(cd "$HERE/../../.." && pwd)
REPLACED_LIST=${ARTISAN_REPLACED_SKILLS_LIST:-$PLUGIN_ROOT/guard/replaced-skills.list}
ALIAS_MARKER='<!-- artisan-agent-alias: generated by machine-setup.sh aliases from guard/replaced-skills.list -->'

json() { python3 -I "$HERE/machine_json.py" "$@"; }

upstream_names() {
  {
    grep -v '^#' "$HERE/../upstream-skills.txt" 2>/dev/null || true
    local f=
    for f in "$PLUGINS"/cache/claude-plugins-official/mattpocock-skills/*/skills/*/SKILL.md \
             "$PLUGINS"/cache/claude-plugins-official/mattpocock-skills/*/skills/*/*/SKILL.md; do
      if [ -f "$f" ]; then basename "$(dirname "$f")"; fi
    done
  } | sort -u
}

# jq: classify-worker.sh reads worker output with it. perl: macOS has no setsid, so the worker
# runner detaches with perl. Prints one "missing:" line per absent tool; non-zero if any.
cmd_check() {
  local missing=0
  if ! command -v jq >/dev/null 2>&1; then
    echo "missing: jq - needed by scripts/classify-worker.sh to read worker output; install it (macOS: brew install jq; Debian/Ubuntu: apt install jq)"
    missing=1
  fi
  if ! command -v perl >/dev/null 2>&1; then
    echo "missing: perl - needed on macOS to detach workers (macOS has no setsid); install it (Debian/Ubuntu: apt install perl; macOS ships it, so check PATH)"
    missing=1
  fi
  [ "$missing" = 1 ] || echo "ok: jq and perl are available"
  return "$missing"
}

standards_file() { # title
  printf '# %s\n\nIndividual level: these follow the Artisan into every project. Product and team standards win a contradiction.\n\n## Always ask\n\nThings that must always come back to the Artisan.\n' "$1"
}

# The individual design file starts empty: no personas (they live at product level only).
design_individual() {
  printf '# Individual design standards\n\nIndividual level: these follow the Artisan into every project. Product and team standards win a contradiction. Personas live at product level only.\n\n## Where the design system lives\n\nPointers only, never copies.\n\n## UX conventions\n\nPatterns you follow and ones you avoid.\n\n## Accessibility floor\n\n## Always ask\n\nDesign choices that must always come back to you.\n'
}

design_team() {
  printf '# Team design standards\n\nTeam level: these apply to every product the team builds. A product'"'"'s own design standards win a contradiction; these win over an individual'"'"'s. Personas live at product level only.\n\n## Where the design system lives\n\nPointers only, never copies: a path or a link per line.\n\n## UX conventions\n\nHow the team'"'"'s products behave: patterns to follow and ones to avoid.\n\n## Accessibility floor\n\n## Always ask\n\nDesign choices that must always come back to the Artisan.\n'
}

# standards_starter dir: the starter Agent standards repo, laid out where the pipeline reads it:
# CODING_STANDARDS.md with the starter catalogue (the sections ci.sh plan reads) and the runner
# rules, ci/github-actions/ with the starter workflow (ci.sh build), and the team config defaults
# in .artisan-agent/config.yml (config.sh). The config keys are commented out at the plugin's
# defaults, so landing the draft unchanged pins nothing: a key the team sets is one it uncomments.
standards_starter() {
  local dir=$1 tpl="$HERE/../../../templates"
  mkdir -p "$dir/ci/github-actions" "$dir/.artisan-agent"
  {
    printf '# Team coding standards\n\nTeam level: these apply to every product the team builds. A product'"'"'s own standards win a contradiction; these win over an individual'"'"'s. Drafted from the plugin'"'"'s starter catalogue: change a pick to the team'"'"'s own, or add a stack.\n\n'
    # the line formats, then the catalogue
    sed -n '/^A category line/p' "$tpl/ci/starter-standards.md"
    echo
    sed -n '/^## Check categories$/,$p' "$tpl/ci/starter-standards.md"
    printf '\n## Runner rules\n\n- Deploy jobs never run on a shared self-hosted pool.\n- Fork pull requests never run on self-hosted runners.\n'
  } >"$dir/CODING_STANDARDS.md"
  cp "$tpl/ci/github-actions/ci.yml" "$dir/ci/github-actions/ci.yml"
  cat >"$dir/.artisan-agent/config.yml" <<'YAML'
# .artisan-agent/config.yml in the Agent standards repo: the team config defaults.
#
# A key a project leaves empty takes its value from here, before the plugin's own
# default. Each key below is commented out at the plugin's default, so nothing is
# pinned until the team uncomments a key and sets its own value. Every key and
# what it means: templates/config.yml in the artisan-agent plugin.

# Workers in flight at once.
# max_agents: 5

# Failed attempts allowed before a ticket is blocked.
# attempts_per_ticket: 2

# Minutes a merge gate's CI run may take before a ticket is proposed to bring it back under.
# merge_gate_minutes_limit: 6

# Days before a deferred gate comes back for review.
# deferral_review_days: 30

# Occurrences of a lesson before it is proposed as a guardrail.
# evidence_threshold: 3

# The CI provider and how long a gate run may take.
# ci_gate:
#   provider: github-actions
#   timeout_minutes: 30
YAML
}

cmd_init() {
  local f= path= paths="" ident="" did=0 tools_rc=0 draft=
  cmd_check || tools_rc=1   # report now, still set up; the exit status stays non-zero at the end
  mkdir -p "$HOME_DIR"
  for f in CODING_STANDARDS.md PRODUCT_STANDARDS.md VOICE_STANDARDS.md DESIGN_STANDARDS.md satisfaction.jsonl; do
    path=$HOME_DIR/$f
    [ -e "$path" ] && continue
    case $f in
      satisfaction.jsonl) : >"$path" ;;
      VOICE_STANDARDS.md) cp "$HERE/../../../templates/VOICE_STANDARDS.md" "$path" ;;
      DESIGN_STANDARDS.md) design_individual >"$path" ;;
      *) standards_file "Individual $(printf %s "${f%.md}" | tr "A-Z_" "a-z ")" >"$path" ;;
    esac
    paths="$paths $f"
  done
  if [ ! -d "$HOME_DIR/.git" ]; then
    git -C "$HOME_DIR" init -q
    git -C "$HOME_DIR" symbolic-ref HEAD refs/heads/main
    echo "changed: git repo created at $HOME_DIR"
    did=1
  fi
  if [ -n "$paths" ]; then
    # Commit only the files setup created, never the Artisan's own uncommitted edits.
    { git -C "$HOME_DIR" config user.name && git -C "$HOME_DIR" config user.email; } >/dev/null 2>&1 || ident="-c user.name=Artisan-Agent -c user.email=artisan-agent@localhost"
    # shellcheck disable=SC2086
    git -C "$HOME_DIR" add -- $paths
    # shellcheck disable=SC2086
    git -C "$HOME_DIR" $ident commit -q -m "Artisan Agent: individual home" -- $paths
    echo "changed: created$paths in $HOME_DIR"
    did=1
  fi
  [ "$did" = 1 ] || echo "unchanged: individual home $HOME_DIR"
  # The team draft sits outside the individual home (it is not the Artisan's own standard) and is
  # made only when missing, so a rerun neither overwrites an edited draft nor repeats the offer.
  draft=$CFG/artisan-agent-drafts/DESIGN_STANDARDS.md
  if [ ! -e "$draft" ]; then
    mkdir -p "$(dirname "$draft")"
    design_team >"$draft"
    echo "changed: drafted a team design file at $draft; land it by PR as DESIGN_STANDARDS.md at the root of the Agent standards repo (agent_standards_repo in the project config); projects read it at the point of use, below the product's own"
  fi
  # The starter Agent standards repo (#560), on the same terms: drafted here, never written to
  # another repo. An existing folder is the Artisan's, even with files missing from it.
  draft=$CFG/artisan-agent-drafts/agent-standards
  if [ ! -e "$draft" ]; then
    standards_starter "$draft"
    echo "changed: drafted a starter Agent standards repo at $draft (check categories, tool picks, the GitHub Actions starter, runner rules, team config defaults); land it by PR in the team's Agent standards repo and name that repo in agent_standards_repo in each project's config"
  fi
  json autoupdate "$CFG"
  [ "$tools_rc" = 0 ] || echo "setup finished, but jq or perl is missing (see above); install it before running workers" >&2
  return "$tools_rc"
}

# The merge gate is the machine's choice, so it lives in host.json beside the
# host record, never in the individual home's git history.
cmd_merge_gate() {
  local want="${1:-}" f="$HOST_FILE" tmp=
  if [ -z "$want" ]; then "$HERE/../../../scripts/merge-gate.sh" show; return; fi
  case "$want" in auto | local | ci) ;; *) echo "merge_gate must be auto, local or ci, not \"$want\"" >&2; return 2 ;; esac
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  mkdir -p "$(dirname "$f")"
  if [ -f "$f" ] && [ "$(jq -r '.merge_gate // ""' "$f")" = "$want" ]; then
    echo "unchanged: merge_gate is $want in $f"
    return 0
  fi
  tmp="$f.tmp.$$"
  { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } | jq --arg m "$want" '.merge_gate = $m' >"$tmp" && mv -f "$tmp" "$f"
  echo "changed: merge_gate is $want in $f"
}

cmd_merge_batch() {
  local want="${1:-}" f="$HOST_FILE" tmp=
  if [ -z "$want" ]; then
    "$HERE/../../../scripts/merge-gate.sh" show | jq -c '{batch, source: .batch_source}'
    return
  fi
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  mkdir -p "$(dirname "$f")"
  if [ -f "$f" ] && [ "$(jq -r '.merge_batch // ""' "$f")" = "$want" ]; then
    echo "unchanged: merge_batch is $want in $f"
    return 0
  fi
  tmp="$f.tmp.$$"
  { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } | jq --arg m "$want" '.merge_batch = $m' >"$tmp" && mv -f "$tmp" "$f"
  echo "changed: merge_batch is $want in $f"
}

cmd_suite_host() {
  local f="$HOST_FILE" tmp= want= names=null
  local usage="usage: machine-setup.sh suite-host [NAME|none] [--own-names NAME...|none]"
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  if [ $# -gt 0 ] && [ "$1" != --own-names ]; then
    case "$1" in -*) echo "$usage" >&2; return 2 ;; esac
    want=$1; shift
  fi
  if [ $# -gt 0 ]; then
    [ "$1" = --own-names ] && [ $# -ge 2 ] || { echo "$usage" >&2; return 2; }
    shift
    names='[]'
    if [ "$*" != none ]; then
      # split in jq, so a name is never expanded as a file glob
      names=$(jq -nc --arg s "$*" '$s | [splits("[, \t\n]+") | select(. != "")] | unique')
      jq -e 'length > 0 and all(.[]; . != "none" and (startswith("-") | not))' <<<"$names" >/dev/null \
        || { echo "$usage" >&2; return 2; }
    fi
  fi
  if [ -z "$want" ] && [ "$names" = null ]; then
    { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } \
      | jq -c '{suite_host: (.suite_host | if . == "" then null else . end), own_names: (.own_names // [])}'
    return
  fi
  mkdir -p "$(dirname "$f")"
  tmp="$f.tmp.$$"
  { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } \
    | jq --arg h "$want" --argjson n "$names" '
        (if $h == "" then . else .suite_host = (if $h == "none" then "" else $h end) end)
        | (if $n == null then . else .own_names = $n end)' >"$tmp" && mv -f "$tmp" "$f" \
    || { rm -f "$tmp"; echo "not recorded: could not rewrite $f" >&2; return 1; }
  [ -z "$want" ] || echo "suite_host is $want in $f"
  [ "$names" = null ] || echo "own_names is $(jq -r 'if . == [] then "none" else join(" ") end' <<<"$names") in $f"
}
cmd_capabilities() {
  local f="$HOST_FILE" tmp= name= list='[]'
  # Spelled out: Apple's bash 3.2 reads [a-z] by the locale, capitals included.
  local ok='abcdefghijklmnopqrstuvwxyz0123456789'
  if [ $# -eq 0 ]; then
    "$HERE/../../../scripts/merge-gate.sh" show | jq -c '{os, declared: (.capabilities - [.os]), capabilities}'
    return
  fi
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  if [ "$*" != none ]; then
    set -f # the names are split on spaces, never matched against files
    for name in $(printf '%s ' "$@" | tr ',' ' '); do
      case "$name" in
        ci) echo "ci is never a machine's capability: a check that needs it runs only on CI" >&2; return 2 ;;
        macos | linux | windows) echo "$name is detected, not declared" >&2; return 2 ;;
        -* | _* | *[!${ok}_-]*) echo "a capability is lower-case letters, digits, - or _, not \"$name\"" >&2; return 2 ;;
      esac
      list=$(jq -nc --argjson l "$list" --arg n "$name" 'if $l | index($n) then $l else $l + [$n] end')
    done
    set +f
  fi
  mkdir -p "$(dirname "$f")"
  if [ -f "$f" ] && [ "$(jq -c '.capabilities' "$f")" = "$list" ]; then
    echo "unchanged: capabilities are $list in $f"
    return 0
  fi
  tmp="$f.tmp.$$"
  { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } | jq --argjson c "$list" '.capabilities = $c' >"$tmp" && mv -f "$tmp" "$f"
  echo "changed: capabilities are $list in $f"
}

# The individual voice file's import (#275) lives in the user-level CLAUDE.md, so it reaches every
# repo on the machine. An existing line for the file, in any spelling of its path, means no offer.
voice_import_line() { printf '@%s/VOICE_STANDARDS.md' "$HOME_DIR"; }
voice_imported() {
  grep -qsE '^@.*artisan-agent/VOICE_STANDARDS\.md[[:space:]]*$' "$CFG/CLAUDE.md" ||
    grep -qsxF "$(voice_import_line)" "$CFG/CLAUDE.md"
}
voice_declined() {
  [ -f "$HOST_FILE" ] && [ "$(jq -r '.voice_import_declined // false' "$HOST_FILE")" = true ]
}

cmd_voice_import() {
  local act="${1:-state}" f="$HOST_FILE" tmp= claude_md="$CFG/CLAUDE.md"
  case "$act" in state | yes | no) ;; *) echo "usage: machine-setup.sh voice-import [state|yes|no]" >&2; return 2 ;; esac
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  case "$act" in
    state)
      if voice_imported; then echo '{"due":false,"state":"imported"}'
      elif voice_declined; then echo '{"due":false,"state":"declined"}'
      else echo '{"due":true,"state":"due"}'; fi ;;
    yes)
      if voice_imported; then echo "unchanged: $claude_md already imports the voice file"; return 0; fi
      mkdir -p "$CFG"
      # A file with no final newline gets one first, so the import is a line of its own.
      if [ -s "$claude_md" ] && [ -n "$(tail -c1 "$claude_md")" ]; then echo >>"$claude_md"; fi
      printf '%s\n' "$(voice_import_line)" >>"$claude_md"
      echo "changed: $claude_md imports $(voice_import_line)" ;;
    no)
      if voice_declined; then echo "unchanged: the voice import decline is recorded in $f"; return 0; fi
      mkdir -p "$(dirname "$f")"
      tmp="$f.tmp.$$"
      { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } | jq '.voice_import_declined = true' >"$tmp" || { rm -f "$tmp"; echo "failed: $f is not valid JSON; decline not recorded" >&2; return 1; }
      mv -f "$tmp" "$f"
      echo "changed: voice_import_declined is true in $f" ;;
  esac
}

# Claude Code's idle compaction (#260) is a user-level setting, so the offer reaches every session on
# the machine. An explicit value, true or false, means no offer and is never changed.
idle_value() { # prints true or false when set to one; anything else counts as unset
  [ -f "$CFG/settings.json" ] || return 0
  jq -r 'if .idleCompaction == true or .idleCompaction == false then (.idleCompaction | tostring) else empty end' "$CFG/settings.json"
}
idle_declined() {
  [ -f "$HOST_FILE" ] && [ "$(jq -r '.idle_compaction_declined // false' "$HOST_FILE")" = true ]
}

cmd_idle_compaction() {
  local act="${1:-state}" f="$HOST_FILE" s="$CFG/settings.json" tmp= v=
  case "$act" in state | yes | no) ;; *) echo "usage: machine-setup.sh idle-compaction [state|yes|no]" >&2; return 2 ;; esac
  command -v jq >/dev/null 2>&1 || { echo "missing: jq"; return 1; }
  v=$(idle_value) || { echo "failed: $s is not valid JSON" >&2; return 1; }
  case "$act" in
    state)
      if [ "$v" = false ]; then echo '{"due":false,"state":"off"}'
      elif [ "$v" = true ]; then echo '{"due":false,"state":"on"}'
      elif idle_declined; then echo '{"due":false,"state":"declined"}'
      else echo '{"due":true,"state":"due"}'; fi ;;
    yes)
      if [ -n "$v" ]; then echo "unchanged: $s already has idleCompaction $v"; return 0; fi
      mkdir -p "$CFG"
      tmp="$s.tmp.$$"
      { if [ -f "$s" ]; then cat "$s"; else echo '{}'; fi; } | jq '.idleCompaction = false' >"$tmp" || { rm -f "$tmp"; echo "failed: $s is not valid JSON; setting not changed" >&2; return 1; }
      mv -f "$tmp" "$s"
      echo "changed: idleCompaction is false in $s" ;;
    no)
      if idle_declined; then echo "unchanged: the idle compaction decline is recorded in $f"; return 0; fi
      mkdir -p "$(dirname "$f")"
      tmp="$f.tmp.$$"
      { if [ -f "$f" ]; then cat "$f"; else echo '{}'; fi; } | jq '.idle_compaction_declined = true' >"$tmp" || { rm -f "$tmp"; echo "failed: $f is not valid JSON; decline not recorded" >&2; return 1; }
      mv -f "$tmp" "$f"
      echo "changed: idle_compaction_declined is true in $f" ;;
  esac
}

is_alias() { # name: a skill we generated, recognised by its marker
  [ -f "$CFG/skills/$1/SKILL.md" ] && grep -qF "$ALIAS_MARKER" "$CFG/skills/$1/SKILL.md"
}

alias_text() { # name replacement-skill
  cat <<EOF_ALIAS
---
name: $1
description: Runs /artisan-agent:$2 when you type /$1, in place of the upstream skill it replaces.
disable-model-invocation: true
---

$ALIAS_MARKER

Invoke the \`artisan-agent:$2\` skill with the Skill tool, passing these arguments through unchanged: \$ARGUMENTS
EOF_ALIAS
}

cmd_aliases() {
  local name= repl= rest= skill=
  mkdir -p "$CFG/skills"
  while read -r name repl rest; do
    case $name in ''|'#'*) continue ;; esac
    skill=${repl##*:}
    if [ ! -f "$PLUGIN_ROOT/skills/$skill/SKILL.md" ]; then
      echo "skipped: $name (its replacement $repl does not exist in the plugin)"; continue
    fi
    if [ -e "$CFG/skills/$name" ] && ! is_alias "$name"; then
      echo "skipped: $name (a personal skill of that name exists and is not an alias; left alone)"; continue
    fi
    if is_alias "$name" && [ "$(cat "$CFG/skills/$name/SKILL.md")" = "$(alias_text "$name" "$skill")" ]; then
      echo "unchanged: $name"; continue
    fi
    mkdir -p "$CFG/skills/$name"
    alias_text "$name" "$skill" >"$CFG/skills/$name/SKILL.md"
    echo "installed: $name -> $repl"
  done <"$REPLACED_LIST"
}

cmd_scan() {
  local up= name= pid= scope= ppath= ver= value=
  up=$(upstream_names)
  json installs "$CFG" | while IFS=$'\037' read -r pid scope ppath ver; do
    printf 'project-install:%s:%s:%s\tproject-install\t%s %s-scope install (version %s) at %s; projects should only enable it\n' \
      "$pid" "$scope" "$ppath" "$pid" "$scope" "$ver" "$ppath"
  done
  if [ -d "$CFG/skills" ]; then
    for name in $PERSONAL_PLUGIN_SKILLS; do
      if [ -e "$CFG/skills/$name" ]; then printf 'plugin-skill:%s\tpersonal-plugin-skill\tpersonal %s; now ships in the artisan-agent plugin\n' "$name" "$name"; fi
    done
    for name in $up; do
      if [ -e "$CFG/skills/$name" ] && ! is_alias "$name"; then printf 'stale-skill:%s\tstale-upstream-skill\tpersonal copy of upstream skill %s\n' "$name" "$name"; fi
    done
  fi
  # shellcheck disable=SC2086
  json overrides "$CFG" $up $PERSONAL_PLUGIN_SKILLS | while IFS=$'\t' read -r name value; do
    printf 'override:%s\thiding-override\tskillOverrides "%s": "%s" only hides a skill being replaced\n' "$name" "$name" "$value"
  done
  return 0
}

trash_skill() {
  local name=$1 dest=
  [ -e "$CFG/skills/$name" ] || { echo "skipped: $name is already gone"; return 0; }
  mkdir -p "$TRASH"
  dest=$TRASH/$name.$(date +%Y%m%d%H%M%S)
  [ -e "$dest" ] && dest=$dest.$$
  mv "$CFG/skills/$name" "$dest"
  echo "moved to trash: $name -> $dest"
}

# The claude CLI finds a project-scope install by the current directory, so the uninstall must
# run inside the project's path. When that folder is gone, recreate it (only the missing
# levels), run the CLI's own uninstall, then remove the levels we created if still empty.
uninstall_in_project() { # plugin scope path
  local pid=$1 scope=$2 ppath=$3 d= created="" recreated=0 rc=0 sfile= enabled=
  # The CLI also deletes the plugin's enabledPlugins key from the project's settings. Project setup
  # wrote that key on purpose, so note it now (only when the folder is there) and add it back after.
  if [ -d "$ppath" ]; then
    case $scope in local) sfile=$ppath/.claude/settings.local.json ;; *) sfile=$ppath/.claude/settings.json ;; esac
    if [ -f "$sfile" ]; then enabled=$(json enabled-value "$sfile" "$pid" 2>/dev/null || true); fi
  fi
  if [ ! -d "$ppath" ]; then
    d=$ppath
    while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do
      created="$created$d"$'\n'   # deepest first, one per line
      d=$(dirname "$d")
    done
    mkdir -p "$ppath" || { echo "failed: cannot recreate $ppath to uninstall $pid ($scope)" >&2; return 1; }
    recreated=1
  fi
  (cd "$ppath" && "$CLAUDE_BIN" plugin uninstall "$pid" --scope "$scope" >/dev/null) || rc=$?
  if [ "$recreated" = 1 ]; then
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      rmdir "$d" 2>/dev/null || echo "kept: $d is not empty after the uninstall" >&2
    done <<EOF_CREATED
$created
EOF_CREATED
  fi
  if [ -n "$enabled" ] && [ -f "$sfile" ] && [ -n "$(json restore-enabled "$sfile" "$pid" "$enabled")" ]; then
    echo "kept: enabledPlugins.$pid in $sfile"
  fi
  if [ "$rc" = 0 ]; then
    if [ "$recreated" = 1 ]; then echo "uninstalled: $pid ($scope) at $ppath (project folder was gone; recreated it for the uninstall and removed it again)"
    else echo "uninstalled: $pid ($scope) at $ppath"; fi
  else
    echo "failed: claude plugin uninstall $pid --scope $scope in $ppath" >&2
  fi
  return "$rc"
}

cmd_remove() {
  local id= kind= rest= pid= scope= ppath= status=0
  [ $# -gt 0 ] || { echo "remove: no ids given; nothing removed" >&2; return 0; }
  for id in "$@"; do
    kind=${id%%:*}
    rest=${id#*:}
    case $kind in
      stale-skill|plugin-skill) trash_skill "$rest" ;;
      override) json drop-override "$CFG" "$rest" ;;
      project-install)
        pid=${rest%%:*}; rest=${rest#*:}; scope=${rest%%:*}; ppath=${rest#*:}
        if [ -z "$ppath" ]; then
          echo "failed: $pid ($scope) has no project path in the registry; nothing to run the uninstall in" >&2
          status=1
        elif ! uninstall_in_project "$pid" "$scope" "$ppath"; then
          status=1
        fi ;;
      *) echo "unknown id: $id" >&2; status=1 ;;
    esac
  done
  return $status
}

case ${1:-} in
  init) cmd_init ;;
  check) cmd_check ;;
  scan) cmd_scan ;;
  aliases) cmd_aliases ;;
  remove) shift; cmd_remove "$@" ;;
  merge-gate) shift; [ $# -le 1 ] || { echo "usage: machine-setup.sh merge-gate [auto|local|ci]" >&2; exit 2; }; cmd_merge_gate "$@" ;;
  merge-batch)
    shift
    if [ $# -gt 1 ] || { [ $# -eq 1 ] && [ "$1" != on ] && [ "$1" != off ]; }; then
      echo "usage: machine-setup.sh merge-batch [on|off]" >&2; exit 2
    fi
    cmd_merge_batch "$@" ;;
  suite-host)
    shift
    cmd_suite_host "$@" ;;
  capabilities) shift; cmd_capabilities "$@" ;;
  voice-import) shift; [ $# -le 1 ] || { echo "usage: machine-setup.sh voice-import [state|yes|no]" >&2; exit 2; }; cmd_voice_import "$@" ;;
  idle-compaction) shift; [ $# -le 1 ] || { echo "usage: machine-setup.sh idle-compaction [state|yes|no]" >&2; exit 2; }; cmd_idle_compaction "$@" ;;
  *) echo "usage: machine-setup.sh init|check|scan|aliases|remove ID...|merge-gate [auto|local|ci]|merge-batch [on|off]|suite-host [NAME|none] [--own-names NAME...|none]|capabilities [NAME...|none]|voice-import [state|yes|no]|idle-compaction [state|yes|no]" >&2; exit 2 ;;
esac
