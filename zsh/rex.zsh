# rbtop [host...]: open a Rex tab with btop on this machine and each host over ssh.
# With no args, uses the words of REX_BTOP_HOSTS (empty = this machine only).
# Hosts are ssh names (ssh config Host / user@host), not Rex host labels.
# Uses btop/rbtop.conf: CPU, memory, disks, battery, GPU. No proc or net boxes.
# Outside Rex, reuses the sole session labeled "btop" or creates one. Inside Rex,
# opens a new tab in the current session.
rbtop() {
  emulate -L zsh
  setopt err_return no_unset
  local -a hosts
  if (( $# )); then
    hosts=("$@")
  elif [[ -n ${REX_BTOP_HOSTS:-} ]]; then
    hosts=(${=REX_BTOP_HOSTS})
  fi

  (( $+commands[rex] )) || { print -ru2 -- 'rbtop: rex not on PATH'; return 1 }
  (( $+commands[jq] )) || { print -ru2 -- 'rbtop: jq not on PATH'; return 1 }
  (( $+commands[btop] )) || { print -ru2 -- 'rbtop: btop not on PATH'; return 1 }
  (( $#hosts == 0 || $+commands[ssh] )) || { print -ru2 -- 'rbtop: ssh not on PATH'; return 1 }
  (( $#hosts == 0 || $+commands[scp] )) || { print -ru2 -- 'rbtop: scp not on PATH'; return 1 }

  # Prefer DOTFILES_DIR (from ~/.config/dotfiles/config). Fall back to this file's
  # repo root via the rex.zsh symlink. Never cp when src and dst are the same file.
  local conf_src conf_dst
  conf_dst=${XDG_CONFIG_HOME:-$HOME/.config}/btop/rbtop.conf
  if [[ -n ${DOTFILES_DIR:-} && -r $DOTFILES_DIR/btop/rbtop.conf ]]; then
    conf_src=$DOTFILES_DIR/btop/rbtop.conf
  else
    conf_src=${${(%):-%x}:A:h:h}/btop/rbtop.conf
  fi
  [[ -r $conf_src ]] || { print -ru2 -- "rbtop: missing $conf_src"; return 1 }
  mkdir -p -- "${conf_dst:h}"
  if [[ $conf_src -ef $conf_dst ]]; then
    :
  elif ! cmp -s -- "$conf_src" "$conf_dst" 2>/dev/null; then
    cp -f -- "$conf_src" "$conf_dst"
  fi

  local host
  for host in $hosts; do
    [[ -n $host ]] || { print -ru2 -- 'rbtop: empty host name'; return 1 }
    ssh -- "$host" 'mkdir -p -- "$HOME/.config/btop"' || {
      print -ru2 -- "rbtop: could not prepare btop config dir on $host"
      return 1
    }
    scp -q -- "$conf_dst" "$host:.config/btop/rbtop.conf" || {
      print -ru2 -- "rbtop: could not copy btop config to $host"
      return 1
    }
  done

  # Local absolute -c path. Remote: one ssh remote-command so $HOME expands there.
  local -a local_btop=(btop -c "$conf_dst")
  local remote_btop='btop -c "$HOME/.config/btop/rbtop.conf"'

  local json session left first=1
  if [[ -n ${REX_BLOCK:-} ]]; then
    session=$REX_BLOCK
    json=$(rex window new -s "$session" btop --json -- "$local_btop[@]")
    left=$(jq -er '.block_ids[0]' <<<"$json")
  else
    session=$(rex session ls --json | jq -r '[.sessions[] | select(.label == "btop") | .session_id] | if length == 1 then .[0] else empty end')
    if [[ -n $session ]]; then
      json=$(rex window new -s "$session" btop --json -- "$local_btop[@]")
      left=$(jq -er '.block_ids[0]' <<<"$json")
    else
      json=$(rex new btop --window btop --json -- "$local_btop[@]")
      session=$(jq -er '.session_id' <<<"$json")
      left=$(jq -er '.initial_windows[0].block_ids[0]' <<<"$json")
    fi
  fi

  for host in $hosts; do
    if (( first )); then
      json=$(rex split -s "$session" -b "$left" --split=right --label "$host" --json -- \
        ssh -t -- "$host" "$remote_btop")
      first=0
    else
      json=$(rex split -s "$session" -b "$left" --split=below --label "$host" --json -- \
        ssh -t -- "$host" "$remote_btop")
      left=$(jq -er '.block_ids[0]' <<<"$json")
    fi
  done

  # session.select needs a session: id. -s accepts a block id, but the app action does not.
  local sessions_json session_id label client
  if [[ $session == session:* ]]; then
    session_id=$session
  elif [[ $session == block:* ]]; then
    session_id=$(rex block inspect "$session" --json | jq -er '.session_id')
  else
    session_id=
  fi
  sessions_json=$(rex session ls --json)
  if [[ -z $session_id ]]; then
    session_id=$(jq -r --arg s "$session" '
      [.sessions[] | select(.session_id == $s or .label == $s) | .session_id] | first // empty
    ' <<<"$sessions_json")
  fi
  [[ -n $session_id ]] || { print -ru2 -- "rbtop: could not resolve session id from $session"; return 1 }
  label=$(jq -r --arg id "$session_id" \
    '.sessions[] | select(.session_id == $id) | .label // empty' <<<"$sessions_json" | head -1)
  [[ -n $label ]] || label=btop

  local -a shown=(local $hosts)
  print -r -- "rbtop: Rex session ${label} (${(j:, :)shown})"

  client=$(rex client ls --json | jq -r '
    [.clients[] | select(.info.kind == "app") | .client_id] | first // empty')
  if [[ -n $client ]]; then
    rex -C "$client" do session.select session_id="$session_id" >/dev/null 2>&1 || true
  fi
}
