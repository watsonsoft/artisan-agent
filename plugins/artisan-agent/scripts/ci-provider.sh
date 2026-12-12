#!/usr/bin/env bash
# The CI provider dispatcher (ADR 0007, #539): the one way the pipeline talks
# to CI. It picks the project's provider and hands each operation to that
# provider's adapter, scripts/lib/ci-provider-<provider>.sh. GitHub Actions is
# the first adapter. tests/ci-provider-contract.sh is the contract every
# adapter passes.
#
# Usage:
#   ci-provider.sh provider
#       The provider this project names: ci_gate.provider in
#       .artisan-agent/config.yml, github-actions when it names none (no
#       config file at all names none). A config that can't be read (bad
#       YAML, or no git repository to find it in) is an error, exit 2.
#   ci-provider.sh detect [DIR]
#       The providers the repo at DIR (default: .) shows it uses, one a line,
#       asking every adapter; exit 1 when none does. Reads no config.
#   ci-provider.sh [--provider P] --repo O/N --workflow FILE OPERATION [ARGS]
#       Runs OPERATION on provider P (default: as `provider` prints it). A
#       setup operation needs neither --repo nor --workflow.
#
# The run shape, in provider-neutral names (ADR 0007): a run is JSON {id, sha,
# status, conclusion, url}; each adapter maps its provider's fields into it.
# status is "completed" once the run has a conclusion: "success" is green,
# "failure" or "timed_out" red, anything else (cancelled, null) no verdict.
# id is the run's handle, which every operation taking ID reads. A view adds
# jobs [{id, name, status, conclusion, ...}] and attempt; a listed run adds
# created_at and updated_at.
#
# Run operations, required of every provider:
#   start REF [KEY=VALUE...]   start a run on REF with those parameters and
#                              print its handle (the run's id); exit 75:
#                              refused for the provider's API limit; exit 76:
#                              started, but no handle in time, so the caller
#                              finds the run (find-run) and cancels it (#591).
#                              Any failure says why on stderr
#                              The merge gate's parameters (#842): tests=T, the
#                              test files an all-low batch selected, separated
#                              by spaces, for a workflow that declares a
#                              `tests` input. The workflow runs the full suite
#                              when the input is empty or absent. A gate passes
#                              it only when param-defaults lists `tests`; a
#                              workflow without it gets no parameter and runs
#                              in full. A provider passes parameters to its
#                              workflow definition however it takes them.
#   find-run REF SHA           the newest run on REF for exactly SHA, for a
#                              gate resumed after its start; empty while none
#                              is listed
#   view ID [--no-attempt]     the run, with jobs, created_at, updated_at and
#                              `attempt` (grows on each rerun) unless
#                              --no-attempt
#   started ID                 0 when a runner has taken the run
#   cancel ID                  stop a run that has not finished
#   failed-jobs ID             "<job id>\t<name>" per failed job
#   log ID                     the failed jobs' log, "<job>\t<step>\t<line>",
#                              without terminal escape codes
#   list-runs [--limit N]      recent runs, newest first, each with
#                              created_at and updated_at
#   run-params ID              the parameters the run started with, as a JSON
#                              object; fails, with why on stdout, when it
#                              can't show them
#   param-defaults DIR SHA     the workflow's declared parameters at SHA in
#                              the checkout DIR, {source, defaults: {name:
#                              default}}
#   push-branch DIR REMOTE SHA BRANCH [--force]
#                              put SHA, from the checkout DIR, on REMOTE as
#                              BRANCH
#   delete-branch DIR REMOTE BRANCH
#                              delete BRANCH on REMOTE
#   repo-id DIR REMOTE         the repo identity REMOTE names, as --repo takes
#                              it
#   manual-start-check FILE    0 when the workflow definition FILE can be
#                              started by hand; 1, with why on stdout, when not
#   capabilities               {provider, rerun_failed, test_report,
#                              infra_signals, runner_signals, api_budget}
#
# Setup operations, for the CI skill; each takes the checkout DIR and writes
# only inside it. A write never overwrites a file (exit 1, with why on stderr):
#   detect DIR                 prints the provider's name when the repo uses
#                              it; exit 1 when not
#   install-starter DIR STARTER_DIR COMMIT
#                              copy the starter definitions in STARTER_DIR
#                              into the repo, each recording COMMIT, and print
#                              their paths
#   schedule-check DIR NAME CRON COMMAND
#                              set up a scheduled check (GLOSSARY.md) that
#                              runs COMMAND on the CRON timer and files a
#                              ticket when red; print its path
#   gate-jobs DIR WORKFLOW     the gate workflow's jobs, as JSON [{id, name (when it has one), blocks
#                              (a red one fails the run), runs: [each shell
#                              script it runs]}]; exit 1 when it can't be read
#   checklist DIR              the CI checklist's table (references/ci.md)
#
# Setup operations for changes outside the repo (#558), called by
# project-setup.sh outside. Reads print JSON; a write runs only on the
# Artisan's approval in the setup answers. SLUG is owner/name, as repo-id
# prints it:
#   repo-settings SLUG         {owner, visibility, merge_commits,
#                              delete_branch_on_merge, auto_merge}
#   apply-repo-settings SLUG JSON
#                              set the settings JSON names, in those names
#   branch-ruleset SLUG        the default-branch ruleset setup keeps, as
#                              {pull_request, required_approvals,
#                              required_checks, block_force_push,
#                              block_deletion}; null when there is none
#   apply-ruleset SLUG JSON    make that ruleset what JSON says
#   create-repo DIR SLUG VISIBILITY
#                              create SLUG (private or public) from DIR as
#                              its origin
#   transfer-command SLUG OWNER
#                              print the command moving SLUG to OWNER; never
#                              runs it
#   secrets DIR SLUG           the secrets the workflows read, [{name,
#                              command}]; no value is read
#   runner-flags DIR [SLUG]    jobs breaking a runner rule, [{file, job, rule,
#                              why}]: fork-prs-on-self-hosted,
#                              deploy-on-self-hosted,
#                              deploy-without-environment, and with SLUG
#                              deploy-environment-unprotected
#
# Provider features (optional, GLOSSARY.md): a provider without one exits 64,
# and the merge gate takes its safe path (#541): a new full run in place of a
# failed-only rerun, test names from the log alone, no infrastructure verdict,
# a run whose jobs were cancelled with none failed viewed as cancelled (no
# verdict), and a fixed poll with no API wait:
#   rerun-failed ID            rerun only the failed work on the same run
#   test-report ID             structured test lines, "<job>\t\t<line>"
#   infra-failure < VIEW       {infrastructure, flaky, failed_steps}
#   step-summary ID            {failed_steps, flaky}
#   runner-shortage < VIEW     the jobs no runner took, when that is all that
#                              failed (fails otherwise)
#   api-budget                 "<calls left> <reset epoch second>"
#
# Exit: the operation's own; 2 usage or a provider with no adapter; 64 an
# operation the provider does not support.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "ci-provider.sh: $*" >&2; exit 2; }

# The project's provider: ci_gate.provider, else github-actions (a project
# with ci_gate.workflow and no provider, or no config file at all). A config
# config.sh can't read is an error, never read as github-actions.
project_provider() {
  local cfg="" v="" errf=""
  errf=$(mktemp)
  if ! cfg=$("$SCRIPT_DIR/config.sh" show 2>"$errf"); then
    v=$(cat "$errf"); rm -f "$errf"
    die "could not read the project's config to find ci_gate.provider: ${v:-config.sh show failed}"
  fi
  rm -f "$errf"
  v=$(jq -r '.ci_gate.provider // empty' <<<"$cfg" 2>/dev/null) || die "could not read ci_gate.provider from the project's config"
  printf '%s\n' "${v:-github-actions}"
}

[ $# -gt 0 ] || usage
if [ "$1" = provider ]; then p=$(project_provider) || exit 2; printf '%s\n' "$p"; exit 0; fi

if [ "$1" = detect ]; then
  rc=1
  for a in "$SCRIPT_DIR"/lib/ci-provider-*.sh; do
    # shellcheck source=lib/ci-provider-github-actions.sh
    if (source "$a" && op_detect "${2:-.}"); then rc=0; fi
  done
  exit "$rc"
fi

PROVIDER= CI_REPO= CI_WF=
while [ $# -gt 0 ]; do
  case "$1" in
    --provider) [ $# -ge 2 ] || usage; PROVIDER=$2; shift 2 ;;
    --repo) [ $# -ge 2 ] || usage; CI_REPO=$2; shift 2 ;;
    --workflow) [ $# -ge 2 ] || usage; CI_WF=$2; shift 2 ;;
    -*) usage ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || usage
[ -n "$PROVIDER" ] || PROVIDER=$(project_provider) || exit 2
case "$PROVIDER" in '' | *[!a-z0-9-]*) die "not a provider name: \"$PROVIDER\"" ;; esac
ADAPTER="$SCRIPT_DIR/lib/ci-provider-$PROVIDER.sh"
[ -f "$ADAPTER" ] || die "no adapter for CI provider \"$PROVIDER\" (ci_gate.provider): $ADAPTER does not exist"
export CI_REPO CI_WF
# shellcheck source=lib/ci-provider-github-actions.sh
source "$ADAPTER"

op=$1
shift
fn="op_${op//-/_}"
case "$op" in *[!a-z-]*) fn= ;; esac
if [ -z "$fn" ] || ! declare -F "$fn" >/dev/null; then
  echo "ci-provider.sh: $PROVIDER does not support \"$op\"" >&2
  exit 64
fi
# With no runner-shortage signals, a "failed" run holding cancelled jobs and no
# failed one never ran its work and the provider cannot say why: every reader
# gets it as cancelled, which is no verdict (#541).
if [ "$op" = view ] && ! declare -F op_runner_shortage >/dev/null; then
  view=$("$fn" "$@") || exit $?
  jq -c 'if (.conclusion | IN("failure", "timed_out"))
        and any(.jobs[]?; .conclusion == "cancelled")
        and all(.jobs[]?; .conclusion != "failure" and .conclusion != "timed_out")
      then .conclusion = "cancelled" else . end' <<<"$view"
  exit
fi
set +e
"$fn" "$@"
