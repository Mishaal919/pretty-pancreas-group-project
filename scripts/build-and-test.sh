#!/usr/bin/env bash
set -euo pipefail

# Local build, lint, format, unit test, and Docker validation script
# Usage: ./scripts/build-and-test.sh [--skip-docker]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SKIP_DOCKER="${1:-}"

cd "$ROOT_DIR"

echo "=== 1. Running ShellCheck (if installed) ==="
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck scripts/*.sh infra/*.sh
else
  echo "shellcheck not found locally; skipping."
fi

for service in api frontend; do
  echo "=== 2. Installing dependencies & testing ${service} ==="
  pushd "$service" >/dev/null || exit 1
  npm ci
  npm run lint
  npm run format:check
  npm test
  popd >/dev/null || exit 1
done

if [[ "$SKIP_DOCKER" != "--skip-docker" ]]; then
  echo "=== 3. Building Docker images ==="
  docker build -t task-tracker-api:local ./api
  docker build -t task-tracker-frontend:local ./frontend
  echo "Docker images built successfully."
else
  echo "Skipping Docker image build (--skip-docker)."
fi

echo "=== All local checks PASSED ==="
