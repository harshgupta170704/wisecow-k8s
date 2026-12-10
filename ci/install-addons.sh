#!/usr/bin/env bash
# Installs ingress-nginx (kind flavour) and cert-manager into the current kubectl context.
# On minikube use `minikube addons enable ingress` instead of the ingress-nginx part.
set -euo pipefail

INGRESS_NGINX_VERSION=${INGRESS_NGINX_VERSION:-controller-v1.12.1}
CERT_MANAGER_VERSION=${CERT_MANAGER_VERSION:-v1.16.2}

echo "Installing ingress-nginx ${INGRESS_NGINX_VERSION}"
kubectl apply -f "https://raw.githubusercontent.com/kubernetes/ingress-nginx/${INGRESS_NGINX_VERSION}/deploy/static/provider/kind/deploy.yaml"

echo "Installing cert-manager ${CERT_MANAGER_VERSION}"
kubectl apply -f "https://github.com/cert-manager/cert-manager/releases/download/${CERT_MANAGER_VERSION}/cert-manager.yaml"

kubectl -n ingress-nginx rollout status deployment/ingress-nginx-controller --timeout=300s
for d in cert-manager cert-manager-cainjector cert-manager-webhook; do
    kubectl -n cert-manager rollout status "deployment/${d}" --timeout=300s
done
echo "Add-ons ready"
