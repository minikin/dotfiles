#!/usr/bin/env bats
# The shipwright skill's check.py: gates and path rules on the commits of a branch, without state.

load helpers

setup() {
  fake_home
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir -p "$TMPDIR"
  git init --quiet -b main "$BATS_TEST_TMPDIR/project"
  cd "$BATS_TEST_TMPDIR/project" || return 1
  mkdir -p .agents src db generated
  echo old >src/app.ts
  echo old >db/001.sql
  echo old >generated/api.ts
  echo old >limits.toml
  rules '.'
  commit base
  git update-ref refs/remotes/origin/main HEAD
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  git switch --quiet -c work
}

rules() { # rules <jq filter>: write the config, changed by the filter
  jq "$1" >.agents/shipwright.json <<'JSON'
{
  "version": 2,
  "gates": [
    { "name": "fast", "paths": ["src/**"], "run": "echo \"$SHIPWRIGHT_BASE\" >>\"$HOME/ran\"; test ! -e \"$HOME/fail\"" },
    { "name": "slow", "paths": ["src/**"], "run": "echo slow >>\"$HOME/ran\"", "seconds": 60 }
  ],
  "append_only": ["db/**"],
  "never_edit": ["generated/**"],
  "guarded": ["**/limits.toml"],
  "forbidden": [{ "paths": ["src/**"], "regex": "mutants::skip", "reason": "no exclusion in the code" }],
  "messages": [{ "regex": "^Co-authored-by:", "reason": "no attribution" }]
}
JSON
}

commit() { git add -A && git commit --quiet -m "$1"; }
check() { run python3 "$REPO_ROOT/agents/skills/shipwright/scripts/check.py" "$@"; }

@test "shipwright: a clean change passes, and gates see the base" {
  echo new >src/app.ts
  commit work
  check --json "$HOME/report.json"
  [ "$status" -eq 0 ]
  [ "$(head -1 "$HOME/ran")" = "$(git rev-parse main)" ]
  jq -e --arg head "$(git rev-parse HEAD)" '.verdict == "passed" and .head == $head and (.gates | length) == 2' "$HOME/report.json"
}

@test "shipwright: a failed gate fails the check and stops the slower ones" {
  echo new >src/app.ts
  commit work
  touch "$HOME/fail"
  check
  [ "$status" -eq 1 ]
  [[ $output == *'slow: not run, an earlier fault'* ]] || false
  [ "$(wc -l <"$HOME/ran")" -eq 1 ]
}

@test "shipwright: a gate without a changed file does not run, and uncovered files are named" {
  echo text >notes.txt
  commit work
  check
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/ran" ]
  [[ $output == *'No gate covers: notes.txt'* ]] || false
}

@test "shipwright: append-only files can be added, not changed, deleted or moved" {
  echo new >db/002.sql
  commit add
  check
  [ "$status" -eq 0 ]
  echo changed >db/001.sql
  commit change
  check
  [ "$status" -eq 1 ]
  [[ $output == *'db/001.sql: existing file changed'* ]] || false
  git mv db/001.sql db/003.sql
  commit move
  check
  [ "$status" -eq 1 ]
}

@test "shipwright: frozen files, forbidden lines and messages fail before any gate" {
  echo new >generated/api.ts
  echo '#[mutants::skip]' >>src/app.ts
  commit "$(printf 'work\n\nCo-authored-by: a <a@example.com>')"
  check
  [ "$status" -eq 1 ]
  [[ $output == *'generated/api.ts: must not change'* ]] || false
  [[ $output == *'src/app.ts: no exclusion in the code'* ]] || false
  [[ $output == *'no attribution (messages)'* ]] || false
  [ ! -e "$HOME/ran" ]
}

@test "shipwright: a forbidden line that was there before does not count" {
  git switch --quiet main
  echo '#[mutants::skip]' >>src/app.ts
  commit old
  git update-ref refs/remotes/origin/main HEAD
  git switch --quiet work
  git reset --quiet --hard main
  echo new >>src/app.ts
  commit work
  check
  [ "$status" -eq 0 ]
}

@test "shipwright: a guarded file passes only to the owner, at any depth" {
  echo new >limits.toml
  commit work
  check
  [ "$status" -eq 3 ]
  [[ $output == *'Guarded, the owner must look: limits.toml'* ]] || false
}

@test "shipwright: a change cannot loosen its own rules" {
  rules '.append_only = [] | .gates = []'
  echo changed >db/001.sql
  commit work
  check
  [ "$status" -eq 1 ]
  [[ $output == *'db/001.sql: existing file changed'* ]] || false
  git checkout --quiet main -- db/001.sql
  commit back
  check
  [ "$status" -eq 3 ]
  [[ $output == *'the owner must look: .agents/shipwright.json'* ]] || false
}

@test "shipwright: the first config, also in place of version 1, needs the owner" {
  git switch --quiet main
  echo '{"version": 1, "stacks": {}}' >.agents/shipwright.json
  commit old
  git update-ref refs/remotes/origin/main HEAD
  git switch --quiet work
  git reset --quiet --hard main
  rules '.'
  commit adopt
  check
  [ "$status" -eq 3 ]
  [[ $output == *'the base has none'* ]] || false
}

@test "shipwright: the target must be a remote branch, which an agent cannot move by a commit" {
  rules '.target = "main"'
  echo new >src/app.ts
  commit work
  check
  [ "$status" -eq 2 ]
  [[ $output == *'cannot resolve refs/remotes/main'* ]] || false
  git update-ref refs/remotes/origin/integration main
  rules '.target = "origin/integration"'
  commit target
  check
  [ "$status" -eq 3 ]
}

@test "shipwright: uncommitted work, no commits and broken rules are no answer" {
  check
  [ "$status" -eq 2 ]
  [[ $output == *'no commit to check'* ]] || false
  echo new >src/app.ts
  check --base main
  [ "$status" -eq 2 ]
  commit work
  echo dirty >src/app.ts
  check
  [ "$status" -eq 2 ]
  [[ $output == *'commit first'* ]] || false
  git checkout --quiet -- .
  for bad in '.gatez = []' '.gates = null' '.gates[0].paths = []' '.gates[0].seconds = 0' '.guarded = "x"' '.forbidden[0].regex = "("' '.version = 3'; do
    git switch --quiet -C broken main
    rules "$bad"
    commit bad
    git switch --quiet -C on-broken
    echo new >src/app.ts
    commit work
    check --base broken
    [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
  done
}

@test "shipwright: a gate that hangs, dies or changes files is no answer" {
  for bad in '.gates[0].run = "sleep 30" | .gates[0].seconds = 1' '.gates[0].run = "kill -9 $$"' '.gates[0].run = "echo x >made.txt"'; do
    git switch --quiet -C broken main
    rules "$bad"
    commit rules
    git switch --quiet -C on-broken
    echo new >src/app.ts
    commit work
    check --base broken
    [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    rm -f made.txt
  done
}

@test "shipwright: --only runs one gate on uncommitted work and is never the check" {
  echo new >src/app.ts
  commit work
  echo more >src/app.ts
  check --only slow
  [ "$status" -eq 0 ]
  [[ $output == *'One gate is not the check.'* ]] || false
  [[ $output != *'passed: '* ]] || false
  check --only nothing
  [ "$status" -eq 2 ]
}

@test "shipwright: each property of the design names a test that exists" {
  echo 'fn decode_undoes_encode() {}' >src/app.ts
  printf '# D\n\n## Properties\n\n- Decoding undoes encoding, for\n  any text. Test: `decode_undoes_encode`\n- Order is kept. Test: `keeps_order`\n\n## Tests\n\n- none\n' >design.md
  commit work
  check --design design.md
  [ "$status" -eq 1 ]
  [[ $output == *'test not found: keeps_order'* ]] || false
  [[ $output != *'decode_undoes_encode'* ]] || false
  printf '## Properties\n\n- None: the change only moves a file.\n' >design.md
  commit none
  check --design design.md
  [ "$status" -eq 0 ]
  echo '# D' >design.md
  commit empty
  check --design design.md
  [ "$status" -eq 1 ]
}

@test "shipwright: a merge of the target is not the work of the branch" {
  echo new >src/app.ts
  commit work
  git switch --quiet main
  echo changed >db/001.sql
  commit other
  git update-ref refs/remotes/origin/main HEAD
  git switch --quiet work
  git merge --quiet -m merge main
  check
  [ "$status" -eq 0 ]
}
