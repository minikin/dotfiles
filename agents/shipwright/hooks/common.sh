#!/bin/bash

# shellcheck disable=SC2034,SC2154
# Keep policy matching independent of the caller's Bash options.
shopt -u nocasematch

sw_config_name=.agents/shipwright.json
sw_scripts_dir=.agents/shipwright
sw_trusted_dir=${XDG_CONFIG_HOME:-$HOME/.config}/shipwright/trusted
sw_untrusted='Shipwright config is untrusted or changed. The owner runs shipwright trust.'

sw_sha256() {
  local sum
  if command -v sha256sum >/dev/null; then
    sum=$(sha256sum) || return 1
  else
    sum=$(shasum -a 256) || return 1
  fi
  printf '%s\n' "${sum%% *}"
}

sw_read_config() {
  local file=$root/$sw_config_name raw=''
  [[ -f $file && -r $file ]] || return 1
  # read preserves trailing newlines and returns success only if it saw a NUL.
  if IFS= read -r -d '' raw <"$file"; then return 1; fi
  if sw_scripts=$(sw_scripts_manifest); then sw_scripts_ok=true; else sw_scripts=''; sw_scripts_ok=false; fi
  sw_config_hash=$(printf '%s\0%s' "$raw" "$sw_scripts" | sw_sha256) || return 1
  "$sw_scripts_ok" || sw_config_hash=invalid-$sw_config_hash
  config=$(jq -ces '
    def str: type == "string" and (contains("\u0000") | not);
    def strs: type == "array" and all(.[]; str);
    def cmd: str and test("\\S");
    def optional($k; f): if has($k) then .[$k] | f else true end;
    select(length == 1) | .[0] | select(type == "object" and .version == 1)
    | select(optional("target_branch"; str and test("^[^-\\s][^\\s]*$")))
    | select(optional("stacks"; type == "object" and all(to_entries[];
        (.key | test("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$"))
        and (.value | type == "object"
          and optional("paths"; strs)
          and optional("format"; . == null or cmd)
          and optional("fast_gates"; . == null or (type == "array" and length > 0 and all(.[]; cmd)))
          and optional("crap"; . == null or cmd)
          and optional("mutants"; . == null or cmd)
          and optional("crap_threshold"; type == "number" and . >= 0)))))
    | select(optional("protected"; type == "object" and
        optional("never_edit"; strs) and optional("append_only"; strs)
        and optional("owner_approval"; strs)))
    | select(optional("forbidden_added_patterns"; type == "array" and all(.[];
        type == "object" and optional("paths"; strs) and optional("reason"; str)
        and (.regex | str and (. as $r | try ("" | test($r) | true) catch false)))))
  ' <<<"$raw" 2>/dev/null)
}

# The gate scripts the config calls live in sw_scripts_dir and are part of what the owner
# trusts, because the config hash alone does not cover what they run. Anything but regular
# files and directories there fails the manifest, so a symlink cannot point outside the hash.
sw_scripts_manifest() {
  local dir=$root/$sw_scripts_dir file sum
  [[ -e $dir || -L $dir ]] || return 0
  [[ -d $dir && ! -L $dir ]] || return 1
  [[ -z $(find "$dir" ! -type f ! -type d -print 2>/dev/null) ]] || return 1
  while IFS= read -r -d '' file; do
    sum=$(sw_sha256 <"$file") || return 1
    printf '%s %q\n' "$sum" "${file#"$root/"}"
  done < <(find "$dir" -type f -print0 | LC_ALL=C sort -z)
}

# Trust and approvals belong to the repository: every worktree that shares one Git common
# directory shares them, and a separate clone does not.
sw_repo_id() {
  local common
  common=$(git -C "$root" rev-parse --git-common-dir 2>/dev/null) || return 1
  [[ $common == /* ]] || common=$root/$common
  (cd -P -- "$common" 2>/dev/null && pwd -P)
}

sw_trust_entry() {
  local key repo
  repo=$(sw_repo_id) || return 1
  key=$(printf '%s' "$repo" | sw_sha256) || return 1
  printf '%s/%s.json\n' "$sw_trusted_dir" "$key"
}

sw_trust_status() {
  local entry hash repo
  repo=$(sw_repo_id) || return 1
  entry=$(sw_trust_entry) || return 1
  if [[ ! -f $entry ]]; then printf 'untrusted\n'; return 0; fi
  hash=$(jq -er --arg repo "$repo" 'select(.repo == $repo) | .sha256 | strings' "$entry") ||
    return 1
  if [[ $hash == "$sw_config_hash" ]]; then
    printf 'trusted\n'
  else
    printf 'changed since trust\n'
  fi
}

sw_approval_entry() {
  local entry key
  entry=$(sw_trust_entry) || return 1
  key=$(printf '%s\0%s' "$1" "$2" | sw_sha256) || return 1
  printf '%s.approvals/%s.json\n' "${entry%.json}" "$key"
}

sw_approved() {
  local entry repo
  repo=$(sw_repo_id) || return 1
  entry=$(sw_approval_entry "$1" "$2") || return 1
  [[ -f $entry ]] && jq -e --arg repo "$repo" --arg path "$1" --arg blob "$2" \
    '.repo == $repo and .path == $path and .blob == $blob' "$entry" >/dev/null
}

sw_matches() {
  local glob
  while IFS= read -r -d '' glob; do
    # shellcheck disable=SC2053 # The configured glob is a pattern.
    [[ $1 == $glob ]] && return 0
  done < <(jq -j '.[] | ., "\u0000"' <<<"$2")
  return 1
}

sw_protected() {
  local patterns
  patterns=$(jq -c --arg rule "$1" '.protected[$rule] // []' <<<"$config") || return 1
  sw_matches "$2" "$patterns"
}

# Resolve all symlinks, including a dangling final link, without needing a
# platform-specific realpath option. Existing directories determine the meaning of ..
sw_resolve_path() {
  local pending=$1 resolved='' part next target hops=0
  [[ $pending == /* ]] || pending=$2/$pending
  while [[ -n $pending ]]; do
    pending=${pending#/}
    part=${pending%%/*}
    case $pending in */*) pending=${pending#*/} ;; *) pending='' ;; esac
    case $part in
      ''|.) continue ;;
      ..) resolved=${resolved%/*}; continue ;;
    esac
    next=$resolved/$part
    if [[ -L $next && ${3:-} != lexical ]]; then
      (( hops < 40 )) || return 1
      hops=$((hops+1))
      target=$(readlink "$next") || return 1
      [[ $target != /* ]] || resolved=''
      pending=$target/$pending
    else
      resolved=$next
    fi
  done
  printf '%s\n' "${resolved:-/}"
}

sw_existing_parent() {
  local parent=${1%/*}
  while [[ -n $parent && ! -d $parent ]]; do parent=${parent%/*}; done
  printf '%s\n' "${parent:-/}"
}

sw_message_has_attribution() {
  jq -eRs '
    ascii_downcase
    | test("(?m)^[[:blank:]]*(co-authored-by[[:blank:]]*:|([a-z0-9_-]+-)?session(-id)?[[:blank:]]*:|(?:🤖[[:blank:]]*)?generated[[:blank:]]+with(?:[[:blank:]]|$))")
  ' >/dev/null
}

sw_added_lines() {
  local line in_hunk=false
  while IFS= read -r line; do
    case $line in
      'diff --git '*) in_hunk=false ;;
      '@@ '*) in_hunk=true ;;
      +*) if "$in_hunk"; then printf '%s\n' "${line:1}"; fi ;;
    esac
  done | jq -R . | jq -cs .
}

sw_forbidden() {
  local path=$1 lines=$2 rule paths regex matched
  [[ $lines != '[]' && -n $sw_rules ]] || return 0
  while IFS= read -r rule; do
    paths=$(jq -c '.paths // ["*"]' <<<"$rule") || return 2
    sw_matches "$path" "$paths" || continue
    regex=$(jq -r '.regex' <<<"$rule") || return 2
    matched=$(jq -c --arg regex "$regex" 'any(.[]; test($regex))' <<<"$lines") || return 2
    if [[ $matched == true ]]; then
      printf '%s: %s\n' "$path" "$(jq -r '.reason // "forbidden added pattern"' <<<"$rule")"
      return 1
    fi
  done <<<"$sw_rules"
}
