#!/usr/bin/env bats

load helpers

setup() {
  fake_home
  export DOTFILES_DENYLIST="$HOME/denylist.txt"
  fixture="$BATS_TEST_TMPDIR/fixture"
  skill="$fixture/agents/skills/vendor"
  mkdir -p "$fixture/scripts" "$skill"
  cp "$REPO_ROOT/scripts/check-secrets.sh" "$fixture/scripts/"
  credit='Copyright Example Contributor <contributor@'vendor.invalid'>'
}

@test "vendored LICENSE and NOTICE allow upstream attribution" {
  touch "$skill/PROVENANCE.md"
  printf '%s\n' "$credit" > "$skill/LICENSE"
  printf '%s\n' "$credit" > "$skill/NOTICE"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 0 ]
}

@test "the same email fails outside a vendored LICENSE or NOTICE" {
  touch "$skill/PROVENANCE.md"
  mkdir -p "$skill/references"
  printf '%s\n' "$credit" > "$skill/LICENSE"
  printf '%s\n' "$credit" > "$skill/SKILL.md"
  printf '%s\n' "$credit" > "$skill/references/LICENSE"
  printf '%s\n' "$credit" > "$fixture/LICENSE"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *'vendor/SKILL.md:1: email address'* ]] || false
  [[ "$output" == *'vendor/references/LICENSE:1: email address'* ]] || false
  [[ $'\n'"$output" == *$'\nLICENSE:1: email address'* ]] || false
  [[ "$output" != *'vendor/LICENSE:1:'* ]] || false
}

@test "LICENSE requires a provenance file" {
  printf '%s\n' "$credit" > "$skill/LICENSE"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *'vendor/LICENSE:1: email address'* ]] || false
}

@test "vendored LICENSE still rejects other secret patterns" {
  touch "$skill/PROVENANCE.md"
  printf '%s%s\n' '-----BEGIN ' 'PRIVATE KEY-----' > "$skill/LICENSE"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *'vendor/LICENSE:1: private key header'* ]] || false
}

@test "the private denylist covers vendored LICENSE and NOTICE" {
  touch "$skill/PROVENANCE.md"
  printf '%s\n' "$credit" >"$skill/LICENSE"
  printf '%s\n' "$credit" >"$skill/NOTICE"
  printf '%s\n' 'Example Contributor' >"$DOTFILES_DENYLIST"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 1 ]
  [[ $output == *'LICENSE:1: matches an entry'*'NOTICE:1: matches an entry'* ]] || false
}

@test "agents/skills holds exactly the Step 7 vendored set" {
  want=$(cat <<'EOF'
astral-ruff
astral-ty
astral-uv
aws-ai-ml
aws-amplify
aws-app-monetization
aws-auth
aws-billing-and-cost-management
aws-cdk
aws-cdk-blocks
aws-cloudformation
aws-compute
aws-containers
aws-database
aws-deployment
aws-iam
aws-investigation
aws-messaging-and-streaming
aws-networking
aws-observability
aws-sdk-js-v3-usage
aws-sdk-python-usage
aws-sdk-swift-usage
aws-security
aws-serverless
aws-storage
aws-well-architected-review
babysit-prs
backend-development-api-design-principles
backend-development-architecture-patterns
backend-development-cqrs-implementation
backend-development-event-store-design
backend-development-microservices-patterns
backend-development-projection-patterns
backend-development-saga-orchestration
backend-development-temporal-python-testing
backend-development-workflow-orchestration-patterns
beautiful-rust-review
beautiful-typescript
frontend-design
helm-gitops
keeler-gherkin-specs
keeler-property-testing
kubernetes-skill
node
open-code-review
property-based-testing
refactor-module
review-prs
rust-async-patterns
rust-best-practices
security-audit
shipwright
terraform-skill
terraform-style-guide
terraform-test
tob-rust-review
ui-ux-pro-max
vercel-react-best-practices
visual-pr
web-design-guidelines
webapp-testing
EOF
)
  got=$(cd "$REPO_ROOT/agents/skills" && for d in */; do echo "${d%/}"; done | LC_ALL=C sort)
  diff <(echo "$want") <(echo "$got")
  diff <(echo "$want") <(grep -v '^#' "$REPO_ROOT/agents/skill-inventory.txt")
}

@test "every agents/skills folder has a PROVENANCE.md with a commit or a tree hash" {
  for dir in "$REPO_ROOT"/agents/skills/*/; do
    prov=$dir/PROVENANCE.md
    [ -f "$prov" ] || { echo "no PROVENANCE.md: $dir"; return 1; }
    grep -qE '(^|[^0-9a-f])[0-9a-f]{40}([^0-9a-f]|$)|^tree-sha256: [0-9a-f]{64}$' "$prov" ||
      { echo "no commit or tree hash: $prov"; return 1; }
  done
}

@test "a tree-sha256 PROVENANCE.md spells out the command that reproduces it" {
  cmd='`find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256`'
  for prov in "$REPO_ROOT"/agents/skills/*/PROVENANCE.md; do
    grep -q '^tree-sha256: ' "$prov" || continue
    grep -qF "$cmd" "$prov" || { echo "no hash command: $prov"; return 1; }
  done
}

@test "a pinned tree hash matches the vendored files" {
  n=0
  for dir in "$REPO_ROOT"/agents/skills/*/; do
    want=$(sed -n 's/^tree-sha256: //p' "$dir/PROVENANCE.md")
    [ -n "$want" ] || continue
    n=$((n + 1))
    got=$(cd "$dir" && find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z |
      xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
    [ "$got" = "$want" ] || { echo "tree hash mismatch: $dir"; return 1; }
  done
  [ "$n" -ge 1 ]
}

@test "each skill's frontmatter name matches its folder" {
  for dir in "$REPO_ROOT"/agents/skills/*/; do
    name=$(basename "$dir")
    got=$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^name:/ { sub(/^name:[ \t]*/, ""); gsub(/"/, ""); print; exit }' "$dir/SKILL.md")
    [ "$got" = "$name" ] || { echo "$dir: name '$got'"; return 1; }
  done
}

@test "a claude: plugin line names a plugin that agents/surface.json keeps enabled" {
  n=0
  while IFS= read -r id; do
    n=$((n + 1))
    jq -e --arg id "$id" '((.uninstall_plugins + .rollout_uninstall_plugins) | index($id)) == null and (.keep_enabled | index($id)) != null' \
      "$REPO_ROOT/agents/surface.json" >/dev/null ||
      { echo "plugin $id is uninstalled or not in keep_enabled but marked claude: plugin"; return 1; }
  done < <(sed -n 's/^claude: plugin //p' "$REPO_ROOT"/agents/skills/*/PROVENANCE.md | sort -u)
  [ "$n" -eq 5 ]
  grep -qx 'claude: plugin frontend-design@claude-plugins-official' "$REPO_ROOT/agents/skills/frontend-design/PROVENANCE.md"
}

@test "agents/surface.json never deletes a vendored skill" {
  for dir in "$REPO_ROOT"/agents/skills/*/; do
    name=$(basename "$dir")
    jq -e --arg n "$name" '[.delete_skills[][]] | index($n) == null' "$REPO_ROOT/agents/surface.json" >/dev/null ||
      { echo "surface.json deletes vendored $name"; return 1; }
  done
}

@test "the AWS installer metadata is ignored so it never lands in a vendored folder" {
  cd "$REPO_ROOT"
  git check-ignore -q agents/skills/aws-iam/.aws-skill-metadata
}

@test "placeholder home paths and the example address pass only in a provenanced aws skill" {
  aws="$fixture/agents/skills/aws-demo"
  mkdir -p "$aws"
  touch "$aws/PROVENANCE.md" "$skill/PROVENANCE.md"
  addr='attacker@example.com.''evil.net'
  h='/ho''me'
  printf 'cd %s/user/work\n%s\n' "$h" "$addr" > "$aws/SKILL.md"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 0 ]
  printf 'cd %s/user/work\n%s\n' "$h" "$addr" > "$skill/SKILL.md"
  printf 'cd %s/alice/work\n' "$h" > "$aws/notes.md"
  rm "$skill/PROVENANCE.md"
  run "$fixture/scripts/check-secrets.sh"
  [ "$status" -eq 1 ]
  [[ $output == *'vendor/SKILL.md:1: absolute home path'* ]] || false
  [[ $output == *'vendor/SKILL.md:2: email address'* ]] || false
  [[ $output == *'aws-demo/notes.md:1: absolute home path'* ]] || false
  [[ $output != *'aws-demo/SKILL.md'* ]] || false
}

@test "gitleaks allows each vendored placeholder only in the exact file that carries it" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  for src in agents/skills/aws-iam/references/aws-iam-policy-generation.md \
    agents/skills/aws-amplify/references/access-control.md \
    agents/skills/aws-amplify/references/backend-local-dev-server.md \
    agents/skills/aws-observability/references/cloudwatch-omni/context-graph.md; do
    repo="$BATS_TEST_TMPDIR/gl-${src//\//_}"
    mkdir -p "$repo/$(dirname "$src")" "$repo/agents/skills/aws-demo"
    cp "$REPO_ROOT/$src" "$repo/$src"
    cd "$repo"
    run gitleaks dir . --config "$REPO_ROOT/.gitleaks.toml" --no-banner
    [ "$status" -eq 0 ] || { echo "flagged in place: $src"; return 1; }
    cp "$REPO_ROOT/$src" "$repo/agents/skills/aws-demo/SKILL.md"
    run gitleaks dir . --config "$REPO_ROOT/.gitleaks.toml" --no-banner
    [ "$status" -ne 0 ] || { echo "allowed outside its file: $src"; return 1; }
  done
}
