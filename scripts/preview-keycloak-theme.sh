#!/usr/bin/env bash
# Local preview of the Keycloak login theme, no Dex / Argo CD / cluster involved.
# Keycloak runs in dev mode (theme cache off): edit the files, refresh the browser.
# Mailpit catches the e-mails Keycloak sends ("forgot password"): see them on its web UI.
# Usage: scripts/preview-keycloak-theme.sh          (Ctrl-C to stop)
#        scripts/preview-keycloak-theme.sh --check  (CI: start, fetch the login / register / reset pages, assert, stop)
set -euo pipefail
cd "$(dirname "$0")/.."

APP=platform/identity/keycloak/00-keycloak.application.yaml
IMAGE=quay.io/keycloak/keycloak:$(sed -n 's/^ *tag: "\(.*\)"/\1/p' "$APP") # same tag as prod
[[ $IMAGE != *: ]] || { echo "no image tag found in $APP" >&2; exit 1; }
MAILPIT=axllent/mailpit:v1.34.1
PORT=${PORT:-8080}
MAIL_PORT=${MAIL_PORT:-8025}
NET=kc-theme-preview
TMP=$(mktemp -d)
chmod 755 "$TMP" # mktemp gives 700; Keycloak runs as another uid in the container (Linux CI)
cleanup() { docker rm -f kc-theme-preview kc-theme-mailpit >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; rm -rf "$TMP"; }
trap cleanup EXIT
docker rm -f kc-theme-preview kc-theme-mailpit >/dev/null 2>&1 || true

# Same realm as prod, throw-away client secret, plus what prod does not enable (preview only):
# register, reset password, remember me, a password policy, and SMTP to Mailpit.
sed 's/{{ dex_client_secret }}/preview/' playbooks/templates/kubequest2-realm.json.j2 \
  | jq '.registrationAllowed=true | .resetPasswordAllowed=true | .rememberMe=true
        | .passwordPolicy="length(12) and upperCase(1) and digits(1) and specialChars(1) and notUsername"
        | .smtpServer={host:"kc-theme-mailpit", port:"1025", from:"noreply@kubequest.local", fromDisplayName:"KubeQuest"}' \
  > "$TMP/kubequest2-realm.json"

docker network create "$NET" >/dev/null 2>&1 || true
docker run -d --rm --name kc-theme-mailpit --network "$NET" -p "127.0.0.1:$MAIL_PORT:8025" "$MAILPIT" >/dev/null

cat <<MSG
Login page : http://localhost:$PORT/realms/kubequest2/protocol/openid-connect/auth?client_id=account-console&redirect_uri=http://localhost:$PORT/realms/kubequest2/account/&response_type=code&scope=openid&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256
             (alice-admin / ChangeMe-Admin1!)
Error page : http://localhost:$PORT/realms/kubequest2/login-actions/authenticate?client_id=account-console&tab_id=x
Also from the login page: "Mot de passe oublié ?" and "Créer un compte".
E-mails    : http://localhost:$MAIL_PORT
MSG

# Loopback only: the admin console is admin/admin.
RUN=(docker run --rm --name kc-theme-preview --network "$NET" -p "127.0.0.1:$PORT:8080" \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin -e KC_BOOTSTRAP_ADMIN_PASSWORD=admin \
  -v "$TMP:/opt/keycloak/data/import:ro" \
  -v "$PWD/platform/identity/keycloak/theme:/opt/keycloak/themes/kubequest2:ro" \
  "$IMAGE" start-dev --import-realm)

if [ "${1:-}" != "--check" ]; then "${RUN[@]}"; exit; fi

# --check: a template that Keycloak cannot render answers 500 and has no "kq-layout" in it.
"${RUN[@]:0:2}" -d "${RUN[@]:2}" >/dev/null
BASE=http://localhost:$PORT/realms/kubequest2
for _ in $(seq 60); do curl -sf -o /dev/null "$BASE/.well-known/openid-configuration" && break; sleep 3; done
JAR=$TMP/jar
fetch() { curl -s -c "$JAR" -b "$JAR" -o "$TMP/page.html" -w '%{http_code}' "$@"; }
expect() { # name, status, text, [wanted status]: the page must contain "kq-layout" and the text
  [ "$2" = "${4:-200}" ] && grep -q kq-layout "$TMP/page.html" && grep -q "$3" "$TMP/page.html" \
    || { echo "FAIL $1 (HTTP $2)" >&2; docker logs kc-theme-preview 2>&1 | grep -i "error\|freemarker" | tail -5 >&2; docker rm -f kc-theme-preview >/dev/null; exit 1; }
  echo "ok   $1"
}
link() { grep -o "href=\"[^\"]*$1[^\"]*\"" "$TMP/page.html" | head -1 | sed 's/^href="//;s/"$//;s/&amp;/\&/g'; }
LOGIN="$BASE/protocol/openid-connect/auth?client_id=account-console&redirect_uri=http://localhost:$PORT/realms/kubequest2/account/&response_type=code&scope=openid&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
expect login "$(fetch "$LOGIN")" 'id="kc-login"'
expect register "$(fetch "http://localhost:$PORT$(link registration)")" 'id="kc-register-form"'
fetch "$LOGIN" >/dev/null
expect reset-password "$(fetch "http://localhost:$PORT$(link reset-credentials)")" 'Envoyer le lien'
# Submit the reset form: our "check your e-mails" screen depends on Keycloak's success message text.
fetch "$LOGIN" >/dev/null; fetch "http://localhost:$PORT$(link reset-credentials)" >/dev/null
ACTION=$(grep -o 'action="[^"]*"' "$TMP/page.html" | head -1 | sed 's/^action="//;s/"$//;s/&amp;/\&/g')
expect reset-sent "$(fetch --data-urlencode username=alice-admin "$ACTION")" 'kq-sent'
rm -f "$JAR" # no session cookie: Keycloak shows its "login cookie not found" error page
expect error "$(fetch "$BASE/login-actions/authenticate?client_id=account-console&tab_id=x")" 'kq-error-page' 400
