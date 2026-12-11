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
    if grep -Eiq 'rate limit|secondary rate|HTTP 429|too many requests' <<<"$err"; then return 75; fi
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
  if grep -Eiq "$GA_FLAKY_ERR" <<<"$log"; then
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

# ------------------------------------------------------------ setup operations

# detect dir: prints github-actions when the repo at dir uses it: a workflow
# file, or an origin remote on github.com (a new repo with no workflow yet).
op_detect() {
  local f="" url="" dir="${1:-.}"
  for f in "$dir"/.github/workflows/*.yml "$dir"/.github/workflows/*.yaml; do
    [ ! -f "$f" ] || { echo github-actions; return 0; }
  done
  url=$(git -C "$dir" remote get-url origin 2>/dev/null) || return 1
  grep -Eiq '^([a-z+]+://([^/@]*@)?|[^/@]+@)?(ssh\.)?github\.com[:/]' <<<"$url" || return 1
  echo github-actions
}

# install-starter dir starter-dir commit: copies each workflow file in
# starter-dir (the Agent standards repo's ci/github-actions) into dir, headed by
# the commit it came from, and prints each installed path, relative to dir.
# Never overwrites: with any of them there already, it writes none and fails.
op_install_starter() {
  [ $# -eq 3 ] && [ -d "$1" ] && [ -n "$3" ] || { echo "usage: install-starter DIR STARTER_DIR COMMIT" >&2; return 2; }
  local f="" rel="" found=0
  for f in "$2"/*.yml "$2"/*.yaml; do
    [ -f "$f" ] || continue
    found=1 rel=.github/workflows/${f##*/}
    [ ! -e "$1/$rel" ] && [ ! -L "$1/$rel" ] || { echo "$rel is already there, so no starter file was installed" >&2; return 1; }
  done
  [ "$found" = 1 ] || { echo "no workflow file in the starter folder $2" >&2; return 1; }
  mkdir -p "$1/.github/workflows" || return 1
  for f in "$2"/*.yml "$2"/*.yaml; do
    [ -f "$f" ] || continue
    rel=.github/workflows/${f##*/}
    { printf '# Starter %s, copied from commit %s\n' "${f##*/}" "$3" && cat "$f"; } >"$1/$rel" || return 1
    printf '%s\n' "$rel"
  done
}

# ga_board DIR: "number owner" of the board DIR's config names, or nothing.
ga_board() {
  local f="$1/.artisan-agent/config.yml" out=""
  # A board comes from the project's config or its Agent standards repo's.
  [ -f "$f" ] && grep -Eq '^(tracker|agent_standards_repo|team_guardrails_repo):' "$f" || return 0
  out=$("$(dirname "${BASH_SOURCE[0]}")/../config.sh" get tracker.board --file "$f") || return 1
  out=$(jq -r 'if (.owner // "") != "" and .number != null then "\(.number) \(.owner)" else empty end' <<<"$out") || return 1
  [ -z "$out" ] || [[ $out =~ ^[0-9]+\ (@me|[A-Za-z0-9_-]+)$ ]] || { echo "tracker.board.owner in $f is not a login" >&2; return 1; }
  printf '%s\n' "$out"
}

# schedule-check dir name cron command: writes a workflow that runs command on
# the default branch on the cron timer (UTC), or by hand, and prints its path.
# A red check files a needs-triage ticket, once while one is open; a failed
# checkout files none. It uses no GitHub Action and a hosted runner. The ticket
# is filed on the runner, which has no plugin and so no tracker.sh. When dir's
# config names a board (tracker.board, references/tracker-board.md), the ticket
# is added to it with the PROJECT_TOKEN secret, as the job's token can't write a
# user or organization Project; a ticket left off a board is named in the step
# summary. The board is read now, so a changed one needs the workflow rewritten.
op_schedule_check() {
  local usage="usage: schedule-check DIR NAME CRON COMMAND (NAME of a-z, 0-9 and -; CRON of five fields; COMMAND on one line)"
  [ $# -eq 4 ] && [ -d "$1" ] || { echo "$usage" >&2; return 2; }
  local rel=".github/workflows/scheduled-$2.yml" field='[0-9A-Za-z*/,-]+'
  case "$2" in '' | *[!a-z0-9-]*) echo "$usage" >&2; return 2 ;; esac
  case "$3$4" in *$'\n'*) echo "$usage" >&2; return 2 ;; esac
  [[ $3 =~ ^$field(\ $field){4}$ ]] && [ -n "$4" ] || { echo "$usage" >&2; return 2; }
  [ ! -e "$1/$rel" ] && [ ! -L "$1/$rel" ] || { echo "$rel is already there" >&2; return 1; }
  local board="" token_env=""
  board=$(ga_board "$1") || { echo "$rel was not written: the board setting can't be used" >&2; return 1; }
  [ -z "$board" ] || token_env=$'\n          PROJECT_TOKEN: ${{ secrets.PROJECT_TOKEN }}'
  mkdir -p "$1/.github/workflows" || return 1
  {
    cat <<YAML
# A scheduled check: it files a ticket when red and blocks no merge.
name: scheduled-$2
on:
  schedule:
    - cron: '$3'
  workflow_dispatch:
permissions:
  contents: read
  issues: write
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - name: Check out the default branch
        env:
          GH_TOKEN: \${{ github.token }}
        run: gh repo clone "\$GITHUB_REPOSITORY" .
      - name: Run the check
        id: check
        run: |
YAML
    printf '          %s\n' "$4"
    cat <<YAML
      - name: File a ticket
        if: failure() && steps.check.outcome == 'failure'
        env:
          GH_TOKEN: \${{ github.token }}$token_env
          RUN_URL: \${{ github.server_url }}/\${{ github.repository }}/actions/runs/\${{ github.run_id }}
        run: |
          title="Scheduled check red: $2"
          open=\$(gh api --paginate "repos/\$GITHUB_REPOSITORY/issues?state=open&per_page=100" --jq '.[].title')
          if grep -qxF "\$title" <<<"\$open"; then exit 0; fi
          printf 'The scheduled check went red: %s\\n' "\$RUN_URL" >"\$RUNNER_TEMP/ticket.md"
          url=\$(gh api "repos/\$GITHUB_REPOSITORY/issues" -f "title=\$title" -F "body=@\$RUNNER_TEMP/ticket.md" -f 'labels[]=needs-triage' --jq .html_url)
YAML
    if [ -z "$board" ]; then
      cat <<'YAML'
          why='the project names none'
YAML
    else
      cat <<YAML
          if [ -z "\$PROJECT_TOKEN" ]; then
            why='the PROJECT_TOKEN secret is not set'
          elif GH_TOKEN="\$PROJECT_TOKEN" gh project item-add ${board%% *} --owner '${board#* }' --url "\$url"; then
            exit 0
          else
            why='gh project item-add failed'
          fi
YAML
    fi
    cat <<'YAML'
          echo "$url is not on the board: $why" >>"$GITHUB_STEP_SUMMARY"
YAML
  } >"$1/$rel" || return 1
  printf '%s\n' "$rel"
}

# gate-jobs DIR W (scripts/ci-provider.sh): W is a path in DIR, or a file name in .github/workflows.
op_gate_jobs() {
  local f="$1/.github/workflows/$2"
  [ -f "$f" ] || f="$1/$2"
  [ -f "$f" ] || { echo "ci-provider.sh: no gate workflow $2 in $1" >&2; return 1; }
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/ga-gate-jobs.py" "$f"
}

# --- Changes outside the repo (#558). Reads print provider-neutral JSON; each
# write changes one thing and is called only on the Artisan's approval. ---

GA_RULESET_NAME="artisan-agent default branch"

# repo-settings SLUG: {owner, visibility, merge_commits, delete_branch_on_merge,
# auto_merge}.
op_repo_settings() {
  gh api "repos/$1" | jq -c '{owner: .owner.login, visibility,
    merge_commits: .allow_merge_commit, delete_branch_on_merge, auto_merge: .allow_auto_merge}'
}

# apply-repo-settings SLUG JSON: set the neutral settings JSON names.
op_apply_repo_settings() {
  jq -c '(if has("merge_commits") then {allow_merge_commit: .merge_commits} else {} end)
    + (if has("delete_branch_on_merge") then {delete_branch_on_merge} else {} end)
    + (if has("auto_merge") then {allow_auto_merge: .auto_merge} else {} end)' <<<"$2" |
    gh api --method PATCH "repos/$1" --input - >/dev/null
}

ga_ruleset_id() {
  gh api "repos/$1/rulesets" | jq -r --arg n "$GA_RULESET_NAME" 'map(select(.name == $n))[0].id // empty'
}

# branch-ruleset SLUG: the default-branch ruleset setup keeps, as {pull_request,
# required_approvals, required_checks (sorted), block_force_push,
# block_deletion}; null when there is none.
op_branch_ruleset() {
  local id=""
  id=$(ga_ruleset_id "$1") || return 1
  [ -n "$id" ] || { echo null; return 0; }
  gh api "repos/$1/rulesets/$id" | jq -c '.rules as $r | {
    pull_request: any($r[]; .type == "pull_request"),
    required_approvals: (first($r[] | select(.type == "pull_request") | .parameters.required_approving_review_count) // 0),
    required_checks: ([$r[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | sort),
    block_force_push: any($r[]; .type == "non_fast_forward"),
    block_deletion: any($r[]; .type == "deletion")}'
}

# apply-ruleset SLUG JSON: make the default-branch ruleset what JSON (as
# branch-ruleset prints it) says, creating it or updating it in place.
op_apply_ruleset() {
  local id="" body=""
  id=$(ga_ruleset_id "$1") || return 1
  body=$(jq -c --arg n "$GA_RULESET_NAME" '{name: $n, target: "branch", enforcement: "active",
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    rules: ((if .block_deletion then [{type: "deletion"}] else [] end)
      + (if .block_force_push then [{type: "non_fast_forward"}] else [] end)
      + (if .pull_request then [{type: "pull_request", parameters: {
          required_approving_review_count: .required_approvals, dismiss_stale_reviews_on_push: false,
          require_code_owner_review: false, require_last_push_approval: false,
          required_review_thread_resolution: false}}] else [] end)
      + (if (.required_checks | length) > 0 then [{type: "required_status_checks", parameters: {
          strict_required_status_checks_policy: false,
          required_status_checks: [.required_checks[] | {context: .}]}}] else [] end))}' <<<"$2") || return 1
  if [ -n "$id" ]; then
    gh api --method PUT "repos/$1/rulesets/$id" --input - <<<"$body" >/dev/null
  else
    gh api --method POST "repos/$1/rulesets" --input - <<<"$body" >/dev/null
  fi
}

# create-repo DIR SLUG VISIBILITY: create SLUG from the checkout DIR, as its
# origin, and push it.
op_create_repo() {
  local push=()
  git -C "$1" rev-parse -q --verify HEAD >/dev/null && push=(--push)
  gh repo create "$2" "--$3" --source "$1" --remote origin ${push[@]+"${push[@]}"} >/dev/null
}

# transfer-command SLUG OWNER: the command that moves SLUG to OWNER. Printed
# for the Artisan; nothing here runs it.
op_transfer_command() {
  printf 'gh api --method POST repos/%s/transfer -f new_owner=%s\n' "$1" "$2"
}

# secrets DIR SLUG: the secrets the workflows read, [{name, command}], the
# command setting each from a prompt. No value is read.
op_secrets() {
  local f=""
  for f in "$1"/.github/workflows/*.yml "$1"/.github/workflows/*.yaml; do
    [ -f "$f" ] && grep -oE 'secrets\.[A-Za-z_][A-Za-z0-9_]*' "$f"
  done | sed 's/^secrets\.//' | grep -vx GITHUB_TOKEN | sort -u |
    jq -Rnc --arg r "$2" '[inputs | {name: ., command: "gh secret set \(.) --repo \($r)"}]'
}

# runner-flags DIR [SLUG]: each workflow job breaking a runner rule, [{file,
# job, rule, why}] (ga-runner-flags.py). With SLUG, a deploy job's environment
# with no protection rules is flagged deploy-environment-unprotected.
op_runner_flags() {
  local f="" args=() raw="" env="" n="" c=0
  for f in "$1"/.github/workflows/*.yml "$1"/.github/workflows/*.yaml; do
    [ -f "$f" ] && args+=("$f=.github/workflows/${f##*/}")
  done
  [ ${#args[@]} -gt 0 ] || { echo '[]'; return 0; }
  raw=$(python3 -I "$(dirname "${BASH_SOURCE[0]}")/ga-runner-flags.py" "${args[@]}") || return 1
  local out=""
  out=$(jq -c '[.[] | select(.rule != "deploy-environment")]' <<<"$raw")
  while IFS= read -r env; do
    [ -n "$env" ] || continue
    n=$(jq -r .environment <<<"$env") c=0
    if [ -n "${2:-}" ] && [ -n "$n" ]; then
      c=$(gh api "repos/$2/environments/$n" 2>/dev/null | jq '.protection_rules // [] | length' 2>/dev/null) || c=0
    fi
    if [ "${c:-0}" = 0 ]; then
      out=$(jq -c --argjson e "$env" '. + [$e | .rule = "deploy-environment-unprotected"
        | .why = "the deploy job'"'"'s environment \(.environment) has no protection rule"]' <<<"$out")
    fi
  done < <(jq -c '.[] | select(.rule == "deploy-environment")' <<<"$raw")
  printf '%s\n' "$out"
}

# checklist [dir]: the CI checklist (#196, references/ci.md). Read-only: reads
# the repo's workflows, test configs, .artisan-agent/config.yml and
# CODING_STANDARDS.md `## Checks`, and prints one markdown table, an item per
# row marked present, missing or n/a, with a one-line how-to and a link. The
# detection is a heuristic over text: it says what the files show, and the
# Artisan decides. A subshell, so its variables stay its own. Exit 2 when dir
# is no directory.
op_checklist() (
set +e +o pipefail

ref='${CLAUDE_PLUGIN_ROOT}/references/ci.md'
repo=${1:-.}
[ -d "$repo" ] || { echo "checklist: no such directory: $repo" >&2; exit 2; }

wf=""
for f in "$repo"/.github/workflows/*.yml "$repo"/.github/workflows/*.yaml; do
  [ -f "$f" ] && wf="$wf
$(grep -vE '^[[:space:]]*#' "$f")"
done
cfg=""
for f in "$repo"/playwright.config.* "$repo"/vitest.config.* "$repo"/vite.config.* "$repo"/jest.config.* \
  "$repo"/pytest.ini "$repo"/pyproject.toml "$repo"/package.json "$repo"/tox.ini; do
  [ -f "$f" ] && cfg="$cfg
$(grep -vE '^[[:space:]]*(#|//)' "$f")"
done
both="$wf
$cfg"
config="$repo/.artisan-agent/config.yml"

has() { grep -Eq -- "$2" <<<"$1"; }

have_wf=1
[ -n "$wf" ] || have_wf=0

# add <item> <present|missing|n/a> <one-line how> <reference anchor>
rows=""
add() { # name status how anchor
  rows="$rows
| $1 | $2 | $3 | \`$ref#$4\` |"
}

# --- state of the items other items lean on ---
skiptree=missing
has "$wf" 'actions/artifacts[^[:space:]]*name=' && skiptree=present

quarantine=0
has "$both" 'quarantine' && quarantine=1
if [ -n "$(find "$repo" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o -iname '*quarantine*' -type f -print 2>/dev/null | head -n 1)" ]; then
  quarantine=1
fi

# --- the items ---
if [ "$have_wf" = 0 ]; then
  for pair in \
    "Shard the slow suite|shard" "Cache dependencies and browsers|cache" \
    "Cheap checks first, fail fast|fail-fast" "Cancel superseded runs|cancel-superseded" \
    "Skip a tree that already passed|skip-passed-trees" "Retry in the job, with a quarantine list|retries-and-quarantine" \
    "One gate command|one-gate-command" "No second run on main|no-second-run-on-main" \
    "Docs-only changes run nothing|docs-only" "Per-test timings kept|timings" \
    "The merge-gate time limit is recorded|merge-gate-limit"; do
    add "${pair%%|*}" "n/a" "no GitHub Actions workflow in .github/workflows" "${pair##*|}"
  done
else
  # sharding
  if has "$both" '(--shard|shard:|shardIndex|matrix\.shard|--splits|pytest-split)'; then
    add "Shard the slow suite" present "a shard matrix or --shard is in use" shard
  else
    add "Shard the slow suite" missing "split the slow suite across runners with a matrix and the runner's --shard flag" shard
  fi
  # caching
  if has "$wf" '(actions/cache|cache:[[:space:]]*['"'"'"]?[a-eg-z]|cache-dependency-path)'; then
    add "Cache dependencies and browsers" present "a cache step or a setup action's cache: is set" cache
  else
    add "Cache dependencies and browsers" missing "turn on the setup action's cache: and cache the browser directory" cache
  fi
  # fail fast
  if has "$wf" '(^[[:space:]]+needs:|fail-fast: true|--bail|--max-failures|--maxfail|bail:)'; then
    add "Cheap checks first, fail fast" present "a job needs an earlier job, or the runner stops at the first failures" fail-fast
  else
    add "Cheap checks first, fail fast" missing "put lint and typecheck in a job the test jobs need" fail-fast
  fi
  # cancel superseded
  if has "$wf" 'cancel-in-progress:' && ! has "$wf" 'cancel-in-progress:[[:space:]]*['"'"'"]?false'; then
    add "Cancel superseded runs" present "concurrency cancels in-progress runs" cancel-superseded
  else
    add "Cancel superseded runs" missing "add a concurrency group per ref with cancel-in-progress: true" cancel-superseded
  fi
  # skip passed trees
  if [ "$skiptree" = present ]; then
    add "Skip a tree that already passed" present "looks up an artifact by name through the API" skip-passed-trees
  elif has "$wf" 'actions/cache' && has "$wf" '(rev-parse[^[:space:]]*[[:space:]]+[^[:space:]]*\^\{tree\}|tree)'; then
    add "Skip a tree that already passed" missing "a cache is used as the record, and main can't restore it; publish an artifact named for the tree instead" skip-passed-trees
  else
    add "Skip a tree that already passed" missing "a passing run publishes an artifact named for its tree; a later run looks it up with actions/artifacts?name=" skip-passed-trees
  fi
  # retries and quarantine
  retries=0
  has "$both" '(retries:[[:space:]]*([1-9]|[^,]*\?[[:space:]]*[1-9])|retryTimes|retry:[[:space:]]*[1-9]|--retries[ =][1-9]|--rerun-failed|--reruns|nick-fields/retry)' && retries=1
  if [ $retries = 1 ] && [ $quarantine = 1 ]; then
    add "Retry in the job, with a quarantine list" present "retries and a quarantine list are both set" retries-and-quarantine
  elif [ $retries = 1 ]; then
    add "Retry in the job, with a quarantine list" missing "retries are set but no quarantine list: add one, and report what passed on a retry" retries-and-quarantine
  elif [ $quarantine = 1 ]; then
    add "Retry in the job, with a quarantine list" missing "a quarantine list exists but nothing retries in the job" retries-and-quarantine
  else
    add "Retry in the job, with a quarantine list" missing "retry failed tests once in the job (retries: 0 today), and keep a quarantine list" retries-and-quarantine
  fi
  # one gate command
  gate=0
  scripts=$(printf '%s\n' "$wf" | grep -E '^[[:space:]-]*(run:|\./|bash |sh |make )' | grep -oE '[A-Za-z0-9_./-]+\.sh' | sed 's|^\./||')
  for s in $scripts; do
    [ -f "$repo/$s" ] && gate=1
  done
  checks=$(awk '/^## Checks/ {on=1; next} /^## / {on=0} on && /^- `/ {sub(/^- `/, ""); sub(/`.*/, ""); print}' "$repo/CODING_STANDARDS.md" 2>/dev/null)
  if [ -n "$checks" ]; then
    while IFS= read -r c; do
      [ -n "$c" ] && grep -qF -- "$c" <<<"$wf" && gate=1
    done <<EOF2
$checks
EOF2
  fi
  if [ $gate = 1 ]; then
    add "One gate command" present "the workflow runs a script in the repo or a recorded check, the command a person runs" one-gate-command
  else
    add "One gate command" missing "put the gate in one script (like tests/run.sh) and have the workflow call it" one-gate-command
  fi
  # no second run on main
  if ! has "$wf" '(^[[:space:]]*push:|^on:.*push|^[[:space:]]*-[[:space:]]*push[[:space:]]*$)'; then
    add "No second run on main" n/a "no push trigger, so nothing runs again on main" no-second-run-on-main
  elif [ "$skiptree" = present ]; then
    add "No second run on main" present "the push run can skip a tree that passed (artifact lookup)" no-second-run-on-main
  else
    add "No second run on main" missing "a push runs the suite on a tree its pull request passed; look the tree up (see skip a passed tree)" no-second-run-on-main
  fi
  # docs only
  filter=0
  has "$wf" '(paths-ignore:|^[[:space:]]+paths:)' && filter=1
  skip=0
  # The effective list: the project's own, else its Agent standards repo's.
  if [ -f "$config" ]; then
    n=$("$SCRIPT_DIR/config.sh" get merge_gate_skip_paths --file "$config" | jq length 2>/dev/null) || n=0
    [ "${n:-0}" -gt 0 ] && skip=1
  fi
  if [ $filter = 1 ] && [ $skip = 1 ]; then
    add "Docs-only changes run nothing" present "a workflow path filter and merge_gate_skip_paths are both set" docs-only
  elif [ $filter = 1 ]; then
    add "Docs-only changes run nothing" missing "the workflow filters paths, but merge_gate_skip_paths is empty: add the same paths" docs-only
  elif [ $skip = 1 ]; then
    add "Docs-only changes run nothing" missing "merge_gate_skip_paths is set, but the workflow has no paths filter" docs-only
  else
    add "Docs-only changes run nothing" missing "add paths-ignore for docs to the workflow and the same paths to merge_gate_skip_paths" docs-only
  fi
  # timings
  if has "$wf" 'upload-artifact' && has "$both" '(junit|durations|timing|--reporter|reporter:|--profile)'; then
    add "Per-test timings kept" present "a report with durations is uploaded as an artifact" timings
  else
    add "Per-test timings kept" missing "write a junit or json report and upload it with actions/upload-artifact" timings
  fi
  # merge-gate limit
  if [ -f "$config" ] && grep -Eq '^merge_gate_minutes_limit:[[:space:]]*[0-9]' "$config"; then
    add "The merge-gate time limit is recorded" present "merge_gate_minutes_limit is set in .artisan-agent/config.yml" merge-gate-limit
  else
    add "The merge-gate time limit is recorded" missing "set merge_gate_minutes_limit in .artisan-agent/config.yml (6 by default)" merge-gate-limit
  fi
fi

printf '| Item | Status | What the files show, or how | Reference |\n|---|---|---|---|%s\n' "$rows"
)
