# The ADRs that govern a ticket, for the worker's and the verifier's briefs
# (#613). Sourced by wave.sh and verify.sh; needs SCRIPT_DIR. Portable to bash 3.2.
#
# governing_adrs <main> <ticket> <repo> <ticket_path> <title> <expected> <expected_files_json>
#   prints one brief line per ADR in <main>/docs/adr that governs the ticket,
#   as "  - <adr file>: <title> (<why>)", and nothing when none does. The
#   ADRs are read from disk at the call, so one written after the ticket was
#   published counts. The ticket's text is its body and comments (or its
#   ticket file), title and expected output; a comment the pipeline posted
#   (it carries an "<!-- artisan-agent:" marker) is left out, so the run's own
#   notes never match an ADR; when the tracker can't be read,
#   the title and expected output alone are matched. Never fails.

governing_adrs() {
  local main=$1 t=$2 repo=$3 path=$4 title=$5 expected=$6 files=${7:-null}
  local dir="$main/docs/adr" text="" json="" f=""
  local args=()
  [ -d "$dir" ] || return 0
  if [ -n "$path" ]; then
    case "$path" in /*) ;; *) path="$main/$path" ;; esac
    text=$(cat "$path" 2>/dev/null) || text=""
  else
    text=$(gh issue view "$t" -R "$repo" --json body,comments 2>/dev/null \
      | jq -r '.body // "", ((.comments // [])[].body // "" | select(test("<!-- artisan-agent:") | not))' 2>/dev/null) || text=""
  fi
  while IFS= read -r f; do
    [ -n "$f" ] && args+=(--files "$f")
  done < <(jq -r 'if type == "array" then .[] else empty end' <<<"$files" 2>/dev/null)
  json=$(printf '%s\n%s\n%s\n' "$title" "$expected" "$text" \
    | "$SCRIPT_DIR/adr-check.sh" govern --adr-dir "$dir" ${args[@]+"${args[@]}"} 2>/dev/null) || return 0
  jq -r --arg d "$dir" '.[] | "  - \($d)/\(.file): \(.title) (\(.why))"' <<<"$json" 2>/dev/null || true
}
