#!/usr/bin/env bash
set -euo pipefail

# Post-deployment smoke test for Task Tracker (Pipeline Stage 12)
# Usage: ./scripts/smoke-test.sh <BASE_URL> [MAX_RETRIES] [SLEEP_SECONDS]

BASE_URL="${1:-${ALB_URL:-}}"
MAX_RETRIES="${2:-12}"
SLEEP_SECONDS="${3:-10}"

if [[ -z "$BASE_URL" ]]; then
  echo "ERROR: BASE_URL argument or ALB_URL environment variable is required." >&2
  echo "Usage: $0 <BASE_URL> [MAX_RETRIES] [SLEEP_SECONDS]" >&2
  exit 1
fi

# Strip trailing slash if present
BASE_URL="${BASE_URL%/}"

check_endpoint() {
  local url="$1"
  local expected_status="$2"
  local status_code

  status_code="$(curl -sS -o /dev/null -w "%{http_code}" --max-time 10 "$url" || echo "000")"
  if [[ "$status_code" == "$expected_status" ]]; then
    return 0
  fi
  return 1
}

echo "Running smoke test against: $BASE_URL"

attempt=1
healthy=false
while [[ "$attempt" -le "$MAX_RETRIES" ]]; do
  echo "Attempt ${attempt}/${MAX_RETRIES}: checking frontend and API health..."
  if check_endpoint "${BASE_URL}/health" "200" && check_endpoint "${BASE_URL}/api/health" "200"; then
    healthy=true
    break
  fi
  echo "Health endpoints not ready yet. Waiting ${SLEEP_SECONDS}s..."
  sleep "$SLEEP_SECONDS"
  attempt=$((attempt + 1))
done

if [[ "$healthy" != "true" ]]; then
  echo "ERROR: Health check failed after ${MAX_RETRIES} attempts." >&2
  exit 1
fi

echo "Health endpoints returned 200 OK. Verifying API CRUD roundtrip..."

CREATE_RESPONSE="$(curl -sS --fail --max-time 10 \
  -X POST "${BASE_URL}/api/tasks" \
  -H "Content-Type: application/json" \
  -d '{"title":"smoke-test-task"}')"

TASK_ID="$(printf '%s' "$CREATE_RESPONSE" | node -e "
const fs = require('fs');
const data = JSON.parse(fs.readFileSync(0, 'utf8'));
if (!data.task || !data.task.id) process.exit(1);
console.log(data.task.id);
")"

if [[ -z "$TASK_ID" ]]; then
  echo "ERROR: Failed to parse created task ID from response: $CREATE_RESPONSE" >&2
  exit 1
fi

echo "Created smoke test task with ID: $TASK_ID"

curl -sS --fail --max-time 10 "${BASE_URL}/api/tasks" | grep -q "smoke-test-task"

curl -sS --fail --max-time 10 -X DELETE "${BASE_URL}/api/tasks/${TASK_ID}" >/dev/null
echo "Cleaned up smoke test task ID: $TASK_ID"
echo "Smoke test PASSED."
