#!/usr/bin/env bash
# Checks the rules every service must follow:
#   check-service.sh NAME [SETTINGS_FILE]   without a file, uses the example
set -euo pipefail

name=$1
dir=$(dirname "$(readlink -f "$0")")/../services/$name
settings=${2:-}
if [ -z "$settings" ]; then
  settings=$(mktemp)
  trap 'rm -f "$settings"' EXIT
  sed 's/=change-me$/=127.0.0.1/; s/=generate$/=example/' "$dir/settings.example.env" >"$settings"
fi

[ -f "$dir/README.md" ] || { echo "$name: README.md is missing" >&2; exit 1; }
problems=$(DATA=/srv/homelab/$name docker compose --project-name "$name" --env-file "$settings" \
  --file "$dir/compose.yaml" config --format json | jq -r '
  ."x-homelab" as $about | ($about.lan_ports // []) as $lan |
  (if ($about.backup | type) == "array" or $about.backup == "none" then empty
   else "x-homelab.backup must list folders, or be none" end),
  (.services | to_entries[] | .key as $c | .value |
    (if .image | test(":[^@/]+@sha256:[0-9a-f]{64}$") then empty
     else "\($c): pin the image as name:tag@sha256:digest" end),
    (if .network_mode == "host" then "\($c): host networking opens every port" else empty end),
    (if .privileged then "\($c): privileged gives it full control of the machine" else empty end),
    (.volumes // [] | .[] | select(.source // "" | test("docker\\.sock$")) |
     "\($c): the Docker socket gives it full control of the machine"),
    (.ports // [] | .[] | select((.host_ip // "") | IN("127.0.0.1", "::1") | not) |
     "\(.published)/\(.protocol)" as $p | select($lan | index($p) | not) |
     "\($c): port \($p) is open to the network. Publish it as 127.0.0.1:\($p), or list it in x-homelab.lan_ports"))')
if [ -n "$problems" ]; then
  while read -r problem; do echo "$name: $problem" >&2; done <<<"$problems"
  exit 1
fi
echo "$name: ok"
