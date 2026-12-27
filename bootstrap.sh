#!/usr/bin/env bash
# Turns a fresh Ubuntu into the homelab server:
#   1. checks the machine, and stops before changing anything if it can't work
#   2. installs git and Ansible, and downloads this repository to ~/homelab
#   3. runs "homelab apply", then walks you through the manual steps
# Safe to run again. Run it as your normal user; sudo asks for your password.
set -euo pipefail

repo=${HOMELAB_REPO:-https://github.com/ryanharman/homelab.git}
dir=${HOMELAB_DIR:-$HOME/homelab}
min_disk_gb=20

stop() {
  printf '\nStopped, nothing was changed: %s\n' "$1" >&2
  exit 1
}

check_machine() {
  local name version arch memory disk gnome ssh
  # shellcheck source=/dev/null
  name=$(. /etc/os-release && echo "$PRETTY_NAME")
  # shellcheck source=/dev/null
  version=$(. /etc/os-release && echo "$ID $VERSION_ID")
  arch=$(uname -m)
  memory=$(awk '/^MemTotal/ {printf "%.0f", $2 / 1048576}' /proc/meminfo)
  disk=$(df --output=avail -BG / | tail -1 | tr -dc 0-9)
  gnome=no; [ ! -x /usr/sbin/gdm3 ] || gnome=yes
  ssh=no; [ -z "${SSH_CONNECTION:-}" ] || ssh=yes

  cat <<TEXT
This machine
  System         $name
  Processor      $arch
  Memory         $memory GB
  Free disk      $disk GB
  GNOME desktop  $gnome
  Over SSH       $ssh
TEXT

  [ "$(id -u)" -ne 0 ] || stop "run this as your normal user, not as root."
  case $version in
    "ubuntu 24.04" | "ubuntu 26.04") ;;
    *) stop "this needs Ubuntu 24.04 or 26.04." ;;
  esac
  case $arch in
    x86_64 | aarch64) ;;
    *) stop "this needs an x86-64 or arm64 processor." ;;
  esac
  [ "$disk" -ge "$min_disk_gb" ] || stop "this needs $min_disk_gb GB of free disk space."
  command -v sudo >/dev/null || stop "sudo is not installed."
}

main() {
  check_machine

  printf '\nInstalling git and Ansible. sudo may ask for your password.\n'
  sudo apt-get -qq -o DPkg::Lock::Timeout=600 update
  sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
    apt-get -qq -y -o DPkg::Lock::Timeout=600 install git ansible ca-certificates curl jq >/dev/null

  if [ -d "$dir/.git" ]; then
    git -C "$dir" pull --ff-only
  else
    git clone "$repo" "$dir"
  fi

  "$dir/homelab" apply -e '{"homelab_upgrade": true}'

  # With "curl | bash" the input is this script, so ask on the terminal itself.
  if [ "${HOMELAB_UNATTENDED:-}" != 1 ] && { : </dev/tty; } 2>/dev/null; then
    "$dir/homelab" setup </dev/tty
  else
    printf '\nInstalled. Next, in a terminal: homelab setup\n'
  fi
}

main "$@"
