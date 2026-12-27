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

# What to back up: settings and secrets, service files that aren't on GitHub, the
# agent account's work, and what each enabled service lists.
list_paths() {
  local repo_dir root path
  repo_dir=$(dirname "$(dirname "$(readlink -f "$0")")")
  root=$(state data_root)
  echo /etc/homelab
  [ ! -e "$repo_dir/settings.local.yml" ] || realpath -e "$repo_dir/settings.local.yml"
  {
    in_repo "$repo_dir" ls-files --others --directory -- services
    # Changed since the last commit that GitHub has, committed or not.
    in_repo "$repo_dir" diff --name-only --diff-filter=d --merge-base '@{upstream}' -- services
  } | while read -r path; do echo "$repo_dir/$path"; done
  jq -r '.backup_home_paths[]' /etc/homelab/state.json | while read -r path; do
    if [ -e "$home/$path" ]; then echo "$home/$path"; else echo "Not there yet, so skipped: $home/$path" >&2; fi
  done
  [ ! -f /etc/homelab/services.json ] || jq -r --arg root "$root" '
    to_entries[] | select(.value.enabled and .value.backup != "none") |
    .key as $name | .value.backup[] | "\($root)/\($name)/\(.)"' /etc/homelab/services.json
}
# Root only reads here: without optional locks git leaves your repository alone.
in_repo() { git --no-optional-locks -c safe.directory="$1" -c core.quotePath=false -C "$@"; }

# Root reads the agent account's files. An agent could swap a folder for a link at
# that moment, and so get a file it may not read into its own backup. Such a file
# has another owner. Containers of the agent account use owners from 100000 up.
check_owners() {
  local listing id foreign
  listing=$(mktemp)
  restic ls --json latest --host "$(hostname)" >"$listing"
  foreign=$(jq -r --arg home "$home/" --argjson agent "$(state agent_uid)" '
    select((.struct_type // .message_type) == "node" and (.path | startswith($home)) and .uid != $agent and .uid < 100000) | .path' "$listing")
  id=$(jq -r 'select((.struct_type // .message_type) == "snapshot") | .id' "$listing")
  rm -f "$listing"
  [ -n "$id" ] || { echo "Could not read back what was backed up." >&2; exit 1; }
  [ -n "$foreign" ] || return 0
  restic forget "$id"
  echo "Backup removed again. In the agent account's folder, these files belong to another account:" >&2
  head -20 <<<"$foreign" >&2
  echo "If you put them there, give them to the agent account with chown -h. If not, an agent may be attacking." >&2
  exit 1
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
  local home list path paths=() skipped=0
  home=$(realpath -e "$(state agent_home)")
  list=$(list_paths)   # on its own line, so that an error in it stops the backup
  # One bad folder must not stop the backup of the others, but it is an error.
  while read -r path; do
    if [ ! -e "$path" ]; then
      echo "Missing, so not backed up: $path" >&2
      skipped=1
    elif [[ $path == "$home"/* && $(realpath -e "$path") != "$path" ]]; then
      echo "A link or in a linked folder, so not backed up: $path" >&2
      skipped=1
    else
      paths+=("$path")
    fi
  done <<<"$list"
  restic backup --host "$(hostname)" --exclude node_modules --exclude .cache --one-file-system "${paths[@]}"
  check_owners
  # shellcheck disable=SC2046
  restic forget --host "$(hostname)" --prune $(state backup_keep)
  check_restore --include /etc/homelab
  [ "$(date +%u)" != 7 ] || restic check --read-data-subset=5%
  [ "$skipped" = 0 ] || { echo "The rest is backed up. See above for what is not." >&2; exit 1; }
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
