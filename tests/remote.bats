#!/usr/bin/env bats
# zsh/remote.zsh: remote-check reports what the phone needs to reach this Mac over Tailscale.
# Every tool it calls is a stub, so it never reads the real Tailscale, ssh or herdr state.

load helpers

setup() {
  fake_home
  STUBS="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUBS"
  ln -s "$(command -v jq)" "$STUBS/jq"

  cat > "$STUBS/tailscale" <<'EOF'
#!/bin/sh
case ${TS_EXIT:-none} in
  none) node=null ;;
  online) node='{"Online":true}' ;;
  offline) node='{"Online":false}' ;;
esac
printf '{"BackendState":"%s","Self":{"DNSName":"mac.tail0.ts.net."},"ExitNodeStatus":%s}\n' "${TS_STATE:-Running}" "$node"
EOF
  cat > "$STUBS/nc" <<'EOF'
#!/bin/sh
[ -z "$NC_FAIL" ]
EOF
  cat > "$STUBS/fdesetup" <<'EOF'
#!/bin/sh
echo "FileVault is ${FV:-Off}."
EOF
  cat > "$STUBS/herdr" <<'EOF'
#!/bin/sh
[ "$1 $2" = "status server" ] && echo "status: ${HERDR:-running}"
EOF
  printf '#!/bin/sh\n' > "$STUBS/mosh-server"
  chmod +x "$STUBS"/*

  # What install.sh's snippet does for ssh logins, pointed at the stubs.
  printf 'path=(%s $path)\n' "$STUBS" > "$HOME/.zshenv"
  # No /opt/homebrew or /usr/local: the real mosh-server, herdr and tailscale live there.
  export PATH="$STUBS:/usr/bin:/bin"
}

run_check() {
  run zsh -f -c "source '$REPO_ROOT/zsh/remote.zsh'; remote-check"
}

@test "remote-check: everything up prints only ok lines and returns 0" {
  run_check
  [ "$status" -eq 0 ]
  [[ $output != *'!!'* && $output != *warn* && $output != *note* ]] || false
  [[ $output == *"ok   tailscale: connected as mac.tail0.ts.net"* ]] || false
  [[ $output == *"ok   ssh: logins find mosh-server and herdr"* ]] || false
  [[ $output == *"ok   herdr: server running"* ]] || false
}

@test "remote-check: Tailscale stopped fails with the fix" {
  TS_STATE=Stopped run_check
  [ "$status" -eq 1 ]
  [[ $output == *"!!   tailscale: not connected, fix: tailscale up"* ]] || false
}

@test "remote-check: no tailscale CLI fails" {
  rm "$STUBS/tailscale"
  run_check
  [ "$status" -eq 1 ]
  [[ $output == *"!!   tailscale: no CLI on PATH"* ]] || false
}

@test "remote-check: an offline exit node only warns, an online one is ok" {
  TS_EXIT=offline run_check
  [ "$status" -eq 0 ]
  [[ $output == *"warn tailscale: exit node offline"* ]] || false
  TS_EXIT=online run_check
  [[ $output == *"ok   tailscale: exit node online"* ]] || false
}

@test "remote-check: Remote Login off fails" {
  NC_FAIL=1 run_check
  [ "$status" -eq 1 ]
  [[ $output == *"!!   ssh: Remote Login is off, fix: turn on Remote Login in System Settings"* ]] || false
}

@test "remote-check: ssh logins without the .zshenv PATH fail and name both tools" {
  rm "$HOME/.zshenv"
  run_check
  [ "$status" -eq 1 ]
  [[ $output == *"!!   ssh: logins don't find mosh-server, herdr, fix: re-run install.sh"* ]] || false
}

@test "remote-check: without herdr the ssh check looks for mosh-server only" {
  rm "$STUBS/herdr"
  run_check
  [ "$status" -eq 0 ]
  [[ $output == *"ok   ssh: logins find mosh-server"$'\n'* || $output == *"ok   ssh: logins find mosh-server" ]] || false
  [[ $output != *herdr* ]] || false
}

@test "remote-check: mosh not installed fails" {
  rm "$STUBS/mosh-server"
  run_check
  [ "$status" -eq 1 ]
  [[ $output == *"!!   mosh: not installed, fix: brew install mosh"* ]] || false
}

@test "remote-check: a stopped herdr only warns" {
  HERDR=stopped run_check
  [ "$status" -eq 0 ]
  [[ $output == *"warn herdr: server not running"* ]] || false
}

@test "remote-check: FileVault on adds a note about logging in after a reboot" {
  FV=On run_check
  [ "$status" -eq 0 ]
  [[ $output == "note FileVault is on"* ]] || false
}
