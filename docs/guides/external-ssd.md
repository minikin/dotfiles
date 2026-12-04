# External SSD on two Macs

Both Macs run agents. The external SSD is plugged into one of them, the
storage Mac, which keeps everything on it: code, worktrees, build output,
toolchains, caches, agent data and the Docker data. The other Mac works on its
own internal disk.

| | Storage Mac | Other Mac |
|---|---|---|
| Drive | Plugged in, APFS, mounted at `/Volumes/ExtremeSSD` | Not mounted |
| T3 Code | Server with `worktreesDirectory` on the drive | Default `~/.t3/worktrees`, storage Mac linked as a second host |
| Code, toolchains, caches, agent data | On the drive, linked from `$HOME` | Internal disk |
| Cargo | `CARGO_HOME` on the drive | Unchanged |
| Docker | OrbStack with its data on the drive | Its own OrbStack, the storage Mac's over ssh for large images |

The drive is not shared over the network. git, cargo and file watchers make
thousands of small-file calls, and each one becomes a round trip to the
storage Mac. Over Thunderbolt Bridge, creating 20,000 1 KB files took 82 s
over SMB and 99 s over NFSv3, against 1.2 s on the drive itself, and a
clean cargo build took twice as long over NFS. SMB also lets both Macs hold
the same `flock` at once, and OrbStack cannot keep its VM disk on a network
share.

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
binaries. The old `~/.cargo` only has to keep `config.toml` and
`credentials.toml`, the targets of those links. Its `registry`, `git` and
`bin` folders are unused once `CARGO_HOME` is on the drive.

`install.sh` does not move OrbStack, sccache or anything else in `$HOME`:

- **OrbStack data**: Settings, Storage, move the data location to
  `/Volumes/ExtremeSSD/orbstack`. OrbStack writes it as `data_dir` in
  `~/.orbstack/vmconfig.json`.
- **sccache**: put the local cache level on the drive with `[cache.disk] dir`
  in `~/Library/Application Support/Mozilla.sccache/config`.
- **Code, toolchains, caches and agent data**: see the next section.

### Move home folders to the drive

Folders such as `~/GitHub`, `~/.rustup`, `~/.cache`, `~/.local/share`, `~/go`,
`~/.npm`, `~/.t3`, `~/.claude`, `~/.codex` and `~/.gemini` move to
`/Volumes/ExtremeSSD/home` and leave a symlink at the old path. Links work
where environment variables do not: launch agents and GUI apps never read
`~/.zshenv`, and T3's launch agent stores absolute `~/.local/share/mise`
paths in its `PATH`.

Copy with Homebrew's rsync 3 (`brew install rsync`). The `/usr/bin/rsync` that
ships with macOS is openrsync, which keeps neither hard links nor extended
attributes. Copy once while the Mac keeps working, then stop T3
(`launchctl bootout gui/$(id -u)/com.t3tools.t3code.service`) and the agents,
since T3 runs from `~/.t3/runtime` and agents keep databases open. Run the
copy again for the last changes and swap each folder:

```sh
d=/Volumes/ExtremeSSD/home
/opt/homebrew/bin/rsync -aHXN --delete ~/.rustup/ $d/.rustup/
mv ~/.rustup ~/.rustup.old && ln -s $d/.rustup ~/.rustup
```

Go keeps its module cache read-only, so copy `~/go` with `--chmod=Du+w` and
run `chmod -R u+w` on the old copy before deleting it.

macOS blocks launch agents from external volumes unless the program has Full
Disk Access, so T3's service exits with code 78 after its folder moves. In
System Settings, Privacy & Security, Full Disk Access, add the `t3` binary
from `~/.t3/runtime/versions/<version>/`. A T3 update installs a new binary
that needs the grant again. launchd opens the job's log file before the
program starts, so also point the launch agent's log at the internal disk:

```sh
p=~/Library/LaunchAgents/com.t3tools.t3code.service.plist
plutil -replace StandardOutPath -string ~/Library/Logs/t3-boot-service.log $p
plutil -replace StandardErrorPath -string ~/Library/Logs/t3-boot-service.log $p
launchctl bootout gui/$(id -u)/com.t3tools.t3code.service
launchctl bootstrap gui/$(id -u) $p
```

Delete the `.old` copies once T3 and the agents start again. Leave
`~/Library/Caches` on the internal disk: macOS and sandboxed apps expect a
real folder there.

With these links the storage Mac cannot start T3, an agent or a build while
the drive is unplugged.

The drive counts as mounted only when it is on another device than `$HOME`,
so a folder left at `/Volumes/ExtremeSSD` after unplugging does not fill the
internal disk. With the drive unplugged, `CARGO_HOME` falls back to
`~/.cargo`, but T3 cannot create worktrees, OrbStack does not start, and
builds fail while sccache's cache folder is on the drive. Plug it in before
starting agents. Stop OrbStack (`orb stop`) before ejecting the drive, since
its VM disk lives there.

The drive is not encrypted by default. Worktrees hold copied `.env*` files,
so prefer an encrypted APFS volume on a drive that leaves the desk.

## Other Mac

Install as usual, without `DOTFILES_SSD_DIR`. T3 keeps this Mac's worktrees
in `~/.t3/worktrees` and OrbStack keeps its data in `~/.orbstack`, both on the
internal disk.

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

### Docker on the storage Mac

A large image can run on the storage Mac without making it the default:

```sh
docker context create macbook2 --docker host=ssh://macbook2
docker --context macbook2 run ...
```

Its containers cannot bind-mount this Mac's folders, since the paths are
resolved on the storage Mac.

To send all of this Mac's Docker work there instead, install with:

```sh
DOTFILES_DOCKER_HOST=macbook2 ./install.sh
```

`install.sh` creates the same context and makes it current, so `docker` and
`infra up` run on the storage Mac and use its OrbStack. It refuses an
existing context of that name that points anywhere else. The context goes
through the ssh alias, so it follows the cable and falls back to Wi-Fi with
it. It also turns off OrbStack's `docker.set_context`, which would switch back
to the local daemon on every start. Stop this Mac's own OrbStack with
`orb stop`, turn off `app.start_at_login` with `orb config set`, and once
nothing there is needed, free its disk with `orb reset`. While the storage Mac
sleeps, `docker` fails with an ssh error. `docker context use orbstack`
switches back to the local daemon.

Published ports listen on the storage Mac, so `localhost:6379` from
[Local infra](local-infra.md) answers on this Mac only through a forward.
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
(`linkedEnvironmentsEnabled` is on in `t3/settings.fragment.json`). The host
picker in the composer (`Cmd+Shift+H`, or `Ctrl+Shift+H` to cycle) then
chooses where a thread runs, before its first message. Threads on this Mac's
own host use its internal disk. Threads on the storage Mac use the drive, and
the project must exist there too.

T3 reaches a linked host over the network it was linked with, Tailscale or
T3's relay, so it keeps working without the cable.
