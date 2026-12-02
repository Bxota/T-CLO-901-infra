#!/usr/bin/env bash
# Post-deployment check, run from the tailnet: from a team laptop with kubectl
# through OIDC as platform-admin, or on kube-1 with KUBECTL="sudo k3s kubectl".
#   1. waits until the platform Application tracks TAG, is Synced and Healthy,
#      and its last sync of TAG Succeeded (hooks included), and until root,
#      app-prod and app-stage are Synced and Healthy;
#   2. runs check-exposure.sh inside.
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

# read_states: reads the four Applications once. Sync and health leave hooks
# out, so platform also needs its last operation to be a Succeeded sync of TAG.
read_states() {
  local app s h
  IFS='|' read -r wanted compared sync health phase synced <<<"$(app_state platform \
    .spec.source.targetRevision .status.sync.comparedTo.source.targetRevision \
    .status.sync.status .status.health.status \
    .status.operationState.phase .status.operationState.syncResult.source.targetRevision)"
  state="tracks '${wanted:-?}' (compared '${compared:-?}'), sync '${sync:-?}', health '${health:-?}', last sync '${phase:-?}' of '${synced:-?}'"
  platform_ok=false
  if [ "$wanted" = "$tag" ] && [ "$compared" = "$tag" ] && [ "$sync" = Synced ] && [ "$health" = Healthy ] \
    && [ "$phase" = Succeeded ] && [ "$synced" = "$tag" ]; then platform_ok=true; fi
  others=()
  others_ok=true
  for app in root app-prod app-stage; do
    IFS='|' read -r s h <<<"$(app_state "$app" .status.sync.status .status.health.status)"
    others+=("$app|${s:-?}|${h:-?}")
    if [ "$s" != Synced ] || [ "$h" != Healthy ]; then others_ok=false; fi
  done
}

deadline=$((SECONDS + timeout))
while :; do
  read_states
  if $platform_ok && $others_ok; then break; fi
  # Automated sync does not retry a failed sync of the same revision.
  if [[ $phase == Failed || $phase == Error ]] && [ "$synced" = "$tag" ]; then break; fi
  if [ "$SECONDS" -ge "$deadline" ]; then break; fi
  if ! $platform_ok; then echo "wait: platform $state"; fi
  for o in "${others[@]}"; do
    IFS='|' read -r app s h <<<"$o"
    if [ "$s|$h" != "Synced|Healthy" ]; then echo "wait: $app sync '$s', health '$h'"; fi
  done
  sleep "$interval"
done

if $platform_ok; then
  ok "platform is Synced and Healthy on $tag, its sync Succeeded"
elif [[ $phase == Failed || $phase == Error ]] && [ "$synced" = "$tag" ]; then
  ko "platform sync of $tag ended in $phase: $state"
else
  ko "platform not Synced and Healthy on $tag after ${timeout}s: $state"
fi
for o in "${others[@]}"; do
  IFS='|' read -r app s h <<<"$o"
  if [ "$s|$h" = "Synced|Healthy" ]; then ok "$app is Synced and Healthy"; else ko "$app sync '$s', health '$h'"; fi
done

if bash scripts/check-exposure.sh inside; then ok "exposure from the tailnet"; else ko "exposure from the tailnet"; fi

if [ "$failures" -ne 0 ]; then echo "$failures check(s) failed" >&2; exit 1; fi
echo "deployment of $tag verified"
