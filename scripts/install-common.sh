#!/bin/bash
# Shared by the release tools. Sourcing this file does not modify the installation.
root="$HOME/.config/btt"
plugins="$HOME/Library/Application Support/BetterTouchTool/Plugins"
bundle='Dynamic Bar.btttouchbarplugin'
installed="$plugins/$bundle"
btt_id='com.hegenberg.BetterTouchTool'
managed_scripts=(DynamicBar.swift build-plugin.sh terminal.py terminal-hooks.zsh metrics.py spotify.applescript)
managed_config=(contexts.json bar-width.txt)

die() { printf '%s\n' "$*" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
require_mac() {
  [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] ||
    die 'Run on macOS on Apple Silicon using a native terminal.'
}
check_directory() {
  if exists "$1"; then
    [ -d "$1" ] && [ ! -L "$1" ] || die "Expected a regular directory: $1"
  fi
}
lock_installation() {
  for dir in "$root" "$root/scripts" "$root/config" "$root/cache" "$root/backups" "$root/environments" "$plugins"; do
    check_directory "$dir"
  done
  mkdir -p "$root"
  lock="$root/.dynamicbar-install-lock"
  mkdir "$lock" 2>/dev/null || die "Another release operation is active or left a lock: $lock"
  trap 'rmdir "$lock"' EXIT
}
stop_btt() {
  local i status user
  user="$(id -u)" || return 1
  if pgrep -u "$user" -x BetterTouchTool >/dev/null; then
    osascript -e "with timeout of 15 seconds" -e "tell application id \"$btt_id\" to quit" -e 'end timeout' || return 1
  else
    [ "$?" -eq 1 ]
    return
  fi
  for ((i=0;i<30;i++)); do
    status=0
    pgrep -u "$user" -x BetterTouchTool >/dev/null || status=$?
    case "$status" in
      0) sleep 1 ;;
      1) return 0 ;;
      *) return 1 ;;
    esac
  done
  return 1
}
start_btt() { open -b "$btt_id"; }
bundle_identifier() {
  /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist"
}
verify_bundle() {
  [ -f "$1/Contents/MacOS/DynamicBar" ] &&
    [ "$(bundle_identifier "$1")" = local.dynamicbar.foundation ] &&
    codesign --verify --strict "$1"
}

# Restore only items that the transaction could have changed. Config files are
# seeded on first use and preserved if the user edits them before a rollback.
restore_release() {
  local backup="$1" f
  for f in "${managed_scripts[@]}"; do
    if [ -f "$backup/scripts/$f" ]; then
      cp -p "$backup/scripts/$f" "$backup/restore-script" || return 1
      mv -f "$backup/restore-script" "$root/scripts/$f" || return 1
    else
      rm -f "$root/scripts/$f" || return 1
    fi
  done
  for f in "${managed_config[@]}"; do
    if [ -f "$backup/seeded/$f" ] && cmp -s "$backup/seeded/$f" "$root/config/$f"; then
      rm "$root/config/$f" || return 1
    fi
  done
  if exists "$backup/$bundle"; then
    if exists "$installed"; then mv "$installed" "$backup/replaced-plugin" || return 1; fi
    mv "$backup/$bundle" "$installed" || return 1
  elif [ -f "$backup/no-plugin" ] && exists "$installed"; then
    mv "$installed" "$backup/replaced-plugin" || return 1
  fi
  if exists "$backup/venv"; then
    if exists "$root/venv"; then mv "$root/venv" "$backup/replaced-venv" || return 1; fi
    mv "$backup/venv" "$root/venv" || return 1
  elif [ -f "$backup/no-venv" ] && exists "$root/venv"; then
    mv "$root/venv" "$backup/replaced-venv" || return 1
  fi
  if [ -f "$backup/previous" ]; then
    cp "$backup/previous" "$root/.dynamicbar-release" || return 1
  else
    rm -f "$root/.dynamicbar-release" || return 1
  fi
  rm -f "$backup/complete"
}
