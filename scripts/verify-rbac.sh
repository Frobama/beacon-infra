#!/usr/bin/env bash
set -euo pipefail

# Verifies the MCP service account has exactly the permissions the closed
# runbook catalog needs (and nothing else) using `kubectl auth can-i` with
# impersonation. Cluster admin credentials are required to impersonate.
#
# Usage:
#   scripts/verify-rbac.sh
#   MCP_SA=mcp MCP_SA_NAMESPACE=beacon DEMO_NAMESPACE=demo-apps scripts/verify-rbac.sh

SA="${MCP_SA:-mcp}"
SA_NAMESPACE="${MCP_SA_NAMESPACE:-beacon}"
NAMESPACE="${DEMO_NAMESPACE:-demo-apps}"
AS="system:serviceaccount:${SA_NAMESPACE}:${SA}"

pass=0
fail=0

check() {
  local expected="$1" verb="$2" resource="$3" namespace="$4"
  local display="$resource" answer subresource=""
  # `kubectl auth can-i` only honours subresources reliably via --subresource;
  # passing "deployments/scale" as the resource name gives false negatives.
  if [[ "$resource" == */* ]]; then
    subresource="${resource#*/}"
    resource="${resource%%/*}"
  fi
  local extra=()
  [[ -n "$subresource" ]] && extra=(--subresource="$subresource")
  answer="$(kubectl auth can-i "$verb" "$resource" ${extra[@]:+"${extra[@]}"} --namespace "$namespace" --as="$AS" 2>/dev/null || true)"
  if [[ "$answer" == "$expected" ]]; then
    printf '  ok   %-7s %-22s -n %s\n' "$verb" "$display" "$namespace"
    pass=$((pass + 1))
  else
    printf '  FAIL %-7s %-22s -n %s (expected %s, got %s)\n' \
      "$verb" "$display" "$namespace" "$expected" "${answer:-error}"
    fail=$((fail + 1))
  fi
}

check_cluster() {
  local expected="$1" verb="$2" resource="$3"
  local answer
  answer="$(kubectl auth can-i "$verb" "$resource" --as="$AS" 2>/dev/null || true)"
  if [[ "$answer" == "$expected" ]]; then
    printf '  ok   %-7s %-22s (cluster scope)\n' "$verb" "$resource"
    pass=$((pass + 1))
  else
    printf '  FAIL %-7s %-22s (cluster scope) expected %s, got %s\n' \
      "$verb" "$resource" "$expected" "${answer:-error}"
    fail=$((fail + 1))
  fi
}

printf 'MCP service account: %s\n' "$AS"

printf '\nAllowed (diagnosis reads + runbook writes in %s):\n' "$NAMESPACE"
check yes get pods "$NAMESPACE"
check yes list pods "$NAMESPACE"
check yes watch pods "$NAMESPACE"
check yes get pods/log "$NAMESPACE"
check yes list events "$NAMESPACE"
check yes list services "$NAMESPACE"
check yes get deployments "$NAMESPACE"
check yes list replicasets "$NAMESPACE"
check yes watch replicasets "$NAMESPACE"
check yes patch deployments "$NAMESPACE"
check yes get deployments/scale "$NAMESPACE"
check yes patch deployments/scale "$NAMESPACE"
check yes update deployments/scale "$NAMESPACE"

printf '\nForbidden (secrets, configmaps, deletes, other namespaces):\n'
check no get secrets "$NAMESPACE"
check no list secrets "$NAMESPACE"
check no get configmaps "$NAMESPACE"
check no delete pods "$NAMESPACE"
check no delete deployments "$NAMESPACE"
check no create deployments "$NAMESPACE"
check no update deployments "$NAMESPACE"
check no get deployments kube-system
check no get pods kube-system
check no get secrets kube-system

printf '\nForbidden (cluster scope):\n'
check_cluster no list nodes
check_cluster no list namespaces
check_cluster no get persistentvolumes
check_cluster no create clusterrolebindings

if [[ $fail -ne 0 ]]; then
  printf '\n%d checks failed (%d passed).\n' "$fail" "$pass" >&2
  exit 1
fi

printf '\nAll %d RBAC checks passed.\n' "$pass"
