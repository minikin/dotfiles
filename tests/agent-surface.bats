#!/usr/bin/env bats

load helpers

setup() {
  fake_home
  export SCRIPT="$REPO_ROOT/scripts/sync-agent-surface.py"
}

seed() {
  mkdir -p "$HOME/.claude/skills/aws-iam" "$HOME/.claude/skills/aws-amplify" \
    "$HOME/.claude/skills/ocr-document-processing-skill" "$HOME/.claude/skills/rex" \
    "$HOME/.claude/skills/pdf" "$HOME/.claude/skills/synced/pack/pdf" \
    "$HOME/.claude/skills/show-me" "$HOME/.agents/skills/pufferlib" \
    "$HOME/.claude/plugins/cache/wondelai-skills/systems-architecture/1.0" \
    "$HOME/.claude/plugins/cache/beautiful-rust/beautiful-rust/1.6.0" \
    "$HOME/.claude/plugins" "$HOME/.codex" \
    "$HOME/.gemini/antigravity-cli/mcp/warp-factory"
  ln -s "$HOME/.claude/skills/rex" "$HOME/.claude/skills/team-topologies"
  printf 'keep\n' >"$HOME/.claude/skills/synced/pack/pdf/SKILL.md"
  printf '{}\n' >"$HOME/.gemini/antigravity-cli/mcp/warp-factory/config.json"
  cat >"$HOME/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "systems-architecture@wondelai-skills": true,
    "design@synced": false,
    "rust-review@trailofbits": true,
    "beautiful-rust@beautiful-rust": true,
    "human-writing@minikin-skills": true
  },
  "mcpServers": {
    "memory": {"command": "npx"},
    "aws-mcp": {"command": "uvx"}
  }
}
EOF
  cat >"$HOME/.claude/plugins/installed_plugins.json" <<'EOF'
{
  "version": 2,
  "plugins": {
    "systems-architecture@wondelai-skills": [{"scope": "user"}],
    "design@synced": [{"scope": "user"}],
    "rust-review@trailofbits": [{"scope": "user"}],
    "property-based-testing@trailofbits": [{"scope": "user"}],
    "beautiful-rust@beautiful-rust": [{"scope": "user"}]
  }
}
EOF
  cat >"$HOME/.claude.json" <<'EOF'
{
  "mcpServers": {
    "memory": {"command": "npx"},
    "aws-mcp": {"command": "uvx"}
  }
}
EOF
  cat >"$HOME/.codex/config.toml" <<'EOF'
[mcp_servers.memory]
command = "npx"

[mcp_servers.aws-mcp]
command = "uvx"

[plugins."warp@codex-warp"]
enabled = true

[plugins."rust-review@trailofbits"]
enabled = true

[mcp_servers.superlogical]
command = ""

[mcp_servers.superlogical.env]
FOO = "1"
EOF
}

@test "op host keeps five aws skills, rex, links, and synced copies" {
  seed
  export DOTFILES_SURFACE_HOST=op
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.claude/skills/aws-iam" ]
  [ -d "$HOME/.claude/skills/rex" ]
  [ -d "$HOME/.claude/skills/show-me" ]
  [ -L "$HOME/.claude/skills/team-topologies" ]
  [ -f "$HOME/.claude/skills/synced/pack/pdf/SKILL.md" ]
  [ ! -e "$HOME/.claude/skills/aws-amplify" ]
  [ ! -e "$HOME/.claude/skills/ocr-document-processing-skill" ]
  [ ! -e "$HOME/.claude/skills/pdf" ]
  [ ! -e "$HOME/.claude/plugins/cache/wondelai-skills/systems-architecture" ]
  [ ! -e "$HOME/.gemini/antigravity-cli/mcp/warp-factory" ]
  python3 - "$HOME/.claude/settings.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert "systems-architecture@wondelai-skills" not in data["enabledPlugins"]
assert data["enabledPlugins"]["design@synced"] is False
assert data["enabledPlugins"]["apollo-skills@synced"] is False
assert data["enabledPlugins"]["rust-review@trailofbits"] is True
assert "memory" not in data["mcpServers"]
assert "aws-mcp" in data["mcpServers"]
PY
  python3 - "$HOME/.claude.json" "$HOME/.claude/plugins/installed_plugins.json" "$HOME/.codex/config.toml" <<'PY'
import json, sys
claude, installed, toml = sys.argv[1:]
assert "memory" not in json.load(open(claude))["mcpServers"]
assert "aws-mcp" in json.load(open(claude))["mcpServers"]
plugins = json.load(open(installed))["plugins"]
assert "systems-architecture@wondelai-skills" not in plugins
assert "design@synced" in plugins
assert "rust-review@trailofbits" in plugins
text = open(toml).read()
assert '[plugins."warp@codex-warp"]' not in text
assert '[plugins."rust-review@trailofbits"]' in text
assert "[mcp_servers.memory]" not in text
assert "[mcp_servers.superlogical]" not in text
assert "[mcp_servers.aws-mcp]" in text
PY
}

@test "dry run writes nothing" {
  seed
  export DOTFILES_SURFACE_HOST=op
  run python3 "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [ -d "$HOME/.claude/skills/aws-amplify" ]
  [ -d "$HOME/.gemini/antigravity-cli/mcp/warp-factory" ]
  [[ $output == *"would delete"* ]] || false
}

@test "dev without the rl checkout drops rex and the rl skills" {
  seed
  export DOTFILES_SURFACE_HOST=dev
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills/rex" ]
  [ ! -e "$HOME/.claude/skills/aws-iam" ]
  [ ! -e "$HOME/.agents/skills/pufferlib" ]
  [ ! -e "$HOME/.claude/skills/show-me" ]
}

@test "dev with the rl checkout keeps the rl skills" {
  seed
  mkdir -p "$HOME/src/m1-game-rl"
  export DOTFILES_SURFACE_HOST=dev
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.agents/skills/pufferlib" ]
  [ ! -e "$HOME/.claude/skills/rex" ]
}

@test "older mac keeps mac skills and drops the op-only aws set" {
  seed
  mkdir -p "$HOME/.claude/skills/rust-async-patterns"
  export DOTFILES_SURFACE_HOST=older
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.claude/skills/show-me" ]
  [ -d "$HOME/.claude/skills/rust-async-patterns" ]
  [ -d "$HOME/.claude/skills/rex" ]
  [ ! -e "$HOME/.claude/skills/aws-iam" ]
}

@test "a default sync keeps the vendored plugins installed until the rollout step" {
  seed
  export DOTFILES_SURFACE_HOST=dev
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$HOME/.claude/plugins/cache/beautiful-rust/beautiful-rust/1.6.0" ]
  jq -e '.plugins["beautiful-rust@beautiful-rust"]' "$HOME/.claude/plugins/installed_plugins.json" >/dev/null
  jq -e '.enabledPlugins["beautiful-rust@beautiful-rust"] == true' "$HOME/.claude/settings.json" >/dev/null
}

@test "install.sh runs the surface sync without --rollout" {
  grep -q 'sync-agent-surface.py' "$REPO_ROOT/install.sh"
  ! grep -n 'sync-agent-surface.py.*--rollout' "$REPO_ROOT/install.sh" || false
  grep -q 'sync-agent-surface.py --rollout' "$REPO_ROOT/justfile"
}

@test "--rollout uninstalls the vendored plugins, the trail of bits plugins stay, and skill links survive" {
  seed
  mkdir -p "$BATS_TEST_TMPDIR/skills/aws-amplify" "$BATS_TEST_TMPDIR/skills/rust-async-patterns"
  ln -s "$BATS_TEST_TMPDIR/skills/aws-amplify" "$HOME/.agents/skills/aws-amplify"
  ln -s "$BATS_TEST_TMPDIR/skills/rust-async-patterns" "$HOME/.claude/skills/rust-async-patterns"
  export DOTFILES_SURFACE_HOST=dev
  run python3 "$SCRIPT" --rollout
  [ "$status" -eq 0 ]
  [ -L "$HOME/.agents/skills/aws-amplify" ]
  [ -L "$HOME/.claude/skills/rust-async-patterns" ]
  [ ! -e "$HOME/.claude/plugins/cache/beautiful-rust/beautiful-rust" ]
  python3 - "$HOME/.claude/settings.json" "$HOME/.claude/plugins/installed_plugins.json" <<'PY'
import json, sys
settings, installed = sys.argv[1:]
enabled = json.load(open(settings))["enabledPlugins"]
plugins = json.load(open(installed))["plugins"]
assert "beautiful-rust@beautiful-rust" not in enabled
assert "beautiful-rust@beautiful-rust" not in plugins
assert enabled["rust-review@trailofbits"] is True
assert "rust-review@trailofbits" in plugins
assert "property-based-testing@trailofbits" in plugins
PY
}

@test "surface.json uninstalls beautiful-rust and astral only at rollout and keeps the trail of bits plugins" {
  jq -e '(.rollout_uninstall_plugins | index("beautiful-rust@beautiful-rust")) and (.rollout_uninstall_plugins | index("astral@astral-sh"))
    and (.uninstall_plugins | index("beautiful-rust@beautiful-rust") | not) and (.uninstall_plugins | index("astral@astral-sh") | not)
    and (.keep_enabled | index("rust-review@trailofbits")) and (.keep_enabled | index("property-based-testing@trailofbits"))
    and (.delete_skills.dev | index("rust-async-patterns") | not) and (.delete_skills.dev | index("vercel-react-best-practices") | not)' \
    "$REPO_ROOT/agents/surface.json"
}

@test "sync drops vendored skills from the skill lock files and keeps the rest" {
  seed
  mkdir -p "$HOME/.agents/skills"
  cat >"$HOME/.agents/.skill-lock.json" <<'EOF'
{"version": 3, "skills": {"node": {"source": "a"}, "frontend-design": {"source": "b"},
  "vercel-react-best-practices": {"source": "c"}, "pufferlib": {"source": "d"}}, "dismissed": {}}
EOF
  printf '{"aws-iam": {"version": "v3"}, "aws-not-vendored": {"version": "v3"}}\n' >"$HOME/.agents/skills/.aws-cli-skills.lock"
  export DOTFILES_SURFACE_HOST=op
  run python3 "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *'would unlock-skill'*'.skill-lock.json node'* ]] || false
  jq -e '.skills.node' "$HOME/.agents/.skill-lock.json" >/dev/null
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  jq -e '.skills | keys == ["pufferlib"]' "$HOME/.agents/.skill-lock.json" >/dev/null
  jq -e '.version == 3 and .dismissed == {}' "$HOME/.agents/.skill-lock.json" >/dev/null
  jq -e 'keys == ["aws-not-vendored"]' "$HOME/.agents/skills/.aws-cli-skills.lock" >/dev/null
}

@test "an empty AWS installer lock file is left alone" {
  seed
  mkdir -p "$HOME/.agents/skills"
  : >"$HOME/.agents/skills/.aws-cli-skills.lock"
  export DOTFILES_SURFACE_HOST=op
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -s "$HOME/.agents/skills/.aws-cli-skills.lock" ]
}

@test "host class: unset skips every skill delete instead of syncing as op" {
  seed
  mkdir -p "$HOME/.claude/skills/rust-async-patterns"
  unset DOTFILES_SURFACE_HOST
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ $output == *"host unset rl="* ]] || false
  [[ $output == *"skip skill deletes: set DOTFILES_SURFACE_HOST"* ]] || false
  [ -d "$HOME/.claude/skills/aws-iam" ]
  [ -d "$HOME/.claude/skills/rust-async-patterns" ]
  [ -d "$HOME/.claude/skills/ocr-document-processing-skill" ]
}

@test "host class: the saved config sets it, and the environment wins over it" {
  mkdir -p "$HOME/.config/dotfiles"
  printf 'DOTFILES_DIR=/x\nDOTFILES_SURFACE_HOST=older\n' > "$HOME/.config/dotfiles/config"
  unset DOTFILES_SURFACE_HOST
  run python3 "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"host older rl="* ]] || false
  DOTFILES_SURFACE_HOST=dev run python3 "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"host dev rl="* ]] || false
}

@test "host class: an unknown value fails instead of syncing as op" {
  DOTFILES_SURFACE_HOST=prod run python3 "$SCRIPT" --dry-run
  [ "$status" -ne 0 ]
  [[ $output == *"DOTFILES_SURFACE_HOST must be one of op, older, dev, got: prod"* ]] || false
  [[ $output != *"host op"* ]] || false
}
