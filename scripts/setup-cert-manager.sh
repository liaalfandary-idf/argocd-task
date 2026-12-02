#!/usr/bin/env bash
# One-time cluster setup so Argo CD deployments get their TLS certificates automatically:
#   1. installs cert-manager (Helm release "cert-manager" in namespace cert-manager, with CRDs)
#   2. creates the intermediate "ArgoCD Local Issuing CA", signed once by the root
#      "ArgoCD Local CA" (~/argocd-tls/ca.key). Only the intermediate's key goes into the
#      cluster; the root key never leaves this machine.
#   3. stores it as Secret cert-manager/argocd-local-issuing-ca and creates the ClusterIssuer
#      "argocd-local-ca" that the chart's Certificate uses
#
# Safe to re-run: the intermediate CA is created only if it doesn't exist yet
# (delete ~/argocd-tls/issuing-ca.* to replace it).
#
# Usage: scripts/setup-cert-manager.sh
set -euo pipefail

CERT_MANAGER_VERSION="${CERT_MANAGER_VERSION:-v1.21.3}"   # pinned; bump deliberately
CA_DIR="${CA_DIR:-$HOME/argocd-tls}"
ISSUER=argocd-local-ca
SECRET=argocd-local-issuing-ca
DAYS="${DAYS:-1826}"                                       # 5 years, inside the root's lifetime

# 1. cert-manager
helm repo add jetstack https://charts.jetstack.io >/dev/null 2>&1 || true
helm repo update jetstack >/dev/null
helm upgrade --install cert-manager jetstack/cert-manager -n cert-manager --create-namespace \
  --version "$CERT_MANAGER_VERSION" --set crds.enabled=true --wait --timeout 5m

# 2. Intermediate CA (ECDSA P-256), signed by the root
umask 077
if [ ! -f "$CA_DIR/issuing-ca.key" ] || [ ! -f "$CA_DIR/issuing-ca.crt" ]; then
  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  cat > "$WORK/ext.cnf" <<'CNF'
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid, issuer
CNF
  openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/issuing-ca.key"
  openssl req -new -key "$WORK/issuing-ca.key" -subj "/CN=ArgoCD Local Issuing CA" -out "$WORK/issuing-ca.csr"
  openssl x509 -req -in "$WORK/issuing-ca.csr" -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" \
    -CAserial "$CA_DIR/ca.srl" -days "$DAYS" -sha256 -extfile "$WORK/ext.cnf" -out "$WORK/issuing-ca.crt"
  openssl verify -CAfile "$CA_DIR/ca.crt" -x509_strict "$WORK/issuing-ca.crt"
  install -m 600 "$WORK/issuing-ca.key" "$CA_DIR/issuing-ca.key"
  install -m 644 "$WORK/issuing-ca.crt" "$CA_DIR/issuing-ca.crt"
  echo "Created $CA_DIR/issuing-ca.{crt,key}"
fi

# 3. The intermediate as cert-manager's CA, and the ClusterIssuer
kubectl create secret tls "$SECRET" -n cert-manager \
  --cert="$CA_DIR/issuing-ca.crt" --key="$CA_DIR/issuing-ca.key" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f - <<YAML
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: $ISSUER
spec:
  ca:
    secretName: $SECRET
YAML
kubectl wait clusterissuer "$ISSUER" --for=condition=Ready --timeout=60s
openssl x509 -in "$CA_DIR/issuing-ca.crt" -noout -subject -issuer -enddate
echo "ClusterIssuer $ISSUER is ready."
