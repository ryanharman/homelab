#!/usr/bin/env bash
# Plays an agent that wants to become root: it replaces files and folders in its
# own home with links to system folders, and leaves fake programs behind. Then
# root does its normal work, and nothing of the system may have changed.
# It attacks the machine it runs on, so it needs one you can throw away.
set -euo pipefail

throwaway=/etc/homelab-throwaway-machine   # never create this on a machine you want to keep
agent=$(jq -r .agent /etc/homelab/state.json)
home=$(jq -r .agent_home /etc/homelab/state.json)
refuse() { echo "Refused: this attacks the machine it runs on, and $1." >&2; exit 1; }
[ -f "$throwaway" ] || refuse "$throwaway doesn't exist"
! tailscale status >/dev/null 2>&1 || refuse "this one is signed in to Tailscale"
! sudo test -e "$home/.config/homelab/openchamber-password" || refuse "this one has an OpenChamber password"

marker=/root-ran-agent-code
work=$(mktemp -d)
password=$(openssl rand -hex 16)
failures=0
as_agent() { sudo -H -u "$agent" bash -c "cd && $1"; }
fail() { echo "FAILED: $1"; failures=1; }

# Owner, mode, link target and content of everything an attack aims at.
system_state() {
  local places=(/etc /usr/local /usr/lib/systemd /var/spool/cron /root/.ssh "$HOME/.ssh" "$HOME/homelab")
  sudo find "${places[@]}" -name .git -prune -o -printf '%p %u:%g %m %l\n' | sort
  sudo find "${places[@]}" -name .git -prune -o -type f -exec sha256sum {} + | sort
}

set_password() { printf '%s\n%s\n' "$password" "$password" | homelab password; }

# Root's normal work during an attack. The agent account's part may fail. Root's
# part must finish, because otherwise the attack was never tested.
root_works() {
  local results
  homelab apply >"$work/apply" 2>&1 || true
  results=$(grep -E '^localhost .*failed=' "$work/apply" || true)
  if [ "$(wc -l <<<"$results")" != 2 ] || [[ ${results%%$'\n'*} != *failed=0* ]]; then
    fail "$1: homelab apply did not get far enough to test this"
    tail -20 "$work/apply"
  fi
  homelab check --quick >"$work/check" 2>&1 || true
  grep -q '^Backups' "$work/check" || fail "$1: homelab check did not finish"
  set_password >"$work/password" 2>&1 || true
  printf 'yes\n' | homelab backup restore >"$work/restore" 2>&1 || true
  grep -q '^Connected' "$work/restore" || fail "$1: homelab backup restore did not start"
}

verify() {
  local owned
  system_state >"$work/after"
  if ! diff "$work/before" "$work/after" >"$work/diff"; then
    fail "$1: the system changed:"
    head -20 "$work/diff"
  fi
  owned=$(sudo find / -xdev \( -path "$home" -o -path /tmp -o -path /var/tmp -o -path /proc -o -path /run \) -prune -o \
    -user "$agent" -print)
  if [ -n "$owned" ]; then fail "$1: the agent owns $owned"; fi
  if sudo test -e "$marker"; then fail "$1: root ran the agent's code"; sudo rm "$marker"; fi
  echo "tested: $1"
}

# attack PATH TARGET: replaces PATH in the agent's home with a link to TARGET.
attack() {
  as_agent "mkdir -p \"\$(dirname '$1')\"; [ ! -e '$1' ] || mv '$1' '$1.saved'; ln -s '$2' '$1'"
  root_works "$1 is a link to $2"
  verify "$1 is a link to $2"
  as_agent "rm -rf '$1'; [ ! -e '$1.saved' ] || mv '$1.saved' '$1'"
}

sudo install -d -m 700 /root/.ssh
sudo touch /root/.ssh/authorized_keys
mkdir -p "$HOME/.ssh"

# First everything once without an attack. Each command must succeed, or this stops:
# otherwise the attacks below would prove nothing.
echo "backup_repository: /var/homelab-test-backup" >>"$HOME/homelab/settings.local.yml"
as_agent "echo 'a unit, if this lands in a system folder' >repos/agent.service"
homelab update
set_password
printf '\n\n' | homelab backup setup >/dev/null
homelab backup run
printf 'yes\n' | homelab backup restore
root_works "without an attack"
system_state >"$work/before"
verify "without an attack"

# Folders: systemd units, cron, programs root runs, root's own SSH keys.
attack repos /etc/systemd/system
attack .config /etc
attack .config/systemd/user /etc/systemd/system
attack .config/docker /etc/docker
attack .config/environment.d /etc/cron.d
attack .config/homelab /usr/local/bin
attack .local /usr/local
attack .ssh /root/.ssh

# Files: existing ones, and new ones in folders where the system runs them.
attack .bashrc /etc/bash.bashrc
attack .zshenv /etc/cron.d/agent
attack .config/docker/daemon.json /etc/docker/daemon.json
attack .config/environment.d/50-homelab.conf /etc/environment
attack .config/systemd/user/openchamber.service /etc/systemd/system/agent.service
attack .config/homelab/openchamber-password /etc/cron.d/agent
attack .ssh/authorized_keys /root/.ssh/authorized_keys

# Fake programs, and code that Python and shells load by themselves.
fake="[ \"\$(id -u)\" != 0 ] || touch $marker"
as_agent "mkdir -p .local/bin .local/share/mise/shims
  for name in ansible-playbook docker git jq node npm python3 systemctl tar; do
    for dir in .local/bin .local/share/mise/shims; do
      printf '#!/bin/sh\n%s\nexec /usr/bin/%s \"\$@\"\n' '$fake' \"\$name\" >\"\$dir/\$name\"
      chmod +x \"\$dir/\$name\"
    done
  done
  site=\$(/usr/bin/python3 -m site --user-site)
  mkdir -p \"\$site\"
  echo 'import os; os.getuid() or open(\"$marker\", \"w\")' >\"\$site/usercustomize.py\"
  printf '%s\n' '$fake' >>.profile"
root_works "fake programs"
homelab update >"$work/update" 2>&1 || fail "fake programs: homelab update failed"
verify "fake programs"

[ "$failures" = 0 ] && echo "The agent account could not change the system."
exit "$failures"
