#!/usr/bin/env bats
# just drift: read-only comparison of the live files install.sh links with the repo copy.

load helpers

setup() {
  fake_home
  command -v just >/dev/null || skip "just not installed"
  copy_repo
  OTHER="$BATS_TEST_TMPDIR/old-checkout"
  mkdir -p "$OTHER/zsh" "$HOME/.config/zsh" "$HOME/.config/jj"
  cp "$DOTFILES/zsh/jj.zsh" "$OTHER/zsh/jj.zsh"

  ln -s "$DOTFILES/zsh/zshrc" "$HOME/.zshrc"
  ln -s "$OTHER/zsh/jj.zsh" "$HOME/.config/zsh/jj.zsh"
  cp "$DOTFILES/zsh/sign.zsh" "$HOME/.config/zsh/sign.zsh"
  printf 'edited\n' > "$HOME/.config/zsh/infra.zsh"
  ln -s "$BATS_TEST_TMPDIR/nowhere/navi.zsh" "$HOME/.config/zsh/navi.zsh"
}

drift() {
  run just --justfile "$DOTFILES/justfile" --working-directory "$DOTFILES" drift
}

line_for() { grep -E " $1( |$)" <<<"$output"; }

@test "drift: a link into the checkout is linked" {
  drift
  [ "$status" -eq 0 ]
  [[ $(line_for '~/.zshrc') == "linked "* ]] || false
}

@test "drift: a link into another clone with identical content is elsewhere, with its target" {
  drift
  [ "$status" -eq 0 ]
  echo "output: $output"
  [ "$(line_for '~/.config/zsh/jj.zsh')" = "elsewhere    ~/.config/zsh/jj.zsh -> $OTHER/zsh/jj.zsh" ]
}

@test "drift: a dangling link is elsewhere, not missing" {
  drift
  [ "$status" -eq 0 ]
  [ "$(line_for '~/.config/zsh/navi.zsh')" = "elsewhere    ~/.config/zsh/navi.zsh -> $BATS_TEST_TMPDIR/nowhere/navi.zsh" ]
}

@test "drift: a regular file is same (copy), DIFFERS or missing" {
  drift
  [ "$status" -eq 0 ]
  [[ $(line_for '~/.config/zsh/sign.zsh') == "same (copy) "* ]] || false
  [[ $(line_for '~/.config/zsh/infra.zsh') == "DIFFERS "* ]] || false
  [[ $(line_for '~/.config/jj/config.toml') == "missing "* ]] || false
}

@test "drift: changes nothing in HOME" {
  before=$(cd "$HOME" && find . -exec ls -ld {} + | sort)
  drift
  [ "$status" -eq 0 ]
  [ "$(cd "$HOME" && find . -exec ls -ld {} + | sort)" = "$before" ]
}

@test "drift: agy's rex-orchestrator skill is checked against the source of Claude's" {
  mkdir -p "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" "$HOME/.claude/skills" "$HOME/.gemini/config/skills"
  ln -s "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" "$HOME/.claude/skills/rex-orchestrator"
  drift
  [[ $(line_for '~/.gemini/config/skills/rex-orchestrator') == "missing "* ]] || false
  ln -s "$(cd "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" && pwd -P)" "$HOME/.gemini/config/skills/rex-orchestrator"
  drift
  [[ $(line_for '~/.gemini/config/skills/rex-orchestrator') == "linked "* ]] || false
}

@test "drift: no Claude rex-orchestrator skill, no line for agy's" {
  drift
  [ "$status" -eq 0 ]
  [[ $output != *rex-orchestrator* ]] || false
}

@test "drift: lists the skill links from scripts/skill-links.sh" {
  mkdir -p "$HOME/.codex/skills"
  ln -s "$DOTFILES/agents/skills/astral-uv" "$HOME/.codex/skills/astral-uv"
  drift
  [ "$status" -eq 0 ]
  [[ $(line_for '~/.codex/skills/astral-uv') == "linked "* ]] || false
  [[ $(line_for '~/.agents/skills/astral-uv') == "missing "* ]] || false
  [ -z "$(line_for '~/.claude/skills/tob-rust-review')" ]
}
