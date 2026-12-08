#!/usr/bin/env bats
# zsh/rex.zsh: rbtop opens a Rex tab with local btop and ssh btop panes.
# Every tool it calls is a stub, so it never talks to a real Rex server or host.

load helpers

setup() {
  fake_home
  STUBS="$BATS_TEST_TMPDIR/bin"
  LOG="$BATS_TEST_TMPDIR/rex.log"
  SSH_LOG="$BATS_TEST_TMPDIR/ssh.log"
  SCP_LOG="$BATS_TEST_TMPDIR/scp.log"
  mkdir -p "$STUBS"
  : >"$LOG" >"$SSH_LOG" >"$SCP_LOG"
  ln -s "$(command -v jq)" "$STUBS/jq"

  cat >"$STUBS/rex" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$LOG"
case "\$*" in
  session\ ls\ --json|session\ list\ --json)
    if [ -n "\${REX_STUB_SESSIONS:-}" ]; then
      printf '%s\n' "\$REX_STUB_SESSIONS"
    else
      printf '%s\n' '{"sessions":[]}'
    fi
    ;;
  new\ *)
    printf '{"session_id":"session:new","initial_windows":[{"window_id":"window:1","block_ids":["block:local"]}]}\n'
    ;;
  window\ new\ *)
    printf '{"window_id":"window:2","block_ids":["block:local"]}\n'
    ;;
  split\ *)
    n=\$(grep -c '^split ' "$LOG" || true)
    printf '{"block_ids":["block:remote%s"]}\n' "\$n"
    ;;
  block\ inspect\ *)
    printf '%s\n' '{"session_id":"session:from-block","block":{"window_id":"window:1"}}'
    ;;
  client\ ls\ --json)
    if [ -n "\${REX_STUB_CLIENT:-}" ]; then
      printf '%s\n' "\$REX_STUB_CLIENT"
    else
      printf '%s\n' '{"clients":[]}'
    fi
    ;;
  -C\ *)
    printf '%s\n' "\$*" >>"$LOG"
    ;;
  *)
    echo "rex stub: unexpected: \$*" >&2
    exit 1
    ;;
esac
EOF
  cat >"$STUBS/btop" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat >"$STUBS/ssh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$SSH_LOG"
exit 0
EOF
  cat >"$STUBS/scp" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$SCP_LOG"
exit 0
EOF
  chmod +x "$STUBS"/*
  export PATH="$STUBS:/usr/bin:/bin"
  unset REX_BTOP_HOSTS REX_BLOCK REX_STUB_SESSIONS REX_STUB_CLIENT
}

run_rbtop() {
  run zsh -f -c "DOTFILES_DIR='$REPO_ROOT'; source '$REPO_ROOT/zsh/rex.zsh'; rbtop$*"
}

conf_dst() {
  printf '%s' "$HOME/.config/btop/rbtop.conf"
}

@test "rbtop: outside Rex creates a btop session with the slim config" {
  run_rbtop
  [ "$status" -eq 0 ]
  [[ $output == *'rbtop: Rex session btop (local)'* ]] || false
  [[ -f "$(conf_dst)" ]] || false
  grep -E '^shown_boxes = "cpu mem"$' "$(conf_dst)" >/dev/null
  grep -Fx "new btop --window btop --json -- btop -c $(conf_dst)" "$LOG" >/dev/null
}

@test "rbtop: reuses the sole existing btop session" {
  REX_STUB_SESSIONS='{"sessions":[{"session_id":"session:btop1","label":"btop"}]}' run_rbtop
  [ "$status" -eq 0 ]
  grep -Fx "window new -s session:btop1 btop --json -- btop -c $(conf_dst)" "$LOG" >/dev/null
  if grep -E '^new ' "$LOG"; then
    false
  fi
}

@test "rbtop: args sync config and open local then right then below ssh panes" {
  run_rbtop " mac-b.example vm.example"
  [ "$status" -eq 0 ]
  [[ $output == *'rbtop: Rex session btop (local, mac-b.example, vm.example)'* ]] || false
  grep -F 'mac-b.example mkdir -p' "$SSH_LOG" >/dev/null
  grep -F 'vm.example mkdir -p' "$SSH_LOG" >/dev/null
  grep -F "mac-b.example:.config/btop/rbtop.conf" "$SCP_LOG" >/dev/null
  grep -F "vm.example:.config/btop/rbtop.conf" "$SCP_LOG" >/dev/null
  grep -Fx "new btop --window btop --json -- btop -c $(conf_dst)" "$LOG" >/dev/null
  grep -F "split -s session:new -b block:local --split=right --label mac-b.example --json -- ssh -t -- mac-b.example " "$LOG" >/dev/null
  grep -F 'btop -c "$HOME/.config/btop/rbtop.conf"' "$LOG" >/dev/null
}

@test "rbtop: REX_BTOP_HOSTS supplies the default hosts" {
  REX_BTOP_HOSTS='mac-b.example vm.example' run_rbtop
  [ "$status" -eq 0 ]
  grep -F 'ssh -t -- mac-b.example ' "$LOG" >/dev/null
  grep -F 'ssh -t -- vm.example ' "$LOG" >/dev/null
}

@test "rbtop: args win over REX_BTOP_HOSTS" {
  REX_BTOP_HOSTS='ignored.example' run_rbtop " only.example"
  [ "$status" -eq 0 ]
  grep -F 'ssh -t -- only.example ' "$LOG" >/dev/null
  if grep -F 'ignored.example' "$LOG" "$SSH_LOG" "$SCP_LOG"; then
    false
  fi
}

@test "rbtop: a third host stacks below the previous left pane" {
  run_rbtop " a.example b.example c.example"
  [ "$status" -eq 0 ]
  grep -F 'split -s session:new -b block:local --split=below --label b.example --json -- ssh -t -- b.example ' "$LOG" >/dev/null
  grep -F 'split -s session:new -b block:remote2 --split=below --label c.example --json -- ssh -t -- c.example ' "$LOG" >/dev/null
}

@test "rbtop: inside Rex opens a window in the current session" {
  REX_BLOCK='block:here' run_rbtop
  [ "$status" -eq 0 ]
  grep -Fx "window new -s block:here btop --json -- btop -c $(conf_dst)" "$LOG" >/dev/null
  grep -Fx 'block inspect block:here --json' "$LOG" >/dev/null
  if grep -E '^new ' "$LOG"; then
    false
  fi
}

@test "rbtop: session.select uses a session id, never a block id" {
  REX_BLOCK='block:here' \
    REX_STUB_CLIENT='{"clients":[{"client_id":"client:app1","info":{"kind":"app"}}]}' \
    run_rbtop
  [ "$status" -eq 0 ]
  grep -F 'session.select session_id=session:from-block' "$LOG" >/dev/null
  if grep -E 'session\.select session_id=block:' "$LOG"; then
    false
  fi
}

@test "rbtop: missing rex fails" {
  rm "$STUBS/rex"
  run_rbtop
  [ "$status" -eq 1 ]
  [[ $output == *'rbtop: rex not on PATH'* ]] || false
}

@test "rbtop: missing btop fails" {
  rm "$STUBS/btop"
  run_rbtop
  [ "$status" -eq 1 ]
  [[ $output == *'rbtop: btop not on PATH'* ]] || false
}

@test "rbtop: hosts without ssh fails" {
  rm "$STUBS/ssh"
  run "$(command -v zsh)" -f -c "export PATH='$STUBS'; DOTFILES_DIR='$REPO_ROOT'; source '$REPO_ROOT/zsh/rex.zsh'; rbtop other.example"
  [ "$status" -eq 1 ]
  [[ $output == *'rbtop: ssh not on PATH'* ]] || false
}

@test "rbtop: skips local cp when the config is already in place" {
  mkdir -p "$HOME/.config/btop"
  cp "$REPO_ROOT/btop/rbtop.conf" "$(conf_dst)"
  run_rbtop
  [ "$status" -eq 0 ]
  [[ $output != *'identical'* ]] || false
}

@test "rbtop: slim config omits proc and net boxes" {
  run_rbtop
  [ "$status" -eq 0 ]
  grep -E '^shown_boxes = "cpu mem"$' "$(conf_dst)" >/dev/null
  grep -E '^show_gpu_info = "On"$' "$(conf_dst)" >/dev/null
  grep -E '^show_disks = true$' "$(conf_dst)" >/dev/null
  grep -E '^show_battery = true$' "$(conf_dst)" >/dev/null
  if grep -E '^shown_boxes = ".*proc' "$(conf_dst)"; then
    false
  fi
  if grep -E '^shown_boxes = ".*net' "$(conf_dst)"; then
    false
  fi
}
