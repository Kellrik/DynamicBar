#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/scripts/install-common.sh"
[ "$#" -eq 0 ] || die 'Usage: bash install.sh'
require_mac
[ -f /Applications/BetterTouchTool.app/Contents/Resources/BTTSwiftPluginHeader.h ] ||
  die 'Install BetterTouchTool with its Swift plugin header in /Applications.'
[ -d /Applications/BetterTouchTool.app/Contents/Frameworks/BTTPluginSupport.framework ] ||
  die 'BTTPluginSupport.framework is missing. Install a BetterTouchTool build with native plugin support in /Applications.'
xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1 &&
  xcrun --find clang >/dev/null 2>&1 || die 'Install the Xcode Command Line Tools and select a working toolchain.'
python="${DYNAMICBAR_PYTHON:-$(command -v python3 || true)}"
[ -n "$python" ] && "$python" -c 'import ensurepip, sys, venv; sys.exit(sys.version_info < (3, 10))' ||
  die 'Python 3.10 or later with venv and ensurepip is required. Set DYNAMICBAR_PYTHON to its executable if needed.'

umask 077
lock_installation
check_directory "$installed"
if [ -d "$installed" ]; then
  [ "$(bundle_identifier "$installed")" = local.dynamicbar.foundation ] ||
    die 'The existing bundle does not identify itself as Dynamic Bar.'
fi
if [ -L "$root/venv" ]; then
  [[ "$(readlink "$root/venv")" == /* ]] || die 'The existing venv is a relative symlink. Preserve it and migrate it before upgrading.'
elif exists "$root/venv"; then
  [ -d "$root/venv" ] || die 'The existing venv path is not a directory.'
fi
for f in "${managed_scripts[@]}"; do
  target="$root/scripts/$f"
  if exists "$target"; then [ -f "$target" ] && [ ! -L "$target" ] || die "Unexpected script path: $target"; fi
done
if exists "$root/.dynamicbar-release"; then
  [ -f "$root/.dynamicbar-release" ] && [ ! -L "$root/.dynamicbar-release" ] || die 'Invalid release marker.'
fi
mkdir -p "$root/scripts" "$root/config" "$root/cache" "$root/backups" "$root/environments" "$plugins"
stage=
plugin_stage=
envdir=
backup=
changing=0
committed=0
cleanup() {
  local status=$?
  trap - EXIT
  if [ "$changing" -eq 1 ] && [ "$committed" -eq 0 ]; then
    printf 'Activation failed. Restoring %s\n' "$backup" >&2
    if restore_release "$backup"; then
      start_btt || printf 'Open BetterTouchTool manually.\n' >&2
    else
      printf 'Restoration incomplete. Preserve the backup at %s\n' "$backup" >&2
      envdir=
    fi
  fi
  [ -z "$stage" ] || rm -rf "$stage"
  [ -z "$plugin_stage" ] || rm -rf "$plugin_stage"
  if [ "$committed" -eq 0 ] && [ -n "$envdir" ]; then rm -rf "$envdir"; fi
  rmdir "$lock"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

stage="$(mktemp -d "$root/cache/release.XXXXXX")"
mkdir "$stage/scripts"
cp "$here/scripts/"{DynamicBar.swift,build-plugin.sh} "$stage/scripts/"
bash "$stage/scripts/build-plugin.sh"
built="$stage/cache/$bundle"
verify_bundle "$built" || die 'The staged plugin is missing or invalid.'
plugin_stage="$(mktemp -d "$plugins/.dynamicbar.XXXXXX")"
ditto "$built" "$plugin_stage/$bundle"
verify_bundle "$plugin_stage/$bundle"
cmp "$built/Contents/MacOS/DynamicBar" "$plugin_stage/$bundle/Contents/MacOS/DynamicBar"

# Keep the venv at its creation path so generated entry points remain valid.
envdir="$(mktemp -d "$root/environments/venv.XXXXXX")"
"$python" -m venv "$envdir"
"$envdir/bin/python3" -m pip install -r "$here/requirements.txt"
"$envdir/bin/python3" -c 'import psutil, serial'

backup="$(mktemp -d "$root/backups/v060.XXXXXX")"
mkdir "$backup/scripts" "$backup/seeded"
( cd "$here/scripts" && shasum -a 256 "${managed_scripts[@]}" ) > "$backup/installed-scripts.sha256"
for f in "${managed_scripts[@]}"; do
  if [ -f "$root/scripts/$f" ]; then
    cp -p "$root/scripts/$f" "$backup/scripts/$f"
    ( cd "$backup/scripts" && shasum -a 256 "$f" ) >> "$backup/previous-scripts.sha256"
  else
    touch "$backup/scripts/$f.absent"
  fi
done
if ! exists "$installed"; then touch "$backup/no-plugin"; fi
if ! exists "$root/venv"; then touch "$backup/no-venv"; fi
if [ -f "$root/.dynamicbar-release" ]; then cp "$root/.dynamicbar-release" "$backup/previous"; fi
for f in "${managed_config[@]}"; do
  if ! exists "$root/config/$f"; then cp "$here/config/$f" "$backup/seeded/$f"; fi
done
printf 'Backup: %s\n' "$backup"

stop_btt || die 'BetterTouchTool did not quit. Quit it from its menu and retry.'
changing=1
if exists "$installed"; then mv "$installed" "$backup/$bundle"; fi
if exists "$root/venv"; then mv "$root/venv" "$backup/venv"; fi
ln -s "$envdir" "$root/venv"
for f in "${managed_scripts[@]}"; do
  install -m 600 "$here/scripts/$f" "$stage/$f"
  mv -f "$stage/$f" "$root/scripts/$f"
done
chmod 700 "$root/scripts/build-plugin.sh"
for f in "${managed_config[@]}"; do
  if [ -f "$backup/seeded/$f" ] && ! exists "$root/config/$f"; then
    cp "$backup/seeded/$f" "$stage/$f"
    ln "$stage/$f" "$root/config/$f"
  fi
done
mv "$plugin_stage/$bundle" "$installed"
verify_bundle "$installed"
cmp "$built/Contents/MacOS/DynamicBar" "$installed/Contents/MacOS/DynamicBar"
"$root/venv/bin/python3" -c 'import psutil, serial'
touch "$backup/complete"
printf '%s\n' "${backup##*/}" > "$stage/release-marker"
mv -f "$stage/release-marker" "$root/.dynamicbar-release"
committed=1
start_btt || printf 'Installation succeeded. Open BetterTouchTool manually.\n' >&2
printf 'Installed Dynamic Bar v0.6.0. Backup: %s\n' "$backup"
if [ -f "$backup/no-plugin" ]; then
  printf 'First install: import config/Dynamic Bar.bttpreset or add the Dynamic Bar widget globally.\n'
fi
printf 'See docs/installation.md for optional zsh and Neovim setup.\n'
