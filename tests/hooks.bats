#!/usr/bin/env bats
# claude/notify.sh and claude/guard-push.sh: the Claude Code hooks install.sh links into ~/.claude.

load helpers

setup() {
  fake_home
  unset T3CODE_THREAD_ID ORACLE_TASK_ID
}

NOTIFY() { echo "$REPO_ROOT/claude/notify.sh"; }
GUARD() { echo "$REPO_ROOT/claude/guard-push.sh"; }
CONTEXT() { echo "$REPO_ROOT/claude/session-context.sh"; }

# context <cwd> [source]: feed a SessionStart event to session-context.sh
context() {
  run bash "$(CONTEXT)" <<<"{\"hook_event_name\":\"SessionStart\",\"cwd\":\"$1\",\"source\":\"${2:-startup}\"}"
}

# make_workspace: jj repo at ~/src/app with a second workspace at ~/src/app-ws/feat
make_workspace() {
  make_jj_repo "$HOME/src/app"
  mkdir -p "$HOME/src/app-ws"
  (cd "$HOME/src/app" && jj workspace add --name feat "$HOME/src/app-ws/feat" >/dev/null 2>&1)
}

# guard <cwd> <command>: feed a PreToolUse Bash event to guard-push.sh
guard() {
  local json
  json=$(jq -nc --arg cwd "$1" --arg cmd "$2" \
    '{hook_event_name: "PreToolUse", cwd: $cwd, tool_name: "Bash", tool_input: {command: $cmd}}')
  run bash "$(GUARD)" <<<"$json"
}

@test "notify: Stop outside a repo is titled with the dir name and says done" {
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<'{"hook_event_name":"Stop","cwd":"/x/app-ws/feat","last_assistant_message":"All set"}'
  [ "$status" -eq 0 ]
  [ "$output" = "feat|done" ]
}

@test "notify: a real workspace is titled repo/workspace, the main checkout with the repo name" {
  make_workspace
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<"{\"hook_event_name\":\"Stop\",\"cwd\":\"$HOME/src/app-ws/feat\"}"
  [ "$status" -eq 0 ]
  [ "$output" = "app/feat|done" ]
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<"{\"hook_event_name\":\"Stop\",\"cwd\":\"$HOME/src/app\"}"
  [ "$output" = "app|done" ]
}

@test "notify: Notification uses the hook's message" {
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<'{"hook_event_name":"Notification","cwd":"/x/app","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}'
  [ "$status" -eq 0 ]
  [ "$output" = "app|Claude needs your permission to use Bash" ]
}

@test "notify: Notification without a message says waiting for input" {
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<'{"hook_event_name":"Notification","cwd":"/x/app"}'
  [ "$status" -eq 0 ]
  [ "$output" = "app|waiting for input" ]
}

@test "notify: no cwd falls back to Claude Code as the title" {
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<'{"hook_event_name":"Stop"}'
  [ "$status" -eq 0 ]
  [ "$output" = "Claude Code|done" ]
}

@test "notify: semicolons and control characters cannot break the OSC sequence" {
  JW_NOTIFY=print run bash "$(NOTIFY)" <<<'{"hook_event_name":"Notification","cwd":"/x/a;b","message":"one;two\u0007\u001b]0;evil\nthree"}'
  [ "$status" -eq 0 ]
  [ "$output" = "a,b|one,two]0,evil three" ]
}

@test "notify: default output is one terminalSequence object with OSC 777 and a bell" {
  run bash "$(NOTIFY)" <<<'{"hook_event_name":"Stop","cwd":"/x/app-ws/feat"}'
  [ "$status" -eq 0 ]
  expected=$(printf '\033]777;notify;feat;done\007\007')
  jq -e --arg s "$expected" '.terminalSequence == $s and (keys == ["terminalSequence"])' <<<"$output"
}

@test "notify: invalid or empty input still exits 0" {
  run bash "$(NOTIFY)" <<<'not json'
  [ "$status" -eq 0 ]
  run bash "$(NOTIFY)" </dev/null
  [ "$status" -eq 0 ]
}

@test "session-context: a jj workspace tells the agent its workspace, repo and root" {
  make_workspace
  root=$(realpath_of "$HOME/src/app-ws/feat")
  for src in startup resume compact; do
    context "$HOME/src/app-ws/feat" "$src"
    [ "$status" -eq 0 ]
    jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' <<<"$output"
    ctx=$(jq -r '.hookSpecificOutput.additionalContext' <<<"$output")
    echo "ctx: $ctx"
    [[ $ctx == *'jj workspace "feat" of the repo "app"'* ]] || false
    [[ $ctx == *"$root"* ]] || false
    [[ $ctx == *"app/feat"* ]] || false
  done
}

@test "session-context: names an unnamed workspace session repo/workspace on startup, resume and fork" {
  make_workspace
  for src in startup resume fork; do
    context "$HOME/src/app-ws/feat" "$src"
    [ "$(jq -r '.hookSpecificOutput.sessionTitle' <<<"$output")" = app/feat ]
  done
  for src in clear compact; do
    context "$HOME/src/app-ws/feat" "$src"
    [ "$(jq -r '.hookSpecificOutput | has("sessionTitle")' <<<"$output")" = false ]
  done
}

@test "session-context: never renames a session that has a title, or the main checkout" {
  make_workspace
  run bash "$(CONTEXT)" <<<"{\"cwd\":\"$HOME/src/app-ws/feat\",\"source\":\"resume\",\"session_title\":\"my rename\"}"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput | has("sessionTitle")' <<<"$output")" = false ]
  context "$HOME/src/app"
  [ "$(jq -r '.hookSpecificOutput | has("sessionTitle")' <<<"$output")" = false ]
}

@test "session-context: the main checkout and a git worktree are named as such" {
  make_workspace
  context "$HOME/src/app"
  [[ $(jq -r '.hookSpecificOutput.additionalContext' <<<"$output") == *'main checkout of the repo "app"'* ]] || false
  git init --quiet -b main "$HOME/src/plain"
  git -C "$HOME/src/plain" commit --quiet --allow-empty -m init
  git -C "$HOME/src/plain" worktree add --quiet -b fix "$HOME/src/plain-wt/fix-x"
  context "$HOME/src/plain-wt/fix-x"
  [[ $(jq -r '.hookSpecificOutput.additionalContext' <<<"$output") == *'git worktree "fix-x" of the repo "plain"'* ]] || false
  git -C "$HOME/src/app" worktree add --quiet -b agent1 "$HOME/src/app/.claude/worktrees/agent1" 2>/dev/null
  context "$HOME/src/app/.claude/worktrees/agent1"
  [[ $(jq -r '.hookSpecificOutput.additionalContext' <<<"$output") == *'git worktree "agent1" of the repo "app"'* ]] || false
}

@test "session-context: outside a repo or on bad input it prints nothing and exits 0" {
  mkdir -p "$HOME/outside"
  context "$HOME/outside"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run bash "$(CONTEXT)" <<<'not json'
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "guard: git push and jj git push from a jj workspace are blocked with exit 2" {
  make_workspace
  [ -f "$HOME/src/app-ws/feat/.jj/repo" ]
  guard "$HOME/src/app-ws/feat" "jj git push -b feat"
  [ "$status" -eq 2 ]
  [[ $output == *"agents in jj workspaces and git worktrees do not push"* ]] || false
  [[ $output == *"jpush/jland"* ]] || false
  guard "$HOME/src/app-ws/feat" "jj st && git push origin HEAD"
  [ "$status" -eq 2 ]
  guard "$HOME/src/app-ws/feat" $'jj describe -m x\ngit push'
  [ "$status" -eq 2 ]
}

@test "guard: global options between git or jj and push do not hide the push" {
  make_workspace
  for cmd in "git -C . push" "git -c http.extraHeader=x push origin" "git --no-pager push" \
             "jj -R . git push" "jj --ignore-working-copy git push -b feat" "cd x && git -C ../y push"; do
    guard "$HOME/src/app-ws/feat" "$cmd"
    echo "cmd: $cmd status: $status"
    [ "$status" -eq 2 ]
  done
  for cmd in "git log --grep push" "git commit -m push" "jj log -r push" "git -C . status"; do
    guard "$HOME/src/app-ws/feat" "$cmd"
    echo "cmd: $cmd status: $status"
    [ "$status" -eq 0 ]
  done
}

@test "guard: a subdirectory of a workspace is still a workspace" {
  make_workspace
  mkdir -p "$HOME/src/app-ws/feat/sub/dir"
  guard "$HOME/src/app-ws/feat/sub/dir" "git push"
  [ "$status" -eq 2 ]
}

@test "guard: a git worktree, also one inside a jj repo, is blocked like a workspace" {
  git init --quiet -b main "$HOME/src/plain"
  git -C "$HOME/src/plain" commit --quiet --allow-empty -m init
  git -C "$HOME/src/plain" worktree add --quiet -b fix "$HOME/src/plain-wt/fix-x"
  guard "$HOME/src/plain-wt/fix-x" "git push origin fix"
  [ "$status" -eq 2 ]
  [[ $output == *"git worktrees do not push"* ]] || false
  make_jj_repo "$HOME/src/app"
  git -C "$HOME/src/app" worktree add --quiet -b agent1 "$HOME/src/app/.claude/worktrees/agent1" 2>/dev/null
  guard "$HOME/src/app/.claude/worktrees/agent1" "git push"
  [ "$status" -eq 2 ]
}

@test "guard: the main checkout of a plain git repo may push" {
  git init --quiet -b main "$HOME/src/plain"
  git -C "$HOME/src/plain" commit --quiet --allow-empty -m init
  guard "$HOME/src/plain" "git push"
  [ "$status" -eq 0 ]
}

@test "guard: the main checkout may push" {
  make_jj_repo "$HOME/src/app"
  [ -d "$HOME/src/app/.jj/repo" ]
  guard "$HOME/src/app" "jj git push -b main"
  [ "$status" -eq 0 ]
}

@test "guard: a non-jj directory may push" {
  mkdir -p "$HOME/plain"
  guard "$HOME/plain" "git push"
  [ "$status" -eq 0 ]
}

@test "guard: other commands in a workspace pass" {
  make_workspace
  for cmd in "jj log" "git status" "git pushd" "jj git fetch" "mygit push"; do
    guard "$HOME/src/app-ws/feat" "$cmd"
    echo "cmd: $cmd status: $status"
    [ "$status" -eq 0 ]
  done
}

@test "guard: invalid input exits 0" {
  run bash "$(GUARD)" <<<'not json'
  [ "$status" -eq 0 ]
}

test_signer() {
  ssh-keygen -q -t ed25519 -N '' -C test@example.com -f "$HOME/$1"
  printf 'test@example.com %s\n' "$(cat "$HOME/$1.pub")" >>"$HOME/allowed_signers"
}

signed_worktree() {
  unset SSH_AUTH_SOCK
  wt="$HOME/work"
  url=https://example.invalid/demo.git
  ref=refs/heads/feat/item-42
  push="git push origin $ref:$ref"
  exception="$HOME/.config/dotfiles/push-exception"
  mkdir -p "${exception%/*}"
  test_signer owner
  git init -q -b main "$HOME/repo"
  git -C "$HOME/repo" commit -q --allow-empty -m base
  git -C "$HOME/repo" remote add origin "$url"
  git -C "$HOME/repo" update-ref refs/remotes/origin/main HEAD
  git -C "$HOME/repo" worktree add -q -b feat/item-42 "$wt"
  git -C "$wt" config gpg.format ssh
  git -C "$wt" config gpg.ssh.allowedSignersFile "$HOME/allowed_signers"
  git -C "$wt" commit -q --allow-empty -S"$HOME/owner" -m signed
  fingerprint=$(ssh-keygen -lf "$HOME/owner.pub" | awk '{print $2}')
  expiry=$(( $(date +%s) + 3600 ))
  write_exception
}

write_exception() {
  cat >"$exception" <<RULE
# Local push rule

branch=${1-feat/item-}
url=$url
key=$fingerprint
until=$expiry
RULE
  chmod 600 "$exception"
}

@test "guard: allows only the exact signed worktree push while the file exists" {
  signed_worktree
  git -C "$wt" commit -q --allow-empty -S"$HOME/owner" -m second
  guard "$wt" "$push"
  [ "$status" -eq 0 ]
  mv "$exception" "$HOME/saved"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects expired, distant, malformed and overflowing dates" {
  signed_worktree
  local now
  now=$(date +%s)
  for expiry in "$(( now - 1 ))" "$(( now + 32 * 86400 ))" "0x7fffffff" "$expiry.5" "184467440737095516160"; do
    write_exception
    guard "$wt" "$push"
    [ "$status" -eq 2 ]
  done
}

@test "guard: rejects links and group or other writable exceptions" {
  signed_worktree
  for mode in 620 602; do
    chmod "$mode" "$exception"
    guard "$wt" "$push"
    [ "$status" -eq 2 ]
  done
  chmod 600 "$exception"
  mv "$exception" "$HOME/saved"
  ln -s "$HOME/saved" "$exception"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects unknown, duplicate, missing, empty and malformed fields without evaluation" {
  signed_worktree
  for line in 'extra=$(touch "$HOME/ran")' "url=$url" ' # comment' 'branch'; do
    write_exception
    echo "$line" >>"$exception"
    guard "$wt" "$push"
    [ "$status" -eq 2 ]
    [ ! -e "$HOME/ran" ]
  done
  for prefix in '' 'feat/.*-' 'feat/item-4' 'other-'; do
    write_exception "$prefix"
    guard "$wt" "$push"
    [ "$status" -eq 2 ]
  done
  write_exception
  fingerprint+=x write_exception
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  sed "s/^key=.*/key=/" "$exception" >"$HOME/saved" && cat "$HOME/saved" >"$exception"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  write_exception
  sed '/^url=/d' "$exception" >"$HOME/saved" && cat "$HOME/saved" >"$exception"
  printf 'url=%s\0\n' "$url" >>"$exception"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  echo "until=$expiry" >"$exception"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects a wrong or a second URL of origin, for push and for fetch" {
  signed_worktree
  other=https://example.invalid/other.git
  git -C "$wt" remote set-url --push origin "$url"
  guard "$wt" "$push"
  [ "$status" -eq 0 ]
  git -C "$wt" remote set-url --add --push origin "$other"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  git -C "$wt" config --unset-all remote.origin.pushurl
  git -C "$wt" remote set-url --push origin "$other"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  git -C "$wt" remote set-url --push origin "$url"
  git -C "$wt" remote set-url origin "$other"
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects main, mismatched refs, another branch, force and extra words" {
  signed_worktree
  git -C "$wt" branch feat/item-43 HEAD
  for cmd in "git push origin refs/heads/main:refs/heads/main" "$push"3 "${push//42/43}" \
    "git push --force origin $ref:$ref" "$push --force" "$push extra" "$push"$'\n' "jj $push"; do
    guard "$wt" "$cmd"
    [ "$status" -eq 2 ]
  done
  run bash "$(GUARD)" <<<"{\"cwd\":\"$wt\",\"tool_input\":{\"command\":\"$push\\u0000\"}}"
  [ "$status" -eq 2 ]
}

@test "guard: rejects mirror, followTags and even explicit false recursion settings" {
  signed_worktree
  for setting in remote.origin.mirror=true push.followTags=true push.recurseSubmodules=false submodule.recurse=false \
    push.pushOption=ci.skip remote.origin.vcs=other remote.origin.receivepack=other; do
    git -C "$wt" config "${setting%=*}" "${setting#*=}"
    guard "$wt" "$push"
    [ "$status" -eq 2 ]
    git -C "$wt" config --unset "${setting%=*}"
  done
}

@test "guard: rejects unsigned history even with a signed replacement or signed tip" {
  signed_worktree
  git -C "$wt" commit -q --allow-empty -m unsigned
  git -C "$wt" replace HEAD HEAD^
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  git -C "$wt" replace -d HEAD
  git -C "$wt" commit -q --allow-empty -S"$HOME/owner" -m tip
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects a different trusted signer and an empty outgoing range" {
  signed_worktree
  test_signer other
  git -C "$wt" commit -q --allow-empty -S"$HOME/other" -m other
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  git -C "$wt" update-ref refs/remotes/origin/feat/item-42 HEAD
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: a local exception never allows a jj workspace push" {
  signed_worktree
  make_workspace
  # Git answers there as in the worktree, so only the kind of the place is left to stop it.
  cp "$wt/.git" "$HOME/src/app-ws/feat/.git"
  [ "$(git -C "$HOME/src/app-ws/feat" symbolic-ref HEAD)" = "$ref" ]
  guard "$HOME/src/app-ws/feat" "$push"
  [ "$status" -eq 2 ]
}

@test "guard: rejects more new commits than it can check in time" {
  signed_worktree
  local tree=$(git -C "$wt" rev-parse 'HEAD^{tree}') head=$(git -C "$wt" rev-parse HEAD) i
  for i in $(seq 30); do head=$(git -C "$wt" commit-tree -p "$head" -m "$i" "$tree"); done
  git -C "$wt" update-ref "$ref" "$head"
  git() { [[ " $* " != *" log "* ]] || touch "$HOME/checked"; command git "$@"; }
  export -f git
  guard "$wt" "$push"
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/checked" ]
}
