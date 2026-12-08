# The GitHub Actions adapter for ci-provider.sh (ADR 0007, #539). Sourced by
# the dispatcher, which sets CI_REPO (owner/name) and CI_WF (the workflow
# file) and calls op_<operation> with the operation's arguments. Every gh call
# the merge gate and a worker's CI run make lives here: annotations, step
# names, inputs read from the run name, the attempt counter, the ci/* branch
# lookup, branch pushes and the github.com remote URL stay inside.
# shellcheck shell=bash

op_capabilities() {
  jq -nc '{provider: "github-actions", rerun_failed: true, test_report: true,
           infra_signals: true, runner_signals: true, api_budget: true}'
}

# ga_run: GitHub's run JSON on stdin, in the contract's neutral names: id,
# sha, status, conclusion, url; created_at and updated_at where listed; jobs
# with id (the job's check run id) in place of databaseId.
GA_RUN='{id: .databaseId, sha: .headSha, status, conclusion, url}
  + (if has("createdAt") then {created_at: .createdAt, updated_at: .updatedAt} else {} end)
  + (if has("jobs") then {jobs: [(.jobs // [])[] | {id: .databaseId} + del(.databaseId)]} else {} end)'
ga_run() { jq -c "$GA_RUN"; }

# ga_dispatched ref: GitHub's dispatched runs of CI_WF on ref, newest first.
ga_dispatched() {
  gh run list -R "$CI_REPO" --workflow "$CI_WF" --branch "$1" --event workflow_dispatch \
    --limit 20 --json databaseId,headSha,status,conclusion,url 2>/dev/null
}

# start ref [key=value...]: a workflow_dispatch run of CI_WF on ref, and its
# handle (the run id) on stdout. GitHub's dispatch returns no run id, so the
# adapter lists the ref's dispatched runs before and after it and takes the
# first new one, polling every ARTISAN_CI_START_POLL_SECONDS (default 3) for
# up to ARTISAN_CI_START_FIND_SECONDS (default 90). gh's error goes to
# stderr; exit 75 when GitHub refused it for the API limit, 1 when the
# runs could not be listed first (nothing dispatched) or the dispatch failed,
# 76 when it dispatched but no new run was listed in time (#591).
op_start() {
  local ref="$1" kv="" err="" before="" id="" end=0
  shift
  local -a f=()
  for kv in "$@"; do f+=(-f "$kv"); done
  # Without the list before, an older run would pass for the new one.
  before=$(ga_dispatched "$ref" | jq -e '[.[].databaseId] | max // 0' 2>/dev/null) \
    || { echo "could not list the dispatched runs of $CI_WF on $ref, so nothing was dispatched" >&2; return 1; }
  if ! err=$(gh workflow run "$CI_WF" -R "$CI_REPO" --ref "$ref" ${f[@]+"${f[@]}"} 2>&1 >/dev/null); then
    printf '%s\n' "$err" >&2
    if printf '%s' "$err" | grep -Eiq 'rate limit|secondary rate|HTTP 429|too many requests'; then return 75; fi
    return 1
  fi
  end=$(($(date +%s) + ${ARTISAN_CI_START_FIND_SECONDS:-90}))
  while :; do
    id=$(ga_dispatched "$ref" | jq -r --argjson b "$before" '[.[] | select(.databaseId > $b)] | sort_by(.databaseId) | first | .databaseId // empty' 2>/dev/null) || id=""
    if [ -n "$id" ]; then printf '%s\n' "$id"; return 0; fi
    if [ "$(date +%s)" -ge "$end" ]; then
      echo "dispatched $CI_WF on $ref, but GitHub listed no new run within ${ARTISAN_CI_START_FIND_SECONDS:-90}s" >&2
      return 76
    fi
    sleep "${ARTISAN_CI_START_POLL_SECONDS:-3}"
  done
}

# find-run ref sha: the newest dispatched run on ref (a ci/* branch) whose
# head SHA is sha; empty while none is listed yet. A gate resumed after its
# dispatch finds its run this way.
op_find_run() {
  ga_dispatched "$1" | jq -c --arg sha "$2" "[.[] | select(.headSha == \$sha)] | first // empty | $GA_RUN" 2>/dev/null || true
}

# attempt run-id: the run's attempt, from the REST API. `gh run view --json
# attempt` is not a field before gh 2.47, so on gh 2.46 it
# failed and the gate waited out its deadline on every red run (#437).
ga_attempt() {
  local a=""
  a=$(gh api "repos/$CI_REPO/actions/runs/$1" --jq '.run_attempt' 2>/dev/null) || return 1
  case "$a" in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$a"
}

# view run-id [--no-attempt]: the run (id, sha, status, conclusion, url,
# created_at, updated_at, jobs) with `attempt`, which grows on each rerun.
# --no-attempt leaves it out and spares its API call, so a caller that doesn't
# count reruns can't fail on it.
op_view() {
  local v="" a=""
  v=$(gh run view "$1" -R "$CI_REPO" --json databaseId,headSha,status,conclusion,url,jobs,createdAt,updatedAt 2>/dev/null) || return 1
  if [ "${2:-}" = --no-attempt ]; then ga_run <<<"$v"; return; fi
  a=$(ga_attempt "$1") || return 1
  ga_run <<<"$v" | jq -c --argjson a "$a" '. + {attempt: $a}'
}

# started run-id: a runner has taken the run: one of its jobs is past queued
# (a run held at an environment reads "waiting" while its jobs run, #455). A
# run whose jobs cannot be read counts as started.
op_started() {
  local view=""
  view=$(gh run view "$1" -R "$CI_REPO" --json jobs 2>/dev/null) || return 0
  ! jq -e 'all(.jobs[]?; .status | IN("queued", "waiting", "requested", "pending"))' <<<"$view" >/dev/null 2>&1
}

op_cancel() { gh run cancel "$1" -R "$CI_REPO" >/dev/null 2>&1; }

op_rerun_failed() { gh run rerun "$1" -R "$CI_REPO" --failed >/dev/null 2>&1; }

# failed-jobs run-id: "<job id>\t<name>" for each failed or timed-out job.
op_failed_jobs() {
  gh api "repos/$CI_REPO/actions/runs/$1/jobs" --paginate --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out") | "\(.id)\t\(.name)"' 2>/dev/null
}

# ga_plain: stdin without terminal escape codes: control sequences (colour,
# erase), hyperlinks and titles (OSC), then any shorter escape. In the C
# locale, so a log cut mid-character never stops BSD sed.
ga_plain() {
  LC_ALL=C sed -E -e $'s#\x1b\\[[0-?]*[ -/]*[@-~]##g' -e $'s#\x1b\\][^\a\x1b]*(\a|\x1b\\\\)##g' -e $'s#\x1b[ -/]*[0-~]##g'
}

# log run-id: the failed jobs' log, as gh run view --log-failed prints it
# ("<job>\t<step>\t<ts> <text>", the step left empty), read through the REST
# API, which every gh version has, with terminal escape codes stripped. A newer
# gh fails on a log holding them unless told to allow them, and an older one
# has no such flag (#572).
op_log() {
  local jobs="" jid="" name="" raw="" path=""
  jobs=$(op_failed_jobs "$1") || return 1
  while IFS=$'\t' read -r jid name; do
    [ -n "$jid" ] || continue
    path="repos/$CI_REPO/actions/jobs/$jid/logs"
    raw=$(gh api --allow-escape-sequences "$path" 2>/dev/null) || raw=$(gh api "$path" 2>/dev/null) || continue
    printf '%s\n' "$raw" | tr -d '\r' | LC_ALL=C sed $'1s/^\xef\xbb\xbf//' | ga_plain | LC_ALL=C awk -v j="$name" '{ printf "%s\t\t%s\n", j, $0 }'
  done <<<"$jobs"
}

# test-report run-id: the failed jobs' check-run annotations, one
# "<job>\t\t<line>" per line of each message. A project whose reporter step
# ignores Playwright's exit code prints its summary only there (#457).
op_test_report() {
  local jobs="" jid="" name="" ann=""
  jobs=$(op_failed_jobs "$1") || return 0
  while IFS=$'\t' read -r jid name; do
    [ -n "$jid" ] || continue
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" --paginate --jq '.[].message // empty' 2>/dev/null) || continue
    printf '%s\n' "$ann" | tr -d '\r' | LC_ALL=C awk -v j="$name" '{ printf "%s\t\t%s\n", j, $0 }'
  done <<<"$jobs"
}

# list-runs [--limit N]: the workflow's recent runs, newest first, each
# {id, sha, status, conclusion, url, created_at, updated_at}.
op_list_runs() {
  local limit=50 runs=""
  [ "${1:-}" != --limit ] || limit=$2
  runs=$(gh run list -R "$CI_REPO" --workflow "$CI_WF" --limit "$limit" \
    --json databaseId,headSha,status,conclusion,url,createdAt,updatedAt 2>/dev/null) || return 1
  jq -c "map($GA_RUN)" <<<"$runs"
}

# push-branch dir remote sha branch [--force]: sha, from the checkout dir, as
# branch on remote.
op_push_branch() {
  local -a force=()
  [ "${5:-}" != --force ] || force=(--force)
  git -C "$1" push -q ${force[@]+"${force[@]}"} "$2" "$3:refs/heads/$4" >/dev/null 2>&1
}

# delete-branch dir remote branch: fails when it could not be deleted.
op_delete_branch() { git -C "$1" push -q "$2" --delete "$3" >/dev/null 2>&1; }

# repo-id dir remote: the repo the checkout's remote names, owner/name from its
# github.com URL.
op_repo_id() {
  local url=""
  url=$(git -C "$1" remote get-url "$2" 2>/dev/null) || return 1
  printf '%s\n' "$url" | sed -E 's#.*github.com[:/]##; s#\.git$##'
}

# manual-start-check file: whether the workflow file can be started by hand (a
# workflow_dispatch trigger). Fails, with why on stdout, when it can't.
op_manual_start_check() {
  [ -f "$1" ] || { echo "no gate workflow at $1"; return 1; }
  # A trigger key or a list entry, never a comment.
  if sed 's/#.*//' "$1" | grep -Eq '(^|[^A-Za-z0-9_-])workflow_dispatch([^A-Za-z0-9_-]|$)'; then return 0; fi
  echo "the gate workflow $1 has no workflow_dispatch trigger, so the merge gate cannot start it; add workflow_dispatch to its on: triggers"
  return 1
}

# run-params run-id: the parameters a dispatched run of CI_WF ran with, as a
# JSON object. GitHub doesn't show a run's inputs, so the gate workflow's run
# name carries them as key=value. Fails, with why on stdout, for a run that
# is no dispatch of CI_WF or whose name carries no inputs.
op_run_params() {
  local id="$1" run="" title="" tokens=""
  run=$(gh run view "$id" -R "$CI_REPO" --json databaseId,headBranch,event,displayTitle 2>/dev/null) \
    || { echo "gh run view could not read it"; return 1; }
  [ "$(jq -r '.event // ""' <<<"$run")" = workflow_dispatch ] || { echo "it was not a workflow_dispatch run"; return 1; }
  gh run list -R "$CI_REPO" --workflow "$CI_WF" --branch "$(jq -r '.headBranch // ""' <<<"$run")" --event workflow_dispatch \
      --limit 50 --json databaseId 2>/dev/null \
    | jq -e --argjson id "$id" 'any(.[]; .databaseId == $id)' >/dev/null 2>&1 \
    || { echo "it is not a run of $CI_WF"; return 1; }
  title=$(jq -r '.displayTitle // ""' <<<"$run")
  tokens=$(printf '%s\n' "$title" | grep -oE '[A-Za-z_][A-Za-z0-9_-]*=[^ ,;()]*' || true)
  [ -n "$tokens" ] || { echo "its name ($title) carries no inputs, so it can't show the run was in full"; return 1; }
  printf '%s\n' "$tokens" | jq -Rnc '[inputs | capture("^(?<k>[^=]*)=(?<v>.*)$") | {(.k): .v}] | add'
}

# param-defaults dir sha: the workflow's declared parameters at sha in the
# git checkout dir, {source: the file, defaults: {name: default}} (default ""
# when it gives none). Fails,
# with why on stdout, when sha has no workflow file. Reads the block YAML a
# workflow file uses: an input is a key one level under
# workflow_dispatch.inputs, its default the default: key under it.
op_param_defaults() {
  local dir="$1" sha="$2" wf_file="" src=""
  case "$CI_WF" in */*) wf_file=$CI_WF ;; *) wf_file=.github/workflows/$CI_WF ;; esac
  src=$(git -C "$dir" show "$sha:$wf_file" 2>/dev/null) || { echo "${sha:0:12} has no $wf_file to read its inputs from"; return 1; }
  printf '%s\n' "$src" | awk -v q="'" '
    function flush() { if (have) print name "=" def; have = 0 }
    function unquote(v) {
      sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      if (length(v) >= 2 && ((substr(v, 1, 1) == "\"" && substr(v, length(v)) == "\"") || (substr(v, 1, 1) == q && substr(v, length(v)) == q)))
        v = substr(v, 2, length(v) - 2)
      return v
    }
    /^[ \t]*(#.*)?$/ { next }
    {
      match($0, /^ */); i = RLENGTH; l = substr($0, i + 1); sub(/[ \t]+#.*$/, "", l)
      if (st >= 2 && i <= ii) { flush(); st = 1 }
      if (st >= 1 && i <= wd) st = 0
      if (st == 0) { if (l ~ /^workflow_dispatch:[ \t]*$/) { st = 1; wd = i }; next }
      if (st == 1) { if (l ~ /^inputs:[ \t]*$/) { st = 2; ii = i; ki = -1 }; next }
      if (ki < 0 || i <= ki) {
        if (l ~ /^[A-Za-z_][A-Za-z0-9_-]*:[ \t]*$/) { flush(); ki = i; name = l; sub(/:.*/, "", name); def = ""; have = 1 }
        next
      }
      if (l ~ /^default:/) { def = l; sub(/^default:/, "", def); def = unquote(def) }
    }
    END { flush() }' | jq -Rnc --arg src "$wf_file" '{source: $src, defaults: ([inputs | capture("^(?<k>[^=]*)=(?<v>.*)$") | {(.k): .v}] | add // {})}'
}

# runner-shortage < run-view: the jobs GitHub found no runner for (#258), as
# a JSON list of names, when they are the run's only jobs that did not pass:
# each cancelled with the "not acquired by Runner" annotation, every other
# job success, skipped or neutral. Fails otherwise (a real failure, a cancel
# for any other reason, or annotations it could not read).
op_runner_shortage() {
  local view="" jid="" ann=""
  view=$(cat)
  jq -e '(.jobs // []) as $j | any($j[]; .conclusion == "cancelled")
      and all($j[]; .conclusion == "cancelled" or .conclusion == "success" or .conclusion == "skipped" or .conclusion == "neutral")' \
    <<<"$view" >/dev/null 2>&1 || return 1
  for jid in $(jq -r '.jobs[] | select(.conclusion == "cancelled") | .id // "none"' <<<"$view"); do
    case "$jid" in '' | *[!0-9]*) return 1 ;; esac
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" 2>/dev/null) || return 1
    jq -e 'any(.[]?; (.message // "") | test("not acquired by runner"; "i"))' <<<"$ann" >/dev/null 2>&1 || return 1
  done
  jq -c '[.jobs[] | select(.conclusion == "cancelled") | .name]' <<<"$view"
}

# infra-failure < run-view: {infrastructure, flaky, failed_steps: [{job,
# step, error}]} for a red run (#420, #458): each failed job's failed steps
# (or, with none failed, the step it stopped on), with the error its check
# run's annotations give (the first failure-level one, else the first).
# infrastructure is true when there is a failed job and each failed step is
# one no test runs in: GitHub's own set up and complete steps, checkout,
# cache, setup-* actions, artifact upload and download (by the step's first
# word, so a test step that only mentions one is a test). A job that failed
# with no failed step but a step cancelled or never finished is
# infrastructure only when its annotation names the runner. Annotations it
# cannot read leave the error null.
GA_FLAKY_ERR='ECONNRESET|ETIMEDOUT|ECONNREFUSED|EAI_AGAIN|ENOTFOUND|socket hang up|getaddrinfo|could not resolve host|connection (was )?(reset|refused|timed out)|network (is )?(error|unreachable|connection)|healthy network connection|runner.{0,40}(lost communication|shutdown|received a shutdown)|lost communication with the server'
GA_INFRA_STEP='^(set up job|complete job|post )|^(run )?actions/(checkout|cache|upload-artifact|download-artifact|setup-[a-z0-9-]+)|^(set ?up|upload|download|checkout|restore|save|cache)\b'
op_infra_failure() {
  local view="" jid="" ann="" line="" lines=""
  view=$(cat)
  for jid in $(jq -r '.jobs[]? | select(.conclusion == "failure") | .id // "none"' <<<"$view"); do
    case "$jid" in '' | *[!0-9]*) continue ;; esac
    ann=$(gh api "repos/$CI_REPO/check-runs/$jid/annotations" 2>/dev/null) || ann='[]'
    line=$(jq -c --arg j "$jid" '{j: $j, m: ((map(select(.annotation_level == "failure")) | first // first // null) | .message? // null)}' <<<"$ann" 2>/dev/null) || line=""
    [ -z "$line" ] || lines="$lines$line"$'\n'
  done
  # The view and each job's error go in on stdin: they grow with the run.
  { printf '%s\n' "$view"; printf '%s' "$lines"; } | jq -cs --arg re "$GA_INFRA_STEP" --arg fre "$GA_FLAKY_ERR" '
    .[0] as $v | ((.[1:] | map({(.j): .m}) | add) // {}) as $e
    | [$v.jobs[]? | select(.conclusion == "failure") | . as $j
      | ([($j.steps // [])[] | select(.conclusion == "failure")]) as $f
      | (if $f == [] then [{name: (([($j.steps // [])[] | select(.conclusion != "success" and .conclusion != "skipped")] | first | .name) // null), none: true}] else $f end)[]
      | {job: $j.name, step: .name, error: ($e[($j.id | tostring)] // null),
         flaky: (($e[($j.id | tostring)] // "") | test($fre; "i")),
         infra: (if .none then (($e[($j.id | tostring)] // "") | test("runner"; "i")) else ((.name // "") | test($re; "i")) end)}] as $s
    | {infrastructure: ($s != [] and all($s[]; .infra)), flaky: any($s[]; .flaky),
       failed_steps: [$s[] | {job, step, error}]}'
}

# step-summary run-id: {failed_steps, flaky} for a red run whose log names no
# test (#458); flaky also when the failed jobs' log shows a network error.
# {} when the run cannot be read.
op_step_summary() {
  local view="" inf="" log=""
  view=$(gh run view "$1" -R "$CI_REPO" --json jobs 2>/dev/null | ga_run) || { echo '{}'; return 0; }
  inf=$(op_infra_failure <<<"$view") || { echo '{}'; return 0; }
  log=$(op_log "$1" 2>/dev/null) || log=""
  if printf '%s' "$log" | grep -Eiq "$GA_FLAKY_ERR"; then
    jq -c '.flaky = true | {failed_steps, flaky}' <<<"$inf"
  else
    jq -c '{failed_steps, flaky}' <<<"$inf"
  fi
}

# api-budget: "<calls left> <reset epoch second>" for the core API limit, read
# from the rate_limit endpoint (which costs no call).
op_api_budget() {
  local out=""
  out=$(gh api rate_limit 2>/dev/null | jq -r '.resources.core | "\(.remaining) \(.reset)"' 2>/dev/null) || return 1
  case "$out" in [0-9]*" "[0-9]*) printf '%s\n' "$out" ;; *) return 1 ;; esac
}
