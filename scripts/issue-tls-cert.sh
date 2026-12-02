#!/usr/bin/env bash
# Issue (or rotate) the TLS server certificate of each site (values `sites`), signed by
# "ArgoCD Local CA", and store it as a kubernetes.io/tls Secret in the app namespace.
#
# The CA private key and the server private key stay on this machine / in the cluster;
# nothing secret is written to the Git repo.
#
# Usage: scripts/issue-tls-cert.sh <namespace> [--site name] [-f values-file]... [--chart dir]
#   e.g. scripts/issue-tls-cert.sh lia-temp-page                          (every site)
#        scripts/issue-tls-cert.sh lia-temp-page --site lia-temp-page-2  (one site)
#
# Pass the same -f values files the deployment uses (Argo CD `valueFiles`).
# Hostnames are NOT configured here: each site's Service name, Secret name and DNS names
# are read from the rendered chart (the site's `hosts` + in-cluster Service names),
# exactly as that site's nginx server_name uses them.
set -euo pipefail

usage() { sed -n '8,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
[ $# -ge 1 ] && [ "${1#-}" = "$1" ] || usage
NS="$1"; shift
CHART="$(dirname "$0")/../charts/web-application"
VALUES_ARGS=()
ONLY_SITE=""
while [ $# -gt 0 ]; do
  case "$1" in
    -f|--values) [ $# -ge 2 ] || usage; [ -f "$2" ] || { echo "No such values file: $2" >&2; exit 1; }
                 VALUES_ARGS+=(-f "$2"); shift 2 ;;
    --chart)     [ $# -ge 2 ] || usage; CHART="$2"; shift 2 ;;
    --site)      [ $# -ge 2 ] || usage; ONLY_SITE="$2"; shift 2 ;;
    *)           usage ;;
  esac
done
CA_DIR="${CA_DIR:-$HOME/argocd-tls}"
DAYS="${DAYS:-825}"                 # same lifetime as the Argo CD certificates

umask 077
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# Render the chart once and read, per site: "<name> <secret> <dns names...>"
# (name = Deployment, secret = its "tls" volume, dns names = its nginx server_name)
helm template tls "$CHART" -n "$NS" "${VALUES_ARGS[@]}" > "$WORK/rendered.yaml"
python3 - "$WORK/rendered.yaml" > "$WORK/sites.txt" <<'PY'
import re, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
conf = {d["metadata"]["name"]: d["data"]["default.conf"] for d in docs
        if d["kind"] == "ConfigMap" and "default.conf" in d.get("data", {})}
for d in docs:
    if d["kind"] != "Deployment":
        continue
    name = d["metadata"]["name"]
    spec = d["spec"]["template"]["spec"]
    secret = next(v["secret"]["secretName"] for v in spec["volumes"] if v["name"] == "tls")
    nginx = next(v["configMap"]["name"] for v in spec["volumes"] if v["name"] == "nginx-conf")
    dns = re.search(r"^\s*server_name (.*);", conf[nginx], re.M).group(1)
    print(name, secret, dns)
PY
if [ -n "$ONLY_SITE" ]; then
  grep -E "^${ONLY_SITE} " "$WORK/sites.txt" > "$WORK/selected.txt" || { echo "No site '$ONLY_SITE' in the chart" >&2; exit 1; }
else
  cp "$WORK/sites.txt" "$WORK/selected.txt"
fi
[ -s "$WORK/selected.txt" ] || { echo "Could not read names from the chart" >&2; exit 1; }

# Namespace with the strictest Pod Security level
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace "$NS" --overwrite \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/warn=restricted \
  pod-security.kubernetes.io/audit=restricted

while read -r NAME SECRET DNS <&3; do
read -r -a DNS_NAMES <<< "$DNS"
echo
# Local copies per namespace, so instances in different namespaces never overwrite each other
OUT_DIR="$CA_DIR/$NS"
KEY="$OUT_DIR/$NAME.key"
CRT="$OUT_DIR/$NAME.crt"
SANS="$(printf 'DNS:%s,' "${DNS_NAMES[@]}")"; SANS="${SANS%,}"
echo "Issuing CN=${NAME} for: ${DNS_NAMES[*]}"

cat > "$WORK/ext.cnf" <<CNF
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = ${SANS}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid, issuer
CNF

# ECDSA P-256 key, CSR, then sign with the local CA
openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/$NAME.tls.key"
openssl req -new -key "$WORK/$NAME.tls.key" -subj "/CN=${NAME}" -out "$WORK/$NAME.tls.csr"
openssl x509 -req -in "$WORK/$NAME.tls.csr" -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" \
  -CAserial "$CA_DIR/ca.srl" -days "$DAYS" -sha256 -extfile "$WORK/ext.cnf" -out "$WORK/$NAME.tls.crt"

openssl verify -CAfile "$CA_DIR/ca.crt" -x509_strict "$WORK/$NAME.tls.crt"

# Keep a local copy next to the other Argo CD certificates (key readable only by you)
install -d -m 700 "$OUT_DIR"
install -m 600 "$WORK/$NAME.tls.key" "$KEY"
install -m 644 "$WORK/$NAME.tls.crt" "$CRT"

# Create or update the Secret (server cert + key; ca.crt for clients that read the Secret)
kubectl create secret generic "$SECRET" -n "$NS" --type=kubernetes.io/tls \
  --from-file=tls.crt="$CRT" --from-file=tls.key="$KEY" --from-file=ca.crt="$CA_DIR/ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f -

echo
openssl x509 -in "$CRT" -noout -subject -issuer -dates -ext subjectAltName
echo "Secret ${NS}/${SECRET} is ready."
done 3< "$WORK/selected.txt"
