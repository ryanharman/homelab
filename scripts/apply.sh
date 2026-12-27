#!/usr/bin/env bash
# Does the work of "homelab apply" and "homelab plan". Runs as root.
#   apply.sh ADMIN SSH_PORT [options for ansible-playbook]
# It runs site.yml as root, then agent.yml as the agent account. Both run in a
# system service, not in your terminal, for two reasons: they continue when your
# connection drops, and nothing an agent left behind can read what you type.
set -euo pipefail

dir=$(dirname "$(dirname "$(readlink -f "$0")")")
unit=homelab-apply
log=/var/log/homelab-apply.log

start_service() {
  local client
  if systemctl is-active --quiet "$unit"; then
    echo "An earlier run is still going. This follows it. When it is done, repeat your command."
    tail --follow --lines=+1 --pid="$(systemctl show --property=MainPID --value "$unit")" "$log"
    exit 1
  fi
  install -m 600 /dev/null "$log"
  trap 'printf "\nIt continues in the background. Stop it with: sudo systemctl stop %s\n" "$unit"; exit 130' INT
  systemd-run --quiet --wait --collect --unit="$unit" --service-type=exec \
    --setenv=HOME=/root --setenv=LC_ALL=C.UTF-8 \
    --property="StandardOutput=append:$log" --property="StandardError=append:$log" \
    "$dir/scripts/apply.sh" --in-service "$@" </dev/null &
  client=$!
  tail --follow --lines=+1 --pid="$client" "$log"
  wait "$client"
}

run_as_root() {
  local admin=$1 ssh_port=$2 settings=()
  shift 2
  [ ! -f "$dir/settings.local.yml" ] || settings=(-e "@$dir/settings.local.yml")
  (cd "$dir" && ANSIBLE_CONFIG=$dir/ansible.cfg ansible-playbook -i localhost, site.yml \
    -e "admin_user=$admin" -e "ssh_connection_port=$ssh_port" "${settings[@]}" "$@")
}

# The agent account can't read this repository, so it gets a copy of its part.
# Its output may hold anything, so only plain text gets through.
run_as_agent() {
  local agent home uid
  [ -f /etc/homelab/state.json ] || return 0   # "homelab plan" before the first apply
  agent=$(jq -r .agent /etc/homelab/state.json)
  home=$(jq -r .agent_home /etc/homelab/state.json)
  uid=$(jq -r .agent_uid /etc/homelab/state.json)
  cd /
  # shellcheck disable=SC2016  # the inner shell expands these
  tar -C "$dir" -cf - ansible.cfg agent.yml roles/agent |
    runuser -u "$agent" -- env -i HOME="$home" USER="$agent" LC_ALL=C.UTF-8 \
      PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin XDG_RUNTIME_DIR="/run/user/$uid" \
      DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" bash -c '
        set -e
        work=$(mktemp -d)
        trap "rm -rf $work" EXIT
        cd "$work"
        tar -xf -
        ansible-playbook -i localhost, agent.yml "$@"' agent "$@" 2>&1 |
    tr -cd '\n\t -~'
}

if [ "${1:-}" = --in-service ]; then
  shift
  run_as_root "$@"
  shift 2
  run_as_agent "$@"
else
  start_service "$@"
fi
