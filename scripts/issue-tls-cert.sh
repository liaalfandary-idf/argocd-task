#!/usr/bin/env bash
# Issue (or rotate) the TLS server certificate of each site of a project/env, signed by
# "ArgoCD Local CA", and store it as a kubernetes.io/tls Secret in that site's namespace
# ({project}-{service}-{site}-{env}).
# Only needed when the chart's cert-manager Certificate is off (tls.certManager.enabled: false);
# otherwise cert-manager issues the Secret on every sync (see scripts/setup-cert-manager.sh).
#
# Usage: scripts/issue-tls-cert.sh [--project p] [--service s] [--env e] [--site s]... [-f values-file]... [--chart dir]
#   e.g. scripts/issue-tls-cert.sh                                  (defaults: values.yaml naming, sites infra1 infra2)
#        scripts/issue-tls-cert.sh --project shop --env prod        (both sites of shop/prod)
#        scripts/issue-tls-cert.sh --env np --site infra2           (one site)
#
# Pass the same values the ApplicationSet passes to the chart. Defaults for project/service/env
# come from the chart's values.yaml (naming); --site may be repeated (default: infra1 infra2).
# Hostnames are NOT configured here: the Service name, Secret name and every DNS name are read
# from the rendered chart, exactly as nginx's server_name uses them.
#
# The CA private key and the server private keys stay on this machine / in the cluster;
# nothing secret is written to the Git repo.
set -euo pipefail

DEFAULT_SITES=(infra1 infra2)
usage() { sed -n '7,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
CHART="$(dirname "$0")/../charts/web-application"
VALUES_ARGS=()
PROJECT="" SERVICE="" ENVIRONMENT="" SITES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --project)   [ $# -ge 2 ] || usage; PROJECT="$2"; shift 2 ;;
    --service)   [ $# -ge 2 ] || usage; SERVICE="$2"; shift 2 ;;
    --env)       [ $# -ge 2 ] || usage; ENVIRONMENT="$2"; shift 2 ;;
    --site)      [ $# -ge 2 ] || usage; SITES+=("$2"); shift 2 ;;
    -f|--values) [ $# -ge 2 ] || usage; [ -f "$2" ] || { echo "No such values file: $2" >&2; exit 1; }
                 VALUES_ARGS+=(-f "$2"); shift 2 ;;
    --chart)     [ $# -ge 2 ] || usage; CHART="$2"; shift 2 ;;
    *)           usage ;;
  esac
done
[ ${#SITES[@]} -gt 0 ] || SITES=("${DEFAULT_SITES[@]}")
CA_DIR="${CA_DIR:-$HOME/argocd-tls}"
DAYS="${DAYS:-825}"                 # same lifetime as the Argo CD certificates

umask 077
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# Defaults for anything not given on the command line: the chart's naming values
# (values.yaml, then each -f file on top, like Helm)
read -r PROJECT SERVICE ENVIRONMENT < <(python3 - "$CHART/values.yaml" "${VALUES_ARGS[@]}" \
    "$PROJECT" "$SERVICE" "$ENVIRONMENT" <<'PY'
import sys, yaml
args = sys.argv[1:]
cli = args[-3:]
files = [args[0]] + [a for a in args[1:-3] if a != "-f"]
naming = {}
for f in files:
    naming.update((yaml.safe_load(open(f)) or {}).get("naming") or {})
print(*(c or str(naming.get(k, "")) for c, k in zip(cli, ("project", "service", "env"))))
PY
)

for SITE in "${SITES[@]}"; do
  NS="${PROJECT}-${SERVICE}-${SITE}-${ENVIRONMENT}"
  # activeSite=$SITE: render as the active site, so server_name includes the site-less hostname
  # too (a standby site leaves it out of server_name, but its certificate still needs it)
  SET_ARGS=(--set-string "naming.project=$PROJECT,naming.service=$SERVICE,naming.site=$SITE,naming.env=$ENVIRONMENT,activeSite=$SITE")

  # Render the chart for this site and read "<name> <secret> <dns names...>" from it
  # (name = Deployment, secret = its "tls" volume, dns names = its nginx server_name)
  helm template tls "$CHART" -n "$NS" "${VALUES_ARGS[@]}" "${SET_ARGS[@]}" > "$WORK/rendered.yaml"
  read -r NAME SECRET DNS < <(python3 - "$WORK/rendered.yaml" <<'PY'
import re, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
deploy = next(d for d in docs if d["kind"] == "Deployment")
spec = deploy["spec"]["template"]["spec"]
secret = next(v["secret"]["secretName"] for v in spec["volumes"] if v["name"] == "tls")
conf_cm = next(v["configMap"]["name"] for v in spec["volumes"] if v["name"] == "nginx-conf")
conf = next(d for d in docs if d["kind"] == "ConfigMap" and d["metadata"]["name"] == conf_cm)
print(deploy["metadata"]["name"], secret,
      re.search(r"^\s*server_name (.*);", conf["data"]["default.conf"], re.M).group(1))
PY
)
  read -r -a DNS_NAMES <<< "$DNS"
  [ -n "$NAME" ] && [ -n "$SECRET" ] && [ "${#DNS_NAMES[@]}" -gt 0 ] || { echo "Could not read names from the chart" >&2; exit 1; }

  # Local copies per namespace, so instances in different namespaces never overwrite each other
  OUT_DIR="$CA_DIR/$NS"
  KEY="$OUT_DIR/$NAME.key"
  CRT="$OUT_DIR/$NAME.crt"
  SANS="$(printf 'DNS:%s,' "${DNS_NAMES[@]}")"; SANS="${SANS%,}"
  echo
  echo "== $NS: issuing CN=${NAME} for: ${DNS_NAMES[*]}"

  cat > "$WORK/ext.cnf" <<CNF
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = ${SANS}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid, issuer
CNF

  # ECDSA P-256 key, CSR, then sign with the local CA
  openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/tls.key"
  openssl req -new -key "$WORK/tls.key" -subj "/CN=${NAME}" -out "$WORK/tls.csr"
  openssl x509 -req -in "$WORK/tls.csr" -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" \
    -CAserial "$CA_DIR/ca.srl" -days "$DAYS" -sha256 -extfile "$WORK/ext.cnf" -out "$WORK/tls.crt"

  openssl verify -CAfile "$CA_DIR/ca.crt" -x509_strict "$WORK/tls.crt"

  # Keep a local copy next to the other Argo CD certificates (key readable only by you)
  install -d -m 700 "$OUT_DIR"
  install -m 600 "$WORK/tls.key" "$KEY"
  install -m 644 "$WORK/tls.crt" "$CRT"

  # Namespace with the strictest Pod Security level
  kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
  kubectl label namespace "$NS" --overwrite \
    pod-security.kubernetes.io/enforce=restricted \
    pod-security.kubernetes.io/warn=restricted \
    pod-security.kubernetes.io/audit=restricted

  # Create or update the Secret (server cert + key; ca.crt for clients that read the Secret)
  kubectl create secret generic "$SECRET" -n "$NS" --type=kubernetes.io/tls \
    --from-file=tls.crt="$CRT" --from-file=tls.key="$KEY" --from-file=ca.crt="$CA_DIR/ca.crt" \
    --dry-run=client -o yaml | kubectl apply -f -

  echo
  openssl x509 -in "$CRT" -noout -subject -issuer -dates -ext subjectAltName
  echo "Secret ${NS}/${SECRET} is ready."
done
