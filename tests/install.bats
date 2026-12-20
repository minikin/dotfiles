#!/usr/bin/env bats
# install.sh: symlinks, backups, Claude settings merge, identity bootstrap.
# Every test runs install.sh from a copy of the repo against a fake HOME.

load helpers

setup() {
  fake_home
  copy_repo
  # --brew runs mise install, and the tests that pass it put this folder first on PATH.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "mise $* cwd=$PWD" >> "%s"\n' "$BATS_TEST_TMPDIR/mise-calls" > "$BATS_TEST_TMPDIR/bin/mise"
  chmod +x "$BATS_TEST_TMPDIR/bin/mise"
}

home_listing() { (cd "$HOME" && find . | LC_ALL=C sort); }
count_backups() { find "$HOME" "$DOTFILES" -name '*.bak-*' 2>/dev/null | wc -l | tr -d ' '; }
# BSD form first, GNU form second, each captured on its own: GNU stat prints a report for -f
# before it fails, and that output must not reach the comparison.
file_mode() { local m; m=$(stat -f %Lp "$1" 2>/dev/null) || m=$(stat -c %a "$1"); echo "$m"; }
SETTINGS() { echo "$HOME/.claude/settings.json"; }

@test "install: --dry-run changes nothing on disk" {
  before_home=$(home_listing)
  before_repo=$(cd "$DOTFILES" && find . -exec ls -ld {} + | LC_ALL=C sort)
  run_install --dry-run
  [ "$status" -eq 0 ]
  [ "$(home_listing)" = "$before_home" ]
  [ "$(cd "$DOTFILES" && find . -exec ls -ld {} + | LC_ALL=C sort)" = "$before_repo" ]
  [[ $output == *"+ ln -s"* ]] || false
}

@test "install: first run symlinks every link line" {
  run_install
  [ "$status" -eq 0 ]
  n=0
  while IFS=$'\t' read -r src dest; do
    n=$((n + 1))
    [ -L "$dest" ] || { echo "not a symlink: $dest"; return 1; }
    [[ $dest -ef $DOTFILES/$src ]] || { echo "wrong target: $dest"; return 1; }
  done < <(link_pairs)
  [ "$n" -ge 10 ]
}

@test "install: every agents/skills folder is linked into the three skill folders, plugin skills skip Claude" {
  run_install
  [ "$status" -eq 0 ]
  n=0 plugin=0
  for dir in "$DOTFILES"/agents/skills/*/; do
    name=$(basename "$dir")
    n=$((n + 1))
    for root in .agents/skills .codex/skills; do
      [[ $HOME/$root/$name -ef $dir ]] || { echo "not linked: ~/$root/$name"; return 1; }
    done
    if grep -q '^claude: plugin ' "$dir/PROVENANCE.md"; then
      plugin=$((plugin + 1))
      [ ! -e "$HOME/.claude/skills/$name" ] || { echo "plugin skill linked for Claude: $name"; return 1; }
    else
      [[ $HOME/.claude/skills/$name -ef $dir ]] || { echo "not linked: ~/.claude/skills/$name"; return 1; }
    fi
  done
  [ "$n" -eq "$(grep -cv '^#' "$DOTFILES/agents/skill-inventory.txt")" ]
  [ "$plugin" -eq 12 ]
  [ -L "$HOME/.codex/skills/tob-rust-review" ]
  [ ! -e "$HOME/.claude/skills/tob-rust-review" ]
  [[ $HOME/.claude/skills/beautiful-rust-review -ef $DOTFILES/agents/skills/beautiful-rust-review ]] || false
}

@test "install: a skill folder in the way is backed up outside the skills folder" {
  mkdir -p "$HOME/.claude/skills/aws-iam"
  printf 'old\n' > "$HOME/.claude/skills/aws-iam/SKILL.md"
  run_install
  [ "$status" -eq 0 ]
  [[ $HOME/.claude/skills/aws-iam -ef $DOTFILES/agents/skills/aws-iam ]] || false
  backups=("$HOME"/.config/dotfiles/skill-backups/.claude_skills/aws-iam.bak-*)
  [ "${#backups[@]}" -eq 1 ]
  [ "$(cat "${backups[0]}/SKILL.md")" = old ]
  [ -z "$(find "$HOME/.claude/skills" -maxdepth 1 -name '*.bak-*')" ]
}

@test "install: a backed-up relative skill link is restored to its original path and target" {
  mkdir -p "$HOME/skills-src/aws-iam" "$HOME/.claude/skills"
  printf 'mine\n' > "$HOME/skills-src/aws-iam/SKILL.md"
  ln -s ../../skills-src/aws-iam "$HOME/.claude/skills/aws-iam"
  mkdir -p "$HOME/.codex/skills/node"
  printf 'old\n' > "$HOME/.codex/skills/node/SKILL.md"
  run_install
  [ "$status" -eq 0 ]
  manifest=$HOME/.config/dotfiles/skill-backups/MANIFEST.tsv
  link_bak=$(awk -F'\t' -v d="$HOME/.claude/skills/aws-iam" '$2 == d { print $1 }' "$manifest")
  dir_bak=$(awk -F'\t' -v d="$HOME/.codex/skills/node" '$2 == d { print $1 }' "$manifest")
  [ -n "$link_bak" ]
  [ -n "$dir_bak" ]
  grep -qxF "$link_bak"$'\t'"$HOME/.claude/skills/aws-iam"$'\tlink\t../../skills-src/aws-iam' "$manifest"
  grep -qxF "$dir_bak"$'\t'"$HOME/.codex/skills/node"$'\tdir\t-' "$manifest"
  run "$DOTFILES/scripts/restore-skill-backup.sh" --dry-run "$link_bak"
  [ "$status" -eq 0 ]
  [[ $HOME/.claude/skills/aws-iam -ef $DOTFILES/agents/skills/aws-iam ]] || false
  run "$DOTFILES/scripts/restore-skill-backup.sh" "$link_bak"
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.claude/skills/aws-iam")" = ../../skills-src/aws-iam ]
  [ ! -e "$link_bak" ]
  [ ! -L "$link_bak" ]
  [ "$(cat "$HOME/.claude/skills/aws-iam/SKILL.md")" = mine ]
  run "$DOTFILES/scripts/restore-skill-backup.sh" "$dir_bak"
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.codex/skills/node" ]
  [ "$(cat "$HOME/.codex/skills/node/SKILL.md")" = old ]
}

@test "restore-skill-backup.sh refuses an unknown backup and a real folder at the original path" {
  mkdir -p "$HOME/.codex/skills/node"
  run_install
  [ "$status" -eq 0 ]
  bak=$(cut -f1 "$HOME/.config/dotfiles/skill-backups/MANIFEST.tsv" | head -1)
  run "$DOTFILES/scripts/restore-skill-backup.sh" "$HOME/nowhere"
  [ "$status" -eq 1 ]
  rm "$HOME/.codex/skills/node"
  mkdir "$HOME/.codex/skills/node"
  run "$DOTFILES/scripts/restore-skill-backup.sh" "$bak"
  [ "$status" -eq 1 ]
  [[ $output == *'refusing'* ]] || false
  [ -d "$bak" ]
}

@test "install: second run is a no-op (no new backups, settings unchanged)" {
  run_install
  [ "$status" -eq 0 ]
  before=$(count_backups)
  run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before" ]
  [[ $output == *"settings.json (unchanged)"* ]] || false
  [[ $output != *"+ ln -s"* ]] || false
}

@test "install: the ssh PATH snippet is appended to .zshenv once, after what is there" {
  printf 'export EDITOR=vi\n' > "$HOME/.zshenv"
  run_install
  [ "$status" -eq 0 ]
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"ok   ~/.zshenv"* ]] || false
  [ "$(head -1 "$HOME/.zshenv")" = 'export EDITOR=vi' ]
  [ "$(grep -c 'dotfiles: PATH for non-interactive ssh logins' "$HOME/.zshenv")" -eq 1 ]
}

@test "install: a non-interactive zsh finds ~/.local/bin and Homebrew tools through .zshenv" {
  run_install
  [ "$status" -eq 0 ]
  mkdir -p "$HOME/.local/bin"
  printf '#!/bin/sh\n' > "$HOME/.local/bin/herdr"
  chmod +x "$HOME/.local/bin/herdr"
  # env -i is what sshd hands a command: no PATH from the parent, only zsh's default.
  run env -i HOME="$HOME" zsh -c 'command -v herdr; print -rl -- $path'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$HOME/.local/bin/herdr" ]
  [[ $output == *$'\n/opt/homebrew/bin'* ]] || false
}

@test "install: --dry-run leaves .zshenv alone" {
  run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ append zsh/zshenv.snippet >> ~/.zshenv"* ]] || false
  [ ! -e "$HOME/.zshenv" ]
}

@test "install: an existing plain file is backed up before being replaced" {
  printf 'my old zshrc\n' > "$HOME/.zshrc"
  run_install
  [ "$status" -eq 0 ]
  [[ $HOME/.zshrc -ef $DOTFILES/zsh/zshrc ]] || false
  backups=("$HOME"/.zshrc.bak-*)
  [ "${#backups[@]}" -eq 1 ]
  [ -f "${backups[0]}" ]
  [ "$(cat "${backups[0]}")" = "my old zshrc" ]
}

@test "install: an empty settings.json is merged into valid JSON" {
  mkdir -p "$HOME/.claude"
  : > "$(SETTINGS)"
  run_install
  [ "$status" -eq 0 ]
  jq -e . "$(SETTINGS)" >/dev/null
  jq -e '.permissions.deny | index("Bash(jj *--tool*)")' "$(SETTINGS)" >/dev/null
  jq -e '.statusLine.command == "~/.claude/statusline.sh"' "$(SETTINGS)" >/dev/null
}

@test "install: invalid settings.json is left untouched and install fails" {
  mkdir -p "$HOME/.claude"
  printf '{"a":1,}' > "$(SETTINGS)"
  run_install
  [ "$status" -ne 0 ]
  [[ $output == *"merge failed"* ]] || false
  [ "$(cat "$(SETTINGS)")" = '{"a":1,}' ]
  [ ! -e "$(SETTINGS).tmp" ]
}

@test "install: existing keys are kept and allow/deny lists are unioned without duplicates" {
  mkdir -p "$HOME/.claude"
  cat > "$(SETTINGS)" <<'JSON'
{
  "model": "opus",
  "env": { "JJ_EDITOR": "vim", "KEEP_ME": "1" },
  "permissions": {
    "allow": ["Bash(ls)", "Bash(jj st)"],
    "deny":  ["Bash(rm -rf *)", "Bash(jj *--tool*)"]
  }
}
JSON
  run_install
  [ "$status" -eq 0 ]
  s=$(SETTINGS)
  jq -e '.model == "opus"' "$s"
  jq -e '.env.KEEP_ME == "1"' "$s"
  jq -e '.env.JJ_EDITOR == "false"' "$s"              # fragment keys win
  jq -e '.permissions.allow | index("Bash(ls)")' "$s"
  jq -e '.permissions.allow | index("Bash(jj log *)")' "$s"
  jq -e '.permissions.deny | index("Bash(rm -rf *)")' "$s"
  jq -e '.permissions.deny | index("Bash(jj *--config*)")' "$s"
  jq -e '(.permissions.allow | length) == (.permissions.allow | unique | length)' "$s"
  jq -e '(.permissions.deny | length) == (.permissions.deny | unique | length)' "$s"
  jq -e '[.permissions.allow[] | select(. == "Bash(jj st)")] | length == 1' "$s"
  # every fragment rule made it in
  frag="$DOTFILES/claude/settings.fragment.json"
  jq -e --slurpfile f "$frag" '($f[0].permissions.allow - .permissions.allow) == []' "$s"
  jq -e --slurpfile f "$frag" '($f[0].permissions.deny - .permissions.deny) == []' "$s"
}

@test "install: a fresh install configures the sandbox but leaves it off" {
  run_install
  [ "$status" -eq 0 ]
  jq -e '.sandbox.enabled == null' "$(SETTINGS)"
  jq -e '.sandbox.autoAllowBashIfSandboxed == true' "$(SETTINGS)"
}

@test "install: the sandbox allows JSR, docs.rs and rustup downloads, and pkg.go.dev through *.go.dev" {
  run_install
  [ "$status" -eq 0 ]
  local d
  for d in jsr.io docs.rs static.rust-lang.org '*.go.dev'; do
    jq -e --arg d "$d" '.sandbox.network.allowedDomains | index($d)' "$(SETTINGS)" >/dev/null || { echo "missing $d"; return 1; }
  done
  jq -e '.sandbox.network.allowedDomains | index("pkg.go.dev") | not' "$(SETTINGS)"
}

@test "install: sandbox domains are unioned, other sandbox keys kept" {
  mkdir -p "$HOME/.claude"
  cat > "$(SETTINGS)" <<'JSON'
{
  "sandbox": {
    "enabled": false,
    "allowUnsandboxedCommands": false,
    "excludedCommands": ["flutter", "go"],
    "network": { "allowedDomains": ["*.example.com", "github.com"], "allowAllUnixSockets": true }
  }
}
JSON
  run_install
  [ "$status" -eq 0 ]
  s=$(SETTINGS)
  frag="$DOTFILES/claude/settings.fragment.json"
  jq -e '.sandbox.enabled == false' "$s"             # the fragment leaves the switch to you
  jq -e '.sandbox.allowUnsandboxedCommands == false' "$s"
  jq -e '.sandbox.network.allowAllUnixSockets == true' "$s"
  jq -e '.sandbox.network.allowedDomains | index("*.example.com")' "$s"
  jq -e '.sandbox.excludedCommands == ["flutter", "go"]' "$s"
  jq -e --slurpfile f "$frag" '($f[0].sandbox.network.allowedDomains - .sandbox.network.allowedDomains) == []' "$s"
}

@test "install: the user's own hooks survive next to the fragment's hooks" {
  mkdir -p "$HOME/.claude"
  cat > "$(SETTINGS)" <<'JSON'
{
  "hooks": {
    "Notification": [
      { "matcher": "", "hooks": [ { "type": "command", "command": "say hello" } ] }
    ],
    "PostToolUse": [
      { "matcher": "Edit", "hooks": [ { "type": "command", "command": "my-linter" } ] }
    ]
  }
}
JSON
  run_install
  [ "$status" -eq 0 ]
  s=$(SETTINGS)
  jq -e '[.hooks.Notification[].hooks[].command] | index("say hello")' "$s"
  jq -e '[.hooks.Notification[].hooks[].command] | index("~/.claude/notify.sh")' "$s"
  jq -e '[.hooks.Stop[].hooks[].command] | index("~/.claude/notify.sh")' "$s"
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command == "~/.claude/guard-push.sh"' "$s"
  jq -e '[.hooks.SessionStart[].hooks[].command] | index("~/.claude/session-context.sh")' "$s"
  jq -e '[.hooks.PostToolUse[].hooks[].command] | index("my-linter") != null' "$s"
}

@test "install: re-running does not duplicate hooks" {
  run_install
  [ "$status" -eq 0 ]
  first=$(cat "$(SETTINGS)")
  run_install
  [ "$status" -eq 0 ]
  [ "$(cat "$(SETTINGS)")" = "$first" ]
  s=$(SETTINGS)
  frag="$DOTFILES/claude/settings.fragment.json"
  jq -e --slurpfile f "$frag" '.hooks == $f[0].hooks' "$s"
  jq -e '(.hooks.Stop | length) == 2 and (.hooks.PreToolUse | length) == 2' "$s"
}

@test "install: parent dir already linked into the repo is left alone" {
  mkdir -p "$HOME/.config"
  ln -s "$DOTFILES/mise" "$HOME/.config/mise"
  run_install
  [ "$status" -eq 0 ]
  [ -L "$HOME/.config/mise" ]
  [ -f "$DOTFILES/mise/config.toml" ]
  [ ! -L "$DOTFILES/mise/config.toml" ]
  [ -z "$(find "$DOTFILES/mise" -name '*.bak-*')" ]
  [[ $HOME/.config/mise/config.toml -ef $DOTFILES/mise/config.toml ]] || false
}

@test "install: non-interactive identity from DOTFILES_* env vars" {
  ssh-keygen -q -t ed25519 -N '' -C work -f "$BATS_TEST_TMPDIR/work_key"
  ssh-keygen -q -t ed25519 -N '' -C personal -f "$BATS_TEST_TMPDIR/personal_key"
  export DOTFILES_NAME='Test "Q" User'
  export DOTFILES_EMAIL=work@example.com
  export DOTFILES_SIGNING_KEY="$BATS_TEST_TMPDIR/work_key.pub"
  export DOTFILES_PERSONAL_EMAIL=me@personal.example
  export DOTFILES_PERSONAL_DIR="~/src/mine"
  export DOTFILES_PERSONAL_KEY="$BATS_TEST_TMPDIR/personal_key.pub"
  run_install
  [ "$status" -eq 0 ]

  id="$HOME/.config/jj/conf.d/identity.toml"
  [ -f "$id" ]
  [ "$(file_mode "$id")" = 600 ]
  grep -qF 'name = "Test \"Q\" User"' "$id"
  # The file must be valid TOML that jj reads back to the original values
  [ "$(env -u JJ_USER -u JJ_EMAIL JJ_CONFIG="$id" jj config get user.name)" = 'Test "Q" User' ]
  [ "$(JJ_CONFIG="$id" jj config get signing.key)" = "$DOTFILES_SIGNING_KEY" ]
  [ "$(JJ_CONFIG="$id" jj config get signing.backend)" = ssh ]
  [ "$(JJ_CONFIG="$id" jj config get signing.backends.ssh.program)" = /usr/bin/ssh-keygen ]
  grep -qF 'email = "work@example.com"' "$id"
  grep -qF -- '--when.repositories = ["~/src/mine"]' "$id"
  [ -d "$HOME/src/mine" ]
  grep -qF 'email = "me@personal.example"' "$id"
  grep -qF "key = \"$DOTFILES_PERSONAL_KEY\"" "$id"

  [ "$(git config --global gpg.format)" = ssh ]
  [ "$(git config --global commit.gpgsign)" = true ]
  [ "$(git config --global user.signingkey)" = "$DOTFILES_SIGNING_KEY" ]
  [ "$(git config --global --get 'includeIf.gitdir:~/src/mine/.path')" = "$HOME/.config/git/personal.gitconfig" ]
  [ "$(git config -f "$HOME/.config/git/personal.gitconfig" user.email)" = me@personal.example ]

  signers="$HOME/.config/git/allowed_signers"
  grep -qF "work@example.com namespaces=\"git\" $(cat "$BATS_TEST_TMPDIR/work_key.pub")" "$signers"
  grep -qF "me@personal.example namespaces=\"git\" $(cat "$BATS_TEST_TMPDIR/personal_key.pub")" "$signers"
}

@test "install: no terminal and no DOTFILES_NAME copies the identity template" {
  run_install
  [ "$status" -eq 0 ]
  id="$HOME/.config/jj/conf.d/identity.toml"
  cmp "$id" "$DOTFILES/jj/identity.example.toml"
  [ "$(file_mode "$id")" = 600 ]
  [[ $output == *"no terminal"* ]] || false
}

@test "install: template placeholders are never copied into git identity" {
  run env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL bash "$DOTFILES/install.sh" </dev/null
  [ "$status" -eq 0 ]
  [[ $output == *"still has placeholders"* ]] || false
  run git config --global user.email
  [ "$status" -ne 0 ]
  run git config --global user.name
  [ "$status" -ne 0 ]
}

@test "install: an existing identity.toml is not touched" {
  id="$HOME/.config/jj/conf.d/identity.toml"
  mkdir -p "${id%/*}"
  printf '[user]\nname = "Keep Me"\n' > "$id"
  export DOTFILES_NAME=Other DOTFILES_EMAIL=other@example.com
  run_install
  [ "$status" -eq 0 ]
  [ "$(cat "$id")" = "$(printf '[user]\nname = "Keep Me"')" ]
  [ ! -e "$HOME/.config/git/allowed_signers" ]
}

@test "install: a bad signing key path fails non-interactively" {
  export DOTFILES_NAME=Test DOTFILES_EMAIL=test@example.com
  export DOTFILES_SIGNING_KEY="$BATS_TEST_TMPDIR/does-not-exist.pub"
  run_install
  [ "$status" -ne 0 ]
  [[ $output == *"neither a public key line nor an existing .pub file"* ]] || false
  [ ! -e "$HOME/.config/jj/conf.d/identity.toml" ]
}

@test "install: first run without settings.json does not claim a backup it never made" {
  run_install
  [ "$status" -eq 0 ]
  [ -z "$(find "$HOME/.claude" -name 'settings.json.bak-*')" ]
  [[ $output != *"(backup:"* ]] || false
}

@test "install: one identity only writes no second scope and no includeIf" {
  ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/k"
  export DOTFILES_NAME=Solo DOTFILES_EMAIL=solo@example.com DOTFILES_SIGNING_KEY="$BATS_TEST_TMPDIR/k.pub"
  run_install
  [ "$status" -eq 0 ]
  ! grep -q -- '--scope' "$HOME/.config/jj/conf.d/identity.toml" || false
  run git config --global --get-regexp '^includeif\.'
  [ -z "$output" ]
  [ ! -e "$HOME/.config/git/personal.gitconfig" ]
  ! grep -q DOTFILES_PERSONAL_DIR "$HOME/.config/dotfiles/config" || false
}

@test "install: a second email without its folder (or the reverse) is refused" {
  export DOTFILES_NAME=X DOTFILES_EMAIL=x@example.com DOTFILES_PERSONAL_EMAIL=y@example.org
  run_install
  [ "$status" -eq 2 ]
  [[ $output == *"together"* ]] || false
  [ ! -e "$HOME/.config/jj/conf.d/identity.toml" ]
  unset DOTFILES_PERSONAL_EMAIL
  export DOTFILES_PERSONAL_DIR="~/src/mine"
  run_install
  [ "$status" -eq 2 ]
}

@test "install: a folder outside HOME is stored as an absolute path" {
  export DOTFILES_NAME=X DOTFILES_EMAIL=x@example.com DOTFILES_PERSONAL_EMAIL=y@example.org
  export DOTFILES_PERSONAL_DIR="$BATS_TEST_TMPDIR/outside/"
  run_install
  [ "$status" -eq 0 ]
  outside=$(realpath_of "$BATS_TEST_TMPDIR/outside")
  grep -qF -- "--when.repositories = [\"$outside\"]" "$HOME/.config/jj/conf.d/identity.toml"
  git config --global --get "includeIf.gitdir:$outside/.path" >/dev/null
}

@test "install: writes ~/.config/dotfiles/config and keeps it on re-run" {
  export DOTFILES_NAME=X DOTFILES_EMAIL=x@example.com DOTFILES_PERSONAL_EMAIL=y@example.org DOTFILES_PERSONAL_DIR="~/src/mine"
  run_install
  [ "$status" -eq 0 ]
  conf="$HOME/.config/dotfiles/config"
  ( set -a; source "$conf"; [ "$DOTFILES_DIR" = "$DOTFILES" ] && [ "$DOTFILES_PERSONAL_DIR" = "$HOME/src/mine" ] )
  unset DOTFILES_NAME DOTFILES_EMAIL DOTFILES_PERSONAL_EMAIL DOTFILES_PERSONAL_DIR
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"$conf (unchanged)"* ]] || false
}

@test "install: the template's placeholder folder never becomes DOTFILES_PERSONAL_DIR" {
  run_install
  [ "$status" -eq 0 ]
  ! grep -q DOTFILES_PERSONAL_DIR "$HOME/.config/dotfiles/config" || false
}

@test "install: a private key file given as the signing key is rejected and never written" {
  ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/id_test"
  export DOTFILES_NAME=Test DOTFILES_EMAIL=test@example.com
  export DOTFILES_SIGNING_KEY="$BATS_TEST_TMPDIR/id_test"
  run_install
  [ "$status" -eq 1 ]
  [[ $output == *"not a public key file"* ]] || false
  [ ! -e "$HOME/.config/jj/conf.d/identity.toml" ]
  [ ! -e "$HOME/.config/git/allowed_signers" ]
  ! grep -rqs 'PRIVATE KEY' "$HOME" || false
}

@test "install: allowed_signers is created private (mode 600)" {
  ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/k"
  export DOTFILES_NAME=Test DOTFILES_EMAIL=test@example.com DOTFILES_SIGNING_KEY="$BATS_TEST_TMPDIR/k.pub"
  run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$HOME/.config/git/allowed_signers")" = 600 ]
}

@test "install: a personal key without a main key never becomes the main signing key" {
  ssh-keygen -q -t ed25519 -N '' -C personal -f "$BATS_TEST_TMPDIR/personal_key"
  export DOTFILES_NAME=Test DOTFILES_EMAIL=work@example.com DOTFILES_SIGNING_KEY=''
  export DOTFILES_PERSONAL_EMAIL=me@personal.example DOTFILES_PERSONAL_DIR="~/src/mine"
  export DOTFILES_PERSONAL_KEY="$BATS_TEST_TMPDIR/personal_key.pub"
  run_install
  [ "$status" -eq 0 ]
  id="$HOME/.config/jj/conf.d/identity.toml"
  ! grep -q '^\[signing\]' "$id" || false
  grep -qF '[--scope.signing]' "$id"
  grep -qF "key = \"$DOTFILES_PERSONAL_KEY\"" "$id"
  run git config --global user.signingkey
  [ "$status" -ne 0 ]
  [ "$(git config -f "$HOME/.config/git/personal.gitconfig" user.signingkey)" = "$DOTFILES_PERSONAL_KEY" ]
  signers="$HOME/.config/git/allowed_signers"
  ! grep -q '^work@example.com ' "$signers" || false
  grep -qF "me@personal.example namespaces=\"git\" $(cat "$BATS_TEST_TMPDIR/personal_key.pub")" "$signers"
}

# install.sh runs jj with the caller's cwd, so a run from inside the personal folder would
# see that folder's --when.repositories scope.
@test "install: git identity comes from the main identity even when run inside the personal folder" {
  pdir="$BATS_TEST_TMPDIR/personal"
  make_jj_repo "$pdir/proj"
  export DOTFILES_NAME=Main DOTFILES_EMAIL=main@example.com
  export DOTFILES_PERSONAL_EMAIL=me@example.org DOTFILES_PERSONAL_DIR="$pdir"
  cd "$pdir/proj"
  run env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL bash "$DOTFILES/install.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj config get user.email)" = me@example.org ]
  [ "$(git config --global --no-includes user.email)" = main@example.com ]
  [ "$(git config --global --no-includes user.name)" = Main ]
}

@test "install: git identity from an existing identity.toml is read outside any repo" {
  pdir="$BATS_TEST_TMPDIR/personal"
  make_jj_repo "$pdir/proj"
  id="$HOME/.config/jj/conf.d/identity.toml"
  mkdir -p "${id%/*}"
  cat > "$id" <<TOML
[user]
name = "Main"
email = "main@example.com"

[[--scope]]
--when.repositories = ["$(realpath_of "$pdir")"]
[--scope.user]
email = "me@example.org"
TOML
  cd "$pdir/proj"
  run env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL bash "$DOTFILES/install.sh" </dev/null
  [ "$status" -eq 0 ]
  [ "$(env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj config get user.email)" = me@example.org ]
  [ "$(git config --global --no-includes user.email)" = main@example.com ]
}

@test "install: the no-terminal template copy leaves signing off so jj keeps working" {
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"signing is off"* ]] || false
  run env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj config get signing.behavior
  [ "$output" != own ]
  run env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj config get signing.key
  [ "$status" -ne 0 ]
  repo="$BATS_TEST_TMPDIR/r"
  mkdir -p "$repo"
  cd "$repo"
  env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj git init --colocate --quiet
  printf 'x\n' > f
  env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj commit -m test
  env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj st
}

@test "install: a symlinked personal folder is stored as its physical path" {
  mkdir -p "$BATS_TEST_TMPDIR/real/personal"
  ln -s "$BATS_TEST_TMPDIR/real/personal" "$BATS_TEST_TMPDIR/alias"
  real=$(realpath_of "$BATS_TEST_TMPDIR/real/personal")
  export DOTFILES_NAME=X DOTFILES_EMAIL=x@example.com DOTFILES_PERSONAL_EMAIL=y@example.org
  export DOTFILES_PERSONAL_DIR="$BATS_TEST_TMPDIR/alias"
  run_install
  [ "$status" -eq 0 ]
  grep -qF -- "--when.repositories = [\"$real\"]" "$HOME/.config/jj/conf.d/identity.toml"
  git config --global --get "includeIf.gitdir:$real/.path" >/dev/null
  ( source "$HOME/.config/dotfiles/config"; [ "$DOTFILES_PERSONAL_DIR" = "$real" ] )
  make_jj_repo "$real/proj"
  [ "$(cd "$real/proj" && env -u JJ_CONFIG -u JJ_USER -u JJ_EMAIL jj config get user.email)" = y@example.org ]
}

@test "install: an empty name or email from env vars is refused" {
  export DOTFILES_NAME=X DOTFILES_EMAIL=''
  run_install
  [ "$status" -eq 2 ]
  [[ $output == *"DOTFILES_EMAIL"* ]] || false
  [ ! -e "$HOME/.config/jj/conf.d/identity.toml" ]
  [ ! -e "$HOME/.config/git/allowed_signers" ]
  export DOTFILES_EMAIL=x@example.com DOTFILES_PERSONAL_DIR="~/src/mine" DOTFILES_PERSONAL_EMAIL=''
  run_install
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/.config/jj/conf.d/identity.toml" ]
}

@test "install: after the repo moves, every link is repointed with one backup of each old link" {
  run_install
  [ "$status" -eq 0 ]
  mv "$DOTFILES" "$DOTFILES.moved"
  DOTFILES="$DOTFILES.moved"
  run_install
  [ "$status" -eq 0 ]
  while IFS=$'\t' read -r src dest; do
    [[ $dest -ef $DOTFILES/$src ]] || { echo "not repointed: $dest"; return 1; }
    backups=("$dest".bak-*)
    if [[ $src == agents/skills/* ]]; then
      root=${dest%/*}
      root=${root#"$HOME"/}
      backups=("$HOME/.config/dotfiles/skill-backups/${root//\//_}/${dest##*/}".bak-*)
    fi
    [ "${#backups[@]}" -eq 1 ] || { echo "backups for $dest: ${#backups[@]}"; return 1; }
    [ -L "${backups[0]}" ]
  done < <(link_pairs)
  ( source "$HOME/.config/dotfiles/config"; [ "$DOTFILES_DIR" = "$DOTFILES" ] )
}

# fake_screenshot_tools: a logging `defaults` on PATH and a logging activateSettings, so the
# --shottr step never writes the real com.apple.symbolichotkeys or reloads the real session.
fake_screenshot_tools() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "defaults $*" >> "%s"\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/defaults"
  printf '#!/bin/sh\necho "activate $*" >> "%s"\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/activateSettings"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export DOTFILES_ACTIVATE_SETTINGS="$BATS_TEST_TMPDIR/bin/activateSettings"
}

@test "install: --shottr turns off every macOS screenshot shortcut and applies it" {
  fake_screenshot_tools
  run_install --shottr
  [ "$status" -eq 0 ]
  for id in 28 29 30 31 184; do
    grep -qF "defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add $id <dict><key>enabled</key><false/></dict>" "$BATS_TEST_TMPDIR/calls" ||
      { echo "shortcut $id not turned off"; return 1; }
  done
  [ "$(grep -c '^defaults ' "$BATS_TEST_TMPDIR/calls")" -eq 5 ]
  grep -qx 'activate -u' "$BATS_TEST_TMPDIR/calls"
}

@test "install: without --shottr the screenshot shortcuts are left alone" {
  fake_screenshot_tools
  run_install
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/calls" ]
  [[ $output != *"screenshot shortcuts"* ]] || false
}

@test "install: --dry-run --shottr only prints the screenshot commands" {
  fake_screenshot_tools
  run_install --dry-run --shottr
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/calls" ]
  [[ $output == *"+ defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 184"* ]] || false
}

@test "install: an unknown argument exits 2 before changing anything" {
  before_home=$(home_listing)
  run_install --dry-run --bogus
  [ "$status" -eq 2 ]
  [[ $output == *"unknown argument: --bogus"* ]] || false
  [ "$(home_listing)" = "$before_home" ]
}

# fake_brew: a logging `brew` on PATH, so --brew never installs anything for real.
fake_brew() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # Drains stdin: on the Linux path install.sh pipes the Brewfile in, and an early exit would
  # SIGPIPE the writer under pipefail.
  printf '#!/bin/sh\necho "brew $*" >> "%s"\ncat >/dev/null\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/brew"
  chmod +x "$BATS_TEST_TMPDIR/bin/brew"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "install: --brew runs brew bundle on the repo's Brewfile before linking" {
  fake_brew
  run_install --brew
  [ "$status" -eq 0 ]
  grep -qx "brew bundle --file $DOTFILES/Brewfile" "$BATS_TEST_TMPDIR/calls"
  [[ ${output%%== symlinks*} == *"== brew bundle"* ]] || false
}

@test "install: --brew sets the stable toolchain when Homebrew's rustup has none" {
  keg="$BATS_TEST_TMPDIR/keg"
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$keg/bin"
  printf '#!/bin/sh\necho "brew $*" >> "%s"\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/brew"
  printf '#!/bin/sh\necho "rustup $*" >> "%s"\n[ "$*" = default ] && exit 1\nexit 0\n' "$BATS_TEST_TMPDIR/calls" > "$keg/bin/rustup"
  chmod +x "$BATS_TEST_TMPDIR/bin/brew" "$keg/bin/rustup"
  DOTFILES_RUSTUP_DIRS="$keg/bin" PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --brew
  [ "$status" -eq 0 ]
  grep -qx 'rustup default stable' "$BATS_TEST_TMPDIR/calls"

  # A toolchain that is already set is left alone.
  printf '#!/bin/sh\necho "rustup $*" >> "%s"\n' "$BATS_TEST_TMPDIR/calls" > "$keg/bin/rustup"
  : > "$BATS_TEST_TMPDIR/calls"
  DOTFILES_RUSTUP_DIRS="$keg/bin" PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --brew
  [ "$status" -eq 0 ]
  ! grep -q 'rustup default stable' "$BATS_TEST_TMPDIR/calls" || false
}

@test "install: a failing rustup default stable warns and still installs links" {
  fake_brew
  keg="$BATS_TEST_TMPDIR/keg"
  mkdir -p "$keg/bin"
  printf '#!/bin/sh\necho "rustup $*" >> "%s"\nexit 1\n' "$BATS_TEST_TMPDIR/calls" > "$keg/bin/rustup"
  chmod +x "$keg/bin/rustup"
  DOTFILES_RUSTUP_DIRS="$keg/bin" run_install --brew
  [ "$status" -eq 0 ]
  [[ $output == *"rustup default stable failed: continuing with dotfile links"* ]] || false
  [ -L "$HOME/.zshrc" ]
}

@test "install: --brew installs the global mise tools from HOME after linking" {
  fake_brew
  run_install --brew
  [ "$status" -eq 0 ]
  grep -qx "mise --cd $HOME install cwd=$PWD" "$BATS_TEST_TMPDIR/mise-calls"
  [[ ${output#*== symlinks} == *"== global mise tools"* ]] || false
}

@test "install: a failing mise install leaves the links in place and still exits 0" {
  fake_brew
  printf '#!/bin/sh\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/mise"
  run_install --brew
  [ "$status" -eq 0 ]
  [[ $output == *"mise install failed: the links are in place"* ]] || false
  [ -L "$HOME/.config/mise/config.toml" ]
}

@test "install: without --brew, mise install does not run" {
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/mise-calls" ]
}

@test "install: an older .zprofile gets the rustup PATH once, a new one already has it" {
  printf '# old snippet\neval "$(/opt/homebrew/bin/mise activate zsh --shims)"\n' > "$HOME/.zprofile"
  run_install
  [ "$status" -eq 0 ]
  [ "$(grep -c 'opt/rustup/bin' "$HOME/.zprofile")" -eq 1 ]
  run_install
  [ "$(grep -c 'opt/rustup/bin' "$HOME/.zprofile")" -eq 1 ]

  rm "$HOME/.zprofile"
  run_install
  [ "$(grep -c 'opt/rustup/bin' "$HOME/.zprofile")" -eq 1 ]
}

@test "install: --all runs brew bundle and the screenshot step" {
  fake_brew
  fake_screenshot_tools
  run_install --all
  [ "$status" -eq 0 ]
  grep -q '^brew bundle' "$BATS_TEST_TMPDIR/calls"
  grep -qx 'activate -u' "$BATS_TEST_TMPDIR/calls"
}

@test "install: a failing brew bundle keeps its exit status, hints at --adopt and links nothing" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "brew $*" >> "%s"\nexit 42\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/brew"
  chmod +x "$BATS_TEST_TMPDIR/bin/brew"
  before_home=$(home_listing)
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --brew
  [ "$status" -eq 42 ]
  [[ $output == *"brew bundle failed (exit 42), dotfile installation has not started."* ]] || false
  [[ $output == *"If Homebrew reported an app that already exists in /Applications"* ]] || false
  [[ $output == *"brew install --cask --adopt <cask>"* ]] || false
  [[ $output != *"== symlinks"* ]] || false
  [ "$(home_listing)" = "$before_home" ]

  rm "$BATS_TEST_TMPDIR/calls"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --dry-run --brew
  [ "$status" -eq 0 ]
  [[ $output == *"+ brew bundle --file $DOTFILES/Brewfile"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/calls" ]
  [ "$(home_listing)" = "$before_home" ]
}

@test "install: --brew without Homebrew fails before changing anything" {
  mkdir -p "$BATS_TEST_TMPDIR/nobrew"
  for t in bash dirname date; do ln -s "$(command -v "$t")" "$BATS_TEST_TMPDIR/nobrew/$t"; done
  before_home=$(home_listing)
  PATH="$BATS_TEST_TMPDIR/nobrew" run_install --brew
  [ "$status" -eq 1 ]
  [[ $output == *"Homebrew is required"* ]] || false
  [ "$(home_listing)" = "$before_home" ]
}

AGY_HOOKS() { echo "$HOME/.gemini/config/hooks.json"; }

# A made-up hooks.json in agy's layout: named hooks, flat and grouped events.
write_agy_hooks() {
  mkdir -p "$HOME/.gemini/config"
  cat >"$(AGY_HOOKS)" <<'JSON'
{
  "other-a": {"PreInvocation": [{"type": "command", "command": "./hooks/a.sh", "timeout": 5}]},
  "other-b": {"enabled": true, "PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "./hooks/b.sh"}]}]}
}
JSON
}

@test "install: agy hooks merge keeps every other named hook and adds the guard" {
  write_agy_hooks
  run_install
  [ "$status" -eq 0 ]
  run jq -r 'keys | join(",")' "$(AGY_HOOKS)"
  [ "$output" = "dotfiles-agent-guard,other-a,other-b" ]
  run jq -r '."other-b".PreToolUse[0].hooks[0].command, ."dotfiles-agent-guard".PreToolUse[0].hooks[0].command' "$(AGY_HOOKS)"
  [ "${lines[0]}" = "./hooks/b.sh" ]
  [ "${lines[1]}" = "~/.gemini/config/hooks/dotfiles-guard-agents.zsh" ]
  [ "$(find "$HOME/.gemini/config" -name 'hooks.json.bak-*' | wc -l | tr -d ' ')" = "1" ]
}

@test "install: agy hooks merge is idempotent" {
  write_agy_hooks
  run_install
  before=$(cat "$(AGY_HOOKS)")
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"hooks.json (unchanged)"* ]] || false
  [ "$(cat "$(AGY_HOOKS)")" = "$before" ]
  [ "$(find "$HOME/.gemini/config" -name 'hooks.json.bak-*' | wc -l | tr -d ' ')" = "1" ]
}

@test "install: without an agy hooks.json one is created with only the guard" {
  run_install
  [ "$status" -eq 0 ]
  run jq -r 'keys | join(",")' "$(AGY_HOOKS)"
  [ "$output" = "dotfiles-agent-guard" ]
}

@test "install: invalid agy hooks.json is left untouched and install fails" {
  mkdir -p "$HOME/.gemini/config"
  printf '{ not json' >"$(AGY_HOOKS)"
  run_install
  [ "$status" -ne 0 ]
  [ "$(cat "$(AGY_HOOKS)")" = "{ not json" ]
  [[ $output == *"agy hooks merge failed"* ]] || false
}

@test "install: existing Codex and agy rule files are backed up and replaced by links" {
  mkdir -p "$HOME/.codex" "$HOME/.gemini"
  echo old-codex >"$HOME/.codex/AGENTS.md"
  echo old-agy >"$HOME/.gemini/GEMINI.md"
  run_install
  [ "$status" -eq 0 ]
  [ "$HOME/.codex/AGENTS.md" -ef "$DOTFILES/agents/AGENTS.md" ]
  [ "$HOME/.config/dotfiles/AGENTS.md" -ef "$DOTFILES/agents/AGENTS.md" ]
  [ "$HOME/.gemini/GEMINI.md" -ef "$DOTFILES/agy/GEMINI.md" ]
  [ "$(cat "$HOME"/.codex/AGENTS.md.bak-*)" = "old-codex" ]
  [ "$(cat "$HOME"/.gemini/GEMINI.md.bak-*)" = "old-agy" ]
}

@test "install: agy's include path is where install.sh links the shared rules" {
  local inc
  inc=$(sed -n 's/^@\[[^]]*\](\(~\/[^)]*\))$/\1/p' "$DOTFILES/agy/GEMINI.md")
  [ -n "$inc" ]
  link_pairs | grep -qxF "agents/AGENTS.md	${inc/#\~/$HOME}"
}

@test "install: agy gets the rex-orchestrator skill from the source Claude's skill links to" {
  mkdir -p "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" "$HOME/.claude/skills"
  ln -s "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" "$HOME/.claude/skills/rex-orchestrator"
  run_install
  [ "$status" -eq 0 ]
  real=$(cd "$BATS_TEST_TMPDIR/skills-repo/rex-orchestrator" && pwd -P)
  [ "$(readlink "$HOME/.gemini/config/skills/rex-orchestrator")" = "$real" ]
  run_install
  [[ $output == *"ok   $HOME/.gemini/config/skills/rex-orchestrator"* ]] || false
}

@test "install: without Claude's rex-orchestrator skill agy's is skipped" {
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip $HOME/.claude/skills/rex-orchestrator not found"* ]] || false
  [ ! -e "$HOME/.gemini/config/skills/rex-orchestrator" ]
}

@test "install: old agy rule files get a note and are never deleted" {
  mkdir -p "$HOME/Desktop" "$HOME/.gemini"
  echo old >"$HOME/Desktop/antigravity-instructions.md"
  echo old >"$HOME/.gemini/SUBSCRIPTION-AGENTS.md"
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"note $HOME/Desktop/antigravity-instructions.md is no longer loaded by agy"* ]] || false
  [[ $output == *"note $HOME/.gemini/SUBSCRIPTION-AGENTS.md is no longer loaded by agy"* ]] || false
  [ "$(cat "$HOME/Desktop/antigravity-instructions.md")" = "old" ]
  [ "$(cat "$HOME/.gemini/SUBSCRIPTION-AGENTS.md")" = "old" ]
}

@test "install: --dry-run leaves agy's files alone" {
  write_agy_hooks
  before=$(cat "$(AGY_HOOKS)")
  run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ merge agy/hooks.fragment.json into $HOME/.gemini/config/hooks.json"* ]] || false
  [ "$(cat "$(AGY_HOOKS)")" = "$before" ]
  [ ! -e "$HOME/.gemini/GEMINI.md" ]
}

@test "install: an existing dotfiles-agent-guard entry is replaced whole, so enabled: false cannot survive" {
  write_agy_hooks
  jq '. + {"dotfiles-agent-guard": {"enabled": false, "Stop": [{"command": "./old.sh"}]}}' "$(AGY_HOOKS)" >"$BATS_TEST_TMPDIR/h.json"
  mv "$BATS_TEST_TMPDIR/h.json" "$(AGY_HOOKS)"
  run_install
  [ "$status" -eq 0 ]
  run jq -e --slurpfile f "$DOTFILES/agy/hooks.fragment.json" '."dotfiles-agent-guard" == $f[0]."dotfiles-agent-guard"' "$(AGY_HOOKS)"
  [ "$status" -eq 0 ]
  run jq -r 'keys | join(",")' "$(AGY_HOOKS)"
  [ "$output" = "dotfiles-agent-guard,other-a,other-b" ]
}

@test "install: the JSON merges never touch a file at the old fixed .tmp path and leave no temp file" {
  write_agy_hooks
  mkdir -p "$HOME/.claude"
  echo '{"model":"x"}' >"$(SETTINGS)"
  echo keep-hooks >"$(AGY_HOOKS).tmp"
  echo keep-settings >"$(SETTINGS).tmp"
  run_install
  [ "$status" -eq 0 ]
  [ "$(cat "$(AGY_HOOKS).tmp")" = "keep-hooks" ]
  [ "$(cat "$(SETTINGS).tmp")" = "keep-settings" ]
  [ -z "$(find "$HOME/.gemini/config" "$HOME/.claude" -name '*.merge.*')" ]
}

@test "install: the JSON merges keep the original file's mode" {
  write_agy_hooks
  mkdir -p "$HOME/.claude"
  echo '{"model":"x"}' >"$(SETTINGS)"
  chmod 600 "$(AGY_HOOKS)" "$(SETTINGS)"
  run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$(AGY_HOOKS)")" = "600" ]
  [ "$(file_mode "$(SETTINGS)")" = "600" ]
}

@test "install: a symlinked hooks.json gets the mode of the file it points to" {
  write_agy_hooks
  mv "$(AGY_HOOKS)" "$BATS_TEST_TMPDIR/real-hooks.json"
  chmod 600 "$BATS_TEST_TMPDIR/real-hooks.json"
  ln -s "$BATS_TEST_TMPDIR/real-hooks.json" "$(AGY_HOOKS)"
  run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$(AGY_HOOKS)")" = "600" ]
}

# make_gnu_stat: a stat in $BATS_TEST_TMPDIR/gnu that behaves like GNU's. It reads -f as "file
# system", prints a report, then fails on the format string it took for a path.
make_gnu_stat() {
  mkdir -p "$BATS_TEST_TMPDIR/gnu"
  cat >"$BATS_TEST_TMPDIR/gnu/stat" <<'STUB'
#!/bin/bash
if [[ " $* " == *" -f "* ]]; then echo "  File: \"$BATS_TEST_TMPDIR\" ID: 0 Namelen: 255 Type: apfs"; echo "stat: cannot read file system information for '%Lp'" >&2; exit 1; fi
if [[ " $* " == *" -c %a "* ]]; then exec /usr/bin/stat -L -f %Lp "${@: -1}"; fi
exec /usr/bin/stat "$@"
STUB
  chmod +x "$BATS_TEST_TMPDIR/gnu/stat"
}

@test "install: a GNU stat first on PATH does not break the mode lookup" {
  make_gnu_stat
  write_agy_hooks
  chmod 640 "$(AGY_HOOKS)"
  PATH="$BATS_TEST_TMPDIR/gnu:$PATH" run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$(AGY_HOOKS)")" = "640" ]
}

@test "install tests: file_mode prints only the mode with a GNU stat first on PATH" {
  make_gnu_stat
  echo x >"$BATS_TEST_TMPDIR/f"
  chmod 640 "$BATS_TEST_TMPDIR/f"
  PATH="$BATS_TEST_TMPDIR/gnu:$PATH" run file_mode "$BATS_TEST_TMPDIR/f"
  [ "$output" = "640" ]
}

@test "install: on Linux --brew drops casks and macos-only formulae from the Brewfile" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "brew $*" >> "%s"\ncat > "%s"\n' "$BATS_TEST_TMPDIR/calls" "$BATS_TEST_TMPDIR/used" > "$BATS_TEST_TMPDIR/bin/brew"
  chmod +x "$BATS_TEST_TMPDIR/bin/brew"
  DOTFILES_OS=linux-gnu PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --brew
  [ "$status" -eq 0 ]
  [[ $output == *"linux-gnu: casks and macos-only formulae skipped"* ]] || false
  grep -qx 'brew bundle --file=-' "$BATS_TEST_TMPDIR/calls"
  ! grep -qE '^[[:space:]]*cask[[:space:]]|# macos-only' "$BATS_TEST_TMPDIR/used" || false
  grep -qx 'brew "jj"' "$BATS_TEST_TMPDIR/used"
  grep -q '^tap "anomalyco/tap"' "$BATS_TEST_TMPDIR/used"
}

@test "install: on Linux --all skips the screenshot step" {
  fake_brew
  fake_screenshot_tools
  DOTFILES_OS=linux-gnu run_install --all
  [ "$status" -eq 0 ]
  [[ $output == *"skip --shottr: macOS only"* ]] || false
  ! grep -q 'activate -u' "$BATS_TEST_TMPDIR/calls" || false
}

@test "install: on Linux a failing brew bundle keeps its exit status and --dry-run runs nothing" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "brew $*" >> "%s"\ncat >/dev/null\nexit 42\n' "$BATS_TEST_TMPDIR/calls" > "$BATS_TEST_TMPDIR/bin/brew"
  chmod +x "$BATS_TEST_TMPDIR/bin/brew"
  DOTFILES_OS=linux-gnu PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --brew
  [ "$status" -eq 42 ]
  [[ $output == *"brew bundle failed (exit 42)"* ]] || false

  rm "$BATS_TEST_TMPDIR/calls"
  DOTFILES_OS=linux-gnu PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_install --dry-run --brew
  [ "$status" -eq 0 ]
  [[ $output == *"+ scripts/linux-brewfile.sh | brew bundle --file=-"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/calls" ]
}

@test "install: T3 Code antigravity provider links skills/plugins, preserves custom files, and skips hooks and non-profiles" {
  local prof1="$HOME/.t3/userdata/providers/antigravity/prof1"
  local prof2="$HOME/.t3/userdata/providers/antigravity/prof2"
  local nonprof="$HOME/.t3/userdata/providers/antigravity/not-a-profile"
  mkdir -p "$HOME/.agents/skills" "$HOME/.gemini/config/plugins" "$prof1/config" "$prof2/config" "$nonprof"
  printf '{"entries":[{"path":"/custom"}]}\n' > "$prof2/config/skills.json"

  before_home=$(home_listing)
  run_install --dry-run
  [ "$status" -eq 0 ]
  [ "$(home_listing)" = "$before_home" ]
  [ ! -e "$HOME/.gemini/config/skills.json" ]
  [ ! -e "$HOME/.gemini/config/plugins.json" ]

  run_install
  [ "$status" -eq 0 ]
  jq -e --arg p "$HOME/.agents/skills" '.entries == [{"path": $p}]' "$HOME/.gemini/config/skills.json"
  jq -e --arg p "$HOME/.gemini/config/plugins" '.entries == [{"path": $p}]' "$HOME/.gemini/config/plugins.json"
  [ "$(readlink "$prof1/config/skills.json")" = "$HOME/.gemini/config/skills.json" ]
  [ "$(readlink "$prof1/config/plugins.json")" = "$HOME/.gemini/config/plugins.json" ]
  [ ! -e "$prof1/config/hooks" ]
  [ ! -e "$prof1/config/hooks.json" ]
  [ ! -e "$nonprof/config" ]

  [ ! -L "$prof2/config/skills.json" ]
  jq -e '.entries == [{"path": "/custom"}]' "$prof2/config/skills.json"
  [ "$(readlink "$prof2/config/plugins.json")" = "$HOME/.gemini/config/plugins.json" ]
  [[ $output == *"skip $prof2/config/skills.json (provider-specific file)"* ]] || false

  before_backups=$(count_backups)
  run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [[ $output != *"+ ln -s"* ]] || false
}

@test "install: preserves a non-wrapper executable at ~/.local/bin/gh while replacing an unlinked wrapper copy" {
  mkdir -p "$HOME/.local/bin"
  printf '#!/bin/sh\necho real-gh-binary\n' > "$HOME/.local/bin/gh"
  chmod +x "$HOME/.local/bin/gh"

  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip $HOME/.local/bin/gh: existing executable is not the dotfiles gh wrapper"* ]] || false
  [ ! -L "$HOME/.local/bin/gh" ]
  grep -qx 'echo real-gh-binary' "$HOME/.local/bin/gh"
  local gh_backups=("$HOME/.local/bin"/gh.bak-*)
  [ ! -e "${gh_backups[0]}" ]

  printf '#!/bin/bash\n# DOTFILES_GH_WRAPPER\necho old-copy\n' > "$HOME/.local/bin/gh"
  chmod +x "$HOME/.local/bin/gh"
  run_install
  [ "$status" -eq 0 ]
  [ -L "$HOME/.local/bin/gh" ]
  [[ $HOME/.local/bin/gh -ef $DOTFILES/bin/gh ]] || false
  gh_backups=("$HOME/.local/bin"/gh.bak-*)
  [ "${#gh_backups[@]}" -eq 1 ]
  [ -f "${gh_backups[0]}" ]
}

# fake_openinterminal_tools: stub open, defaults, pluginkit and lsregister so tests never touch the
# real LaunchServices, cfprefsd or FinderSync databases.
fake_openinterminal_tools() {
  local app="$BATS_TEST_TMPDIR/OpenInTerminal.app"
  mkdir -p "$app/Contents/PlugIns/OpenInTerminalFinderExtension.appex" "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/open" <<EOF
#!/bin/sh
echo "open \$*" >> "$BATS_TEST_TMPDIR/oit-calls"
[ "\${STUB_OPEN_NO_CONTAINER:-0}" = "1" ] && exit 1
mkdir -p "\$HOME/Library/Group Containers/group.wang.jianing.app.OpenInTerminal" \
         "\$HOME/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension"
printf 'on openApp(argv)\nend openApp\n' > "\$HOME/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension/generalScript.scpt"
EOF
  cat > "$BATS_TEST_TMPDIR/bin/defaults" <<EOF
#!/bin/sh
echo "defaults \$*" >> "$BATS_TEST_TMPDIR/oit-calls"
if [ -n "\${STUB_DEFAULTS_FAIL_KEY:-}" ]; then
  case " \$* " in
    *" \$STUB_DEFAULTS_FAIL_KEY "*) exit 1 ;;
  esac
fi
exit "\${STUB_DEFAULTS_EXIT:-0}"
EOF
  cat > "$BATS_TEST_TMPDIR/bin/pluginkit" <<EOF
#!/bin/sh
echo "pluginkit \$*" >> "$BATS_TEST_TMPDIR/oit-calls"
if [ "\$1" = "-m" ] && [ "\${STUB_PLUGINKIT_ENABLED:-1}" = "1" ]; then
  echo "+    wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension(2.3.9)"
fi
EOF
  cat > "$BATS_TEST_TMPDIR/bin/lsregister" <<EOF
#!/bin/sh
echo "lsregister \$*" >> "$BATS_TEST_TMPDIR/oit-calls"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/"{open,defaults,pluginkit,lsregister}
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export DOTFILES_OPENINTERMINAL_APP="$app"
  export DOTFILES_LSREGISTER="$BATS_TEST_TMPDIR/bin/lsregister"
  export DOTFILES_OIT_POLL_SLEEP=0
}

@test "install: configures OpenInTerminal on macOS idempotently with FirstSetup last and pluginkit" {
  fake_openinterminal_tools
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [[ $output == *"== OpenInTerminal (Finder context menu)"* ]] || false
  [[ $output == *"ok   OpenInTerminal configured (Zed on top-level Finder menu, extension enabled)"* ]] || false

  grep -qx "lsregister -f $DOTFILES_OPENINTERMINAL_APP" "$BATS_TEST_TMPDIR/oit-calls"
  grep -qx "open -g -j -a $DOTFILES_OPENINTERMINAL_APP" "$BATS_TEST_TMPDIR/oit-calls"
  for key_check in \
    "DefaultEditor -string Zed" \
    "HideContextMenuItems -bool false" \
    "ContextMenuUseSubmenu -bool false" \
    "CustomMenuApplyToContext -bool true" \
    "CustomMenuIconOption -string original" \
    "PathEscapeOption -bool true" \
    "CustomMenuOptions -data 5b7b226e616d65223a225a6564222c2262756e646c654964223a22222c2274797065223a22656469746f72227d5d" \
    "FirstSetup -bool true"; do
    grep -qx "defaults -container group.wang.jianing.app.OpenInTerminal write group.wang.jianing.app.OpenInTerminal $key_check" "$BATS_TEST_TMPDIR/oit-calls" ||
      { echo "missing defaults write: $key_check"; return 1; }
  done
  local last_default
  last_default=$(grep '^defaults ' "$BATS_TEST_TMPDIR/oit-calls" | tail -1)
  [ "$last_default" = "defaults -container group.wang.jianing.app.OpenInTerminal write group.wang.jianing.app.OpenInTerminal FirstSetup -bool true" ]
  # DefaultTerminal is left as it is.
  ! grep -q 'DefaultTerminal' "$BATS_TEST_TMPDIR/oit-calls" || false
  grep -qx "pluginkit -a $DOTFILES_OPENINTERMINAL_APP/Contents/PlugIns/OpenInTerminalFinderExtension.appex" "$BATS_TEST_TMPDIR/oit-calls"
  grep -qx "pluginkit -e use -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension" "$BATS_TEST_TMPDIR/oit-calls"

  # Second run sees the provisioned container and generalScript.scpt, skips open, and creates no backups.
  : > "$BATS_TEST_TMPDIR/oit-calls"
  local before_backups
  before_backups=$(count_backups)
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  ! grep -q '^open ' "$BATS_TEST_TMPDIR/oit-calls" || false
  grep -qx "lsregister -f $DOTFILES_OPENINTERMINAL_APP" "$BATS_TEST_TMPDIR/oit-calls"
  grep -qx "pluginkit -e use -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension" "$BATS_TEST_TMPDIR/oit-calls"
}

@test "install: OpenInTerminal warns and continues on missing container, partial write failure and TCC block" {
  fake_openinterminal_tools
  STUB_OPEN_NO_CONTAINER=1 STUB_DEFAULTS_EXIT=1 STUB_PLUGINKIT_ENABLED=0 DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  grep -qx "open -g -j -a $DOTFILES_OPENINTERMINAL_APP" "$BATS_TEST_TMPDIR/oit-calls"
  [[ $output == *"skip OpenInTerminal defaults: launch $DOTFILES_OPENINTERMINAL_APP once to initialize group.wang.jianing.app.OpenInTerminal, then re-run"* ]] || false
  [[ $output == *"note OpenInTerminal Finder extension is off:"* ]] || false
  grep -qx "pluginkit -e use -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension" "$BATS_TEST_TMPDIR/oit-calls"

  : > "$BATS_TEST_TMPDIR/oit-calls"
  mkdir -p "$HOME/Library/Group Containers/group.wang.jianing.app.OpenInTerminal" \
           "$HOME/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension"
  : > "$HOME/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension/generalScript.scpt"
  STUB_DEFAULTS_FAIL_KEY=CustomMenuOptions STUB_PLUGINKIT_ENABLED=1 DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  grep -q 'DefaultEditor -string Zed' "$BATS_TEST_TMPDIR/oit-calls"
  ! grep -q 'FirstSetup -bool true' "$BATS_TEST_TMPDIR/oit-calls" || false
  [[ $output == *"skip OpenInTerminal defaults: macOS blocked non-interactive access to group.wang.jianing.app.OpenInTerminal"* ]] || false
  [[ $output != *"note OpenInTerminal Finder extension is off:"* ]] || false
}

@test "install: removes the retired Ghostty link into the repo and keeps any other Ghostty config" {
  copy_repo
  mkdir -p "$HOME/.config/ghostty"
  ln -s "$DOTFILES/ghostty/config" "$HOME/.config/ghostty/config"
  run_install
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.config/ghostty/config" ]
  ln -s "$BATS_TEST_TMPDIR/mine" "$HOME/.config/ghostty/config"
  run_install
  [ "$status" -eq 0 ]
  [ -L "$HOME/.config/ghostty/config" ]
}

@test "install: runs rex skill setup, prints it on --dry-run, and skips without rex" {
  printf '#!/bin/sh\necho "rex $*" >> "%s"\n' "$BATS_TEST_TMPDIR/rex-calls" > "$BATS_TEST_TMPDIR/rex"
  chmod +x "$BATS_TEST_TMPDIR/rex"
  DOTFILES_REX_BIN="$BATS_TEST_TMPDIR/rex" run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ rex skill setup"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/rex-calls" ]
  DOTFILES_REX_BIN="$BATS_TEST_TMPDIR/rex" run_install
  [ "$status" -eq 0 ]
  grep -qx 'rex skill setup' "$BATS_TEST_TMPDIR/rex-calls"
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip rex not found"* ]] || false
}

@test "install: OpenInTerminal respects --dry-run and skips on Linux" {
  fake_openinterminal_tools
  DOTFILES_OS=darwin24 run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ configure OpenInTerminal (group.wang.jianing.app.OpenInTerminal, wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension)"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/oit-calls" ]
  [ ! -e "$HOME/Library/Application Scripts" ]

  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [[ $output != *"OpenInTerminal"* ]] || false
  [ ! -e "$BATS_TEST_TMPDIR/oit-calls" ]
}

@test "install: T3 themes install as regular files, replace symlinks, stamp environment-id, and stay idempotent" {
  local tdir="$HOME/.t3/userdata/themes"
  mkdir -p "$tdir"
  printf '{"old":true}\n' > "$BATS_TEST_TMPDIR/old-remote.json"
  ln -s "$BATS_TEST_TMPDIR/old-remote.json" "$tdir/env-remote.json"
  ln -s "/no/such/theme.json" "$tdir/env-local-primary.json"

  before_home=$(home_listing)
  run_install --dry-run
  [ "$status" -eq 0 ]
  [ "$(home_listing)" = "$before_home" ]
  [[ $output == *"+ mv $tdir/env-remote.json $tdir/env-remote.json.bak-"* ]] || false
  [[ $output == *"+ write $tdir/env-local-secondary.json"* ]] || false

  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  for id in env-local-primary env-local-secondary env-remote ink-meridian-primary ink-meridian-secondary ink-meridian-remote; do
    [ -f "$tdir/$id.json" ]
    [ ! -L "$tdir/$id.json" ]
    jq -e '.version == 1 and .appearance == "dark" and (.colors | length == 61)' "$tdir/$id.json" >/dev/null
    grep -q '00000000-0000-0000-0000-000000000000:' "$tdir/$id.json"
  done
  [ -L "$tdir"/env-remote.json.bak-* ]
  [ -L "$tdir"/env-local-primary.json.bak-* ]
  [ "$(cat "$BATS_TEST_TMPDIR/old-remote.json")" = '{"old":true}' ]
  # macOS merges server/client fragments without setting defaultTheme when DOTFILES_T3_THEME is unset, and creates missing keybindings.json.
  jq -e '(.defaultTheme // "") == "" and .fastWorktreeCheckout == true and .idleCompaction == "onReturn" and .removeAgentCreditsOnMerge == true' "$HOME/.t3/userdata/settings.json" >/dev/null
  jq -e '.chatWidth == "wide" and .persistComposerContextStrip == true and .speechTranslateToEnglish == true and (.speechCustomWords | length == 14)' "$HOME/.t3/userdata/client-settings.json" >/dev/null
  jq -e 'length == 11' "$HOME/.t3/userdata/keybindings.json" >/dev/null

  # Stamping local environment-id replaces the placeholder across all 3 files once, then idempotent.
  printf '11111111-2222-3333-4444-555555555555\n' > "$HOME/.t3/userdata/environment-id"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  for id in env-local-primary env-local-secondary env-remote ink-meridian-primary ink-meridian-secondary ink-meridian-remote; do
    grep -q '11111111-2222-3333-4444-555555555555:' "$tdir/$id.json"
    ! grep -q '00000000-0000-0000-0000-000000000000' "$tdir/$id.json" || false
  done

  before_backups=$(count_backups)
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [[ $output == *"$tdir/env-local-primary.json (unchanged)"* ]] || false
}

@test "install: Linux sets defaultTheme=env-remote when unset, preserves existing, and honors DOTFILES_T3_THEME" {
  local sfile="$HOME/.t3/userdata/settings.json"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  jq -e '.defaultTheme == "env-remote" and (.defaultThemeSetAt | length > 0) and .fastWorktreeCheckout == true and .idleCompaction == "onReturn"' "$sfile" >/dev/null
  [ ! -e "$HOME/.t3/userdata/client-settings.json" ]

  local first_ts before_backups
  first_ts=$(jq -r '.defaultThemeSetAt' "$sfile")
  before_backups=$(count_backups)
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [ "$(jq -r '.defaultThemeSetAt' "$sfile")" = "$first_ts" ]
  [[ $output == *"$sfile (unchanged)"* ]] || false

  # Existing non-empty defaultTheme on Linux stays untouched.
  printf '{"defaultTheme":"env-local-secondary","linkedEnvironmentsEnabled":true}\n' > "$sfile"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  jq -e '.defaultTheme == "env-local-secondary" and .linkedEnvironmentsEnabled == true' "$sfile" >/dev/null

  # Explicit DOTFILES_T3_THEME overrides defaultTheme on macOS and stays idempotent.
  DOTFILES_OS=darwin24 DOTFILES_T3_THEME=env-local-primary run_install
  [ "$status" -eq 0 ]
  jq -e '.defaultTheme == "env-local-primary" and .linkedEnvironmentsEnabled == true' "$sfile" >/dev/null

  before_backups=$(count_backups)
  DOTFILES_OS=darwin24 DOTFILES_T3_THEME=env-local-primary run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [[ $output == *"$sfile (unchanged)"* ]] || false

  # Ink Meridian selection is accepted via DOTFILES_T3_THEME too.
  DOTFILES_OS=darwin24 DOTFILES_T3_THEME=ink-meridian-primary run_install
  [ "$status" -eq 0 ]
  jq -e '.defaultTheme == "ink-meridian-primary" and .linkedEnvironmentsEnabled == true' "$sfile" >/dev/null
}

@test "install: rejects invalid DOTFILES_T3_THEME and leaves invalid T3 settings.json untouched" {
  before_home=$(home_listing)
  DOTFILES_T3_THEME=no-such-theme run_install
  [ "$status" -eq 2 ]
  [[ $output == *"unknown DOTFILES_T3_THEME: no-such-theme"* ]] || false
  [ "$(home_listing)" = "$before_home" ]

  mkdir -p "$HOME/.t3/userdata"
  printf '{ bad json' > "$HOME/.t3/userdata/settings.json"
  DOTFILES_T3_THEME=env-local-primary run_install
  [ "$status" -eq 1 ]
  [[ $output == *"T3 settings merge failed"* ]] || false
  [ "$(cat "$HOME/.t3/userdata/settings.json")" = '{ bad json' ]
}

@test "install: T3 themes have no nested :has(), preserve 0600 modes, replace dirs, handle backup collisions, and ignore bad environment-id" {
  python3 - "$DOTFILES/t3/themes" <<'PY'
import glob, json, os, re, sys
themes_dir = sys.argv[1]

def lum(h):
    h = h.lstrip("#")
    rgb = [int(h[i:i+2], 16) / 255.0 for i in (0, 2, 4)]
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in rgb]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]
def cr(a, b):
    l1, l2 = sorted([lum(a), lum(b)], reverse=True)
    return (l1 + 0.05) / (l2 + 0.05)

def mix(fg, bg, weight):
    channels = (
        round(weight * int(fg[i:i+2], 16) + (1 - weight) * int(bg[i:i+2], 16))
        for i in (1, 3, 5)
    )
    return "#" + "".join(f"{channel:02X}" for channel in channels)

expected_hosts = {
    "env-local-primary.json": ["#79C0F1", "#D4A3DF", "#DDAE6C"],
    "env-local-secondary.json": ["#D4A3DF", "#79C0F1", "#DDAE6C"],
    "env-remote.json": ["#DDAE6C", "#79C0F1", "#DDAE6C"],
    "ink-meridian-primary.json": ["#87CEE2", "#BDA3EC", "#E9C78C"],
    "ink-meridian-secondary.json": ["#BDA3EC", "#87CEE2", "#E9C78C"],
    "ink-meridian-remote.json": ["#E9C78C", "#87CEE2", "#E9C78C"],
}
paths = sorted(glob.glob(os.path.join(themes_dir, "*.json")))
assert [os.path.basename(p) for p in paths] == sorted(expected_hosts)

for p in paths:
    d = json.load(open(p))
    assert len(d["colors"]) == 61
    css = d["css"]
    i = 0
    while True:
        idx = css.find(":has(", i)
        if idx == -1:
            break
        depth, j, in_str = 1, idx + 5, None
        while j < len(css) and depth > 0:
            ch = css[j]
            if in_str:
                if ch == "\\" and j + 1 < len(css):
                    j += 2; continue
                if ch == in_str: in_str = None
            else:
                if ch in ('"', "'"): in_str = ch
                elif ch == "(": depth += 1
                elif ch == ")": depth -= 1
            j += 1
        assert depth == 0
        assert ":has(" not in css[idx + 5 : j - 1], f"nested :has() in {p}"
        i = j
    c = d["colors"]
    assert cr(c["text"], c["canvas"]) >= 7.0
    assert min(cr("#737373", c[bg]) for bg in ("canvas", "surface", "surfaceRaised", "surfaceOverlay")) >= 3.0
    assert "@media (prefers-reduced-motion: no-preference)" in css
    assert cr(c["textMuted"], c["surfaceOverlay"]) >= 4.5
    assert cr(c["placeholder"], c["surfaceOverlay"]) >= 4.5
    assert cr(c["accentForeground"], c["accent"]) >= 4.5
    assert cr(c["messageActionForeground"], c["messageAction"]) >= 4.5
    assert cr(c["codeBackground"], c["canvas"]) >= 1.04
    min_code_cr = 16.0 if os.path.basename(p).startswith("env-") else 11.5
    assert cr(c["codeForeground"], c["codeBackground"]) >= min_code_cr, p
    assert "00000000-0000-0000-0000-000000000000:" in css
    assert "inset 0 -3px 0 color-mix(in srgb, var(--host-color)" in css
    assert "inset 3px 0 0 var(--selected-host-color)" in css
    assert 'input[aria-hidden="true"][value="env:00000000-0000-0000-0000-000000000000"]' in css
    assert 'input[aria-hidden="true"][value="action:auto"]' in css
    host_colors = [
        line.split(":", 1)[1].strip().rstrip(";")
        for line in css.splitlines()
        if line.strip().startswith("--host-color:")
    ]
    local, other_mac, remote = expected_hosts[os.path.basename(p)]
    assert host_colors == [local, other_mac, remote, remote, local, other_mac, remote, "var(--muted-foreground)"], (p, host_colors)
    trigger = '[data-composer-shortcut~="composer.host"]'
    assert f'.dark [data-thread-details-card] {trigger} [data-composer-label-motion]' in css
    mix_weight = r"color-mix\(in srgb, var\(--host-color\) (\d+)%, var\(--background\)\)"
    picker = re.search(rf"\.dark {re.escape(trigger)} \{{([^}}]+)\}}", css)[1]
    hover = re.search(rf"\.dark {re.escape(trigger)}:hover \{{([^}}]+)\}}", css)[1]
    resting_weight = int(re.search(rf"background-color: {mix_weight}", picker)[1]) / 100
    hover_weight = int(re.search(rf"background-color: {mix_weight}", hover)[1]) / 100
    border_weight = int(re.search(rf"border: 1px solid {mix_weight}", picker)[1]) / 100
    header_weight = int(re.search(r"inset 0 -3px 0 color-mix\(in srgb, var\(--host-color\) (\d+)%, transparent\)", css)[1]) / 100
    row_weights = re.findall(r"background-color: color-mix\(in srgb, var\(--selected-host-color\) (\d+)%, var\(--sidebar\)\)", css)
    assert len(row_weights) == 3 and len(set(row_weights)) == 1
    row_weight = int(row_weights[0]) / 100
    for host in (*expected_hosts[os.path.basename(p)], c["textMuted"]):
        border = mix(host, c["canvas"], border_weight)
        assert cr(mix(host, c["canvas"], header_weight), c["canvas"]) >= 3.0
        assert cr(c["text"], mix(host, c["sidebar"], row_weight)) >= 7.0
        for tint in (resting_weight, hover_weight):
            surface = mix(host, c["canvas"], tint)
            assert cr(c["text"], surface) >= 7.0
            assert cr(border, surface) >= 3.0
    assert "[data-thread-details-card] [data-composer-context-control]" in css
    assert '[data-composer-context-control]:not([data-composer-shortcut~="composer.host"]) svg:is(.lucide-cloud, .lucide-server)' in css
    assert '.dark [data-thread-item^="00000000-0000-0000-0000-000000000000:"] div[role="button"][aria-current="page"]' in css
    assert '.dark [data-thread-item]:not([data-thread-item^="00000000-0000-0000-0000-000000000000:"]) div[role="button"][aria-current="page"]' in css
    assert ":is(.chat-markdown, .composer-tiptap) .chat-markdown-codeblock" in css
    assert '[data-timeline-row-kind="work"]' in css
    assert ".chat-markdown table" in css
    assert "max-width: 72ch;" in css
    assert ':is(ul, ol, blockquote, div[role="note"]):not(:has(.chat-markdown-codeblock, .chat-markdown-table-container))' in css
    assert "--app-scrollbar-thumb: #737373;" in css
    assert "--app-scrollbar-thumb-hover: #8F8F8F;" in css
    for bad in ("\\", "url(", "image-set(", "src("):
        assert bad not in css.lower(), (p, bad)

t3_dir = os.path.dirname(themes_dir)
sfrag = json.load(open(os.path.join(t3_dir, "settings.fragment.json")))
assert isinstance(sfrag, dict) and sfrag["fastWorktreeCheckout"] is True
assert sfrag["idleCompaction"] == "onReturn" and "defaultTheme" not in sfrag
assert sfrag["continueThreadsAfterServerUpdate"] is True
assert sfrag["sidebarAutoSettleOnMerge"] is True and sfrag["sidebarAutoSettleAfterDays"] == 7
assert len(sfrag["favorites"]) == 5

cfrag = json.load(open(os.path.join(t3_dir, "client-settings.fragment.json")))
assert isinstance(cfrag, dict) and cfrag["chatWidth"] == "wide"
assert cfrag["diffLayout"] == "split" and cfrag["diffFilesCollapsed"] is False
assert cfrag["timestampFormat"] == "24-hour" and "favorites" not in cfrag
words = cfrag["speechCustomWords"]
assert 1 <= len(words) <= 100
seen = set()
for entry in words:
    assert 1 <= len(entry["term"]) <= 50 and len(entry["aliases"]) <= 8
    for raw in [entry["term"], *entry["aliases"]]:
        norm = raw.strip().lower()
        assert 1 <= len(raw) <= 50 and norm not in seen, raw
        seen.add(norm)

kfrag = json.load(open(os.path.join(t3_dir, "keybindings.fragment.json")))
assert isinstance(kfrag, list) and len(kfrag) == 11
for item in kfrag:
    assert isinstance(item["key"], str) and item["key"]
    assert set(item["key"].lower().split("+")[:-1]) != {"alt", "shift"}, item
    assert isinstance(item["command"], str) and item["command"]
    assert isinstance(item["when"], str) and item["when"].startswith("!terminalFocus")

def norm_chord(raw, is_mac):
    mod = "cmd" if is_mac else "ctrl"
    parts = [mod if p in ("mod", "cmdorctrl") else p for p in raw.lower().split("+")]
    return (*sorted(parts[:-1]), parts[-1])

builtin_specs = [
    *(f"mod+shift+{k}" for k in "bcdefghjklmnopstx"),
    *(f"mod+alt+{k}" for k in "abn"),
    "mod+alt+enter",
    "mod+alt+shift+a",
    "mod+enter",
    "ctrl+alt+[",
    "ctrl+alt+]",
    *(f"mod+{k}" for k in "bjktw123456789"),
    "cmdorctrl+r",
    "cmdorctrl+w",
    "cmdorctrl+,",
    "shift+cmdorctrl+r",
    "shift+cmdorctrl+v",
]
for is_mac in (True, False):
    active = [
        item for item in kfrag
        if "isMac" not in item["when"] or ("!isMac" not in item["when"]) == is_mac
    ]
    assert len(active) == 7 and len({item["command"] for item in active}) == 7
    active_chords = {norm_chord(item["key"], is_mac) for item in active}
    assert len(active_chords) == 7
    reserved = {norm_chord(spec, is_mac) for spec in builtin_specs}
    if not is_mac:
        reserved.add(norm_chord("ctrl+alt+t", False))
    assert active_chords.isdisjoint(reserved), (is_mac, active_chords & reserved)
PY

  # Fresh install creates ~/.t3/userdata at mode 700.
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$HOME/.t3/userdata")" = "700" ]

  local tdir="$HOME/.t3/userdata/themes"
  rm -rf "$tdir"
  mkdir -p "$tdir/env-local-secondary.json"
  printf 'keep\n' > "$tdir/env-local-secondary.json/old.txt"
  printf '{"old":true}\n' > "$tdir/env-local-primary.json"
  chmod 600 "$tdir/env-local-primary.json"

  # Symlinked or invalid environment-id must be ignored so the placeholder remains intact.
  printf '22222222-3333-4444-5555-666666666666\n' > "$BATS_TEST_TMPDIR/env-id-real"
  ln -sf "$BATS_TEST_TMPDIR/env-id-real" "$HOME/.t3/userdata/environment-id"
  # Fixed date stub guarantees deterministic same-second backup collision testing.
  printf '#!/bin/sh\necho 20261201-120000\n' > "$BATS_TEST_TMPDIR/bin/date"
  chmod +x "$BATS_TEST_TMPDIR/bin/date"

  PATH="$BATS_TEST_TMPDIR/bin:$PATH" DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$tdir/env-local-primary.json")" = "600" ]
  [ -f "$tdir/env-local-primary.json.bak-20261201-120000" ]
  [ "$(file_mode "$tdir/env-local-primary.json.bak-20261201-120000")" = "600" ]
  [ -f "$tdir/env-local-secondary.json" ]
  [ ! -d "$tdir/env-local-secondary.json" ]
  [ "$(cat "$tdir/env-local-secondary.json.bak-20261201-120000/old.txt")" = "keep" ]
  grep -q '00000000-0000-0000-0000-000000000000:' "$tdir/env-local-primary.json"

  # Regular malformed and internal-whitespace UUIDs must not stamp the themes.
  rm -f "$HOME/.t3/userdata/environment-id"
  printf 'not-a-uuid\n' > "$HOME/.t3/userdata/environment-id"
  printf '{"old":2}\n' > "$tdir/env-local-primary.json"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ -f "$tdir/env-local-primary.json.bak-20261201-120000.1" ]
  [ "$(cat "$tdir/env-local-primary.json.bak-20261201-120000")" = '{"old":true}' ]
  [ "$(cat "$tdir/env-local-primary.json.bak-20261201-120000.1")" = '{"old":2}' ]
  grep -q '00000000-0000-0000-0000-000000000000:' "$tdir/env-local-primary.json"

  printf '11111111-2222 3333-4444-555555555555\n' > "$HOME/.t3/userdata/environment-id"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  grep -q '00000000-0000-0000-0000-000000000000:' "$tdir/env-local-primary.json"
}

@test "install: Linux implicit defaultTheme skips FIFO, dir, symlink, and lenient settings.json while explicit DOTFILES_T3_THEME rejects them" {
  local sfile="$HOME/.t3/userdata/settings.json"

  DOTFILES_OS=linux-gnu run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ merge defaultTheme=env-remote into $sfile (when unset)"* ]] || false

  mkdir -p "$HOME/.t3/userdata"
  python3 -c 'import os,sys; os.mkfifo(sys.argv[1])' "$sfile"
  DOTFILES_OS=linux-gnu run python3 -c '
import subprocess, sys
p = subprocess.run([sys.argv[1]], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
sys.stdout.write(p.stdout); sys.stderr.write(p.stderr); sys.exit(p.returncode)
' "$DOTFILES/install.sh"
  [ "$status" -eq 0 ]
  [[ $output == *"not a regular file"* ]] || false
  [ -p "$sfile" ]

  DOTFILES_OS=linux-gnu DOTFILES_T3_THEME=env-local-primary run python3 -c '
import subprocess, sys
p = subprocess.run([sys.argv[1]], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
sys.stdout.write(p.stdout); sys.stderr.write(p.stderr); sys.exit(p.returncode)
' "$DOTFILES/install.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"T3 settings merge failed"* ]] || false
  [ -p "$sfile" ]

  rm -f "$sfile"
  mkdir -p "$sfile"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [[ $output == *"not a regular file"* ]] || false
  [ -d "$sfile" ]
  [ -z "$(ls -A "$sfile")" ]

  DOTFILES_OS=linux-gnu DOTFILES_T3_THEME=env-local-primary run_install
  [ "$status" -eq 1 ]
  [[ $output == *"T3 settings merge failed"* ]] || false
  [ -d "$sfile" ]
  [ -z "$(ls -A "$sfile")" ]

  rmdir "$sfile"
  printf '// comment\n{"defaultTheme":"iris",}\n' > "$BATS_TEST_TMPDIR/real-settings.json"
  ln -s "$BATS_TEST_TMPDIR/real-settings.json" "$sfile"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [[ $output == *"not a regular file"* ]] || false
  [ -L "$sfile" ]

  rm -f "$sfile"
  cp "$BATS_TEST_TMPDIR/real-settings.json" "$sfile"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [[ $output == *"not a valid JSON object, leaving untouched"* ]] || false
  [[ $(cat "$sfile") == *"// comment"* ]] || false

  # Linux skips implicit defaultTheme on desktop-owned userdata while merging server/client fragments, and warns/skips obstructed themes dir.
  rm -f "$sfile" "$HOME/.t3/userdata/client-settings.json"
  echo '{}' > "$HOME/.t3/userdata/desktop-settings.json"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  jq -e '(.defaultTheme // "") == "" and .fastWorktreeCheckout == true' "$sfile" >/dev/null
  jq -e '.chatWidth == "wide" and .speechTranslateToEnglish == true' "$HOME/.t3/userdata/client-settings.json" >/dev/null

  rm -rf "$HOME/.t3/userdata/themes"
  printf 'blocker\n' > "$HOME/.t3/userdata/themes"
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [[ $output == *"is not a directory"* ]] || false
  [ -f "$HOME/.t3/userdata/themes" ]
  DOTFILES_T3_THEME=env-local-primary run_install
  [ "$status" -eq 1 ]
  [[ $output == *"is not a directory"* ]] || false
}

@test "install: keeps T3 voice dictionaries that cannot be merged safely" {
  local cfile="$HOME/.t3/userdata/client-settings.json"
  mkdir -p "${cfile%/*}"

  jq -n '{speechCustomWords: [range(100) | {term: ("local" + tostring), aliases: []}]}' > "$cfile"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  jq -e '.chatWidth == "wide" and (.speechCustomWords | length == 100 and .[0].term == "local0")' "$cfile" >/dev/null

  jq -n '{speechCustomWords: [{term: "In\u212A Meridian", aliases: ["\uFEFFT3"]}]}' > "$cfile"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  jq -e '.chatWidth == "wide" and .speechCustomWords == [{term: "In\u212A Meridian", aliases: ["\uFEFFT3"]}]' "$cfile" >/dev/null
}

@test "install: merges T3 client-settings, server settings, and existing keybindings idempotently with safety guards" {
  local udir="$HOME/.t3/userdata"
  local cfile="$udir/client-settings.json"
  local kfile="$udir/keybindings.json"
  mkdir -p "$udir"

  cat > "$udir/settings.json" <<'EOF'
{"favorites":[{"provider":"codex","model":"gpt-6.2-sol"},{"provider":"antigravity","model":"gemini-4-neon"},{"provider":"antigravity","model":"gemini-4-neon"}]}
EOF
  cat > "$cfile" <<'EOF'
{"voiceMicrophone":"Built-in","favorites":[{"provider":"codex","model":"gpt-6.2-sol"},{"provider":"antigravity","model":"gemini-4-neon"}],"speechCustomWords":[{"term":"t3","aliases":["old alias"]},{"term":"MyCustom","aliases":["my custom"]}]}
EOF
  chmod 600 "$cfile"

  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$cfile")" = "600" ]
  [ -f "$udir"/client-settings.json.bak-* ]
  [ "$(file_mode "$udir"/client-settings.json.bak-*)" = "600" ]
  jq -e '.continueThreadsAfterServerUpdate == true and .sidebarAutoSettleOnMerge == true and .sidebarAutoSettleAfterDays == 7 and (.favorites | length == 6 and .[0].model == "claude-opus-5-5" and .[1].model == "gpt-6.2-sol" and .[5].model == "gemini-4-neon")' "$udir/settings.json" >/dev/null
  jq -e '.voiceMicrophone == "Built-in" and .diffLayout == "split" and .diffFilesCollapsed == false and .timestampFormat == "24-hour" and (.favorites | length == 2 and .[0].model == "gpt-6.2-sol" and .[1].model == "gemini-4-neon") and .chatWidth == "wide" and .fontFamilyCode != "" and (.speechCustomWords | length == 15)' "$cfile" >/dev/null
  jq -e '(.speechCustomWords | map([.term] + .aliases) | flatten | map(ascii_downcase)) as $all | ($all | length) == ($all | unique | length)' "$cfile" >/dev/null
  jq -e 'length == 11 and any(.[]; .command == "script.check.run" and .key == "ctrl+shift+r" and .when == "!terminalFocus && isMac") and any(.[]; .command == "script.check.run" and .key == "ctrl+alt+r" and .when == "!terminalFocus && !isMac") and any(.[]; .command == "composer.cycleHost" and .key == "ctrl+shift+h" and .when == "!terminalFocus && isMac") and any(.[]; .command == "rightPanel.toggleMaximized" and .key == "ctrl+shift+b" and .when == "!terminalFocus && isMac")' "$kfile" >/dev/null

  local before_backups
  before_backups=$(count_backups)
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [[ $output == *"$cfile (unchanged)"* ]] || false

  # Unmigrated server settings (favorites null or absent) migrate legacy client-only favorites, and an empty client-settings.json does not break settings.json.
  printf '{"favorites":null}\n' > "$udir/settings.json"
  cat > "$cfile" <<'EOF'
{"favorites":[{"provider":"antigravity","model":"gemini-4-carbon"},{"provider":"antigravity","model":"gemini-4-neon"}]}
EOF
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  jq -e '.favorites | length == 6 and .[0].model == "claude-opus-5-5" and .[5].model == "gemini-4-neon"' "$udir/settings.json" >/dev/null

  : > "$cfile"
  rm -f "$udir/settings.json"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  jq -e '.favorites | length == 5 and .[0].model == "claude-opus-5-5"' "$udir/settings.json" >/dev/null
  jq -e '.chatWidth == "wide"' "$cfile" >/dev/null

  # An empty keybindings array is populated with the custom bindings.
  printf '[]\n' > "$kfile"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  jq -e 'length == 11' "$kfile" >/dev/null

  # Populated keybindings array keeps unrelated entries, replaces matching commands across when conditions, preserves mode, and stays idempotent.
  cat > "$kfile" <<'EOF'
[{"key":"mod+b","command":"sidebar.toggle"},{"key":"ctrl+alt+shift+h","command":"composer.cycleHost","when":"!terminalFocus"},{"key":"ctrl+x","command":"thread.stop","when":"!terminalFocus"}]
EOF
  rm -f "$kfile".bak-*
  chmod 600 "$kfile"

  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(file_mode "$kfile")" = "600" ]
  [ -f "$udir"/keybindings.json.bak-* ]
  [ "$(file_mode "$udir"/keybindings.json.bak-*)" = "600" ]
  jq -e 'length == 12 and (map(select(.command == "sidebar.toggle")) | length == 1) and (map(select(.command == "composer.cycleHost")) | length == 2 and all(.[]; .key != "ctrl+alt+shift+h")) and (map(select(.command == "thread.stop")) | length == 1 and .[0].key == "mod+.")' "$kfile" >/dev/null

  before_backups=$(count_backups)
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before_backups" ]
  [[ $output == *"$kfile (unchanged)"* ]] || false

  # Symlink, directory, and invalid JSON on client-settings and keybindings warn and stay untouched.
  rm -f "$cfile" "$kfile"
  printf '{ bad' > "$cfile"
  mkdir -p "$kfile"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip $cfile: not a valid JSON object"* ]] || false
  [[ $output == *"skip $kfile: not a regular file"* ]] || false
  [ "$(cat "$cfile")" = '{ bad' ]
  [ -d "$kfile" ]

  rm -rf "$cfile" "$kfile"
  printf '{"chatWidth":"full"}\n' > "$BATS_TEST_TMPDIR/real-client.json"
  ln -s "$BATS_TEST_TMPDIR/real-client.json" "$cfile"
  printf '{ bad' > "$kfile"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip $cfile: not a regular file"* ]] || false
  [[ $output == *"skip $kfile: not a valid JSON array"* ]] || false
  [ -L "$cfile" ]
  [ "$(cat "$kfile")" = '{ bad' ]

  # Obstructed ~/.t3/userdata skips T3 config safely unless DOTFILES_T3_THEME is explicit.
  rm -rf "$udir"
  printf 'blk\n' > "$udir"
  DOTFILES_OS=darwin24 run_install
  [ "$status" -eq 0 ]
  [[ $output == *"skip T3 Code config: $udir is not a directory"* ]] || false
  [ -f "$udir" ]
  DOTFILES_T3_THEME=ink-meridian-primary run_install
  [ "$status" -eq 1 ]
  [[ $output == *"skip T3 Code config: $udir is not a directory"* ]] || false
}

@test "install: Codex hooks keep prior event order and merge once without editing trust" {
  mkdir -p "$HOME/.codex"
  dest="$HOME/.codex/hooks.json"
  printf '# Owner trust settings\n' >"$HOME/.codex/config.toml"
  cat >"$dest" <<'JSON'
{"hooks":{
  "SessionStart":[{"hooks":[{"type":"command","command":"z-existing"}]},
                  {"hooks":[{"type":"command","command":"a-existing"}]}],
  "SubagentStart":[{"hooks":[{"type":"command","command":"my-subagent-hook"}]}]
}}
JSON
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *'run /hooks to review and trust'* ]] || false
  jq -e --slurpfile f "$DOTFILES/codex/hooks.fragment.json" '
    [.hooks.SessionStart[].hooks[].command] ==
      ["z-existing","a-existing","~/.config/dotfiles/shipwright-hook.sh"] and
    .hooks.SubagentStart[0].hooks[0].command == "my-subagent-hook" and
    .hooks.PreToolUse == $f[0].hooks.PreToolUse and
    .hooks.PostToolUse == $f[0].hooks.PostToolUse and
    .hooks.Stop == $f[0].hooks.Stop
  ' "$dest"
  before=$(count_backups)
  run_install
  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq "$before" ]
  [ "$(cat "$HOME/.codex/config.toml")" = '# Owner trust settings' ]
}

@test "install: invalid Codex hooks JSON survives an install failure" {
  mkdir -p "$HOME/.codex"
  dest="$HOME/.codex/hooks.json"
  printf '{malformed\n' >"$dest"
  run_install
  [ "$status" -eq 1 ]
  [[ $output == *'Codex hooks merge failed'* ]] || false
  [ "$(cat "$dest")" = '{malformed' ]
}

@test "install: every bundled Claude and Codex handler has an explicit timeout" {
  for file in claude/settings.fragment.json codex/hooks.fragment.json; do
    jq -e 'all(.hooks[][] .hooks[]; (.timeout | type == "number" and . > 0))' "$DOTFILES/$file"
  done
}

@test "install: Claude updates bundled timeouts without duplicating legacy hook entries" {
  mkdir -p "$HOME/.claude"
  jq '.hooks[][] .hooks[] |= del(.timeout)' "$DOTFILES/claude/settings.fragment.json" >"$(SETTINGS)"
  run_install
  [ "$status" -eq 0 ]
  jq -e --slurpfile f "$DOTFILES/claude/settings.fragment.json" '
    .hooks | to_entries | all(.[]; (.key as $k | (.value | sort) == ($f[0].hooks[$k] | sort)))
  ' "$(SETTINGS)"
}

# fake_docker: a docker CLI that logs every call and keeps contexts as files under DOCKER_CONFIG.
fake_docker() {
  stubs="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$stubs"
  cat > "$stubs/docker" <<'STUB'
#!/bin/bash
echo "$*" >> "$DOCKER_LOG"
state=$DOCKER_CONFIG/stub
mkdir -p "$state"
case "$1 $2" in
  "context inspect") [[ -e $state/ctx-$3 ]] && cat "$state/ctx-$3" ;;
  "context create") echo "${7#host=}" > "$state/ctx-$3" ;;
  "context show") cat "$state/current" 2>/dev/null || echo default ;;
  "context use") echo "$3" > "$state/current" ;;
esac
STUB
  chmod +x "$stubs/docker"
  # The real orb CLI would start OrbStack on this machine.
  printf '#!/bin/bash\necho "$*" >> "%s"\n[[ $1 == config && $2 == show ]] && echo "docker.set_context: ${ORB_SET_CONTEXT:-false}"\nexit 0\n' "$BATS_TEST_TMPDIR/orb.log" > "$stubs/orb"
  chmod +x "$stubs/orb"
  export DOCKER_LOG="$BATS_TEST_TMPDIR/docker.log"
  export PATH="$stubs:$PATH"
}

@test "install: DOTFILES_SSD_DIR creates the drive folders, points T3 worktrees there and is kept on re-run" {
  export DOTFILES_SSD_MOUNT_CHECK=0
  ssd="$BATS_TEST_TMPDIR/Volumes/Drive"
  mkdir -p "$ssd"
  DOTFILES_SSD_DIR="$ssd//" run_install
  [ "$status" -eq 0 ]
  [ -d "$ssd/worktrees" ] && [ -d "$ssd/cargo-home" ]
  jq -e --arg w "$ssd/worktrees" '.worktreesDirectory == $w and .fastWorktreeCheckout == true' "$HOME/.t3/userdata/settings.json" >/dev/null
  grep -qx "DOTFILES_SSD_DIR=$ssd" "$HOME/.config/dotfiles/config"
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"ok   $ssd/worktrees"* ]] || false
  grep -qx "DOTFILES_SSD_DIR=$ssd" "$HOME/.config/dotfiles/config"
  DOTFILES_SSD_DIR='' run_install
  [ "$status" -eq 0 ]
  ! grep -q DOTFILES_SSD_DIR "$HOME/.config/dotfiles/config" || false
  [[ $output == *"skip no DOTFILES_SSD_DIR"* ]] || false
}

@test "install: a folder left at the mount path is not taken for the drive" {
  ssd="$BATS_TEST_TMPDIR/Volumes/Drive"
  mkdir -p "$ssd"
  DOTFILES_SSD_DIR="$ssd" run_install
  [ "$status" -eq 0 ]
  [[ $output == *"$ssd is not mounted"* ]] || false
  [ ! -e "$ssd/worktrees" ] && [ ! -e "$ssd/cargo-home" ]
  jq -e --arg w "$ssd/worktrees" '.worktreesDirectory == $w' "$HOME/.t3/userdata/settings.json" >/dev/null
}

@test "install: the drive's cargo home links ~/.cargo/config.toml and credentials.toml and keeps its own" {
  export DOTFILES_SSD_MOUNT_CHECK=0
  ssd="$BATS_TEST_TMPDIR/Volumes/Drive"
  mkdir -p "$ssd" "$HOME/.cargo"
  printf '[build]\nrustc-wrapper = "sccache"\n' > "$HOME/.cargo/config.toml"
  printf '[registry]\ntoken = "test"\n' > "$HOME/.cargo/credentials.toml"
  DOTFILES_SSD_DIR="$ssd" run_install
  [ "$status" -eq 0 ]
  [[ $ssd/cargo-home/config.toml -ef $HOME/.cargo/config.toml ]] || false
  [ -L "$ssd/cargo-home/credentials.toml" ]
  rm "$ssd/cargo-home/config.toml"
  printf 'own\n' > "$ssd/cargo-home/config.toml"
  run_install
  [ "$status" -eq 0 ]
  [ "$(cat "$ssd/cargo-home/config.toml")" = own ]
}

@test "install: bad DOTFILES_SSD_DIR or DOTFILES_DOCKER_HOST values are rejected before any change" {
  for bad in Volumes/Drive / //; do
    DOTFILES_SSD_DIR=$bad run_install
    [ "$status" -eq 2 ]
    [[ $output == *"must be an absolute path other than /"* ]] || false
  done
  for bad in 'host; rm -rf /' m default; do
    DOTFILES_DOCKER_HOST=$bad run_install
    [ "$status" -eq 2 ]
    [[ $output == *"must be an ssh host alias"* ]] || false
  done
  [ ! -e "$HOME/.zshrc" ]
}

@test "install: a bad DOTFILES_SURFACE_HOST is rejected before any change" {
  for bad in prod OP 'dev; x'; do
    DOTFILES_SURFACE_HOST=$bad run_install
    [ "$status" -eq 2 ]
    [[ $output == *"DOTFILES_SURFACE_HOST must be op, older or dev"* ]] || false
  done
  [ ! -e "$HOME/.zshrc" ]
}

@test "install: DOTFILES_SURFACE_HOST is saved and a later run keeps it" {
  DOTFILES_SURFACE_HOST=dev run_install
  [ "$status" -eq 0 ]
  grep -qx 'DOTFILES_SURFACE_HOST=dev' "$HOME/.config/dotfiles/config"
  [[ $output == *"host dev "* ]] || false
  run_install
  [ "$status" -eq 0 ]
  grep -qx 'DOTFILES_SURFACE_HOST=dev' "$HOME/.config/dotfiles/config"
  [[ $output == *"host dev "* ]] || false
}

@test "install: the saved config is read as data and never run" {
  mkdir -p "$HOME/.config/dotfiles"
  printf 'DOTFILES_SSD_DIR=$(touch %s/pwned)/x\n' "$BATS_TEST_TMPDIR" > "$HOME/.config/dotfiles/config"
  run_install --dry-run
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
  printf 'DOTFILES_SSD_DIR=/Volumes/My\\ Drive\n' > "$HOME/.config/dotfiles/config"
  run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"DOTFILES_SSD_DIR=/Volumes/My Drive"* ]] || false
}

@test "install: without DOTFILES_SSD_DIR, T3 worktreesDirectory is left as the user set it" {
  mkdir -p "$HOME/.t3/userdata"
  printf '{"worktreesDirectory":"/elsewhere"}' > "$HOME/.t3/userdata/settings.json"
  run_install
  [ "$status" -eq 0 ]
  jq -e '.worktreesDirectory == "/elsewhere"' "$HOME/.t3/userdata/settings.json" >/dev/null
}

@test "install: zsh puts CARGO_HOME on the drive only while it is mounted, also in login shells" {
  ssd="$BATS_TEST_TMPDIR/Volumes/Drive"
  mkdir -p "$ssd/cargo-home/bin" "$HOME/.cargo/bin"
  DOTFILES_SSD_MOUNT_CHECK=0 DOTFILES_SSD_DIR="$ssd" run_install
  [ "$status" -eq 0 ]
  [ "$(grep -c 'dotfiles: external SSD' "$HOME/.zshenv")" -eq 1 ]
  run env -i HOME="$HOME" DOTFILES_SSD_MOUNT_CHECK=0 zsh -c 'print -r -- "$CARGO_HOME|$path[1]|${DOTFILES_SSD_DIR-unset}"'
  [ "$status" -eq 0 ]
  [ "$output" = "$ssd/cargo-home|$ssd/cargo-home/bin|unset" ]
  run env -i HOME="$HOME" DOTFILES_SSD_MOUNT_CHECK=0 zsh -lc 'print -r -- ${path[(i)$CARGO_HOME/bin]} ${path[(i)$HOME/.cargo/bin]}'
  [ "$status" -eq 0 ]
  read -r drive_idx home_idx <<<"$output"
  (( drive_idx < home_idx ))
  # Mount check on: the temp folder shares its parent's device, as a folder left after unplugging does.
  run env -i HOME="$HOME" CARGO_HOME="$ssd/cargo-home" PATH="$ssd/cargo-home/bin:/usr/bin:/bin" zsh -c 'print -r -- "${CARGO_HOME-unset}|$PATH"'
  [ "$status" -eq 0 ]
  [[ $output == "unset|"* ]] || false
  [[ $output != *"$ssd/cargo-home/bin"* ]] || false
  run env -i HOME="$HOME" CARGO_HOME=/opt/mine zsh -c 'print -r -- "$CARGO_HOME"'
  [ "$output" = /opt/mine ]
}

@test "install: DOTFILES_DOCKER_HOST creates an ssh docker context once and makes it current" {
  fake_docker
  DOTFILES_DOCKER_HOST=macbook2 run_install
  [ "$status" -eq 0 ]
  grep -qx 'context create macbook2 --description Docker on macbook2 over ssh --docker host=ssh://macbook2' "$DOCKER_LOG"
  grep -qx 'context use macbook2' "$DOCKER_LOG"
  grep -qx 'DOTFILES_DOCKER_HOST=macbook2' "$HOME/.config/dotfiles/config"
  : > "$DOCKER_LOG"
  DOCKER_HOST=tcp://elsewhere:2375 run_install
  [ "$status" -eq 0 ]
  [[ $output == *"ok   docker context macbook2 in use"* ]] || false
  [[ $output == *"warn DOCKER_HOST=tcp://elsewhere:2375 in this shell overrides the docker context"* ]] || false
  ! grep -q 'context create\|context use' "$DOCKER_LOG" || false
}

@test "install: DOTFILES_DOCKER_HOST stops OrbStack from taking the docker context back" {
  fake_docker
  ORB_SET_CONTEXT=true DOTFILES_DOCKER_HOST=macbook2 run_install
  [ "$status" -eq 0 ]
  grep -qx 'config set docker.set_context false' "$BATS_TEST_TMPDIR/orb.log"
  : > "$BATS_TEST_TMPDIR/orb.log"
  run_install
  [ "$status" -eq 0 ]
  [[ $output == *"ok   OrbStack leaves the docker context alone"* ]] || false
  ! grep -q 'config set' "$BATS_TEST_TMPDIR/orb.log" || false
}

@test "install: an existing docker context with another endpoint is never selected" {
  fake_docker
  mkdir -p "$DOCKER_CONFIG/stub"
  echo unix:///var/run/docker.sock > "$DOCKER_CONFIG/stub/ctx-macbook2"
  DOTFILES_DOCKER_HOST=macbook2 run_install
  [ "$status" -eq 2 ]
  [[ $output == *"points at unix:///var/run/docker.sock, not ssh://macbook2"* ]] || false
  ! grep -q 'context use' "$DOCKER_LOG" || false
  [ ! -e "$HOME/.zshrc" ]
}

@test "install: --dry-run reports the SSD and docker steps without running them" {
  export DOTFILES_SSD_MOUNT_CHECK=0
  fake_docker
  ssd="$BATS_TEST_TMPDIR/Volumes/Drive"
  mkdir -p "$ssd"
  DOTFILES_SSD_DIR="$ssd" DOTFILES_DOCKER_HOST=macbook2 run_install --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"+ mkdir -p $ssd/worktrees"* ]] || false
  [[ $output == *"+ set worktreesDirectory=$ssd/worktrees in $HOME/.t3/userdata/settings.json"* ]] || false
  [[ $output == *"+ docker context create macbook2"* ]] || false
  [[ $output == *"+ env -u DOCKER_HOST -u DOCKER_CONTEXT docker context use macbook2"* ]] || false
  [[ $output == *"DOTFILES_SSD_DIR=$ssd, DOTFILES_DOCKER_HOST=macbook2"* ]] || false
  ! grep -q 'context create\|context use' "$DOCKER_LOG" || false
  [ ! -e "$ssd/worktrees" ] && [ ! -e "$HOME/.zshenv" ]
}
