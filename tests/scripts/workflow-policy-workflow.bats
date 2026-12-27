#!/usr/bin/env bats
# Tests for .github/workflows/workflow-policy.yml (design 4.7)

load 'helpers/test_helper'

setup() {
  WORKFLOW="${REPO_ROOT}/.github/workflows/workflow-policy.yml"
  CI_WORKFLOW="${REPO_ROOT}/.github/workflows/ci.yml"
}

@test "workflow-policy.yml exists and passes actionlint" {
  [ -f "$WORKFLOW" ]
  run actionlint "$WORKFLOW"
  [ "$status" -eq 0 ]
}

@test "workflow and its single job are named Workflow Policy (required check name)" {
  run yq -r '.name' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" = "Workflow Policy" ]

  run yq -r '.jobs | length' "$WORKFLOW"
  [ "$output" = "1" ]
  run yq -r '.jobs[].name' "$WORKFLOW"
  [ "$output" = "Workflow Policy" ]
}

@test "workflow triggers on pull_request, merge_group and push to main" {
  run yq -o=json -I=0 '.on | keys | sort' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" = '["merge_group","pull_request","push"]' ]
  run yq -r '.on.push.branches[]' "$WORKFLOW"
  [ "$output" = "main" ]
  run yq -r '.on.merge_group.types[]' "$WORKFLOW"
  [ "$output" = "checks_requested" ]
  run yq -r '.on.merge_group.branches[]' "$WORKFLOW"
  [ "$output" = "main" ]
}

@test "pull_request branch list and types match ci.yml" {
  run yq -o=json -I=0 '.on.pull_request' "$CI_WORKFLOW"
  local expected="$output"
  run yq -o=json -I=0 '.on.pull_request' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

@test "required check always reports: no job condition and no path filters" {
  run yq -r '.jobs[] | has("if")' "$WORKFLOW"
  [ "$output" = "false" ]
  run yq -r '.on | to_entries | .[] | .value | select(. != null) | select(has("paths") or has("paths-ignore"))' "$WORKFLOW"
  [ -z "$output" ]
}

@test "workflow uses least privilege and declares no environment anywhere" {
  run yq -o=json -I=0 '.permissions' "$WORKFLOW"
  [ "$output" = '{}' ]
  run yq -o=json -I=0 '.jobs[].permissions' "$WORKFLOW"
  [ "$output" = '{"contents":"read"}' ]

  run yq -r '[.. | select(tag == "!!map") | select(has("environment"))] | length' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  run grep -E '^[[:space:]]*environment:' "$WORKFLOW"
  [ "$status" -ne 0 ]
}

@test "workflow has timeout, concurrency, and Harden Runner as the first step" {
  run yq -r '.jobs[].timeout-minutes' "$WORKFLOW"
  [[ "$output" =~ ^[0-9]+$ ]] || false
  run yq -r '.concurrency.group' "$WORKFLOW"
  [[ "$output" == *'github.workflow'* ]] || false
  run yq -r '.jobs[].steps[0].uses' "$WORKFLOW"
  [[ "$output" =~ ^step-security/harden-runner@ ]] || false
  run yq -r '.jobs[].steps[0].with."egress-policy"' "$WORKFLOW"
  [ "$output" = "audit" ]
}

@test "policy workflow uses only the external Harden Runner and Checkout actions" {
  run yq -r '.jobs[].steps[] | select(has("uses")) | .uses | split("@") | .[0]' "$WORKFLOW"
  [ "$status" -eq 0 ]
  [ "$output" = $'step-security/harden-runner
actions/checkout' ]
}

@test "checkout does not persist credentials and the job runs the policy script without mise or repo config" {
  run yq -r '.jobs[].steps[] | select(.uses | test("^actions/checkout@")) | .with."persist-credentials"' "$WORKFLOW"
  [ "$output" = "false" ]
  run yq -r '.jobs[].steps[] | select(.run != null) | .run' "$WORKFLOW"
  [[ "$output" == *'env -i PATH=/usr/local/bin:/usr/bin:/bin /bin/bash scripts/check-workflow-environments.sh'* ]] || false
  # Unowned mise.toml, mise.lock or .venv must not be able to swap the yq the check uses (design 4.7).
  [[ "$output" != *"mise"* ]] || false
  run bash -c "sed -E 's/#.*$//' \"\$1\" | grep -E 'setup-environment|mise'" _ "$WORKFLOW"
  [ "$status" -eq 1 ]
}

@test "no run: block interpolates GitHub expressions" {
  run yq -r '[.jobs[].steps[].run | select(. != null) | select(test("[$][{][{]"))] | length' "$WORKFLOW"
  [ "$output" = "0" ]
}
