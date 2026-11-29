#!/usr/bin/env bats
# bin/gh: selects GitHub account from repo --local, $DOTFILES_PERSONAL_DIR, or inherited
# git github.user config before invoking the real gh binary.

load helpers
bats_require_minimum_version 1.5.0

setup() {
  fake_home
  unset GH_TOKEN GITHUB_TOKEN DOTFILES_GH_WRAPPER_PID DOTFILES_GH_WRAPPER_DEPTH CDPATH
  STUBS="$BATS_TEST_TMPDIR/stubs"
  REAL_BIN="$HOME/.local/bin"
  LOG="$BATS_TEST_TMPDIR/gh.log"
  mkdir -p "$STUBS" "$REAL_BIN"
  : >"$LOG"
  ln -sf "$REPO_ROOT/bin/gh" "$REAL_BIN/gh"

  cat >"$STUBS/gh" <<'EOF'
#!/bin/bash
if [[ ${1:-} == auth && ${2:-} == token ]]; then
  user=""
  has_u=0
  shift 2
  while (( $# )); do
    case $1 in
      -u|--user) has_u=1; user=${2:-}; shift 2 ;;
      -u*) has_u=1; user=${1#-u}; shift ;;
      --user=*) has_u=1; user=${1#--user=}; shift ;;
      -h|--hostname) shift 2 ;;
      --hostname=*) shift ;;
      *) shift ;;
    esac
  done
  if (( has_u )); then
    # Real gh returns $GH_TOKEN even when -u is given, ignoring -u.
    if [[ -n ${GH_TOKEN:-} ]]; then
      echo "$GH_TOKEN"
      exit 0
    fi
    case $user in
      missing-acct|"") exit 1 ;;
      *) echo "tok-$user"; exit 0 ;;
    esac
  fi
  echo "gh args=[auth token] pwd=[$PWD] GH_TOKEN=[${GH_TOKEN:-}] GITHUB_TOKEN=[${GITHUB_TOKEN:-}]" >>"$LOG"
  echo "${GH_TOKEN:-tok-active}"
  exit 0
fi
echo "gh args=[$*] pwd=[$PWD] GH_TOKEN=[${GH_TOKEN:-}] GITHUB_TOKEN=[${GITHUB_TOKEN:-}]" >>"$LOG"
EOF
  chmod +x "$STUBS/gh"
  export LOG
}

run_gh() {
  PATH="$REAL_BIN:$STUBS:/usr/bin:/bin" run "$REAL_BIN/gh" "$@"
}

@test "gh: resolves itself through symlink, hard link, relative PATH and CDPATH without recursing" {
  run_gh pr list --state open
  [ "$status" -eq 0 ]
  [ "$(grep -c '^gh args=' "$LOG")" -eq 1 ]
  grep -qx "gh args=\[pr list --state open\] pwd=\[$BATS_TEST_TMPDIR\] GH_TOKEN=\[\] GITHUB_TOKEN=\[\]" "$LOG" || false

  : >"$LOG"
  mkdir -p "$HOME/cdbase" "$HOME/relroot/.local/bin"
  # Copy under the same BATS_TEST_TMPDIR filesystem, then hard-link from .local/bin.
  cp "$REPO_ROOT/bin/gh" "$BATS_TEST_TMPDIR/orig-gh"
  chmod +x "$BATS_TEST_TMPDIR/orig-gh"
  ln "$BATS_TEST_TMPDIR/orig-gh" "$HOME/relroot/.local/bin/gh"
  cd "$HOME/relroot"
  CDPATH="$HOME/cdbase" PATH=".local/bin:$HOME/relroot/.local/bin:$STUBS:/usr/bin:/bin" run "$HOME/relroot/.local/bin/gh" pr status
  [ "$status" -eq 0 ]
  [ "$(grep -c '^gh args=' "$LOG")" -eq 1 ]
  grep -q 'gh args=\[pr status\]' "$LOG" || false
}

@test "gh: second non-symlink wrapper copy on PATH stops immediately instead of looping" {
  copy_dir="$BATS_TEST_TMPDIR/copy_bin"
  mkdir -p "$copy_dir"
  cp "$REPO_ROOT/bin/gh" "$copy_dir/gh"
  chmod +x "$copy_dir/gh"
  PATH="$REAL_BIN:$copy_dir:/usr/bin:/bin" run -127 "$REAL_BIN/gh" pr list
  [[ $output == *"gh: command not found"* ]] || false
}

@test "gh: precedence order beats later global github.user inside personal dir and covers worktrees and non-includeIf repos" {
  personal_dir="$HOME/src/personal"
  mkdir -p "$personal_dir" "$HOME/.config/git" "$HOME/.config/dotfiles"
  # Write includeIf FIRST, then append global github.user AFTER (the real-world install order).
  git config --global "includeIf.gitdir:$personal_dir/.path" "$HOME/.config/git/personal.gitconfig"
  git config --global github.user main-acct
  git config -f "$HOME/.config/git/personal.gitconfig" github.user work-acct
  printf 'DOTFILES_PERSONAL_DIR=%q\n' "$personal_dir" >"$HOME/.config/dotfiles/config"

  work_repo="$HOME/src/main-proj"
  mkdir -p "$work_repo"
  git init --quiet -b main "$work_repo"
  cd "$work_repo"
  run_gh pr view
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-main-acct\]' "$LOG" || false

  # Reversed .gitconfig order must still choose work-acct inside personal_dir, even if XDG_CONFIG_HOME differs.
  : >"$LOG"
  personal_repo="$personal_dir/side-proj"
  mkdir -p "$personal_repo"
  git init --quiet -b main "$personal_repo"
  cd "$personal_repo"
  XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/other-xdg" run_gh api user
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-work-acct\]' "$LOG" || false

  # Local override beats DOTFILES_PERSONAL_DIR.
  : >"$LOG"
  git -C "$personal_repo" config --local github.user override-acct
  cd "$personal_repo"
  run_gh issue list
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-override-acct\]' "$LOG" || false

  # A linked worktree under personal_dir whose main repo is under work_repo still picks work-acct.
  : >"$LOG"
  git -C "$work_repo" commit --quiet --allow-empty -m init
  wt_dir="$personal_dir/work-wt"
  git -C "$work_repo" worktree add --quiet -b wt "$wt_dir"
  cd "$wt_dir"
  run_gh pr list
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-work-acct\]' "$LOG" || false

  # Even with no includeIf in ~/.gitconfig, DOTFILES_PERSONAL_DIR applies inside a plain repo.
  : >"$LOG"
  git config --global --unset-all "includeIf.gitdir:$personal_dir/.path"
  no_inc_repo="$personal_dir/no-inc"
  mkdir -p "$no_inc_repo"
  git init --quiet -b main "$no_inc_repo"
  cd "$no_inc_repo"
  run_gh pr checks
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-work-acct\]' "$LOG" || false
}

@test "gh: falls back to DOTFILES_PERSONAL_DIR outside git repos and expands global includes" {
  pdir="$HOME/src/personal-plain"
  mkdir -p "$pdir/nested" "$HOME/other" "$HOME/.config/git"
  git config -f "$HOME/.config/git/personal.gitconfig" github.user env-acct
  git config -f "$HOME/.config/git/extra.gitconfig" github.user include-acct
  git config --global include.path "$HOME/.config/git/extra.gitconfig"

  DOTFILES_PERSONAL_DIR="$pdir" bash -c '
    cd "$1" && PATH="$2" GH_TOKEN= LOG="$3" "$4" pr list
  ' _ "$pdir/nested" "$REAL_BIN:$STUBS:/usr/bin:/bin" "$LOG" "$REAL_BIN/gh"
  grep -q 'GH_TOKEN=\[tok-env-acct\]' "$LOG" || false

  : >"$LOG"
  spaced="$BATS_TEST_TMPDIR/personal space"
  mkdir -p "$spaced/sub" "$HOME/.config/dotfiles"
  printf 'DOTFILES_PERSONAL_DIR=%q\n' "$spaced" >"$HOME/.config/dotfiles/config"
  cd "$spaced/sub"
  run_gh repo view
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-env-acct\]' "$LOG" || false

  : >"$LOG"
  cd "$HOME/other"
  run_gh repo view
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-include-acct\]' "$LOG" || false
}

@test "gh: explicit GH_TOKEN or GITHUB_TOKEN wins over configured account" {
  git config --global github.user main-acct
  GH_TOKEN=caller-tok run_gh pr list
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[caller-tok\]' "$LOG" || false

  : >"$LOG"
  GITHUB_TOKEN=caller-gh-tok run_gh pr list
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[\] GITHUB_TOKEN=\[caller-gh-tok\]' "$LOG" || false
}

@test "gh: auth management and auth token -u bypass injection, plain auth token and status receive it" {
  git config --global github.user main-acct
  for sub in login logout switch refresh setup-git git-credential; do
    : >"$LOG"
    run_gh auth "$sub"
    [ "$status" -eq 0 ]
    grep -q 'GH_TOKEN=\[\]' "$LOG" || { echo "injected on auth $sub"; false; }
  done

  : >"$LOG"
  run_gh auth status
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-main-acct\]' "$LOG" || false

  : >"$LOG"
  run_gh auth token
  [ "$status" -eq 0 ]
  [ "$output" = "tok-main-acct" ]
  grep -q 'GH_TOKEN=\[tok-main-acct\]' "$LOG" || false

  run_gh auth token -u other-acct
  [ "$status" -eq 0 ]
  [ "$output" = "tok-other-acct" ]

  run_gh auth token --user=other-acct
  [ "$status" -eq 0 ]
  [ "$output" = "tok-other-acct" ]
}

@test "gh: meta commands skip keychain lookup and missing-login warnings" {
  git config --global github.user missing-acct
  for args in "" "--version" "-h" "help" "version" "completion" "__complete" "__completeNoDesc"; do
    : >"$LOG"
    # shellcheck disable=SC2086 # intentional word-splitting for empty vs single arg
    run_gh $args
    [ "$status" -eq 0 ]
    [[ $output != *"gh: no login"* ]] || { echo "unexpected warning for [$args]"; false; }
    grep -q 'GH_TOKEN=\[\]' "$LOG" || { echo "injected on [$args]"; false; }
  done
}

@test "gh: bash -x tracing never discloses the selected token" {
  git config --global github.user main-acct
  PATH="$REAL_BIN:$STUBS:/usr/bin:/bin" run bash -x "$REAL_BIN/gh" pr list
  [ "$status" -eq 0 ]
  grep -q 'GH_TOKEN=\[tok-main-acct\]' "$LOG" || false
  [[ $output != *"tok-main-acct"* ]] || false
}

@test "gh: missing login for configured user warns on stderr and falls back" {
  git config --global github.user missing-acct
  run_gh pr list
  [ "$status" -eq 0 ]
  [[ $output == *"gh: no login for missing-acct, using the active account (gh auth login)"* ]] || false
  grep -q 'GH_TOKEN=\[\]' "$LOG" || false
}

@test "gh: missing real gh exits 127 clearly" {
  PATH="$REAL_BIN:/usr/bin:/bin" run -127 "$REAL_BIN/gh" --version
  [[ $output == *"gh: command not found"* ]] || false
}
