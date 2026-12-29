#!/bin/bash
# Claude Code PreToolUse hook (matcher Bash): agents in a jj workspace or git worktree must not
# push, but for a dated local exception. Exit 2 blocks the tool call and Claude Code shows stderr to Claude.
# where.sh decides: a non-empty workspace name means a jj workspace or a git worktree, also
# Claude Code's own .claude/worktrees/<name>. The main checkout and non-repo dirs may push.
# The match is a plain regex on the command line. Global options between the words count
# (git -C dir push, jj -R . git push), `echo git push` is blocked too, and a push hidden in a
# script is not caught here: the pre-push hook jw installs catches git ones.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
input=$(cat 2>/dev/null)
fields=$(jq -r '(.cwd // "" | tostring | gsub("\n"; " ")), (.tool_input.command // "" | tostring | gsub("\n"; ";"))' \
  <<<"$input" 2>/dev/null) || exit 0
{ IFS= read -r cwd; IFS= read -r cmd; } <<<"$fields"

opts='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'   # -C dir, --no-pager
push_re="(^|[;&|[:space:]])(jj${opts}[[:space:]]+git|git)${opts}[[:space:]]+push([[:space:]]|\$)"
[[ $cmd =~ $push_re ]] || exit 0

[[ -n $cwd ]] && where=$("$here/where.sh" "$cwd" 2>/dev/null) || exit 0

push_exception() {
  local file=$HOME/.config/dotfiles/push-exception mode
  [[ -n $HOME && -f $file && ! -L $file && -O $file ]] || return 1
  case $OSTYPE in
    darwin*) mode=$(stat -f '%Lp' "$file") || return 1 ;;
    *)       mode=$(stat -c '%a' "$file") || return 1 ;;
  esac
  [[ $mode =~ ^[0-7]{1,4}$ ]] || return 1
  (( (8#$mode & 022) == 0 )) || return 1

  # Check the raw file before Bash can discard NULs. Keep any "=" inside the URL.
  jq -Rers '
    select(index("\u0000") == null)
    | split("\n") | map(select(. != "" and (startswith("#") | not)))
    | map(split("=") | {key: .[0], value: (.[1:] | join("="))})
    | select(map(.key) | sort == ["branch","key","until","url"])
    | from_entries
    | select(.url != "" and (.branch | test("^[a-z0-9][a-z0-9/_-]*-$"))
             and (.key | test("^SHA256:[A-Za-z0-9+/]{43}$"))
             and (.until | test("^[0-9]+$")))
    | (now | floor) as $time | (.until | tonumber) as $expiry
    | select($time < $expiry and $expiry <= $time + 31*86400)
    | .url, .branch, .key
  ' <"$file"
}

away_task_push() {
  local LC_ALL=C rule url branch key form ref head urls count mirror tags unsafe status=0 signatures
  rule=$(push_exception) || return 1
  { IFS= read -r url; IFS= read -r branch; IFS= read -r key; } <<<"$rule" || return 1

  # The initial command scan normalizes newlines and Bash cannot retain embedded NULs.
  jq -es 'length == 1 and (.[0] | [.cwd, .tool_input.command] |
    all(type == "string" and (explode | all(. >= 32 and . < 127))))' <<<"$input" >/dev/null || return 1
  form="^git push origin (refs/heads/${branch}[0-9]+):(refs/heads/${branch}[0-9]+)$"
  [[ $cmd =~ $form && ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]] || return 1
  ref=${BASH_REMATCH[1]}
  # The commits that origin has are known from its fetch URL, so both URLs must be the same.
  # Preserve trailing newlines so an additional empty push URL cannot disappear.
  urls=$(git -C "$cwd" remote get-url --all origin && printf .) || return 1
  [[ $urls == "$url"$'\n.' ]] || return 1
  urls=$(git -C "$cwd" remote get-url --push --all origin && printf .) || return 1
  [[ $urls == "$url"$'\n.' ]] || return 1
  mirror=$(git -C "$cwd" config --type=bool --default=false --get remote.origin.mirror) || return 1
  tags=$(git -C "$cwd" config --type=bool --default=false --get push.followTags) || return 1
  [[ $mirror == false && $tags == false ]] || return 1
  # Each of these makes the same command push more, or to another program.
  unsafe=$(git -C "$cwd" config --get-regexp \
    '^(push\.(recursesubmodules|pushoption)|submodule\.recurse|remote\.origin\.(vcs|receivepack))$') || status=$?
  [[ $status == 1 && -z $unsafe ]] || return 1  # Only 1 means no matching settings.
  head=$(git -C "$cwd" symbolic-ref --quiet HEAD) || return 1
  [[ $head == "$ref" ]] || return 1
  # A hook that runs out of time blocks nothing, and each signature takes a process.
  count=$(git --no-replace-objects -C "$cwd" rev-list --count --max-count=31 "$ref" --not --remotes=origin --) || return 1
  [[ $count =~ ^[0-9]+$ ]] && (( count >= 1 && count <= 30 )) || return 1
  signatures=$(git --no-replace-objects -C "$cwd" log --no-show-signature --format='%G? %GF' "$ref" --not --remotes=origin --) || return 1
  signatures=$(sort -u <<<"$signatures") || return 1
  [[ $signatures == "G $key" ]]
}

{ IFS= read -r _; IFS= read -r name; IFS= read -r _; IFS= read -r _; IFS= read -r kind; } <<<"$where"
if [[ -n $name ]]; then
  [[ $kind == git ]] && away_task_push 2>/dev/null && exit 0
  echo "blocked: agents in jj workspaces and git worktrees do not push; the user pushes from the main checkout with jpush/jland" >&2
  exit 2
fi
exit 0
