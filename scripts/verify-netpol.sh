#!/usr/bin/env bash
set -euo pipefail

# Checks that the MCP NetworkPolicy actually blocks traffic from a pod that is
# not the backend. This is the enforcement test the plan requires: a policy is
# only useful if the cluster's CNI honours it (kind's default kindnet does not;
# install Calico or Cilium first).
#
# Usage:
#   scripts/verify-netpol.sh
#   MCP_SERVICE=mcp MCP_NAMESPACE=beacon scripts/verify-netpol.sh

MCP_SERVICE="${MCP_SERVICE:-mcp}"
MCP_NAMESPACE="${MCP_NAMESPACE:-beacon}"
MCP_PORT="${MCP_PORT:-8090}"
PROBE_NAMESPACE="${PROBE_NAMESPACE:-default}"
PROBE_POD="${PROBE_POD:-netpol-probe}"
PROBE_IMAGE="${PROBE_IMAGE:-busybox:1.36}"

cleanup() {
  kubectl delete pod "$PROBE_POD" -n "$PROBE_NAMESPACE" --ignore-not-found \
    --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Checking the MCP is running before testing the policy..."
ready="$(kubectl get "deployment/${MCP_SERVICE}" -n "$MCP_NAMESPACE" \
  -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
if [[ -z "${ready:-}" || "${ready}" == "0" ]]; then
  echo "WARNING: deployment/${MCP_SERVICE} has no ready replicas; a blocked" >&2
  echo "         connection could be a false positive." >&2
fi

if ! kubectl get pods -n kube-system -l k8s-app=calico-node -o name 2>/dev/null | grep -q . \
  && ! kubectl get pods -n kube-system -l k8s-app=cilium -o name 2>/dev/null | grep -q .; then
  echo "WARNING: no Calico or Cilium node pods found. kindnet ignores" >&2
  echo "         NetworkPolicy, so this check is expected to fail." >&2
fi

mcp_ip="$(kubectl get "service/${MCP_SERVICE}" -n "$MCP_NAMESPACE" \
  -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
if [[ -z "${mcp_ip:-}" ]]; then
  echo "ERROR: could not resolve service/${MCP_SERVICE} in ${MCP_NAMESPACE}." >&2
  exit 1
fi

echo "Creating probe pod ${PROBE_NAMESPACE}/${PROBE_POD} (not the backend)..."
kubectl delete pod "$PROBE_POD" -n "$PROBE_NAMESPACE" --ignore-not-found >/dev/null 2>&1 || true
kubectl run "$PROBE_POD" -n "$PROBE_NAMESPACE" --image="$PROBE_IMAGE" \
  --restart=Never --command -- sleep 600 >/dev/null
kubectl wait --for=condition=Ready "pod/${PROBE_POD}" -n "$PROBE_NAMESPACE" \
  --timeout=120s >/dev/null

echo "Probe -> http://${mcp_ip}:${MCP_PORT}/livez should be blocked..."
if kubectl exec -n "$PROBE_NAMESPACE" "$PROBE_POD" -- \
  wget -q -T 5 -O /dev/null "http://${mcp_ip}:${MCP_PORT}/livez" >/dev/null 2>&1; then
  echo "FAIL: the probe reached the MCP. The cluster CNI is not enforcing the" >&2
  echo "      NetworkPolicy. Install Calico or Cilium and re-run this check." >&2
  exit 1
fi

echo "OK: the probe could not reach the MCP; the NetworkPolicy is enforced."
