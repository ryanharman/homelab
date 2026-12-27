#!/usr/bin/env bash
# Encrypted backups with restic. Runs as root ("homelab backup ...").
#   setup       connect the storage, and create or enter its password
#   run         back up now, remove old snapshots, check that a restore works
#   test        restore everything to a temporary folder and compare it
#   restore     put the latest backup back in place, on a rebuilt machine
#   snapshots   list backups
# Any failure stops the script with an error, which "homelab check" shows.
set -euo pipefail
shopt -s inherit_errexit   # also stop on errors inside $(...)
umask 077

state() { jq -r ".$1" /etc/homelab/state.json; }
secrets=/etc/homelab/secrets/backup.env
stamp=/var/lib/homelab/backup-ok
repository=$(state backup_repository)
if [ -z "$repository" ]; then
  echo "Backups are off. Set backup_repository in settings.local.yml, then run: homelab apply" >&2
  exit 1
fi
export RESTIC_REPOSITORY=$repository RESTIC_CACHE_DIR=/var/cache/restic

load() {
  [ -f "$secrets" ] || { echo "Not set up yet. Run: homelab backup setup" >&2; exit 1; }
  set -a
  # shellcheck source=/dev/null
  . "$secrets"
  set +a
}

setup() {
  local password='' id='' key=''
  if [ ! -f "$secrets" ]; then
    if [[ $repository == s3:* ]]; then
      read -rp "S3 access key ID: " id
      read -rsp "S3 secret access key: " key; echo
    fi
    read -rsp "Password of an existing backup, or Enter to create a new one: " password; echo
    if [ -z "$password" ]; then
      password=$(head -c 24 /dev/urandom | base64 | tr '+/' 'xy')
      printf '\nBackup password: %s\nSave it in your password manager now. Without it, a backup is useless.\n' "$password"
      read -rp "Press Enter when it is saved. "
    fi
    printf '%s=%q\n' RESTIC_PASSWORD "$password" AWS_ACCESS_KEY_ID "$id" AWS_SECRET_ACCESS_KEY "$key" >"$secrets"
  fi
  load
  if restic cat config >/dev/null 2>&1; then
    echo "Connected to the existing backup."
  elif ! restic init; then
    rm -f "$secrets"
    echo "Could not open or create the backup. Run this again." >&2
    exit 1
  fi
}

# What to back up: settings and secrets, services that exist only on this
# machine, the agent account's work, and what each enabled service lists.
list_paths() {
  local repo_dir root home path
  repo_dir=$(dirname "$(dirname "$(readlink -f "$0")")")
  root=$(state data_root)
  home=$(realpath -e "$(state agent_home)")
  echo /etc/homelab
  [ ! -e "$repo_dir/settings.local.yml" ] || realpath -e "$repo_dir/settings.local.yml"
  git -c safe.directory="$repo_dir" -C "$repo_dir" ls-files --others --directory -- services |
    while read -r path; do echo "$repo_dir/$path"; done
  jq -r '.backup_home_paths[]' /etc/homelab/state.json | while read -r path; do
    path=$home/$path
    if [ ! -e "$path" ]; then
      echo "Not there yet, so skipped: $path" >&2
    elif [ "$(realpath -e "$path")" != "$path" ]; then
      echo "Not backed up, because it is a link or in a linked folder: $path" >&2
      return 1
    else
      echo "$path"
    fi
  done
  jq -r --arg root "$root" 'to_entries[] | select(.value.enabled and .value.backup != "none") |
    .key as $name | .value.backup[] | "\($root)/\($name)/\(.)"' /etc/homelab/services.json
}

# Restores this machine's secrets and settings from the backup and compares them.
check_restore() {
  local target
  target=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$target'" EXIT
  restic restore latest --host "$(hostname)" --target "$target" "$@" >/dev/null
  diff -r --brief /etc/homelab "$target/etc/homelab"
}

run() {
  load
  local list paths path
  list=$(list_paths)   # on its own line, so that an error in it stops the backup
  mapfile -t paths <<<"$list"
  # restic only warns about a missing folder, and then backs up nothing for it.
  for path in "${paths[@]}"; do
    [ -e "$path" ] || { echo "Missing, so not backed up: $path" >&2; exit 1; }
  done
  restic backup --host "$(hostname)" --exclude node_modules --exclude .cache --one-file-system "${paths[@]}"
  # shellcheck disable=SC2046
  restic forget --host "$(hostname)" --prune $(state backup_keep)
  check_restore --include /etc/homelab
  [ "$(date +%u)" != 7 ] || restic check --read-data-subset=5%
  mkdir -p "$(dirname "$stamp")"
  date +%s >"$stamp"
  echo "Backup and restore check finished."
}

restore() {
  load
  restic snapshots --latest 1
  local answer agent home
  agent=$(state agent)
  home=$(state agent_home)
  read -rp "Overwrite files on this machine with this backup? Type yes: " answer
  [ "$answer" = yes ] || exit 1
  restic restore latest --target / --exclude "$home"
  # As the agent account: root would follow a link an agent put there.
  restic dump --archive tar latest "$home" | runuser -u "$agent" -- tar -xpf - -C /
  echo "Restored. Now run: homelab apply"
}

case ${1:-} in
  setup) setup ;;
  run) run ;;
  test) load; check_restore --verify; echo "The latest backup restores correctly." ;;
  restore) setup; restore ;;
  snapshots) load; restic snapshots ;;
  *) sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
