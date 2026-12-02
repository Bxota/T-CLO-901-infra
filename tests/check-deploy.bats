#!/usr/bin/env bats
# check-deploy.sh against a fake kubectl and a fake curl.
# Fake kubectl: "$FAKE_APPS/<application>" holds one state line per call (the
# fields joined with '|'); the last line repeats, a missing file is NotFound.
# Fake curl: same map format as check-exposure.bats.

setup() {
  bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  cat > "$bin/kubectl" <<'EOF'
#!/usr/bin/env bash
app=""
while [ $# -gt 0 ]; do [ "$1" = application ] && app=$2; shift; done
f="$FAKE_APPS/$app"
[ -f "$f" ] || { echo "applications.argoproj.io \"$app\" not found" >&2; exit 1; }
head -1 "$f"
if [ "$(wc -l < "$f")" -gt 1 ]; then sed -i.bak 1d "$f"; fi
EOF
  cat > "$bin/curl" <<'EOF'
#!/usr/bin/env bash
url=${!#}; host=${url#https://}; host=${host%%/*}
code=$(awk -v h="$host" '$1 == h && $2 == "direct" {print $3}' "$FAKE_CURL_MAP")
printf '%s' "${code:-000}"
[ "${code:-000}" != 000 ]
EOF
  chmod +x "$bin/kubectl" "$bin/curl"
  PATH="$bin:$PATH"
  export FAKE_APPS="$BATS_TEST_TMPDIR/apps" FAKE_CURL_MAP="$BATS_TEST_TMPDIR/map"
  export TIMEOUT=5 INTERVAL=0
  mkdir -p "$FAKE_APPS"
  script="$BATS_TEST_DIRNAME/../scripts/check-deploy.sh"
  tag=v9.9.9
  echo "app.bxota.com direct 200" > "$FAKE_CURL_MAP"
  for s in grafana argocd headlamp dex keycloak app-stage; do echo "$s.bxota.com direct 302" >> "$FAKE_CURL_MAP"; done
}

# platform fields: targetRevision|comparedTo|sync|health|operation phase|tag of the last sync
platform_state() { printf '%s\n' "$@" > "$FAKE_APPS/platform"; }
healthy_apps() {
  platform_state "$tag|$tag|Synced|Healthy|Succeeded|$tag"
  for a in root app-prod app-stage; do echo "Synced|Healthy" > "$FAKE_APPS/$a"; done
}

@test "passes when platform is on the tag and every app is Synced and Healthy" {
  healthy_apps
  run bash "$script" "$tag"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok:   platform is Synced and Healthy on $tag"* ]]
  [[ "$output" == *"deployment of $tag verified"* ]]
}

@test "waits while Argo CD moves platform to the new tag and runs its hooks" {
  healthy_apps
  # A failed sync of the previous tag must not stop the wait; a hook still
  # running leaves sync and health green, which must not be enough.
  platform_state "v9.9.8|v9.9.8|Synced|Healthy|Succeeded|v9.9.8" \
    "$tag|v9.9.8|OutOfSync|Healthy|Failed|v9.9.8" \
    "$tag|$tag|Synced|Healthy|Running|$tag" \
    "$tag|$tag|Synced|Healthy|Succeeded|$tag"
  run bash "$script" "$tag"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^wait: platform' <<<"$output")" -eq 3 ]
  [[ "$output" == *"last sync 'Running' of '$tag'"* ]]
}

@test "fails while a sync hook of the tag is still running" {
  healthy_apps
  platform_state "$tag|$tag|Synced|Healthy|Running|$tag"
  TIMEOUT=0 run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: platform not Synced and Healthy on $tag after 0s"*"last sync 'Running'"* ]]
}

@test "fails at once when the sync of the tag failed" {
  healthy_apps
  platform_state "$tag|$tag|OutOfSync|Healthy|Failed|$tag"
  TIMEOUT=600 run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: platform sync of $tag ended in Failed"* ]]
  [ "$(grep -c '^wait:' <<<"$output")" -eq 0 ]
}

@test "fails after the timeout when platform stays Degraded" {
  healthy_apps
  platform_state "$tag|$tag|Synced|Degraded|Succeeded|$tag"
  TIMEOUT=0 run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: platform not Synced and Healthy on $tag after 0s"*"health 'Degraded'"* ]]
}

@test "fails when platform still tracks the previous tag" {
  healthy_apps
  platform_state "v9.9.8|v9.9.8|Synced|Healthy|Succeeded|v9.9.8"
  TIMEOUT=0 run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tracks 'v9.9.8'"* ]]
}

@test "waits for another Application that is still rolling out" {
  healthy_apps
  printf '%s\n' "OutOfSync|Progressing" "Synced|Progressing" "Synced|Healthy" > "$FAKE_APPS/app-stage"
  run bash "$script" "$tag"
  [ "$status" -eq 0 ]
  [[ "$output" == *"wait: app-stage sync 'OutOfSync', health 'Progressing'"* ]]
  [[ "$output" == *"ok:   app-stage is Synced and Healthy"* ]]
}

@test "fails when another Application is out of sync or missing" {
  healthy_apps
  echo "OutOfSync|Healthy" > "$FAKE_APPS/app-stage"
  rm "$FAKE_APPS/root"
  TIMEOUT=0 run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: app-stage sync 'OutOfSync', health 'Healthy'"* ]]
  [[ "$output" == *"FAIL: root sync '?', health '?'"* ]]
}

@test "fails when the exposure check from the tailnet fails" {
  healthy_apps
  sed -i.bak '/^dex.bxota.com /d' "$FAKE_CURL_MAP"
  run bash "$script" "$tag"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: dex.bxota.com answered 000"* ]]
  [[ "$output" == *"FAIL: exposure from the tailnet"* ]]
}

@test "KUBECTL may carry arguments" {
  healthy_apps
  KUBECTL="kubectl --request-timeout=5s" run bash "$script" "$tag"
  [ "$status" -eq 0 ]
}

@test "usage error on a malformed tag" {
  run bash "$script" 1.2.3
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
