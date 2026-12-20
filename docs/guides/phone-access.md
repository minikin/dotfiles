# Phone access

A terminal app on the phone reaches this Mac over Tailscale with ssh or
mosh, then attaches to `herdr`. mosh keeps the session through network
changes and sleep, ssh is the fallback.

## What runs on the Mac

| Piece | Started by | After a reboot |
|---|---|---|
| Remote Login (`sshd`) | macOS, at boot | Running. |
| Tailscale app | login item | Back in the state it was in: connected only if you left it connected. |
| `mosh-server` | the phone's mosh client, over ssh | Starts on the next connection. |
| herdr server | the first `herdr` attach | Starts when the phone attaches. Panes and agents from before the reboot are gone. |

With FileVault on, a reboot stops at the unlock screen. Until you log in at
the Mac, Tailscale does not run and the phone cannot connect.

## Set up once

1. `./install.sh --brew` installs `mosh` and `herdr` and appends
   `zsh/zshenv.snippet` to `~/.zshenv`.
2. Turn on Remote Login in System Settings under General, Sharing.
3. Turn on Tailscale on the Mac and on the phone.
4. Add the Mac to the phone's terminal app by its Tailscale name, with mosh
   as the connection type.
5. Run `remote-check`.

mosh needs UDP from the phone to the Mac, on a port in 60000 to 61000.
Tailscale carries it, but a tailnet ACL or a firewall on the Mac that allows
only ssh breaks mosh. `remote-check` checks that ssh works and finds
`mosh-server`. It does not test UDP.

## After a reboot

Log in at the Mac, then run `remote-check`:

```text
note FileVault is on: after a reboot nothing below runs until you log in at the Mac
ok   tailscale: connected as <mac>.<tailnet>.ts.net
ok   tailscale: exit node online
ok   ssh: Remote Login is on
ok   ssh: logins find mosh-server and herdr
ok   herdr: server running
```

A `!!` line names the fix and makes `remote-check` return 1. A `warn` line
clears on the next connection from the phone. `remote-check` only reads
state, it never starts anything.

## When mosh does not connect

mosh starts `mosh-server` with a command over ssh. sshd runs that command in
a zsh that reads only `~/.zshenv`, so without the snippet neither
`~/.local/bin` nor `/opt/homebrew/bin` is on its `PATH`. `remote-check`
reports this as `ssh: logins don't find`.
