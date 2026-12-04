#!/usr/bin/env bats

load helpers

setup() {
  fake_home
  hook="$REPO_ROOT/agents/shipwright/hooks/dispatch.sh"
  cli="$REPO_ROOT/bin/shipwright"
  mkdir -p "$HOME/.local/bin" "$HOME/.config/dotfiles"
  ln -s "$REPO_ROOT/agents/shipwright/hooks/common.sh" "$HOME/.config/dotfiles/shipwright-common.sh"
  ln -s "$cli" "$HOME/.local/bin/shipwright"
  repo="$BATS_TEST_TMPDIR/project"
  git init --quiet -b main "$repo"
  cd "$repo"
  mkdir -p .agents src db generated infra
  printf 'original\n' >src/app.ts
  printf 'approved design\n' >design.md
  printf 'old migration\n' >db/001.sql
  cat >.agents/shipwright.json <<'JSON'
{
  "version": 1,
  "stacks": {
    "typescript": {
      "paths": ["src/*"],
      "format": "printf '%s\\n' {file} >> \"$HOME/formatted\"",
      "fast_gates": ["printf 'typescript\\n' >> \"$HOME/gates\""],
      "crap": "test \"$SHIPWRIGHT_CRAP_THRESHOLD\" = 15",
      "mutants": "test ! -e \"$HOME/fail-mutants\""
    },
    "infra": {
      "paths": ["infra/*"],
      "fast_gates": ["test ! -e \"$HOME/fail-infra\""],
      "crap": null,
      "mutants": null
    }
  },
  "protected": {
    "append_only": ["db/*"],
    "never_edit": ["generated/*"],
    "owner_approval": [".agents/allow-list"]
  },
  "forbidden_added_patterns": [
    {"paths": ["src/*"], "regex": "mutants::skip", "reason": "mutation exemptions need approval"}
  ]
}
JSON
  git add .
  git commit --quiet -m init
  fixture_trust
}

fixture_trust() {
  local repo key sha
  repo=$(pwd -P)/.git
  key=$(printf '%s' "$repo" | shasum -a 256)
  sha=$({ cat .agents/shipwright.json; printf '\0'; } | shasum -a 256)
  mkdir -p "$XDG_CONFIG_HOME/shipwright/trusted"
  jq -cn --arg repo "$repo" --arg sha256 "${sha%% *}" '{repo:$repo,sha256:$sha256}' \
    >"$XDG_CONFIG_HOME/shipwright/trusted/${key%% *}.json"
}

sw() { bash "$cli" "$@"; }

event() {
  local payload fields=${3:-}
  fields=${fields:-'{}'}
  payload=$(jq -cn --arg cwd "$PWD" --arg event "$1" --arg tool "${2:-}" --argjson tool_input "$fields" \
    --argjson active "${4:-false}" \
    '{cwd:$cwd,hook_event_name:$event,tool_name:$tool,tool_input:$tool_input,stop_hook_active:$active}')
  run bash "$hook" <<<"$payload"
}

file_event() {
  local fields
  fields=$(jq -cn --arg path "$3" '{file_path:$path}')
  event "$1" "$2" "$fields"
}

shell_event() {
  local fields
  fields=$(jq -cn --arg cmd "$2" '{command:$cmd}')
  event PreToolUse "$1" "$fields"
}

record_required() {
  sw record design --status pass --artifact design.md --note 'Approved by the owner'
  sw record style --status pass --note 'Style review settled'
  sw record panel --status pass --note 'Panel settled'
}

@test "shipwright: check has documented exit codes and no active task" {
  run sw --help
  [ "$status" -eq 0 ]
  [[ $output == *'Check exits 0'* ]] || false
  run sw check
  [ "$status" -eq 1 ]
  run sw check extra
  [ "$status" -eq 2 ]
  cd "$BATS_TEST_TMPDIR"
  run sw check
  [ "$status" -eq 2 ]
}

@test "shipwright: selected stack and gate evidence settle a clean task" {
  sw start issue-1 --stack typescript
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'typescript mutants'* ]] || false
  [[ $output != *'infra fast'* ]] || false
  record_required
  sw run fast
  sw run crap --stack typescript
  sw run mutants
  run sw check
  [ "$status" -eq 0 ]
  run sw status
  [[ $output == *'Task: issue-1'*'Stacks: typescript'*'Approved by the owner'* ]] || false
  jq -e --arg tree "$(git rev-parse 'HEAD^{tree}')" \
    '.tree == $tree and .dirty == false and .exit_code == 0' \
    .git/shipwright/task.*/gate.crap.typescript.json
  sw stop
  run sw status
  [[ $output == 'No active Shipwright task'* ]] || false
}

@test "shipwright: records failing command status and replaces an earlier pass" {
  sw start issue-2 --stack typescript
  sw run mutants
  touch "$HOME/fail-mutants"
  run sw run mutants
  [ "$status" -eq 1 ]
  jq -e '.status == "fail" and .exit_code == 1 and (.note | contains("test"))' \
    .git/shipwright/task.*/gate.mutants.typescript.json
}

@test "shipwright: dirty evidence cannot settle a clean commit or become current after reverting" {
  sw start issue-3 --stack typescript
  echo untracked >new-file
  record_required
  sw run fast
  jq -e '.dirty == true' .git/shipwright/task.*/gate.fast.typescript.json
  rm new-file
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Missing current clean pass: style'* ]] || false
  record_required
  for gate in fast crap mutants; do sw run "$gate"; done
  git commit --allow-empty --quiet -m 'same tree'
  run sw check
  [ "$status" -eq 0 ]
  echo new >>src/app.ts
  git add .
  git commit --quiet -m 'new tree'
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Missing current clean pass: typescript fast'* ]] || false
}

@test "shipwright: infra keeps plan and policy in the review and gate evidence and skips null gates" {
  sw start infra-task --stack infra
  record_required
  sw run fast
  run sw run mutants
  [ "$status" -eq 0 ]
  [[ $output == *'not configured'* ]] || false
  run sw check
  [ "$status" -eq 0 ]
  sw check
}

@test "shipwright: active task state is isolated in a linked Git worktree" {
  sw start main-task
  git worktree add --quiet -b feature "$BATS_TEST_TMPDIR/worktree"
  cd "$BATS_TEST_TMPDIR/worktree"
  run sw status
  [[ $output == 'No active Shipwright task'* ]] || false
  sw start worktree-task
  [ -f "$(git rev-parse --git-dir)/shipwright/active" ]
  cd "$repo"
  run sw status
  [[ $output == *'Task: main-task'* ]] || false
}

@test "shipwright hook: no-op for all events without project configuration" {
  cd "$BATS_TEST_TMPDIR"
  event SessionStart
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cd "$repo"
  rm .agents/shipwright.json
  sw_start_path="$HOME/gates"
  event SessionStart
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  shell_event Bash "git commit -m 'Co-Authored-By: x'"
  [ "$status" -eq 0 ]
  file_event PostToolUse Edit src/app.ts
  [ "$status" -eq 0 ]
  [ ! -e "$sw_start_path" ]
  [ ! -e "$HOME/formatted" ]
}

@test "shipwright hook: SessionStart injects a three-line reminder and an active task hint" {
  event SessionStart
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput | .hookEventName == "SessionStart" and
    (.additionalContext | split("\n") |
      length == 3 and .[1] == "Stacks: infra, typescript" and (.[2] | contains("shipwright start")))' <<<"$output"
  sw start active
  event SessionStart
  jq -e '.hookSpecificOutput.additionalContext | contains("shipwright status")' <<<"$output"
}

@test "shipwright hook: protects generated paths, append-only paths and owner approvals" {
  for tool in Write Edit MultiEdit; do
    file_event PreToolUse "$tool" "$repo/generated/missing"
    [ "$status" -eq 2 ]
    [[ $output == *'never_edit'* ]] || false
  done
  file_event PreToolUse Edit db/001.sql
  [ "$status" -eq 2 ]
  [[ $output == *'append_only'* ]] || false
  rm db/001.sql
  file_event PreToolUse Write db/001.sql
  [ "$status" -eq 2 ]
  file_event PreToolUse Write db/002.sql
  [ "$status" -eq 0 ]
  file_event PreToolUse Edit .agents/allow-list
  [ "$status" -eq 2 ]
  [[ $output == *'owner_approval'* ]] || false
  ln -s ../generated src/linked
  cd src
  file_event PreToolUse Write linked/gen.ts
  [ "$status" -eq 2 ]
}

@test "shipwright hook: Codex patch checks deletes and move destinations" {
  shell_event apply_patch $'*** Begin Patch\n*** Delete File: db/001.sql\n*** End Patch'
  [ "$status" -eq 2 ]
  [[ $output == *'append_only'* ]] || false
  shell_event apply_patch $'*** Begin Patch\n*** Update File: src/app.ts\n*** Move to: generated/app.ts\n*** End Patch'
  [ "$status" -eq 2 ]
  [[ $output == *'never_edit'* ]] || false
  shell_event apply_patch $'*** Begin Patch\n*** Add File: db/002.sql\n+new\n*** End Patch'
  [ "$status" -eq 0 ]
}

@test "shipwright hook: formats matching writes and patches with a shell-quoted path" {
  name="src/a b; bad.ts"
  touch "$name"
  file_event PostToolUse Write "$name"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/formatted")" = "$name" ]
  fields=$(jq -cn --arg cmd $'*** Begin Patch\n*** Update File: src/app.ts\n*** End Patch' '{command:$cmd}')
  event PostToolUse apply_patch "$fields"
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$HOME/formatted")" = src/app.ts ]
  file_event PostToolUse Edit db/001.sql
  [ "$(wc -l <"$HOME/formatted" | tr -d ' ')" -eq 2 ]
}

@test "shipwright hook: formatter failure never blocks" {
  jq '.stacks.typescript.format = "exit 9"' .agents/shipwright.json >config.tmp
  mv config.tmp .agents/shipwright.json
  fixture_trust
  file_event PostToolUse Edit src/app.ts
  [ "$status" -eq 0 ]
}

@test "shipwright hook: blocks attribution on commit and jj message commands only" {
  shell_event Bash "git -C . commit -m 'Change' -m 'Co-Authored-By: Someone'"
  [ "$status" -eq 2 ]
  for command in 'jj commit -m "Generated with Claude"' 'jj describe --message="Codex-Session: 12"' \
    'jj new -m "Session-ID: 12"'; do
    shell_event Bash "$command"
    [ "$status" -eq 2 ]
  done
  shell_event Bash 'git log --grep "Co-Authored-By:"'
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/gates" ]
}

@test "shipwright hook: git checks forbidden additions only on staged matching paths" {
  echo mutants::skip >src/app.ts
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 0 ]
  git add src/app.ts
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'mutation exemptions need approval'* ]] || false
  git commit --quiet -m fixture
  echo safe >src/app.ts
  echo mutants::skip >infra/sample
  git add .
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/gates")" = typescript ]
}

@test "shipwright hook: jj checks forbidden additions in the working copy" {
  jj git init --colocate > /dev/null 2>&1
  echo mutants::skip >src/new.ts
  shell_event Bash 'jj describe -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'src/new.ts'* ]] || false
  echo safe >src/new.ts
  shell_event Bash 'jj commit -m change'
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/gates")" = typescript ]
}

@test "shipwright hook: fast gate failure names the command and only runs affected stacks" {
  touch "$HOME/fail-infra"
  echo safe >src/app.ts
  git add src/app.ts
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 0 ]
  echo safe >infra/example
  git add infra/example
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'infra fast gate failed: test ! -e "$HOME/fail-infra"'* ]] || false
}

@test "shipwright hook: Stop blocks missing evidence once and accepts a recorded blocker" {
  event Stop
  [ "$status" -eq 0 ]
  sw start issue-4
  event Stop
  [ "$status" -eq 2 ]
  [[ $output == *'Missing current clean pass: style'* ]] || false
  event Stop '' '{}' true
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run sw record panel --status blocked --note '  '
  [ "$status" -eq 2 ]
  sw record panel --status blocked --note 'Waiting for owner'
  echo dirty >new-file
  run sw check
  [ "$status" -eq 3 ]
  [ "$output" = 'BLOCKED: Waiting for owner' ]
  event Stop
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "shipwright hook: Stop allows a completed clean task" {
  sw start issue-5 --stack typescript
  record_required
  for gate in fast crap mutants; do sw run "$gate"; done
  event Stop
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "shipwright hook: git commit -a checks tracked edits without checking untracked files" {
  echo mutants::skip >src/new.ts
  echo safe >src/app.ts
  shell_event Bash 'git commit -a -m change'
  [ "$status" -eq 0 ]
  echo mutants::skip >src/app.ts
  shell_event Bash 'git commit --all -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'mutation exemptions need approval'* ]] || false
}

@test "shipwright hook: rejects an added blank line matching the configured regex" {
  jq '.forbidden_added_patterns[0].regex = "^$"' .agents/shipwright.json >config.tmp
  mv config.tmp .agents/shipwright.json
  printf '\n' >>src/app.ts
  git add src/app.ts
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'mutation exemptions need approval'* ]] || false
}

owner() {
  local answer=$1
  shift
  python3 "$REPO_ROOT/tests/shipwright_tty.py" "$answer" bash "$cli" "$@"
}

replace_config() {
  jq "$1" .agents/shipwright.json >config.tmp
  mv config.tmp .agents/shipwright.json
}

ready_review() {
  for gate in fast crap mutants; do sw run "$gate"; done
  sw record style --status pass --note 'Final style review settled'
  sw record panel --status pass --note 'Final panel settled'
}

@test "shipwright: trust previews commands, requires terminal consent and binds exact bytes and repository" {
  sw trust --revoke
  run sw trust --status
  [ "$output" = untrusted ]
  run sw trust <<<'y'
  [ "$status" -eq 2 ]
  [[ $output == *'interactive terminal'* ]] || false
  run owner n trust
  [ "$status" -eq 2 ]
  [[ $output == *'Configured commands:'*'fast_gates'*'confirmation declined'* ]] || false
  run sw trust --status
  [ "$output" = untrusted ]
  run owner y trust
  [ "$status" -eq 0 ]
  [[ $output == *'(every worktree)'*'Config SHA-256:'*'Trust this configuration and these scripts?'* ]] || false
  run sw trust --status
  [ "$output" = trusted ]
  git worktree add --quiet -b trust-feature "$BATS_TEST_TMPDIR/sibling-worktree"
  (cd "$BATS_TEST_TMPDIR/sibling-worktree"; [ "$(sw trust --status)" = trusted ])
  git clone --quiet "$PWD" "$BATS_TEST_TMPDIR/separate-clone"
  (cd "$BATS_TEST_TMPDIR/separate-clone"; [ "$(sw trust --status)" = untrusted ])
  sw start byte-sensitive --stack typescript
  printf '\n' >>.agents/shipwright.json
  run sw trust --status
  [ "$output" = 'changed since trust' ]
  run sw run fast
  [ "$status" -eq 2 ]
  [[ $output == *'owner runs shipwright trust'* ]] || false
  sw trust --revoke
  run sw trust --status
  [ "$output" = untrusted ]
}

@test "shipwright hooks: hostile untrusted commands never run and path policy still applies" {
  replace_config '.stacks.typescript.format = "touch \"$HOME/ran-format\"" |
    .stacks.typescript.fast_gates = ["touch \"$HOME/ran-fast\""]'
  sw start hostile --stack typescript
  echo tracked edit >>src/app.ts
  git add src/app.ts
  file_event PostToolUse Edit src/app.ts
  [ "$status" -eq 0 ]
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 0 ]
  run sw run fast
  [ "$status" -eq 2 ]
  [[ $output == *'owner runs shipwright trust'* ]] || false
  [ ! -e "$HOME/ran-format" ]
  [ ! -e "$HOME/ran-fast" ]
  file_event PreToolUse Write generated/new
  [ "$status" -eq 2 ]
  event SessionStart
  jq -e '.hookSpecificOutput.additionalContext | contains("owner runs shipwright trust")' <<<"$output"
}

@test "shipwright: trust covers the gate scripts and refuses links among them" {
  mkdir -p .agents/shipwright
  printf 'echo crap\n' >.agents/shipwright/gate.sh
  run sw trust --status
  [ "$output" = 'changed since trust' ]
  run owner y trust
  [ "$status" -eq 0 ]
  [[ $output == *'Gate scripts in .agents/shipwright:'*'.agents/shipwright/gate.sh'* ]] || false
  [ "$(sw trust --status)" = trusted ]
  printf 'echo changed\n' >.agents/shipwright/gate.sh
  [ "$(sw trust --status)" = 'changed since trust' ]
  run sw run fast
  [ "$status" -eq 2 ]
  printf 'echo crap\n' >.agents/shipwright/gate.sh
  [ "$(sw trust --status)" = trusted ]
  ln -s "$BATS_TEST_TMPDIR" .agents/shipwright/outside
  [ "$(sw trust --status)" = 'changed since trust' ]
  run owner y trust
  [ "$status" -eq 2 ]
  [[ $output == *'may hold only regular files and directories'* ]] || false
}

@test "shipwright hooks: shell tools cannot run trust or approve operations" {
  for command in 'shipwright trust' 'shipwright trust --revoke' 'shipwright trust --status' \
    'shipwright approve .agents/allow-list' 'bash "$HOME/.local/bin/shipwright" trust'; do
    shell_event Bash "$command"
    [ "$status" -eq 2 ]
    [[ $output == *'the owner runs shipwright trust and shipwright approve'* ]] || false
  done
  shell_event Bash 'shipwright status'
  [ "$status" -eq 0 ]
}

@test "shipwright: changing config after start cannot lower required evidence" {
  sw start snapshot-task --stack typescript
  first_base=$(git rev-parse HEAD)
  replace_config '.stacks.typescript | .crap = null | .mutants = null | .fast_gates = null |
    {version: 1, stacks:{typescript: .}}'
  git add .agents/shipwright.json
  git commit --quiet -m 'Edit gate config'
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Config changed since start'* ]] || false
  run sw start snapshot-task --stack typescript
  [ "$status" -eq 2 ]
  jq -e '.gates.typescript | all(.[]; length > 0)' .git/shipwright/task.*/task.json
  owner y trust
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Config changed since start'* ]] || false
  run sw run fast
  [ "$status" -eq 2 ]
  [[ $output == *'Config changed since start'* ]] || false
  sw start snapshot-task --stack typescript
  run sw status
  [[ $output == *"Base: $first_base"* ]] || false
  record_required
  sw check
}

@test "shipwright hooks: invalid config blocks only commit shell commands and can be repaired" {
  printf '{broken\n' >.agents/shipwright.json
  file_event PreToolUse Write .agents/shipwright.json
  [ "$status" -eq 0 ]
  file_event PreToolUse Edit src/app.ts
  [ "$status" -eq 0 ]
  shell_event Bash 'git status --short'
  [ "$status" -eq 0 ]
  shell_event Bash 'git commit -m change'
  [ "$status" -eq 2 ]
  [[ $output == *'invalid .agents/shipwright.json'* ]] || false
  git show HEAD:.agents/shipwright.json >.agents/shipwright.json
  replace_config '.protected.never_edit += [".agents/shipwright.json"]'
  file_event PreToolUse Write .agents/shipwright.json
  [ "$status" -eq 0 ]
}

@test "shipwright hooks: direct and symlinked edits into task state are denied" {
  sw start protected-state
  file_event PreToolUse Write .git/shipwright/active
  [ "$status" -eq 2 ]
  [[ $output == *'edits to Shipwright task state'* ]] || false
  ln -s .git/shipwright/active state-alias
  file_event PreToolUse Edit state-alias
  [ "$status" -eq 2 ]
  git worktree add --quiet -b state-feature "$BATS_TEST_TMPDIR/state-worktree"
  cd "$BATS_TEST_TMPDIR/state-worktree"
  sw start linked-state
  metadata=$(git rev-parse --absolute-git-dir)
  file_event PreToolUse Edit "$metadata/shipwright/active"
  [ "$status" -eq 2 ]
}

@test "shipwright: start requires every selected stack to declare applicable gates" {
  for gate in fast_gates crap mutants; do
    git show HEAD:.agents/shipwright.json >.agents/shipwright.json
    replace_config "del(.stacks.typescript.$gate)"
    run sw start missing --stack typescript
    [ "$status" -eq 2 ]
    [[ $output == *"must declare $gate"* ]] || false
    run sw start explicit-null --stack infra
    [ "$status" -eq 0 ]
    sw stop
  done
}

@test "shipwright: a stdin-reading gate cannot swallow the following false gate" {
  replace_config '.stacks.typescript.fast_gates = ["cat >/dev/null", "false"]'
  fixture_trust
  sw start stdin --stack typescript
  run sw run fast
  [ "$status" -eq 1 ]
  [[ $output == *'cat >/dev/null'*'false'* ]] || false
  jq -e '.status == "fail" and .exit_code == 1 and .note == "exit 1: false"' \
    .git/shipwright/task.*/gate.fast.typescript.json
}

@test "shipwright: the documented workflow reaches check zero with design approved before edits" {
  replace_config '.stacks.typescript.fast_gates = [
      "test \"$PWD\" = \"$SHIPWRIGHT_ROOT\" && test \"$SHIPWRIGHT_STACK\" = typescript && git merge-base --is-ancestor \"$SHIPWRIGHT_BASE\" HEAD"
    ] | .stacks.typescript.crap_threshold = 12 |
    .stacks.typescript.crap = "test \"$SHIPWRIGHT_CRAP_THRESHOLD\" = 12 && test \"$SHIPWRIGHT_BASE\" != \"$(git rev-parse HEAD)\""'
  git add .agents/shipwright.json
  git commit --quiet -m 'Configure project gate commands'
  owner y trust
  sw start final-workflow --stack typescript
  artifact="$BATS_TEST_TMPDIR/approved.md"
  printf 'approval artifact before final commit\n' >"$artifact"
  run sw record design --status pass --note 'approved by owner'
  [ "$status" -eq 2 ]
  sw record design --status pass --artifact "$artifact" --note 'approved by owner'
  echo implementation >>src/app.ts
  git add .
  git commit --quiet -m 'Implement work'
  ready_review
  run sw check
  [ "$status" -eq 0 ]
  echo unapproved >>"$artifact"
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Missing current design approval'* ]] || false
}

@test "shipwright: recording a passing step replaces its blocked evidence" {
  sw start resume-work --stack typescript
  sw record panel --status blocked --note 'Waiting for a decision'
  run sw check
  [ "$status" -eq 3 ]
  sw record panel --status pass --note 'Decision received'
  run sw check
  [ "$status" -eq 1 ]
  [[ $output != *'BLOCKED:'* ]] || false
  sw record design --status pass --artifact design.md --note 'approved by owner'
  ready_review
  sw check
}

@test "shipwright hooks: edited paths use their own repository and resolve final symlinks" {
  ln -s db/001.sql migration-alias
  ln -s generated/new new-alias
  cd "$BATS_TEST_TMPDIR"
  file_event PreToolUse Edit "$repo/migration-alias"
  [ "$status" -eq 2 ]
  [[ $output == *'append_only'* ]] || false
  file_event PreToolUse Write "$repo/new-alias"
  [ "$status" -eq 2 ]
  [[ $output == *'never_edit'* ]] || false
  file_event PostToolUse Edit "$repo/src/app.ts"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/formatted")" = src/app.ts ]
  file_event PreToolUse Write "$repo/Generated/allowed"
  [ "$status" -eq 0 ]
}

@test "shipwright hooks: absolute commands, global flags and clustered -am inspect working changes" {
  echo mutants::skip >>src/app.ts
  shell_event Bash "$(command -v git) --no-pager -C . -c color.ui=false commit -am 'message'"
  [ "$status" -eq 2 ]
  [[ $output == *'mutation exemptions need approval'* ]] || false
  shell_event Bash "git commit -am'Generated with tool'"
  [ "$status" -eq 2 ]
  [[ $output == *'omit attribution'* ]] || false
  for command in ci desc squash split; do
    shell_event Bash "$(command -v jj) --color never -R . $command -m 'Claude-Session-ID: abc'"
    [ "$status" -eq 2 ]
    [[ $output == *'omit attribution'* ]] || false
  done
}

@test "shipwright hooks: path-limited commits inspect only their working-tree paths" {
  echo safe >"src/other file.ts"
  git add .
  git commit --quiet -m 'Add second path'
  echo mutants::skip >>src/app.ts
  git add src/app.ts
  echo safe >>"src/other file.ts"
  shell_event Bash "git commit -m message -- 'src/other file.ts'"
  [ "$status" -eq 0 ]
  echo mutants::skip >>"src/other file.ts"
  shell_event Bash "git -C src commit -m message -- 'other file.ts'"
  [ "$status" -eq 2 ]
  [[ $output == *'src/other file.ts'*'need approval'* ]] || false
}

@test "shipwright hooks: file messages and inline trailers are checked at the start of lines" {
  printf 'Subject\n\nGenerated with an agent\n' >'commit message'
  for argument in "-F 'commit message'" "--file='commit message'" "--file 'commit message'"; do
    shell_event Bash "git commit $argument"
    [ "$status" -eq 2 ]
    [[ $output == *'omit attribution'* ]] || false
  done
  shell_event Bash "git commit -m 'Describe code generated with a macro'"
  [ "$status" -eq 0 ]
  shell_event Bash "git commit -m 'Subject' -m 'Co-Authored-By: Someone'"
  [ "$status" -eq 2 ]
}

@test "shipwright: the final audit catches historical violations even after they are reverted" {
  sw start audit-history --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  git mv db/001.sql db/002.sql
  echo mutants::skip >>src/app.ts
  printf 'build output\n' >generated/change
  printf 'suppression\n' >.agents/allow-list
  git add .
  git commit --quiet -m 'Make disallowed edits' -m 'Co-Authored-By: Someone'
  git revert --no-edit HEAD >/dev/null
  ready_review
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'commit attribution or session trailer'* ]] || false
  [[ $output == *'mutation exemptions need approval'* ]] || false
  [[ $output == *'db/001.sql modified or deleted (protected.append_only)'* ]] || false
  [[ $output == *'generated/change matches protected.never_edit'* ]] || false
  [[ $output == *'.agents/allow-list needs owner approval'* ]] || false
}

@test "shipwright: approved exact blobs and append-only additions pass, later edits require approval" {
  sw start approved-blobs --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  printf 'first approved content\n' >.agents/allow-list
  run sw approve .agents/allow-list <<<'y'
  [ "$status" -eq 2 ]
  [[ $output == *'interactive terminal'* ]] || false
  owner y approve .agents/allow-list
  echo new migration >db/002.sql
  git add .
  git commit --quiet -m 'Add approved changes'
  ready_review
  sw check
  printf 'second content pending approval\n' >.agents/allow-list
  git add .
  git commit --quiet -m 'Edit the allow list'
  ready_review
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'.agents/allow-list needs owner approval'* ]] || false
  owner y approve .agents/allow-list
  sw check
  rm .agents/allow-list
  owner y approve .agents/allow-list
  git add -u
  git commit --quiet -m 'Remove the allow list'
  ready_review
  sw check
}

@test "shipwright hooks: edit tools cannot manufacture an owner trust entry" {
  entry=$(find "$XDG_CONFIG_HOME/shipwright/trusted" -name '*.json')
  file_event PreToolUse Write "$entry"
  [ "$status" -eq 2 ]
  [[ $output == *'owner trust and approvals'* ]] || false
}

@test "shipwright: audit follows the Git commit range after the work is rebased" {
  git branch alternate
  git commit --allow-empty --quiet -m 'Old task base'
  sw start rebased-task --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  git switch --quiet alternate
  echo rebased >>src/app.ts
  git add src/app.ts
  git commit --quiet -m 'Rebased work'
  ready_review
  run sw check
  [ "$status" -eq 0 ]
}

@test "shipwright hooks: owner commands are blocked inside wrapped shell text" {
  for command in 'bash -c "shipwright trust"' 'script -qc "shipwright trust" /dev/null' \
    'sh -c "shipwright approve config"' 'zsh -c "shipwright trust"' \
    'expect -c "spawn shipwright trust"' 'unbuffer shipwright trust' \
    'env -i shipwright trust' 'nohup shipwright approve config' 'timeout 10 shipwright trust' \
    'true; shipwright trust' 'echo $(shipwright trust)' 'echo `shipwright approve config`'; do
    shell_event Bash "$command"
    [ "$status" -eq 2 ]
    [[ $output == *'the owner runs shipwright trust and shipwright approve'* ]] || false
  done
  shell_event Bash 'shipwright status'
  [ "$status" -eq 0 ]
}

@test "shipwright hooks: commands that only mention trust or approve are allowed" {
  for command in 'shipwright status 2>&1 | grep -i trust' 'grep -n approve bin/shipwright' \
    'echo trust; shipwright status' 'ls ~/.config/shipwright/trusted' \
    'for w in a b; do (cd "$w" && shipwright status | grep Config); done'; do
    shell_event Bash "$command"
    [ "$status" -eq 0 ]
  done
}

@test "shipwright: merged upstream commits and changes do not count as task work" {
  git switch -qc feature
  sw start merged-task --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  printf 'task work\n' >src/work.ts
  git add src/work.ts
  git commit -qm 'Implement task'
  git switch -q main
  printf 'upstream policy exception\n' >generated/upstream
  git add generated/upstream
  git commit -qm 'Update upstream output' -m 'Co-Authored-By: Example'
  git switch -q feature
  git merge --no-edit main >/dev/null
  ready_review
  run sw check
  [ "$status" -eq 0 ]
}

@test "shipwright: remerge audit catches forbidden resolution lines and protected edits" {
  git switch -qc feature
  sw start merge-resolution --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  echo feature >src/app.ts
  git commit -qam 'Edit source'
  git switch -q main
  echo upstream >src/app.ts
  git commit -qam 'Upstream edit'
  git switch -q feature
  run git merge --no-edit main
  [ "$status" -eq 1 ]
  echo mutants::skip >src/app.ts
  echo changed >db/001.sql
  git add src/app.ts db/001.sql
  git commit -qm 'Resolve merge'
  ready_review
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'mutation exemptions need approval'* ]] || false
  [[ $output == *'db/001.sql modified or deleted (protected.append_only)'* ]] || false
}

@test "shipwright: reports skipped merge content when Git cannot remerge three parents" {
  git switch -qc feature
  sw start octopus --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  git switch -qc side-one
  echo side-one >src/one.ts
  git add src/one.ts
  git commit -qm 'Side one'
  git switch -qc side-two main
  echo side-two >src/two.ts
  git add src/two.ts
  git commit -qm 'Side two'
  git switch -q feature
  git commit --allow-empty -qm 'Start feature'
  git merge --no-edit side-one side-two >/dev/null
  ready_review
  run sw check
  [ "$status" -eq 0 ]
  [[ $output == *'merge content skipped (remerge requires two parents)'* ]] || false
}

@test "shipwright: target_branch replaces the default branch as the rebase target" {
  jq '.target_branch = "integration"' .agents/shipwright.json >config.tmp
  mv config.tmp .agents/shipwright.json
  git commit -qam 'Target the integration branch'
  fixture_trust
  git switch -qc integration
  echo merged >src/merged.ts
  git add src/merged.ts
  git commit -qm 'Work merged into integration'
  git switch -qc feature
  sw start target-task --stack typescript
  echo task >src/task.ts
  git add src/task.ts
  git commit -qm 'Task commit'
  git switch -q integration
  echo later >src/later.ts
  git add src/later.ts
  git commit -qm 'Later integration work'
  tip=$(git rev-parse HEAD)
  git switch -q feature
  git rebase integration >/dev/null 2>&1
  sw start --rebase
  run sw status
  [[ $output == *"Base: $tip"* ]] || false
  git switch -q main
  echo upstream >src/upstream.ts
  git add src/upstream.ts
  git commit -qm 'Main only work'
  main_tip=$(git rev-parse HEAD)
  git switch -q feature
  run sw start --rebase "$main_tip"
  [ "$status" -eq 2 ]
  [[ $output == *'ancestor of both HEAD and the target branch'* ]] || false
}

@test "shipwright: refreshes the task base after rebasing onto the local default branch" {
  git switch -qc feature
  sw start rebase-task --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  echo first >src/new.ts
  git add src/new.ts
  git commit -qm 'First task commit'
  echo second >>src/new.ts
  git commit -qam 'Second task commit'
  ready_review
  git switch -q main
  echo upstream >src/upstream.ts
  git add src/upstream.ts
  git commit -qm 'Upstream work' -m 'Co-Authored-By: Example'
  tip=$(git rev-parse HEAD)
  git switch -q feature
  git rebase main >/dev/null 2>&1
  run sw start --rebase HEAD
  [ "$status" -eq 2 ]
  [[ $output == *'cannot rebase the task base to HEAD'* ]] || false
  run sw start --rebase HEAD^
  [ "$status" -eq 2 ]
  [[ $output == *'ancestor of both HEAD and the target branch'* ]] || false
  sw start --rebase
  run sw status
  [[ $output == *"Base: $tip"*'step.design: pass'* ]] || false
  run sw check
  [ "$status" -eq 1 ]
  [[ $output == *'Missing current clean pass: typescript fast'* ]] || false
  ready_review
  sw check
}

@test "shipwright: uses a remote symbolic default branch to validate the new base" {
  git switch -qc feature
  sw start remote-base --stack typescript
  git switch -qc upstream-default main
  git commit --allow-empty -qm 'New upstream base'
  tip=$(git rev-parse HEAD)
  git update-ref refs/remotes/upstream/default "$tip"
  git symbolic-ref refs/remotes/upstream/HEAD refs/remotes/upstream/default
  git switch -q feature
  git rebase upstream-default >/dev/null 2>&1
  git commit --allow-empty -qm 'Feature work'
  sw start --rebase "$tip"
  run sw status
  [[ $output == *"Base: $tip"* ]] || false
}

@test "shipwright: approves the Git-normalized blob for a CRLF file under text=auto" {
  printf '.agents/allow-list text=auto\n' >.gitattributes
  git add .gitattributes
  git commit -qm 'Specify text normalization'
  sw start normalized-approval --stack typescript
  sw record design --status pass --artifact design.md --note 'approved by owner'
  printf 'approved value\r\n' >.agents/allow-list
  owner y approve .agents/allow-list
  raw=$(git hash-object --no-filters .agents/allow-list)
  git add .agents/allow-list
  git commit -qm 'Add normalized approval'
  [ "$(git rev-parse HEAD:.agents/allow-list)" != "$raw" ]
  ready_review
  sw check
}
