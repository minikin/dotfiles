#!/usr/bin/env bash
# Install the dotfiles: symlink configs into $HOME (backing up anything in the way),
# merge Claude Code settings and the agy hook, add the mise line to .zprofile, sync git identity from jj.
# Safe to re-run. Usage: ./install.sh [--dry-run] [--brew] [--shottr] [--all] | --help
# --brew runs brew bundle first. --all is --brew --shottr: everything in one command.
# --shottr also turns off the macOS screenshot shortcuts (⇧⌘3, ⇧⌘4, ⇧⌘5 and the clipboard
# variants) so Shottr can take them.
# Identity: prompts on first run, or set DOTFILES_NAME / DOTFILES_EMAIL / DOTFILES_SIGNING_KEY,
# plus DOTFILES_PERSONAL_DIR / DOTFILES_PERSONAL_EMAIL / DOTFILES_PERSONAL_KEY for an optional
# second identity used in one folder, to run without prompts.
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
DRY=0 BREW=0 SHOTTR=0
for arg in "$@"; do
  case $arg in
    --dry-run) DRY=1 ;;
    --brew) BREW=1 ;;
    --shottr) SHOTTR=1 ;;
    --all) BREW=1 SHOTTR=1 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $arg (usage: ./install.sh [--dry-run] [--brew] [--shottr] [--all] | --help)" >&2; exit 2 ;;
  esac
done
STAMP=$(date +%Y%m%d-%H%M%S)
# Overridable so tests can run the Linux path on a Mac.
OS=${DOTFILES_OS:-$OSTYPE}
if [[ $OS != darwin* ]] && (( SHOTTR )); then
  echo "skip --shottr: macOS only"; SHOTTR=0
fi
T3_THEME=${DOTFILES_T3_THEME:-}
if [[ -n $T3_THEME ]]; then
  case $T3_THEME in
    t3-code|t3-chat|grove|ocean|ember|iris) ;;
    *)
      if [[ $T3_THEME =~ ^[a-z0-9][a-z0-9-]{0,47}$ && -f $REPO/t3/themes/$T3_THEME.json ]]; then
        :
      else
        echo "!! unknown DOTFILES_T3_THEME: $T3_THEME (expected a theme in t3/themes/, such as env-local-primary or ink-meridian-primary, or a built-in T3 theme)" >&2
        exit 2
      fi
      ;;
  esac
fi

# Shared external drive (see docs/guides/external-ssd.md). An unset variable keeps the value saved
# in ~/.config/dotfiles/config, an empty one clears it.
CONF=$HOME/.config/dotfiles/config
saved_conf() {  # saved_conf <name>: the value a previous run saved, read as data, never sourced
  local v
  [[ -f $CONF ]] || return 0
  v=$(sed -n "s/^$1=//p" "$CONF" | tail -1)
  # printf %q wrote it: backslash escapes only. A $'...' value is not one this script writes.
  if [[ $v == \$\'* ]]; then
    echo "warn ignoring $1 in $CONF: unexpected quoting" >&2; return 0
  fi
  printf '%s' "${v//\\/}"
}
# The drive is mounted when the folder is on another device than $HOME: a folder left at the mount
# path after the drive is unplugged sits on the internal disk and must not be taken for the drive.
# Comparing with $HOME, not the parent, also accepts a subfolder of the drive. Tests turn it off.
is_mounted() {
  [[ -d $1 ]] || return 1
  if [[ ${DOTFILES_SSD_MOUNT_CHECK:-1} == 0 ]]; then return 0; fi
  local fmt=-c
  [[ $OS == darwin* ]] && fmt=-f
  [[ $(stat "$fmt" %d "$1") != "$(stat "$fmt" %d "$HOME")" ]]
}
if [[ -n ${DOTFILES_SSD_DIR+x} ]]; then SSD_DIR=$DOTFILES_SSD_DIR; else SSD_DIR=$(saved_conf DOTFILES_SSD_DIR); fi
SSD_DIR=${SSD_DIR/#\~/$HOME}
while [[ $SSD_DIR == */ && $SSD_DIR != / ]]; do SSD_DIR=${SSD_DIR%/}; done
if [[ -n $SSD_DIR && ( $SSD_DIR != /* || $SSD_DIR == / ) ]]; then
  echo "!! DOTFILES_SSD_DIR must be an absolute path other than /, got: $SSD_DIR" >&2; exit 2
fi
if [[ -n ${DOTFILES_DOCKER_HOST+x} ]]; then DOCKER_HOST_ALIAS=$DOTFILES_DOCKER_HOST; else DOCKER_HOST_ALIAS=$(saved_conf DOTFILES_DOCKER_HOST); fi
# Docker context names need two characters, and "default" is Docker's own local context.
if [[ -n $DOCKER_HOST_ALIAS && ( ! $DOCKER_HOST_ALIAS =~ ^[A-Za-z0-9][A-Za-z0-9._-]{1,62}$ || $DOCKER_HOST_ALIAS == default ) ]]; then
  echo "!! DOTFILES_DOCKER_HOST must be an ssh host alias such as macbook2, got: $DOCKER_HOST_ALIAS" >&2; exit 2
fi
# Which agent skills scripts/sync-agent-surface.py keeps: op (the main Mac), older or dev.
if [[ -n ${DOTFILES_SURFACE_HOST+x} ]]; then SURFACE_HOST=$DOTFILES_SURFACE_HOST; else SURFACE_HOST=$(saved_conf DOTFILES_SURFACE_HOST); fi
case $SURFACE_HOST in
  ''|op|older|dev) ;;
  *) echo "!! DOTFILES_SURFACE_HOST must be op, older or dev, got: $SURFACE_HOST" >&2; exit 2 ;;
esac
# Checked before anything is written: a context of that name pointing elsewhere is never selected.
DOCKER_ENDPOINT=${DOCKER_HOST_ALIAS:+ssh://$DOCKER_HOST_ALIAS}
docker_ctx_endpoint=''
if [[ -n $DOCKER_HOST_ALIAS ]] && command -v docker >/dev/null &&
   docker_ctx_endpoint=$(docker context inspect "$DOCKER_HOST_ALIAS" --format '{{.Endpoints.docker.Host}}' 2>/dev/null) &&
   [[ $docker_ctx_endpoint != "$DOCKER_ENDPOINT" ]]; then
  echo "!! docker context $DOCKER_HOST_ALIAS points at $docker_ctx_endpoint, not $DOCKER_ENDPOINT: remove or rename it, then re-run" >&2
  exit 2
fi

run() { echo "+ $*"; (( DRY )) || "$@"; }

backup_path() {
  local base="$1.bak-$STAMP"
  local cand=$base n=1
  while [[ -e $cand || -L $cand ]]; do
    cand="$base.$n"
    n=$((n + 1))
  done
  printf '%s\n' "$cand"
}

link() {  # link <repo-relative src> <dest>
  local src=$REPO/$1 dest=$2
  # -ef also catches a parent dir that already links into the repo (prevents renaming
  # the repo's own file and creating a self-referencing symlink)
  if [[ $dest -ef $src ]]; then
    echo "ok   $dest"; return
  fi
  # Never displace a real gh binary at ~/.local/bin/gh with a backup move.
  if [[ $1 == bin/gh && -f $dest && ! -L $dest && -x $dest ]] &&
    ! head -c 4096 "$dest" 2>/dev/null | LC_ALL=C grep -aF 'DOTFILES_GH_WRAPPER' >/dev/null 2>&1; then
    echo "skip $dest: existing executable is not the dotfiles gh wrapper; move it to another PATH directory (e.g. /usr/local/bin/gh) and re-run ./install.sh" >&2
    return
  fi
  run mkdir -p "$(dirname "$dest")"
  if [[ -e $dest || -L $dest ]]; then
    run mv "$dest" "$dest.bak-$STAMP"
  fi
  run ln -s "$src" "$dest"
}

link_skill() {  # link_skill <repo-relative src> <dest>
  local src=$REPO/$1 dest=$2 root bak kind target
  if [[ $dest -ef $src ]]; then
    echo "ok   $dest"; return
  fi
  run mkdir -p "$(dirname "$dest")"
  if [[ -e $dest || -L $dest ]]; then
    # Backed up outside the skills folder: a CLI would load a backup left beside the link as a
    # second copy of the skill.
    root=${dest%/*}
    root=${root#"$HOME"/}
    bak=$(backup_path "$HOME/.config/dotfiles/skill-backups/${root//\//_}/${dest##*/}")
    run mkdir -p "$(dirname "$bak")"
    # A moved relative link no longer resolves, so the manifest keeps its original path and
    # target. scripts/restore-skill-backup.sh reads it.
    if [[ -L $dest ]]; then
      kind=link target=$(readlink "$dest")
    elif [[ -d $dest ]]; then
      kind=dir target=-
    else
      kind=file target=-
    fi
    run mv "$dest" "$bak"
    if (( DRY )); then
      echo "+ record $bak in skill-backups/MANIFEST.tsv"
    else
      printf '%s\t%s\t%s\t%s\n' "$bak" "$dest" "$kind" "$target" >>"$HOME/.config/dotfiles/skill-backups/MANIFEST.tsv"
    fi
  fi
  run ln -s "$src" "$dest"
}

link_to() {  # link_to <absolute target outside the repo> <dest>
  local target=$1 dest=$2
  if [[ -L $dest && $(readlink "$dest") == "$target" ]]; then
    echo "ok   $dest"; return
  fi
  run mkdir -p "$(dirname "$dest")"
  if [[ -e $dest || -L $dest ]]; then
    run mv "$dest" "$dest.bak-$STAMP"
  fi
  run ln -s "$target" "$dest"
}

# merge_tmp <file>: a new private temp file next to <file>, for a merge result. mktemp never opens an
# existing path, and the same directory keeps the final mv a rename.
merge_tmp() { mktemp "$1.merge.XXXXXX"; }

# replace_if_changed <file> <tmp>: move tmp over file unless they hold the same JSON, keeping a
# backup of the old file and its mode. A new file gets the umask's default mode, not mktemp's 600.
replace_if_changed() {
  local file=$1 tmp=$2 mode
  if [[ -f $file ]]; then
    # -L: the mode of the file a symlinked config points to, not of the link. Each form is captured
    # on its own: GNU stat reads -f as "file system" and prints a report before it fails.
    mode=$(stat -L -f %Lp "$file" 2>/dev/null) || mode=$(stat -L -c %a "$file" 2>/dev/null) ||
      { rm -f "$tmp"; echo "cannot read the mode of $file; it is untouched" >&2; exit 1; }
    chmod "$mode" "$tmp"
  else
    chmod "$(printf '%o' $(( 0666 & ~$(umask) )))" "$tmp"
  fi
  if [[ -f $file ]] && jq -e --slurpfile n "$tmp" '. == $n[0]' "$file" >/dev/null 2>&1; then
    rm -f "$tmp"; echo "ok   $file (unchanged)"
  elif [[ -f $file ]]; then
    local bak
    bak=$(backup_path "$file")
    cp -p "$file" "$bak"
    mv "$tmp" "$file"
    echo "ok   $file updated (backup: $bak)"
  else
    mv "$tmp" "$file"
    echo "ok   $file created"
  fi
}

if (( BREW )); then
  echo "== brew bundle"
  command -v brew >/dev/null || { echo "Homebrew is required for --brew: https://brew.sh" >&2; exit 1; }
  bundle() {
    if [[ $OS == darwin* ]]; then run brew bundle --file "$REPO/Brewfile"; return; fi
    # Linuxbrew has no casks, and the formulae tagged macos-only do not build there.
    echo "$OS: casks and macos-only formulae skipped"
    echo "+ scripts/linux-brewfile.sh | brew bundle --file=-"
    (( DRY )) || "$REPO/scripts/linux-brewfile.sh" | brew bundle --file=-
  }
  if bundle; then :; else
    rc=$?
    # brew bundle may have installed some packages before the one that failed.
    echo "brew bundle failed (exit $rc), dotfile installation has not started." >&2
    echo "If Homebrew reported an app that already exists in /Applications, install it over that copy" >&2
    echo "with brew install --cask --adopt <cask>, then re-run ./install.sh --brew." >&2
    exit "$rc"
  fi
  # Homebrew's rustup installs no toolchain, and cargo: tools in mise/config.toml need one.
  if (( DRY )); then
    echo "+ rustup default stable (when Homebrew's rustup has no default toolchain)"
  else
    for dir in ${DOTFILES_RUSTUP_DIRS-/opt/homebrew/opt/rustup/bin /home/linuxbrew/.linuxbrew/opt/rustup/bin}; do
      [[ -x $dir/rustup ]] || continue
      if ! "$dir/rustup" default >/dev/null 2>&1; then
        run "$dir/rustup" default stable ||
          echo "rustup default stable failed: continuing with dotfile links, run dotfiles-update when online to retry" >&2
      fi
      break
    done
  fi
fi

echo "== symlinks"
# ghostty/config left the repo. Remove only the link an older run made to it, never a user's own file.
OLD_GHOSTTY=$HOME/.config/ghostty/config
if [[ -L $OLD_GHOSTTY && $(readlink "$OLD_GHOSTTY") == "$REPO/ghostty/config" ]]; then
  run rm "$OLD_GHOSTTY"
fi
link zsh/zshrc                "$HOME/.zshrc"
link zsh/jj.zsh               "$HOME/.config/zsh/jj.zsh"
link zsh/sign.zsh             "$HOME/.config/zsh/sign.zsh"
link zsh/infra.zsh            "$HOME/.config/zsh/infra.zsh"
link zsh/navi.zsh             "$HOME/.config/zsh/navi.zsh"
link zsh/reload.zsh           "$HOME/.config/zsh/reload.zsh"
link zsh/remote.zsh           "$HOME/.config/zsh/remote.zsh"
link zsh/rex.zsh              "$HOME/.config/zsh/rex.zsh"
link zsh/ssd.zsh              "$HOME/.config/zsh/ssd.zsh"
link navi                     "$HOME/.local/share/navi/cheats/dotfiles"
link infra/compose.yaml       "$HOME/.config/devinfra/compose.yaml"
link starship/starship.toml   "$HOME/.config/starship.toml"
link jj/config.toml           "$HOME/.config/jj/config.toml"   # identity lives in conf.d/identity.toml (below)
link mise/config.toml         "$HOME/.config/mise/config.toml"
link claude/CLAUDE.md         "$HOME/.claude/CLAUDE.md"
link claude/statusline.sh     "$HOME/.claude/statusline.sh"
link claude/notify.sh         "$HOME/.claude/notify.sh"
link claude/guard-push.sh     "$HOME/.claude/guard-push.sh"
link claude/session-context.sh "$HOME/.claude/session-context.sh"
link claude/where.sh          "$HOME/.claude/where.sh"
link agents/AGENTS.md         "$HOME/.codex/AGENTS.md"
link agents/AGENTS.md         "$HOME/.config/dotfiles/AGENTS.md"   # agy includes it by this path
while IFS=$'\t' read -r skill_src skill_dest; do
  link_skill "$skill_src" "$skill_dest"
done < <(bash "$REPO/scripts/skill-links.sh" "$REPO")
link agents/shipwright/hooks/dispatch.sh "$HOME/.config/dotfiles/shipwright-hook.sh"
link agents/shipwright/hooks/common.sh "$HOME/.config/dotfiles/shipwright-common.sh"
link bin/shipwright "$HOME/.local/bin/shipwright"
link agy/GEMINI.md            "$HOME/.gemini/GEMINI.md"
link agy/guard-agents.zsh     "$HOME/.gemini/config/hooks/dotfiles-guard-agents.zsh"
link cursor/dotfiles-shared-rules.mdc "$HOME/.cursor/rules/dotfiles-shared-rules.mdc"
link bin/agent-preflight      "$HOME/.local/bin/agent-preflight"
link bin/dotfiles-update      "$HOME/.local/bin/dotfiles-update"
link bin/devvm                "$HOME/.local/bin/devvm"
link bin/t3-server-setup      "$HOME/.local/bin/t3-server-setup"
link bin/gh                   "$HOME/.local/bin/gh"
# Fleet signer for M5-PRO (launchd agent, Keychain). Unused elsewhere. Its own name keeps it from
# replacing another host's ssh-sign-keychain.
link bin/ssh-sign-fleet       "$HOME/.config/git/ssh-sign-fleet"

echo "== .zprofile (append mise shims line if missing)"
if ! grep -qs 'mise activate zsh --shims' "$HOME/.zprofile"; then
  if (( DRY )); then echo "+ append zsh/zprofile.snippet >> ~/.zprofile"
  else { echo; cat "$REPO/zsh/zprofile.snippet"; } >> "$HOME/.zprofile"; fi
else
  echo "ok   ~/.zprofile"
fi
# A .zprofile from an older snippet has no rustup path, so scripts and IDE tasks find no cargo.
if ! grep -qs 'opt/rustup/bin' "$HOME/.zprofile"; then
  if (( DRY )); then echo "+ append rustup PATH >> ~/.zprofile"
  else
    {
      echo
      echo "# dotfiles: Homebrew's keg-only rustup (cargo, rustc) for non-interactive login shells"
      # shellcheck disable=SC2016 # expanded by zsh when .zprofile runs
      echo 'path=({/opt/homebrew,/home/linuxbrew/.linuxbrew}/opt/rustup/bin(N) ${CARGO_HOME:-$HOME/.cargo}/bin(N) $path)'
    } >> "$HOME/.zprofile"
  fi
fi

echo "== .zshenv (append the PATH for non-interactive ssh logins if missing)"
if ! grep -qs 'dotfiles: PATH for non-interactive ssh logins' "$HOME/.zshenv"; then
  if (( DRY )); then echo "+ append zsh/zshenv.snippet >> ~/.zshenv"
  else { echo; cat "$REPO/zsh/zshenv.snippet"; } >> "$HOME/.zshenv"; fi
else
  echo "ok   ~/.zshenv"
fi
if ! grep -qs 'dotfiles: external SSD' "$HOME/.zshenv"; then
  if (( DRY )); then echo "+ append the ssd.zsh source line >> ~/.zshenv"
  else
    {
      echo
      echo "# dotfiles: external SSD (CARGO_HOME on DOTFILES_SSD_DIR while it is mounted)"
      # shellcheck disable=SC2016 # expanded by zsh when .zshenv runs
      echo '[[ -r $HOME/.config/zsh/ssd.zsh ]] && source $HOME/.config/zsh/ssd.zsh'
    } >> "$HOME/.zshenv"
  fi
fi

echo "== external SSD (DOTFILES_SSD_DIR)"
if [[ -z $SSD_DIR ]]; then
  echo "skip no DOTFILES_SSD_DIR"
elif ! is_mounted "$SSD_DIR"; then
  echo "warn $SSD_DIR is not mounted: new T3 worktrees fail until it is, CARGO_HOME falls back to ~/.cargo" >&2
else
  for d in worktrees cargo-home; do
    if [[ -d $SSD_DIR/$d ]]; then echo "ok   $SSD_DIR/$d"; else run mkdir -p "$SSD_DIR/$d"; fi
  done
  # cargo reads its user config and registry tokens only from $CARGO_HOME. Links back to ~/.cargo
  # keep rustc-wrapper = sccache in effect and keep tokens off the unencrypted drive.
  for f in config.toml credentials.toml; do
    if [[ -f $HOME/.cargo/$f && ! -e $SSD_DIR/cargo-home/$f && ! -L $SSD_DIR/cargo-home/$f ]]; then
      run ln -s "$HOME/.cargo/$f" "$SSD_DIR/cargo-home/$f"
    fi
  done
fi

if [[ -n $DOCKER_HOST_ALIAS ]]; then
  echo "== Docker on $DOCKER_HOST_ALIAS (DOTFILES_DOCKER_HOST)"
  if ! command -v docker >/dev/null; then
    echo "skip docker context: docker CLI not installed"
  else
    if [[ -n $docker_ctx_endpoint ]]; then
      echo "ok   docker context $DOCKER_HOST_ALIAS ($DOCKER_ENDPOINT)"
    else
      run docker context create "$DOCKER_HOST_ALIAS" --description "Docker on $DOCKER_HOST_ALIAS over ssh" --docker "host=$DOCKER_ENDPOINT"
    fi
    if [[ $(env -u DOCKER_HOST -u DOCKER_CONTEXT docker context show 2>/dev/null) == "$DOCKER_HOST_ALIAS" ]]; then
      echo "ok   docker context $DOCKER_HOST_ALIAS in use"
    else
      run env -u DOCKER_HOST -u DOCKER_CONTEXT docker context use "$DOCKER_HOST_ALIAS"
    fi
    # OrbStack switches the context back to "orbstack" whenever it starts, which undoes this on
    # every login while it is installed.
    if command -v orb >/dev/null; then
      if [[ $(orb config show 2>/dev/null | sed -n 's/^docker.set_context: //p') == false ]]; then
        echo "ok   OrbStack leaves the docker context alone"
      else
        run orb config set docker.set_context false
      fi
    fi
    for v in DOCKER_HOST DOCKER_CONTEXT; do
      if [[ -n ${!v:-} ]]; then echo "warn $v=${!v} in this shell overrides the docker context: unset it" >&2; fi
    done
  fi
fi

echo "== Claude Code settings (merge; fragment keys win, permission allow/deny lists and hooks are unioned)"
SETTINGS=$HOME/.claude/settings.json
if (( DRY )); then
  echo "+ merge claude/settings.fragment.json into $SETTINGS"
else
  command -v jq >/dev/null || { echo "jq is required — run: brew bundle" >&2; exit 1; }
  mkdir -p "$HOME/.claude"
  tmp=$(merge_tmp "$SETTINGS")
  # Merge into a temp file and only replace on success, so a jq failure (bad JSON,
  # empty file) never leaves settings.json truncated. An empty file counts as {}.
  jq -n --slurpfile cur <(cat "$SETTINGS" 2>/dev/null || true) \
        --slurpfile add "$REPO/claude/settings.fragment.json" '
    def hook_identity: .hooks |= map(del(.timeout));
    ($cur[0] // {}) as $c | $add[0] as $a
    | ($c * $a)
    | .permissions.allow = ((($c.permissions.allow // []) + ($a.permissions.allow // [])) | unique)
    | .permissions.deny  = ((($c.permissions.deny  // []) + ($a.permissions.deny  // [])) | unique)
    | .sandbox.network.allowedDomains = ((($c.sandbox.network.allowedDomains // []) + ($a.sandbox.network.allowedDomains // [])) | unique)
    # Supersede bundled groups from installs before explicit handler timeouts.
    | reduce ($a.hooks // {} | keys[]) as $e (.;
        .hooks[$e] = (reduce $a.hooks[$e][] as $entry (($c.hooks[$e] // []);
          map(select(hook_identity != ($entry | hook_identity))) + [$entry]) | unique))
  ' > "$tmp" || { rm -f "$tmp"; echo "settings merge failed; $SETTINGS untouched" >&2; exit 1; }
  replace_if_changed "$SETTINGS" "$tmp"
fi

echo "== Codex hooks (merge, keeping existing event entries and their order)"
CODEX_HOOKS=$HOME/.codex/hooks.json
if (( DRY )); then
  echo "+ merge codex/hooks.fragment.json into $CODEX_HOOKS"
else
  mkdir -p "${CODEX_HOOKS%/*}"
  if [[ -e $CODEX_HOOKS || -L $CODEX_HOOKS ]] && [[ ! -f $CODEX_HOOKS ]]; then
    echo "Codex hooks merge failed: $CODEX_HOOKS is not a regular file" >&2
    exit 1
  fi
  tmp=$(merge_tmp "$CODEX_HOOKS")
  # Preserve offsets of existing hooks because Codex trust is tied to their positions.
  jq -n --slurpfile cur <(if [[ -f $CODEX_HOOKS ]]; then cat "$CODEX_HOOKS"; fi) \
    --slurpfile add "$REPO/codex/hooks.fragment.json" '
    (if $cur == [] then {} else $cur[0] end) as $c
    | if ($c | type) != "object" or ($c.hooks // {} | type) != "object" then
        error("expected a hooks object")
      else $c end
    | reduce ($add[0].hooks | to_entries[]) as $e (.;
        .hooks[$e.key] = (reduce $e.value[] as $entry ((.hooks[$e.key] // []);
          if any(.[]; . == $entry) then . else . + [$entry] end)))
  ' >"$tmp" || { rm -f "$tmp"; echo "Codex hooks merge failed. $CODEX_HOOKS untouched" >&2; exit 1; }
  replace_if_changed "$CODEX_HOOKS" "$tmp"
fi
echo "In Codex, run /hooks to review and trust the Shipwright hooks."

merge_agy_hooks() {
  local dest=$1 tmp
  if (( DRY )); then
    echo "+ merge agy/hooks.fragment.json into $dest"
    return
  fi
  command -v jq >/dev/null || { echo "jq is required — run: brew bundle" >&2; exit 1; }
  mkdir -p "${dest%/*}"
  tmp=$(merge_tmp "$dest")
  # Top-level keys are hook names. `+` replaces dotfiles-agent-guard whole, so a stale
  # "enabled": false in it cannot survive, and keeps every other named hook.
  jq -n --slurpfile cur <(cat "$dest" 2>/dev/null || true) \
        --slurpfile add "$REPO/agy/hooks.fragment.json" '($cur[0] // {}) + $add[0]' > "$tmp" ||
    { rm -f "$tmp"; echo "agy hooks merge failed; $dest untouched" >&2; exit 1; }
  replace_if_changed "$dest" "$tmp"
}

ensure_agy_entries() {
  local src_dir=$1 dest=$2 entry_path=$3 tmp
  if [[ -d $src_dir && ! -e $dest && ! -L $dest ]]; then
    if (( DRY )); then
      echo "+ write $dest"
    else
      command -v jq >/dev/null || { echo "jq is required — run: brew bundle" >&2; exit 1; }
      mkdir -p "${dest%/*}"
      tmp=$(merge_tmp "$dest")
      if ! jq -nc --arg p "$entry_path" '{entries:[{path:$p}]}' > "$tmp"; then
        rm -f "$tmp"; echo "failed to write $dest" >&2; exit 1
      fi
      chmod "$(printf '%o' $(( 0666 & ~$(umask) )))" "$tmp"
      mv "$tmp" "$dest"
      echo "ok   $dest created"
    fi
  elif [[ -L $dest && ! -e $dest ]]; then
    echo "skip $dest (broken symlink)"
  elif [[ -e $dest ]]; then
    echo "ok   $dest"
  fi
}

link_t3_config() {
  local src=$1 dst=$2
  if [[ -e $dst && ! -L $dst ]]; then
    echo "skip $dst (provider-specific file)"
  else
    link_to "$src" "$dst"
  fi
}

echo "== agy hooks (merge; the dotfiles hook's entry is replaced whole, every other named hook stays)"
merge_agy_hooks "$HOME/.gemini/config/hooks.json"

echo "== T3 Code Antigravity provider config (skills, plugins)"
AGY_CONFIG=$HOME/.gemini/config
ensure_agy_entries "$HOME/.agents/skills" "$AGY_CONFIG/skills.json"  "$HOME/.agents/skills"
ensure_agy_entries "$AGY_CONFIG/plugins"  "$AGY_CONFIG/plugins.json" "$AGY_CONFIG/plugins"
T3_AGY_DIR=$HOME/.t3/userdata/providers/antigravity
if [[ -d $T3_AGY_DIR ]]; then
  # Skip hooks/hooks.json in T3 profiles: a non-empty hooks.json disables T3's Antigravity text generation.
  for prof in "$T3_AGY_DIR"/*; do
    [[ -d $prof/config ]] || continue
    if [[ -f $AGY_CONFIG/skills.json ]] || { (( DRY )) && [[ -d $HOME/.agents/skills ]]; }; then
      link_t3_config "$AGY_CONFIG/skills.json" "$prof/config/skills.json"
    fi
    if [[ -f $AGY_CONFIG/plugins.json ]] || { (( DRY )) && [[ -d $AGY_CONFIG/plugins ]]; }; then
      link_t3_config "$AGY_CONFIG/plugins.json" "$prof/config/plugins.json"
    fi
  done
fi

install_t3_theme() {
  local src=$1 dest=$2 env_id=$3 tmp mode bak
  bak=$(backup_path "$dest")
  if (( DRY )); then
    if [[ -L $dest || -d $dest ]]; then
      echo "+ mv $dest $bak"
      echo "+ write $dest"
    elif [[ ! -e $dest ]]; then
      echo "+ write $dest"
    elif [[ -f $dest ]]; then
      if [[ -n $env_id ]]; then
        if sed "s/00000000-0000-0000-0000-000000000000/$env_id/g" "$src" | cmp -s "$dest" - 2>/dev/null; then
          echo "ok   $dest (unchanged)"
        else
          echo "+ update $dest (backup: $bak)"
        fi
      elif cmp -s "$dest" "$src" 2>/dev/null; then
        echo "ok   $dest (unchanged)"
      else
        echo "+ update $dest (backup: $bak)"
      fi
    else
      echo "+ mv $dest $bak"
      echo "+ write $dest"
    fi
    return
  fi

  [[ -e $HOME/.t3/userdata || -L $HOME/.t3/userdata ]] || { mkdir -p "$HOME/.t3" && mkdir -m 700 "$HOME/.t3/userdata"; }
  mkdir -p "${dest%/*}"
  tmp=$(merge_tmp "$dest")
  if [[ -n $env_id ]]; then
    sed "s/00000000-0000-0000-0000-000000000000/$env_id/g" "$src" > "$tmp"
  else
    cat "$src" > "$tmp"
  fi
  # T3 opens theme JSON files with O_NOFOLLOW, so install regular copies instead of symlinks.
  if [[ -L $dest || -d $dest ]]; then
    chmod "$(printf '%o' $(( 0666 & ~$(umask) )))" "$tmp"
    mv "$dest" "$bak"
    mv "$tmp" "$dest"
    echo "ok   $dest created (backup: $bak)"
  elif [[ -f $dest ]]; then
    mode=$(stat -f %Lp "$dest" 2>/dev/null) || mode=$(stat -c %a "$dest" 2>/dev/null) ||
      { rm -f "$tmp"; echo "cannot read the mode of $dest; it is untouched" >&2; exit 1; }
    chmod "$mode" "$tmp"
    if cmp -s "$dest" "$tmp"; then
      rm -f "$tmp"
      echo "ok   $dest (unchanged)"
    else
      cp "$dest" "$bak"
      chmod "$mode" "$bak"
      mv "$tmp" "$dest"
      echo "ok   $dest updated (backup: $bak)"
    fi
  elif [[ -e $dest ]]; then
    chmod "$(printf '%o' $(( 0666 & ~$(umask) )))" "$tmp"
    mv "$dest" "$bak"
    mv "$tmp" "$dest"
    echo "ok   $dest created (backup: $bak)"
  else
    chmod "$(printf '%o' $(( 0666 & ~$(umask) )))" "$tmp"
    mv "$tmp" "$dest"
    echo "ok   $dest created"
  fi
}

merge_t3_json() {
  local src_label=$1 dest=$2 strict=$3 err_kind=$4 filter=$5
  shift 5
  if (( DRY )); then
    echo "+ merge $src_label into $dest"
    return 0
  fi
  if [[ ( -e $dest || -L $dest ) && ( ! -f $dest || -L $dest ) ]]; then
    if (( strict )); then
      echo "T3 settings merge failed: $dest is not a regular file" >&2
      exit 1
    fi
    echo "warn skip $dest: not a regular file" >&2
    return 0
  fi
  command -v jq >/dev/null || { echo "jq is required — run: brew bundle" >&2; exit 1; }
  [[ -e ${dest%/*} || -L ${dest%/*} ]] || { mkdir -p "$HOME/.t3" && mkdir -m 700 "${dest%/*}"; }
  mkdir -p "${dest%/*}"
  local tmp jq_src
  tmp=$(merge_tmp "$dest")
  jq_src=(--argjson cur '[]')
  [[ -f $dest ]] && jq_src=(--slurpfile cur "$dest")
  if jq -n "${jq_src[@]}" "$@" "$filter" > "$tmp" 2>/dev/null; then
    replace_if_changed "$dest" "$tmp"
  elif (( strict )); then
    rm -f "$tmp"
    echo "T3 settings merge failed: $dest untouched" >&2
    exit 1
  else
    rm -f "$tmp"
    echo "warn skip $dest: not a valid $err_kind, leaving untouched" >&2
  fi
}

echo "== T3 Code config and themes"
t3_base_obstructed=''
for t3_p in "$HOME/.t3" "$HOME/.t3/userdata"; do
  if [[ ( -e $t3_p || -L $t3_p ) && ! -d $t3_p ]]; then
    t3_base_obstructed=$t3_p
    break
  fi
done
if [[ -n $t3_base_obstructed ]]; then
  echo "warn skip T3 Code config: $t3_base_obstructed is not a directory" >&2
  [[ -n $T3_THEME ]] && exit 1
else
  t3_themes_obstructed=0
  t3_themes_dir=$HOME/.t3/userdata/themes
  if [[ ( -e $t3_themes_dir || -L $t3_themes_dir ) && ! -d $t3_themes_dir ]]; then
    echo "warn skip T3 themes: $t3_themes_dir is not a directory" >&2
    [[ -n $T3_THEME ]] && exit 1
    t3_themes_obstructed=1
  else
    t3_env_id=''
    t3_env_file=$HOME/.t3/userdata/environment-id
    if [[ -f $t3_env_file && ! -L $t3_env_file ]]; then
      t3_env_id=$(head -c 128 "$t3_env_file" 2>/dev/null | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' || true)
      [[ $t3_env_id =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] || t3_env_id=''
    fi
    for theme_src in "$REPO"/t3/themes/*.json; do
      [[ -f $theme_src ]] || continue
      install_t3_theme "$theme_src" "$t3_themes_dir/${theme_src##*/}" "$t3_env_id"
    done
    if (( ! DRY )) && [[ -z $t3_env_id ]]; then
      echo "note $t3_env_file not found yet (re-run ./install.sh after starting T3 Code once to stamp local host ID)"
    fi
  fi

  want_t3_theme=$T3_THEME
  t3_only_if_unset=0
  if [[ -z $want_t3_theme && $OS != darwin* ]] && (( ! t3_themes_obstructed )) &&
     [[ ! -e $HOME/.t3/userdata/desktop-settings.json && ! -L $HOME/.t3/userdata/desktop-settings.json ]]; then
    want_t3_theme='env-remote'
    t3_only_if_unset=1
  fi
  T3_SETTINGS=$HOME/.t3/userdata/settings.json
  t3_strict=0
  [[ -n $T3_THEME ]] && t3_strict=1
  t3_legacy_favs='[]'
  if (( ! DRY )) && [[ -f $HOME/.t3/userdata/client-settings.json && ! -L $HOME/.t3/userdata/client-settings.json ]]; then
    t3_legacy_favs=$(jq -cs 'if length == 1 and (.[0] | type) == "object" and (.[0].favorites | type) == "array" then .[0].favorites else [] end' "$HOME/.t3/userdata/client-settings.json" 2>/dev/null) || t3_legacy_favs='[]'
    [[ -n $t3_legacy_favs ]] || t3_legacy_favs='[]'
  fi
  t3_settings_filter=$(cat <<'JQ'
    def merge_favs($pinned; $existing):
      reduce ($pinned + (if ($existing | type) == "array" then
        [ $existing[] | select((type == "object") and ((.provider | type) == "string") and ((.model | type) == "string")) ]
      else [] end))[] as $f (
        [];
        if any(.[]; .provider == $f.provider and .model == $f.model) then . else . + [$f] end
      );
    if ($cur | length) == 0 then {}
    elif ($cur | length) == 1 and ($cur[0] | type) == "object" then $cur[0]
    else error("settings.json is not a JSON object")
    end
    | . as $c
    | ($c * $add[0])
    | if (($add[0].favorites // []) | length) > 0 then
        .favorites = merge_favs($add[0].favorites; (if ($c.favorites | type) == "array" then $c.favorites else $legacy_favs end))
      else .
      end
    | if ($add[0].defaultAppearance // "") == "" then .
      elif ($c.defaultAppearance // "") == $add[0].defaultAppearance
         and (($c.defaultAppearanceSetAt | type) == "string")
         and (($c.defaultAppearanceSetAt | length) > 0)
      then .
      else . + {defaultAppearanceSetAt: (now | todateiso8601)}
      end
    | if $theme == "" then .
      elif $only_unset == 1 and ((.defaultTheme | type) == "string") and ((.defaultTheme | length) > 0) then .
      elif (.defaultTheme // "") == $theme then .
      else . + {defaultTheme: $theme, defaultThemeSetAt: (now | todateiso8601)}
      end
    | if $worktrees == "" then . else .worktreesDirectory = $worktrees end
JQ
)
  if (( DRY )) && [[ -n $SSD_DIR ]]; then echo "+ set worktreesDirectory=$SSD_DIR/worktrees in $T3_SETTINGS"; fi
  merge_t3_json "t3/settings.fragment.json" "$T3_SETTINGS" "$t3_strict" "JSON object" "$t3_settings_filter" \
    --slurpfile add "$REPO/t3/settings.fragment.json" \
    --arg worktrees "${SSD_DIR:+$SSD_DIR/worktrees}" \
    --arg theme "$want_t3_theme" \
    --argjson only_unset "$t3_only_if_unset" \
    --argjson legacy_favs "$t3_legacy_favs"
  if (( DRY )) && [[ -n $want_t3_theme ]]; then
    if (( t3_only_if_unset )); then
      echo "+ merge defaultTheme=$want_t3_theme into $T3_SETTINGS (when unset)"
    else
      echo "+ merge defaultTheme=$want_t3_theme into $T3_SETTINGS"
    fi
  fi

  T3_CLIENT_SETTINGS=$HOME/.t3/userdata/client-settings.json
  if [[ $OS == darwin* || -e $HOME/.t3/userdata/desktop-settings.json || -e $T3_CLIENT_SETTINGS ]]; then
    t3_client_filter=$(cat <<'JQ'
      def tokens: [.term] + (.aliases // []);
      def norm_tok: sub("^\\s+"; "") | sub("\\s+$"; "") | ascii_downcase;
      (if ($cur | length) == 0 then {}
       elif ($cur | length) == 1 and ($cur[0] | type) == "object" then $cur[0]
       else error("client-settings.json is not a JSON object")
       end) as $c
      | $add[0] as $a
      | ($c.speechCustomWords // []) as $local
      | ($c * $a)
      | .speechCustomWords = (
          # T3 normalizes Unicode tokens. jq's ASCII case folding is safe only for ASCII.
          if any(($local + $a.speechCustomWords)[] | tokens[]; test("[^\\x00-\\x7F]")) then $local
          else ($a.speechCustomWords | map(tokens[] | norm_tok)) as $reserved
          | ($local | map(select((tokens | map(norm_tok) - $reserved | length) == (tokens | length)))) as $kept
          | ($a.speechCustomWords + $kept) as $merged
          | if ($merged | length) <= 100 then $merged else $local end
          end
        )
JQ
)
    merge_t3_json "t3/client-settings.fragment.json" "$T3_CLIENT_SETTINGS" 0 "JSON object" "$t3_client_filter" \
      --slurpfile add "$REPO/t3/client-settings.fragment.json"
  fi

  T3_KEYBINDINGS=$HOME/.t3/userdata/keybindings.json
  if [[ $OS == darwin* || -e $HOME/.t3/userdata/desktop-settings.json || -e $T3_KEYBINDINGS || -L $T3_KEYBINDINGS ]]; then
    t3_kb_filter=$(cat <<'JQ'
      (if ($cur | length) == 0 then []
       elif ($cur | length) == 1 and ($cur[0] | type) == "array" then $cur[0]
       else error("keybindings.json is not a JSON array")
       end) as $c
      | $add[0] as $a
      | ($a | map(.command) | unique) as $cmds
      | [ $c[] | select((type == "object") and ((.command | type) == "string") and ([.command] - $cmds | length) == 1) ] + $a
      | if length > 256 then error("exceeds 256 keybindings") else . end
JQ
)
    merge_t3_json "t3/keybindings.fragment.json" "$T3_KEYBINDINGS" 0 "JSON array" "$t3_kb_filter" \
      --slurpfile add "$REPO/t3/keybindings.fragment.json"
  fi
fi

echo "== Rex orchestrator skill for agy (the source Claude's skill links to)"
REX_SKILL=$HOME/.claude/skills/rex-orchestrator
if [[ -d $REX_SKILL ]]; then
  link_to "$(cd "$REX_SKILL" && pwd -P)" "$HOME/.gemini/config/skills/rex-orchestrator"
else
  echo "skip $REX_SKILL not found: agy gets no rex-orchestrator skill"
fi
for old in "$HOME/Desktop/antigravity-instructions.md" "$HOME/.gemini/SUBSCRIPTION-AGENTS.md"; do
  [[ -e $old ]] && echo "note $old is no longer loaded by agy. Remove it once agy quotes the shared rules marker (docs/guides/agent-rules.md)."
done

echo "== Rex skill and hooks (rex skill setup)"
# rex is on PATH only inside Rex, so fall back to the CLI the Rex server keeps in Application Support.
REX_BIN=${DOTFILES_REX_BIN-$(command -v rex || echo "$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")}
if [[ -z $REX_BIN || ! -x $REX_BIN ]]; then
  echo "skip rex not found: open Rex once, then re-run install.sh"
elif (( DRY )); then
  echo "+ rex skill setup"
else
  "$REX_BIN" skill setup || echo "warn rex skill setup failed: run it by hand" >&2
fi

echo "== identity (local only: ~/.config/jj/conf.d/identity.toml — never in this repo)"
IDENTITY=$HOME/.config/jj/conf.d/identity.toml
NAME='' EMAIL=''
OP_SIGN=/Applications/1Password.app/Contents/MacOS/op-ssh-sign
toml() { local s=${1//\\/\\\\}; printf '"%s"' "${s//\"/\\\"}"; }
# key_info <input>: sets KEY (jj signing.key), PROG (signer), PUB (public key text) from a
# public key line ("ssh-ed25519 AAAA...", signed via an agent) or a path to a .pub file.
key_info() {
  local in=${1/#\~/$HOME}
  if [[ $in == ssh-* || $in == ecdsa-* || $in == sk-* ]]; then
    KEY=$in PUB=$in
    if [[ -x $OP_SIGN ]]; then PROG=$OP_SIGN; else PROG=/usr/bin/ssh-keygen; fi
  elif [[ -f $in ]]; then
    PUB=$(<"$in")
    # A private key path passes -f too, and PUB ends up in allowed_signers.
    if [[ $PUB == *$'\n'* || ! ( $PUB == ssh-* || $PUB == ecdsa-* || $PUB == sk-* ) ]]; then
      PUB=''; echo "!! '$1' is not a public key file (expected one 'ssh-...' line, e.g. a .pub file)" >&2; return 1
    fi
    KEY=$in PROG=/usr/bin/ssh-keygen
  else
    echo "!! '$1' is neither a public key line nor an existing .pub file" >&2; return 1
  fi
}
if [[ -f $IDENTITY ]]; then
  echo "ok   $IDENTITY"
elif (( DRY )); then
  echo "+ create $IDENTITY (asks for name, emails, signing keys)"
elif [[ -z ${DOTFILES_NAME:-} && ! -t 0 ]]; then
  mkdir -p "${IDENTITY%/*}"; cp "$REPO/jj/identity.example.toml" "$IDENTITY"; chmod 600 "$IDENTITY"
  echo "!! no terminal: copied the template to $IDENTITY — edit it before committing"
  echo "   commit signing is off until you fill in and uncomment its [signing] block"
  echo "   (or re-run with DOTFILES_NAME, DOTFILES_EMAIL, DOTFILES_SIGNING_KEY and optionally DOTFILES_PERSONAL_DIR, DOTFILES_PERSONAL_EMAIL, DOTFILES_PERSONAL_KEY set)"
else
  # Values come from DOTFILES_* env vars (non-interactive, e.g. Claude running SETUP_PROMPT.md)
  # or from prompts.
  # read takes the variable *name* from $var on purpose (indirect assignment).
  # shellcheck disable=SC2229
  ask() { local var=$1 prompt=$2 env=$3; if [[ -n ${DOTFILES_NAME:-} ]]; then printf -v "$var" '%s' "${!env:-}"; else read -rp "  $prompt" "$var"; fi; }
  [[ -z ${DOTFILES_NAME:-} ]] && echo "Set up your commit identity (stored only on this machine)."
  ask NAME   "Full name: " DOTFILES_NAME
  ask EMAIL  "Email, used in every repo: " DOTFILES_EMAIL
  if [[ -n ${DOTFILES_NAME:-} && -z $EMAIL ]]; then
    echo "!! DOTFILES_EMAIL must not be empty when DOTFILES_NAME is set" >&2; exit 2
  fi
  while [[ -z $NAME ]]; do read -rp "  Full name: " NAME; done
  while [[ -z $EMAIL ]]; do read -rp "  Email: " EMAIL; done
  ask KEYIN  "Signing key — public key line or path to .pub (empty = don't sign): " DOTFILES_SIGNING_KEY
  KEY='' PROG='' PUB=''
  while [[ -n $KEYIN ]] && ! key_info "$KEYIN"; do [[ -n ${DOTFILES_NAME:-} ]] && exit 1; read -rp "  Signing key (empty = don't sign): " KEYIN; done

  # Optional second identity (e.g. personal next to a work account) for every repo in
  # one folder of your choice.
  PEMAIL='' PDIR='' PKEY='' PPROG='' PPUB=''
  if [[ -n ${DOTFILES_NAME:-} ]]; then
    PEMAIL=${DOTFILES_PERSONAL_EMAIL:-} PDIR=${DOTFILES_PERSONAL_DIR:-}
    if [[ -n $PEMAIL && -z $PDIR || -z $PEMAIL && -n $PDIR ]]; then
      echo "!! set DOTFILES_PERSONAL_EMAIL and DOTFILES_PERSONAL_DIR together, or neither" >&2; exit 2
    fi
  else
    read -rp "  Use a second identity for the repos in one folder (e.g. personal projects)? [y/N] " yn
    if [[ $yn == [yY]* ]]; then
      while [[ -z $PDIR ]]; do read -rp "  Folder for those repos (e.g. ~/src/personal): " PDIR; done
      while [[ -z $PEMAIL ]]; do read -rp "  Email for that folder: " PEMAIL; done
    fi
  fi
  if [[ -n $PEMAIL ]]; then
    ask PKEYIN "Signing key for that folder — key line or .pub path (empty = same as above): " DOTFILES_PERSONAL_KEY
    while [[ -n $PKEYIN ]] && ! key_info "$PKEYIN"; do [[ -n ${DOTFILES_NAME:-} ]] && exit 1; read -rp "  Signing key for that folder: " PKEYIN; done
    [[ -n $PKEYIN ]] && PKEY=$KEY PPROG=$PROG PPUB=$PUB
    if [[ -n $KEYIN ]]; then key_info "$KEYIN"; else KEY='' PROG='' PUB=''; fi
    # One spelling for jj and git: ~/... inside $HOME (portable), absolute elsewhere.
    PDIR=${PDIR/#\~/$HOME}; PDIR=${PDIR%/}
    [[ $PDIR == /* ]] || { echo "!! folder must be an absolute path or start with ~: $PDIR" >&2; exit 2; }
    mkdir -p "$PDIR"
    # jj --when.repositories and git includeIf gitdir: compare against the physical repo path,
    # so a symlinked folder would silently never match.
    PDIR=$(cd "$PDIR" && pwd -P)
    HOME_REAL=$(cd "$HOME" && pwd -P)
    PDIR_ABS=$PDIR
    if [[ $PDIR == "$HOME_REAL"/* ]]; then PDIR_ABS=$HOME${PDIR#"$HOME_REAL"}; PDIR="~${PDIR#"$HOME_REAL"}"; fi
  fi
  mkdir -p "${IDENTITY%/*}"
  # NAME and EMAIL are assigned indirectly by ask (printf -v / read).
  # shellcheck disable=SC2153
  {
    echo "# Local identity + commit signing (NOT in the dotfiles repo). Template: jj/identity.example.toml"
    echo; echo "[user]"; echo "name = $(toml "$NAME")"; echo "email = $(toml "$EMAIL")"
    if [[ -n $KEY ]]; then
      echo; echo "[signing]"; echo 'backend = "ssh"'; echo 'behavior = "own"'
      echo "key = $(toml "$KEY")"; echo "backends.ssh.program = $(toml "$PROG")"
      echo 'backends.ssh.allowed-signers = "~/.config/git/allowed_signers"'
    fi
    if [[ -n $PEMAIL ]]; then
      echo; echo "# Second identity for every repo under $PDIR (override elsewhere: sign-as personal)"
      echo '[[--scope]]'; echo "--when.repositories = [$(toml "$PDIR")]"
      echo '[--scope.user]'; echo "email = $(toml "$PEMAIL")"
      if [[ -n $PKEY ]]; then
        echo '[--scope.signing]'; echo "key = $(toml "$PKEY")"; echo "backends.ssh.program = $(toml "$PPROG")"
      fi
    fi
  } > "$IDENTITY"
  chmod 600 "$IDENTITY"
  echo "ok   wrote $IDENTITY"

  # git: same identity + SSH signing, only where git has nothing configured yet
  if ! git config --global user.signingkey >/dev/null 2>&1 && [[ -n $KEY ]]; then
    git config --global gpg.format ssh
    git config --global user.signingkey "$KEY"
    git config --global gpg.ssh.program "$PROG"
    # Literal ~ on purpose: git expands it when reading the value, keeping the config portable.
    # shellcheck disable=SC2088
    git config --global gpg.ssh.allowedSignersFile "~/.config/git/allowed_signers"
    git config --global commit.gpgsign true
    git config --global tag.gpgsign true
    echo "ok   git signing (default key)"
  fi
  mkdir -p "$HOME/.config/git"; (umask 077; touch "$HOME/.config/git/allowed_signers"); chmod 600 "$HOME/.config/git/allowed_signers"
  [[ -n $PUB ]]  && ! grep -qsF "$EMAIL "  "$HOME/.config/git/allowed_signers" && echo "$EMAIL namespaces=\"git\" $PUB"  >> "$HOME/.config/git/allowed_signers"
  [[ -n $PPUB ]] && ! grep -qsF "$PEMAIL " "$HOME/.config/git/allowed_signers" && echo "$PEMAIL namespaces=\"git\" $PPUB" >> "$HOME/.config/git/allowed_signers"
  if [[ -n $PEMAIL ]] && ! git config --global --get-all "includeIf.gitdir:$PDIR/.path" >/dev/null 2>&1; then
    PGIT=$HOME/.config/git/personal.gitconfig
    git config -f "$PGIT" user.email "$PEMAIL"
    if [[ -n $PKEY ]]; then
      git config -f "$PGIT" user.signingkey "$PKEY"
      git config -f "$PGIT" gpg.ssh.program "$PPROG"
    fi
    git config --global "includeIf.gitdir:$PDIR/.path" "$PGIT"
    echo "ok   git second identity for $PDIR ($PGIT)"
  fi
fi

# ~/.config/dotfiles/config: machine settings read by zshrc. DOTFILES_DIR is where this repo
# lives. DOTFILES_PERSONAL_DIR is the second identity's folder, taken from this run's answers
# or from an existing identity.toml. DOTFILES_SSD_DIR, DOTFILES_DOCKER_HOST and
# DOTFILES_SURFACE_HOST were resolved at the top.
echo "== machine settings (~/.config/dotfiles/config)"
if [[ -z ${PDIR_ABS:-} && -f $IDENTITY ]]; then
  PDIR_ABS=$(sed -n 's/^--when\.repositories = \["\(.*\)"\]$/\1/p' "$IDENTITY" | head -1)
  PDIR_ABS=${PDIR_ABS/#\~/$HOME}
  [[ $PDIR_ABS == */path/to/* ]] && PDIR_ABS=''   # still the template placeholder
fi
if (( DRY )); then
  echo "+ write $CONF (DOTFILES_DIR=$REPO${PDIR_ABS:+, DOTFILES_PERSONAL_DIR=$PDIR_ABS}${SSD_DIR:+, DOTFILES_SSD_DIR=$SSD_DIR}${DOCKER_HOST_ALIAS:+, DOTFILES_DOCKER_HOST=$DOCKER_HOST_ALIAS}${SURFACE_HOST:+, DOTFILES_SURFACE_HOST=$SURFACE_HOST})"
else
  mkdir -p "${CONF%/*}"
  {
    echo "# Written by install.sh, read by zshrc. Re-run install.sh to update."
    printf 'DOTFILES_DIR=%q\n' "$REPO"
    [[ -n ${PDIR_ABS:-} ]] && printf 'DOTFILES_PERSONAL_DIR=%q\n' "$PDIR_ABS"
    if [[ -n $SSD_DIR ]]; then printf 'DOTFILES_SSD_DIR=%q\n' "$SSD_DIR"; fi
    if [[ -n $DOCKER_HOST_ALIAS ]]; then printf 'DOTFILES_DOCKER_HOST=%q\n' "$DOCKER_HOST_ALIAS"; fi
    if [[ -n $SURFACE_HOST ]]; then printf 'DOTFILES_SURFACE_HOST=%q\n' "$SURFACE_HOST"; fi
  } > "$CONF.tmp"
  if cmp -s "$CONF.tmp" "$CONF"; then rm -f "$CONF.tmp"; echo "ok   $CONF (unchanged)"
  else mv "$CONF.tmp" "$CONF"; echo "ok   wrote $CONF"; fi
fi

echo "== git identity (copy from jj config if git has none)"
if git config --global user.email >/dev/null 2>&1; then
  echo "ok   git identity"
elif ! command -v jj >/dev/null; then
  echo "skip git identity: jj not installed (run brew bundle) — set it with git config --global user.email" >&2
else
  # From /, so a --when.repositories scope (the personal folder) can never apply.
  name=${NAME:-$(cd / && jj config get user.name 2>/dev/null || true)}
  email=${EMAIL:-$(cd / && jj config get user.email 2>/dev/null || true)}
  # Never copy jj/identity.example.toml's placeholders into git.
  if [[ $email == you@work.example || $name == "Your Name" ]]; then
    echo "skip git identity: $IDENTITY still has placeholders — edit it, then re-run" >&2
  else
    [[ -n $name ]]  && run git config --global user.name "$name"
    [[ -n $email ]] && run git config --global user.email "$email"
  fi
fi
command -v difft >/dev/null && run git config --global alias.dft '-c diff.external=difft diff'

OIT_APP=${DOTFILES_OPENINTERMINAL_APP-/Applications/OpenInTerminal.app}
if [[ $OS == darwin* && -n $OIT_APP && -d $OIT_APP ]]; then
  echo "== OpenInTerminal (Finder context menu)"
  if (( DRY )); then "$REPO/scripts/configure-openinterminal.sh" --dry-run
  else "$REPO/scripts/configure-openinterminal.sh" ||
    echo "OpenInTerminal setup failed: run ./scripts/configure-openinterminal.sh to retry" >&2
  fi
fi

if (( SHOTTR )); then
  echo "== screenshot shortcuts (turn off the macOS ones so Shottr can take them)"
  # AppleSymbolicHotKeys IDs: 28 ⇧⌘3, 29 ⌃⇧⌘3, 30 ⇧⌘4, 31 ⌃⇧⌘4, 184 ⇧⌘5.
  for id in 28 29 30 31 184; do
    run defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" '<dict><key>enabled</key><false/></dict>'
  done
  # Applies the change without logging out. Overridable so tests never touch the real session.
  ACTIVATE=${DOTFILES_ACTIVATE_SETTINGS:-/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings}
  if [[ -x $ACTIVATE ]]; then run "$ACTIVATE" -u
  else echo "skip applying now: $ACTIVATE not found, log out and back in" >&2; fi
  echo "ok   now assign ⇧⌘3, ⇧⌘4 and ⇧⌘5 in Shottr → Preferences → Hotkeys, and turn on Launch at login"
fi

if (( BREW )); then
  # After the links, so mise reads the linked mise/config.toml. From $HOME, so a project's
  # mise.toml in the current folder is not installed instead.
  echo "== global mise tools"
  if ! command -v mise >/dev/null; then
    echo "skip mise install: mise not installed"
  else
    for dir in ${DOTFILES_RUSTUP_DIRS-/opt/homebrew/opt/rustup/bin /home/linuxbrew/.linuxbrew/opt/rustup/bin}; do
      [[ -d $dir ]] && PATH=$dir:$PATH
    done
    run mise --cd "$HOME" install ||
      echo "mise install failed: the links are in place, run dotfiles-update in a new shell to retry" >&2
  fi
fi

echo "== agent surface"
if (( DRY )); then
  DOTFILES_SURFACE_HOST=$SURFACE_HOST python3 "$REPO/scripts/sync-agent-surface.py" --dry-run
else
  DOTFILES_SURFACE_HOST=$SURFACE_HOST python3 "$REPO/scripts/sync-agent-surface.py"
fi

echo "== checks"
(( DRY )) || rm -f "$HOME"/.zcompdump* 2>/dev/null || true   # pick up new completions on next shell
echo "done — open a new terminal tab (or: exec zsh)"
