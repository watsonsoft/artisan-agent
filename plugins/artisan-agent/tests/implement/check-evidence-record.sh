#!/usr/bin/env bash
# check-evidence-record.sh FILE
#
# Checks that FILE is an evidence record in the shape documented in
# references/evidence-record.md. Prints one line per problem and exits 1 if
# there are any; exits 0 silently when the record is well formed.
#
# Needs jq. Portable to bash 3.2 (macOS) and Linux.

set -euo pipefail

file=${1:?usage: check-evidence-record.sh FILE}
command -v jq >/dev/null 2>&1 || { echo "check-evidence-record.sh: jq is required" >&2; exit 2; }
[ -f "$file" ] || { echo "no such file: $file"; exit 1; }
jq -e 'type == "object"' "$file" >/dev/null 2>&1 || { echo "not a JSON object: $file"; exit 1; }

problems=$(jq -r '
  def need($obj; $keys; $where):
    $keys[] as $k | select($obj | has($k) | not) | "\($where): missing \($k)";
  def oneof($v; $allowed; $where):
    select(($allowed | index($v)) == null) | "\($where): \($v | tojson) is not one of \($allowed | join(", "))";

  # A check left to CI (#781) ran when a worker-ci.sh run in ci_runs names it.
  ([(.ci_runs // [])[] | (.checks // [])[]]) as $on_ci |
  need(.; ["ticket","status","branch","commit","base","integration_merge","acceptance","tests","checks","unsure","decisions","review","findings"]; "record"),
  (select(has("checks")) | .checks |
    if type != "object" or (.recorded | type) != "boolean" then "checks: must be checks.sh run output, with recorded true or false"
    elif (.results | type) != "array" then "checks: results must be an array"
    elif .recorded == false and ((.fallback // "") | startswith("no recorded checks") | not) then "checks: no recorded checks, but no fallback saying so"
    elif .recorded and (.results | length) == 0 and ([(.not_run // [])[] | tostring | select(test("it is the run.s suite command|left to the merge gate")
             or (capture("^(?<c>.*): runs on CI on the branch \\(").c as $c | $on_ci | index($c) != null))] | length) == 0 then "checks: recorded checks, but none ran"
    else (.results | to_entries[] | .key as $i | .value
          | need(.; ["command","passed","result"]; "checks.results[\($i)]")) end),
  (select(.checks | type == "object") | (.checks.not_run // [])[] | tostring
    | capture("^(?<c>.*): runs on CI on the branch \\(").c
    | select(. as $c | $on_ci | index($c) == null)
    | "checks: \(.) was left to CI, but no ci_runs entry names it"),
  (select(has("integration_merge")) | .integration_merge |
    select(. != null and (type != "object" or (.branch | type) != "string"
      or (.commit | type) != "string" or (.commit | test("^[0-9a-f]{7,40}$") | not)))
    | "integration_merge: must be null or {branch, commit}: the integration commit merged before hand-in, commit a sha"),
  (select(has("status")) | oneof(.status; ["complete","blocked","failed"]; "status")),
  (select(has("acceptance")) | .acceptance |
    if type != "array" or length == 0 then "acceptance: must be a non-empty array"
    else to_entries[] | .key as $i | .value |
      (need(.; ["criterion","met","evidence"]; "acceptance[\($i)]")),
      (select(has("met") and (.met | type) != "boolean") | "acceptance[\($i)]: met must be true or false"),
      (select(has("evidence") and (.evidence | type) != "object") | "acceptance[\($i)]: evidence must be an object")
    end),
  (select(has("tests")) | .tests |
    (if (.suite_passed | type) != "boolean" then "tests: suite_passed must be true or false" else empty end),
    (if (.files | type) != "array" or (.files | length) == 0 or ([.files[] | type != "string"] | any) then "tests: files must name the test files run" else empty end),
    (if (.full_suite | type) != "object" or (.full_suite.where | type) != "string" or (.full_suite.ran | type) != "boolean"
     then "tests: full_suite must be the worker-suite.sh record ({where, ran, ...}): where the full suite ran before hand-in, or why it did not"
     elif .full_suite.ran and (.full_suite.passed | type) != "boolean" then "tests: full_suite ran but says no passed"
     elif (.full_suite.ran | not) and ([.full_suite.commit, .full_suite.why, .full_suite.instead] | map(type == "string") | all | not)
     then "tests: full_suite did not run, but does not give its commit, why and what ran instead"
     else empty end)),
  (select(.status == "complete" and (.tests.full_suite | type) == "object" and .tests.full_suite.ran == true and .tests.full_suite.passed == false)
   | "tests: the full suite failed (\(.tests.full_suite.summary // "no summary")): fix it before handing in as complete"),
  (["unsure","findings","decisions"][] as $k | select(has($k) and (.[$k] | type) != "array") | "\($k): must be an array"),
  (select((.decisions | type) == "array") | .decisions | to_entries[] | .key as $i | .value |
    (need(.; ["job","choice","by","question","alternative","kind","criterion"]; "decisions[\($i)]")),
    (select(has("kind")) | oneof(.kind; ["product taste","engineering taste","engineering"]; "decisions[\($i)].kind")),
    (select(has("confidence")) | oneof(.confidence; ["firm","provisional"]; "decisions[\($i)].confidence")),
    (select(((.criterion // "") | tostring) == "8" and .confidence == "provisional")
     | "decisions[\($i)]: criterion 8 (an open decision) is never provisional; file it with questions.sh file --criterion 8"),
    (select(has("reach")) | oneof(.reach; ["ticket","area","everywhere"]; "decisions[\($i)].reach"))),
  (select(has("review")) | .review |
    (select((.ran | type) != "boolean") | "review: ran must be true or false"),
    (if (.remarks | type) != "array" then "review: remarks must be an array"
     else .remarks | to_entries[] | .key as $i | .value |
       (need(.; ["axis","severity","note","disposition"]; "review.remarks[\($i)]")),
       (select(has("axis")) | oneof(.axis; ["standards","spec"]; "review.remarks[\($i)].axis")),
       (select(has("severity")) | oneof(.severity; ["bug","violation","missing","scope","judgement"]; "review.remarks[\($i)].severity")),
       (select(has("disposition")) | oneof(.disposition; ["fixed","decision","not_acted"]; "review.remarks[\($i)].disposition")),
       (select(.disposition == "not_acted" and ((.why // "") == "")) | "review.remarks[\($i)]: not_acted needs why")
     end))
' "$file")

if [ -n "$problems" ]; then
  printf '%s\n' "$problems"
  exit 1
fi
