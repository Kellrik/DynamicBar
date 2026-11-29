#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/scripts/install-common.sh"
[ "$#" -eq 1 ] || die 'Usage: bash rollback.sh /path/to/backup'
require_mac
umask 077
lock_installation
backup="$(cd -P -- "$1" && pwd)" || die 'Backup directory unavailable.'
backup_root="$(cd -P -- "$root/backups" && pwd)" || die 'Backup directory unavailable.'
name="${backup##*/}"
[ "$(dirname "$backup")" = "$backup_root" ] && [[ "$name" == v060.* ]] &&
  [ -f "$backup/complete" ] && [ -d "$backup/scripts" ] && [ -d "$backup/seeded" ] &&
  [ -f "$root/.dynamicbar-release" ] && [ "$(cat "$root/.dynamicbar-release")" = "$name" ] ||
  die 'Select the backup printed by the current installation.'
for f in "${managed_scripts[@]}"; do
  if [ -f "$backup/scripts/$f.absent" ]; then
    [ ! -e "$backup/scripts/$f" ] || die "Ambiguous backup for $f."
  else
    [ -f "$backup/scripts/$f" ] && [ ! -L "$backup/scripts/$f" ] || die "Missing backup for $f."
    [ -f "$backup/previous-scripts.sha256" ] &&
      ( cd "$backup/scripts" && shasum -a 256 "$f" | grep -Fqx -f - "$backup/previous-scripts.sha256" ) ||
      die "Backup checksum failed for $f."
  fi
  [ ! -L "$root/scripts/$f" ] &&
    ( cd "$root/scripts" && shasum -a 256 "$f" | grep -Fqx -f - "$backup/installed-scripts.sha256" ) ||
    die "Installed script changed: $f. Preserve your edits before rollback."
done
if [ ! -f "$backup/no-plugin" ]; then verify_bundle "$backup/$bundle" || die 'Backup plugin verification failed.'; fi
if [ ! -f "$backup/no-venv" ]; then
  [ -d "$backup/venv" ] && [ -x "$backup/venv/bin/python3" ] || die 'Backup Python environment is incomplete.'
fi
if exists "$backup/replaced-plugin" || exists "$backup/replaced-venv"; then die 'A recovery attempt already started. Preserve the backup for manual recovery.'; fi
check_directory "$installed"
stop_btt || die 'BetterTouchTool did not quit.'
# Execute outside a conditional so errexit remains active throughout restoration.
trap 'printf "Rollback interrupted. Preserve the backup at %s\n" "$backup" >&2' ERR
restore_release "$backup"
trap - ERR
start_btt || printf 'Rollback succeeded. Open BetterTouchTool manually.\n' >&2
printf 'Restored %s\n' "$backup"
