#!/usr/bin/env bats
# bin/ssh-sign-fleet: the fleet signer finds or loads only the fleet key, never prompts, then execs
# ssh-keygen with git's arguments. launchctl, ssh-add and ssh-keygen are stubs that log their calls.

load helpers

setup() {
  fake_home
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$STUBS"
  : > "$CALLS"
  printf '#!/bin/sh\necho "$FAKE_SOCK"\n' > "$STUBS/launchctl"
  # ssh-add -T succeeds when FAKE_LOADED=1, a load succeeds when FAKE_KEYCHAIN=1.
  cat > "$STUBS/ssh-add" <<'STUB'
#!/bin/sh
echo "ssh-add $* sock=$SSH_AUTH_SOCK askpass=${SSH_ASKPASS_REQUIRE:-}" >> "$CALLS"
case "$1" in
  -T) [ "${FAKE_LOADED:-0}" = 1 ] ;;
  *) [ "${FAKE_KEYCHAIN:-0}" = 1 ] ;;
esac
STUB
  printf '#!/bin/sh\necho "ssh-keygen $*" >> "$CALLS"\n' > "$STUBS/ssh-keygen"
  chmod +x "$STUBS"/*
  export PATH="$STUBS:$PATH" CALLS FAKE_SOCK=/tmp/launchd-agent.sock
  export FLEET_SSH_KEYGEN="$STUBS/ssh-keygen" SSH_AUTH_SOCK=/tmp/other-agent.sock
}

@test "ssh-sign-fleet: a loaded key signs with git's arguments through the launchd agent" {
  FAKE_LOADED=1 run "$REPO_ROOT/bin/ssh-sign-fleet" -Y sign -n git -f /k.pub /tmp/buf
  [ "$status" -eq 0 ]
  grep -qx "ssh-keygen -Y sign -n git -f /k.pub /tmp/buf" "$CALLS"
  grep -q "ssh-add -T $HOME/.ssh/fleet_signing_ed25519.pub sock=/tmp/launchd-agent.sock" "$CALLS"
  ! grep -q -- "--apple-use-keychain" "$CALLS" || false
}

@test "ssh-sign-fleet: a missing key is loaded from the Keychain alone, without a prompt" {
  FAKE_LOADED=0 FAKE_KEYCHAIN=1 run "$REPO_ROOT/bin/ssh-sign-fleet" -Y sign -n git -f /k.pub /tmp/buf
  [ "$status" -eq 0 ]
  grep -qx "ssh-add -q --apple-use-keychain $HOME/.ssh/fleet_signing_ed25519 sock=/tmp/launchd-agent.sock askpass=never" "$CALLS"
  ! grep -q -- "--apple-load-keychain" "$CALLS" || false
  grep -q "^ssh-keygen -Y sign" "$CALLS"
}

@test "ssh-sign-fleet: a key in neither place fails with the classified error and does not sign" {
  FAKE_LOADED=0 FAKE_KEYCHAIN=0 run "$REPO_ROOT/bin/ssh-sign-fleet" -Y sign -n git -f /k.pub /tmp/buf
  [ "$status" -eq 1 ]
  [[ $output == "ssh-sign-fleet: fleet key unavailable"* ]] || false
  ! grep -q "^ssh-keygen" "$CALLS" || false
}

@test "ssh-sign-fleet: without a launchd agent the caller's socket is kept" {
  FAKE_SOCK='' FAKE_LOADED=1 run "$REPO_ROOT/bin/ssh-sign-fleet" -Y sign -n git -f /k.pub /tmp/buf
  [ "$status" -eq 0 ]
  grep -q "sock=/tmp/other-agent.sock" "$CALLS"
}

@test "install: macOS links the fleet signer and leaves ssh-sign-keychain alone" {
  copy_repo
  mkdir -p "$HOME/.config/git"
  printf '#!/bin/sh\n' > "$HOME/.config/git/ssh-sign-keychain"
  DOTFILES_OS=darwin23 run_install
  [ "$status" -eq 0 ]
  [ -x "$HOME/.config/git/ssh-sign-fleet" ]
  [[ $HOME/.config/git/ssh-sign-fleet -ef $DOTFILES/bin/ssh-sign-fleet ]] || false
  [ "$(cat "$HOME/.config/git/ssh-sign-keychain")" = '#!/bin/sh' ]
  [ ! -L "$HOME/.config/git/ssh-sign-keychain" ]
}

@test "install: Linux does not link the fleet signer" {
  copy_repo
  DOTFILES_OS=linux-gnu run_install
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.config/git/ssh-sign-fleet" ]
}
