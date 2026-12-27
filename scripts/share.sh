#!/usr/bin/env bash
# Shares OpenChamber and the enabled services with your own Tailscale devices,
# and stops sharing what is no longer enabled. Tailscale keeps this over restarts.
set -euo pipefail

record=/etc/homelab/shares   # what this script shared, one "kind port target" per line
dry_run=${1:-}

if ! tailscale status >/dev/null 2>&1; then
  echo "Tailscale is not signed in, so nothing is shared yet. Run: homelab setup"
  exit 0
fi

wanted=$({
  jq -r 'select(.openchamber_port > 0) | "https 443 http://127.0.0.1:\(.openchamber_port)"' /etc/homelab/state.json
  [ ! -f /etc/homelab/services.json ] || jq -r '
    .[] | select(.enabled) | .share // [] | .[] |
    if .https then "https \(.https) http://127.0.0.1:\(.port)"
    else "tcp \(.tcp) tcp://127.0.0.1:\(.port)" end' /etc/homelab/services.json
})
current=$(tailscale serve status --json | jq -r '
  ((.Web // {}) | to_entries[] | "https \(.key | split(":") | last) \(.value.Handlers["/"].Proxy)"),
  ((.TCP // {}) | to_entries[] | select(.value.TCPForward) | "tcp \(.key) tcp://\(.value.TCPForward)")')

has() { grep -qxF -- "$2" <<<"$1"; }
run() { [ -n "$dry_run" ] || timeout 30 tailscale serve "$@"; }

while read -r kind port target; do
  [ -n "$kind" ] || continue
  has "$wanted" "$kind $port $target" && continue
  ! has "$current" "$kind $port $target" || { echo "changed: stop sharing $kind port $port"; run "--$kind=$port" off; }
done <<<"$(cat "$record" 2>/dev/null || true)"

while read -r kind port target; do
  [ -n "$kind" ] || continue
  has "$current" "$kind $port $target" && continue
  if run --bg "--$kind=$port" "$target" </dev/null 2>&1; then
    echo "changed: share $kind port $port"
  else
    echo "NOT SHARED: $kind port $port. If a link is shown above, open it to allow HTTPS in your tailnet, then run: homelab apply"
  fi
done <<<"$wanted"

[ -n "$dry_run" ] || printf '%s\n' "$wanted" >"$record"
