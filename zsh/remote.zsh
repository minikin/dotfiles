# remote-check: can remote clients reach this Mac over Tailscale and SSH right now? Run it after a reboot.
# "ok" is fine, "warn" sorts itself out on the next connection, "!!" needs you and makes it
# return 1. Read-only: it never starts or changes anything.
remote-check() {
  emulate -L zsh
  local fail=0 json

  # After a reboot with FileVault on, the Mac waits at the unlock screen: no Tailscale, no sshd.
  [[ $(fdesetup status 2>/dev/null) == 'FileVault is On.'* ]] &&
    print -r -- "note FileVault is on: after a reboot nothing below runs until you log in at the Mac"

  if (( ! $+commands[tailscale] )); then
    print -r -- "!!   tailscale: no CLI on PATH, turn it on in the Tailscale app's settings"; fail=1
  elif ! json=$(tailscale status --json 2>/dev/null) || [[ $(jq -r .BackendState <<<$json) != Running ]]; then
    print -r -- "!!   tailscale: not connected, fix: tailscale up"; fail=1
  else
    print -r -- "ok   tailscale: connected as $(jq -r '.Self.DNSName | rtrimstr(".")' <<<$json)"
    case $(jq -r 'if .ExitNodeStatus == null then "none" elif .ExitNodeStatus.Online then "online" else "offline" end' <<<$json) in
      online)  print -r -- "ok   tailscale: exit node online" ;;
      offline) print -r -- "warn tailscale: exit node offline, pick another in the Tailscale menu" ;;
    esac
  fi

  # -G is the connect timeout of macOS nc. OpenBSD nc on Linux has no -G and uses -w for it.
  local nc_timeout=-G
  [[ $OSTYPE == darwin* ]] || nc_timeout=-w
  if nc -z $nc_timeout 2 127.0.0.1 22 >/dev/null 2>&1; then
    print -r -- "ok   ssh: Remote Login is on"
  else
    print -r -- "!!   ssh: Remote Login is off, fix: turn on Remote Login in System Settings, General, Sharing"; fail=1
  fi

  return $fail
}
