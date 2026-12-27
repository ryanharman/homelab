#!/usr/bin/env bash
# All checks that need no server. CI runs this too.
# Needs shellcheck, yamllint, ansible-lint, docker compose, jq and gitleaks.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

shellcheck bootstrap.sh homelab scripts/*.sh tests/*.sh .githooks/pre-commit
yamllint --strict .
ansible-lint --offline --strict
for service in services/*/; do scripts/check-service.sh "$(basename "$service")"; done
scripts/check-secrets.sh
echo "All checks passed."
