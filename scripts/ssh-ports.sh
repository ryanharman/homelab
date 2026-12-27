#!/usr/bin/env bash
# Prints every port SSH uses, one per line, so that the firewall never blocks one:
# from the settings, from what listens now, and of your own connection ($1).
set -euo pipefail

mkdir -p /run/sshd   # sshd -T needs it when SSH has not been used yet
settings=$(sshd -T)
server=$(systemctl show --property=MainPID --value ssh.service)
{
  awk '$1 == "listenaddress" {print $2}' <<<"$settings"
  systemctl show --property=Listen ssh.socket | grep -oE '[^ =]+ \(Stream\)' | cut -d' ' -f1 || true
  # By process number: anyone can name a program "sshd".
  [ "$server" = 0 ] || ss -Hltnp | grep -F "pid=$server," | awk '{print $4}' || true
  echo ":${1:-}"
} | sed 's/.*://' | grep -xE '[0-9]+' | sort -nu
