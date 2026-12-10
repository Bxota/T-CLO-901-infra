#!/usr/bin/env bash
# Every file of the Keycloak theme must be in the ConfigMap generator AND in the volume items
# of the Application (a ConfigMap cannot hold sub-folders, so both lists are written by hand),
# with the same key on both sides (a key missing from the ConfigMap keeps the pod in ContainerCreating),
# and the realm template must select the theme.
set -euo pipefail
cd "$(dirname "$0")/.."
kc=platform/identity/keycloak
while read -r f; do
  rel=${f#"$kc/"}
  grep -qF "=$rel" "$kc/kustomization.yaml" || { echo "not in configMapGenerator: $rel" >&2; exit 1; }
  grep -qF "path: ${rel#theme/}" "$kc/00-keycloak.application.yaml" || { echo "not in extraVolumes items: $rel" >&2; exit 1; }
done < <(find "$kc/theme" -type f -not -name .DS_Store)
gen=$(sed -n 's/^ *- \([^=]*\)=theme\/.*/\1/p' "$kc/kustomization.yaml" | sort)
items=$(sed -n 's/^ *- { key: \([^,]*\), path: .*/\1/p' "$kc/00-keycloak.application.yaml" | sort)
[ "$gen" = "$items" ] || { echo "ConfigMap keys differ from volume item keys:" >&2; diff <(echo "$gen") <(echo "$items") >&2; exit 1; }
grep -q '"loginTheme": "kubequest2"' playbooks/templates/kubequest2-realm.json.j2 || { echo "realm template lacks loginTheme" >&2; exit 1; }
echo "keycloak theme OK"
