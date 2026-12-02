#!/usr/bin/env bash
# One-time cluster setup: the part of cert-manager's configuration that can't be in Git.
#
# cert-manager itself and the ClusterIssuer "argocd-local-ca" are Argo CD Applications in
# argocd-platform (argocd/applications/cert-manager.yaml). The ClusterIssuer signs with the key
# in Secret cert-manager/argocd-local-issuing-ca, and a private key never goes in Git, so this
# script creates that Secret:
#   1. creates the intermediate "ArgoCD Local Issuing CA", signed once by the root
#      "ArgoCD Local CA" (~/argocd-tls/ca.key). Only the intermediate's key goes into the
#      cluster; the root key never leaves this machine.
#   2. stores it as Secret cert-manager/argocd-local-issuing-ca (creating the namespace if
#      Argo CD hasn't yet), then waits for the ClusterIssuer to be Ready
#
# On a new cluster run it any time after Argo CD is installed: until the Secret exists the
# ClusterIssuer isn't Ready and apps wait for their certificates.
#
# Safe to re-run: the intermediate CA is created only if it doesn't exist yet
# (delete ~/argocd-tls/issuing-ca.* to replace it).
#
# Usage: scripts/setup-cert-manager.sh
set -euo pipefail

CA_DIR="${CA_DIR:-$HOME/argocd-tls}"
ISSUER=argocd-local-ca
SECRET=argocd-local-issuing-ca
DAYS="${DAYS:-1826}"                                       # 5 years, inside the root's lifetime

# 1. Intermediate CA (ECDSA P-256), signed by the root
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

# 2. The intermediate as cert-manager's CA (the ClusterIssuer itself comes from Argo CD)
kubectl get namespace cert-manager >/dev/null 2>&1 || kubectl create namespace cert-manager
kubectl create secret tls "$SECRET" -n cert-manager \
  --cert="$CA_DIR/issuing-ca.crt" --key="$CA_DIR/issuing-ca.key" \
  --dry-run=client -o yaml | kubectl apply -f -
echo "Waiting for ClusterIssuer $ISSUER (created by Argo CD's cert-manager Application)..."
until kubectl get clusterissuer "$ISSUER" >/dev/null 2>&1; do sleep 5; done
kubectl wait clusterissuer "$ISSUER" --for=condition=Ready --timeout=60s
openssl x509 -in "$CA_DIR/issuing-ca.crt" -noout -subject -issuer -enddate
echo "ClusterIssuer $ISSUER is ready."
