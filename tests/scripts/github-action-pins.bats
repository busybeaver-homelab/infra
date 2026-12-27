#!/usr/bin/env bats
# Tests for GitHub Actions workflow lockfile coverage and SHA pins

load 'helpers/test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "zizmor disables only the inline action pinning audit" {
  run yq -r '.rules | to_entries | .[] | select(.value.disable == true) | .key' "$REPO_ROOT/.github/zizmor.yml"
  [ "$status" -eq 0 ]
  [ "$output" = "unpinned-uses" ]
}

@test "every workflow locks all direct and composite action dependencies to commit SHAs" {
  python3 - "$REPO_ROOT" <<'PYTHON'
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])


def read_yaml(path):
    return json.loads(subprocess.check_output(["yq", "-o=json", ".", path], text=True))


def action_refs(steps):
    for step in steps:
        if "uses" not in step:
            continue
        target = step["uses"]
        if target.startswith("$/"):
            directory = root / target[2:]
            action_file = next(path for path in (directory / "action.yml", directory / "action.yaml") if path.is_file())
            yield from action_refs(read_yaml(action_file)["runs"].get("steps", []))
        else:
            assert re.fullmatch(r"[\w.-]+/[\w.-]+(?:/[^@]+)?@[^@]+", target), target
            name, ref = target.split("@", 1)
            yield "/".join(name.lower().split("/")[:2]), ref


folder = root / ".github/workflows"
workflows = {path.relative_to(root).as_posix() for path in folder.iterdir() if path.suffix in {".yaml", ".yml"}}
lock = read_yaml(folder / "actions.lock")
assert set(lock["workflows"]) == workflows, "Lockfile must cover every workflow"

for workflow in sorted(workflows):
    expected = set()
    for job in read_yaml(root / workflow)["jobs"].values():
        if "uses" in job and not job["uses"].startswith(("./", "$/")):
            assert re.fullmatch(r"[\w.-]+/[\w.-]+/\.github/workflows/[^@]+@[a-f0-9]{40}", job["uses"]), job["uses"]
        for name, ref in action_refs(job.get("steps", [])):
            key = f"{name}@{ref}"
            expected.add(key)
            commit = lock["dependencies"][key]["commit"]
            assert re.fullmatch(r"sha1-[a-f0-9]{40}", commit), key
            if re.fullmatch(r"[a-f0-9]{40}", ref):
                assert commit == f"sha1-{ref}", key
    assert set(lock["workflows"][workflow]) == expected, workflow
PYTHON
}

@test "actions/cache is pinned to valid 40-character commit SHAs" {
  local total sha_count
  total=$(grep -rcE 'uses:[[:space:]]*actions/cache@' "$REPO_ROOT/.github/" | awk -F: '{s+=$2} END {print s}')
  sha_count=$(grep -rcE 'uses:[[:space:]]*actions/cache@[a-f0-9]{40}' "$REPO_ROOT/.github/" | awk -F: '{s+=$2} END {print s}')
  [ "$sha_count" -ge 4 ]
  [ "$total" -eq "$sha_count" ]

  # Ensure no corrupted SHAs exist
  run grep -rnE 'actions/cache@(d4323d4df104b026a6aa633fdb11d772115b6fe8|d4323d4df104b026a6aa633fdb11d772115f6ec1)' "$REPO_ROOT/.github/"
  [ "$status" -ne 0 ]
}

@test "jdx/mise-action is pinned to valid 40-character commit SHAs" {
  local total sha_count
  total=$(grep -rcE 'uses:[[:space:]]*jdx/mise-action@' "$REPO_ROOT/.github/" | awk -F: '{s+=$2} END {print s}')
  sha_count=$(grep -rcE 'uses:[[:space:]]*jdx/mise-action@[a-f0-9]{40}' "$REPO_ROOT/.github/" | awk -F: '{s+=$2} END {print s}')
  [ "$sha_count" -ge 1 ]
  [ "$total" -eq "$sha_count" ]

  # Ensure no corrupted SHAs exist
  run grep -rnE 'jdx/mise-action@af40da49309fc57bf9e1a1795c643666d933a049' "$REPO_ROOT/.github/"
  [ "$status" -ne 0 ]
}

@test "aquasecurity/trivy-action composite action is not used to comply with action security policies" {
  run grep -rnE 'uses:[[:space:]]*aquasecurity/trivy-action' "$REPO_ROOT/.github/"
  [ "$status" -ne 0 ]
}

@test "no unresolvable or corrupted action commit SHAs exist in .github/" {
  run grep -rnE '(d4323d4df104b026a6aa633fdb11d772115b6fe8|d4323d4df104b026a6aa633fdb11d772115f6ec1|af40da49309fc57bf9e1a1795c643666d933a049|18f259c5e261ebd1660144983293406f5c128cb5)' "$REPO_ROOT/.github/"
  [ "$status" -ne 0 ]
}
