#!/usr/bin/env bash
set -euo pipefail

# Phase 5B end-to-end runbook flow against a running Beacon deployment.
#
# Expects (see README):
#   - the cluster deployed with `make k8s-deploy` (authentication enabled),
#   - a healthy `demo-app` deployed and then broken with `make demo-break-image`
#     so a rollback has a previous revision to return to,
#   - an incident for the `demo-app` service (e.g. `make alert` / send-alert.sh).
#
# It logs in as the operator and approver demo users, waits for the incident,
# diagnoses it, requests `rollback_deployment`, checks that the operator cannot
# approve it, approves as the approver, and verifies recovery and the timeline.

GRAPHQL_URL="${GRAPHQL_URL:-http://beacon.localtest.me/graphql}"
OPERATOR_USER="${OPERATOR_USER:-operator}"
OPERATOR_PASSWORD="${OPERATOR_PASSWORD:-operator}"
APPROVER_USER="${APPROVER_USER:-approver}"
APPROVER_PASSWORD="${APPROVER_PASSWORD:-approver}"
SERVICE="${SERVICE:-demo-app}"
NAMESPACE="${NAMESPACE:-demo-apps}"
DEPLOYMENT="${DEPLOYMENT:-demo-app}"
RUNBOOK_ID="${RUNBOOK_ID:-rollback_deployment}"

command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

gql() {
  local token="$1" payload="$2"
  if [[ -n "$token" ]]; then
    curl --silent --show-error --max-time 300 \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer ${token}" \
      --data "$payload" "$GRAPHQL_URL"
  else
    curl --silent --show-error --max-time 300 \
      -H "Content-Type: application/json" \
      --data "$payload" "$GRAPHQL_URL"
  fi
}

login() {
  local user="$1" pass="$2" payload response token
  payload="$(jq -nc --arg u "$user" --arg p "$pass" \
    '{query:"mutation($u:String!,$p:String!){ login(input:{username:$u,password:$p}){ token } }",variables:{u:$u,p:$p}}')"
  response="$(gql "" "$payload")"
  token="$(printf '%s' "$response" | jq -r '.data.login.token // empty')"
  [[ -n "$token" ]] || fail "could not log in as ${user}: ${response}"
  printf '%s' "$token"
}

echo "Logging in..."
OPERATOR_TOKEN="$(login "$OPERATOR_USER" "$OPERATOR_PASSWORD")"
APPROVER_TOKEN="$(login "$APPROVER_USER" "$APPROVER_PASSWORD")"

echo "Waiting for an incident for service ${SERVICE}..."
INCIDENT_ID=""
for _ in $(seq 1 30); do
  payload="$(jq -nc --arg s "$SERVICE" \
    '{query:"query($s:String){ incidents(service:$s){ id } }",variables:{s:$s}}')"
  INCIDENT_ID="$(gql "$OPERATOR_TOKEN" "$payload" | jq -r '.data.incidents[0].id // empty')"
  [[ -n "$INCIDENT_ID" ]] && break
  sleep 2
done
[[ -n "$INCIDENT_ID" ]] || fail "no incident found for ${SERVICE}"
echo "Incident: ${INCIDENT_ID}"

echo "Diagnosing ${DEPLOYMENT}..."
payload="$(jq -nc --arg id "$INCIDENT_ID" \
  '{query:"mutation($id:ID!){ diagnoseIncident(id:$id){ incidentId deployment healthy findings { title } recommendations { runbookId } } }",variables:{id:$id}}')"
diagnosis="$(gql "$OPERATOR_TOKEN" "$payload")"
printf '%s' "$diagnosis" | jq -e --arg dep "$DEPLOYMENT" \
  '.data.diagnoseIncident.deployment == $dep' >/dev/null \
  || fail "diagnosis did not target ${DEPLOYMENT}: ${diagnosis}"
printf '%s' "$diagnosis" | jq -e \
  '(.data.diagnoseIncident.findings | length) > 0' >/dev/null \
  || fail "diagnosis returned no findings: ${diagnosis}"
echo "Diagnosis returned $(printf '%s' "$diagnosis" | jq -r '.data.diagnoseIncident.findings | length') finding(s)."

echo "Checking the runbook catalog..."
gql "$OPERATOR_TOKEN" '{"query":"{ runbooks { id risk } }"}' \
  | jq -e --arg rb "$RUNBOOK_ID" '[.data.runbooks[].id] | index($rb) != null' >/dev/null \
  || fail "catalog does not expose ${RUNBOOK_ID}"

echo "Requesting ${RUNBOOK_ID} as ${OPERATOR_USER}..."
payload="$(jq -nc --arg inc "$INCIDENT_ID" --arg rb "$RUNBOOK_ID" --arg ns "$NAMESPACE" --arg dep "$DEPLOYMENT" \
  '{query:"mutation($i:RequestRunbookInput!){ requestRunbook(input:$i){ id status risk requestedBy } }",variables:{i:{incidentId:$inc,runbookId:$rb,params:[{key:"namespace",value:$ns},{key:"deployment",value:$dep}]}}}')"
requested="$(gql "$OPERATOR_TOKEN" "$payload")"
EXECUTION_ID="$(printf '%s' "$requested" | jq -r '.data.requestRunbook.id // empty')"
[[ -n "$EXECUTION_ID" ]] || fail "could not request the runbook: ${requested}"
status="$(printf '%s' "$requested" | jq -r '.data.requestRunbook.status')"
[[ "$status" == "PENDING_APPROVAL" ]] || fail "expected PENDING_APPROVAL, got ${status}"
echo "Execution ${EXECUTION_ID} is pending approval."

echo "Checking that the operator cannot approve it..."
payload="$(jq -nc --arg id "$EXECUTION_ID" \
  '{query:"mutation($id:ID!){ approveRunbook(executionId:$id){ id status } }",variables:{id:$id}}')"
self_approval="$(gql "$OPERATOR_TOKEN" "$payload")"
printf '%s' "$self_approval" | jq -e 'has("errors")' >/dev/null \
  || fail "the operator was able to approve a runbook: ${self_approval}"
echo "Operator approval was rejected (role / four-eyes enforced)."

echo "Approving and executing as ${APPROVER_USER}..."
payload="$(jq -nc --arg id "$EXECUTION_ID" \
  '{query:"mutation($id:ID!){ approveRunbook(executionId:$id){ id status approvedBy resultSummary result { success statusBefore statusAfter verification { passed details } } } }",variables:{id:$id}}')"
approved="$(gql "$APPROVER_TOKEN" "$payload")"
printf '%s' "$approved" | jq -e --arg who "$APPROVER_USER" \
  '.data.approveRunbook.approvedBy == $who' >/dev/null \
  || fail "approval did not record ${APPROVER_USER}: ${approved}"
printf '%s' "$approved" | jq -e \
  '.data.approveRunbook.status == "SUCCEEDED"' >/dev/null \
  || fail "execution did not succeed: ${approved}"
printf '%s' "$approved" | jq -e \
  '.data.approveRunbook.result.success == true' >/dev/null \
  || fail "MCP verification did not pass: ${approved}"
echo "Execution succeeded: $(printf '%s' "$approved" | jq -r '.data.approveRunbook.resultSummary')"

echo "Verifying the workload recovered..."
kubectl rollout status "deployment/${DEPLOYMENT}" -n "$NAMESPACE" --timeout=120s

echo "Verifying the incident timeline records the runbook..."
payload="$(jq -nc --arg id "$INCIDENT_ID" \
  '{query:"query($id:ID!){ incident(id:$id){ timeline { kind message actor } } }",variables:{id:$id}}')"
timeline="$(gql "$OPERATOR_TOKEN" "$payload")"
printf '%s' "$timeline" | jq -e \
  '[.data.incident.timeline[].kind] | index("RUNBOOK_EXECUTED") != null' >/dev/null \
  || fail "timeline has no RUNBOOK_EXECUTED entry: ${timeline}"

echo "OK: runbook ${RUNBOOK_ID} was requested, approved, executed and audited."
