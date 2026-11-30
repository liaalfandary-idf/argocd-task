#!/usr/bin/env bash
# Issue the TLS certificates an Argo CD instance needs, signed by "ArgoCD Local CA",
# and store them as the Secrets Argo CD expects in the instance's namespace:
#   argocd-server-tls       public hostname + <fullname>-server Service names
#   argocd-repo-server-tls  <fullname>-repo-server Service names (+ ca.crt)
#   argocd-dex-server-tls   <fullname>-dex-server Service names  (+ ca.crt)
# Same profile as the original Argo CD certificates: RSA 2048, 825 days, TLS server only.
# Private keys stay in ~/argocd-tls/<namespace>/ and in the cluster, never in Git.
#
# Usage: scripts/issue-argocd-certs.sh <namespace> <fullname> <hostname>
#   e.g. scripts/issue-argocd-certs.sh argocd argocd argocd.localhost
set -euo pipefail
[ $# -eq 3 ] || { sed -n '10,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
NS="$1"; FULL="$2"; HOST="$3"
CA_DIR="${CA_DIR:-$HOME/argocd-tls}"
DAYS="${DAYS:-825}"
OUT_DIR="$CA_DIR/$NS"
umask 077
install -d -m 700 "$OUT_DIR"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

svc_names() { echo "DNS:$1,DNS:$1.$NS,DNS:$1.$NS.svc,DNS:$1.$NS.svc.cluster.local"; }

issue() {   # $1 = component (server|repo-server|dex-server), $2 = SANs
  local comp="$1" sans="$2" name="argocd-$1"
  cat > "$WORK/$comp.cnf" <<CNF
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = ${sans}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid, issuer
CNF
  openssl genrsa -out "$WORK/$comp.key" 2048 2>/dev/null
  openssl req -new -key "$WORK/$comp.key" -subj "/CN=${FULL}-${comp}" -out "$WORK/$comp.csr"
  openssl x509 -req -in "$WORK/$comp.csr" -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" \
    -CAserial "$CA_DIR/ca.srl" -days "$DAYS" -sha256 -extfile "$WORK/$comp.cnf" -out "$WORK/$comp.crt" 2>/dev/null
  openssl verify -CAfile "$CA_DIR/ca.crt" -x509_strict "$WORK/$comp.crt" >/dev/null
  install -m 600 "$WORK/$comp.key" "$OUT_DIR/$name.key"
  install -m 644 "$WORK/$comp.crt" "$OUT_DIR/$name.crt"
  local extra=(); [ "$comp" != server ] && extra=(--from-file=ca.crt="$CA_DIR/ca.crt")
  kubectl create secret generic "$name-tls" -n "$NS" --type=kubernetes.io/tls \
    --from-file=tls.crt="$OUT_DIR/$name.crt" --from-file=tls.key="$OUT_DIR/$name.key" "${extra[@]}" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  printf '  %-24s CN=%s  %s\n' "$name-tls" "${FULL}-${comp}" "$(openssl x509 -in "$OUT_DIR/$name.crt" -noout -ext subjectAltName | tail -n +2 | sed 's/^ *//')"
}

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "Namespace $NS ready; issuing certificates signed by $(openssl x509 -in "$CA_DIR/ca.crt" -noout -subject | sed 's/subject=//'):"
issue server      "DNS:${HOST},$(svc_names "${FULL}-server")"
issue repo-server "$(svc_names "${FULL}-repo-server")"
issue dex-server  "$(svc_names "${FULL}-dex-server")"
