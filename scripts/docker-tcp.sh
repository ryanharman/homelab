#!/usr/bin/env bash
# Prints every address, other than a local socket, on which the system Docker takes
# commands. Who can reach one has full control of the machine, and agents can
# reach this machine's own ports. Looks at the settings, systemd and what runs now.
set -euo pipefail
shopt -s inherit_errexit   # an unreadable setting is an error, not "nothing found"

# The values of -H and --host, from a command line with one word per line.
hosts() {
  awk 'take {print; take = 0; next}
    $0 == "-H" || $0 == "--host" {take = 1; next}
    /^(-H|--host)=/ {sub(/^[^=]*=/, ""); print; next}
    /^-H./ {print substr($0, 3)}'
}

settings=/etc/docker/daemon.json
found=$(
  [ ! -s "$settings" ] || jq -r '.hosts // [] | .[]' "$settings"
  systemctl show --property=ExecStart docker.service | tr -s ' ;' '\n' | hosts
  pid=$(systemctl show --property=MainPID --value docker.service)
  [ "${pid:-0}" = 0 ] || tr '\0' '\n' <"/proc/$pid/cmdline" | hosts
  systemctl show --property=Listen docker.socket | sed -nE 's/^Listen=(.*) \(.*\)$/\1/p'
)
grep -vE '^(unix://|fd://|/|$)' <<<"$found" | sort -u || true
