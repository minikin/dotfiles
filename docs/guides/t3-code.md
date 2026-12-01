# T3 Code

`install.sh` installs six per-host dark themes into `~/.t3/userdata/themes/` and links Antigravity skill and plugin manifests into each T3 Code provider profile. On Linux, `t3-server-setup` bootstraps a headless T3 server behind Tailscale Serve and installs the same themes.

## Theme families

`t3/themes/` carries two dark families. Both keep sidebar rows free of background washes and distinguish linked machines through the row machine icon, a `2px` selected-row bar, the details-card machine icon, a `1px` bottom header hairline, and the composer outline:

| Family | Files | Palette and host cues |
| --- | --- | --- |
| **T3 Native** | `env-local-primary`, `env-local-secondary`, `env-remote` | Stock `#0A0A0A` neutral dark canvas, `#050505` sidebar, `#346BF1` accent. Primary Mac: Sky `#79C0F1`. Secondary Mac: Orchid `#D4A3DF`. Remote host: Warm Sand `#DDAE6C`. |
| **Ink Meridian** | `ink-meridian-primary`, `ink-meridian-secondary`, `ink-meridian-remote` | `#101623` slate-indigo canvas and terminal from Rex's `ink-meridian` palette, `#0B101A` sidebar, `#83A8F2` accent with `#101623` ink, `#7CBF8E` and `#DE6E7C` diffs. Primary Mac: Cyan `#87CEE2`. Secondary Mac: Magenta `#BDA3EC`. Remote host: Yellow `#E9C78C`. |

T3 Code opens theme files with `O_NOFOLLOW` and ignores symlinks, so `install.sh` and `t3-server-setup` write regular files and stamp `00000000-0000-0000-0000-000000000000` with `~/.t3/userdata/environment-id`.

## macOS setup

1. Launch T3 Code once on a fresh Mac before running `./install.sh` so `~/.t3/userdata/environment-id` exists when the themes are stamped. If `./install.sh` ran before first launch, re-run `./install.sh` once after opening T3 Code.
2. Run `./install.sh` with `DOTFILES_T3_THEME` to copy all six themes and record `defaultTheme` in `~/.t3/userdata/settings.json`:

   ```sh
   cd ~/src/dotfiles
   DOTFILES_T3_THEME=ink-meridian-primary ./install.sh
   ```

   Running `./install.sh` without `DOTFILES_T3_THEME` copies and stamps all six files without modifying `~/.t3/userdata/settings.json`.
3. Switch themes at any time from **Settings, Appearance** or the `t3` CLI:

   ```sh
   t3 theme set ink-meridian-primary    # Rex Ink Meridian (#101623)
   t3 theme set env-local-primary       # T3 Native (#0A0A0A)
   t3 theme clear                       # remove the server default theme
   t3 theme show                        # show active and published themes
   ```

   `t3 theme set` updates only the local T3 server and Desktop app, not remote Desktop clients, and `t3 theme set <path-to-theme.json>` publishes and activates a standalone theme JSON file in one step. `t3 theme clear` removes `defaultTheme` from `settings.json` while leaving connected clients on their current theme. Pick **T3 Code** in **Settings, Appearance** to return a Desktop window to the stock theme.

## Two Macs: relative vs fixed host colors

Pick one convention across your Macs:

- **Relative mode (`*-primary` on both Macs)**: set `ink-meridian-primary` (or `env-local-primary`) on every Mac. Whichever Mac you sit at shows its own threads in Cyan (`#87CEE2`) or Sky (`#79C0F1`), and threads on the other Mac in Magenta (`#BDA3EC`) or Orchid (`#D4A3DF`).
- **Fixed-machine mode (`*-primary` on Mac 1, `*-secondary` on Mac 2)**: set `ink-meridian-primary` on the first Mac and `ink-meridian-secondary` on the second Mac. Mac 1 stays Cyan and Mac 2 stays Magenta on both screens.

Remote Linux VMs (`cloud`, `server`, and `linux` machine icons) render in Yellow (`#E9C78C`) or Warm Sand (`#DDAE6C`) in both modes.

## Headless Linux server (`t3-server-setup`)

On a Linux dev VM (see [Dev VM on AWS](dev-vm.md)) with Tailscale connected and HTTPS certificates enabled on the tailnet, `t3-server-setup` installs `t3`, configures Tailscale Serve and `systemd` user linger, installs all six stamped themes into `~/.t3/userdata/themes/`, and sets `defaultTheme` to `env-remote` when unset:

```sh
t3-server-setup --check     # read-only check of Tailscale, systemd, runtime and tools
t3-server-setup             # install or update T3 service, Tailscale Serve and themes
t3-server-setup --pair      # print a pairing link on an interactive TTY
t3-server-setup --protect   # set or rotate server passcode protection on an interactive TTY
```

To use `Ink Meridian` on the Linux host instead of `env-remote`, pass `DOTFILES_T3_THEME=ink-meridian-remote ./install.sh` or run `t3 theme set ink-meridian-remote`.

## Antigravity skills and plugins

For each profile directory matching `~/.t3/userdata/providers/antigravity/*/config`, `install.sh` links `~/.gemini/config/skills.json` and `~/.gemini/config/plugins.json` so T3's Antigravity provider discovers `~/.agents/skills` and `~/.gemini/config/plugins`. Existing regular files in a profile are kept untouched, and `hooks.json` is never linked into T3 profiles because a non-empty profile `hooks.json` disables T3's Antigravity text generation. See [install.sh](../reference/install-sh.md) and [Files](../reference/files.md) for backup and path details.
