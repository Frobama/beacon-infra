#!/usr/bin/env bash
set -euo pipefail

env_value() {
  local key="$1"
  local fallback="$2"
  local value
  value="$(printenv "$key" || true)"
  if [[ -z "$value" && -f .env ]]; then
    value="$(sed -n "s/^${key}=//p" .env | tail -n 1)"
  fi
  printf '%s' "${value:-$fallback}"
}

create_secret() {
  local namespace="$1"
  local name="$2"
  shift 2
  kubectl create secret generic "$name" -n "$namespace" "$@" \
    --dry-run=client -o yaml | kubectl apply -f -
}

alerts_user="$(env_value ALERTS_DB_USER beacon)"
alerts_password="$(env_value ALERTS_DB_PASSWORD beacon-local-only)"
alerts_database="$(env_value ALERTS_DB_NAME alerts)"
incidents_user="$(env_value INCIDENTS_DB_USER beacon)"
incidents_password="$(env_value INCIDENTS_DB_PASSWORD beacon-local-only)"
incidents_database="$(env_value INCIDENTS_DB_NAME incidents)"
notifications_user="$(env_value NOTIFICATIONS_DB_USER beacon)"
notifications_password="$(env_value NOTIFICATIONS_DB_PASSWORD beacon-local-only)"
webhook_token="$(env_value ALERTS_WEBHOOK_TOKEN beacon-local-token)"
notification_webhook="$(env_value NOTIFY_WEBHOOK_URL '')"
mcp_api_token="$(env_value MCP_API_TOKEN beacon-local-mcp-token)"
mcp_approval_secret="$(env_value MCP_APPROVAL_SECRET beacon-local-approval-secret)"
gemini_api_key="$(env_value GEMINI_API_KEY '')"
# Minimal demo users for the local cluster. Passwords are hashed by the backend
# on startup; do not reuse these identities outside kind.
default_auth_users='[{"username":"viewer","password":"viewer","displayName":"Viewer","roles":["viewer"]},{"username":"operator","password":"operator","displayName":"Operator","roles":["viewer","operator"]},{"username":"approver","password":"approver","displayName":"Approver","roles":["viewer","approver"]}]'
auth_users="$(env_value AUTH_USERS "$default_auth_users")"
jwt_secret="$(env_value JWT_SECRET beacon-local-jwt-secret)"

create_secret data alerts-db \
  --from-literal=username="$alerts_user" \
  --from-literal=password="$alerts_password" \
  --from-literal=database="$alerts_database"
create_secret data incidents-db \
  --from-literal=username="$incidents_user" \
  --from-literal=password="$incidents_password" \
  --from-literal=database="$incidents_database"
create_secret data notifications-db \
  --from-literal=username="$notifications_user" \
  --from-literal=password="$notifications_password"
create_secret beacon incidents-app \
  --from-literal=db-user="$incidents_user" \
  --from-literal=db-password="$incidents_password"
create_secret beacon alerts-app \
  --from-literal=webhook-token="$webhook_token" \
  --from-literal=database-url="postgres://${alerts_user}:${alerts_password}@alerts-db.data.svc.cluster.local:5432/${alerts_database}?sslmode=disable"
# Alertmanager (namespace observability) must send the same bearer token to the
# alerts webhook. The secret lives in its own namespace because Kubernetes
# secrets cannot be mounted across namespaces.
create_secret observability alerts-webhook-token \
  --from-literal=webhook-token="$webhook_token"
create_secret beacon notifications-app \
  --from-literal=mongo-connection-string="mongodb://${notifications_user}:${notifications_password}@notifications-db.data.svc.cluster.local:27017/?authSource=admin" \
  --from-literal=webhook-url="$notification_webhook"
create_secret beacon mcp-app \
  --from-literal=api-token="$mcp_api_token" \
  --from-literal=approval-secret="$mcp_approval_secret" \
  --from-literal=gemini-api-key="$gemini_api_key"
# Backend auth: JWT secret and the configured users (JSON array).
create_secret beacon backend-app \
  --from-literal=jwt-secret="$jwt_secret" \
  --from-literal=auth-users="$auth_users"

if [[ -n "${GHCR_READ_TOKEN:-}" ]]; then
  kubectl create secret docker-registry ghcr-pull -n beacon \
    --docker-server=ghcr.io \
    --docker-username="${GHCR_USER:-frobama}" \
    --docker-password="$GHCR_READ_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
fi
