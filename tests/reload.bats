#!/usr/bin/env bats
# zsh/reload.zsh: validate every config, then restart zsh. A broken config never restarts.

load helpers

setup() {
  fake_home
  mkdir -p "$HOME/.config/zsh"
  printf 'true\n' > "$HOME/.zshrc"
  printf 'true\n' > "$HOME/.config/zsh/jj.zsh"
  touch "$HOME/.zcompdump" "$HOME/.zcompdump-host-5.9"
  mkdir -p "$HOME/.cache/zsh" && touch "$HOME/.cache/zsh/init-starship.zsh"
}

# reload in a zsh without rc files; `exec zsh` then reads stdin (/dev/null) and exits 0.
run_reload() {
  run zsh -f -c "source '$REPO_ROOT/zsh/reload.zsh'; reload; echo AFTER-EXEC" </dev/null
}

@test "reload: valid configs clear completions and the init cache, and restart zsh" {
  run_reload
  [ "$status" -eq 0 ]
  [[ $output == *"zsh: restarting"* ]] || false
  [[ $output != *AFTER-EXEC* ]] || false
  ! ls "$HOME"/.zcompdump* 2>/dev/null || false
  [ ! -e "$HOME/.cache/zsh/init-starship.zsh" ]
}

@test "reload: a zsh syntax error stops before the restart" {
  printf 'if then fi {\n' > "$HOME/.config/zsh/jj.zsh"
  run_reload
  [[ $output == *"reload: syntax error in"*"jj.zsh"* ]] || false
  [[ $output == *AFTER-EXEC* ]] || false
  [[ $output != *"zsh: restarting"* ]] || false
  [ -f "$HOME/.zcompdump" ]
}

@test "reload: an invalid jj config stops before the restart" {
  export JJ_CONFIG="$BATS_TEST_TMPDIR/bad.toml"
  printf '[ui\n' > "$JJ_CONFIG"
  run_reload
  [[ $output == *"reload: jj config"* ]] || false
  [[ $output == *AFTER-EXEC* ]] || false
}
