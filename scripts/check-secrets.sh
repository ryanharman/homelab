#!/usr/bin/env bash
# Looks for secrets and private details with gitleaks (rules: .gitleaks.toml).
#   check-secrets.sh            the complete history of all branches
#   check-secrets.sh --staged   what is about to be committed (pre-commit hook)
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

command -v gitleaks >/dev/null || {
  echo "Install gitleaks first: brew install gitleaks, or https://github.com/gitleaks/gitleaks/releases" >&2
  exit 1
}
if [ "${1:-}" = --staged ]; then
  gitleaks git --config .gitleaks.toml --redact --no-banner --verbose --staged
else
  gitleaks git --config .gitleaks.toml --redact --no-banner --verbose --log-opts=--all
fi
