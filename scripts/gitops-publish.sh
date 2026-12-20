#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-policy-demo}"
BUNDLE_OUT="/tmp/agent-policy.tar.gz"

command -v opa >/dev/null 2>&1 || {
  echo "ERROR: 'opa' CLI not found. Install from https://www.openpolicyagent.org/docs/latest/#running-opa" >&2
  exit 1
}

echo "==> [CI Gate] Running Rego unit tests..."
opa test policies/ -v

REV="$(git rev-parse --short HEAD 2>/dev/null || echo "local-$(date +%s)")"
if ! git diff --quiet -- policies/ 2>/dev/null; then
  REV="${REV}-dirty"
fi

echo "==> [CI Build] Compiling OPA bundle at revision: ${REV}"
opa build -b policies --revision "${REV}" -o "${BUNDLE_OUT}"

echo "==> [GitOps Publish] Updating in-cluster OPA Bundle Server ConfigMap..."
kubectl -n "${NAMESPACE}" create configmap opa-bundle \
  --from-file=agent-policy.tar.gz="${BUNDLE_OUT}" \
  --dry-run=client -o yaml | kubectl apply -f -

# Force immediate kubelet ConfigMap sync into the bundle-server pod for live demos.
kubectl -n "${NAMESPACE}" rollout restart deployment/bundle-server >/dev/null
kubectl -n "${NAMESPACE}" rollout status deployment/bundle-server --timeout=60s

echo "==> Published OPA bundle revision '${REV}'. OPA PDP polls every 5s."
