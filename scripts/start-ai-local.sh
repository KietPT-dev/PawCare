#!/bin/zsh
# Starts the local Public API (when needed) and the AI worker with one shared,
# ignored .env.local configuration. It prevents worker/API token mismatches.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
API_DIR="$ROOT/public-api"
AI_DIR="$ROOT/ai"
ENV_FILE="$ROOT/.env.local"
API_PID=""

if [ -f "$ENV_FILE" ]; then
  set -a
  source "$ENV_FILE"
  set +a
fi
POLL_SECONDS="${PAWCARE_AI_POLL_SECONDS:-10}"

if [ "${PAWCARE_AI_ENABLED:-false}" != "true" ]; then
  echo "PAWCARE_AI_ENABLED=true is required in .env.local."
  exit 1
fi
if [ -z "${PAWCARE_AI_WORKER_TOKEN:-}" ]; then
  echo "PAWCARE_AI_WORKER_TOKEN is required in .env.local."
  exit 1
fi
if [ ! -x "$AI_DIR/.venv/bin/python" ]; then
  echo "AI virtual environment is missing. Run: cd '$AI_DIR' && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt"
  exit 1
fi
if [ ! -f "$AI_DIR/models/isolation_forest_v2.joblib" ]; then
  echo "AI model is missing. Run: cd '$AI_DIR' && PYTHONPATH=src .venv/bin/python scripts/train_risk.py"
  exit 1
fi

stop_api() {
  if [ -n "$API_PID" ] && kill -0 "$API_PID" 2>/dev/null; then
    kill "$API_PID" 2>/dev/null || true
  fi
}
trap stop_api EXIT INT TERM

api_status() {
  curl --silent --output /dev/null --write-out '%{http_code}' \
    -H "X-PawCare-AI-Token: $PAWCARE_AI_WORKER_TOKEN" \
    "http://127.0.0.1:8081/api/v1/internal/ai/scoring-events?limit=1" || true
}

if lsof -iTCP:8081 -sTCP:LISTEN >/dev/null 2>&1; then
  STATUS="$(api_status)"
  if [ "$STATUS" != "200" ]; then
    echo "A Public API is already listening on :8081 but does not accept the AI token from .env.local (HTTP $STATUS)."
    echo "Stop that API, then run this command again so API and worker start with the same configuration."
    exit 1
  fi
else
  echo "Starting PawCare Public API with local AI configuration..."
  (
    cd "$API_DIR"
    exec mvn spring-boot:run
  ) > /tmp/pawcare-public-api.log 2>&1 &
  API_PID=$!

  for _ in {1..45}; do
    sleep 1
    STATUS="$(api_status)"
    if [ "$STATUS" = "200" ]; then
      break
    fi
    if ! kill -0 "$API_PID" 2>/dev/null; then
      echo "Public API stopped before becoming ready. See /tmp/pawcare-public-api.log"
      exit 1
    fi
  done
  if [ "${STATUS:-}" != "200" ]; then
    echo "Public API did not become ready within 45 seconds. See /tmp/pawcare-public-api.log"
    exit 1
  fi
fi

echo "AI worker is running locally; polling every ${POLL_SECONDS}s. Press Ctrl+C to stop."
cd "$AI_DIR"
PAWCARE_API_BASE_URL="http://127.0.0.1:8081" \
PAWCARE_AI_POLL_SECONDS="$POLL_SECONDS" \
PYTHONPATH=src \
"$AI_DIR/.venv/bin/python" scripts/worker.py
