#!/usr/bin/env bash
# The plan step's arithmetic: turn a draft plan into the run envelope the
# Artisan approves in one go, and render it for that approval.
#
# Usage:
#   plan.sh build --draft FILE [--config FILE] [--history DIR] [--prices FILE]
#                 [--standards FILE] [--set key=value]...
#                 [--override-human-check <ticket> "<criterion>" --why TEXT]...
#                 [--override-merge-gate <ticket> "<criterion>" --why TEXT]...
#                 [--override-proof <ticket> "<criterion>" --why TEXT]...
#                 [--override-open-decision <ticket> --why TEXT]...
#                                 print the plan (JSON) for state.sh init
#   plan.sh drop --draft FILE <ticket>
#                                 file each open decision the draft records on
#                                 the ticket and on every ticket in scope that
#                                 depends on it (blocked_by, or its Human check)
#                                 through questions.sh (criterion 8, raised at
#                                 the plan step, --non-blocking, no run), then
#                                 take them all out of the draft: scope, waves,
#                                 tickets, open_decisions, their gates and a
#                                 hands-on pick. Records {ticket, title, filed,
#                                 dependents} in the draft's `dropped`; each
#                                 filing is written to the draft as it lands,
#                                 so a retry files only what is left. 1: the
#                                 ticket has no open decision, or a filing failed
#   plan.sh render <plan.json>    print the approval: waves, models, estimates,
#                                 Max Agents and every config number
#
# The draft is the orchestrator's proposal: run_id, repo, integration_branch,
# scope, waves, gates, and per ticket a title, model, expected_output,
# blocked_by (required: the ticket numbers of its open blockers, [] for none) and
# expected size {input_tokens, output_tokens, minutes}. build adds:
#   config         the project config (config.sh) with this run's overrides
#   overrides      {key: {value, project}} for every --set; never written to config.yml
#   max_agents, attempts_per_ticket   from the config
#   tickets.<t>.estimate_usd, .estimate_basis, .caps
#   tickets.<t>.priority   0 for the first ticket, one lower for each next, in scope
#                  order with "ci": true tickets first; a draft's own is kept (#416)
#   hands_on       when the draft has a "hands_on" object {ticket, focus, minutes?}
#                  (at most one per plan; blocked_by per ticket gives the critical
#                  path): the ticket, its focus, whether it is on the critical path
#                  and the delay it costs the run (human.sh annotate)
#   estimate_usd   the total; budget_usd = total + overrun allowance
#   human_check_flags  each criterion that reads as needing a person, from a
#                  ticket's optional `acceptance` list in the draft (which
#                  wins; its issue is then not read) or, with none, from the
#                  ticket's issue body (gh issue view, scripts/lib/criteria.py
#                  extract; the criteria then show in tickets.<t>.acceptance).
#                  An issue that can't be read (no gh, offline) leaves the
#                  build succeeding, with those tickets named on stderr
#                  as unchecked (references/human-checks.md,
#                  plus config human_check_phrases): [{ticket, criterion, phrase}];
#                  one measured on the run's PR or CI run after merge (#244,
#                  criteria.py after_merge_criterion) also has after_merge: true.
#                  Every ticket's issue body is also read for a playtest checklist
#                  (criteria.py playtest), kept in tickets.<t>.playtest and flagged
#                  with the phrase "playtest checklist" (#459).
#                  While one stands the plan is not approvable: render says so
#                  and state.sh init refuses it. Split it into a Human check
#                  (to-plan.sh split-human-check) or override it:
#   criteria_missing  the tickets with no acceptance criteria anywhere: not in
#                  the draft, the issue body or a triage "Agent Brief" comment
#                  (criteria.py ticket; body wins, then the newest comment;
#                  a heading "Agent brief (triage, <date>)" needs no disclaimer).
#                  A draft's own `acceptance` list does not hide one (#480):
#                  verify.sh reads the tracker, so a ticket whose issue has no
#                  criteria is listed whatever the draft says (not one with a
#                  ticket_path, which verify.sh reads from its file).
#                  tickets.<t>.acceptance_source says where a read list came
#                  from ("body" or the comment's url). While one stands the
#                  plan is not approvable: render says so, state.sh init refuses.
#   running_app_flags  each criterion containing a phrase of the config's
#                  running_app_phrases (a value only the running app gives),
#                  [{ticket, criterion, phrase}] (#424); a warning, never
#                  blocks approval
#   undeclared_dependency_flags  each criterion that cites another ticket of the
#                  plan ("#12") that the ticket is not blocked by, directly or
#                  through others: [{ticket, criterion, needs}] (#424); a warning
#   human_check_overrides  [{ticket, criterion, why}], one per
#                  --override-human-check, the Artisan's reason recorded
#   merge_gate_flags  each criterion, read as for human_check_flags, that reads
#                  as needing CI, a pull request or the full suite but that
#                  the verifier wouldn't leave to the merge gate (#213,
#                  criteria.py needs_merge_gate): [{ticket, criterion, needs}].
#                  The merge gate already checks it. While one stands the plan
#                  is not approvable: drop it, reword it to a merge-gate
#                  criterion ("CI is green", "The PR shows ...") and rebuild,
#                  or override it:
#   merge_gate_overrides  [{ticket, criterion, why}], one per
#                  --override-merge-gate, the Artisan's reason recorded
#   proof_flags    each criterion with a time limit, a repeat count or a load
#                  condition that names no proof command (#815, #886; the rule
#                  to-plan.sh check uses, lib/to-plan.py proof_flags): [{ticket,
#                  criterion, measures}]. While one stands the plan is not
#                  approvable: name the command in the ticket or relax the
#                  criterion and rebuild, or override it:
#   proof_overrides  [{ticket, criterion, why}], one per --override-proof, the
#                  Artisan's reason recorded
#   open_decision_flags  each open decision the draft's optional
#                  `open_decisions` [{ticket, case, harm, recommendation}]
#                  records (references/open-decisions.md; the case is
#                  incomplete, misaligned, invented or adr; a blank harm or
#                  recommendation, or a ticket outside scope, is refused),
#                  less the overridden: listed first under "Needs your
#                  attention". While one stands the plan is not approvable and
#                  state.sh init refuses it. File it and take the ticket out
#                  with its dependents (plan.sh drop), or override it:
#   open_decision_overrides  [{ticket, why}], one per --override-open-decision,
#                  the Artisan's reason for keeping that ticket's open
#                  decisions in the run
#   verifier_deadline {deadline_seconds, measured_seconds, allowance_seconds,
#                  criteria, source, runs, note} (#347): the verifier's
#                  deadline for the ticket with the most criteria, from the
#                  recorded checks' measured time (verifier-deadline.sh);
#                  render shows it and its source.
#   gates          the draft's, with the end gate added when it has none and
#                  the draft has no end_gate_removed: true (#614)
#   recorded_checks the recorded checks (checks.sh json over --standards,
#                  default CODING_STANDARDS.md at the checkout's top):
#                  {recorded, file, commands, suite} or {recorded: false, reason}
#   suite_command, suite_source
#                  with checks recorded, a draft without suite_command gets
#                  the recorded checks' suite (checks.sh suite): "recorded";
#                  a draft naming another command keeps it as "changed", shown
#                  as a change for the Artisan to approve. With none recorded,
#                  the draft's command (and its optional suite_found, where it
#                  was found) is "discovered", shown as a fallback; no command
#                  at all is "none".
#   worktree_setup_warning  {file: "package.json"} when the checkout's top
#                  has a package.json and the run's config.worktree_setup is
#                  empty (#252): shown under "Needs your attention"; never
#                  blocks approval. Absent otherwise.
#   shared_folder_warnings  [{entry, tickets}], one per expected_files entry
#                  ending in "/" that two or more tickets in scope list (#415):
#                  each such ticket overlaps the others, so the wave picker
#                  runs them one at a time. Shown under "Needs your attention";
#                  never blocks approval. [] when none.
#   same_behaviour {ran, pairs: [{tickets, recommendation, why}], why?}: the
#                  pairs of tickets that change the same behaviour, each with
#                  fold, blocking_edge or run_both, from one capped cheap model
#                  call (same-behaviour.sh, #995; config same_behaviour). Shown
#                  under "Needs your attention", as is a call that failed or hit
#                  its cap; never blocks approval.
#   merge_gate     only on a machine whose merge gate runs on CI (merge-gate.sh
#                  mode): {mode: "ci", workflow, timeout_minutes,
#                  minutes_per_merge, from_runs, note?}, the expected CI
#                  minutes per merge from the gate workflow's recent runs
#                  (merge-gate.sh minutes). Absent on a local machine.
#   unrunnable_checks  [{command, needs, missing, fixes}]: with no gate
#                  workflow, the recorded checks this machine can't run
#                  (checks.sh unrunnable, #576): every attempt fails on one.
#                  Shown under "Needs your attention" with the fixes; never
#                  blocks approval. [] when none.
#   local_gate_skipped_checks  [{command, needs}]: on a local merge gate
#                  with a gate workflow, the recorded checks this machine can't run (checks.sh
#                  ci-only), which the gate never covers (#462, #542); shown under "Needs your
#                  attention" with the mode's source; never blocks approval.
#                  [] on a CI gate, with no gate workflow or with no recorded checks.
#
# Estimates, in estimated dollars:
#   history   when past merged tickets on the same model have logged costs
#             (state.json files under --history, default the project's
#             .artisan-agent/runs): their mean cost x estimate_multipliers
#             (the model's own, else "all", else 1)
#   price     otherwise: the model's price (--prices, default
#             references/model-prices.json) x the ticket's expected tokens
# Floor: an estimate below minimum_estimates (the model's own, else "all", else
# none; config, overridable with --set minimum_estimates.<model>=N) is raised to
# it before caps and totals are derived. estimate_basis then has mode "minimum",
# the minimum, the estimate it replaced and that estimate's own basis.
# Caps follow run-ticket.sh: budget twice the estimate, 40 turns per
# estimated dollar (at least 20), deadline twice the expected minutes.
#
# Exit status: 0 ok, 1 invalid draft, config or prices, 2 bad usage.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PLUGIN_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=lib/config-lib.sh
. "$SCRIPT_DIR/lib/config-lib.sh"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'plan.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but was not found on PATH"

runs_dir() {
  local common=
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
  printf '%s/.artisan-agent/runs\n' "$(dirname "$common")"
}

# history_json dir run-id: [{model, cost}] for every merged ticket with a
# logged cost in another run's state file.
history_json() {
  local dir="$1" run_id="$2" f=
  {
    if [ -n "$dir" ] && [ -d "$dir" ]; then
      for f in "$dir"/*/state.json; do
        [ -f "$f" ] || continue
        jq -c --arg run "$run_id" '
          select(.schema_version == 1 and .run_id != $run)
          | .plan.tickets as $pt
          | .tickets | to_entries[]
          | select(.value.status == "merged" and ((.value.cost_usd // 0) > 0)
                   and ($pt[.key].model // null) != null)
          | {model: $pt[.key].model, cost: .value.cost_usd}' "$f" 2>/dev/null || true
      done
    fi
  } | jq -s .
}

cmd_build() {
  local draft= config= history= prices="$PLUGIN_DIR/references/model-prices.json" standards=
  local sets=() cfg= hist= out= checks= suite= overrides='[]' ov= flags=
  history=$(runs_dir)
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) [ $# -ge 2 ] || usage; draft=$2; shift 2 ;;
      --config) [ $# -ge 2 ] || usage; config=$2; shift 2 ;;
      --history) [ $# -ge 2 ] || usage; history=$2; shift 2 ;;
      --prices) [ $# -ge 2 ] || usage; prices=$2; shift 2 ;;
      --standards) [ $# -ge 2 ] || usage; standards=$2; shift 2 ;;
      --set)
        [ $# -ge 2 ] || usage
        case "$2" in *=*) ;; *) die "--set needs key=value, got $2" ;; esac
        sets+=("$2"); shift 2 ;;
      --override-human-check|--override-merge-gate|--override-proof)
        [ $# -ge 3 ] || usage
        overrides=$(jq -c --arg k "${1#--override-}" --arg t "$2" --arg c "$3" '. + [{kind: $k, ticket: ($t | ltrimstr("#")), criterion: $c, why: ""}]' <<<"$overrides")
        shift 3 ;;
      --override-open-decision)
        [ $# -ge 2 ] || usage
        overrides=$(jq -c --arg t "$2" '. + [{kind: "open-decision", ticket: ($t | ltrimstr("#")), why: ""}]' <<<"$overrides")
        shift 2 ;;
      --why)
        [ $# -ge 2 ] || usage
        [ "$(jq length <<<"$overrides")" -gt 0 ] || die "--why follows the --override-human-check, --override-merge-gate, --override-proof or --override-open-decision it gives the reason for"
        overrides=$(jq -c --arg w "$2" '.[-1].why = $w' <<<"$overrides")
        shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "$draft" ] || usage
  [ -f "$draft" ] || die "no draft: $draft"
  jq -e . "$draft" >/dev/null 2>&1 || die "draft is not JSON: $draft"
  [ -f "$prices" ] || die "no price table: $prices"

  if [ -n "$config" ]; then
    cfg=$("$SCRIPT_DIR/config.sh" show --fetch --file "$config") || exit 1
  elif git rev-parse --git-common-dir >/dev/null 2>&1; then
    cfg=$("$SCRIPT_DIR/config.sh" show --fetch) || exit 1
  else
    cfg=$("$SCRIPT_DIR/config.sh" defaults) || exit 1 # outside a repository: no project config
  fi
  hist=$(history_json "$history" "$(jq -r '.run_id // ""' "$draft")")
  # The recorded checks, read only through checks.sh.
  local where=()
  [ -z "$standards" ] || where=(--file "$standards")
  checks=$("$SCRIPT_DIR/checks.sh" json ${where[@]+"${where[@]}"}) || exit 1
  suite=$("$SCRIPT_DIR/checks.sh" suite ${where[@]+"${where[@]}"} 2>/dev/null) || suite=

  if ! out=$(jq -n --slurpfile d "$draft" --slurpfile prices "$prices" \
      --argjson cfg "$cfg" --argjson hist "$hist" --argjson checks "$checks" --arg suite "$suite" --args "$CONFIG_JQ_DEFS"'
    def round2: (. * 100 | round) / 100;
    def need($cond; $msg): if $cond then . else error($msg) end;
    $d[0] as $d | $prices[0].models as $price
    | $d
    | need(type == "object" and (.run_id | type == "string") and (.repo | type == "string")
           and (.integration_branch | type == "string") and (.scope | type == "array")
           and (.scope | length) > 0;
           "the draft needs run_id, repo, integration_branch and a non-empty scope")
    | need((has("spec") | not) or .spec == null
           or ((.spec | type) == "object" and (.spec.number | type) == "number" and (.spec.title | type) == "string");
           "the draft spec must be {number, title} (number a number, title a string), got \(.spec | tojson)")
    | .scope |= map(tostring)
    | .waves = ((.waves // []) | map(map(tostring)))
    | . as $plan
    | need(([.waves[][] | select(. as $t | $plan.scope | index($t) | not)] | length) == 0;
           "waves name tickets outside the scope: \([.waves[][] | select(. as $t | $plan.scope | index($t) | not)] | join(", "))")
    # The run config: the project config with each --set applied in turn.
    | .config = $cfg | .overrides = {}
    | .max_agents = .config.max_agents | .attempts_per_ticket = .config.attempts_per_ticket
    | reduce ($ARGS.positional[] | capture("^(?<k>[^=]+)=(?<v>.*)$")) as $s
        (.; run_override($s.k; $s.v | parse_value))
    | .tickets = (.tickets // {})
    | reduce .scope[] as $t (.;
        (.tickets[$t] // error("ticket \($t) is in scope but has no entry in tickets")) as $tk
        | ($tk.model // error("ticket \($t) has no model")) as $m
        | need(($tk.blocked_by | type) == "array";
               "ticket \($t) has no blocked_by (the open blockers resolve-scope.sh returned; [] for none)")
        | ($tk.expected // {}) as $x
        | need(($x.minutes | type) == "number" and $x.minutes > 0;
               "ticket \($t) needs expected.minutes")
        | [$hist[] | select(.model == $m) | .cost] as $past
        | (if ($past | length) > 0 then
             ((.config.estimate_multipliers[$m] // .config.estimate_multipliers.all // 1)) as $mult
             | ($past | add / length) as $mean
             | {usd: ($mean * $mult),
                basis: {mode: "history", tickets: ($past | length), mean_usd: ($mean | round2), multiplier: $mult}}
           else
             ($price[$m] // error("no price for model \($m); add it to the price table")) as $p
             | need(($x.input_tokens | type) == "number" and ($x.output_tokens | type) == "number";
                    "ticket \($t) needs expected.input_tokens and expected.output_tokens (no history for \($m))")
             | {usd: ($x.input_tokens / 1000000 * $p.input_per_mtok + $x.output_tokens / 1000000 * $p.output_per_mtok),
                basis: {mode: "price", input_per_mtok: $p.input_per_mtok, output_per_mtok: $p.output_per_mtok,
                        input_tokens: $x.input_tokens, output_tokens: $x.output_tokens}}
           end) as $e
        | ((.config.minimum_estimates[$m] // .config.minimum_estimates.all // 0) | round2) as $min
        | (if ($e.usd | round2) < $min
           then {usd: $min, basis: {mode: "minimum", model: $m, minimum_usd: $min,
                                    estimated_usd: ($e.usd | round2), was: $e.basis}}
           else $e end) as $e
        | ([$e.usd | round2, 0.01] | max) as $usd
        | .tickets[$t] = ($tk + {
            estimate_usd: $usd,
            estimate_basis: $e.basis,
            caps: {
              max_budget_usd: ($usd * 2 | round2),
              max_turns: ([$usd * 40 | ceil, 20] | max),
              deadline_seconds: ($x.minutes * 120 | ceil)
            }
          }))
    # Priority from the approved order (#416): tickets marked "ci": true first
    # (the owner rule), then the rest, each group in scope order (plan order,
    # then listed order). The frontier is sorted by priority, highest first,
    # so the first gets 0 and each next one a step lower; a ticket lever.sh
    # add records (priority 1, urgent 2) still sorts ahead of all of them.
    # A priority the draft already sets is kept.
    | ([.scope[] as $t | select(.tickets[$t].ci == true) | $t] + [.scope[] as $t | select(.tickets[$t].ci != true) | $t]) as $order
    | reduce range(0; $order | length) as $i (.;
        .tickets[$order[$i]].priority = (.tickets[$order[$i]].priority // (0 - $i)))
    | .estimate_usd = ([.scope[] as $t | .tickets[$t].estimate_usd] | add | round2)
    | .budget_usd = (.estimate_usd * (1 + .config.overrun_allowance_percent / 100) | round2)
    # The suite: the recorded checks unless the draft changes it, visibly.
    | .recorded_checks = ({recorded: $checks.recorded, file: $checks.file, commands: [$checks.checks[].command]}
                 + (if $checks.recorded then {suite: $suite} else {reason: $checks.reason} end))
    | (.suite_command // "") as $s
    | if $checks.recorded then
        if $s == "" or $s == $suite then .suite_command = $suite | .suite_source = "recorded"
        else .suite_source = "changed" end
      elif $s == "" then .suite_command = null | .suite_source = "none"
      else .suite_source = "discovered" end
  ' ${sets[@]+"${sets[@]}"} 2>&1); then
    die "$(printf '%s' "$out" | sed 's/^jq: error[^:]*: //; s/ (at <unknown>)$//')"
  fi
  # On a CI machine, what each merge's gate costs in CI time (#139).
  local gate= wf= mins= how=
  how=$("$SCRIPT_DIR/merge-gate.sh" show) || exit 1
  gate=$(jq -r .mode <<<"$how")
  # Which mode and who chose it (#343): the project's config or the machine.
  out=$(printf '%s' "$out" | jq --argjson h "$how" '.merge_gate_mode = {mode: $h.mode, setting: $h.setting, source: $h.source}')
  # A local gate can't run a check this machine lacks a capability for, such as
  # needs: ci, on the merged tree (#462, #542). A warning, never a refusal; [] on
  # a CI gate.
  local unmet=""
  unmet=$("$SCRIPT_DIR/checks.sh" ci-only ${where[@]+"${where[@]}"} | jq -Rsc 'split("\n") | map(select(. != ""))') || exit 1
  # With no gate workflow no CI run covers such a check either (#576), so it is
  # flagged as one nothing can run, whatever the gate mode.
  local unrunnable='[]'
  if [ -z "$(jq -r '.config.ci_gate.workflow // empty' <<<"$out")" ]; then
    unrunnable=$("$SCRIPT_DIR/checks.sh" unrunnable --json ${where[@]+"${where[@]}"}) || exit 1
  fi
  out=$(printf '%s' "$out" | jq --argjson c "$checks" --argjson unmet "$unmet" --argjson none "$unrunnable" '.unrunnable_checks = $none | .local_gate_skipped_checks =
    (if .merge_gate_mode.mode == "local" and $c.recorded and (.config.ci_gate.workflow // "") != ""
     then [$c.checks[] | select(.command as $k | $unmet | index($k)) | {command, needs}] else [] end)')
  if [ "$gate" = ci ]; then
    wf=$(printf '%s' "$out" | jq -r '.config.ci_gate.workflow // empty')
    mins='{"runs": 0, "minutes": null}'
    if [ -n "$wf" ]; then
      mins=$("$SCRIPT_DIR/merge-gate.sh" minutes --provider "$(printf '%s' "$out" | jq -r '.config.ci_gate.provider // "github-actions"')" \
          --repo "$(jq -r '.repo' "$draft")" --workflow "$wf" 2>/dev/null) \
        || mins='{"runs": 0, "minutes": null, "note": "the gate workflow'"'"'s runs could not be read"}'
    fi
    # An all-low batch's selection reaches the gate workflow through its `tests`
    # input (#842). With selection on, a workflow that doesn't declare it runs
    # the full suite, and the plan says so.
    local tin=null
    if [ -n "$wf" ] && [ "$(printf '%s' "$out" | jq -r '(.config.test_selection // "on") == "on" and ((.config.selected_tests_command // "") | test("^\\s*$") | not)')" = true ]; then
      tin=$("$SCRIPT_DIR/ci-provider.sh" --provider "$(printf '%s' "$out" | jq -r '.config.ci_gate.provider // "github-actions"')" \
          --repo "$(jq -r '.repo' "$draft")" --workflow "$wf" param-defaults . HEAD 2>/dev/null \
        | jq -c '.defaults | has("tests")' 2>/dev/null) || tin=false
      [ -n "$tin" ] || tin=false
    fi
    out=$(printf '%s' "$out" | jq --argjson m "$mins" --arg wf "$wf" --argjson tin "$tin" '.merge_gate = ({mode: "ci",
      workflow: (if $wf == "" then null else $wf end), timeout_minutes: .config.ci_gate.timeout_minutes,
      minutes_per_merge: $m.minutes, from_runs: $m.runs} + (if $m.note then {note: $m.note} else {} end)
      + (if $tin == null then {} else {tests_input: $tin} end))')
  fi
  # A ticket the draft gives no `acceptance` list gets its criteria from its
  # issue body (criteria.py extract); a draft's own list wins, but a body
  # that has no criteria still flags the ticket (#480: verify.sh reads the
  # tracker, not the draft). Tickets whose issue can't be read are named on stderr.
  local repo="" t="" issue="" tc="" pt="" unchecked=""
  repo=$(jq -r '.repo // ""' "$draft")
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    issue=""
    if [ -n "$repo" ] && command -v gh >/dev/null 2>&1; then
      issue=$(gh issue view "$t" -R "$repo" --json body,comments 2>/dev/null) || issue=""
    fi
    if [ -z "$issue" ] || ! tc=$(printf '%s\n' "$issue" | python3 -I "$SCRIPT_DIR/lib/criteria.py" ticket 2>/dev/null); then
      unchecked="${unchecked:+$unchecked, }#$t"
      continue
    fi
    # The ticket's playtest checklist (#459) is read from its body whatever the
    # draft's acceptance says: only a person can play it.
    pt=$(printf '%s' "$issue" | jq -r '.body // ""' | python3 -I "$SCRIPT_DIR/lib/criteria.py" playtest 2>/dev/null) || pt='[]'
    out=$(printf '%s' "$out" | jq --arg t "$t" --argjson c "$tc" --argjson pt "$pt" '
      (if .tickets[$t].acceptance == null
       then .tickets[$t].acceptance = $c.criteria | .tickets[$t].acceptance_source = $c.source else . end)
      | if ($pt | length) > 0 then .tickets[$t].playtest = $pt else . end
      | if ($c.criteria | length) == 0 and (.tickets[$t].ticket_path // "") == "" then .tickets[$t].criteria_unread = true else . end')
  done < <(printf '%s' "$out" | jq -r '.tickets | to_entries[] | select((.value.human_check_for // null) == null) | .key')
  if [ -n "$unchecked" ]; then
    printf 'plan.sh: could not read the issue for %s: those tickets'"'"' criteria were not checked for Human check, merge-gate or proof-command flags\n' "$unchecked" >&2
  fi
  # A ticket that still has no criteria (neither the draft, the body nor an
  # Agent Brief comment gave any) can't be verified: the plan isn't approvable.
  out=$(printf '%s' "$out" | jq '.criteria_missing = [.tickets | to_entries[]
    | select((.value.human_check_for // null) == null
        and ((.value.acceptance != null and (.value.acceptance | length) == 0) or (.value.criteria_unread // false))) | .key]
    | .tickets |= map_values(del(.criteria_unread))')
  # The verifier's deadline (#347), for the ticket with the most criteria: the
  # recorded checks' measured time plus a criteria allowance, or the fixed
  # value without history. A plan's own verifier.minutes is not set here.
  local vcrit= vdl= vleave=
  vcrit=$(printf '%s' "$out" | jq '[.tickets[] | (.acceptance // []) | length] | max // 0')
  [ "$gate" != ci ] || vleave=$suite
  # Where a verifier may run the full suite (test selection in effect, or a
  # local merge gate), its deadline holds it too (#933).
  local -a vfull=()
  local whole=""
  whole=$(jq -r '.suite_command // empty' <<<"$out")   # the run's, as verify.sh reads it
  if [ -n "$whole" ] && { [ "$gate" != ci ] \
      || [ "$(printf '%s' "$out" | jq -r '(.config.test_selection | tostring) != "off" and (.config.test_selection | tostring) != "false" and (.config.selected_tests_command // "" | tostring) != ""')" = true ]; }; then
    local vgate=""
    [ -z "$mins" ] || vgate=$(jq -r 'if .slowest then .slowest * 60 | ceil else empty end' <<<"$mins")
    vfull=(--suite "$whole" ${vgate:+--suite-seconds "$vgate"})
  fi
  vdl=$("$SCRIPT_DIR/verifier-deadline.sh" ${where[@]+"${where[@]}"} --history "$history" --criteria "$vcrit" \
    ${vleave:+--leave "$vleave"} ${vfull[@]+"${vfull[@]}"}) || exit 1
  out=$(printf '%s' "$out" | jq --argjson v "$vdl" '.verifier_deadline = $v')
  # Open decisions (criterion 8, references/open-decisions.md): each one the
  # draft records stands until the Artisan keeps its ticket with a reason
  # (--override-open-decision) or plan.sh drop takes the ticket out.
  if ! out=$(printf '%s' "$out" | jq --argjson ov "$(jq -c '[.[] | select(.kind == "open-decision") | {ticket, why}]' <<<"$overrides")" '
      def blank: (. // "") | tostring | test("^\\s*$");
      . as $input
      | (.open_decisions // [])
      | if type != "array" then error("open_decisions is a list of {ticket, case, harm, recommendation}") else . end
      | map(.ticket = ((.ticket // "") | tostring | ltrimstr("#"))) as $od
      | reduce $od[] as $o (.;
          if ($input.scope | index($o.ticket)) == null then error("an open decision names #\($o.ticket), which is not in scope: take a ticket with an open decision out with plan.sh drop, which files it and takes its dependents too")
          elif (["incomplete", "misaligned", "invented", "adr"] | index($o.case)) == null
          then error("the open decision on #\($o.ticket) needs a case: incomplete, misaligned, invented or adr")
          elif ($o.harm | blank) then error("the open decision on #\($o.ticket) needs its concrete harm")
          elif ($o.recommendation | blank) then error("the open decision on #\($o.ticket) needs one recommendation")
          else . end)
      | reduce $ov[] as $v (.;
          if ([$od[] | select(.ticket == $v.ticket)] | length) == 0
          then error("--override-open-decision \($v.ticket): the draft records no open decision on #\($v.ticket)")
          elif ($v.why | blank) then error("--override-open-decision \($v.ticket) needs --why: the Artisan'"'"'s reason")
          else . end)
      | $input + {open_decisions: $od, open_decision_overrides: $ov,
                  open_decision_flags: [$od[] | select(.ticket as $t | [$ov[].ticket] | index($t) | not)
                                        | {ticket, case, harm, recommendation}]}
    ' 2>&1); then
    die "$(printf '%s' "$out" | sed 's/^jq: error[^:]*: //; s/ (at <unknown>)$//')"
  fi
  overrides=$(jq -c '[.[] | select(.kind != "open-decision")]' <<<"$overrides")
  # Agent criteria that need a person (references/human-checks.md), or CI, a
  # PR or the full suite (#213), or a measurement with no proof command (#815),
  # less the Artisan's overrides.
  ov='{"human_check_overrides": [], "merge_gate_overrides": [], "proof_overrides": []}'
  if [ "$(jq length <<<"$overrides")" -gt 0 ]; then
    ov=$(printf '%s' "$out" | python3 -I "$SCRIPT_DIR/lib/to-plan.py" overrides "$overrides" 2>&1) \
      || die "$(printf '%s' "$ov" | sed 's/^to-plan: //')"
  fi
  out=$(printf '%s' "$out" | jq --argjson ov "$ov" '. + $ov')
  flags=$(printf '%s' "$out" | TO_PLAN_EXTRA_PHRASES=$(printf '%s' "$out" | jq -c '.config.human_check_phrases // []') \
    TO_PLAN_RUNNING_APP_PHRASES=$(printf '%s' "$out" | jq -c '.config.running_app_phrases // []') \
    python3 -I "$SCRIPT_DIR/lib/to-plan.py" flags 2>&1) || die "$(printf '%s' "$flags" | sed 's/^to-plan: //')"
  out=$(printf '%s' "$out" | jq --argjson f "$flags" '. + $f')
  # The draft's one hands-on ticket, if it names one (human.sh annotate).
  if [ "$(jq -r '.hands_on != null' "$draft")" = true ]; then
    out=$(printf '%s' "$out" | "$SCRIPT_DIR/human.sh" annotate --draft "$draft") || exit 1
  fi
  # A Node project whose run has no worktree_setup (#252): every worker,
  # verifier and the integration worktree would start without node_modules.
  # A warning under "Needs your attention", never a refusal.
  local top=""
  top=$(git rev-parse --show-toplevel 2>/dev/null) || top=""
  if [ -n "$top" ] && [ -f "$top/package.json" ]; then
    out=$(printf '%s' "$out" | jq 'if ((.config.worktree_setup // "") | tostring | test("^\\s*$"))
      then .worktree_setup_warning = {file: "package.json"} else . end')
  fi
  # The end gate (#614): placed unless the Artisan removed it with
  # gate-plan.sh remove end, so "end gate only" written as gates: [] (or no
  # gates at all) still ends at the end gate, as gate-plan.sh propose places it.
  out=$(printf '%s' "$out" | jq '
    if (.end_gate_removed // false) or any((.gates // [])[]; .kind? == "end") then .
    else (.route // "feature") as $r
      | .gates = (.gates // []) + [{kind: "end"} + (if $r == "feature" then {} else {doubles_as_slice: true} end)
                                   + (if $r == "bug" then {bug: true} else {} end)] end')
  # A folder entry two or more tickets share (#415): wave-width.sh then sees
  # them overlap and runs them one at a time. A warning, never a refusal.
  out=$(printf '%s' "$out" | jq '
    def folders($t): (.tickets[$t].expected_files // []) | map(tostring | select(endswith("/")));
    . as $p
    | ([$p.scope[] as $t | $p | folders($t)[]] | reduce .[] as $e ([]; if index($e) then . else . + [$e] end)) as $entries
    | .shared_folder_warnings = [$entries[] as $e
        | {entry: $e, tickets: [$p.scope[] as $t | select($p | folders($t) | index($e)) | $t]}
        | select(.tickets | length > 1)]')
  # Tickets that change the same behaviour (#995): a warning, never a refusal.
  local same=""
  same=$(printf '%s' "$out" | jq -c '{repo, tickets: [. as $p | .scope[] as $t | $p.tickets[$t]
      | select((.human_check_for // null) == null)
      | {ticket: $t, title, acceptance, expected_files, blocked_by}]}' \
    | "$SCRIPT_DIR/same-behaviour.sh" check \
        --model "$(jq -r .config.same_behaviour.model <<<"$out")" \
        --budget-usd "$(jq -r .config.same_behaviour.budget_usd <<<"$out")") \
    || same='{"ran":false,"pairs":[],"why":"the check failed"}'
  if [ "$(jq -r .ran <<<"$same")" = false ]; then
    printf 'plan.sh: %s\n' "$("$SCRIPT_DIR/same-behaviour.sh" lines <<<"$same")" >&2
  fi
  out=$(printf '%s' "$out" | jq --slurpfile s <(printf '%s' "$same") '.same_behaviour = $s[0]')
  printf '%s\n' "$out"
}

# out_of_run: the jq that names the ticket $t and every ticket in scope
# that depends on it, through blocked_by or as its Human check, in scope order.
OUT_OF_RUN_JQ='
  def key: tostring | ltrimstr("#");
  def leaving($set):
    [.scope[] | key | select(. as $k | $set | index($k) | not)] as $rest
    | [$rest[] as $k | (.tickets[$k] // {}) as $tk
       | select(([$tk.blocked_by // [] | .[] | key] + [($tk.human_check_for // "") | key])
                | any(. as $b | $set | index($b) != null))
       | $k] as $new
    | if $new == [] then $set else leaving($set + $new) end;
  leaving([$t]) as $out | [.scope[] | key | select(. as $k | $out | index($k) != null)]'

# write_draft draft filter [jq args]: rewrite the draft in one step.
write_draft() {
  local f="$1" filter="$2" tmp=""
  shift 2
  tmp="$f.tmp.$$"
  jq "$filter" "$@" "$f" >"$tmp" || { rm -f "$tmp"; die "could not rewrite $f"; }
  mv "$tmp" "$f"
}

# The plan step's open decisions (references/open-decisions.md): file each
# one recorded on the ticket and on its dependents through questions.sh,
# with no run, raised at the plan step and not blocking; then take them all
# out of the draft. Each filing is written to the draft as it lands, so a
# retry after a failure never files one twice.
cmd_drop() {
  local draft="" ticket="" repo="" out="" i="" n="" num="" field=""
  local -a args=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --draft) [ $# -ge 2 ] || usage; draft=$2; shift 2 ;;
      -*) usage ;;
      *) [ -z "$ticket" ] || usage; ticket=${1#\#}; shift ;;
    esac
  done
  [ -n "$draft" ] && [ -n "$ticket" ] || usage
  [ -f "$draft" ] || die "no draft: $draft"
  jq -e 'type == "object" and (.scope | type == "array")' "$draft" >/dev/null 2>&1 || die "draft is not a JSON object with a scope: $draft"
  jq -e --arg t "$ticket" '.scope | map(tostring | ltrimstr("#")) | index($t) != null' "$draft" >/dev/null \
    || die "#$ticket is not in the draft's scope"
  jq -e --arg t "$ticket" '[.open_decisions // [] | .[] | select((.ticket // "" | tostring | ltrimstr("#")) == $t)] != []' "$draft" >/dev/null \
    || die "the draft records no open decision on #$ticket: change its scope in the draft instead"
  repo=$(jq -r '.repo // ""' "$draft")
  out=$(jq -c --arg t "$ticket" "$OUT_OF_RUN_JQ" "$draft")
  n=$(jq '.open_decisions | length' "$draft")
  i=0
  while [ "$i" -lt "$n" ]; do
    if jq -e --argjson i "$i" --argjson out "$out" '.open_decisions[$i] | (.filed // null) == null
         and ((.ticket // "" | tostring | ltrimstr("#")) as $k | $out | index($k) != null)' "$draft" >/dev/null; then
      args=()
      for field in ticket case harm recommendation; do
        args+=("--$field" "$(jq -r --argjson i "$i" --arg f "$field" '.open_decisions[$i][$f] // "" | tostring' "$draft")")
      done
      [ -z "$repo" ] || args+=(--repo "$repo")
      num=$(env -u ARTISAN_FINDINGS_FILE "$SCRIPT_DIR/questions.sh" file --criterion 8 --raised-by plan --non-blocking "${args[@]}") \
        || die "could not file the open decision on #$(jq -r --argjson i "$i" '.open_decisions[$i].ticket' "$draft"); #$ticket stays in the draft, and a retry files only what is left"
      write_draft "$draft" '.open_decisions[$i].filed = $q' --argjson i "$i" --arg q "$num"
      printf 'filed #%s: the open decision on #%s\n' "$num" "$(jq -r --argjson i "$i" '.open_decisions[$i].ticket | tostring | ltrimstr("#")' "$draft")"
    fi
    i=$((i + 1))
  done
  write_draft "$draft" '
    def key: tostring | ltrimstr("#");
    def gone: key as $k | $out | index($k) != null;
    . as $d
    | ([.open_decisions // [] | .[] | select(.ticket | gone) | .filed] ) as $filed
    | .dropped = ((.dropped // []) + [{ticket: $t, title: (.tickets[$t].title // null), filed: $filed,
                                       dependents: [$out[] | select(. != $t)]}])
    | .scope = [.scope[] | select(gone | not)]
    | .waves = [(.waves // [])[] | map(select(gone | not)) | select(length > 0)]
    | .tickets = ((.tickets // {}) | with_entries(select(.key | gone | not)))
    | .open_decisions = [.open_decisions // [] | .[] | select(.ticket | gone | not)]
    | .gates = [(.gates // [])[]
        | if .tickets then .tickets = [.tickets[] | select(gone | not)] | select(.tickets != [])
          elif .after then select(.after | gone | not)
          elif .kind == "slice" and .slice then
            .slice as $s | select([$d.scope[] | key | select(gone | not) | $d.tickets[.].slice] | index($s) != null)
          else . end]
    | if .hands_on and (.hands_on.ticket | gone) then del(.hands_on) else . end
  ' --arg t "$ticket" --argjson out "$out"
  printf 'dropped #%s with %s: out of the draft until the Decision chat rules; rebuild the plan\n' "$ticket" \
    "$(jq -r --arg t "$ticket" '[.[] | select(. != $t) | "#" + .] | if . == [] then "no dependents" else join(", ") end' <<<"$out")"
}

cmd_render() {
  local plan="$1"
  [ -f "$plan" ] || die "no plan: $plan"
  local defaults=""
  defaults=$(config_yaml_json "$CONFIG_TEMPLATE") || die "unreadable defaults: $CONFIG_TEMPLATE"
  local same=""
  same=$(jq -c '.same_behaviour // {ran: true}' "$plan" | "$SCRIPT_DIR/same-behaviour.sh" lines) || die "unreadable plan: $plan"
  jq -r --argjson defaults "$defaults" --arg same "$same" "$CONFIG_JQ_DEFS"'
    def money: "$" + (. * 100 | round | tostring | if length < 3 then ("00" + .)[-3:] else . end
                      | .[:-2] + "." + .[-2:]);
    def ticket($t): "#\($t)";
    . as $p
    | ($p.overrides // {}) as $ov
    | ([$p.waves[][]] ) as $waved
    | ($p.waves + (if ([$p.scope[] | select(. as $t | $waved | index($t) | not)] | length) > 0
                   then [[$p.scope[] | select(. as $t | $waved | index($t) | not)]] else [] end)) as $waves
    | "## Run \($p.run_id): approve scope, plan and numbers together",
      "",
      "Scope: \($p.scope | map(ticket(.) + " (" + ($p.tickets[.].title // "untitled") + ")") | join(", ")). Anything else waits.",
      "",
      ( $waves | to_entries[]
        | (.key + 1) as $w
        | "### Wave \($w)",
          "| Ticket | Model | Estimate | From | Expected output | Expected files |",
          "|---|---|---|---|---|---|",
          ( .value[] as $t | $p.tickets[$t] as $tk
            | "| \(ticket($t)) (\($tk.title // "untitled")) | \($tk.model) | \($tk.estimate_usd | money) | "
              + (if $tk.estimate_basis.mode == "minimum"
                 then "minimum for \($tk.estimate_basis.model) (estimated \($tk.estimate_basis.estimated_usd | money))"
                 elif $tk.estimate_basis.mode == "history"
                 then "history: \($tk.estimate_basis.tickets) merged ticket(s), mean \($tk.estimate_basis.mean_usd | money) x \($tk.estimate_basis.multiplier)"
                 else "price: \($tk.estimate_basis.input_tokens) in / \($tk.estimate_basis.output_tokens) out tokens" end)
              + " | \($tk.expected_output // "") | "
              + (if ($tk.expected_files // []) == [] then "none declared"
                 else ($tk.expected_files | map("`" + . + "`") | join(", ")) end) + " |" ),
          ( [.value[] | select(($p.tickets[.].expected_files // []) == [])] as $bare
            | if ($bare | length) > 0 then "" else empty end ),
          ( .value[] as $t | select(($p.tickets[$t].expected_files // []) == [])
            | "\(ticket($t)) runs alone: no expected files, so it'"'"'s treated as touching everything. Name its files to let it share a wave." ),
          "" ),
      # Each wave'"'"'s orchestrator as wave.sh launch sizes it once the waves
      # before it have merged: its turn limit, and its estimate (the plan'"'"'s,
      # else turns x orchestrator_usd_per_turn, #216); its cap is twice that.
      ( ($p.config | orchestrator_settings($defaults)) as $oc
        | (if ($p.merge_gate.mode // "") == "ci" then 1 else 0 end) as $ci
        | "### Orchestrators",
          "| Orchestrator | Turn limit | Estimate | Cap | From |",
          "|---|---|---|---|---|",
          ( range(0; $waves | length) as $i
            | ([$waves[$i:][][]] | length) as $open
            | ([[$open, ($p.max_agents // 5)] | min, 1] | max) as $t
            | ($oc | orchestrator_turns_for($t; $ci)) as $turns
            | ($p.orchestrator.estimate_usd // null) as $set
            | (if $set != null then $set else ($oc | orchestrator_estimate_for($turns)) end) as $e
            | "| wave \($i + 1) | \($turns) | \($e | money) | \($e * 2 | money) | "
              + (if $set != null then "the plan'"'"'s orchestrator.estimate_usd"
                 else "\($turns) turns x $\($oc.orchestrator_usd_per_turn) a turn" end) + " |" ),
          "" ),
      ( $p.hands_on // null | if . == null then empty else
        "### Hands-on ticket",
        "| Ticket | Focus | Critical path | Delay to the run |",
        "|---|---|---|---|",
        "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.focus) | \(if .on_critical_path then "yes" else "no (slack \(.slack_minutes) min)" end) | \(if .delay_minutes > 0 then "about \(.delay_minutes) min later" else "none" end) |",
        "",
        (if .delay_minutes > 0 then "Building this by hand delays the run\(if .on_critical_path then " (it is on the critical path)" else " (its hands-on time exceeds its slack)" end): the run finishes about \(.delay_minutes) minutes later, and \(.dependents | map(ticket(.)) | join(", ") | if . == "" then "nothing" else . end) waits for it. Confirm the delay, or choose a ticket off the critical path." else "\(if .on_critical_path then "On the critical path, but no delay is expected" else "Off the critical path" end): the run is not delayed. It is held without dispatch, built in its own worktree, and goes through the same verifier, suite and merge as a worker'"'"'s ticket." end),
        "" end),
      ( if (($p.human_check_flags // []) + ($p.open_decision_flags // []) + ($p.proof_flags // [])) == [] and $p.worktree_setup_warning == null
              and ($p.shared_folder_warnings // []) == [] and ($p.local_gate_skipped_checks // []) == [] and ($p.unrunnable_checks // []) == [] and $same == "" then empty
        else "### Needs your attention" end ),
      ( ($p.unrunnable_checks // [])[]
        | "**This machine can'"'"'t run `\(.command)` (`needs: \(.needs | join(", "))`) and the project records no gate workflow**, so every attempt of every ticket fails on it. Fixes: \(.fixes). A warning only: it does not block approval.", "" ),
      ( ($p.open_decision_flags // []) | if length == 0 then empty else
        "| Ticket | Open decision | Harm | Recommendation |",
        "|---|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.case) | \(.harm) | \(.recommendation) |" ),
        "",
        "Any answer a worker could give here would leave the feature incomplete or misaligned, invent behaviour or settle an ADR (criterion 8, `references/open-decisions.md`), so the Decision chat rules on it. File it and take the ticket out of the run with its dependents (`plan.sh drop --draft <draft.json> <ticket>`), then rebuild, or keep the ticket in with a reason (`--override-open-decision <ticket> --why ...` on the build). Not approvable while one stands.",
        "" end ),
      ( ($p.human_check_flags // []) | if length == 0 then empty else
        "| Ticket | Criterion | Reads as needing a person |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \"\(.phrase)\"\(if .after_merge == true then " (measured after merge)" else "" end) |" ),
        "",
        "An agent can'"'"'t show these, so the verifier could never pass them. Split each into a Human check (`to-plan.sh split-human-check`), or override it with a reason (`--override-human-check <ticket> \"<criterion>\" --why ...` on the build). Not approvable while one stands.",
        "" end ),
      ( ($p.proof_flags // []) | if length == 0 then empty else
        "| Ticket | Criterion | Sets, with no proof command |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \(.measures) |" ),
        "",
        "A measured criterion is met only by measuring, so it names the command that proves it in backticks (`references/human-checks.md`, \"Proof-command flags\"). Name one or relax the criterion (in the ticket, then rebuild), or override it with a reason (`--override-proof <ticket> \"<criterion>\" --why ...` on the build). Not approvable while one stands.",
        "" end ),
      ( $same | select(. != "") | split("\n")[] | "**\(.)**", "" ),
      ( ($p.shared_folder_warnings // []) | if length == 0 then empty else
        ( .[] | "**`\(.entry)` is listed by \(.tickets | map(ticket(.)) | join(", ")).** A folder overlaps every file under it, so these tickets are treated as touching the same files and run one at a time. Name the specific files each one changes to let them share a wave. A warning only: it does not block approval.",
          "" ) end ),
      ( if $p.worktree_setup_warning == null then empty else
        "**`worktree_setup` is empty in a Node project.** This project has a `package.json`, but the run has no `worktree_setup`, so the integration worktree and every worker and verifier start without `node_modules`: the first merge gate and every test, typecheck and lint fail as setup failures. Recommended: rebuild with `--set '"'"'worktree_setup=<command>'"'"'` (the command that installs the dependencies), so this run has it from its first worktree; once approved, `state.sh override <run-dir> worktree_setup '"'"'<command>'"'"'` does the same for the next worktree. Setting it only in `.artisan-agent/config.yml` by PR reaches this run only once the main checkout has the change, so it is the fix for later runs, not this one. A warning only: it does not block approval.",
        "" end ),
      ( ($p.merge_gate_flags // []) | if length == 0 then empty else
        "### Already checked by the merge gate",
        "| Ticket | Criterion | Reads as needing |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \(.needs) |" ),
        "",
        "A worker runs no CI, opens no PR and runs only the tests that cover its change, so it can'"'"'t meet these, and the verifier would judge them. The merge gate already runs the suite on every merge. Drop it, or reword it to \"CI is green\" or \"The PR shows ...\", which the verifier leaves to the merge gate (in the ticket, then rebuild), or override it with a reason (`--override-merge-gate <ticket> \"<criterion>\" --why ...` on the build). Not approvable while one stands.",
        "" end ),
      ( ($p.running_app_flags // []) | if length == 0 then empty else
        "### Criteria that may need the running app",
        "| Ticket | Criterion | Reads as needing |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \"\(.phrase)\" |" ),
        "",
        "A headless worker can'"'"'t read a value only the running app gives, so it would end the attempt with the criterion unmeetable. Split it into a Human check (`to-plan.sh split-human-check`), reword it to something the tests can show, or leave it if the worker can meet it. A warning only: it does not block approval.",
        "" end ),
      ( ($p.undeclared_dependency_flags // []) | if length == 0 then empty else
        "### Criteria that depend on a ticket the ticket is not blocked by",
        "| Ticket | Criterion | Depends on |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \(ticket(.needs)) (\($p.tickets[.needs].title // "untitled")) |" ),
        "",
        "The criterion cites a ticket of this plan that has no blocking edge to the ticket, so the worker may run before that ticket'"'"'s output exists and could not meet it. Add the blocking edge (`blocked_by` in the draft), or reword the criterion. A warning only: it does not block approval.",
        "" end ),
      ( ($p.criteria_missing // []) | if length == 0 then empty else
        "### Tickets with no acceptance criteria",
        "| Ticket |",
        "|---|",
        ( .[] | "| \(ticket(.)) (\($p.tickets[.].title // "untitled")) |" ),
        "",
        "Neither the ticket body nor a triage Agent Brief comment has a checkbox list of acceptance criteria, so the verifier would have nothing to check. Add a `## Acceptance criteria` checklist to each ticket, then rebuild. Not approvable while one stands.",
        "" end ),
      ( ($p.human_check_overrides // []) | if length == 0 then empty else
        "### Human-check overrides",
        "| Ticket | Criterion kept on the agent ticket | Why |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) | \(.criterion) | \(.why) |" ),
        "" end ),
      ( ($p.open_decision_overrides // []) | if length == 0 then empty else
        "### Open-decision overrides",
        "| Ticket | Kept in the run with its open decision | Why |",
        "|---|---|---|",
        ( .[] | . as $o | "| \(ticket(.ticket)) | \([$p.open_decisions[] | select(.ticket == $o.ticket) | "\(.case): \(.harm)"] | join("; ")) | \(.why) |" ),
        "" end ),
      ( ($p.dropped // []) | if length == 0 then empty else
        "### Out of the run for the Decision chat",
        "| Ticket | Open decision filed | Dependents out with it |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\(.title // "untitled")) | \(.filed | map(ticket(.)) | join(", ")) | \(if .dependents == [] then "none" else (.dependents | map(ticket(.)) | join(", ")) end) |" ),
        "" end ),
      ( ($p.merge_gate_overrides // []) | if length == 0 then empty else
        "### Merge-gate overrides",
        "| Ticket | Criterion kept for the verifier | Why |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) | \(.criterion) | \(.why) |" ),
        "" end ),
      ( ($p.proof_overrides // []) | if length == 0 then empty else
        "### Proof-command overrides",
        "| Ticket | Criterion kept with no proof command | Why |",
        "|---|---|---|",
        ( .[] | "| \(ticket(.ticket)) (\($p.tickets[.ticket].title // "untitled")) | \(.criterion) | \(.why) |" ),
        "" end ),
      "Total estimate: \($p.estimate_usd | money). Budget (estimate + \($p.config.overrun_allowance_percent)% overrun allowance): \($p.budget_usd | money).",
      "Max Agents: \($p.max_agents). Gates: \(if ($p.gates // []) == [] then "none" else ($p.gates | map(tojson) | join(", ")) end).",
      "",
      "### Suite command",
      ( (($p.recorded_checks.commands // []) | map("`" + . + "`") | join(", ")) as $rec
      | if $p.suite_source == "recorded" then
           "`\($p.suite_command)`: the recorded checks (\($rec), from `CODING_STANDARDS.md` `## Checks`), run after every merge."
         elif $p.suite_source == "changed" then
           "**Changed from the recorded checks:** this run'"'"'s suite is `\($p.suite_command)`; the recorded checks (\($rec)) run `\($p.recorded_checks.suite)`. Approve the change, or drop it to run the recorded checks."
         elif $p.suite_source == "discovered" then
           "`\($p.suite_command)`. No recorded checks (\($p.recorded_checks.reason)): found `\($p.suite_command)`\(if $p.suite_found then " in \($p.suite_found)" else "" end). Nothing has proven it can fail; setup'"'"'s checks question records proven ones."
         elif $p.suite_source == "none" then
           "**None.** No recorded checks (\($p.recorded_checks.reason)) and the draft names no suite; every merge needs one, so name it before approving."
         else "`\($p.suite_command // "none")`" end ),
      "",
      ( ($p.config.selected_tests_command // "") | if test("^\\s*$") then
        "Test selection is off: the project records no `selected_tests_command`, so every stage runs the full suite.",
        "" else empty end ),
      ( $p.merge_gate_mode // null | if . == null then empty else
        "The merge gate runs \(if .mode == "ci" then "on CI" else "locally" end), set by \(
          if .source == "ARTISAN_MERGE_GATE" then "the ARTISAN_MERGE_GATE environment variable"
          elif (.source | endswith("/config.yml")) then "the project config (`merge_gate: \(.setting)` in `.artisan-agent/config.yml`)"
          elif (.source | endswith("host.json")) then "this machine'"'"'s host.json (`merge_gate: \(.setting)`)"
          else "the default (`auto`: CI with a recorded gate workflow, else local)" end).",
        "" end ),
      ( ($p.local_gate_skipped_checks // []) | if length == 0 then empty else
        ( .[] | "**The merge gate runs locally, and this machine can'"'"'t run `\(.command)` (`needs: \(.needs | join(", "))`).** The gate leaves it out of the suite. Only a worker'"'"'s CI run on its branch covers it, so a break a merge causes reaches the slice gate. The mode comes from \(
          if $p.merge_gate_mode.source == "ARTISAN_MERGE_GATE" then "the ARTISAN_MERGE_GATE environment variable"
          elif ($p.merge_gate_mode.source | endswith("/config.yml")) then "the project config (`merge_gate: \($p.merge_gate_mode.setting)` in `.artisan-agent/config.yml`)"
          elif ($p.merge_gate_mode.source | endswith("host.json")) then "this machine'"'"'s host.json (`merge_gate: \($p.merge_gate_mode.setting)`)"
          else "the default (`auto`: CI with a recorded gate workflow, else local)" end). \(
          if $p.merge_gate_mode.source == "ARTISAN_MERGE_GATE" then "Set `ARTISAN_MERGE_GATE=ci` to run it on CI."
          else "Set `merge_gate: ci` there to run it on CI." end) A warning only: it does not block approval.",
          "" ) end ),
      ( $p.merge_gate // null | if . == null or .mode != "ci" then empty else
        "### Merge gate: on CI",
        (if .workflow == null then
           "**No gate workflow recorded.** This machine runs no suite after a merge, so with no gate workflow (`ci_gate.workflow` in `.artisan-agent/config.yml`) nothing can merge. Record one through project setup, or set `merge_gate` to `local` (in `.artisan-agent/config.yml` for this project, or in this machine'"'"'s host.json)."
         else
           "Each merge runs no suite here: it waits for `\(.workflow)` on a throwaway `ci/*` branch, and parks the run after \(.timeout_minutes) minutes without a conclusion. "
           + (if .minutes_per_merge == null
              then "Expected CI time per merge: unknown (\(.note // "no completed runs of `\(.workflow)` to measure"))."
              else "Expected CI time: about \(.minutes_per_merge) minutes per merge (mean of its last \(.from_runs) completed runs), about \(.minutes_per_merge * ($p.scope | length) | ceil) minutes for this run'"'"'s \($p.scope | length) merges." end)
         end),
        (if .workflow != null and .tests_input == false then
           "The gate workflow `\(.workflow)` has no `tests` input, so its CI gate runs the full suite even for an all-low batch. Add a `tests` input under `workflow_dispatch.inputs` to run the selection."
         else empty end),
        # The merge gate time limit (#200): a line, never a refusal.
        ($p.config.merge_gate_minutes_limit as $l
         | if .minutes_per_merge != null and $l != null and .minutes_per_merge > $l then
             "**Over the merge gate'"'"'s time limit:** about \(.minutes_per_merge) minutes per merge against a limit of \($l) (`merge_gate_minutes_limit`)."
           else empty end),
        "" end ),
      ( $p.verifier_deadline // null | if . == null then empty else
        "### Verifier deadline",
        (if ($p.verifier.minutes // null) != null then
           (if .suite_recorded then (.suite_seconds + .allowance_seconds) / 60 | ceil else 0 end) as $least
           | "Each verifier gets \([$p.verifier.minutes * 2, $least] | max) minutes\(if $least > $p.verifier.minutes * 2 then ", raised to hold the full suite it may run and its criteria" else "" end) (source: the plan'"'"'s own `verifier.minutes` of \($p.verifier.minutes), doubled; the measured figure would have been \((.deadline_seconds / 60 | ceil)) minutes). It is told not to rerun the full suite by hand."
         else
           "Each verifier gets \((.deadline_seconds / 60 | ceil)) minutes at most (\(.criteria) criteria on the widest ticket; source: \(.source)): \(.note). It is told not to rerun the full suite by hand."
         end),
        "" end ),
      "### Every number this run uses",
      "| Setting | Value |",
      "|---|---|",
      ( $p.config | settings_list[] | .key as $k
        | "| \(.key) | \(if .value == null then "none" else .value end)\(if $ov | has($k) then " (this run only; project: \($ov[$k].project | if . == null then "none" else tostring end))" else "" end) |" ),
      "",
      (if ($p.criteria_missing // []) != [] then "Not approvable yet: \($p.criteria_missing | length) ticket(s) with no acceptance criteria (above)."
       elif ($p.open_decision_flags // []) != [] then "Not approvable yet: \($p.open_decision_flags | length) open decision(s) (above)."
       elif ($p.human_check_flags // []) != [] then "Not approvable yet: \($p.human_check_flags | length) criteria need a person (above)."
       elif ($p.merge_gate_flags // []) != [] then "Not approvable yet: \($p.merge_gate_flags | length) criteria the merge gate already checks (above)."
       elif ($p.proof_flags // []) != [] then "Not approvable yet: \($p.proof_flags | length) measured criteria name no proof command (above)."
       else "Approve as shown, or name any number to change for this run only." end)
  ' "$plan"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case "$cmd" in
  build) cmd_build "$@" ;;
  drop) cmd_drop "$@" ;;
  render) [ $# -eq 1 ] || usage; cmd_render "$1" ;;
  *) usage ;;
esac
