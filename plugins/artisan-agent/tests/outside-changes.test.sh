# Changes outside the repo at project setup (#558): project-setup.sh outside
# show lists them, outside apply applies only what the answers approve,
# through the CI provider's setup operations, with a fake gh on PATH. The
# transfer command is printed and never run, no secret value is read or
# written, and a starter that runs fork PRs or deploys on self-hosted runners
# is flagged.

PS="$PLUGIN_ROOT/skills/setup/scripts/project-setup.sh"

# A repo with a GitHub remote, a gate workflow, and a fake gh that serves the
# repo's settings and rulesets from $G and logs every call (stdin included).
seed() { # [owner]
  local owner=${1:-team-org}
  export HOME="$TEST_TMPDIR/home" GIT_CONFIG_GLOBAL=/dev/null
  G="$TEST_TMPDIR/gh"
  mkdir -p "$HOME" "$G" "$TEST_TMPDIR/bin"
  cat >"$TEST_TMPDIR/bin/gh" <<EOF
#!/usr/bin/env bash
G="$G"
in=
for a in "\$@"; do [ "\$a" = - ] && in=\$(cat); done
printf '%s\n' "\$*\${in:+ <<< \$in}" >>"\$G/calls"
case "\$*" in
  "api repos/$owner/proj") cat "\$G/repo.json" ;;
  "api repos/$owner/proj/rulesets") cat "\$G/rulesets.json" 2>/dev/null || echo '[]' ;;
  "api repos/$owner/proj/rulesets/7") cat "\$G/ruleset-7.json" ;;
  "api repos/$owner/proj/environments/"*) n=\${2##*/}; cat "\$G/env-\$n.json" 2>/dev/null || { echo 'HTTP 404' >&2; exit 1; } ;;
  "repo create "*) ;;
  "api --method PATCH "* | "api --method POST "* | "api --method PUT "*) echo '{}' ;;
  *) echo "fake gh: unexpected: \$*" >&2; exit 1 ;;
esac
EOF
  chmod +x "$TEST_TMPDIR/bin/gh"
  export PATH="$TEST_TMPDIR/bin:$PATH"
  echo '{"allow_merge_commit":false,"delete_branch_on_merge":false,"allow_auto_merge":true,"visibility":"private","owner":{"login":"'"$owner"'"}}' >"$G/repo.json"
  P="$TEST_TMPDIR/proj"
  git init -q -b main "$P"
  mkdir -p "$P/.github/workflows"
  cat >"$P/.github/workflows/ci.yml" <<'EOF'
name: ci
on:
  pull_request:
  workflow_dispatch:
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - run: npm run lint
  test:
    name: Unit tests
    runs-on: ubuntu-latest
    steps:
      - run: npm test
        env:
          TOKEN: ${{ secrets.NPM_TOKEN }}
          GH: ${{ secrets.GITHUB_TOKEN }}
EOF
  git -C "$P" add -A && git -C "$P" -c user.name=t -c user.email=t@t commit -q -m init
  git -C "$P" remote add origin "https://github.com/$owner/proj.git"
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml"}'
}

answers() { printf '%s\n' "$1" >"$TEST_TMPDIR/answers.json"; }
show() { "$PS" outside show "$P" "$TEST_TMPDIR/answers.json"; }
apply() { "$PS" outside apply "$P" "$TEST_TMPDIR/answers.json"; }
writes() { grep -E '^(api --method|repo create|secret|api .*transfer)' "$G/calls" || true; }

test_show_lists_the_ruleset_and_the_pr_settings_that_differ_and_changes_nothing() {
  seed
  out=$(show)
  assert_eq '["pr-settings","ruleset"]' "$(jq -c '[.changes[].id] | sort' <<<"$out")"
  assert_eq '[{"setting":"auto_merge","current":true,"wanted":false},{"setting":"delete_branch_on_merge","current":false,"wanted":true},{"setting":"merge_commits","current":false,"wanted":true}]' \
    "$(jq -c '.changes[] | select(.id == "pr-settings") | .differences | sort_by(.setting)' <<<"$out")"
  assert_eq '{"pull_request":true,"required_approvals":0,"required_checks":["Unit tests","lint"],"block_force_push":true,"block_deletion":true}' \
    "$(jq -c '.changes[] | select(.id == "ruleset") | .wanted' <<<"$out")"
  assert_eq null "$(jq -c '.changes[] | select(.id == "ruleset") | .current' <<<"$out")"
  assert_eq '' "$(writes)" "show writes nothing outside the repo"
}

test_apply_with_no_approval_in_the_answers_applies_nothing() {
  seed
  out=$(apply)
  assert_contains "$out" "not applied: ruleset"
  assert_contains "$out" "not applied: pr-settings"
  assert_eq '' "$(writes)"
}

test_apply_applies_the_approved_ruleset_and_pr_settings_through_the_adapter() {
  seed
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","team_defaults":{"required_approvals":1},"outside_approved":["ruleset","pr-settings"]}'
  out=$(apply)
  assert_contains "$out" "applied: ruleset"
  assert_contains "$out" "applied: pr-settings"
  patch=$(grep '^api --method PATCH repos/team-org/proj ' "$G/calls")
  assert_eq '{"allow_auto_merge":false,"allow_merge_commit":true,"delete_branch_on_merge":true}' "$(jq -cS . <<<"${patch#*<<< }")"
  post=$(grep '^api --method POST repos/team-org/proj/rulesets ' "$G/calls")
  body=${post#*<<< }
  assert_eq '["~DEFAULT_BRANCH"]' "$(jq -c .conditions.ref_name.include <<<"$body")"
  assert_eq '["deletion","non_fast_forward","pull_request","required_status_checks"]' "$(jq -c '[.rules[].type] | sort' <<<"$body")"
  assert_eq 1 "$(jq '.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count' <<<"$body")"
  assert_eq '["Unit tests","lint"]' "$(jq -c '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context]' <<<"$body")" "a named job's check is its name"
}

test_an_approval_for_one_change_applies_only_that_change() {
  seed
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","outside_approved":["pr-settings"]}'
  out=$(apply)
  assert_contains "$out" "not applied: ruleset"
  assert_eq 1 "$(writes | wc -l | tr -d ' ')"
}

test_a_ruleset_already_as_wanted_and_team_pr_settings_are_no_change() {
  seed
  echo '{"allow_merge_commit":true,"delete_branch_on_merge":true,"allow_auto_merge":false,"visibility":"private","owner":{"login":"team-org"}}' >"$G/repo.json"
  echo '[{"id":7,"name":"artisan-agent default branch"}]' >"$G/rulesets.json"
  echo '{"id":7,"conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"]}},"rules":[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"pull_request","parameters":{"required_approving_review_count":0}},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Unit tests"},{"context":"lint"}]}}]}' >"$G/ruleset-7.json"
  assert_eq '[]' "$(show | jq -c .changes)"
}

test_an_existing_ruleset_that_differs_is_updated_in_place() {
  seed
  echo '[{"id":7,"name":"artisan-agent default branch"}]' >"$G/rulesets.json"
  echo '{"id":7,"rules":[{"type":"pull_request","parameters":{"required_approving_review_count":0}}]}' >"$G/ruleset-7.json"
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","outside_approved":["ruleset"]}'
  out=$(show)
  assert_eq '{"pull_request":true,"required_approvals":0,"required_checks":[],"block_force_push":false,"block_deletion":false}' \
    "$(jq -c '.changes[] | select(.id == "ruleset") | .current' <<<"$out")"
  apply >/dev/null
  assert_contains "$(writes)" "api --method PUT repos/team-org/proj/rulesets/7"
}

test_a_repo_outside_the_organization_gets_the_transfer_command_printed_never_run() {
  seed someone
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","outside_approved":["transfer","ruleset","pr-settings"]}'
  out=$(show)
  assert_eq outside-org "$(jq -r .repo.state <<<"$out")"
  assert_eq 'gh api --method POST repos/someone/proj/transfer -f new_owner=team-org' "$(jq -r .repo.transfer_command <<<"$out")"
  out=$(apply)
  assert_contains "$out" "printed, not run: gh api --method POST repos/someone/proj/transfer -f new_owner=team-org"
  assert_not_contains "$(cat "$G/calls")" transfer "the transfer never reaches gh"
}

test_a_folder_with_no_remote_is_offered_a_private_repo_in_the_organization() {
  seed
  git -C "$P" remote remove origin
  out=$(show)
  assert_eq no-remote "$(jq -r .repo.state <<<"$out")"
  assert_eq '["NPM_TOKEN"]' "$(jq -c '[.secrets[].name]' <<<"$out")"
  answers '{"ci_gate_workflow":"ci.yml"}'
  assert_eq '["gh secret set NPM_TOKEN --repo OWNER/NAME"]' "$(show | jq -c '[.secrets[].command]')" "with no repo yet, the secrets are still listed"
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml"}'
  assert_eq '{"id":"create-repo","repo":"team-org/proj","visibility":"private"}' "$(jq -c '.changes[] | select(.id == "create-repo")' <<<"$out")"
  apply >/dev/null
  assert_eq '' "$(writes)" "no repo is created without approval"
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","team_defaults":{"visibility":"public"},"outside_approved":["create-repo"]}'
  assert_eq public "$(show | jq -r '.changes[] | select(.id == "create-repo") | .visibility')"
  out=$(apply)
  assert_contains "$out" "applied: create-repo"
  assert_contains "$(writes)" "repo create team-org/proj --public --source $P --remote origin"
}

test_secrets_are_listed_with_the_command_that_sets_each_and_no_value_is_handled() {
  seed
  out=$(show)
  assert_eq '[{"name":"NPM_TOKEN","command":"gh secret set NPM_TOKEN --repo team-org/proj"}]' "$(jq -c .secrets <<<"$out")"
  answers '{"team_org":"team-org","ci_gate_workflow":"ci.yml","outside_approved":["ruleset","pr-settings","secrets"]}'
  apply >/dev/null
  assert_not_contains "$(cat "$G/calls")" secret "setup never calls gh secret"
}

test_a_starter_that_runs_fork_prs_or_deploys_on_self_hosted_runners_is_flagged() {
  seed
  cat >"$P/.github/workflows/deploy.yml" <<'EOF'
on:
  pull_request_target:
  push:
jobs:
  build:
    runs-on: [self-hosted, linux]
    steps:
      - run: make
  safe:
    if: github.event.pull_request.head.repo.full_name == github.repository
    runs-on: self-hosted
    steps:
      - run: make
  step-guard-only:
    runs-on: self-hosted
    steps:
      - run: make
        if: github.repository == 'team-org/proj'
  deploy:
    runs-on: self-hosted
    steps:
      - run: ./deploy.sh
  deploy-prod:
    runs-on: ubuntu-latest
    environment: production
    steps:
      - run: ./deploy.sh
EOF
  out=$(show)
  assert_eq '[{"job":"build","rule":"fork-prs-on-self-hosted"},{"job":"deploy","rule":"deploy-on-self-hosted"},{"job":"deploy","rule":"deploy-without-environment"},{"job":"deploy","rule":"fork-prs-on-self-hosted"},{"job":"deploy-prod","rule":"deploy-environment-unprotected"},{"job":"step-guard-only","rule":"fork-prs-on-self-hosted"}]' \
    "$(jq -c '[.flags[] | select(.file == ".github/workflows/deploy.yml") | {job, rule}] | sort_by(.job, .rule)' <<<"$out")"
  assert_eq '[]' "$(jq -c '[.flags[] | select(.file == ".github/workflows/ci.yml")]' <<<"$out")"
  echo '{"protection_rules":[{"type":"required_reviewers"}]}' >"$G/env-production.json"
  assert_eq '[]' "$(show | jq -c '[.flags[] | select(.job == "deploy-prod")]')"
}
