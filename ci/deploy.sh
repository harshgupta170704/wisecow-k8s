#!/usr/bin/env bash
# Deploys wisecow with TLS to the current kubectl context.
# Needs ingress-nginx and cert-manager already installed (see ci/install-addons.sh).
# Usage: ci/deploy.sh [image]   e.g. ci/deploy.sh ghcr.io/harshgupta170704/wisecow-k8s:<sha>
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE=${1:-}

# admission webhooks (cert-manager, ingress-nginx) can need a few seconds after
# install before they accept requests, so retry those applies
retry() {
    local attempt=1
    until "$@"; do
        if (( attempt >= 10 )); then
            echo "Giving up after ${attempt} attempts: $*" >&2
            return 1
        fi
        echo "Retrying in 6s (attempt ${attempt}): $*"
        attempt=$((attempt + 1))
        sleep 6
    done
}

kubectl apply -f k8s/namespace.yaml

retry kubectl apply -f k8s/tls/selfsigned-ca.yaml
kubectl -n cert-manager wait --for=condition=Ready certificate/wisecow-root-ca --timeout=180s
retry kubectl apply -f k8s/tls/certificate.yaml
kubectl -n wisecow wait --for=condition=Ready certificate/wisecow-tls --timeout=180s

kubectl apply -f k8s/deployment.yaml -f k8s/service.yaml
retry kubectl apply -f k8s/ingress.yaml

if [[ -n "$IMAGE" ]]; then
    kubectl -n wisecow set image deployment/wisecow wisecow="$IMAGE"
fi
kubectl -n wisecow rollout status deployment/wisecow --timeout=300s
kubectl -n wisecow get deployment,pods,service,ingress,certificate -o wide
