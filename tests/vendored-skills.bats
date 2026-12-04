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
