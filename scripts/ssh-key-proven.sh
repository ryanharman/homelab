#!/usr/bin/env bash
# Succeeds only if USER has logged in over SSH with a key that is still in
# their authorized_keys. Only then is it safe to turn password login off.
# The proof is remembered, because the system log is trimmed over time.
set -euo pipefail

user=$1
keys=$(getent passwd "$user" | cut -d: -f6)/.ssh/authorized_keys
proof=/etc/homelab/ssh-key-proven

[ -s "$keys" ] || exit 1
installed=$(ssh-keygen -lf "$keys" 2>/dev/null | awk '{print $2}')
[ -n "$installed" ] || exit 1

# _UID=0: other users can write to the log, but not as root.
used=$({
  cat "$proof" 2>/dev/null || true
  journalctl --quiet --no-pager --output=cat _UID=0 -t sshd -t sshd-session 2>/dev/null |
    awk -v user="$user" '/^Accepted publickey for / && $4 == user {print $NF}'
} | sort -u)

proven=$(comm -12 <(sort -u <<<"$installed") <(printf '%s\n' "$used") | grep '^SHA256:') || exit 1
if [ "$proven" != "$(cat "$proof" 2>/dev/null || true)" ]; then
  printf '%s\n' "$proven" >"$proof"
fi
