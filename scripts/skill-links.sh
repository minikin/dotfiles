#!/usr/bin/env bash
# skill-links.sh [repo]: print "src<TAB>dest" for every skill link install.sh makes, src relative
# to the repo and dest under $HOME. Each folder in agents/skills/ goes to ~/.agents/skills (agy,
# Kimi Code, Grok, the T3 Cursor worker), ~/.claude/skills and ~/.codex/skills. A folder whose
# PROVENANCE.md has a `claude: plugin <id>` line skips ~/.claude/skills: Claude loads that skill
# from the plugin, and a second copy would load twice.
set -euo pipefail

repo=${1:-$(cd "$(dirname "$0")/.." && pwd)}
for dir in "$repo"/agents/skills/*/; do
  name=$(basename "$dir")
  src=agents/skills/$name
  printf '%s\t%s\n' "$src" "$HOME/.agents/skills/$name"
  if ! grep -q '^claude: plugin ' "$dir/PROVENANCE.md" 2>/dev/null; then
    printf '%s\t%s\n' "$src" "$HOME/.claude/skills/$name"
  fi
  printf '%s\t%s\n' "$src" "$HOME/.codex/skills/$name"
done
