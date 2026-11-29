#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/scripts/install-common.sh"
[ "$#" -eq 0 ] || die 'Usage: bash uninstall.sh'
require_mac
[ -d "$root" ] || die 'Dynamic Bar installation directory unavailable.'
umask 077
lock_installation
check_directory "$installed"
# Preserve modified scripts for the user. This checkout identifies its own scripts by content.
for f in "${managed_scripts[@]}"; do
  if exists "$root/scripts/$f" && ! cmp -s "$here/scripts/$f" "$root/scripts/$f"; then
    printf 'Preserving modified or older script: %s\n' "$root/scripts/$f"
  fi
done
if exists "$installed"; then
  identifier=$(bundle_identifier "$installed")
  [ "$identifier" = local.dynamicbar.foundation ] || die 'Plugin identity did not match Dynamic Bar.'
fi
stop_btt || die 'BetterTouchTool did not quit.'
if [ -d "$installed" ]; then rm -r "$installed"; fi
for f in "${managed_scripts[@]}"; do
  if [ ! -L "$root/scripts/$f" ] && cmp -s "$here/scripts/$f" "$root/scripts/$f"; then rm "$root/scripts/$f"; fi
done
rm -f "$root/.dynamicbar-release"
start_btt || printf 'Uninstall succeeded. Open BetterTouchTool manually.\n' >&2
printf 'Remove the Dynamic Bar preset, zsh hook and any manually installed Lua bridge separately. Config, cache, backups and Python environments were retained.\n'
