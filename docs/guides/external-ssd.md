# External SSD on two Macs

One external SSD holds the agents' worktrees, build output, the cargo home and
the Docker data for two Macs. It is plugged into one of them, the storage Mac.
The other Mac, the client, sends its agent work and its Docker containers to
the storage Mac instead of writing to its own disk.

| | Storage Mac | Client Mac |
|---|---|---|
| Drive | Plugged in, APFS, mounted at `/Volumes/ExtremeSSD` | Not mounted |
| T3 Code | Server with `worktreesDirectory` on the drive | Desktop app linked to the storage Mac's server |
| Agents | Run here, worktrees and builds on the drive | Threads started on the storage Mac's host |
| Cargo | `CARGO_HOME` on the drive | Unchanged |
| Docker | OrbStack with its data on the drive | docker context over ssh to the storage Mac |

The drive is not shared over the network. git, cargo and file watchers make
thousands of small-file calls, which SMB over Thunderbolt slows down by an
order of magnitude, and OrbStack cannot keep its VM disk on a network share.
Running the work on the Mac that has the drive keeps every file access local.

## Format the drive

`fastWorktreeCheckout` clones worktrees with APFS copy-on-write, and git
worktrees need symlinks and Unix permissions, so the drive must be APFS.
Most external SSDs ship as exFAT. Check with:

```sh
diskutil info /Volumes/ExtremeSSD | grep Personality
```

Reformatting erases the drive. In Disk Utility, pick the drive, Erase, format
**APFS**.

## Storage Mac

Install with the drive mounted:

```sh
DOTFILES_SSD_DIR=/Volumes/ExtremeSSD ./install.sh
```

Delete any `CARGO_HOME` lines you added to `~/.zshenv` by hand before:
`ssd.zsh` replaces them and adds the mount check they lack.

`install.sh` creates `worktrees` and `cargo-home` on the drive, sets T3's
`worktreesDirectory` to `/Volumes/ExtremeSSD/worktrees` and saves
`DOTFILES_SSD_DIR` in `~/.config/dotfiles/config`, so later runs keep it. It
links `cargo-home/config.toml` and `credentials.toml` to the `~/.cargo`
copies, because cargo reads its user config and registry tokens only from
`CARGO_HOME`. Without the links it drops settings such as
`rustc-wrapper = "sccache"`, and `cargo login` writes tokens to the drive. The `~/.zshenv` block sources
`~/.config/zsh/ssd.zsh`, which sets `CARGO_HOME` for every shell, agent and
ssh command while the drive is mounted. Restart T3 Code to pick up the
worktree root. Existing worktrees stay where they are, new ones go to the
drive.

`CARGO_HOME` holds the crate registry, git checkouts and `cargo install`
binaries. Rust toolchains stay in `~/.rustup`, and Homebrew's rustup keeps its
`cargo` and `rustc` proxies in `/opt/homebrew/opt/rustup/bin`, so nothing has
to be reinstalled on the drive.

`install.sh` does not move OrbStack or sccache:

- **OrbStack data**: Settings, Storage, move the data location to
  `/Volumes/ExtremeSSD/orbstack`. OrbStack writes it as `data_dir` in
  `~/.orbstack/vmconfig.json`.
- **sccache**: put the local cache level on the drive with `[cache.disk] dir`
  in `~/Library/Application Support/Mozilla.sccache/config`.

The drive counts as mounted only when it is on another device than `$HOME`,
so a folder left at `/Volumes/ExtremeSSD` after unplugging does not fill the
internal disk. With the drive unplugged, `CARGO_HOME` falls back to
`~/.cargo`, but T3 cannot create worktrees, OrbStack does not start, and
builds fail while sccache's cache folder is on the drive. Plug it in before
starting agents. Stop OrbStack (`orb stop`) before ejecting the drive, since
its VM disk lives there.

The drive is not encrypted by default. Worktrees hold copied `.env*` files,
so prefer an encrypted APFS volume on a drive that leaves the desk.

## Client Mac

### Reach the storage Mac

Over a Thunderbolt cable the two Macs get a Thunderbolt Bridge network. Give
both a fixed address in System Settings, Network, Thunderbolt Bridge, for
example `10.10.10.1` and `10.10.10.2`. Without the cable, use Tailscale over
Wi-Fi. One ssh alias covers both: the `Match` block wins when the bridge
answers a ping, the `Host` block is the Wi-Fi fallback.

```sshconfig
Match originalhost macbook2 exec "ping -c 1 -W 100 10.10.10.2 >/dev/null 2>&1"
  HostName 10.10.10.2
  HostKeyAlias macbook2.tailnet.example

Host macbook2
  HostName macbook2.tailnet.example
  User <user on the storage Mac>
  ControlMaster auto
  ControlPath ~/.ssh/cm-%C
  ControlPersist 10m
```

`-W 100` is milliseconds in macOS `ping`, seconds on Linux. `HostKeyAlias`
keeps one `known_hosts` entry for both addresses. The `Control*` lines reuse
one connection, since the docker CLI opens a new ssh session on every call.
Check which address is in use with `ssh -G macbook2 | grep '^hostname'`.

### Install

```sh
DOTFILES_DOCKER_HOST=macbook2 ./install.sh
```

`install.sh` creates a docker context `macbook2` with `host=ssh://macbook2`
and makes it current, so `docker` and `infra up` run on the storage Mac and
use its OrbStack. It refuses an existing context of that name that points
anywhere else. The context goes through the ssh alias, so it follows the
cable and falls back to Wi-Fi with it. It also turns off OrbStack's
`docker.set_context`, which would switch back to the local daemon on every
start. Stop the client's own OrbStack with `orb stop`, turn off
`app.start_at_login` with `orb config set`, and once nothing there is needed,
free its disk with `orb reset`. While the storage Mac sleeps, `docker` fails with an ssh error.
`docker context use orbstack` switches back to the local daemon.

Published ports listen on the storage Mac, so `localhost:6379` from
[Local infra](local-infra.md) answers on the client only through a forward.
This opens the infra ports in the background, through the same alias:

```sh
ssh -fN -o ExitOnForwardFailure=yes \
  -L 6379:127.0.0.1:6379 -L 9092:127.0.0.1:9092 -L 8088:127.0.0.1:8088 \
  -L 16686:127.0.0.1:16686 -L 4317:127.0.0.1:4317 -L 4318:127.0.0.1:4318 \
  macbook2
```

Add an `-L` per port of a project's own containers. The forwards stay out of
the `macbook2` host block, because every docker call would try to bind them.

### T3 Code

Link the storage Mac's T3 server once as a linked environment
(`linkedEnvironmentsEnabled` is on in `t3/settings.fragment.json`). Then pick
the storage Mac in the composer's host picker (`Cmd+Shift+H`, or
`Ctrl+Shift+H` to cycle) before sending a thread's first message. The project must exist on the storage Mac too. Threads started on the
client's own host still write to the client's `~/.t3/worktrees`.

T3 reaches a linked host over the network it was linked with, Tailscale or
T3's relay, so it keeps working without the cable.
