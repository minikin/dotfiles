# install.sh

`install.sh` links the configs into `$HOME`, appends the mise line to
`~/.zprofile` and the ssh `PATH` to `~/.zshenv`, merges the Claude Code settings and the agy hook, links the
Rex orchestrator skill for agy, writes the local commit
identity and records the machine settings in `~/.config/dotfiles/config`. It is safe to run again: anything already in place prints `ok`.

## Usage

```sh
./install.sh             # install
./install.sh --dry-run   # print every action, change (almost) nothing
./install.sh --shottr    # also free the screenshot shortcuts for Shottr
./install.sh --all       # brew bundle, install and --shottr in one command
just install --dry-run   # the same through the justfile
```

| Argument    | Effect                                                                                                    |
| ----------- | --------------------------------------------------------------------------------------------------------- |
| none        | Full install.                                                                                             |
| `--dry-run` | Prints each command as `+ <command>` instead of running it. Skips the identity prompts and the jq check. |
| `--brew`    | Runs `brew bundle --file <repo>/Brewfile` before the links. On Linux it pipes `scripts/linux-brewfile.sh`, the Brewfile without its `cask` lines and the lines tagged `# macos-only`, into `brew bundle --file=-`. Without `brew` on `PATH` it prints `Homebrew is required for --brew` and exits 1 before changing anything. When `brew bundle` fails, it prints `brew bundle failed (exit <n>), dotfile installation has not started.` and a hint to run `brew install --cask --adopt <cask>` if Homebrew reported an app already in `/Applications`, then exits with `brew bundle`'s status. |
| `--shottr`  | Adds the screenshot shortcuts step, see [Screenshot shortcuts](#screenshot-shortcuts). Combines with `--dry-run`. On Linux it prints `skip --shottr: macOS only` and does nothing. |
| `--all`     | The same as `--brew --shottr`. |
| `--help`, `-h` | Prints the usage comment from the top of the script and exits 0. |

Arguments are read in order. An unknown one prints the usage line and exits 2
without changing anything.

## Environment variables

| Variable                  | Used for                                       | Empty or unset means                     |
| ------------------------- | ---------------------------------------------- | ---------------------------------------- |
| `DOTFILES_NAME`           | `user.name`. Also switches off every prompt.   | Prompts, or the template without a TTY.  |
| `DOTFILES_EMAIL`          | Main `user.email`, used in every repo.         | Exit 2 when `DOTFILES_NAME` is set.      |
| `DOTFILES_SIGNING_KEY`    | Main signing key: public key line or `.pub` path. | No signing.                           |
| `DOTFILES_PERSONAL_DIR`   | Folder for the second identity's repos, for example `~/src/personal`. Absolute or starting with `~`, created if missing. | One identity everywhere. |
| `DOTFILES_PERSONAL_EMAIL` | Email for repos inside `DOTFILES_PERSONAL_DIR`. | One identity everywhere.                |
| `DOTFILES_PERSONAL_KEY`   | Signing key for repos inside `DOTFILES_PERSONAL_DIR`. | The main key applies there too.   |
| `DOTFILES_OS` | Operating system the script acts for, compared against `darwin*`. The tests set it to run the Linux path on a Mac. | `$OSTYPE` |
| `DOTFILES_ACTIVATE_SETTINGS` | Program `--shottr` runs with `-u` to apply the shortcut change. The tests point it at a fake. | `/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings` |
| `DOTFILES_OPENINTERMINAL_APP` | Path to `OpenInTerminal.app`. Empty skips the OpenInTerminal step, which `fake_home` sets in tests. | `/Applications/OpenInTerminal.app` |
| `DOTFILES_LSREGISTER` | Path to macOS `lsregister` used by `scripts/configure-openinterminal.sh`. Empty in tests skips LaunchServices registration. | `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister` |
| `DOTFILES_OIT_POLL_SLEEP` | Seconds `scripts/configure-openinterminal.sh` waits between container checks after launching `OpenInTerminal.app`. Tests set `0`. | `0.5` |
| `DOTFILES_T3_THEME` | Theme ID written to `~/.t3/userdata/settings.json` (any `t3/themes/<id>.json` theme or a built-in T3 theme). | Unset on macOS, `env-remote` on Linux when `defaultTheme` is unset or empty and `desktop-settings.json` is absent. |
| `DOTFILES_SSD_DIR` | Mount point of the external drive this Mac keeps worktrees and the cargo home on, for example `/Volumes/ExtremeSSD`. Absolute or starting with `~`, not `/`. Saved in `~/.config/dotfiles/config`, so later runs keep it. See [External SSD on two Macs](../guides/external-ssd.md). | Unset keeps the saved value. Empty removes it and leaves T3's `worktreesDirectory` as it is. |
| `DOTFILES_DOCKER_HOST` | ssh host alias whose Docker this Mac uses, for example `macbook2`. The script creates a docker context of that name with `host=ssh://<alias>` and makes it current. Two to 63 letters, digits, `.`, `_` or `-`, starting with a letter or digit, and not `default`. Saved like `DOTFILES_SSD_DIR`. | Unset keeps the saved value. Empty removes it and leaves the current docker context. |
| `DOTFILES_SURFACE_HOST` | Which agent skills `scripts/sync-agent-surface.py` keeps on this machine: `op` for the main Mac, `older` for the older MacBook, `dev` for the dev VM. Saved like `DOTFILES_SSD_DIR`, and the script also reads the saved value when `just surface-rollout` runs it. | Unset keeps the saved value. With no value at all, the script deletes no skills and prints `skip skill deletes`. It still edits plugins and MCP servers. Empty removes the saved value. |
| `DOTFILES_SSD_MOUNT_CHECK` | `0` accepts any existing folder as the mounted drive, in `install.sh` and `ssd.zsh`. The tests set it, since their temporary folders are not mount points. | `1`: the folder must be a mount point. |

`DOTFILES_NAME` is the switch. With it set, all six values come from the
environment and a missing one is an empty answer. An empty `DOTFILES_EMAIL`
prints `DOTFILES_EMAIL must not be empty when DOTFILES_NAME is set` and exits
2 before anything is written. Without it, the other five
variables are not read at all. The variables only matter when
`~/.config/jj/conf.d/identity.toml` does not exist yet.

`DOTFILES_PERSONAL_DIR` and `DOTFILES_PERSONAL_EMAIL` are set together or not
at all. Only one of them prints
`set DOTFILES_PERSONAL_EMAIL and DOTFILES_PERSONAL_DIR together, or neither`
and exits 2 before anything is written. `DOTFILES_PERSONAL_KEY` is read only
when both are set.

A relative `DOTFILES_SSD_DIR` or `/` prints `DOTFILES_SSD_DIR must be an
absolute path other than /`, and a `DOTFILES_DOCKER_HOST` that is not a plain
alias prints
`DOTFILES_DOCKER_HOST must be an ssh host alias`. A `DOTFILES_SURFACE_HOST`
other than `op`, `older` or `dev` prints
`DOTFILES_SURFACE_HOST must be op, older or dev`. All three exit 2 before
anything is written. Unlike the identity variables, these three are read on
every run.
The saved values are read from the config file as text, never sourced.
`zsh/zshrc` does not export them, so a shell opened before a change cannot
hand an old value back to the next run.

## Steps

The script prints a `==` header before each step.

| Step | Header                       | What it does                                                                                     |
| ---- | ---------------------------- | ------------------------------------------------------------------------------------------------ |
| 0    | `== brew bundle`             | Only with `--brew` or `--all`: installs everything in the `Brewfile`, then runs `rustup default stable` when Homebrew's rustup has no default toolchain. |
| 1    | `== symlinks`                | Links each repo file below into `$HOME`, then moves Ghostty's macOS config aside.               |
| 2    | `== .zprofile`               | Appends `zsh/zprofile.snippet` to `~/.zprofile` if the mise shims line is missing, and the keg-only rustup `PATH` line if an older snippet has none. |
| 3    | `== .zshenv`                 | Appends `zsh/zshenv.snippet` and the `ssd.zsh` source line to `~/.zshenv`, each only if its marker line is missing. |
| 4    | `== external SSD`            | With `DOTFILES_SSD_DIR` mounted: creates `worktrees` and `cargo-home` on the drive and links `cargo-home/config.toml` and `cargo-home/credentials.toml` to their `~/.cargo` copies when the drive has none, since cargo reads its user config and registry tokens only from `CARGO_HOME`. The drive counts as mounted when its `stat` device differs from that of `$HOME`, so a folder left at the mount path on the internal disk does not, and a subfolder of the drive does. Warns when it is not mounted, prints `skip` without it. |
| 5    | `== Docker on <alias>`       | Only with `DOTFILES_DOCKER_HOST`: creates the docker context with `host=ssh://<alias>` if missing and makes it current. An existing context of that name with another endpoint stops the install with exit 2 before anything is written. With OrbStack installed it runs `orb config set docker.set_context false`, since OrbStack otherwise switches the context back to `orbstack` whenever it starts. Warns when `DOCKER_HOST` or `DOCKER_CONTEXT` is set, because either overrides the current context. Skipped without the `docker` CLI. |
| 6    | `== Claude Code settings`    | Merges `claude/settings.fragment.json` into `~/.claude/settings.json`.                           |
| 7    | `== Codex hooks` | Merges `codex/hooks.fragment.json` into `~/.codex/hooks.json`. |
| 8    | `== agy hooks`               | Merges `agy/hooks.fragment.json` into `~/.gemini/config/hooks.json`.                             |
| 9    | `== T3 Code Antigravity provider config (skills, plugins)` | Ensures `~/.gemini/config/skills.json` and `~/.gemini/config/plugins.json`, then links them into `~/.t3/userdata/providers/antigravity/*/config/` without replacing provider-specific regular files or linking `hooks.json`. |
| 10   | `== T3 Code config and themes`          | Copies `t3/themes/*.json` as regular files into `~/.t3/userdata/themes/` (stamping `~/.t3/userdata/environment-id`), merges server and desktop preferences and shortcuts, and sets `defaultTheme` in `~/.t3/userdata/settings.json` when `DOTFILES_T3_THEME` is set or on Linux when unset. With `DOTFILES_SSD_DIR` it also sets `worktreesDirectory` to `<drive>/worktrees`, and `--dry-run` prints that value. |
| 11   | `== Rex orchestrator skill for agy` | Links `~/.gemini/config/skills/rex-orchestrator` to the directory `~/.claude/skills/rex-orchestrator` resolves to, and prints a `note` for old agy rule files. |
| 12   | `== identity`                | Writes `~/.config/jj/conf.d/identity.toml` and the matching git config, if the file is missing. |
| 13   | `== machine settings`        | Writes `~/.config/dotfiles/config` with `DOTFILES_DIR` and, when set, `DOTFILES_PERSONAL_DIR`, `DOTFILES_SSD_DIR` and `DOTFILES_DOCKER_HOST`. |
| 14   | `== git identity`            | Copies the main `user.name` and `user.email` into global git config if git has no email.        |
| 15   | `== OpenInTerminal (Finder context menu)` | Only on macOS when `/Applications/OpenInTerminal.app` exists: runs `scripts/configure-openinterminal.sh`. |
| 16   | `== screenshot shortcuts`    | Only with `--shottr`: turns off the macOS screenshot shortcuts.                                  |
| 17   | `== global mise tools`       | Only with `--brew` or `--all`: puts Homebrew's keg-only rustup on `PATH` and runs `mise --cd ~ install`. A failure prints `mise install failed: ...` and the install goes on. |
| 18   | `== agent surface`           | Runs `scripts/sync-agent-surface.py` so `agents/surface.json` removes the listed plugins, skill directories and local MCP servers, and vendored skill names leave the skill updaters' lock files. It never passes `--rollout`: the vendored plugins (`rollout_uninstall_plugins`) go only through `just surface-rollout`, run after the per-provider loader check lists the vendored skills. `--dry-run` prints the plan and writes nothing. `--cli` also uninstalls marketplace plugins. Account-synced plugins are forced off, and claude.ai connector credentials stay on the account. |
| 19   | `== checks`                  | Runs `ghostty +validate-config` and, unless `--dry-run`, deletes `~/.zcompdump*`.               |

## Linked files

| Repo file                | Link created                          |
| ------------------------ | ------------------------------------- |
| `ghostty/config`         | `~/.config/ghostty/config`            |
| `zsh/zshrc`              | `~/.zshrc`                            |
| `zsh/jj.zsh`             | `~/.config/zsh/jj.zsh`                |
| `zsh/sign.zsh`           | `~/.config/zsh/sign.zsh`              |
| `zsh/infra.zsh`          | `~/.config/zsh/infra.zsh`             |
| `zsh/navi.zsh`           | `~/.config/zsh/navi.zsh`              |
| `zsh/reload.zsh`         | `~/.config/zsh/reload.zsh`            |
| `zsh/remote.zsh`         | `~/.config/zsh/remote.zsh`            |
| `zsh/ssd.zsh`            | `~/.config/zsh/ssd.zsh`               |
| `navi/` (directory)      | `~/.local/share/navi/cheats/dotfiles` |
| `infra/compose.yaml`     | `~/.config/devinfra/compose.yaml`     |
| `starship/starship.toml` | `~/.config/starship.toml`             |
| `jj/config.toml`         | `~/.config/jj/config.toml`            |
| `mise/config.toml`       | `~/.config/mise/config.toml`          |
| `claude/CLAUDE.md`       | `~/.claude/CLAUDE.md`                 |
| `claude/statusline.sh`   | `~/.claude/statusline.sh`             |
| `claude/notify.sh`       | `~/.claude/notify.sh`                 |
| `claude/guard-push.sh`   | `~/.claude/guard-push.sh`             |
| `claude/session-context.sh` | `~/.claude/session-context.sh`     |
| `claude/where.sh`        | `~/.claude/where.sh`                  |
| `agents/AGENTS.md`       | `~/.codex/AGENTS.md`                  |
| `agents/AGENTS.md`       | `~/.config/dotfiles/AGENTS.md` (the path `agy/GEMINI.md` includes) |
| `agy/GEMINI.md`          | `~/.gemini/GEMINI.md`                 |
| `agy/guard-agents.zsh`   | `~/.gemini/config/hooks/dotfiles-guard-agents.zsh` |
| `bin/agent-preflight`    | `~/.local/bin/agent-preflight`        |
| `bin/dotfiles-update`    | `~/.local/bin/dotfiles-update`        |
| `bin/devvm`              | `~/.local/bin/devvm`                  |
| `bin/t3-server-setup`    | `~/.local/bin/t3-server-setup`        |
| `bin/gh`                 | `~/.local/bin/gh`                     |
| `bin/shipwright`         | `~/.local/bin/shipwright`             |
| `agents/shipwright/hooks/dispatch.sh` | `~/.config/dotfiles/shipwright-hook.sh` |
| `agents/shipwright/hooks/common.sh` | `~/.config/dotfiles/shipwright-common.sh` |
| Every folder under `agents/skills/`, from `scripts/skill-links.sh` | Same names under `~/.agents/skills/` (agy, Kimi Code, Grok, the T3 Cursor worker), `~/.codex/skills/` and, unless its `PROVENANCE.md` has a `claude: plugin` line, `~/.claude/skills/` |

Each link is an absolute symlink to the file in the checkout. For each
destination:

1. If the destination already resolves to the repo file (`[[ dest -ef src ]]`),
   it prints `ok   <dest>` and moves on. This also covers a parent directory
   that is itself a link into the repo, so the script never renames the
   repo's own file.
2. Otherwise it creates the parent directory, moves anything at the
   destination (a file, a directory or a broken link) to
   `<dest>.bak-<stamp>`, and creates the link.

A skill link backs up to
`~/.config/dotfiles/skill-backups/<folder>/<name>.bak-<stamp>` instead, where
`<folder>` is the skills folder with `/` replaced by `_` (such as
`.claude_skills`). A CLI would load a backup left beside the link as a second
copy of the skill. Each backup adds a line to
`~/.config/dotfiles/skill-backups/MANIFEST.tsv`: the backup path, the original
path, the kind (`link`, `dir` or `file`) and, for a link, its `readlink`
target. A moved relative link no longer resolves, so
`scripts/restore-skill-backup.sh <backup>` restores from the manifest: it
removes the repo link at the original path and recreates the link with its
recorded target, or moves the folder back.

If `~/.local/bin/gh` is already a regular executable that is not this wrapper
(such as a standalone `gh` binary), `install.sh` skips it with a warning
instead of moving it aside.

After the links, if
`~/Library/Application Support/com.mitchellh.ghostty/config.ghostty` exists,
it is moved to `config.ghostty.bak-<stamp>`. Ghostty reads that file after
`~/.config/ghostty/config`, so any copy of it overrides the linked config.

`just drift` reads the same `link` lines and the `scripts/skill-links.sh` list, and reports each destination as
`linked`, `elsewhere` (a symlink that does not resolve to the repo file,
printed with its target), `same (copy)`, `DIFFERS` or `missing`. When
`~/.claude/skills/rex-orchestrator` exists it also reports
`~/.gemini/config/skills/rex-orchestrator` against the directory that skill
resolves to.

## What it writes

### `~/.zprofile`

If no line in `~/.zprofile` contains `mise activate zsh --shims`, the script
appends an empty line and the contents of `zsh/zprofile.snippet`:

```zsh
# mise shims for non-interactive login shells (scripts, IDE tasks);
# interactive shells get full `mise activate` from .zshrc
# /opt/homebrew on macOS, Linuxbrew's prefix on Linux, plus Homebrew's keg-only rustup. Missing ones are left out.
typeset -U path
path=(/opt/homebrew/{bin,sbin}(N) /home/linuxbrew/.linuxbrew/{bin,sbin}(N) {/opt/homebrew,/home/linuxbrew/.linuxbrew}/opt/rustup/bin(N) ${CARGO_HOME:-$HOME/.cargo}/bin(N) $path)
if (( $+commands[mise] )); then eval "$(mise activate zsh --shims)"; fi
```

The append happens once (an older `.zprofile` that lacks `opt/rustup/bin` also gets the rustup `PATH` line appended once). Later edits to your local file stay intact, so copy updated snippet lines into existing `~/.zprofile` or `~/.zshenv` files by hand when upgrading while keeping local customizations.

### `~/.zshenv`

If no line in `~/.zshenv` contains `dotfiles: PATH for non-interactive ssh
logins`, the script appends an empty line and the contents of
`zsh/zshenv.snippet`:

```zsh
# dotfiles: PATH for non-interactive ssh logins
# `ssh host cmd` and Moshi setting up osewa read only ~/.zshenv, not .zprofile or .zshrc,
# so moshi-hook (Homebrew) and osewa (~/.local/bin) must be on PATH here.
# /opt/homebrew on macOS, Linuxbrew's prefix on Linux. A missing one is left out.
typeset -U path
path=($HOME/.local/bin /opt/homebrew/bin(N) /home/linuxbrew/.linuxbrew/bin(N) $path)
```

A command run over ssh, such as `ssh host cmd` or Moshi setting up osewa,
starts a zsh that is neither a login nor an interactive shell, so it reads
`~/.zshenv` and nothing else, see
[Phone access with Moshi](../guides/phone-access.md). The append happens
once, like the `~/.zprofile` one.

A second block, marked `dotfiles: external SSD`, is appended the same way:

```zsh
# dotfiles: external SSD (CARGO_HOME on DOTFILES_SSD_DIR while it is mounted)
[[ -r $HOME/.config/zsh/ssd.zsh ]] && source $HOME/.config/zsh/ssd.zsh
```

`ssd.zsh` reads `~/.config/dotfiles/config` itself, because `~/.zshenv` runs
before `zshrc` loads it. When `$DOTFILES_SSD_DIR/cargo-home` exists and the
drive is mounted (the same device test against `$HOME` as step 4, with the
`zstat` builtin), it exports `CARGO_HOME` there and puts `$CARGO_HOME/bin` first on
`PATH`. The `.zprofile` snippet adds `${CARGO_HOME:-$HOME/.cargo}/bin`, so
login shells keep the drive's `bin` ahead of `~/.cargo/bin`. With the drive
unplugged it unsets a `CARGO_HOME` inherited from a parent that pointed at the
drive and drops its `bin` from `PATH`, so cargo uses `~/.cargo`. Any other
`CARGO_HOME` stays. The block is appended on every Mac and does nothing
without `DOTFILES_SSD_DIR`.

### `~/.claude/settings.json`

The merge needs `jq`. Without it the script prints
`jq is required` and exits 1.

| Part of the file             | Result                                                                   |
| ---------------------------- | ------------------------------------------------------------------------ |
| `permissions.allow`          | Existing list plus the fragment's list, sorted and deduplicated (`unique`). |
| `permissions.deny`           | Existing list plus the fragment's list, sorted and deduplicated.         |
| `hooks.<event>`              | For each event in the fragment, the installer combines your matcher groups and the bundled ones, sorted and deduplicated. Bundled timeouts replace earlier copies of the same group. Events only you have are kept. |
| Keys in the fragment         | Deep merge (`jq` `*`): the fragment's value wins. Today `env.JJ_EDITOR`, `statusLine` and `preferredNotifChannel`. |
| Every other key              | Kept as it was.                                                          |

A missing or empty `settings.json` counts as `{}`. The merge goes to a new
private temp file next to it first (`mktemp settings.json.merge.XXXXXX`), so
no existing file is overwritten. If `jq` fails (for example on invalid JSON), the
temp file is deleted, `settings.json` is left untouched, and the script
prints `settings merge failed` and exits 1.

Hook groups are deduplicated only when they are equal. After you change a
group in the fragment, such as its matcher, a re-run adds the new group and
keeps the old one, so delete the old one from `settings.json` by hand.

If the merged result equals the current file, the temp file is dropped and
the script prints `ok   ~/.claude/settings.json (unchanged)`. Otherwise an
existing file is copied to `settings.json.bak-<stamp>` and the merged file
replaces it with the old file's mode (read through a symlink, with BSD or GNU `stat`), and the script prints
`updated (backup: <file>)`. With no
`settings.json` at all it writes the merged fragment and prints `created`.

### `~/.codex/hooks.json`

The installer appends the Shipwright matcher groups from
`codex/hooks.fragment.json` to each event. It leaves existing groups in
order so their trust entries keep the same positions, and skips an exact
match on rerun. In Codex, use `/hooks` to review and trust the new hooks.
See [Shipwright](shipwright.md#hooks).

### `~/.gemini/config/hooks.json`

agy's hooks file. Each top-level key is a named hook. The merge is
`($cur[0] // {}) + $add[0]` with `agy/hooks.fragment.json`: it replaces the
`dotfiles-agent-guard` entry whole, so a stale `"enabled": false` in it does
not survive, and keeps every other named hook as it is. It uses the same
private temp file and keeps the file's mode. A missing or empty file counts as `{}`. Invalid JSON leaves the file
untouched: the script prints `agy hooks merge failed` and exits 1. The
unchanged, updated and created cases print the same lines as
`settings.json`, with a `hooks.json.bak-<stamp>` backup.

| Fragment key           | Event        | Matcher | Command                                              |
| ---------------------- | ------------ | ------- | ---------------------------------------------------- |
| `dotfiles-agent-guard` | `PreToolUse` | `*`     | `~/.gemini/config/hooks/dotfiles-guard-agents.zsh`, timeout 10 s |

### `~/.gemini/config/skills.json`, `plugins.json` and T3 Antigravity profiles

When `~/.agents/skills` or `~/.gemini/config/plugins` exists and the matching
`skills.json` or `plugins.json` does not exist yet in `~/.gemini/config/`,
`install.sh` creates it with `{ "entries": [{ "path": "<absolute dir>" }] }`
so T3 Code's Antigravity discovery reads an absolute path. Existing files are
kept untouched, and broken symlinks are skipped.

For each Antigravity profile directory matching
`~/.t3/userdata/providers/antigravity/*/config`, `install.sh` links those
`skills.json` and `plugins.json` manifests into `config/`. Provider-specific
regular files already present at either destination are preserved with `skip`
instead of replaced, and `hooks.json` is never linked into T3 profiles because
a non-empty profile `hooks.json` disables T3's Antigravity text generation.

### `~/.t3/userdata/themes`, `settings.json`, `client-settings.json`, and `keybindings.json`

T3 Code opens theme JSON files with `O_NOFOLLOW` and ignores symlinked themes,
so `install.sh` writes regular files for both dark families under
`~/.t3/userdata/themes/` (`env-local-primary.json`, `env-local-secondary.json`,
`env-remote.json`, `ink-meridian-primary.json`, `ink-meridian-secondary.json`,
and `ink-meridian-remote.json`). Any existing symlink or directory at a theme
path is moved to `<dest>.bak-<stamp>` first, and regular files whose content
differs are copied to `<dest>.bak-<stamp>` before updating while preserving
permissions. When `~/.t3/userdata/environment-id` is a regular file containing a
UUID, `install.sh` replaces `00000000-0000-0000-0000-000000000000` in the
installed copies so sidebar thread rows, details cards, and headers track the
local host. Before T3's first launch, that file does not exist yet, so
`install.sh` prints a note to re-run once T3 starts. If `~/.t3` or
`~/.t3/userdata` exists as a non-directory, `install.sh` warns and skips the
entire T3 config and themes section (exiting `1` when `DOTFILES_T3_THEME` is
set). If `~/.t3/userdata/themes` is a non-directory, it skips theme installation
(exiting `1` when `DOTFILES_T3_THEME` is set) and omits the implicit Linux
`env-remote` default while still merging settings fragments. See
[T3 Code](../guides/t3-code.md) for theme switching, shortcuts, and two-Mac
setups.

Three fragment merges run under `~/.t3/userdata/` using regular non-symlink file
guards and idempotent `replace_if_changed` backups:

- `settings.json` (`t3/settings.fragment.json`): merged on both macOS and Linux,
  preserving unrelated keys, prepending the fragment's five pinned `favorites`
  ahead of any extra local `favorites` without duplicates (falling back to
  `client-settings.json` when server `favorites` are unset), and keeping
  `defaultAppearanceSetAt` when `defaultAppearance` already matches.
  `defaultTheme` and `defaultThemeSetAt` are added only when
  `DOTFILES_T3_THEME` is set, or on headless Linux when `defaultTheme` is unset
  and `desktop-settings.json` is absent (`env-remote`). When `DOTFILES_T3_THEME`
  is set, a non-regular or invalid JSON target fails with
  `T3 settings merge failed` and exit `1`, whereas implicit runs warn and skip
  without stopping the install.
- `client-settings.json` (`t3/client-settings.fragment.json`): merged on macOS
  and whenever `desktop-settings.json` or `client-settings.json` exists. Existing
  client keys (such as `voiceMicrophone` and `favorites`) and any non-colliding
  `.speechCustomWords` entries stay intact, while any user entry whose
  normalized term or aliases overlap the fragment's dictionary is replaced so
  case-insensitive uniqueness holds. If either dictionary contains non-ASCII
  terms or aliases, or the merge would exceed 100 entries, the local dictionary
  stays intact. Non-regular or invalid JSON files warn and skip.
- `keybindings.json` (`t3/keybindings.fragment.json`): merged on desktop hosts
  or when the file exists. The installer removes existing entries whose
  `command` appears in the fragment and appends the fragment's platform-scoped
  bindings. It skips non-regular files, invalid JSON arrays, and merges that
  exceed 256 entries.

### `~/.gemini/config/skills/rex-orchestrator`

When `~/.claude/skills/rex-orchestrator` is a directory (usually a link into
a separate skills repo), the script links agy's skill to the physical path
it resolves to (`pwd -P`), so both tools load one source. No path to that
repo is in this one. Without Claude's skill it prints `skip`. An existing
link to the same target prints `ok`, anything else is moved to
`.bak-<stamp>` first.

When `~/Desktop/antigravity-instructions.md` or
`~/.gemini/SUBSCRIPTION-AGENTS.md` exists, the script prints a `note` that
agy no longer loads it. It never deletes either file.

### `~/.config/jj/conf.d/identity.toml`

Written only when the file does not exist. An existing file is never read or
changed: delete it and run the script again to redo the prompts.

| Situation                              | Result                                                         |
| -------------------------------------- | -------------------------------------------------------------- |
| File exists                            | `ok`, nothing else in this step runs.                          |
| `--dry-run`                            | Prints `+ create ...`.                                         |
| No `DOTFILES_NAME` and stdin not a TTY | Copies `jj/identity.example.toml`, mode 600, and prints a warning that commit signing is off until you fill in and uncomment its `[signing]` block. No git config is written. |
| `DOTFILES_NAME` set                    | Values from the `DOTFILES_*` variables.                        |
| Otherwise                              | Prompts on the terminal.                                       |

The prompts, in order:

| Prompt                                                                  | Variable                  |
| ----------------------------------------------------------------------- | ------------------------- |
| `Full name:`                                                            | `DOTFILES_NAME`           |
| `Email, used in every repo:`                                            | `DOTFILES_EMAIL`          |
| `Signing key — public key line or path to .pub (empty = don't sign):`   | `DOTFILES_SIGNING_KEY`    |
| `Use a second identity for the repos in one folder (e.g. personal projects)? [y/N]` | set both of the next two |
| `Folder for those repos (e.g. ~/src/personal):`                         | `DOTFILES_PERSONAL_DIR`   |
| `Email for that folder:`                                                | `DOTFILES_PERSONAL_EMAIL` |
| `Signing key for that folder — key line or .pub path (empty = same as above):` | `DOTFILES_PERSONAL_KEY` |

Any answer to the yes/no question that does not start with `y` or `Y` keeps
one identity and skips the last three prompts. An empty name or email is asked
again with `Full name:` or `Email:`. After `y`, the folder and email
prompts repeat until they get a non-empty answer.

The folder has its trailing `/` removed and a leading `~` expanded. A folder
that is still not an absolute path prints
`folder must be an absolute path or start with ~` and exits 2. Otherwise it
is created with `mkdir -p` and resolved to its physical path with `pwd -P`,
because jj and git match against the repo's physical path and a symlinked
folder would never match. Inside the resolved `$HOME` it is stored as
`~/...`, anywhere else as the resolved absolute path. That stored form is what
goes into `--when.repositories` and into git's `includeIf.gitdir:<folder>/`.

A signing key is read in one of two forms:

| Input                                                    | `signing.key`              | Signer program                                                                 | Public key for `allowed_signers` |
| -------------------------------------------------------- | -------------------------- | ------------------------------------------------------------------------------ | -------------------------------- |
| A line starting with `ssh-`, `ecdsa-` or `sk-`           | The line itself            | `/Applications/1Password.app/Contents/MacOS/op-ssh-sign` if executable, else `/usr/bin/ssh-keygen` | The line itself |
| A path to an existing file holding one line that starts with `ssh-`, `ecdsa-` or `sk-` (a leading `~` is expanded) | The expanded path | `/usr/bin/ssh-keygen` | The file's contents |

A file with more than one line, or one that does not start with `ssh-`,
`ecdsa-` or `sk-` (a private key, for example), prints `'<input>' is not a
public key file (expected one 'ssh-...' line, e.g. a .pub file)`. Anything
else prints `'<input>' is neither a public key line nor an existing .pub
file`. In both cases the prompt repeats at a terminal. With `DOTFILES_NAME`
set the script exits 1 and writes no identity file and no `allowed_signers`.

The file is written with mode 600. With every value given and
`~/src/personal` as the example folder, it looks like this (see [jj configuration](jj-config.md#identitytoml) for each key):

```toml
[user]
name = "Jane Doe"
email = "jane@work.example"

[signing]
backend = "ssh"
behavior = "own"
key = "ssh-ed25519 AAAA..."
backends.ssh.program = "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
backends.ssh.allowed-signers = "~/.config/git/allowed_signers"

# Second identity for every repo under ~/src/personal (override elsewhere: sign-as personal)
[[--scope]]
--when.repositories = ["~/src/personal"]
[--scope.user]
email = "jane@personal.example"
[--scope.signing]
key = "~/.ssh/id_ed25519_personal.pub"
backends.ssh.program = "/usr/bin/ssh-keygen"
```

`[signing]` is left out when the main key is empty, also when the second
identity has a key: that key goes only into `[--scope.signing]` and
`personal.gitconfig`, never into `[signing]` or the global git config. The comment and the
`[[--scope]]` block are left out with one identity. `[--scope.signing]` is
left out when the second key is empty, so the scope inherits the main
key. A key given as a path is written with `~` already expanded, so the
real file holds an absolute path where the example above shows the template's
`~/.ssh/...` form.

### `~/.config/dotfiles/config`

Written on every run, also when `identity.toml` already exists. `zsh/zshrc`
sources it with `set -a`, so every value is exported to every shell, except
`DOTFILES_SSD_DIR` and `DOTFILES_DOCKER_HOST`, which it unexports again.

```sh
# Written by install.sh, read by zshrc. Re-run install.sh to update.
DOTFILES_DIR=/Users/<you>/src/dotfiles
DOTFILES_PERSONAL_DIR=/Users/<you>/src/personal
DOTFILES_SSD_DIR=/Volumes/ExtremeSSD
DOTFILES_DOCKER_HOST=macbook2
```

| Variable                | Value                                                       | Written when |
| ----------------------- | ----------------------------------------------------------- | ------------ |
| `DOTFILES_DIR`          | The directory `install.sh` runs from, wherever the repo was cloned. | always |
| `DOTFILES_PERSONAL_DIR` | The second identity's folder as an absolute path. On this run's answers: `$HOME/...` when the resolved folder is inside the resolved `$HOME`, otherwise the resolved path. On later runs: the `--when.repositories` line in `identity.toml` with `~` expanded to `$HOME`. | there is a second identity |
| `DOTFILES_SSD_DIR`      | `DOTFILES_SSD_DIR` from this run without trailing `/` characters, or the saved value when the variable is unset. | it is non-empty |
| `DOTFILES_DOCKER_HOST`  | `DOTFILES_DOCKER_HOST` from this run, or the saved value when the variable is unset. | it is non-empty |

The template's placeholder folder `~/path/to/personal-repos` is never written
as `DOTFILES_PERSONAL_DIR`. Values are quoted with `printf %q`. The new
content goes to `config.tmp` first. If it matches the existing file, the
script prints `ok   ~/.config/dotfiles/config (unchanged)` and drops the temp
file, otherwise it replaces the file and prints `ok   wrote ...`. Under
`--dry-run` it prints `+ write ...` with the values it would write.

The [navi](shell-commands.md#navi-trust-and-navi-untrust) trust check reads
`DOTFILES_PERSONAL_DIR`, and the saved workflows in `navi/dotfiles.cheat` run
`cd "$DOTFILES_DIR"`.

### Global git config

Written in the same run as `identity.toml`, never on later runs.

| Key                           | Value                              | Written when                                       |
| ----------------------------- | ---------------------------------- | -------------------------------------------------- |
| `gpg.format`                  | `ssh`                              | git has no `user.signingkey` and a default key was given |
| `user.signingkey`             | the default key                    | same                                               |
| `gpg.ssh.program`             | the default signer program         | same                                               |
| `gpg.ssh.allowedSignersFile`  | `~/.config/git/allowed_signers` (literal `~`) | same                                    |
| `commit.gpgsign`              | `true`                             | same                                               |
| `tag.gpgsign`                 | `true`                             | same                                               |
| `includeIf.gitdir:<folder>/.path` | `~/.config/git/personal.gitconfig` | there is a second identity and the key is not set yet |

### `~/.config/git/allowed_signers`

Created empty if missing, then set to mode 600 (also when it already
existed). For the main identity and the second one, if any, a line

```text
<email> namespaces="git" <public key>
```

is appended unless `<email> ` (the email and a space) already appears
anywhere in the file.

### `~/.config/git/personal.gitconfig`

Written when there is a second identity and the global `includeIf` for its
folder is not set yet. With one identity the file does not exist, and
`sign-as personal` refuses to run.

| Key               | Value                       | Written when               |
| ----------------- | --------------------------- | -------------------------- |
| `user.email`      | the second email            | always                     |
| `user.signingkey` | the second key              | a second key was given     |
| `gpg.ssh.program` | the second signer program   | a second key was given     |

`install.sh` never writes `core.sshCommand`. `sign-as personal` reads it from
this file if you add it by hand (see [shell commands](shell-commands.md#sign-as)).

### git identity and alias

If `git config --global user.email` is empty and `jj` is installed, the script
sets global `user.name` and `user.email`. On the run that writes
`identity.toml`, it uses the name and email given in that run. Otherwise it
reads them with `jj config get`, run from `/` so that the second identity's
`--when.repositories` scope never applies, even when `install.sh` runs inside
that folder. If the email is `you@work.example` or the name is `Your Name`
(the template's values), it prints `skip git identity: ... still has
placeholders` to stderr and writes nothing. Without `jj` it prints a `skip`
line to stderr and goes on.

If `difft` is on `PATH`, it sets the global alias
`dft = -c diff.external=difft diff` every run.

### OpenInTerminal

Runs on macOS when `DOTFILES_OPENINTERMINAL_APP` (`/Applications/OpenInTerminal.app`
by default) exists. It invokes `scripts/configure-openinterminal.sh`, which:

1. Registers the app with `lsregister -f` on every run.
2. Launches the app hidden (`open -g -j -a`) only when
   `~/Library/Group Containers/group.wang.jianing.app.OpenInTerminal` or
   `~/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension/generalScript.scpt`
   is missing, waiting up to 5 seconds so `OpenInTerminal.app` finishes
   `firstSetup()` and writes its `.scpt` helpers before defaults are written.
3. Writes the 9 `group.wang.jianing.app.OpenInTerminal` preferences listed
   below in order via `defaults -container group.wang.jianing.app.OpenInTerminal`,
   with `FirstSetup = true` last so an interrupted write never marks setup
   complete. If any write fails (for example when macOS TCC blocks container
   writes from a non-interactive shell), it prints a
   `skip OpenInTerminal defaults:` message and continues.
4. Registers the `FinderSync` extension and requests enabling it with
   `pluginkit -a` and `pluginkit -e use -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension`
   on every run, reminding you to turn it on under System Settings, General,
   Login Items and Extensions (Finder or File Providers) if it stays off.

| Key | Value |
| --- | --- |
| `DefaultTerminal` | `Ghostty` |
| `DefaultEditor` | `Zed` |
| `HideContextMenuItems` | `false` |
| `ContextMenuUseSubmenu` | `false` |
| `CustomMenuApplyToContext` | `true` |
| `CustomMenuIconOption` | `original` |
| `PathEscapeOption` | `true` |
| `CustomMenuOptions` | `[{"name":"Zed","bundleId":"","type":"editor"}]` (UTF-8 data) |
| `FirstSetup` | `true` |

### Screenshot shortcuts

Runs only with `--shottr`. macOS has no setting for a default screenshot app,
so the step turns off its own shortcuts and leaves the keys free for Shottr
(`cask "shottr"` in the `Brewfile`). For each ID below it runs
`defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add <id> '<dict><key>enabled</key><false/></dict>'`.

| ID    | Shortcut | macOS action                     |
| ----- | -------- | -------------------------------- |
| `28`  | ⇧⌘3      | Save a picture of the screen     |
| `29`  | ⌃⇧⌘3     | Copy a picture of the screen     |
| `30`  | ⇧⌘4      | Save a picture of a selected area |
| `31`  | ⌃⇧⌘4     | Copy a picture of a selected area |
| `184` | ⇧⌘5      | Screenshot and recording options |

Then it runs `activateSettings -u` so the change applies without logging out.
If that program is missing it prints `skip applying now` to stderr, and the
change applies at the next login. The step does not set Shottr's own hotkeys.
Assign ⇧⌘3, ⇧⌘4 and ⇧⌘5 in Shottr under Preferences, Hotkeys, and turn on
Launch at login. To undo the step, tick the shortcuts again in System Settings
under Keyboard, Keyboard Shortcuts, Screenshots.

## Backups

Every backup is `<original path>.bak-<stamp>`, where `<stamp>` is
`date +%Y%m%d-%H%M%S` taken once at start, so all backups from one run share
it. When `<original path>.bak-<stamp>` already exists from an earlier run in
the same second, merged JSON and T3 theme backups append `.1`, `.2`, and so on.
The script never deletes a backup.

| What                                   | Backed up when                         |
| -------------------------------------- | -------------------------------------- |
| A link destination                     | It exists and does not resolve to the repo file. |
| `config.ghostty` under Application Support | It exists.                          |
| `~/.claude/settings.json`              | It exists and the merge changes it.    |
| `~/.t3/userdata/themes/*.json`         | A symlink, directory, or file with older content exists. |
| `~/.t3/userdata/settings.json`         | It exists and the `defaultTheme` update changes it. |

`~/.zprofile`, `~/.zshenv`, `identity.toml`, the git config files and `allowed_signers`
are appended to or written in place, without a backup.

## Exit status

The script runs under `set -euo pipefail`.

| Exit | Cause                                                                       |
| ---- | --------------------------------------------------------------------------- |
| `0`  | Finished. The last line is `done — open a new terminal tab (or: exec zsh)`. |
| `1`  | `--brew` and no `brew` on `PATH`.                                           |
| `brew bundle`'s | `--brew` and `brew bundle` failed. Packages it installed before the failure stay, and no dotfile step ran. |
| `1`  | `jq` is not installed (not checked under `--dry-run`).                      |
| `1`  | The settings merge failed. `settings.json` is untouched.                    |
| `1`  | The T3 settings merge failed with `DOTFILES_T3_THEME` set. `~/.t3/userdata/settings.json` is untouched. |
| `1`  | A bad signing key with `DOTFILES_NAME` set, including a file that is not a public key. No identity file is written. |
| `2`  | An unknown argument.                                                        |
| `2`  | An unknown `DOTFILES_T3_THEME` value.                                       |
| `2`  | `DOTFILES_NAME` is set and `DOTFILES_EMAIL` is empty.                       |
| `2`  | Only one of `DOTFILES_PERSONAL_DIR` and `DOTFILES_PERSONAL_EMAIL` is set.   |
| `2`  | The second identity's folder is neither absolute nor starts with `~`.       |
| non-zero | Any other failing command, for example `mkdir`, `mv` or `ln`.           |

A failing `ghostty +validate-config` prints Ghostty's errors and leaves out
the `ok   ghostty config valid` line, but does not stop the script. The check
runs only when `ghostty` is on `PATH` or
`/Applications/Ghostty.app/Contents/MacOS/ghostty` exists, and never under
`--dry-run`.

## Idempotency

| Step                 | Check that makes a second run a no-op                                  |
| -------------------- | ---------------------------------------------------------------------- |
| Links                | `dest -ef src`: already linked, prints `ok`.                           |
| `config.ghostty`     | Moved on the first run, so it no longer exists.                        |
| `~/.zprofile`        | `grep` for `mise activate zsh --shims`.                                |
| `~/.zshenv`          | `grep` for `dotfiles: PATH for non-interactive ssh logins`.            |
| Claude settings      | `jq` equality of the merged result and the current file.               |
| T3 Code themes       | `cmp` of the rendered copy and the current file, prints `(unchanged)`. |
| T3 settings          | Existing `defaultTheme` kept when Linux defaults apply, or `jq` equality when `DOTFILES_T3_THEME` matches. |
| Identity             | `identity.toml` exists.                                                |
| Machine settings     | `cmp` of the new content and the current file, prints `(unchanged)`.   |
| Git signing          | Only when git has no `user.signingkey`.                                |
| `allowed_signers`    | Only when no line contains the email followed by a space. Mode 600 is set again.        |
| Second git config    | Only when the `includeIf` key is not set.                              |
| Git identity         | Only when git has no `user.email`.                                     |
| `git dft` alias      | Set again each run to the same value.                                  |
| OpenInTerminal       | `open` runs only while the group container or `generalScript.scpt` is absent, while `lsregister -f`, `defaults -container` writes and `pluginkit` registration run idempotently on every macOS run. |
| Screenshot shortcuts | Written again each `--shottr` run with the same value.                 |

`tests/install.bats` checks that a second run makes no new backups and leaves
`settings.json` unchanged.
