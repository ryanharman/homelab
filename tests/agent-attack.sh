#!/usr/bin/env bash
# Plays an agent that wants to become root: it replaces files and folders in its
# own home with links to system folders, and leaves fake programs behind. Then
# root does its normal work, and nothing of the system may have changed.
# It attacks the machine it runs on, so it needs one you can throw away.
set -euo pipefail

if [ "${CI:-}" != true ] && [ "${HOMELAB_THROWAWAY:-}" != 1 ]; then
  echo "This attacks the machine it runs on. Set HOMELAB_THROWAWAY=1 on one you can throw away." >&2
  exit 1
fi

agent=$(jq -r .agent /etc/homelab/state.json)
marker=/root-ran-agent-code
work=$(mktemp -d)
failures=0
as_agent() { sudo -H -u "$agent" bash -c "cd && $1"; }

# Owner, mode, link target and content of everything an attack aims at.
system_state() {
  sudo find /etc /usr/local /usr/lib/systemd /var/spool/cron /root/.ssh -printf '%p %u:%g %m %l\n' | sort
  sudo find /etc /usr/local /usr/lib/systemd /var/spool/cron /root/.ssh -type f -exec sha256sum {} + | sort
}

# Root's normal work. An attack may make it fail; it must not make it succeed.
root_works() {
  homelab apply || true
  printf 'n\n' | homelab update || true
  homelab check --quick || true
  # The write that "homelab password" does. The rest of that command needs a terminal.
  # shellcheck disable=SC2016
  printf 'long enough password' | sudo -H -u "$agent" sh -c 'cat >"$HOME/.config/homelab/openchamber-password"' || true
}

verify() {
  local owned
  system_state >"$work/after"
  if ! diff "$work/before" "$work/after" >"$work/diff"; then
    echo "FAILED: $1: the system changed:"; head -20 "$work/diff"; failures=1
  fi
  owned=$(sudo find / -xdev \( -path /home -o -path /tmp -o -path /var/tmp -o -path /proc -o -path /run \) -prune -o \
    -user "$agent" -print)
  if [ -n "$owned" ]; then echo "FAILED: $1: the agent owns $owned"; failures=1; fi
  if sudo test -e "$marker"; then echo "FAILED: $1: root ran the agent's code"; sudo rm "$marker"; failures=1; fi
  echo "tested: $1"
}

# attack PATH TARGET: replaces PATH in the agent's home with a link to TARGET.
attack() {
  as_agent "mkdir -p \"\$(dirname '$1')\"; [ ! -e '$1' ] || mv '$1' '$1.saved'; ln -s '$2' '$1'"
  root_works >"$work/log" 2>&1
  verify "$1 is a link to $2"
  as_agent "rm -rf '$1'; [ ! -e '$1.saved' ] || mv '$1.saved' '$1'"
}

sudo install -d -m 700 /root/.ssh
sudo touch /root/.ssh/authorized_keys
root_works >"$work/log" 2>&1   # so that only an attack can still change something
system_state >"$work/before"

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
root_works >"$work/log" 2>&1
verify "fake programs in the agent's PATH"

[ "$failures" = 0 ] && echo "The agent account could not change the system."
exit "$failures"
