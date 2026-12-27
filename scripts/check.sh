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

# Only plain text: some of it comes from programs of the agent account.
line() { printf '  %s  %s\n' "$1" "${2//[^[:print:]]/ }"; }
ok() { line 'ok ' "$1"; }
you() { line you "$1"; }
bad() { line BAD "$1"; bad=1; }
title() { printf '\n%s\n' "$1"; }
have() { command -v "$1" >/dev/null; }
# Without your terminal, so that nothing an agent left behind can read what you type.
as_agent() { setsid --wait runuser -u "$agent" -- env -i HOME="$agent_home" USER="$agent" SSH_CLIENT=check SHLVL=0 \
  PATH=/usr/bin:/bin XDG_RUNTIME_DIR="/run/user/$(state agent_uid)" "$@" </dev/null; }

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
if systemctl is-active --quiet ssh.socket || systemctl is-active --quiet ssh.service; then ok "SSH runs"; else bad "SSH is not running"; fi
offers=$("$dir/scripts/ssh-offers-passwords.sh" 2>/dev/null)
if [ "$offers" = no ]; then
  ok "SSH accepts keys only"
elif [ "$offers" != yes ]; then
  bad "Could not ask the SSH server whether it accepts passwords"
elif [ -s "$(getent passwd "$admin" | cut -d: -f6)/.ssh/authorized_keys" ]; then
  you "SSH still accepts passwords. Log in once with your key, then run: homelab apply"
else
  you "SSH still accepts passwords. Add a key: homelab keys"
fi
firewall=off
if LC_ALL=C ufw status 2>/dev/null | grep -q '^Status: active'; then firewall=on; ok "Firewall is on"; else bad "Firewall is off"; fi
if have tailscale; then
  if tailscale status >/dev/null 2>&1; then
    ok "Tailscale: $(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')"
  else
    you "Tailscale is not signed in: homelab setup"
  fi
fi

# What other devices on the network can reach. Three ways in: SSH, firewall rules
# of your own, and containers, whose ports the firewall doesn't filter.
ssh_ports=$("$dir/scripts/ssh-ports.sh" 2>/dev/null)
lan_ports=$(jq -r '.[] | select(.enabled) | .lan_ports // [] | .[]' /etc/homelab/services.json 2>/dev/null)
container_ports=$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | awk '{
    for (i = 2; i <= NF; i++) if ($i ~ /->/ && $i !~ /^(127\.|\[::1\])/) {
      port = $i; sub(/->.*/, "", port); sub(/.*:/, "", port)
      kind = $i; sub(/.*\//, "", kind); sub(/,$/, "", kind)
      print port "/" kind, $1 } }' | sort -u | grep -vE "^($(paste -sd'|' <<<"${lan_ports:-none}")) ")
own_rules=$(LC_ALL=C ufw show added 2>/dev/null | grep '^ufw allow' | grep -vE "tailscale0|^ufw allow ($(paste -sd'|' <<<"$ssh_ports"))/tcp( |$)")
listening=$(ss -H -tulnp | awk '{
    n = split($5, a, ":"); p = a[n]; ip = substr($5, 1, length($5) - length(p) - 1)
    if (ip ~ /^(127\.|\[::1\]|\[?::ffff:127\.|100\.|\[fd7a:115c:a1e0:|\[fe80:)/ || ip ~ /%lo$/) next
    name = "?"; if (match($0, /\(\("[^"]+/)) name = substr($0, RSTART + 3, RLENGTH - 3)
    print p "/" $1, name }' | sort -u |
  grep -vE "^(($(paste -sd'|' <<<"$ssh_ports"))/tcp|68/udp|546/udp|5353/udp) |docker-proxy$|tailscaled$")
one_line() { paste -sd, <<<"$1" | sed 's/,/, /g'; }
[ -z "$container_ports" ] || bad "Containers anyone on your network can reach: $(one_line "$container_ports")"
[ -z "$own_rules" ] || you "The firewall also lets in, by rules homelab didn't make: $(one_line "$own_rules")"
if [ "$firewall" = off ]; then
  bad "Your network can reach: SSH${listening:+, $(one_line "$listening")}"
elif [ -z "$container_ports$own_rules" ]; then
  ok "From your network, only SSH${lan_ports:+ and $(one_line "$lan_ports")} is reachable"
fi
if have cloudflared || docker ps --format '{{.Image}}' 2>/dev/null | grep -q cloudflared; then
  you "cloudflared is here. What its tunnel serves is open to the internet"
fi

title "Developer tools, as $agent in a shell without a terminal"
for tool in "git --version" "gh --version" "mise --version" "claude --version" "opencode --version" "node --version"; do
  out=$(as_agent timeout 60 bash -c "$tool" 2>&1 | head -1)
  if as_agent timeout 60 bash -c "$tool" >/dev/null 2>&1; then ok "${tool% *}: $out"; else bad "${tool% *} does not start: $out"; fi
done
# Only the kind of token, never the token itself.
case $(as_agent timeout 20 gh auth token 2>/dev/null) in
  "") you "GitHub is not signed in. See README, GitHub for the agent" ;;
  github_pat_*) ok "GitHub: a token limited to chosen repositories. Never include this one" ;;
  *) bad "GitHub: this login reaches all your repositories, also this one, which runs as root. See README" ;;
esac
docker_tcp=$("$dir/scripts/docker-tcp.sh" 2>/dev/null) || bad "Could not check how Docker takes commands"
[ -z "$docker_tcp" ] || bad "Agents can become root: Docker takes commands on $(one_line "$docker_tcp")"
if have docker; then
  if as_agent bash -c 'docker info' >/dev/null 2>&1; then ok "Rootless Docker runs"; else bad "Rootless Docker is not running"; fi
fi
if id -nG "$agent" | grep -qwE 'sudo|docker|admin|lxd'; then bad "$agent is in a group that can become root"; else ok "$agent is in no group that can become root"; fi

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
    changed=$(grep -oE '^localhost .*changed=[0-9]+' <<<"$result" | awk -F= '{sum += $NF} END {print sum + 0}')
    if [ "$changed" = 0 ]; then ok "This machine matches the settings"
    else you "$changed differences from the settings. See: homelab plan"; fi
  else
    bad "Could not compare with the settings. See: homelab plan"
  fi
fi
echo
exit "$bad"
