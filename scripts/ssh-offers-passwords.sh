#!/usr/bin/env bash
# Asks the running SSH server whether it accepts passwords: yes, no or unknown.
# The settings file can't tell, because a running server may not have read it yet.
set -euo pipefail

mkdir -p /run/sshd
address=$(sshd -T | awk '$1 == "listenaddress" && !found {print $2; found = 1}')
host=${address%:*}
case $host in
  0.0.0.0) host=127.0.0.1 ;;
  "[::]") host=::1 ;;
  *) host=${host//[\[\]]/} ;;
esac
answer=$(ssh -F none -p "${address##*:}" -l nobody -o BatchMode=yes -o PreferredAuthentications=none \
  -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$host" true 2>&1 || true)
case $answer in
  *"Permission denied ("*password*) echo yes ;;
  *"Permission denied ("*) echo no ;;
  *) echo unknown ;;
esac
