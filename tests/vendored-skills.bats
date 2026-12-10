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

@test "every agents/skills folder has a PROVENANCE.md with a commit or a tree hash" {
  n=0
  for dir in "$REPO_ROOT"/agents/skills/*/; do
    n=$((n + 1))
    prov=$dir/PROVENANCE.md
    [ -f "$prov" ] || { echo "no PROVENANCE.md: $dir"; return 1; }
    grep -qE '(^|[^0-9a-f])[0-9a-f]{40}([^0-9a-f]|$)|^tree-sha256: [0-9a-f]{64}$' "$prov" ||
      { echo "no commit or tree hash: $prov"; return 1; }
  done
  [ "$n" -ge 50 ]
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

@test "a claude: plugin line names a plugin that agents/surface.json keeps enabled or installed" {
  while IFS= read -r id; do
    jq -e --arg id "$id" '(.uninstall_plugins | index($id)) == null' "$REPO_ROOT/agents/surface.json" >/dev/null ||
      { echo "plugin $id is uninstalled but marked claude: plugin"; return 1; }
  done < <(sed -n 's/^claude: plugin //p' "$REPO_ROOT"/agents/skills/*/PROVENANCE.md | sort -u)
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

@test "gitleaks allows the aws placeholders only under agents/skills/aws-*" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  repo="$BATS_TEST_TMPDIR/gl"
  h='/ho''me'
  mkdir -p "$repo/agents/skills/aws-demo" "$repo/docs"
  printf 'cd %s/user/work\n' "$h" > "$repo/agents/skills/aws-demo/SKILL.md"
  cd "$repo"
  run gitleaks dir . --config "$REPO_ROOT/.gitleaks.toml" --no-banner
  [ "$status" -eq 0 ]
  printf 'cd %s/user/work\n' "$h" > "$repo/docs/notes.md"
  run gitleaks dir . --config "$REPO_ROOT/.gitleaks.toml" --no-banner
  [ "$status" -ne 0 ]
}
