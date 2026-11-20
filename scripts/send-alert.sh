#!/usr/bin/env bash
set -euo pipefail

service="${1:-checkout-api}"
severity="${2:-critical}"
base_url="${3:-http://localhost:8082}"
fingerprint="$(printf '%s:%s' "$service" "$severity" | sha256sum | cut -d' ' -f1)"
payload="$(cat <<JSON
{
  "version": "4",
  "status": "firing",
  "receiver": "beacon",
  "alerts": [{
    "status": "firing",
    "labels": {
      "alertname": "BeaconExampleAlert",
      "service": "$service",
      "severity": "$severity"
    },
    "annotations": {
      "summary": "Example alert for $service"
    },
    "startsAt": "2026-01-01T00:00:00Z",
    "fingerprint": "$fingerprint"
  }]
}
JSON
)"

curl_args=(-sS -X POST "${base_url%/}/webhooks/alertmanager"
  -H "Content-Type: application/json" --data "$payload")
if [[ -n "${ALERTS_WEBHOOK_TOKEN:-}" ]]; then
  curl_args+=(-H "Authorization: Bearer ${ALERTS_WEBHOOK_TOKEN}")
fi

result="$(curl "${curl_args[@]}" -w $'\n__HTTP_STATUS__:%{http_code}')"
status="${result##*__HTTP_STATUS__:}"
body="${result%$'\n__HTTP_STATUS__:'"$status"}"
printf 'HTTP %s\n%s\n' "$status" "$body"
(( status >= 200 && status < 300 ))
