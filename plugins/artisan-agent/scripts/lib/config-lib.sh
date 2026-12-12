# Shared definitions for the project config (config.sh, plan.sh, state.sh).
# Sourced, never run. The settings and their defaults are written once, in
# ${CLAUDE_PLUGIN_ROOT}/templates/config.yml.
#
# Portable to bash 3.2 (macOS) and Linux. Needs jq and python3.

CONFIG_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONFIG_TEMPLATE="$CONFIG_LIB_DIR/../../templates/config.yml"

# config_yaml_json file: the file as JSON on stdout (the plain YAML subset in
# lib/yaml-subset.py). Fails with the offending line on stderr.
config_yaml_json() {
  python3 -I "$CONFIG_LIB_DIR/yaml-subset.py" "$1"
}

# The Agent standards repo (#545): a cached clone, shared with guardrails.sh.
STANDARDS_CACHE=${ARTISAN_TEAM_CACHE:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/artisan-agent-team}
STANDARDS_URL_BASE=${ARTISAN_TEAM_URL_BASE:-https://github.com/}

# standards_dir owner/name: where its clone is cached.
standards_dir() { printf '%s/%s\n' "$STANDARDS_CACHE" "$(printf %s "$1" | tr / _)"; }

# standards_clone owner/name: clone it into the cache unless it is there. Built
# aside and moved into place, so a concurrent reader never sees half a clone.
standards_clone() {
  local dir= tmp=
  dir=$(standards_dir "$1")
  [ ! -d "$dir/.git" ] || return 0
  mkdir -p "$STANDARDS_CACHE" || return 1
  tmp=$(mktemp -d "$STANDARDS_CACHE/.clone.XXXXXX") || return 1
  if GIT_TERMINAL_PROMPT=0 git clone -q "$STANDARDS_URL_BASE$1" "$tmp/repo" 2>/dev/null; then
    [ -d "$dir/.git" ] || mv "$tmp/repo" "$dir"
  fi
  rm -rf "$tmp"
  [ -d "$dir/.git" ]
}

# jq definitions shared by every reader and writer of config numbers.
#   standards_name: the Agent standards repo a config (.) names, or null;
#     agent_standards_repo, else its alias team_guardrails_repo.
#   with_standards_name: the config with that name under agent_standards_repo only.
#   effective($defaults): the project config (.) merged over the defaults.
#     A missing or empty key falls back to its default; a value of the wrong
#     type is an error naming the key.
#   override($key; $value): the effective config (.) with one setting changed
#     for this run. The key must be a setting (a dotted path to a number,
#     true/false or text), or a model under estimate_multipliers or minimum_estimates; the value
#     must have the setting's type. Errors name what is wrong.
#   run_override($key; $value): a plan, or the plan in a state file (.), with one
#     setting overridden for this run: .config changed, .overrides[$key] =
#     {value, project} (project: the value before this run touched it), and
#     max_agents, attempts_per_ticket and budget_usd kept in step with the config.
#   parse_value: a command-line string as a number, true/false, null or text.
#   settings_list: every setting as [{key, value}], keys dotted, in file order.
#   orchestrator_settings($defaults): from a plan's config (., null for none),
#     orchestrator_turns, orchestrator_usd_per_turn and orchestrator_restarts
#     (#707), each key it lacks from
#     $defaults (templates/config.yml): a plan from before a setting gets its default.
#   orchestrator_turns_for($t; $ci): a wave orchestrator's --max-turns from the
#     effective config (.): orchestrator_turns base + per_ticket x T + per_ci_gate
#     x T when $ci is 1 (#175). $t is the tickets the wave can take.
#   orchestrator_estimate_for($turns): its estimate in dollars with none given,
#     $turns x orchestrator_usd_per_turn, to the cent and at least $0.01 (#216).
CONFIG_JQ_DEFS='
  def strip_nulls: if type == "object" then with_entries(select(.value != null) | .value |= strip_nulls) else . end;
  def leaves: paths(type != "object" and type != "array");
  def kind: if type == "null" or type == "string" then "text" elif type == "boolean" then "true/false" else type end;
  def check_against($d; $path):
    . as $v
    | if ($d | type) == "object" and ($path | length) > 0 and ($path[-1] == "areas") then
        (if ($v | type) == "object" then . else error("areas must be a map of named path sets") end)
      elif ($path == ["test_selection"]) then
        (if IN("on", "shadow", "off") then . else error("test_selection must be on, shadow or off, not \(.)") end)
      elif ($path == ["minimum_estimates"]) then
        (if ($v | type) != "object" then error("minimum_estimates must be a map of model to dollars")
         elif ([$v[] | select(type != "number" or . < 0)] | length) > 0 then error("minimum_estimates values must be numbers, not negative")
         else . end)
      elif ($path == ["estimate_multipliers"]) then
        (if ($v | type) != "object" then error("estimate_multipliers must be a map of model to number")
         elif ([$v[] | select(type != "number" or . <= 0)] | length) > 0 then error("estimate_multipliers values must be positive numbers")
         else . end)
      elif ($path == ["ci_gate", "runner_wait_minutes"]) then
        (if ($v | type) != "array" or ([$v[] | select(type != "number" or . < 0 or floor != .)] | length) > 0
         then error("ci_gate.runner_wait_minutes must be a list of whole minutes, not negative") else . end)
      elif ($path == ["tracker", "board"]) then
        (if ($v | type) != "object" then error("tracker.board must be a map: owner, number, fields_at_filing")
         elif ($v | length) == 0 then .
         elif (($v.owner // "") | type) != "string" or ($v.owner // "") == "" then error("tracker.board.owner must be the project owner'"'"'s login")
         elif ($v.number | type) != "number" or $v.number < 1 or ($v.number | floor) != $v.number then error("tracker.board.number must be the project number, a whole number")
         elif (($v.fields_at_filing // []) | type) != "array" or ([($v.fields_at_filing // [])[] | select(type != "string" or . == "")] | length) > 0 then error("tracker.board.fields_at_filing must be a list of field names")
         elif ([$v | keys[] | select(IN("owner", "number", "fields_at_filing") | not)] | length) > 0 then error("tracker.board takes only owner, number and fields_at_filing")
         else . end)
      elif ($d | type) == "object" then
        (if ($v | type) != "object" then error("\($path | join(".")) must be a map")
         else reduce ($v | keys_unsorted[]) as $k ($v;
           if $d | has($k) then .[$k] |= check_against($d[$k]; $path + [$k]) else . end) end)
      elif ($d | kind) != ($v | kind) then
        error("\($path | join(".")) must be \($d | kind), not \($v | kind)")
      elif ($v | type) == "number" and $v < 0 then
        error("\($path | join(".")) must not be negative")
      else . end;
  def standards_name: .agent_standards_repo // .team_guardrails_repo;
  def with_standards_name:
    standards_name as $n | del(.team_guardrails_repo)
    | if $n == null then . else .agent_standards_repo = $n end;
  def effective($defaults): ($defaults * (. // {} | strip_nulls)) | check_against($defaults; []);
  def parse_value:
    if test("^-?([0-9]+|[0-9]*\\.[0-9]+)$") then tonumber
    elif . == "true" then true elif . == "false" then false
    elif . == "null" or . == "" then null else . end;
  def override($key; $value):
    ($key | split(".")) as $p
    | if ($p | length) == 2 and $p[0] == "estimate_multipliers" then
        (if ($value | type) == "number" and $value > 0 then setpath($p; $value)
         else error("estimate_multipliers.\($p[1]) must be a positive number") end)
      elif ($p | length) == 2 and $p[0] == "minimum_estimates" then
        (if ($value | type) == "number" and $value >= 0 then setpath($p; $value)
         else error("minimum_estimates.\($p[1]) must be a number, not negative") end)
      elif ([leaves] | index([$p])) == null then
        error("\($key) is not a setting; settings are: \([leaves | join(".")] | join(", "))")
      elif (getpath($p) | kind) != ($value | kind) then
        error("\($key) must be \(getpath($p) | kind), not \($value | kind)")
      elif ($value | type) == "number" and $value < 0 then error("\($key) must not be negative")
      else setpath($p; $value) end;
  def run_override($key; $value):
    .config as $before
    | .config |= override($key; $value)
    | ($before | getpath($key | split("."))) as $was
    | .overrides = ((.overrides // {}) | .[$key] = {value: $value,
        project: (if has($key) then .[$key].project else $was end)})
    | .max_agents = .config.max_agents
    | .attempts_per_ticket = .config.attempts_per_ticket
    | if (.estimate_usd | type) == "number"
      then .budget_usd = ((.estimate_usd * (1 + .config.overrun_allowance_percent / 100) * 100 | round) / 100)
      else . end;
  def orchestrator_settings($defaults):
    . as $c
    | {orchestrator_turns: ($defaults.orchestrator_turns + ($c.orchestrator_turns // {})),
       orchestrator_usd_per_turn: ($c.orchestrator_usd_per_turn // $defaults.orchestrator_usd_per_turn),
       orchestrator_restarts: ($c.orchestrator_restarts // $defaults.orchestrator_restarts // 0)};
  def orchestrator_turns_for($t; $ci):
    .orchestrator_turns as $k | $k.base + $k.per_ticket * $t + $k.per_ci_gate * $t * $ci | ceil;
  def orchestrator_estimate_for($turns):
    [($turns * .orchestrator_usd_per_turn * 100 | round) / 100, 0.01] | max;
  def settings_list:
    . as $c
    | [leaves | select(.[0] != "areas" and .[0] != "tracker" and .[0] != "estimate_multipliers" and .[0] != "human_check_phrases" and .[0] != "running_app_phrases" and .[0] != "merge_gate_skip_paths" and .[0] != "main_checkout_runtime")
       | {key: join("."), value: (. as $p | $c | getpath($p))}]
    + (if ($c.areas | length) == 0 then [{key: "areas", value: "none"}]
       else [$c.areas | to_entries[] | {key: "areas.\(.key)", value: (.value | tojson)}] end)
    + (if ($c.estimate_multipliers | length) == 0 then [{key: "estimate_multipliers", value: "none"}]
       else [$c.estimate_multipliers | to_entries[] | {key: "estimate_multipliers.\(.key)", value: .value}] end)
    + [{key: "human_check_phrases", value: (($c.human_check_phrases // []) | if length == 0 then "none" else map(tostring) | join(", ") end)}]
    + [{key: "running_app_phrases", value: (($c.running_app_phrases // []) | if length == 0 then "none" else map(tostring) | join(", ") end)}]
    + [{key: "merge_gate_skip_paths", value: (($c.merge_gate_skip_paths // []) | if length == 0 then "none" else map(tostring) | join(", ") end)}]
    + [{key: "tracker.board", value: (($c.tracker.board // {}) | if length == 0 then "none"
        else "\(.owner)/\(.number), fields at filing: \((.fields_at_filing // []) | if length == 0 then "none" else join(", ") end)" end)}]
    + [{key: "main_checkout_runtime", value: (($c.main_checkout_runtime // []) | if length == 0 then "none" else map(tostring) | join(", ") end)}];
'
