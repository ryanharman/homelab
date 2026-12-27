#!/usr/bin/env bash
# Turns a fresh Ubuntu into the homelab server:
#   1. checks the machine, and stops before changing anything if it can't work
#   2. if the machine is already in use, lists what this affects and asks first
#   3. installs git and Ansible, and downloads this repository to ~/homelab
#   4. runs "homelab apply", then walks you through the manual steps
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
  local name version arch memory disk gnome ssh encrypted network
  # shellcheck source=/dev/null
  name=$(. /etc/os-release && echo "$PRETTY_NAME")
  # shellcheck source=/dev/null
  version=$(. /etc/os-release && echo "$ID $VERSION_ID")
  arch=$(uname -m)
  memory=$(awk '/^MemTotal/ {printf "%.0f", $2 / 1048576}' /proc/meminfo)
  disk=$(df --output=avail -BG / | tail -1 | tr -dc 0-9)
  gnome=no; [ ! -x /usr/sbin/gdm3 ] || gnome=yes
  ssh=no; [ -z "${SSH_CONNECTION:-}" ] || ssh=yes
  encrypted=no
  if lsblk -nro TYPE | grep -x crypt >/dev/null; then
    encrypted="yes, so every start waits for its passphrase at the keyboard"
  fi
  network=cable
  if [ -d "/sys/class/net/$(ip route show default | sed -n '1s/.* dev \([^ ]*\).*/\1/p')/wireless" ]; then
    network="Wi-Fi, see \"Before you rely on it\" in the README"
  fi

  cat <<TEXT
This machine
  System         $name
  Processor      $arch
  Memory         $memory GB
  Free disk      $disk GB
  GNOME desktop  $gnome
  Over SSH       $ssh
  Encrypted disk $encrypted
  Network        $network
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

# What is already here that the setup would change or block. Prints nothing on a
# fresh Ubuntu.
find_existing() {
  local units ports
  if command -v docker >/dev/null; then
    echo "- Docker, with these containers:"
    sudo docker ps --all --format '    {{.Names}} | {{.Image}} | {{.Status}} | {{.Ports}}' ||
      echo "    could not list them"
  fi
  if sudo test -s /etc/docker/daemon.json; then
    echo "- Docker settings in /etc/docker/daemon.json"
  fi
  units=$(systemctl list-unit-files --type=service --no-legend 'cloudflared*' 'pihole*' '*minecraft*' | awk '{print $1}')
  if [ -n "$units" ]; then
    echo "- These services:"
    echo "    ${units//$'\n'/$'\n    '}"
  fi
  # Without this machine's own addresses, SSH, and parts of Ubuntu.
  ports=$(sudo ss -Hltunp | awk '$5 !~ /^(127\.|\[::1\]|\[?::ffff:127\.|\[fe80:)/ && $5 !~ /%lo:/ {
      port = $5; sub(/.*:/, "", port)
      name = "?"; if (match($0, /\(\("[^"]+/)) name = substr($0, RSTART + 3, RLENGTH - 3)
      if (name !~ /^(sshd|systemd.*|avahi-daemon|NetworkManager|tailscaled|docker-proxy)$/) print port "/" $1, name }' | sort -u)
  if [ -n "$ports" ]; then
    echo "- Programs other devices may be using, by port:"
    echo "    ${ports//$'\n'/$'\n    '}"
  fi
  if command -v tailscale >/dev/null && sudo tailscale serve status 2>/dev/null | grep '://' >/dev/null; then
    echo "- Tailscale already shares something (tailscale serve status)"
  fi
}

ask_about_existing() {
  local found answer
  [ ! -f /etc/homelab/state.json ] || return 0   # set up before, so you were asked then
  if command -v snap >/dev/null && snap list docker >/dev/null 2>&1; then
    stop "Docker is installed as a snap, which can't run next to the normal one. Save its data, then: sudo snap remove docker"
  fi
  printf '\nLooking at what is already on this machine. sudo may ask for your password.\n'
  if { sudo cat /etc/docker/daemon.json || true; systemctl cat docker.service docker.socket || true; } 2>/dev/null |
    grep -v '^#' | grep 'tcp://' >/dev/null; then
    stop "Docker takes commands over the network (tcp://). That gives every program here, also an agent, full control. Remove it from /etc/docker/daemon.json or from Docker's systemd settings, and restart Docker."
  fi
  found=$(find_existing)
  if [ -z "$found" ]; then
    echo "Nothing that the setup affects."
    return
  fi
  cat <<TEXT

This machine is already in use. Found:

$found

What the setup does to these:
- Docker: it replaces Ubuntu's Docker packages with Docker's own and restarts Docker, so containers stop for
  a while. Images, containers, volumes and your own settings stay, except log options. But a port published without
  an address, such as "25565:25565", is then only reachable from this machine. To keep it open to your
  network, publish it with this machine's address: "ADDRESS:25565:25565".
- Firewall: it blocks other devices from the programs listed by port, not from containers. To keep one
  reachable, first run: sudo ufw allow PORT
- Tunnels (cloudflared) keep running. What they publish stays open to the internet.
- Tailscale: OpenChamber takes over HTTPS port 443 on this machine's Tailscale name.
Back up what matters first. The setup does not do that for you.
TEXT
  [ "${HOMELAB_UNATTENDED:-}" != 1 ] || return 0
  { : </dev/tty; } 2>/dev/null || stop "run this in a terminal, because it has to ask you first."
  read -rp "Continue? [y/N] " answer </dev/tty
  [[ $answer =~ ^[Yy] ]] || stop "you chose not to continue."
}

# Runs a package command. A fresh Ubuntu installs its own updates first, and only
# one program can do that at a time, so this waits for its turn.
install_step() {
  local output waited=0
  until output=$(sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l LC_ALL=C "$@" 2>&1); do
    if ! grep -qE 'lock was locked|Could not get lock|Unable to (lock|acquire)' <<<"$output"; then
      printf '%s\n\nThis failed: %s\nSolve the error above, then run the setup again.\n' "$output" "$*" >&2
      exit 1
    fi
    if [ "$waited" -ge 1800 ]; then
      printf '%s\n\nAnother program has been installing software for 30 minutes.\n' "$output" >&2
      echo "Wait until it is done, or restart the PC. Then run the setup again." >&2
      exit 1
    fi
    [ "$waited" -gt 0 ] || echo "Ubuntu is installing its own updates. Waiting for that, 30 minutes at most."
    sleep 10
    waited=$((waited + 10))
  done
}

main() {
  check_machine
  ask_about_existing

  printf '\nInstalling git and Ansible.\n'
  install_step dpkg --configure -a   # finishes an installation that was cut off
  install_step apt-get -qq update
  install_step apt-get -qq -y install git ansible ca-certificates curl jq

  # On a repeated run this shows new commits and asks before it uses them.
  if [ -d "$dir/.git" ]; then
    if { : </dev/tty; } 2>/dev/null; then "$dir/homelab" update </dev/tty; else "$dir/homelab" update; fi
  else
    git clone "$repo" "$dir"
    "$dir/homelab" apply -e '{"homelab_upgrade": true}'
  fi

  # With "curl | bash" the input is this script, so ask on the terminal itself.
  if [ "${HOMELAB_UNATTENDED:-}" != 1 ] && { : </dev/tty; } 2>/dev/null; then
    "$dir/homelab" setup </dev/tty
  else
    printf '\nInstalled. Next, in a terminal: homelab setup\n'
  fi
}

main "$@"
