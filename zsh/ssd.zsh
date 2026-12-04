# Sourced from ~/.zshenv, so agents, ssh commands and scripts get it too, not only interactive
# shells. ~/.config/dotfiles/config is read here because .zshenv runs before zshrc loads it.
# CARGO_HOME follows the drive only while it is mounted: with the drive unplugged cargo falls
# back to ~/.cargo instead of failing in every shell, also in shells that inherited the drive's
# CARGO_HOME from a parent started while it was mounted.
() {
  local DOTFILES_DIR DOTFILES_PERSONAL_DIR DOTFILES_SSD_DIR DOTFILES_DOCKER_HOST home
  local -a dev
  [[ -r $HOME/.config/dotfiles/config ]] || return 0
  source $HOME/.config/dotfiles/config
  [[ -n $DOTFILES_SSD_DIR ]] || return 0
  home=$DOTFILES_SSD_DIR/cargo-home
  # A folder left at the mount path after unplugging is on the internal disk, the same device as
  # $HOME. zstat is a builtin, so the check forks nothing on every shell start.
  if [[ -d $home ]] && zmodload -F zsh/stat b:zstat 2>/dev/null &&
     zstat -A dev +device -- $DOTFILES_SSD_DIR $HOME 2>/dev/null &&
     [[ $dev[1] != $dev[2] || ${DOTFILES_SSD_MOUNT_CHECK:-1} == 0 ]]; then
    export CARGO_HOME=$home
    path=($CARGO_HOME/bin $path)
  elif [[ ${CARGO_HOME-} == $home ]]; then
    unset CARGO_HOME
    path=(${path:#$home/bin})
  fi
}
