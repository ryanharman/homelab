#!/usr/bin/env bash
# Health check. Changes nothing. Runs as root ("homelab check").
#   ok = works    you = needs a step from you    BAD = broken (exit code 1)
set -u

dir=$(dirname "$(dirname "$(readlink -f "$0")")")
state() { jq -r ".$1" /etc/homelab/state.json; }
[ -f /etc/homelab/state.json ] || { echo "Not set up yet. Run: homelab apply"; exit 1; }
admin=$(state admin)
agent=$(state agent)
agent_home=$(state agent_home)
port=$(state openchamber_port)
bad=0

ok() { printf '  ok   %s\n' "$1"; }
you() { printf '  you  %s\n' "$1"; }
bad() { printf '  BAD  %s\n' "$1"; bad=1; }
title() { printf '\n%s\n' "$1"; }
have() { command -v "$1" >/dev/null; }
as_agent() { runuser -u "$agent" -- env -i HOME="$agent_home" USER="$agent" SSH_CLIENT=check SHLVL=0 \
  PATH=/usr/bin:/bin XDG_RUNTIME_DIR="/run/user/$(state agent_uid)" "$@"; }

title "Machine"
free -m | awk '
  /^Mem/ {printf "  ok   Memory: %.1f of %.1f GB in use\n", ($2 - $7) / 1024, $2 / 1024}
  /^Swap/ {printf "  ok   Swap: %.1f of %.1f GB in use\n", $3 / 1024, $2 / 1024}'
used=$(df --output=pcent / | tail -1 | tr -dc 0-9)
if [ "$used" -lt 85 ]; then ok "Disk: $used% used"; else bad "Disk: $used% used"; fi
if [ -f /run/reboot-required ]; then you "Restart to finish updates: sudo reboot"; else ok "No restart needed"; fi
if ! systemd-detect-virt --quiet --container; then
  if systemctl is-active --quiet earlyoom; then ok "Out-of-memory protection runs"; else bad "earlyoom is not running"; fi
fi
failed=$(systemctl --failed --plain --no-legend | awk '{print $1}' | paste -sd' ')
if [ -z "$failed" ]; then ok "No failed system services"; else bad "Failed system services: $failed"; fi

title "Access"
mkdir -p /run/sshd   # sshd -T needs it when SSH has not been used yet
if systemctl is-active --quiet ssh.socket || systemctl is-active --quiet ssh.service; then ok "SSH runs"; else bad "SSH is not running"; fi
if [ "$(sshd -T 2>/dev/null | awk '$1 == "passwordauthentication" {print $2}')" = no ]; then
  ok "SSH accepts keys only"
elif [ -s "$(getent passwd "$admin" | cut -d: -f6)/.ssh/authorized_keys" ]; then
  you "SSH still accepts passwords. Log in once with your key, then run: homelab apply"
else
  you "SSH still accepts passwords. Add a key: homelab keys"
fi
if LC_ALL=C ufw status 2>/dev/null | grep -q '^Status: active'; then ok "Firewall is on"; else bad "Firewall is off"; fi
if have tailscale; then
  if tailscale status >/dev/null 2>&1; then
    ok "Tailscale: $(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')"
  else
    you "Tailscale is not signed in: homelab setup"
  fi
fi

# Everything that listens beyond this machine itself, except what should.
lan_ports=$(jq -r '.[] | select(.enabled) | .lan_ports // [] | .[]' /etc/homelab/services.json 2>/dev/null)
open=$(ss -H -tulnp | awk '{
    n = split($5, a, ":"); p = a[n]; ip = substr($5, 1, length($5) - length(p) - 1)
    if (ip ~ /^(127\.|\[::1\]|\[?::ffff:127\.|100\.|\[fd7a:115c:a1e0:|\[fe80:)/ || ip ~ /%lo$/) next
    name = "?"; if (match($0, /\(\("[^"]+/)) name = substr($0, RSTART + 3, RLENGTH - 3)
    print p "/" $1, name }' | sort -u |
  grep -vE '^(22/tcp|68/udp|546/udp|5353/udp|3389/tcp gnome-remote-de|[0-9]+/(udp|tcp) tailscaled) ?' | grep -vxE "($(paste -sd'|' <<<"${lan_ports:-none}")) .*")
docker_open=$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E '(0\.0\.0\.0|\[::\]):' || true)
if [ -n "$docker_open" ]; then bad "Containers open to the network (the firewall does not stop this): $docker_open"; fi
if [ -z "$open" ]; then
  ok "Only SSH is reachable from the network"
else
  ok "Only SSH is reachable from the network. The firewall blocks: $(paste -sd, <<<"$open" | sed 's/,/, /g')"
fi

title "Developer tools, as $agent in a shell without a terminal"
for tool in "git --version" "gh --version" "mise --version" "claude --version" "opencode --version" "node --version"; do
  out=$(as_agent timeout 60 bash -c "$tool" 2>&1 | head -1)
  if as_agent timeout 60 bash -c "$tool" >/dev/null 2>&1; then ok "${tool% *}: $out"; else bad "${tool% *} does not start: $out"; fi
done
if have docker; then
  if as_agent bash -c 'docker info' >/dev/null 2>&1; then ok "Rootless Docker runs"; else bad "Rootless Docker is not running"; fi
fi
if id -nG "$agent" | grep -qwE 'sudo|docker|admin|lxd'; then bad "$agent can become root"; else ok "$agent has no way to become root"; fi

if [ "$port" != 0 ]; then
  title "OpenChamber"
  code() { curl -s -o /dev/null -m 10 -w '%{http_code}' "http://127.0.0.1:$port$1"; }
  if [ ! -s "$agent_home/.config/homelab/openchamber-password" ]; then
    you "No password yet, so it is not started: homelab password"
  elif [ "$(code /health)" != 200 ]; then
    bad "Not answering. See: sudo journalctl --user-unit openchamber -n 50"
  elif [ "$(code /api/config/settings)" != 401 ]; then
    bad "Answers without asking for its password"
  else
    ok "Runs and asks for its password"
  fi
  if [ -f "/var/lib/systemd/linger/$agent" ]; then ok "Starts with the machine"; else bad "Does not start with the machine"; fi
  if tailscale status >/dev/null 2>&1; then
    if tailscale serve status --json | grep -q "127.0.0.1:$port\""; then
      ok "Shared: https://$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')"
    else
      you "Not shared with your devices: homelab apply"
    fi
  fi
fi

if [ -x /usr/sbin/gdm3 ]; then
  title "Remote desktop"
  if ! grdctl --system status 2>/dev/null | grep -qE 'Username: (\(hidden\)|[^( ])'; then you "No password yet: homelab desktop"
  elif ss -Htln 'sport = 3389' | grep -q .; then ok "Runs on port 3389, for Tailscale devices only"
  else bad "Not answering on port 3389. See: sudo journalctl -u gnome-remote-desktop -n 50"; fi
fi

title "Home services"
services=$(jq -r 'to_entries[] | select(.value.enabled) | .key' /etc/homelab/services.json 2>/dev/null)
[ -n "$services" ] || ok "None enabled"
for name in $services; do
  if grep -q '=change-me$' "/etc/homelab/secrets/$name.env"; then you "$name needs settings: homelab edit $name"; continue; fi
  states=$(docker ps -a --filter "label=com.docker.compose.project=$name" --format '{{.Status}}')
  if [ -z "$states" ] || grep -qv '^Up' <<<"$states" || grep -q unhealthy <<<"$states"; then
    bad "$name: ${states:-not running}"
  else
    ok "$name: $(paste -sd, <<<"$states")"
  fi
done

title "Backups"
if [ -z "$(state backup_repository)" ]; then
  you "NOTHING IS BACKED UP. Set backup_repository, see README"
elif [ ! -f /etc/homelab/secrets/backup.env ]; then
  you "Not connected yet: homelab backup setup"
elif systemctl is-failed --quiet homelab-backup.service; then
  bad "The last backup failed. See: sudo journalctl -u homelab-backup -n 50"
elif [ -z "$(find /var/lib/homelab/backup-ok -mtime -2 2>/dev/null)" ]; then
  bad "No good backup in the last two days: homelab backup run"
else
  ok "Last good backup: $(date -d "@$(cat /var/lib/homelab/backup-ok)" '+%F %R')"
fi
grep -qE '^/' <<<"$(state backup_repository)" && [ "$(stat -c %d "$(state backup_repository)" 2>/dev/null)" = "$(stat -c %d /)" ] &&
  you "The backup is on the same disk as the data, so it does not survive a broken disk"

if [ "${1:-}" != --quick ]; then
  title "Settings"
  if result=$(SUDO_USER=$admin "$dir/homelab" plan 2>&1); then
    changed=$(sed -n 's/^localhost.*changed=\([0-9]*\).*/\1/p' <<<"$result")
    if [ "$changed" = 0 ]; then ok "This machine matches the settings"
    else you "$changed differences from the settings. See: homelab plan"; fi
  else
    bad "Could not compare with the settings. See: homelab plan"
  fi
fi
echo
exit "$bad"
