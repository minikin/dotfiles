# jj (Jujutsu) helpers for running parallel agents.
# Each agent gets its own jj workspace (also a real git worktree, so git-based
# tools keep working). Workspaces live next to the repo: <parent>/<repo>-ws/<name>

_jw_root() {
  local root
  root=$(jj workspace root --name default 2>/dev/null) || {
    if git rev-parse --git-dir >/dev/null 2>&1; then
      echo "git repo without jj — run: jj git init --colocate" >&2
    else
      echo "not in a jj repo" >&2
    fi
    return 1
  }
  echo $root
}

# jw <name> [rev] — create (or reuse) a workspace and cd into it.
# rev defaults to trunk() (e.g. origin/main), or @- if there's no remote trunk.
jw() {
  local name=${1//\//-} rev=${2:-} root dir registered
  [[ -z $name ]] && { echo "usage: jw <name> [rev]" >&2; return 1; }
  # "." and ".." would put the workspace path on <repo>-ws itself or on the repo's parent, and
  # "default" is the main checkout.
  [[ $name == . || $name == .. || $name == -* || $name == default ]] &&
    { echo "jw: not a workspace name: $name" >&2; return 1; }
  root=$(_jw_root) || return 1
  dir="${root:h}/${root:t}-ws/$name"

  if [[ -d $dir ]]; then
    _jw_is_workspace "$root" "$name" "$dir" ||
      { echo "jw: $dir exists but is not workspace $name of this repo" >&2; return 1; }
    echo "reusing $dir"
    # On reuse too, so a repo set up before the hook last changed gets the current one.
    _jw_pre_push "$root" || { echo "jw: could not install the agent pre-push hook" >&2; return 1; }
  else
    if [[ -z $rev ]]; then
      rev='trunk()'
      [[ -z $(jj -R $root --ignore-working-copy log -r 'trunk() & ~root()' --no-graph -T 'x' 2>/dev/null) ]] && rev='@-'
    fi
    # Registered but its directory is gone: forget the stale entry. Registered at a path that still
    # exists: a live workspace somewhere else, which jw must not forget.
    if registered=$(jj -R $root --ignore-working-copy workspace root --name "$name" 2>/dev/null); then
      if [[ -e $registered ]]; then
        echo "jw: workspace $name already exists at $registered, not at $dir" >&2
        return 1
      fi
      jj -R $root workspace forget "$name" || return 1
      git -C $root worktree prune   # drop git's entry for the missing directory
    fi
    # Before the workspace exists and before the setup, which runs the project's own just or mise
    # tasks. A failure here leaves nothing behind, so a retry is a fresh create with its setup.
    _jw_pre_push "$root" || { echo "jw: could not install the agent pre-push hook" >&2; return 1; }
    mkdir -p "${dir:h}"
    jj -R $root workspace add --name "$name" -r "$rev" "$dir" || return 1
    [[ -z ${JW_NO_SETUP:-} ]] && _jw_setup "$root" "$dir"
  fi
  cd "$dir"
}

# _jw_is_workspace <root> <name> <dir>: asked from inside <dir>, jj reports <dir> as the current
# workspace, as the root of workspace <name>, and <root> as the main checkout. A directory put at
# that path by hand, or a workspace of another repo, fails even when the paths jj recorded match.
_jw_is_workspace() {
  local root=$1 name=$2 dir=$3 cur named def
  cur=$(jj -R "$dir" --ignore-working-copy workspace root 2>/dev/null) &&
    named=$(jj -R "$dir" --ignore-working-copy workspace root --name "$name" 2>/dev/null) &&
    def=$(jj -R "$dir" --ignore-working-copy workspace root --name default 2>/dev/null) || return 1
  [[ ${cur:A} == ${dir:A} && ${named:A} == ${dir:A} && ${def:A} == ${root:A} ]]
}

# A pre-push hook in the repo's shared git hooks: a coding agent cannot git push from a jj
# workspace or git worktree, even from inside a script or a just recipe, where the guard-push.sh
# Claude hook cannot see the push. An agent is a process with any of these set: CLAUDECODE
# (Claude Code), CODEX_SANDBOX, CODEX_THREAD_ID or CODEX_CI (Codex), OPENCODE (opencode),
# DOTFILES_AGENT_WORKSPACE (jwc and jwx). You, and pushes from the main checkout, pass.
# jj git push never runs git hooks, so jpush and jland are not affected.
# Replaces only a hook with jw's own header, never a hook of yours or a symlink, and does nothing
# with core.hooksPath set, because
# that dir usually belongs to the project (husky, lefthook). Every workspace shares the hook, so
# a changed one is written next to it and renamed over it: a push never reads a half-written file.
_jw_pre_push() {
  local root=$1 hook tmp body
  [[ -n $(git -C $root config core.hooksPath 2>/dev/null) ]] && return 0
  hook=$(git -C $root rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  hook+=/hooks/pre-push
  if [[ -L $hook ]] || { [[ -e $hook ]] && ! _jw_pre_push_ours "$hook"; }; then
    echo "jw: $hook is your own, not adding the agent push guard to it" >&2
    return 0
  fi
  body=$(_jw_pre_push_body)
  [[ -f $hook && -x $hook && $(<$hook) == "$body" ]] && return 0
  mkdir -p ${hook:h} || return 1
  tmp=$(mktemp "${hook:h}/.pre-push.XXXXXX" 2>/dev/null) || return 1
  if ! { print -r -- "$body" > $tmp && chmod 755 $tmp && mv -f $tmp $hook; }; then
    rm -f $tmp
    return 1
  fi
}

# _jw_pre_push_ours <hook>: a regular file whose second line is the header jw writes. A hook of
# yours that only mentions jw-pre-push, or calls it, is not jw's to replace.
_jw_pre_push_ours() {
  [[ -f $1 && ! -L $1 ]] && [[ $(sed -n 2p "$1") == '# jw-pre-push, written by jw '* ]]
}

_jw_pre_push_body() {
  cat <<'EOF'
#!/bin/sh
# jw-pre-push, written by jw (zsh/jj.zsh in the dotfiles): a coding agent must not push from a jj
# workspace or git worktree, except a T3 Code thread in a plain git worktree pushing one fast-forward
# non-default feature branch. You, and pushes from the main checkout, pass.
[ -n "$CLAUDECODE$CODEX_SANDBOX$CODEX_THREAD_ID$CODEX_CI$OPENCODE$DOTFILES_AGENT_WORKSPACE$T3CODE_THREAD_ID" ] || exit 0
[ "$(git rev-parse --absolute-git-dir)" = "$(git rev-parse --path-format=absolute --git-common-dir)" ] && exit 0
if [ -n "${T3CODE_THREAD_ID:-}" ]; then
  top=$(git rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$top" ] && [ ! -e "$top/.jj" ]; then
    count=0
    bad=0
    remote=${1:-}
    live_def=""
    local_def=""
    case $remote in
      ""|-*|*/*) bad=1 ;;
      *)
        git remote get-url --push "$remote" >/dev/null 2>&1 || bad=1
        mirror=$(git config --bool --get "remote.$remote.mirror" 2>/dev/null || true)
        [ "$mirror" = true ] && bad=1
        if [ "$bad" -eq 0 ]; then
          live_def=$(git ls-remote --symref "$remote" HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\(.*\)[[:space:]]HEAD$|\1|p' | head -n 1 || true)
          local_def=$(git symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null || true)
          local_def=${local_def#"$remote/"}
          [ -n "$live_def" ] || [ -n "$local_def" ] || bad=1
        fi
        ;;
    esac
    while read -r _lref loid rref roid; do
      [ -n "${rref:-}" ] || continue
      count=$((count + 1))
      case $loid in
        *[!0]*) ;;
        *) bad=1 ;;
      esac
      case $rref in
        refs/heads/*) branch=${rref#refs/heads/} ;;
        *) bad=1; branch='' ;;
      esac
      case $branch in
        ''|HEAD|@|main|master|trunk) bad=1 ;;
      esac
      if [ -n "$live_def" ] && [ "$branch" = "$live_def" ]; then
        bad=1
      fi
      if [ -n "$local_def" ] && [ "$branch" = "$local_def" ]; then
        bad=1
      fi
      case $roid in
        *[!0]*) git merge-base --is-ancestor "$roid" "$loid" 2>/dev/null || bad=1 ;;
        *) [ -n "$roid" ] || bad=1 ;;
      esac
    done
    if [ "$count" -le 1 ] && [ "$bad" -eq 0 ]; then
      exit 0
    fi
  fi
fi
echo "blocked: agents in jj workspaces and git worktrees do not push; the user pushes from the main checkout with jpush/jland" >&2
exit 1
EOF
}

# Make a fresh workspace runnable: copy untracked local env files from the main
# checkout, then run the project's setup (just/mise task, else lockfile install).
# Skip with JW_NO_SETUP=1. Failures warn but never block.
_jw_setup() {
  local root=$1 dir=$2 f rel
  for f in $root/{.env*,mise.local.toml,.mise.local.toml}(N) \
           $root/*/{.env*,mise.local.toml}(N) $root/*/*/.env*(N); do
    [[ -f $f && $f != */node_modules/* ]] || continue
    rel=${f#$root/}
    [[ -e $dir/$rel ]] && continue            # tracked or already present
    mkdir -p "$dir/${rel:h}" && cp -n "$f" "$dir/$rel" && echo "copied $rel"
  done

  (
    cd "$dir" || exit
    _run() { echo "setup: $*"; "$@" || echo "⚠ setup step failed: $*" >&2; }
    if [[ -f justfile || -f Justfile ]] && just --summary 2>/dev/null | tr ' ' '\n' | grep -qx setup; then
      _run just setup; exit
    fi
    if [[ -f mise.toml || -f .mise.toml ]]; then
      mise tasks ls 2>/dev/null | grep -qE '^setup( |$)' && { _run mise run setup; exit; }
      _run mise install
    fi
    if   [[ -f pnpm-lock.yaml ]];           then _run pnpm install --frozen-lockfile
    elif [[ -f bun.lock || -f bun.lockb ]]; then _run bun install --frozen-lockfile
    elif [[ -f yarn.lock ]];                then _run yarn install --frozen-lockfile
    elif [[ -f package-lock.json ]];        then _run npm ci
    fi
    [[ -f uv.lock ]]      && _run uv sync
    [[ -f poetry.lock ]]  && _run poetry install
    [[ -f go.mod ]]       && _run go mod download
    [[ -f Gemfile.lock ]] && _run bundle install
    true
  )
}

# jwc <name> [rev] [claude args...] — create (or reuse) a workspace and start Claude Code in it,
# with JW_NAME=<workspace name> and DOTFILES_AGENT_WORKSPACE=1 in its environment and the
# Anthropic API-key variables removed, so it runs on the claude.ai subscription. The second
# argument is a rev unless it starts with "-" or contains whitespace: jwc x --continue,
# jwc x @- --continue, jwc x "fix the bug".
# The session is named <repo>/<name>: Claude Code shows it in the tab title and /resume,
# and claude -r <repo>/<name> finds it.
jwc() {
  local name=${1:-} rev root
  (( $# )) && shift
  [[ -n ${1:-} && $1 != -* && $1 != *[[:space:]]* ]] && { rev=$1; shift; }
  jw "$name" ${rev:+"$rev"} || return 1
  root=$(_jw_root) || return 1
  # The assignments go before env so the launch keeps the exact prefix the agy guard expects.
  JW_NAME=${PWD:t} DOTFILES_AGENT_WORKSPACE=1 \
    env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN claude -n "${root:t}/${PWD:t}" "$@"
}

# jwx <name> [rev] [codex args...] — jwc for Codex: create (or reuse) a workspace and start Codex
# in it with the profile ~/.codex/<repo>.config.toml (codex -p <repo>), JW_NAME,
# DOTFILES_AGENT_WORKSPACE=1, and the OpenAI API-key variables and CODEX_HOME removed, so it runs
# on the ChatGPT subscription. <repo> is the main checkout's directory name. Without that profile,
# or when codex/check-profile.sh finds it is not workspace-write with this checkout's .jj and .git
# as writable roots (an untouched template, another checkout of the same name), it stops before
# creating anything: Codex's default sandbox cannot write the main checkout's .jj and .git, so a
# writer in a workspace could not commit. Same rev rule as jwc.
# Codex keeps the git dir a worktree's .git file points to read-only even inside a writable root,
# unless that exact dir is named, so jwx adds the workspace's own .git/worktrees/<name> with
# --add-dir. Without it jj commit fails with "Failed to reset Git HEAD state".
jwx() {
  local name=${1:-} rev root profile reasons gitdir='' common='' main='' back=''
  local -a nogit
  (( $# )) && shift
  [[ -n ${1:-} && $1 != -* && $1 != *[[:space:]]* ]] && { rev=$1; shift; }
  [[ -z $name ]] && { echo "usage: jwx <name> [rev] [codex args...]" >&2; return 1; }
  root=$(_jw_root) || return 1
  profile=$HOME/.codex/${root:t}.config.toml
  if [[ ! -f $profile ]]; then
    echo "jwx: no ~/.codex/${root:t}.config.toml, so Codex could not write ${root:t}'s .jj and .git from a workspace" >&2
    echo "jwx: copy codex/repo-profile.example.toml from the dotfiles there and set its paths" >&2
    return 1
  fi
  if ! reasons=$("$_jw_codex_check" "$profile" "$root" 2>&1); then
    print -rl -- "jwx: ~/.codex/${root:t}.config.toml cannot start a writer here:" "${(@f)reasons}" >&2
    return 1
  fi
  jw "$name" ${rev:+"$rev"} || return 1
  # The workspace's own git dir: a worktree of this checkout's git dir whose gitdir file points
  # back at this workspace's .git. Asked without GIT_DIR and the like, which would point git, and
  # so --add-dir, at another worktree's index and HEAD.
  nogit=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git)
  gitdir=$($nogit -C "$PWD" rev-parse --absolute-git-dir 2>/dev/null) &&
    common=$($nogit -C "$PWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
    main=$($nogit -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
    [[ $gitdir != "$common" && ${common:A} == ${main:A} && -f $gitdir/gitdir ]] &&
    back=$(<$gitdir/gitdir)
  # git writes the backlink relative to the git dir when worktrees use relative paths.
  [[ -n $back && $back != /* ]] && back=$gitdir/$back
  if [[ -z $back || ${back:A} != ${PWD:A}/.git ]]; then
    echo "jwx: cannot find this workspace's own git dir in $root, not starting Codex" >&2
    return 1
  fi
  JW_NAME=${PWD:t} DOTFILES_AGENT_WORKSPACE=1 \
    env -u OPENAI_API_KEY -u CODEX_API_KEY -u CODEX_HOME codex -p "${root:t}" --add-dir "$gitdir" "$@"
}

# jreview [--codex] [--model <model>] [--] [name] [focus...] — a second agent reviews a
# workspace's trunk()..@ read-only. Default: claude -p --model fable in that workspace, allowed to
# read files and run only jj diff, log and show. --codex: codex exec -s read-only instead, a review
# from the other model family. --model picks the model for either. Options come before the name,
# because jdone passes the name first. fzf pick without a name, default left out. Extra
# arguments are appended to the prompt. Prints the reviewer's final message on stdout.
jreview() {
  local root w d name prompt model='' codex=0 diff
  local -a mflag
  local -A dirs
  while (( $# )); do
    case $1 in
      --codex) codex=1; shift ;;
      --model)
        [[ -n ${2:-} && $2 != -* ]] || { echo "jreview: --model needs a model name" >&2; return 2; }
        model=$2; shift 2 ;;
      --model=?*) model=${1#--model=}; shift ;;
      --) shift; break ;;
      -*) echo "usage: jreview [--codex] [--model <model>] [--] [name] [focus...]" >&2; return 2 ;;
      *) break ;;
    esac
  done
  root=$(_jw_root) || return 1
  for w d in ${(@ps:\t:)${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\t" ++ self.root() ++ "\n"')"}}; do
    dirs[$w]=$d
  done
  name=${1:-}
  (( $# )) && shift
  if [[ -z $name ]]; then
    name=$(print -rl -- ${(k)dirs} | grep -vx default | fzf --prompt="review> ") || return 1
  fi
  name=${name//\//-}
  d=${dirs[$name]:-}
  [[ -n $d && -d $d ]] || { echo "jreview: no workspace named $name" >&2; return 1; }
  # Without --ignore-working-copy on purpose: edits the agent has not snapshotted yet count.
  [[ -n $(jj -R "$d" diff -r 'trunk()..@' --name-only 2>/dev/null) ]] ||
    { echo "jreview: $name has no changes since trunk(), nothing to review" >&2; return 1; }
  # Both reviewers print nothing on stdout until the review is done.
  echo "jreview: reviewing $name, this takes a minute or two..." >&2
  diff="jj diff --git -r 'trunk()..@'"
  # Codex's read-only sandbox cannot let jj snapshot. The check above has just snapshotted.
  (( codex )) && diff="jj --ignore-working-copy diff --git -r 'trunk()..@'"
  prompt="Review the change in this jj workspace. Run $diff and read the code it touches. \
List the problems you find by severity (blocking, should fix, nit), each with file:line and the reason. \
Do not edit any file. End with exactly one last line: VERDICT: BLOCK if any problem is blocking, else VERDICT: PASS."
  (( $# )) && prompt+=" Focus: $*"
  if (( codex )); then
    [[ -n $model ]] && mflag=(-m "$model")
    # codex exec prints only its final message on stdout, progress goes to stderr.
    (cd "$d" && env -u OPENAI_API_KEY -u CODEX_API_KEY -u CODEX_HOME \
      codex exec -s read-only --ephemeral $mflag "$prompt")
  else
    # The prompt goes before the tool lists: --allowedTools takes several values and would eat it.
    (cd "$d" && env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN claude -p "$prompt" \
      --model "${model:-fable}" \
      --allowedTools 'Read,Grep,Glob,Bash(jj diff *),Bash(jj log *),Bash(jj show *)' \
      --disallowedTools 'Edit,Write,NotebookEdit')
  fi
}

# jdone [focus...]: the gate before jpush, run in an agent's workspace. Runs the project's check
# (just check, else mise run check), then jreview on this workspace, and pushes with jpush only
# when the check passes and the review's last line is exactly VERDICT: PASS. Focus words go to jreview as
# focus, never as options: jdone always runs the default Claude review.
jdone() {
  local where out rc
  local -a w review
  where=$("$_jw_where_sh" 2>/dev/null) && w=("${(@f)where}")
  [[ -n ${w[2]:-} && ${w[5]:-} == jj ]] || { echo "jdone: run it in an agent's jj workspace" >&2; return 1; }
  (
    cd "$w[3]" || exit 1
    if [[ -f justfile || -f Justfile ]] && just --summary 2>/dev/null | tr ' ' '\n' | grep -qx check; then
      echo "jdone: just check" >&2; just check
    elif mise tasks ls 2>/dev/null | grep -qE '^check( |$)'; then
      echo "jdone: mise run check" >&2; mise run check
    else
      echo "jdone: no just or mise check task, skipping the check" >&2
    fi
  ) || { echo "jdone: the check failed, not pushing" >&2; return 1; }
  out=$(jreview -- "$w[2]" "$@")
  rc=$?
  print -r -- "$out"
  # An array, not ${${(f)out}[-1]}: a one-line review would collapse to a string and [-1]
  # would pick its last character.
  review=("${(@f)out}")
  # The whole line: "VERDICT: BLOCK (previous VERDICT: PASS withdrawn)" must not pass.
  if (( rc )) || [[ ${review[-1]} != 'VERDICT: PASS' ]]; then
    echo "jdone: the review did not pass, not pushing" >&2
    return 1
  fi
  jpush
}

# jwl — list workspaces
jwl() { jj workspace list; }

# jws — fuzzy-switch to a workspace
jws() {
  local root dir
  local -a names roots
  root=$(_jw_root) || return 1
  names=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\n"')"})
  roots=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'self.root() ++ "\n"')"})
  dir=$(_jw_colour_names ${root:t} 1 $names | paste - <(print -rl -- $roots) |
    fzf --ansi --prompt="workspace> " --with-nth=1 --delimiter='\t' --preview 'jj -R {2} --ignore-working-copy log -r "trunk()::@" --color always' |
    cut -f2)
  [[ -n $dir ]] && cd "$dir"
}

# _jw_colour_names <repo> <colour> <name>...: each name in its where.sh colour, one per line,
# so jwst and jws match the tab tint and the status line. default stays plain. Colour only
# when <colour> is 1, and never with NO_COLOR. The caller decides: this runs inside $(...),
# where stdout is never the terminal.
_jw_colour_names() {
  local repo=$1 colour=$2 i
  shift 2
  local -a colours
  if [[ -z ${NO_COLOR:-} && $colour == 1 ]]; then
    colours=(${(f)"$("$_jw_where_sh" --colour ${repo}/${^@})"})
  fi
  for (( i = 1; i <= $#; i++ )); do
    if [[ ${@[i]} != default && -n ${colours[i]:-} ]]; then
      print -r -- $'\e[1;3'"${colours[i]}m${@[i]}"$'\e[0m'
    else
      print -r -- "${@[i]}"
    fi
  done
}

# jwst — one row per workspace: latest work, commits behind trunk, pushed, conflicts.
# Queries only the root with --ignore-working-copy: touching a workspace would snapshot it.
jwst() {
  local root w work change desc pushed conflicts behind width=9 i colour=0
  local -a names shown rows
  [[ -t 1 || ${CLICOLOR_FORCE:-} == 1 ]] && colour=1
  root=$(_jw_root) || return 1
  names=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\n"')"})
  for w in $names; do (( ${#w} > width )) && width=${#w}; done
  shown=(${(f)"$(_jw_colour_names ${root:t} $colour $names)"})
  for (( i = 1; i <= $#names; i++ )); do
    w=$names[i]
    work=$(jj -R $root --ignore-working-copy log --no-graph -r "heads(::\"$w\"@ & mutable() & ~empty())" \
      -T 'change_id.short(8) ++ "\t" ++ coalesce(description.first_line(), "(no description)") ++ "\t" ++ if(remote_bookmarks.any(|b| b.name() == "'$w'" && b.remote() == "origin"), "yes", "no")' 2>/dev/null)
    if [[ -n $work ]]; then
      change=${work%%$'\t'*} desc=${${work#*$'\t'}%$'\t'*} pushed=${work##*$'\t'}
    else
      change=- desc='(no changes)' pushed=no
    fi
    conflicts=no
    [[ -n $(jj -R $root --ignore-working-copy log --no-graph -r "trunk()..\"$w\"@ & conflicts()" -T '"x"' 2>/dev/null) ]] && conflicts=yes
    behind=$(jj -R $root --ignore-working-copy log --no-graph -r "::trunk() & ~::\"$w\"@" -T '"x"' 2>/dev/null)
    # Padded by the plain name's length: escape codes would count towards a %-*s width.
    rows+=("$(printf "%s%*s  %-8s  %6s  %-6s  %-9s  %s" "$shown[i]" $(( width - ${#w} )) "" "$change" "${#behind}" "$pushed" "$conflicts" "$desc")")
  done
  printf "%-${width}s  %-8s  %6s  %-6s  %-9s  %s\n" WORKSPACE CHANGE BEHIND PUSHED CONFLICTS DESCRIPTION
  print -rl -- $rows
}

# Names of the workspaces whose working-copy commit is in a revset, default left out.
_jw_wc_names() {
  jj -R $1 --ignore-working-copy log --no-graph -r "$2" \
    -T 'self.working_copies().map(|w| w.name()).join("\n") ++ "\n"' 2>/dev/null | grep -vx -e default -e ''
}

# Rows of four fields (workspace, state, command, note), printed in aligned columns.
_jw_rows() {
  local -a f=("$@")
  local i w1=0 w2=0 w3=0
  for (( i = 1; i <= $#f; i += 4 )); do
    (( ${#f[i]} > w1 )) && w1=${#f[i]}
    (( ${#f[i+1]} > w2 )) && w2=${#f[i+1]}
    (( ${#f[i+2]} > w3 )) && w3=${#f[i+2]}
  done
  for (( i = 1; i <= $#f; i += 4 )); do
    printf "%-*s  %-*s  %-*s  # %s\n" $w1 "${f[i]}" $w2 "${f[i+1]}" $w3 "${f[i+2]}" "${f[i+3]}"
  done
}

# jnext — what to do next: one row per agent workspace that needs you, most urgent first,
# then jwst. Same rule as jwst: only --ignore-working-copy queries, only from the root.
jnext() {
  local root w work
  local -a names behind conflicted r1 r2 r3 r4 start
  root=$(jj --ignore-working-copy workspace root --name default 2>/dev/null) || {
    if git rev-parse --git-dir >/dev/null 2>&1; then
      _jw_rows - "git only" "jj git init --colocate" "then jw and jwc work here"
      return 0
    fi
    echo "jnext: not in a jj or git repo" >&2
    return 1
  }
  names=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\n"' 2>/dev/null | grep -vx default)"})
  behind=(${(f)"$(_jw_wc_names $root 'working_copies() ~ trunk()::')"})
  conflicted=(${(f)"$(_jw_wc_names $root 'working_copies() & (conflicts() & (trunk()..working_copies()))::')"})
  for w in $names; do
    if (( ${conflicted[(Ie)$w]} )); then
      r1+=("$w" conflicts jws "jj st there, or tell its agent"); continue
    fi
    work=$(jj -R $root --ignore-working-copy log --no-graph -r "heads(::\"$w\"@ & mutable() & ~empty())" \
      -T 'if(description, "described", "undescribed") ++ if(remote_bookmarks.any(|b| b.name() == "'$w'" && b.remote() == "origin"), " pushed", "") ++ "\n"' 2>/dev/null)
    work=${work%%$'\n'*}
    if [[ -z $work ]]; then
      r4+=("$w" "no work" "jwrm $w" "merged or abandoned")
    elif (( ${behind[(Ie)$w]} )); then
      r2+=("$w" "behind trunk" "jsync $w" "rebase it onto trunk")
    elif [[ $work == described ]]; then
      r3+=("$w" "not pushed" jpush "from its workspace, jws to get there")
    fi
  done
  (( ${#names} )) || start=(- "no agents" "jwc feat/<name> --permission-mode plan" "or Ctrl-G, start")
  _jw_rows $r1 $r2 $r3 $r4 $start all status jwst "full table"
}

# _jw_hint [root] — the one-line summary shown on entering a repo. It runs on cd, so it
# makes the same number of jj calls however many agents there are. Silent without agents.
_jw_hint() {
  local root=${1:-} n behind conflicts
  local -a names
  [[ -n $root ]] || root=$(jj --ignore-working-copy workspace root --name default 2>/dev/null) || return 0
  names=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\n"' 2>/dev/null | grep -vx default)"})
  n=${#names}
  (( n )) || return 0
  behind=${#${(f)"$(_jw_wc_names $root 'working_copies() ~ trunk()::')"}}
  conflicts=$(_jw_wc_names $root 'working_copies() & (conflicts() & (trunk()..working_copies()))::')
  print -r -- "${root:t}: $n agent${${n:#1}:+s}${${behind:#0}:+ · $behind behind trunk}${conflicts:+ · conflicts} · jnext"
}

# jsync [name...] — rebase workspaces onto the latest trunk (fzf multi-pick if no args,
# default included). Per workspace: snapshot its unsaved edits, rebase, update it at once,
# so an agent never sees a stale working copy for longer than one rebase.
jsync() {
  local root w d out rc=0
  local -a names
  local -A dirs
  root=$(_jw_root) || return 1
  for w d in ${(@ps:\t:)${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\t" ++ self.root() ++ "\n"')"}}; do
    dirs[$w]=$d
  done
  if (( $# )); then
    names=(${@//\//-})
  else
    names=(${(f)"$(print -rl -- ${(k)dirs} | fzf -m --prompt="sync> ")"})
  fi
  (( ${#names} )) || return 1
  if [[ -n $(jj -R $root --ignore-working-copy git remote list 2>/dev/null) ]]; then
    jj -R $root git fetch --quiet || echo "jsync: fetch failed, using the trunk already fetched" >&2
  fi
  for w in $names; do
    d=${dirs[$w]:-}
    if [[ -z $d || ! -d $d ]]; then
      echo "$w: no such workspace directory, run: jw $w" >&2; rc=1; continue
    fi
    if [[ -z $(jj -R $root --ignore-working-copy log --no-graph -r "::trunk() & ~::\"$w\"@" -T '"x"' 2>/dev/null) ]]; then
      if [[ -n $(jj -R $root --ignore-working-copy log --no-graph -r "trunk()..\"$w\"@ & conflicts()" -T '"x"' 2>/dev/null) ]]; then
        echo "$w: up to date, conflicts left for the agent"
      else
        echo "$w: up to date"
      fi
      continue
    fi
    # update-stale first: a workspace left stale by an earlier rebase cannot snapshot
    out=$(jj -R $d workspace update-stale 2>&1 && jj -R $d status 2>&1 >/dev/null \
      && jj -R $root rebase --quiet -b "\"$w\"@" -d 'trunk()' 2>&1 && jj -R $d workspace update-stale 2>&1) || {
      echo "$w: rebase failed" >&2; print -r -- "$out" >&2; rc=1; continue
    }
    if [[ -n $(jj -R $root --ignore-working-copy log --no-graph -r "trunk()..\"$w\"@ & conflicts()" -T '"x"' 2>/dev/null) ]]; then
      echo "$w: conflicts, left for the agent"
    else
      echo "$w: rebased onto trunk"
    fi
  done
  return $rc
}

# jwrm [name...] — remove workspaces (fzf multi-pick if no args).
# jj snapshots the working copy first, so the agent's changes stay in the repo.
# Only ignored files (node_modules, .env, build output) are lost.
# jwrm --merged: remove every workspace with no work left (merged or abandoned, the "no work"
# rows of jnext), but never one a process still has as its directory, such as a running agent
# that has not edited anything yet.
jwrm() {
  local root names
  root=$(_jw_root) || return 1
  if [[ ${1:-} == --merged ]]; then
    _jw_leave_ws $root
    names=(${(f)"$(_jw_merged $root)"})
    (( ${#names} )) || { echo "jwrm: no finished workspaces"; return 0; }
  elif (( $# )); then
    names=(${@//\//-})
  else
    names=(${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\n"' | grep -vx default | fzf -m --prompt="remove> ")"})
  fi
  (( ${#names} )) || return 1
  _jw_leave_ws $root
  jj -R $root workspace remove $names
}

# _jw_leave_ws <root>: cd to the main checkout when inside one of its workspaces.
# jj reports the physical path, $PWD may be logical (symlinks, /tmp -> /private/tmp).
_jw_leave_ws() {
  [[ ${PWD:A} != ${1:A} && ${PWD:A} == "${1:A:h}/${1:A:t}-ws/"* ]] && cd $1
  return 0
}

# Names of the workspaces with no work and no process inside, default left out. Unlike jnext
# this snapshots each one (no --ignore-working-copy): edits an agent has not snapshotted yet
# are work. A workspace jj cannot read, such as a stale one, counts as busy.
_jw_merged() {
  local root=$1 w d p busy out
  local -a cwds
  # This shell is left out: jwrm has already moved it to the main checkout.
  cwds=(${(f)"$(lsof -d cwd -Fpn 2>/dev/null | awk -v me=$$ '/^p/ { p = substr($0, 2) } /^n/ && p != me { print substr($0, 2) }')"})
  for w d in ${(@ps:\t:)${(f)"$(jj -R $root --ignore-working-copy workspace list -T 'name ++ "\t" ++ self.root() ++ "\n"')"}}; do
    [[ $w == default || ! -d $d ]] && continue
    busy=0
    for p in $cwds; do [[ $p == ${d:A} || $p == ${d:A}/* ]] && { busy=1; break; }; done
    if (( busy )); then echo "jwrm: $w is in use, skipped" >&2; continue; fi
    out=$(jj -R $d log --no-graph -r 'heads(::@ & mutable() & ~empty())' -T '"x"' 2>/dev/null) || continue
    [[ -z $out ]] && print -r -- $w
  done
}

# jland [rev]: move the trunk bookmark (main) to rev, default work(), and push it. For repos
# without pull requests. jj refuses to move the bookmark backwards.
jland() {
  local rev=${1:-'work()'} trunk
  jj --ignore-working-copy root >/dev/null 2>&1 || { echo "jland: not in a jj repo" >&2; return 1; }
  trunk=$(jj log --ignore-working-copy -r 'trunk()' --no-graph -T 'remote_bookmarks.map(|b| b.name()).join("\n")' 2>/dev/null | head -1)
  trunk=${trunk:-main}
  # Checked first: jj git push refuses it anyway, but only after the bookmark has moved.
  if [[ -z $(jj log -r "$rev" --no-graph -T 'description' 2>/dev/null) ]]; then
    echo "jland: $rev has no description, run: jj describe -r '$rev' -m \"...\"" >&2
    return 1
  fi
  jj bookmark set "$trunk" -r "$rev" && jj git push -b "$trunk"
}

# jpush [bookmark] — push your latest work as a bookmark (default: workspace name).
# Creates the bookmark on first push, moves it forward on later pushes.
jpush() {
  local name=${1:-} trunk
  [[ -z $name ]] && name=$(jj log -r @ --no-graph -T 'self.working_copies().map(|w| w.name()).join(",")')
  # Several workspaces on @ give "a,b": there is no single default name
  [[ -z $name || $name == default || ( -z ${1:-} && $name == *,* ) ]] && { echo "usage: jpush <bookmark>" >&2; return 1; }
  # Never push agent work onto trunk (e.g. a workspace named "main") or an immutable bookmark
  trunk=$(jj log -r 'trunk()' --no-graph -T 'remote_bookmarks.map(|b| b.name()).join("\n")' 2>/dev/null)
  if print -r -- "$trunk" | grep -qx -- "$name" ||
     [[ -n $(jj log -r "present(bookmarks(exact:\"$name\")) & immutable()" --no-graph -T 'x' 2>/dev/null) ]]; then
    echo "jpush: refusing to push to trunk/immutable bookmark '$name' — pass another name: jpush <bookmark>" >&2
    return 1
  fi
  if [[ -n $(jj bookmark list -T 'name ++ "\n"' "exact:$name" 2>/dev/null) ]]; then
    jj bookmark set "$name" -r 'work()' && jj git push -b "$name"
  else
    jj git push --named "$name=work()"
  fi
}

# Tab title and tint: the title is <repo>/<workspace> (the repo in the main checkout, ~/dir
# outside a repo), with the running command appended. A workspace or git worktree also gets a
# background tint in its where.sh colour, the same colour as its Claude Code status line, and
# JW_WHERE=<repo>/<workspace> for the starship prompt.
# A terminal that writes its own title overwrites this, so turn that off. JW_TINT=0: no tint.
# chpwd only computes: zsh runs it in $(...) and ( ... ) too, where output would be captured,
# and a cd inside a redirected function would lose it. precmd writes to the terminal.
_jw_where_sh=${${(%):-%x}:A:h:h}/claude/where.sh
_jw_codex_check=${_jw_where_sh:h:h}/codex/check-profile.sh
typeset -ga _jw_tint_dark=('#382b3d' '#2e363c' '#38363d' '#2b3046' '#383244' '#2c3642')
typeset -ga _jw_tint_light=('#ecdae2' '#dee9e1' '#ede7df' '#dae3f5' '#eee5f1' '#d9e8ec')
# "unknown", so the first prompt always sets or clears the tint: reload runs exec zsh, which
# skips zshexit and leaves the old shell's tint on screen.
typeset -g _jw_title='' _jw_colour='' _jw_tint_shown=unknown

# where.sh forks bash and jj or git, so outside any repo (no .jj or .git above $PWD, no GIT_DIR)
# the hook skips it. That keeps a new tab in ~ and a cd around ~ fast.
_jw_in_repo() {
  [[ -n ${GIT_DIR:-} ]] && return 0
  local d=${PWD:-}
  # zsh can set PWD to . when the current directory cannot be resolved.
  [[ $d == /* ]] || return 1
  while true; do
    [[ -e $d/.jj || -e $d/.git ]] && return 0
    [[ $d == / ]] && return 1
    d=${d:h}
  done
}

_jw_where_chpwd() {
  (( ZSH_SUBSHELL )) && return 0
  local where
  local -a w
  _jw_title='' _jw_colour=''
  unset JW_WHERE
  if _jw_in_repo && where=$("$_jw_where_sh" 2>/dev/null); then
    w=("${(@f)where}")
    _jw_title=$w[1]${w[2]:+/$w[2]}
    _jw_colour=$w[4]
    [[ -n $w[2] ]] && typeset -gx JW_WHERE=$_jw_title
  fi
  if [[ -n ${w[2]:-} && ${w[5]:-} == jj ]]; then _jw_slot_env $w[3]; else _jw_slot_env; fi
  return 0
}

# _jw_slot <workspace root>: the workspace's slot, 1 for the first agent workspace, then the
# lowest number no other workspace of the repo holds. Kept in <root>/.jj/jw-slot, which jj
# never snapshots, so it stays put while other workspaces come and go.
_jw_slot() {
  local dir=$1 d n=1
  local -a used
  [[ -d $dir/.jj ]] || return 1
  [[ -s $dir/.jj/jw-slot ]] && { print -r -- "$(<$dir/.jj/jw-slot)"; return 0; }
  for d in ${(f)"$(jj -R $dir --ignore-working-copy workspace list -T 'self.root() ++ "\n"' 2>/dev/null)"}; do
    [[ -s $d/.jj/jw-slot ]] && used+=("$(<$d/.jj/jw-slot)")
  done
  while (( ${used[(Ie)$n]} )); do (( n++ )); done
  print -r -- $n > $dir/.jj/jw-slot && print -r -- $n
}

# _jw_slot_env [workspace root]: in a jj workspace, export JW_SLOT, JW_PORT_BASE and PORT, so
# agents running dev servers side by side do not collide. Anywhere else, drop them again and
# give back a PORT you had set yourself.
typeset -gi _jw_slot_on=0 _jw_port_had=0
typeset -g _jw_port_keep=''
_jw_slot_env() {
  local slot
  if [[ -n ${1:-} ]] && slot=$(_jw_slot $1); then
    (( _jw_slot_on )) || _jw_port_had=${+PORT} _jw_port_keep=${PORT-}
    typeset -gx JW_SLOT=$slot JW_PORT_BASE=$(( 10000 + slot * 100 ))
    typeset -gx PORT=$JW_PORT_BASE
    _jw_slot_on=1
  elif (( _jw_slot_on )); then
    unset JW_SLOT JW_PORT_BASE
    if (( _jw_port_had )); then typeset -gx PORT=$_jw_port_keep; else unset PORT; fi
    _jw_slot_on=0
  fi
  return 0
}

_jw_title_set() { print -rn -- $'\e]2;'"${1//[[:cntrl:]]/ }"$'\a'; }

_jw_title_precmd() {
  local want=$_jw_colour
  [[ ${JW_TINT:-1} == 0 ]] && want=''
  _jw_title_set "${_jw_title:-${(%):-%~}}"
  [[ $want == "$_jw_tint_shown" ]] && return 0
  if [[ -n $want ]]; then
    # Assumes the terminal follows the macOS appearance, so the tint matches its light or
    # dark theme. Without `defaults` (Linux, often reached over ssh from a Mac) there is no
    # appearance to ask, so assume dark.
    if (( ! $+commands[defaults] )) || [[ $(defaults read -g AppleInterfaceStyle 2>/dev/null) == Dark ]]; then
      print -rn -- $'\e]11;'"$_jw_tint_dark[want]"$'\a'
    else
      print -rn -- $'\e]11;'"$_jw_tint_light[want]"$'\a'
    fi
  else
    print -rn -- $'\e]111\a'
  fi
  _jw_tint_shown=$want
}

_jw_title_preexec() { _jw_title_set "${_jw_title:-${(%):-%~}} · ${${1//[[:cntrl:]]/ }[1,40]}"; }
_jw_tint_zshexit() { [[ -n $_jw_tint_shown && $_jw_tint_shown != unknown ]] && print -rn -- $'\e]111\a'; return 0; }

if [[ -o interactive && -z ${CLAUDECODE:-} ]]; then
  autoload -Uz add-zsh-hook
  add-zsh-hook chpwd _jw_where_chpwd
  add-zsh-hook precmd _jw_title_precmd
  add-zsh-hook preexec _jw_title_preexec
  add-zsh-hook zshexit _jw_tint_zshexit
  _jw_where_chpwd
fi

# Repo-entry hint: entering a main checkout (where .jj/repo is a directory, in a workspace
# it is a file) prints _jw_hint once per repo per shell. Off in Claude Code and with JW_HINT=0.
_jw_hint_chpwd() {
  [[ -d $PWD/.jj/repo ]] || return 0
  (( ${+_jw_hinted[${PWD:A}]} )) && return 0
  _jw_hinted[${PWD:A}]=1
  _jw_hint $PWD
}

if [[ -o interactive && -z ${CLAUDECODE:-} && ${JW_HINT:-1} != 0 ]]; then
  typeset -gA _jw_hinted
  autoload -Uz add-zsh-hook
  add-zsh-hook chpwd _jw_hint_chpwd
  _jw_hint_chpwd
fi
