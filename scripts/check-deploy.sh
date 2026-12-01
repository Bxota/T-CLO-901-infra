#!/usr/bin/env bash
# Post-deployment check, run from the tailnet: from a team laptop with kubectl
# through OIDC as platform-admin, or on kube-1 with KUBECTL="sudo k3s kubectl".
#   1. waits until the platform Application tracks TAG and is Synced and Healthy;
#   2. requires root, app-prod and app-stage to be Synced and Healthy;
#   3. runs check-exposure.sh inside.
# Usage: scripts/check-deploy.sh vX.Y.Z  (the platform tag just pushed)
# TIMEOUT (seconds, default 900) and INTERVAL (default 15) bound the wait.
# Every check is printed; the exit status is 1 if any failed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
read -ra kubectl <<<"${KUBECTL:-kubectl}"
timeout=${TIMEOUT:-900}
interval=${INTERVAL:-15}
failures=0

ok() { echo "ok:   $*"; }
ko() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

tag=${1:-}
if ! [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: $0 vX.Y.Z  (the platform tag to verify)" >&2
  exit 2
fi

# app_state APP JSONPATH-FIELDS...: the fields joined with '|', empty when the
# Application cannot be read.
app_state() {
  local app=$1 path="" f
  shift
  for f in "$@"; do path+="${path:+|}{$f}"; done
  "${kubectl[@]}" -n argocd get application "$app" -o "jsonpath=$path" || true
}

deadline=$((SECONDS + timeout))
while :; do
  IFS='|' read -r wanted compared sync health <<<"$(app_state platform \
    .spec.source.targetRevision .status.sync.comparedTo.source.targetRevision \
    .status.sync.status .status.health.status)"
  state="tracks '${wanted:-?}' (compared '${compared:-?}'), sync '${sync:-?}', health '${health:-?}'"
  if [ "$wanted" = "$tag" ] && [ "$compared" = "$tag" ] && [ "$sync" = Synced ] && [ "$health" = Healthy ]; then
    ok "platform is Synced and Healthy on $tag"
    break
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    ko "platform not Synced and Healthy on $tag after ${timeout}s: $state"
    break
  fi
  echo "wait: platform $state"
  sleep "$interval"
done

for app in root app-prod app-stage; do
  IFS='|' read -r sync health <<<"$(app_state "$app" .status.sync.status .status.health.status)"
  if [ "$sync" = Synced ] && [ "$health" = Healthy ]; then
    ok "$app is Synced and Healthy"
  else
    ko "$app sync '${sync:-?}', health '${health:-?}'"
  fi
done

if bash scripts/check-exposure.sh inside; then ok "exposure from the tailnet"; else ko "exposure from the tailnet"; fi

if [ "$failures" -ne 0 ]; then echo "$failures check(s) failed" >&2; exit 1; fi
echo "deployment of $tag verified"
