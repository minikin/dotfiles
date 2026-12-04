#!/bin/bash
set -o pipefail

block() { printf 'Shipwright: %s\n' "$*" >&2; exit 2; }

library=${BASH_SOURCE[0]%/*}/common.sh
[[ -f $library ]] || library=$HOME/.config/dotfiles/shipwright-common.sh
# shellcheck source=agents/shipwright/hooks/common.sh
. "$library" || exit 0

file_paths() {
  jq -j --arg tool "$tool" '
    .tool_input |
    if $tool == "apply_patch" then
      (.command // "" | split("\n")[] |
        capture("^\\*\\*\\* (?:Add File|Update File|Delete File|Move to): (?<path>.+)$").path)
    else .file_path // .notebook_path // empty end
    | strings | select(length > 0) | ., "\u0000"
  ' <<<"$input"
}

protect_path() {
  local path=$1
  [[ $path != "$sw_config_name" ]] || return 0
  if sw_protected never_edit "$path"; then block "$path matches protected.never_edit"; fi
  if sw_protected owner_approval "$path"; then block "$path needs an edit by the owner (protected.owner_approval)"; fi
  if sw_protected append_only "$path" &&
    { [[ -e $root/$path || -L $root/$path ]] || git -C "$root" cat-file -e "HEAD:$path" 2>/dev/null; }; then
    block "$path already exists (protected.append_only)"
  fi
}

format_path() {
  local path=$1 stack paths command prefix quoted expanded
  [[ $path != "$sw_config_name" && -f $root/$path && $(sw_trust_status) == trusted ]] || return 0
  while IFS= read -r stack; do
    paths=$(jq -c --arg s "$stack" '.stacks[$s].paths // ["*"]' <<<"$config")
    sw_matches "$path" "$paths" || continue
    command=$(jq -r --arg s "$stack" '.stacks[$s].format // ""' <<<"$config")
    [[ -n $command ]] || continue
    printf -v quoted '%q' "$path"
    expanded=''
    while [[ $command == *'{file}'* ]]; do
      prefix=${command%%\{file\}*}
      expanded=$expanded$prefix$quoted
      command=${command#*\{file\}}
    done
    (cd -- "$root" && /bin/bash -c "$expanded$command" </dev/null >&2) || true
  done < <(jq -r '.stacks // {} | keys[]' <<<"$config")
}

handle_path() {
  local absolute=$1 parent root git_dir trust_path
  if [[ $event == PreToolUse ]]; then
    trust_path=$(sw_resolve_path "$sw_trusted_dir" "$cwd") || return 0
    if [[ $absolute == "$trust_path" || $absolute == "$trust_path/"* ||
          $absolute == "$sw_trusted_dir" || $absolute == "$sw_trusted_dir/"* ]]; then
      block 'edits to Shipwright owner trust and approvals are blocked'
    fi
  fi
  parent=$(sw_existing_parent "$absolute") || return 0
  git_dir=$(git -C "$parent" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  if [[ $event == PreToolUse && ( $absolute == "$git_dir/shipwright" || $absolute == "$git_dir/shipwright/"* ) ]]; then
    block 'edits to Shipwright task state are blocked'
  fi
  root=$(git -C "$parent" rev-parse --show-toplevel 2>/dev/null) || return 0
  [[ $absolute == "$root/"* ]] && sw_read_config || return 0
  if [[ $event == PreToolUse ]]; then
    protect_path "${absolute#"$root/"}"
  else
    format_path "${absolute#"$root/"}"
  fi
}

handle_files() {
  local raw absolute lexical
  while IFS= read -r -d '' raw; do
    if [[ $event == PreToolUse ]]; then
      lexical=$(sw_resolve_path "$raw" "$cwd" lexical) || continue
      handle_path "$lexical"
    fi
    absolute=$(sw_resolve_path "$raw" "$cwd") || continue
    [[ $event == PreToolUse && $absolute == "$lexical" ]] || handle_path "$absolute"
  done < <(file_paths)
}

# Inspect literal command fragments. Shell expansion is deliberately left to
# the client. The final range check also covers commits made through scripts.
shell_words() {
  jq -ncj --arg cmd "$1" '
    def piece: "\\$?\u0027[^\u0027]*\u0027|\"(?:[^\"\\\\]|\\\\.)*\"|\\\\[^\n]|[^\\s;&|()<>\u0022\u0027\\\\]+";
    $cmd | scan("(?:" + piece + ")+|[;&|()<>\n]") |
    if test("^[;&|()<>\n]$") then "\u0000"
    else
      ([scan(piece) |
        if startswith("$\u0027") then .[2:-1] | gsub("\\\\n"; "\n")
        elif startswith("\u0027") or startswith("\"") then .[1:-1]
        elif startswith("\\") then .[1:]
        else . end] | join("")) + "\u0000"
    end
  '
}

early_diff() {
  local kind=$1 where=$2 scope=$3
  shift 3
  local path lines reason complete=false stack patterns command gates threshold base git_dir generation
  local -a touched
  touched=()
  sw_rules=$(jq -c '.forbidden_added_patterns[]?' <<<"$config") || block 'invalid forbidden_added_patterns'
  while IFS= read -r -d '' path; do
    if [[ -z $path ]]; then complete=true; break; fi
    touched[${#touched[@]}]=$path
    [[ -n $sw_rules ]] || continue
    if [[ $kind == jj && -f $root/$path && ! -L $root/$path ]] &&
      ! git -C "$root" --literal-pathspecs ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
      lines=$(jq -Rcs 'if contains("\u0000") or . == "" then []
        else rtrimstr("\n") | split("\n") | if . == [] then [""] else . end end' "$root/$path") ||
        block "cannot read added file: $path"
    else
      lines=$(git -C "$root" --literal-pathspecs diff "$scope" --no-ext-diff --no-textconv \
        --no-renames --no-relative --color=never --unified=0 -- "$path" | sw_added_lines) ||
        block "cannot read additions for $path"
    fi
    reason=$(sw_forbidden "$path" "$lines") || block "${reason:-cannot check forbidden additions in $path}"
  done < <(
    git -C "$where" diff "$scope" --name-only --no-renames --no-relative -z -- "$@" || exit 1
    if [[ $kind == jj ]]; then git -C "$root" ls-files --others --exclude-standard -z || exit 1; fi
    printf '\0'
  )
  "$complete" || block 'cannot list changed paths'
  (( ${#touched[@]} )) || return 0
  [[ $(sw_trust_status) == trusted ]] || return 0

  base=$(git -C "$root" rev-parse --verify HEAD 2>/dev/null) || base=''
  git_dir=$(git -C "$root" rev-parse --absolute-git-dir) || return 0
  if [[ -f $git_dir/shipwright/active ]] &&
    IFS= read -r generation <"$git_dir/shipwright/active" &&
    [[ $generation == task.* && $generation != */* ]]; then
    base=$(jq -er '.base | strings' "$git_dir/shipwright/$generation/task.json") ||
      block 'cannot read active task base'
  fi
  while IFS= read -r stack; do
    patterns=$(jq -c --arg s "$stack" '.stacks[$s].paths // ["*"]' <<<"$config")
    for path in "${touched[@]}"; do
      sw_matches "$path" "$patterns" || continue
      gates=$(jq -c --arg s "$stack" '.stacks[$s].fast_gates // []' <<<"$config") || block "invalid fast_gates for $stack"
      threshold=$(jq -r --arg s "$stack" '.stacks[$s].crap_threshold // 15' <<<"$config") || block "invalid threshold for $stack"
      while IFS= read -r -d '' command; do
        (cd -- "$root" && SHIPWRIGHT_BASE=$base SHIPWRIGHT_ROOT=$root SHIPWRIGHT_STACK=$stack \
          SHIPWRIGHT_CRAP_THRESHOLD=$threshold /bin/bash -c "$command" </dev/null >&2) ||
          block "$stack fast gate failed: $command"
      done < <(jq -j '.[] | ., "\u0000"' <<<"$gates")
      break
    done
  done < <(jq -r '.stacks // {} | keys[]' <<<"$config")
}

command_options() {
  local scope=--cached has_message=false check_file msg arg opts flag
  local -a files messages paths
  files=() messages=() paths=()
  while (( $# )); do
    arg=$1; shift
    case $arg in
      --) paths=("$@"); break ;;
      --all) scope=HEAD ;;
      --message)
        has_message=true
        (( $# )) || break
        messages[${#messages[@]}]=$1; shift ;;
      --message=*)
        has_message=true
        messages[${#messages[@]}]=${arg#*=} ;;
      --file)
        has_message=true
        (( $# )) || break
        files[${#files[@]}]=$1; shift ;;
      --file=*)
        has_message=true
        files[${#files[@]}]=${arg#*=} ;;
      --*) ;;
      -?*)
        opts=${arg#-}
        while [[ -n $opts ]]; do
          flag=${opts:0:1}
          opts=${opts:1}
          case $flag in
            a) scope=HEAD ;;
            m|F)
              has_message=true
              if [[ -n $opts ]]; then
                msg=$opts
              elif (( $# )); then
                msg=$1; shift
              else break; fi
              if [[ $flag == m ]]; then
                messages[${#messages[@]}]=$msg
              else
                files[${#files[@]}]=$msg
              fi
              break ;;
            c|C|t)
              if [[ -z $opts ]] && (( $# )); then shift; fi
              break ;;
            S|u) break ;;
          esac
        done ;;
    esac
  done
  if [[ $kind == jj ]]; then
    [[ $subcommand == commit || $subcommand == ci ]] || "$has_message" || return 0
    scope=HEAD
  fi
  (( ${#paths[@]} == 0 )) || scope=HEAD
  root=$(git -C "$where" rev-parse --show-toplevel 2>/dev/null) || return 0
  [[ -f $root/$sw_config_name ]] || return 0
  sw_read_config || block "invalid $sw_config_name"
  for msg in "${messages[@]}"; do
    if sw_message_has_attribution <<<"$msg"; then block 'commit messages must omit attribution and session trailers'; fi
  done
  for check_file in "${files[@]}"; do
    [[ -n $check_file && $check_file != - ]] || continue
    [[ $check_file == /* ]] || check_file=$where/$check_file
    if [[ -f $check_file && -r $check_file ]]; then
      if sw_message_has_attribution <"$check_file"; then block 'commit messages must omit attribution and session trailers'; fi
    fi
  done
  early_diff "$kind" "$where" "$scope" "${paths[@]}"
}

handle_command() {
  local where=$cwd word kind='' subcommand='' root
  while (( $# )); do
    word=$1; shift
    case ${word##*/} in
      git|jj) kind=${word##*/}; break ;;
      bash|sh|env|command|exec|sudo|-[!-]*|--*|*=*) ;;
      *) return 0 ;;
    esac
  done
  [[ -n $kind ]] || return 0
  while (( $# )); do
    word=$1; shift
    case $word in
      -C|-R|--repository|--work-tree)
        (( $# )) || return 0
        if [[ $1 == /* ]]; then where=$1; else where=$where/$1; fi
        shift ;;
      --repository=*|--work-tree=*|-C?*|-R?*)
        case $word in --*) word=${word#*=} ;; *) word=${word:2} ;; esac
        if [[ $word == /* ]]; then where=$word; else where=$where/$word; fi ;;
      -c|--git-dir|--color|--at-operation|--config|--config-file)
        (( $# )) || return 0
        shift ;;
      -*) ;;
      *) subcommand=$word; break ;;
    esac
  done
  case "$kind/${subcommand:-}" in
    git/commit|jj/commit|jj/ci|jj/describe|jj/desc|jj/new|jj/squash|jj/split) command_options "$@" ;;
  esac
}

# Checked per command segment, with the subcommand right after the program name, so
# `shipwright status | grep trust` passes. Wrapped text such as `bash -c "shipwright trust"`
# stays one word that still holds the pair.
owner_command() {
  local IFS=' ' re='(^|[[:space:]/`(])shipwright[[:space:]]+(trust|approve)([[:space:]]|$)'
  if [[ " $* " =~ $re ]]; then
    block 'the owner runs shipwright trust and shipwright approve on a terminal'
  fi
}

handle_shell() {
  local word command
  local -a words
  command=$(jq -r '.tool_input.command // ""' <<<"$input") || return 0
  words=()
  while IFS= read -r -d '' word; do
    if [[ -z $word ]]; then
      if (( ${#words[@]} )); then owner_command "${words[@]}"; handle_command "${words[@]}"; fi
      words=()
    else
      words[${#words[@]}]=$word
    fi
  done < <(shell_words "$command")
  if (( ${#words[@]} )); then owner_command "${words[@]}"; handle_command "${words[@]}"; fi
}

input=$(jq -ce 'select(type == "object")' 2>/dev/null) || exit 0
fields=$(jq -r '.hook_event_name // "", .tool_name // "", .cwd // ""' <<<"$input") || exit 0
{ IFS= read -r event; IFS= read -r tool; IFS= read -r cwd; } <<<"$fields"
[[ -n $cwd ]] || exit 0
cwd=$(cd -P -- "$cwd" 2>/dev/null && pwd -P) || exit 0
case "$event/$tool" in
  PreToolUse/Bash) handle_shell; exit 0 ;;
  PreToolUse/*|PostToolUse/*)
    case $tool in Edit|Write|MultiEdit|NotebookEdit|apply_patch) handle_files ;; esac
    exit 0 ;;
esac

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
git_dir=$(git -C "$root" rev-parse --absolute-git-dir) || exit 0
case $event in
  SessionStart)
    [[ -f $root/$sw_config_name ]] || exit 0
    names='none'
    if sw_read_config; then names=$(jq -r '.stacks // {} | keys | join(", ")' <<<"$config"); fi
    reminder='Run shipwright start to track a task.'
    if [[ -f $git_dir/shipwright/active ]]; then reminder='Run shipwright status for the active task.'; fi
    if [[ $(sw_trust_status) != trusted ]]; then reminder="$sw_untrusted $reminder"; fi
    jq -cn --arg context "$(printf 'Follow the shipwright workflow.\nStacks: %s\n%s' "${names:-none}" "$reminder")" \
      '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$context}}' ;;
  Stop)
    jq -e '.stop_hook_active == true' <<<"$input" >/dev/null && exit 0
    [[ -f $git_dir/shipwright/active ]] || exit 0
    reason=$(cd -- "$root" && "$HOME/.local/bin/shipwright" check 2>&1)
    case $? in 0|3) ;; *) block "$reason" ;; esac ;;
esac
exit 0
