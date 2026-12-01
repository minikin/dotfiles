#!/usr/bin/env bats
# agents/skills/review-prs: unit tests, installer links, and prose/launch checks.

load helpers

setup() {
  fake_home
}

@test "review-prs: python unit suite passes" {
  run python3 -B -I "$REPO_ROOT/tests/review_pr_test.py" -v
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "review-prs: install.sh links skill directory and executable helper for agy, Claude and Codex" {
  copy_repo
  run_install
  [ "$status" -eq 0 ]
  for dest in "$HOME/.agents/skills/review-prs" "$HOME/.claude/skills/review-prs" "$HOME/.codex/skills/review-prs"; do
    [[ -L $dest ]] || false
    [[ $dest/SKILL.md -ef $DOTFILES/agents/skills/review-prs/SKILL.md ]] || false
    [[ -x $dest/scripts/review_pr.py ]] || false
  done
  run "$HOME/.agents/skills/review-prs/scripts/review_pr.py" --help
  [ "$status" -eq 0 ]
}

@test "review-prs: SKILL.md keeps required sections, passes check-prose.sh and has no unprefixed codex launches" {
  local skill=$REPO_ROOT/agents/skills/review-prs/SKILL.md
  for heading in \
    "## 0. No-Noise and Approval Rules" \
    "## 1. " \
    "## 2. " \
    "## 3. " \
    "## 4. " \
    "## 5. " \
    "## 6. " \
    "## 7. " \
    "## 8. "; do
    grep -qF "$heading" "$skill" || { echo "missing heading: $heading"; return 1; }
  done
  run "$REPO_ROOT/scripts/check-prose.sh" "$skill"
  echo "$output"
  [ "$status" -eq 0 ]
  local vars prefix
  vars=$(sed -n 's/^typeset -ga CODEX_VARS=(\(.*\))$/\1/p' "$REPO_ROOT/agy/guard-agents.zsh")
  prefix="env -u ${vars// / -u }"
  run python3 -B -I "$REPO_ROOT/tests/codex_launches.py" "$prefix" "$skill"
  echo "$output"
  [ "$status" -eq 0 ]
}
