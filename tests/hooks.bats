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

@test "notify: exits silently with no output when T3CODE_THREAD_ID is set" {
  T3CODE_THREAD_ID=thread-1 run bash "$(NOTIFY)" <<<'{"hook_event_name":"Stop","cwd":"/x/app"}'
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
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

@test "guard: T3CODE_THREAD_ID allows non-force explicit feature-branch pushes in git worktrees only" {
  git init --quiet -b main "$HOME/src/plain"
  git -C "$HOME/src/plain" commit --quiet --allow-empty -m init
  git -C "$HOME/src/plain" remote add origin "$BATS_TEST_TMPDIR/origin.git"
  git -C "$HOME/src/plain" tag v1
  git -C "$HOME/src/plain" worktree add --quiet -b fix "$HOME/src/plain-wt/fix-x"

  # Without T3CODE_THREAD_ID, git worktree pushes remain blocked.
  guard "$HOME/src/plain-wt/fix-x" "git push origin HEAD:feat/fix"
  [ "$status" -eq 2 ]

  export T3CODE_THREAD_ID=thread-1
  # Without refs/remotes/<remote>/HEAD populated, T3 pushes fail closed and show the hint.
  for cmd in \
    "git push origin HEAD:feat/fix" \
    "git push origin HEAD:develop"; do
    guard "$HOME/src/plain-wt/fix-x" "$cmd"
    [ "$status" -eq 2 ]
    [[ $output == *"hint: in a T3 git worktree,"* ]] || false
  done

  git -C "$HOME/src/plain" update-ref refs/remotes/origin/main "$(git -C "$HOME/src/plain" rev-parse HEAD)"
  git -C "$HOME/src/plain" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main

  for cmd in \
    "git push origin HEAD:feat/fix" \
    "git --no-pager push -u origin fix:feat/fix" \
    "git push --no-follow-tags origin HEAD:feat/fix" \
    "git push -q origin HEAD:feat/fix" \
    "git push -v origin HEAD:feat/fix" \
    "git push --porcelain origin HEAD:feat/fix" \
    "git push --atomic origin HEAD:feat/fix"; do
    guard "$HOME/src/plain-wt/fix-x" "$cmd"
    echo "allowed cmd: $cmd status: $status"
    [ "$status" -eq 0 ]
  done

  for cmd in \
    "git push" \
    "git push origin main" \
    "git push origin feat/fix" \
    "git push origin @" \
    "git push . HEAD:feat/fix" \
    "git push .. HEAD:feat/fix" \
    "git push missing HEAD:feat/fix" \
    "git push origin v1:newname" \
    "git push origin HEAD:v1" \
    "git push origin HEAD:notes/commits" \
    "git push origin HEAD:main" \
    "git push origin HEAD:master" \
    "git push origin HEAD:trunk" \
    "git push origin HEAD:heads/main" \
    "git push origin HEAD:heads/master" \
    "git push origin HEAD:refs/heads/feat" \
    "git push origin HEAD:refs/tags/v1" \
    "git push origin HEAD:tags/v1" \
    "git push origin HEAD:remotes/origin/main" \
    "git push origin HEAD:{main,feat}" \
    "git push origin HEAD:mai[n]" \
    "git push origin HEAD:ma?n" \
    "git push --force origin HEAD:feat" \
    "git push --force-with-lease origin HEAD:feat/fix" \
    "git push --force-with-lease=feat/fix:abc123 origin HEAD:feat/fix" \
    "git push --force-if-includes origin HEAD:feat/fix" \
    "git push -f origin feat" \
    "git push origin +HEAD:feat" \
    "git push origin :feat" \
    "git push --delete origin feat" \
    "git push --all origin" \
    "git push --push-option=x origin HEAD:feat/fix" \
    "git push -o x origin HEAD:feat/fix" \
    "git push origin feat main" \
    "git push origin HEAD:feat && git push origin main" \
    "git push origin HEAD:feat; echo hi" \
    $'git push origin HEAD:feat\necho hi' \
    "git push origin HEAD:feat 2>&1" \
    "git push origin HEAD:feat >/dev/null" \
    "git push origin HEAD:feat | cat" \
    "git -C ../other push origin HEAD:feat" \
    "jj git push -b feat"; do
    guard "$HOME/src/plain-wt/fix-x" "$cmd"
    echo "blocked cmd: $cmd status: $status"
    [ "$status" -eq 2 ]
  done

  # Remote default branch named in refs/remotes/origin/HEAD is also blocked.
  git -C "$HOME/src/plain" update-ref refs/remotes/origin/develop "$(git -C "$HOME/src/plain" rev-parse HEAD)"
  git -C "$HOME/src/plain" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
  guard "$HOME/src/plain-wt/fix-x" "git push origin HEAD:develop"
  [ "$status" -eq 2 ]

  # push.followTags=true is blocked unless --no-follow-tags is passed; remote.origin.mirror=true is always blocked.
  git -C "$HOME/src/plain" config push.followTags true
  guard "$HOME/src/plain-wt/fix-x" "git push origin HEAD:feat/fix"
  [ "$status" -eq 2 ]
  guard "$HOME/src/plain-wt/fix-x" "git push --no-follow-tags origin HEAD:feat/fix"
  [ "$status" -eq 0 ]
  git -C "$HOME/src/plain" config --unset push.followTags
  git -C "$HOME/src/plain" config remote.origin.mirror true
  guard "$HOME/src/plain-wt/fix-x" "git push origin HEAD:feat/fix"
  [ "$status" -eq 2 ]

  # jj workspaces stay blocked even when T3CODE_THREAD_ID is set.
  make_workspace
  guard "$HOME/src/app-ws/feat" "git push origin HEAD:feat"
  [ "$status" -eq 2 ]
  guard "$HOME/src/app-ws/feat" "jj git push -b feat"
  [ "$status" -eq 2 ]
}

@test "guard: ORACLE_TASK_ID allows explicit feature-branch and refs/heads pushes in git worktrees only" {
  git init --quiet -b main "$HOME/src/plain"
  git -C "$HOME/src/plain" commit --quiet --allow-empty -m init
  git -C "$HOME/src/plain" remote add origin "$BATS_TEST_TMPDIR/origin.git"
  git -C "$HOME/src/plain" tag v1
  git -C "$HOME/src/plain" update-ref refs/remotes/origin/main "$(git -C "$HOME/src/plain" rev-parse HEAD)"
  git -C "$HOME/src/plain" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  git -C "$HOME/src/plain" worktree add --quiet -b feat/task-42 "$HOME/src/plain-wt/task-42"

  # Without ORACLE_TASK_ID, git worktree pushes remain blocked.
  guard "$HOME/src/plain-wt/task-42" "git push -u origin HEAD:refs/heads/feat/task-42"
  [ "$status" -eq 2 ]

  export ORACLE_TASK_ID=42
  for cmd in \
    "git push -u origin HEAD:refs/heads/feat/task-42" \
    "git push origin HEAD:feat/task-42" \
    "git push -u origin feat/task-42:refs/heads/feat/task-42"; do
    guard "$HOME/src/plain-wt/task-42" "$cmd"
    echo "allowed cmd: $cmd status: $status"
    [ "$status" -eq 0 ]
  done

  for cmd in \
    "git push -u origin feat/task-42" \
    "git push -u origin HEAD:main" \
    "git push -u origin HEAD:master" \
    "git push -u origin HEAD:trunk" \
    "git push -u origin HEAD:refs/heads/main" \
    "git push -u origin HEAD:refs/heads/master" \
    "git push -u origin HEAD:refs/heads/trunk" \
    "git push -u origin HEAD:refs/heads/" \
    "git push -u origin HEAD:refs/heads/refs/heads/feat/task-42" \
    "git push -u origin HEAD:refs/tags/v1" \
    "git push --force origin HEAD:refs/heads/feat/task-42" \
    "git push origin +HEAD:refs/heads/feat/task-42" \
    "git push origin :refs/heads/feat/task-42" \
    "git push -u origin HEAD:refs/heads/feat/task-42 && echo hi"; do
    guard "$HOME/src/plain-wt/task-42" "$cmd"
    echo "blocked cmd: $cmd status: $status"
    [ "$status" -eq 2 ]
  done

  # jj workspaces stay blocked even when ORACLE_TASK_ID is set.
  make_workspace
  guard "$HOME/src/app-ws/feat" "git push -u origin HEAD:refs/heads/feat/task-42"
  [ "$status" -eq 2 ]
}
