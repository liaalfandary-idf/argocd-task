#!/usr/bin/env bash
# Make another site the ACTIVE one for a project/env: the one Traefik routes the site-less
# hostname to ({project}.{env}.{service}.localhost, or {project}.{service}.localhost for prod).
#
# Usage: scripts/set-active-site.sh <apps-file> <site> [--no-push] [--no-wait]
#   e.g. scripts/set-active-site.sh apps/lia-temp-set/np.yaml infra2
#        scripts/set-active-site.sh apps/lia-temp-set/np.yaml infra1      (switch back)
#
# GitOps: the active site lives in Git (`activeSite:` in the ApplicationSet's apps file), so the
# script edits that file, commits it and pushes it. The ApplicationSet then passes the new value
# to every site's Application, and on the next sync:
#   - the new active site's IngressRouteTCP adds HostSNI(<site-less hostname>), and its nginx
#     server_name adds the site-less hostname
#   - the old active site's IngressRouteTCP and nginx server_name drop it
# Every site's certificate always includes the site-less hostname, so no certificate is
# issued. The nginx config change rolls both sites' pods (no downtime: rolling update). The old
# site then answers 421 for the site-less hostname, so a browser still connected to it retries
# on a new connection, which Traefik routes to the new active site.
# (Patching the IngressRouteTCPs with kubectl would not last: Argo CD's selfHeal reverts it.)
#
#   --no-push  commit only (push yourself, e.g. after review)
#   --no-wait  don't wait for the cluster to follow
# Env: TIMEOUT (seconds to wait, default 420: the ApplicationSet and Argo CD each poll Git
#      every ~3 minutes), CA (default ~/argocd-tls/ca.crt)
set -euo pipefail

usage() { sed -n '5,7p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
PUSH=1 WAIT=1 ARGS=()
for a in "$@"; do
  case "$a" in
    --no-push) PUSH=0 ;;
    --no-wait) WAIT=0 ;;
    -*)        usage ;;
    *)         ARGS+=("$a") ;;
  esac
done
[ ${#ARGS[@]} -eq 2 ] || usage
FILE="${ARGS[0]}" NEW="${ARGS[1]}"
[ -f "$FILE" ] || { echo "No such apps file: $FILE" >&2; exit 1; }
TIMEOUT="${TIMEOUT:-420}"
CA="${CA:-$HOME/argocd-tls/ca.crt}"

# project env service current-active sites... (same defaults as the chart / ApplicationSet)
read -r PROJECT ENVIRONMENT SERVICE OLD SITES < <(python3 - "$FILE" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1])) or {}
sites = d.get("sites") or ["infra1", "infra2"]
# no activeSite in the file = the first site (the ApplicationSet uses the same default)
print(d["project"], d["env"], d.get("service", "nginx"), d.get("activeSite", sites[0]), " ".join(sites))
PY
)
read -r -a SITES <<< "$SITES"
[[ " ${SITES[*]} " == *" $NEW "* ]] || { echo "Site '$NEW' is not one of the sites in $FILE: ${SITES[*]}" >&2; exit 1; }

if [ "$ENVIRONMENT" = prod ]; then GLOBAL="$PROJECT.$SERVICE.localhost"; else GLOBAL="$PROJECT.$ENVIRONMENT.$SERVICE.localhost"; fi
echo "$PROJECT/$ENVIRONMENT: https://$GLOBAL/  active site $OLD -> $NEW"

# 1. Git: set activeSite in the apps file, commit, push
if [ "$OLD" = "$NEW" ] && grep -q '^activeSite:' "$FILE"; then
  echo "Already active in Git: nothing to commit."
else
  if grep -q '^activeSite:' "$FILE"; then
    sed -i "s/^activeSite:.*/activeSite: $NEW/" "$FILE"
  else
    [ -z "$(tail -c1 "$FILE")" ] || echo >> "$FILE"      # file may lack a final newline
    echo "activeSite: $NEW" >> "$FILE"
  fi
  DIR="$(dirname "$FILE")" BASE="$(basename "$FILE")"
  git -C "$DIR" add -- "$BASE"
  if [ "$OLD" = "$NEW" ]; then MSG="Set $PROJECT/$ENVIRONMENT active site explicitly: $NEW"
  else MSG="Switch $PROJECT/$ENVIRONMENT active site: $OLD -> $NEW"; fi
  git -C "$DIR" commit -q -m "$MSG" -- "$BASE"
  echo "Committed on branch $(git -C "$DIR" branch --show-current)."
  if [ "$PUSH" = 1 ]; then
    git -C "$DIR" push -q
    echo "Pushed. (The ApplicationSet must track this branch.)"
  else
    echo "Not pushed (--no-push): run 'git push' when ready."; exit 0
  fi
fi
[ "$WAIT" = 1 ] || exit 0

# 2. Wait until the cluster follows: only the new site's route has the site-less hostname
routes_ok() {
  local s ns match
  for s in "${SITES[@]}"; do
    ns="$PROJECT-$SERVICE-$s-$ENVIRONMENT"
    match="$(kubectl get ingressroutetcp "$SERVICE" -n "$ns" -o jsonpath='{.spec.routes[0].match}' 2>/dev/null || true)"
    if [ "$s" = "$NEW" ]; then [[ "$match" == *"HostSNI(\`$GLOBAL\`)"* ]] || return 1
    else [[ "$match" != *"HostSNI(\`$GLOBAL\`)"* ]] || return 1; fi
  done
}
echo "Waiting up to ${TIMEOUT}s for Argo CD to move the route (it polls Git every ~3 min)..."
END=$((SECONDS + TIMEOUT))
until routes_ok; do
  [ $SECONDS -lt $END ] || { echo "Timed out. Check: kubectl -n argocd get applicationset,applications" >&2; exit 1; }
  sleep 5
done
echo "Routes updated: only $PROJECT-$SERVICE-$NEW-$ENVIRONMENT routes $GLOBAL."

# 3. End to end: the page behind the site-less hostname names its site (<p class="eyebrow">site · env)
for _ in $(seq 1 10); do
  if curl -fsS --max-time 5 --cacert "$CA" "https://$GLOBAL/" | grep -q "eyebrow\">$NEW "; then
    echo "https://$GLOBAL/ is served by $NEW."; exit 0
  fi
  sleep 2
done
echo "Route moved, but https://$GLOBAL/ did not show site $NEW (check: curl -v --cacert $CA https://$GLOBAL/)" >&2
exit 1
