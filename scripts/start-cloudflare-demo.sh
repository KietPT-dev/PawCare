#!/bin/zsh
# Run locally, terminate only processes created by this script.
set -eu
set +x
root_dir="${0:A:h:h}"
cd "$root_dir"
for executable in python3 npm mvn curl lsof; do
  command -v "$executable" >/dev/null || { echo "Missing required program: $executable" >&2; exit 1; }
done
for port in 8081 8088 8089; do
  if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Port $port is already in use; stop that service before starting the demo." >&2
    exit 1
  fi
done
if ! pgrep -x cloudflared >/dev/null 2>&1; then
  echo 'Cloudflared is not running. Start the existing tunnel service first.' >&2
  exit 1
fi
if [[ -f "$root_dir/.env.local" ]]; then
  set -a
  source "$root_dir/.env.local"
  set +a
fi
# The webhook is disabled when unset. An enabled webhook must not use a demo token.
if [[ -n "${PAWCARE_WALLET_WEBHOOK_TOKEN:-}" ]] && { [[ ${#PAWCARE_WALLET_WEBHOOK_TOKEN} -lt 32 ]] || [[ "$PAWCARE_WALLET_WEBHOOK_TOKEN" == 'pawcare_secret_2026' ]]; }; then
  echo 'Configure a strong PAWCARE_WALLET_WEBHOOK_TOKEN or leave it unset to disable the webhook.' >&2
  exit 1
fi
# Internal services stay local, but enabled bridges must still fail closed.
if [[ "${PAWCARE_AI_ENABLED:-false}" == 'true' ]] && [[ ${#${PAWCARE_AI_WORKER_TOKEN:-}} -lt 32 ]]; then
  echo 'An enabled AI worker requires a strong PAWCARE_AI_WORKER_TOKEN.' >&2; exit 1
fi
if [[ "${PAWCARE_BONITA_PROVIDER_APPROVAL_ENABLED:-false}" == 'true' ]] && [[ ${#${PAWCARE_BONITA_PROVIDER_APPROVAL_BRIDGE_TOKEN:-}} -lt 32 ]]; then
  echo 'An enabled provider approval bridge requires a strong PAWCARE_BONITA_PROVIDER_APPROVAL_BRIDGE_TOKEN.' >&2; exit 1
fi
if [[ -n "${PAWCARE_DISPUTE_BRIDGE_TOKEN:-}" ]] && [[ ${#PAWCARE_DISPUTE_BRIDGE_TOKEN} -lt 32 ]]; then
  echo 'Configured PAWCARE_DISPUTE_BRIDGE_TOKEN is too short.' >&2; exit 1
fi
if [[ -z "${PAWCARE_JWT_SECRET:-}" ]]; then
  if [[ ! -r "$root_dir/.pawcare-jwt-secret" ]]; then
    echo 'Set PAWCARE_JWT_SECRET or create the existing local JWT secret before starting.' >&2; exit 1
  fi
  PAWCARE_JWT_SECRET="$(tr -d '\n' < "$root_dir/.pawcare-jwt-secret")"
  export PAWCARE_JWT_SECRET
fi
export SERVER_ADDRESS=127.0.0.1
export PAWCARE_CORS_ORIGIN_PATTERNS='https://provider.pawcare.click'
if [[ ! -d pawcare-provider-web/node_modules ]]; then
  echo 'Provider dependencies are missing. Run npm ci in pawcare-provider-web first.' >&2
  exit 1
fi
(cd pawcare-provider-web && VITE_API_URL='https://api.pawcare.click/api/v1' npm run build)
api_pid='' web_pid='' gateway_pid=''
stop_tree() {
  local parent="$1" child
  [[ -n "$parent" ]] || return 0
  for child in $(pgrep -P "$parent" 2>/dev/null || true); do stop_tree "$child"; done
  kill "$parent" 2>/dev/null || true
}
cleanup() {
  trap - EXIT INT TERM
  for pid in "$gateway_pid" "$web_pid" "$api_pid"; do stop_tree "$pid"; done
}
trap cleanup EXIT INT TERM
(cd public-api && exec mvn spring-boot:run) &
api_pid=$!
ready=0
for attempt in {1..60}; do
  if ! kill -0 "$api_pid" 2>/dev/null; then
    echo 'API stopped before becoming ready.' >&2; exit 1
  fi
  if curl --silent --fail --max-time 2 http://127.0.0.1:8081/api/v1/health >/dev/null; then ready=1; break; fi
  sleep 1
done
if [[ "$ready" != 1 ]]; then echo 'API did not become healthy.' >&2; exit 1; fi
python3 scripts/pawcare_public_gateway.py --mode web --port 8088 &
web_pid=$!
python3 scripts/pawcare_public_gateway.py --mode api --port 8089 &
gateway_pid=$!
sleep 1
if ! kill -0 "$web_pid" 2>/dev/null || ! kill -0 "$gateway_pid" 2>/dev/null; then
  echo 'A gateway failed to start.' >&2; exit 1
fi
if ! curl --silent --fail --max-time 2 http://127.0.0.1:8088/ >/dev/null || ! curl --silent --fail --max-time 2 http://127.0.0.1:8089/api/v1/health >/dev/null; then
  echo 'Gateway health check failed.' >&2; exit 1
fi
echo 'Demo ready: web 127.0.0.1:8088, public API gateway 127.0.0.1:8089.'
echo 'Keep this terminal open; Ctrl-C stops only processes started by this script.'
while kill -0 "$api_pid" 2>/dev/null && kill -0 "$web_pid" 2>/dev/null && kill -0 "$gateway_pid" 2>/dev/null; do sleep 2; done
echo 'A demo process stopped; stopping the other demo processes.' >&2
exit 1
