# T3 Code

`install.sh` installs six per-host dark themes into `~/.t3/userdata/themes/`, merges shared T3 server, client, and keybinding fragments under `~/.t3/userdata/`, and links Antigravity skill and plugin manifests into each T3 Code provider profile. On Linux, `t3-server-setup` bootstraps a headless T3 server behind Tailscale Serve and installs the same themes and server defaults.

## Theme families

Both theme families tint the selected sidebar row and the host picker. The 3px line under the chat header and the composer outline follow the selected machine, including in an unsent draft. Auto Balance uses a neutral accent until a machine is selected. Machine icons carry the host color in the sidebar and thread details. Assistant prose paragraphs, headings, blockquotes, alert callouts, and text-only lists stay capped at `72ch` while code blocks, Markdown tables, diffs, and HTML previews span the full wide column. The themes also dim idle work rows, align digits in Markdown tables, outline inline code, and brighten scrollbar thumbs.

| Family | Files | Palette and host cues |
| --- | --- | --- |
| **T3 Native** | `env-local-primary`, `env-local-secondary`, `env-remote` | Stock `#0A0A0A` neutral dark canvas, `#050505` sidebar, `#346BF1` accent. Primary Mac: Sky `#79C0F1`. Secondary Mac: Orchid `#D4A3DF`. Remote host: Warm Sand `#DDAE6C`. |
| **Ink Meridian** | `ink-meridian-primary`, `ink-meridian-secondary`, `ink-meridian-remote` | `#101623` slate-indigo canvas and terminal from Rex's `ink-meridian` palette, `#0B101A` sidebar, `#83A8F2` accent with `#101623` ink, `#7CBF8E` and `#DE6E7C` diffs. Primary Mac: Cyan `#87CEE2`. Secondary Mac: Magenta `#BDA3EC`. Remote host: Yellow `#E9C78C`. |

T3 Code opens theme files with `O_NOFOLLOW` and ignores symlinks, so `install.sh` and `t3-server-setup` write regular files and stamp `00000000-0000-0000-0000-000000000000` with `~/.t3/userdata/environment-id`.

## macOS setup

1. On a fresh Mac, launch T3 Code once to create `~/.t3/userdata/environment-id` for theme stamping. Quit the desktop app before running `./install.sh` so it reads the updated client settings on its next launch.
2. Run `./install.sh` with `DOTFILES_T3_THEME` to copy all six themes and record `defaultTheme` in `~/.t3/userdata/settings.json`:

   ```sh
   cd ~/src/dotfiles
   DOTFILES_T3_THEME=ink-meridian-primary ./install.sh
   ```

   Running `./install.sh` without `DOTFILES_T3_THEME` copies and stamps all six themes, merges the server settings fragment, and keeps the selected macOS theme.
3. Switch themes at any time from **Settings, Appearance** or the `t3` CLI:

   ```sh
   t3 theme set ink-meridian-primary    # Rex Ink Meridian (#101623)
   t3 theme set env-local-primary       # T3 Native (#0A0A0A)
   t3 theme clear                       # remove the server default theme
   t3 theme show                        # show active and published themes
   ```

   `t3 theme set` updates only the local T3 server and Desktop app, not remote Desktop clients, and `t3 theme set <path-to-theme.json>` publishes and activates a standalone theme JSON file in one step. `t3 theme clear` removes `defaultTheme` from `settings.json` while leaving connected clients on their current theme. Pick **T3 Code** in **Settings, Appearance** to return a Desktop window to the stock theme.

## Synced settings and voice dictionary

On every run, `./install.sh` reapplies the server and client preferences listed below. Edit the fragments to change which values are synced. Settings outside the fragments, such as provider instances and microphone selection, keep their local values. The worktree root (`worktreesDirectory`) is set only when `DOTFILES_SSD_DIR` is, see [External SSD on two Macs](external-ssd.md), and extra local `favorites` are preserved after the five pinned models.

| Fragment | Target | What it sets |
| --- | --- | --- |
| `t3/settings.fragment.json` | `~/.t3/userdata/settings.json` | Dark default appearance, fast worktree checkout, `onReturn` idle compaction, linked environments, `newWorktreesStartFromOrigin`, `removeAgentCreditsOnMerge`, `continueThreadsAfterServerUpdate`, `sidebarAutoSettleOnMerge`, `7`-day `sidebarAutoSettleAfterDays`, five pinned `favorites` (`claude-opus-5-5`, `gpt-6.2-sol`, `gemini-pro-orchestrator`, `gemini-4-carbon`, `claude-sonnet-5-5`), `on-request` agent feedback, and repo-conventions PR writing instructions. |
| `t3/client-settings.fragment.json` | `~/.t3/userdata/client-settings.json` | `JetBrainsMono Nerd Font Mono` in code blocks and terminal at size `13`, `wide` chat and HTML preview width, `0ms` panel animation, side-by-side `split` diffs with files expanded, `24-hour` timestamps, persistent composer context strip, `hideSuccessful` tool visibility, thread usage details, math rendering, proactive panels, Ukrainian and Russian translation to English, and the `14`-term technical voice dictionary (`T3`, `T3 Code`, `agy`, `Antigravity`, `jj`, `Jujutsu`, `Codex`, `justfile`, `Bats`, `Tailscale`, `Ink Meridian`, `mise`, `Rex`, `Orca`). Merged on macOS or when desktop client files exist. |
| `t3/keybindings.fragment.json` | `~/.t3/userdata/keybindings.json` | Eleven platform-scoped entries covering seven custom shortcuts across macOS, Linux, and Windows. T3 loads these alongside its built-in shortcuts. |

The installer keeps non-colliding custom voice terms, extra starred `favorites`, and unrelated keybindings. It keeps the entire local voice dictionary if the merge would exceed 100 entries or if either dictionary contains non-ASCII terms or aliases.

## Shortcuts

Custom and companion built-in shortcuts in T3 Code (full list in [Keybindings](../reference/keybindings.md#t3-code)).

| macOS | Linux and Windows | Action | Source |
| --- | --- | --- | --- |
| `Ctrl+Shift+H` | `Ctrl+Alt+H` | Cycle linked host in an unsent draft | `t3/keybindings.fragment.json` |
| `Ctrl+Shift+R` | `Ctrl+Alt+R` | Run project `check` script | `t3/keybindings.fragment.json` |
| `Cmd+.` | `Ctrl+.` | Stop current thread turn | `t3/keybindings.fragment.json` |
| `Ctrl+Shift+B` | `Ctrl+Alt+Shift+B` | Maximize or restore right panel | `t3/keybindings.fragment.json` |
| `Cmd+Alt+Up`, `Down` | `Ctrl+Alt+Up`, `Down` | Adjust reasoning effort | `t3/keybindings.fragment.json` |
| `Cmd+Alt+R` | `Ctrl+Alt+G` | Regenerate thread title | `t3/keybindings.fragment.json` |
| `Cmd+Shift+H` | `Ctrl+Shift+H` | Open composer host picker | T3 built-in |
| `Cmd+Shift+M`, then `Cmd+1..9` | `Ctrl+Shift+M`, then `Ctrl+1..9` | Jump to numbered rows in the open picker section | T3 built-in |
| `Cmd+Shift+S` | `Ctrl+Shift+S` | Settle active thread | T3 built-in |
| `Cmd+Alt+A` | `Ctrl+Alt+A` | Select theme | T3 built-in |
| `Cmd+Shift+D` | `Ctrl+Shift+D` | Toggle voice dictation | T3 built-in |
| `Cmd+Enter` | `Ctrl+Enter` | Send draft in background or alternate follow-up | T3 built-in |

## Two Macs: relative vs fixed host colors

Pick one convention across your Macs:

- **Relative mode (`*-primary` on both Macs)**: set `ink-meridian-primary` (or `env-local-primary`) on every Mac. Whichever Mac you sit at shows its own threads in Cyan (`#87CEE2`) or Sky (`#79C0F1`), and threads on the other Mac in Magenta (`#BDA3EC`) or Orchid (`#D4A3DF`).
- **Fixed-machine mode (`*-primary` on Mac 1, `*-secondary` on Mac 2)**: set `ink-meridian-primary` on the first Mac and `ink-meridian-secondary` on the second Mac. Mac 1 stays Cyan and Mac 2 stays Magenta on both screens.

Remote Linux VMs (`cloud`, `server`, and `linux` machine icons) render in Yellow (`#E9C78C`) or Warm Sand (`#DDAE6C`) in both modes. In single-line sidebar mode, rows omit machine icons, so remote threads read the machine icon from the persistent composer context strip or the open thread details card and fall back to the secondary non-local tint only if both are hidden.

## Headless Linux server (`t3-server-setup`)

On a Linux dev VM (see [Dev VM on AWS](dev-vm.md)) with Tailscale connected and HTTPS certificates enabled on the tailnet, `t3-server-setup` installs `t3`, configures Tailscale Serve and `systemd` user linger, installs all six stamped themes into `~/.t3/userdata/themes/`, and sets `defaultTheme` to `env-remote` when unset:

```sh
t3-server-setup --check     # read-only check of Tailscale, systemd, runtime and tools
t3-server-setup             # install or update T3 service, Tailscale Serve and themes
t3-server-setup --pair      # print a pairing link on an interactive TTY
t3-server-setup --protect   # protect the Linux systemd service from OOM kills
```

To use `Ink Meridian` on the Linux host instead of `env-remote`, pass `DOTFILES_T3_THEME=ink-meridian-remote ./install.sh` or run `t3 theme set ink-meridian-remote`.

## Antigravity skills and plugins

For each profile directory matching `~/.t3/userdata/providers/antigravity/*/config`, `install.sh` links `~/.gemini/config/skills.json` and `~/.gemini/config/plugins.json` so T3's Antigravity provider discovers `~/.agents/skills` and `~/.gemini/config/plugins`. Existing regular files in a profile are kept untouched, and `hooks.json` is never linked into T3 profiles because a non-empty profile `hooks.json` disables T3's Antigravity text generation. See [install.sh](../reference/install-sh.md) and [Files](../reference/files.md) for backup and path details.
