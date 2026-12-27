#!/usr/bin/env bats
# Tests for .github/renovate.json5 syntax, preset integrity, and config validation

load 'helpers/test_helper'

setup() {
  setup_tmpdir
}

teardown() {
  teardown_tmpdir
}

@test ".github/renovate.json5 exists and is readable" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  [ -f "$config" ]
  [ -r "$config" ]
}

@test "all presets in extends array contain a colon namespace separator" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local presets
  presets=$(sed -n '/extends: *\[/,/\]/p' "$config" | grep -o '"[^"]*"' | tr -d '"')

  [ -n "$presets" ]
  while IFS= read -r preset; do
    [[ "$preset" =~ : ]] || {
      echo "Preset '$preset' is missing a colon namespace prefix"
      return 1
    }
  done <<<"$presets"
}

@test "pinAllExceptPeerDependencies preset is correctly prefixed with colon" {
  local config="${REPO_ROOT}/.github/renovate.json5"

  # Must contain :pinAllExceptPeerDependencies
  run grep -E '":pinAllExceptPeerDependencies"' "$config"
  [ "$status" -eq 0 ]

  # Must NOT contain bare "pinAllExceptPeerDependencies" without leading colon
  while IFS= read -r line; do
    if [[ "$line" =~ \"pinAllExceptPeerDependencies\" ]] && [[ ! "$line" =~ \":pinAllExceptPeerDependencies\" ]]; then
      echo "Found bare pinAllExceptPeerDependencies: $line"
      return 1
    fi
  done <"$config"
}

@test "detects and rejects bare unnamespaced presets in extends" {
  local test_fixture="${BATS_TMPDIR}/invalid-renovate.json5"
  cat <<'EOF' >"$test_fixture"
{
  extends: [
    "config:best-practices",
    "pinAllExceptPeerDependencies",
  ]
}
EOF
  local bare_count=0
  local presets
  presets=$(sed -n '/extends: *\[/,/\]/p' "$test_fixture" | grep -o '"[^"]*"' | tr -d '"')
  while IFS= read -r preset; do
    if [[ ! "$preset" =~ : ]]; then
      bare_count=$((bare_count + 1))
    fi
  done <<<"$presets"

  [ "$bare_count" -eq 1 ]
}

@test "renovate-config-validator validates .github/renovate.json5" {
  # renovate: datasource=npm depName=renovate
  run npx --prefer-offline --yes --package renovate@44.149.2 renovate-config-validator --strict "${REPO_ROOT}/.github/renovate.json5"
  [ "$status" -eq 0 ]
  [[ "$output" =~ "Config validated successfully" ]]
}

@test "renovate presets in .github/renovate.json5 resolve successfully without errors" {
  run node -e '
const fs = require("fs");
const path = require("path");

let presets;
try {
  presets = require("renovate/dist/config/presets/index.js");
} catch {
  const npxDir = path.join(process.env.HOME, ".npm/_npx");
  if (fs.existsSync(npxDir)) {
    const entries = fs.readdirSync(npxDir, { withFileTypes: true });
    for (const entry of entries) {
      if (entry.isDirectory()) {
        const candidate = path.join(npxDir, entry.name, "node_modules/renovate/dist/config/presets/index.js");
        if (fs.existsSync(candidate)) {
          presets = require(candidate);
          break;
        }
      }
    }
  }
}

if (!presets) {
  console.log("Renovate module not found; skipping");
  process.exit(0);
}

const configPath = process.argv[1];
const content = fs.readFileSync(configPath, "utf8");
const extendsMatch = content.match(/extends:\s*\[([\s\S]*?)\]/);
if (!extendsMatch) {
  console.error("No extends array found");
  process.exit(1);
}

const presetNames = extendsMatch[1]
  .split("\n")
  .map(line => line.trim())
  .filter(line => line.startsWith("\"") || line.startsWith("\x27"))
  .map(line => line.replace(/^["\x27]|["\x27],?$/g, ""));

(async () => {
  for (const preset of presetNames) {
    try {
      await presets.resolveConfigPresets({ extends: [preset] });
    } catch (err) {
      console.error("Failed to resolve preset " + preset + ": " + (err.message || err));
      process.exit(1);
    }
  }
  console.log("All " + presetNames.length + " presets resolved successfully");
})();
' "${REPO_ROOT}/.github/renovate.json5"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "resolved successfully" ]] || [[ "$output" =~ "skipping" ]]
}

@test "renovate preset resolver rejects bare pinAllExceptPeerDependencies preset" {
  run node -e '
const fs = require("fs");
const path = require("path");

let presets;
try {
  presets = require("renovate/dist/config/presets/index.js");
} catch {
  const npxDir = path.join(process.env.HOME, ".npm/_npx");
  if (fs.existsSync(npxDir)) {
    const entries = fs.readdirSync(npxDir, { withFileTypes: true });
    for (const entry of entries) {
      if (entry.isDirectory()) {
        const candidate = path.join(npxDir, entry.name, "node_modules/renovate/dist/config/presets/index.js");
        if (fs.existsSync(candidate)) {
          presets = require(candidate);
          break;
        }
      }
    }
  }
}

if (!presets) {
  console.log("Renovate module not found; skipping negative check");
  process.exit(0);
}

(async () => {
  try {
    await presets.resolveConfigPresets({ extends: ["pinAllExceptPeerDependencies"] });
    console.error("Expected resolution failure but succeeded");
    process.exit(1);
  } catch (err) {
    if (String(err.validationError || err.message).includes("Cannot find preset")) {
      console.log("Correctly rejected bare preset:", err.validationError || err.message);
      process.exit(0);
    }
    console.error("Unexpected error:", err);
    process.exit(1);
  }
})();
'

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Correctly rejected bare preset" ]] || [[ "$output" =~ "skipping" ]]
}

@test ".github/renovate.json5 does not configure postUpgradeTasks" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run grep -E "postUpgradeTasks" "$config"
  [ "$status" -ne 0 ]
}

@test "mise.toml defines skills:update task using version-pinned npx skills update" {
  local config="${REPO_ROOT}/mise.toml"
  [ -f "$config" ]
  run grep -E '\[tasks\."skills:update"\]' "$config"
  [ "$status" -eq 0 ]

  run grep -E 'npx --yes skills@[0-9]+\.[0-9]+\.[0-9]+ update -p -y' "$config"
  [ "$status" -eq 0 ]
}

@test ".github/renovate.json5 separates 0.x and stable versions into distinct groups across all managers" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const expectedManagers = [
  { manager: "terraform", slug: "terraform-deps" },
  { manager: "ansible", slug: "ansible-deps" },
  { manager: "github-actions", slug: "github-actions-deps" },
  { manager: "mise", slug: "mise-deps" },
  { manager: "pep621", slug: "python-deps" },
];

for (const { manager, slug } of expectedManagers) {
  const stableRule = config.packageRules.find(r =>
    Array.isArray(r.matchManagers) &&
    r.matchManagers.includes(manager) &&
    r.matchCurrentVersion === "!/^0\\./" &&
    r.groupSlug === slug
  );
  if (!stableRule) {
    console.error("Missing stable rule for manager: " + manager + " with slug: " + slug);
    process.exit(1);
  }

  const initialDevRule = config.packageRules.find(r =>
    Array.isArray(r.matchManagers) &&
    r.matchManagers.includes(manager) &&
    r.matchCurrentVersion === "/^0\\./" &&
    r.groupSlug === slug + "-0x"
  );
  if (!initialDevRule) {
    console.error("Missing 0.x initial development rule for manager: " + manager + " with slug: " + slug + "-0x");
    process.exit(1);
  }

  if (initialDevRule.automerge !== false) {
    console.error("0.x rule for manager: " + manager + " must explicitly set automerge: false");
    process.exit(1);
  }
}

console.log("All managers correctly separate 0.x and stable versions into distinct groups");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "All managers correctly separate" ]]
}

@test ".github/renovate.json5 ensures stable package groups allow automerge and 0.x groups disable automerge" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

// Verify all 0x group rules explicitly disable automerge
const zeroXRules = config.packageRules.filter(r => r.groupSlug && r.groupSlug.endsWith("-0x"));
if (zeroXRules.length === 0) {
  console.error("No 0.x group rules found");
  process.exit(1);
}

for (const rule of zeroXRules) {
  if (rule.automerge !== false) {
    console.error("Rule " + rule.groupSlug + " does not have automerge: false");
    process.exit(1);
  }
  if (rule.matchCurrentVersion !== "/^0\\./") {
    console.error("Rule " + rule.groupSlug + " must match /^0\\./");
    process.exit(1);
  }
}

// Verify global automerge rule specifically excludes 0.x
const automergeRule = config.packageRules.find(r => r.automerge === true && r.platformAutomerge === true);
if (!automergeRule) {
  console.error("Global platform automerge rule not found");
  process.exit(1);
}
if (automergeRule.matchCurrentVersion !== "!/^0\\./") {
  console.error("Global automerge rule must restrict matchCurrentVersion to !/^0\\./");
  process.exit(1);
}

console.log("Automerge policy correctly isolates 0.x from stable groups");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Automerge policy correctly isolates" ]]
}

@test ".github/renovate.json5 configures ignorePaths containing **/.mise/locks/**" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

if (!Array.isArray(config.ignorePaths)) {
  console.error("ignorePaths is not an array");
  process.exit(1);
}

if (!config.ignorePaths.includes("**/.mise/locks/**")) {
  console.error("ignorePaths does not include **/.mise/locks/**");
  process.exit(1);
}

console.log("ignorePaths correctly includes **/.mise/locks/**");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "ignorePaths correctly includes **/.mise/locks/**" ]]
}

@test ".github/renovate.json5 configures customManager regex manager for jdx/mise" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local mise_toml="${REPO_ROOT}/mise.toml"
  local action_yml="${REPO_ROOT}/.github/actions/setup-environment/action.yml"

  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const miseManager = config.customManagers.find(m =>
  m.customType === "regex" &&
  Array.isArray(m.managerFilePatterns) &&
  m.managerFilePatterns.some(p => new RegExp(p).test("mise.toml")) &&
  m.managerFilePatterns.some(p => new RegExp(p).test(".github/actions/setup-environment/action.yml"))
);

if (!miseManager) {
  console.error("Custom manager for mise toolchain pins not found in customManagers");
  process.exit(1);
}

const matchPattern = new RegExp(miseManager.matchStrings[0]);
const miseContent = fs.readFileSync(process.argv[2], "utf8");
const actionContent = fs.readFileSync(process.argv[3], "utf8");

const matchMise = miseContent.match(matchPattern);
if (!matchMise || matchMise.groups.depName !== "jdx/mise" || !matchMise.groups.currentValue) {
  console.error("Custom manager regex failed to match mise.toml: " + JSON.stringify(matchMise ? matchMise.groups : null));
  process.exit(1);
}

const matchAction = actionContent.match(matchPattern);
if (!matchAction || matchAction.groups.depName !== "jdx/mise" || !matchAction.groups.currentValue) {
  console.error("Custom manager regex failed to match action.yml: " + JSON.stringify(matchAction ? matchAction.groups : null));
  process.exit(1);
}

if (matchMise.groups.currentValue !== matchAction.groups.currentValue) {
  console.error("Version mismatch between mise.toml (" + matchMise.groups.currentValue + ") and action.yml (" + matchAction.groups.currentValue + ")");
  process.exit(1);
}

console.log("Custom manager regex successfully matches and extracts synchronized jdx/mise version: " + matchMise.groups.currentValue);
' "$config" "$mise_toml" "$action_yml"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Custom manager regex successfully matches" ]]
}

@test ".github/renovate.json5 configures packageRule grouping jdx/mise under mise-cli" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const miseRule = config.packageRules.find(r =>
  Array.isArray(r.matchPackageNames) &&
  r.matchPackageNames.includes("jdx/mise")
);

if (!miseRule) {
  console.error("Package rule for jdx/mise not found in packageRules");
  process.exit(1);
}

if (miseRule.groupSlug !== "mise-cli") {
  console.error("Expected groupSlug to be mise-cli, got: " + miseRule.groupSlug);
  process.exit(1);
}

if (miseRule.semanticCommitScope !== "toolchain") {
  console.error("Expected semanticCommitScope to be toolchain, got: " + miseRule.semanticCommitScope);
  process.exit(1);
}

if (miseRule.automerge !== false) {
  console.error("Expected automerge to be false for jdx/mise, got: " + miseRule.automerge);
  process.exit(1);
}

console.log("Package rule for jdx/mise correctly configured with groupSlug mise-cli and automerge false");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Package rule for jdx/mise correctly configured" ]]
}

@test ".github/renovate.json5 does not configure .python-version in ignorePaths" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

if (Array.isArray(config.ignorePaths) && config.ignorePaths.includes(".python-version")) {
  console.error("ignorePaths still includes obsolete .python-version");
  process.exit(1);
}

console.log("ignorePaths does not include .python-version");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "ignorePaths does not include .python-version" ]]
}

@test ".github/renovate.json5 configures rangeStrategy bump for PEP 621 python" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const rule = config.packageRules.find(r =>
  Array.isArray(r.matchManagers) &&
  r.matchManagers.includes("pep621") &&
  Array.isArray(r.matchPackageNames) &&
  r.matchPackageNames.includes("python") &&
  r.rangeStrategy === "bump"
);

if (!rule) {
  console.error("Package rule with rangeStrategy: bump for pep621 python not found");
  process.exit(1);
}

console.log("rangeStrategy bump correctly configured for pep621 python");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "rangeStrategy bump correctly configured for pep621 python" ]]
}

@test ".github/renovate.json5 groups python runtime updates across mise and pep621" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const runtimeGroupRule = config.packageRules.find(r =>
  Array.isArray(r.matchManagers) &&
  r.matchManagers.includes("mise") &&
  r.matchManagers.includes("pep621") &&
  Array.isArray(r.matchPackageNames) &&
  ["python", "core:python"].every(pkg => r.matchPackageNames.includes(pkg)) &&
  r.groupSlug === "python-runtime"
);

if (!runtimeGroupRule) {
  console.error("Unified python runtime group rule (including core:python) not found");
  process.exit(1);
}

if (runtimeGroupRule.automerge !== false) {
  console.error("Expected automerge: false for python runtime group");
  process.exit(1);
}

console.log("Unified python runtime group correctly configured with automerge false");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Unified python runtime group correctly configured" ]]
}

@test ".github/renovate.json5 explicitly disables pyenv and nodenv managers" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

if (!config.pyenv || config.pyenv.enabled !== false) {
  console.error("pyenv manager is not disabled: " + JSON.stringify(config.pyenv));
  process.exit(1);
}

if (!config.nodenv || config.nodenv.enabled !== false) {
  console.error("nodenv manager is not disabled: " + JSON.stringify(config.nodenv));
  process.exit(1);
}

console.log("pyenv and nodenv managers are explicitly disabled");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "pyenv and nodenv managers are explicitly disabled" ]]
}

@test ".github/renovate.json5 disables automerge for mise language runtimes" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const fs = require("fs");
const content = fs.readFileSync(process.argv[1], "utf8");
const config = eval("(" + content + ")");

const runtimeRule = config.packageRules.find(r =>
  Array.isArray(r.matchManagers) &&
  r.matchManagers.includes("mise") &&
  Array.isArray(r.matchPackageNames) &&
  ["python", "core:python", "node", "core:node", "go", "core:go"].every(pkg => r.matchPackageNames.includes(pkg))
);

if (!runtimeRule) {
  console.error("Package rule for mise language runtimes (including core: prefixes) not found");
  process.exit(1);
}

if (runtimeRule.automerge !== false) {
  console.error("Expected automerge: false for language runtimes, got: " + runtimeRule.automerge);
  process.exit(1);
}

console.log("Mise language runtimes rule correctly configured with automerge false");
' "$config"

  [ "$status" -eq 0 ]
  [[ "$output" =~ "Mise language runtimes rule correctly configured" ]]
}

@test ".github/renovate.json5 sets a global minimumReleaseAge of at least 3 days" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const config = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
const m = /^(\d+) days?$/.exec(config.minimumReleaseAge || "");
if (!m || Number(m[1]) < 3) { console.error("minimumReleaseAge must be >= 3 days"); process.exit(1); }
console.log("cooldown ok");
' "$config"
  [ "$status" -eq 0 ]
}

@test ".github/renovate.json5 places every never-automerge gate after the automerge rule" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const config = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
const rules = config.packageRules;
const automergeIdx = rules.findIndex(r => r.automerge === true && r.platformAutomerge === true);
if (automergeIdx < 0) { console.error("automerge rule missing"); process.exit(1); }
const has = (r, k, v) => Array.isArray(r[k]) && r[k].includes(v);
  const gates = {
    "runtime (mise)": r => r.automerge === false && has(r, "matchManagers", "mise") && has(r, "matchPackageNames", "python"),
    "runtime (pep621)": r => r.automerge === false && has(r, "matchManagers", "pep621") && has(r, "matchPackageNames", "python"),
    "mise cli": r => r.automerge === false && has(r, "matchPackageNames", "jdx/mise"),
    "cosign binary": r => r.automerge === false && has(r, "matchPackageNames", "sigstore/cosign"),
    "agent skills": r => r.automerge === false && has(r, "matchFileNames", "skills-lock.json"),
    "security boundary": r => r.automerge === false && has(r, "matchFileNames", ".sops.yaml"),
    "major": r => r.automerge === false && has(r, "matchUpdateTypes", "major"),
  };
  for (const [name, pred] of Object.entries(gates)) {
    const last = rules.map((r, i) => pred(r) ? i : -1).filter(i => i >= 0).pop();
    if (last === undefined || last < automergeIdx) { console.error("gate not after automerge rule: " + name); process.exit(1); }
  }
  console.log("gates ordered after automerge");
' "$config"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gates ordered after automerge"* ]]
}

@test ".github/renovate.json5 configures custom regex manager and never-automerge gate for sigstore/cosign" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local defaults_yml="${REPO_ROOT}/configuration/roles/docker_compose_service/defaults/main.yml"
  run node -e '
const fs = require("fs");
const config = eval("(" + fs.readFileSync(process.argv[1], "utf8") + ")");
const mgr = (config.customManagers || []).find(m =>
  m.customType === "regex" &&
  Array.isArray(m.managerFilePatterns) &&
  m.managerFilePatterns.some(p => new RegExp(p).test("configuration/roles/docker_compose_service/defaults/main.yml"))
);
if (!mgr) { console.error("sigstore/cosign customManager missing"); process.exit(1); }
const defaultsContent = fs.readFileSync(process.argv[2], "utf8");
const m = defaultsContent.match(new RegExp(mgr.matchStrings[0]));
if (!m || m.groups.depName !== "sigstore/cosign" || m.groups.datasource !== "github-releases" || !m.groups.currentValue) {
  console.error("Failed to match defaults/main.yml: " + JSON.stringify(m ? m.groups : null));
  process.exit(1);
}
console.log("cosign customManager ok: " + m.groups.currentValue);
' "$config" "$defaults_yml"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cosign customManager ok"* ]] || false
}

@test "renovate tracks valetudo_robot pins with automerge disabled" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local defaults_yml="${REPO_ROOT}/configuration/roles/valetudo_robot/defaults/main.yml"
  run node -e '
const fs = require("fs");
const config = eval("(" + fs.readFileSync(process.argv[1], "utf8") + ")");
const path = "configuration/roles/valetudo_robot/defaults/main.yml";
const mgr = (config.customManagers || []).find(m =>
  m.customType === "regex" &&
  Array.isArray(m.managerFilePatterns) &&
  m.managerFilePatterns.some(p => new RegExp(p).test(path))
);
if (!mgr) { console.error("valetudo_robot customManager missing"); process.exit(1); }
const content = fs.readFileSync(process.argv[2], "utf8");
const found = {};
for (const ms of mgr.matchStrings) {
  for (const m of content.matchAll(new RegExp(ms, "g"))) {
    if (m.groups.datasource !== "github-releases" || !m.groups.currentValue) {
      console.error("bad match: " + JSON.stringify(m.groups)); process.exit(1);
    }
    found[m.groups.depName] = m.groups.currentValue;
  }
}
for (const dep of ["Hypfer/Valetudo", "tailscale/tailscale"]) {
  if (!found[dep]) { console.error("pin not matched: " + dep); process.exit(1); }
}
const extract = new RegExp(mgr.extractVersionTemplate || "^(?<version>.*)$");
const ver = (extract.exec("v" + found["tailscale/tailscale"]) || {}).groups;
if (!ver || ver.version !== found["tailscale/tailscale"]) {
  console.error("extractVersionTemplate must strip the leading v of tailscale tags"); process.exit(1);
}
const rules = config.packageRules;
const automergeIdx = rules.findIndex(r => r.automerge === true && r.platformAutomerge === true);
for (const dep of ["Hypfer/Valetudo", "tailscale/tailscale"]) {
  const last = rules.map((r, i) => (Array.isArray(r.matchPackageNames) && r.matchPackageNames.includes(dep)) ? i : -1)
    .filter(i => i >= 0).pop();
  if (last === undefined || rules[last].automerge !== false || last < automergeIdx) {
    console.error("never-automerge gate missing or before the automerge rule: " + dep); process.exit(1);
  }
  // The tailscale/tailscale name also matches the OpenTofu provider, so the gate is file-scoped.
  if (!Array.isArray(rules[last].matchFileNames) || !rules[last].matchFileNames.includes(path)) {
    console.error("never-automerge gate must be constrained to the valetudo_robot defaults file: " + dep); process.exit(1);
  }
}
console.log("valetudo_robot pins tracked: " + Object.keys(found).sort().join(","));
' "$config" "$defaults_yml"
  [ "$status" -eq 0 ]
  [[ "$output" == *"valetudo_robot pins tracked: Hypfer/Valetudo,tailscale/tailscale"* ]] || false
}

@test ".github/renovate.json5 disables the terraform required_version depType" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const config = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
const ok = config.packageRules.some(r => r.enabled === false &&
  (r.matchManagers || []).includes("terraform") && (r.matchDepTypes || []).includes("required_version"));
if (!ok) { console.error("required_version not disabled"); process.exit(1); }
console.log("required_version disabled");
' "$config"
  [ "$status" -eq 0 ]
}

@test ".github/renovate.json5 sets strict internal checks and never automerges security updates" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const config = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
if (config.internalChecksFilter !== "strict") { console.error("internalChecksFilter must be strict"); process.exit(1); }
const v = config.vulnerabilityAlerts || {};
if (v.automerge !== false) { console.error("vulnerabilityAlerts.automerge must be false"); process.exit(1); }
if (v.minimumReleaseAge !== undefined && v.minimumReleaseAge !== null) { console.error("security updates must bypass the age gate"); process.exit(1); }
console.log("security gates ok");
' "$config"
  [ "$status" -eq 0 ]
  [[ "$output" == *"security gates ok"* ]] || false
}

@test ".github/renovate.json5 customManagers track digest-pinned KICS in scripts/run-kics.sh and npx pins" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local kics_script="${REPO_ROOT}/scripts/run-kics.sh"
  local mise_toml="${REPO_ROOT}/mise.toml"
  local bats_file="${REPO_ROOT}/tests/scripts/renovate-config.bats"

  run node -e '
const fs = require("fs");
const config = eval("(" + fs.readFileSync(process.argv[1], "utf8") + ")");

const scriptMgr = config.customManagers.find(m =>
  Array.isArray(m.managerFilePatterns) &&
  m.managerFilePatterns.some(p => p.includes("scripts"))
);
if (!scriptMgr) { console.error("scripts/*.sh customManager missing"); process.exit(1); }
const scriptRe = new RegExp(scriptMgr.matchStrings[0]);
const kicsMatch = fs.readFileSync(process.argv[2], "utf8").match(scriptRe);
if (!kicsMatch || kicsMatch.groups.depName !== "checkmarx/kics" || !kicsMatch.groups.currentDigest || !kicsMatch.groups.currentDigest.startsWith("sha256:")) {
  console.error("Failed to match digest-pinned checkmarx/kics in run-kics.sh");
  process.exit(1);
}

const npxMgr = config.customManagers.find(m =>
  Array.isArray(m.matchStrings) && m.matchStrings[0].includes("npx")
);
if (!npxMgr) { console.error("npx customManager missing"); process.exit(1); }
const npxRe = new RegExp(npxMgr.matchStrings[0]);
const skillsMatch = fs.readFileSync(process.argv[3], "utf8").match(npxRe);
if (!skillsMatch || skillsMatch.groups.depName !== "skills") {
  console.error("Failed to match npx skills pin in mise.toml");
  process.exit(1);
}
const renovateMatch = fs.readFileSync(process.argv[4], "utf8").match(npxRe);
if (!renovateMatch || renovateMatch.groups.depName !== "renovate") {
  console.error("Failed to match npx renovate pin in renovate-config.bats");
  process.exit(1);
}

const hasTofuMgr = config.customManagers.some(m =>
  Array.isArray(m.managerFilePatterns) && m.managerFilePatterns.some(p => p.includes("opentofu\\.tofu"))
);
const hasMoleculeMgr = config.customManagers.some(m =>
  Array.isArray(m.managerFilePatterns) && m.managerFilePatterns.some(p => p.includes("molecule"))
);
if (!hasTofuMgr || !hasMoleculeMgr) {
  console.error("Missing opentofu.tofu or molecule.yml customManager");
  process.exit(1);
}

const miseLockRule = config.packageRules.find(r =>
  Array.isArray(r.matchManagers) && r.matchManagers.includes("mise") &&
  Array.isArray(r.matchUpdateTypes) && r.matchUpdateTypes.includes("lockFileMaintenance") &&
  r.enabled === false
);
if (!miseLockRule) {
  console.error("Missing packageRule disabling lockFileMaintenance for mise manager");
  process.exit(1);
}

console.log("customManagers and mise lockFileMaintenance ok");
' "$config" "$kics_script" "$mise_toml" "$bats_file"
  [ "$status" -eq 0 ]
  [[ "$output" == *"customManagers and mise lockFileMaintenance ok"* ]] || false
}

@test ".github/renovate.json5 enables dependencyDashboard and repository module enables Issues while disabling Dependabot security update PRs (R2-REN-05)" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local repo_tf="${REPO_ROOT}/infrastructure/github/modules/repository/main.tf"

  run node -e '
const fs = require("fs");
const config = eval("(" + fs.readFileSync(process.argv[1], "utf8") + ")");
if (config.dependencyDashboard !== true) {
  console.error("dependencyDashboard must be true");
  process.exit(1);
}
console.log("dependencyDashboard enabled");
' "$config"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dependencyDashboard enabled"* ]] || false

  run grep -E '^[[:space:]]*has_issues[[:space:]]*=[[:space:]]*true' "$repo_tf"
  [ "$status" -eq 0 ]

  run grep -E 'resource "github_repository_vulnerability_alerts" "repo"' "$repo_tf"
  [ "$status" -eq 0 ]

  run awk '
    /resource "github_repository_dependabot_security_updates" "repo"/ { in_block=1 }
    in_block && /enabled[[:space:]]*=[[:space:]]*false/ { found=1 }
    in_block && /^}/ { in_block=0 }
    END { exit(found ? 0 : 1) }
  ' "$repo_tf"
  [ "$status" -eq 0 ]
}

@test "the opentofu custom manager matches versions.tf and opentofu.tofu" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local oci_tofu="${REPO_ROOT}/infrastructure/oci/opentofu.tofu"
  local oci_versions="${REPO_ROOT}/infrastructure/oci/versions.tf"

  run node -e '
const fs = require("fs");
const cfg = eval("(" + fs.readFileSync(process.argv[1], "utf8") + ")");
const mgr = cfg.customManagers.find(m =>
  (m.depNameTemplate || "").includes("opentofu/opentofu")
);
if (!mgr) {
  console.error("missing opentofu customManager");
  process.exit(1);
}
const pats = mgr.managerFilePatterns || [];
const matchesFile = (filePath) => pats.some(p => new RegExp(p.replace(/^\/|\/$/g, "")).test(filePath));
const hasTofu = matchesFile("infrastructure/oci/opentofu.tofu");
const hasVersions = matchesFile("infrastructure/oci/versions.tf") &&
  matchesFile("infrastructure/github/modules/repository/versions.tf");
if (!hasTofu || !hasVersions) {
  console.error("managerFilePatterns must match both opentofu.tofu and versions.tf, got: " + JSON.stringify(pats));
  process.exit(1);
}
const re = new RegExp(mgr.matchStrings[0]);
const mTofu = fs.readFileSync(process.argv[2], "utf8").match(re);
const mVers = fs.readFileSync(process.argv[3], "utf8").match(re);
if (!mTofu || !mTofu.groups.currentValue || !mVers || !mVers.groups.currentValue) {
  console.error("matchStrings[0] failed to extract currentValue from opentofu.tofu or versions.tf");
  process.exit(1);
}
console.log("opentofu customManager matches both opentofu.tofu and versions.tf: " + mVers.groups.currentValue);
' "$config" "$oci_tofu" "$oci_versions"
  [ "$status" -eq 0 ]
  [[ "$output" == *"opentofu customManager matches both opentofu.tofu and versions.tf"* ]] || false
}

@test "OpenTofu core deps share one group placed after mise toolchain and before the gates" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  run node -e '
const cfg = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
const rules = cfg.packageRules;
const idx = rules.findIndex(r => r.groupName === "opentofu core" && r.groupSlug === "opentofu-core");
const miseIdxs = rules.map((r, i) => r.groupName === "mise toolchain" ? i : -1).filter(i => i >= 0);
const lastMiseIdx = miseIdxs.length > 0 ? miseIdxs[miseIdxs.length - 1] : -1;
const automergeIdx = rules.findIndex(r => r.automerge === true && r.platformAutomerge === true);
const gateIdx = rules.findIndex((r, i) => i > automergeIdx && r.automerge === false);
if (idx < 0) {
  console.error("missing opentofu core group rule");
  process.exit(1);
}
if (!(idx > lastMiseIdx && idx < automergeIdx && idx < gateIdx)) {
  console.error(`bad rule order: idx=${idx} lastMise=${lastMiseIdx} automerge=${automergeIdx} gate=${gateIdx}`);
  process.exit(1);
}
const names = rules[idx].matchDepNames || rules[idx].matchPackageNames || [];
if (!names.includes("opentofu/opentofu") || !names.includes("aqua:opentofu/opentofu")) {
  console.error("rule must match both opentofu/opentofu and aqua:opentofu/opentofu, got: " + JSON.stringify(names));
  process.exit(1);
}
console.log("opentofu core group rule ordered and configured properly");
' "$config"
  [ "$status" -eq 0 ]
  [[ "$output" == *"opentofu core group rule ordered and configured properly"* ]] || false
}


@test "owner-reviewed GitHub Actions files get their own group after the generic rules, matching CODEOWNERS (design 4.7)" {
  local config="${REPO_ROOT}/.github/renovate.json5"
  local expected
  # Ops-bound CODEOWNERS entries under .github/ (workflow files and the setup action directory),
  # as Renovate globs relative to the repository root.
  expected="$(grep -E '^/\.github/(workflows|actions)/' "${REPO_ROOT}/.github/CODEOWNERS" | awk '{print $1}' | sed -E 's#^/##; s#/$#/**#' | sort | paste -sd, -)"
  [ -n "$expected" ]
  run node -e '
const cfg = eval("(" + require("fs").readFileSync(process.argv[1], "utf8") + ")");
const rules = cfg.packageRules;
const idx = rules.findIndex(r => r.groupSlug === "github-actions-owned");
const stableIdx = rules.findIndex(r => r.groupSlug === "github-actions-deps");
const zeroIdx = rules.findIndex(r => r.groupSlug === "github-actions-deps-0x");
const automergeIdx = rules.findIndex(r => r.automerge === true && r.platformAutomerge === true);
if (idx < 0) { console.error("missing github-actions-owned rule"); process.exit(1); }
if (!rules.some((r, i) => i > automergeIdx && r.matchManagers?.length === 1 &&
  r.matchManagers[0] === "github-actions" && r.automerge === false &&
  Object.keys(r).filter(key => key.startsWith("match")).join() === "matchManagers")) {
  console.error("all GitHub Actions updates must wait for review because they can change the owned lockfile");
  process.exit(1);
}
if (!(idx > stableIdx && idx > zeroIdx && stableIdx >= 0 && zeroIdx >= 0)) {
  console.error(`owned rule must follow the generic github-actions rules: idx=${idx} stable=${stableIdx} zero=${zeroIdx}`);
  process.exit(1);
}
const r = rules[idx];
if (JSON.stringify(r.matchManagers) !== JSON.stringify(["github-actions"])) {
  console.error("matchManagers must be [github-actions], got " + JSON.stringify(r.matchManagers));
  process.exit(1);
}
if (r.groupName !== "github actions (owner-reviewed files)") {
  console.error("unexpected groupName: " + r.groupName);
  process.exit(1);
}
const expected = process.argv[2];
const actual = [...r.matchFileNames].sort().join(",");
if (actual !== expected) {
  console.error("matchFileNames " + actual + " must equal CODEOWNERS ops-bound paths " + expected);
  process.exit(1);
}
for (const f of r.matchFileNames) {
  if (/mise\.(toml|lock)|renovate\.json5|ci\.yml|codeql\.yml|drift/.test(f)) {
    console.error("owned rule must not cover unowned file: " + f);
    process.exit(1);
  }
}
console.log("owned github-actions rule ordered at " + idx + " (automerge rule at " + automergeIdx + ")");
' "$config" "$expected"
  [ "$status" -eq 0 ]
  [[ "$output" == *"owned github-actions rule ordered"* ]] || false
}
