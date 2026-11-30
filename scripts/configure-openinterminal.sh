#!/usr/bin/env bash
# Configure OpenInTerminal on macOS: bootstrap the app once when its group container or
# AppleScript helpers are missing, set Ghostty and Zed as defaults with Zed on the top level of
# Finder's context menu (no submenu), and request enabling its FinderSync extension.
# Safe to re-run. Usage: ./scripts/configure-openinterminal.sh [--dry-run] | --help
set -euo pipefail

DRY=0
for arg in "$@"; do
  case $arg in
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $arg (usage: ./scripts/configure-openinterminal.sh [--dry-run] | --help)" >&2; exit 2 ;;
  esac
done

OS=${DOTFILES_OS:-$OSTYPE}
APP=${DOTFILES_OPENINTERMINAL_APP-/Applications/OpenInTerminal.app}
LSREGISTER=${DOTFILES_LSREGISTER-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}
POLL_SLEEP=${DOTFILES_OIT_POLL_SLEEP:-0.5}
[[ $OS == darwin* && -n $APP && -d $APP ]] || exit 0

GROUP="group.wang.jianing.app.OpenInTerminal"
GROUP_DIR="$HOME/Library/Group Containers/$GROUP"
SCRIPTS_DIR="$HOME/Library/Application Scripts/wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension"
EXT_ID="wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension"
APPEX="$APP/Contents/PlugIns/OpenInTerminalFinderExtension.appex"
# UTF-8 JSON for [{"name":"Zed","bundleId":"","type":"editor"}] (OpenInTerminalCore.App).
ZED_HEX="5b7b226e616d65223a225a6564222c2262756e646c654964223a22222c2274797065223a22656469746f72227d5d"

if (( DRY )); then
  echo "+ configure OpenInTerminal ($GROUP, $EXT_ID)"
  exit 0
fi

[[ -n $LSREGISTER && -x $LSREGISTER ]] && { "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true; }

# ~/Library/Group Containers is managed by containermanagerd (mkdir gets EPERM), and the app's
# applicationDidFinishLaunching runs firstSetup() before writing generalScript.scpt, so waiting
# for both paths provisions the container, installs matching .scpt files, and avoids a race.
if [[ ! -d $GROUP_DIR || ! -f $SCRIPTS_DIR/generalScript.scpt ]] && command -v open >/dev/null 2>&1; then
  open -g -j -a "$APP" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ -d $GROUP_DIR && -f $SCRIPTS_DIR/generalScript.scpt ]] && break
    sleep "$POLL_SLEEP"
  done
fi

# FirstSetup=true goes last so an interrupted write never marks setup complete with missing keys.
write_defaults() {
  defaults -container "$GROUP" write "$GROUP" DefaultTerminal -string Ghostty &&
  defaults -container "$GROUP" write "$GROUP" DefaultEditor -string Zed &&
  defaults -container "$GROUP" write "$GROUP" HideContextMenuItems -bool false &&
  defaults -container "$GROUP" write "$GROUP" ContextMenuUseSubmenu -bool false &&
  defaults -container "$GROUP" write "$GROUP" CustomMenuApplyToContext -bool true &&
  defaults -container "$GROUP" write "$GROUP" CustomMenuIconOption -string original &&
  defaults -container "$GROUP" write "$GROUP" PathEscapeOption -bool true &&
  defaults -container "$GROUP" write "$GROUP" CustomMenuOptions -data "$ZED_HEX" &&
  defaults -container "$GROUP" write "$GROUP" FirstSetup -bool true
}

defaults_ok=0
if write_defaults 2>/dev/null; then
  defaults_ok=1
elif [[ ! -d $GROUP_DIR ]]; then
  echo "skip OpenInTerminal defaults: launch $APP once to initialize $GROUP, then re-run"
else
  echo "skip OpenInTerminal defaults: macOS blocked non-interactive access to $GROUP (re-run from Ghostty and click Allow, or set Zed in OpenInTerminal Preferences)"
fi

if command -v pluginkit >/dev/null 2>&1; then
  [[ -d $APPEX ]] && { pluginkit -a "$APPEX" >/dev/null 2>&1 || true; }
  pluginkit -e use -i "$EXT_ID" >/dev/null 2>&1 || true
  pluginkit_out=$(pluginkit -m -p com.apple.FinderSync -i "$EXT_ID" 2>/dev/null || true)
  if grep -q '^+' <<<"$pluginkit_out"; then
    if (( defaults_ok )); then
      echo "ok   OpenInTerminal configured (Zed on top-level Finder menu, extension enabled)"
    fi
  elif (( defaults_ok )); then
    echo "ok   OpenInTerminal configured (enable OpenInTerminal in System Settings, General, Login Items and Extensions, Finder or File Providers)"
  else
    echo "note OpenInTerminal Finder extension is off: enable OpenInTerminal in System Settings, General, Login Items and Extensions, Finder or File Providers"
  fi
elif (( defaults_ok )); then
  echo "ok   OpenInTerminal configured ($GROUP)"
fi
