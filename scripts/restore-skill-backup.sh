#!/usr/bin/env bash
# restore-skill-backup.sh [--dry-run] <backup>: put a skill that install.sh moved to
# ~/.config/dotfiles/skill-backups/ back at its original path. The path, kind and link target
# come from skill-backups/MANIFEST.tsv. A link is recreated from the recorded target, because a
# moved relative link points somewhere else. The repo link install.sh left at the original path
# is removed first. Anything else there stops the restore.
set -euo pipefail

dry=0
if [[ ${1:-} == --dry-run ]]; then
  dry=1
  shift
fi
[[ $# -eq 1 ]] || { echo "usage: $0 [--dry-run] <backup path>" >&2; exit 2; }
bak=${1%/}
manifest=$HOME/.config/dotfiles/skill-backups/MANIFEST.tsv
[[ -f $manifest ]] || { echo "no manifest: $manifest" >&2; exit 1; }

run() { echo "+ $*"; (( dry )) || "$@"; }

dest='' kind='' target=''
while IFS=$'\t' read -r m_bak m_dest m_kind m_target; do
  if [[ $m_bak == "$bak" ]]; then
    dest=$m_dest kind=$m_kind target=$m_target
  fi
done <"$manifest"
[[ -n $dest ]] || { echo "not in $manifest: $bak" >&2; exit 1; }
[[ -e $bak || -L $bak ]] || { echo "backup is gone: $bak" >&2; exit 1; }

if [[ -L $dest ]]; then
  run rm "$dest"
elif [[ -e $dest ]]; then
  echo "refusing: $dest exists and is not a link" >&2
  exit 1
fi
run mkdir -p "$(dirname "$dest")"
if [[ $kind == link ]]; then
  run ln -s "$target" "$dest"
  run rm "$bak"
else
  run mv "$bak" "$dest"
fi
