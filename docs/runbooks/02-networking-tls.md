# 2. Networking and TLS runbook

> Operational companion to the [networking and TLS design](../../../T-CLO-901/docs/superpowers/specs/2026-09-18-kube-design/02-networking-tls.md). It defines the public route contract and the commands for validating and promoting public certificates.

## Scope and prerequisites

This runbook consumes two Gateways in namespace `envoy-gateway-system`: `public-gateway` (fixed public IP `15.224.195.86`, only `app.bxota.com`) and `internal-gateway` (kube-1's Tailscale IP `100.89.166.31`, tailnet only: `grafana`, `argocd`, `headlamp`, `dex`, `keycloak`, `app-stage`). Every name lives in the OVHcloud `bxota.com` zone, as A records to one of these two IPs (see DNS-01 with OVHcloud below).

Before Argo CD reconciles the platform Kustomization, confirm that the AWS public security group permits inbound **TCP 80 and TCP 443** for this entry point. HTTP-01 validation reaches the public HTTP listener on port 80; HTTPS uses port 443. Do not change security groups from this runbook.

The k3s server must include `--kube-apiserver-arg=service-node-port-range=80-32767` in its install configuration (see the cluster initialization runbook). The default NodePort range excludes 80/443. The public Gateway owns these two NodePorts; keep Traefik and `servicelb` disabled and do not allocate either port to another Service.

Envoy's generated Service uses `externalTrafficPolicy: Cluster`: traffic arriving at `kube-1`'s NodePort can reach Envoy endpoints on the workers. `kube-1` is tainted and need not host an Envoy pod. Published URLs use standard HTTPS, for example `https://app.bxota.com/`. The internal Gateway has no NodePort: its Envoy Service is ClusterIP with kube-1's Tailscale IP as `externalIP` (`platform/networking/35-internal-gateway.yaml`).

## Clean-cluster GitOps bootstrap

The parent Argo CD Application owns `platform/networking` and lets the child Applications install their Helm releases. Do not apply these resources directly. The sync order is:

| Wave | Resources |
| --- | --- |
| `-3` | Controller namespaces |
| `-2` | Envoy Gateway Application, including Gateway API and Envoy Gateway CRDs |
| `-1` | cert-manager Application, including its CRDs and enabled Gateway API support |
| `0` | Both EnvoyProxies and GatewayClasses (public, internal), both ClusterIssuers |
| `1` | Public and internal Gateways, both Certificates |

The section-3 parent must assess child Application health and wait for each controller release to finish before advancing its wave; merely creating a child Application does not mean its CRDs are installed. Gateway API CRDs must be present **before cert-manager starts**, because it discovers Gateway API support at startup.

Every first-party resource whose CRD is installed by a child Application (EnvoyProxy, GatewayClass, Gateway, both ClusterIssuers, and all Certificates) carries `argocd.argoproj.io/sync-options: SkipDryRunOnMissingResource=true`. This allows the clean-cluster parent sync to get past its initial dry-run before the child apps install those CRDs; the wave and child-health gates still control actual reconciliation.

The Gateway and Certificates deliberately share wave `1`. The Gateway may initially observe missing TLS Secrets while cert-manager creates them. Its HTTP listener permits the solver routes to converge; waiting for Gateway health in an earlier wave would block the Certificates needed to make HTTPS healthy.

If cert-manager was started before the Gateway API CRDs existed, first let the Envoy Gateway Application finish syncing, then restart only the cert-manager controller so it discovers them:

```bash
kubectl wait --for=condition=Established crd/gateways.gateway.networking.k8s.io crd/httproutes.gateway.networking.k8s.io --timeout=2m
kubectl -n cert-manager rollout restart deployment/cert-manager
kubectl -n cert-manager rollout status deployment/cert-manager --timeout=2m
```

## Inspect the public Gateway

```bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

kubectl get gatewayclass public-envoy
kubectl -n envoy-gateway-system get gateway -o wide   # public-gateway and internal-gateway
kubectl -n envoy-gateway-system describe gateway public-gateway
kubectl -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=public-gateway \
  -o custom-columns=NAME:.metadata.name,TYPE:.spec.type,POLICY:.spec.externalTrafficPolicy,PORTS:.spec.ports[*].port,NODEPORTS:.spec.ports[*].nodePort
kubectl -n argocd get applications.argoproj.io
```

The generated Service must show type `NodePort`, policy `Cluster`, service ports `80,443`, and NodePorts `80,443`. After certificate issuance converges, the Gateway must report `Programmed=True`. Its `https` listener terminates TLS and accepts routes from all namespaces, so application namespaces do **not** require a `ReferenceGrant`.

## Route contract

Each owning section creates exactly one `gateway.networking.k8s.io/v1` `HTTPRoute` for its row after its Service is available. This runbook deliberately creates no user routes: the owning sections and the app chart hold those manifests.

| Consumer | Hostname | Gateway | Namespace |
| --- | --- | --- | --- |
| Laravel (prod) | app.bxota.com | public-gateway | app |
| Laravel (stage) | app-stage.bxota.com | internal-gateway | app-stage |
| Headlamp | headlamp.bxota.com | internal-gateway | headlamp |
| Grafana | grafana.bxota.com | internal-gateway | monitoring |
| Argo CD | argocd.bxota.com | internal-gateway | argocd |
| Dex | dex.bxota.com | internal-gateway | identity |
| Keycloak | keycloak.bxota.com | internal-gateway | identity |

Every route uses its row's hostname and this parent reference, with the row's Gateway:

```yaml
parentRefs:
  - name: public-gateway   # or internal-gateway
    namespace: envoy-gateway-system
    sectionName: https
```

`internal-gateway` only accepts routes from the namespaces listed in its listener selector (`monitoring`, `headlamp`, `argocd`, `identity`, `app-stage`); a new internal consumer must be added there. Do not attach user routes to the public HTTP listener; it only redirects to HTTPS (`32-https-redirect.yaml`) and carries cert-manager's temporary HTTP-01 solver routes.

## Reconcile and inspect staging TLS

The root networking Kustomization initially selects `overlays/staging`, which binds the Certificates to `letsencrypt-staging`. Render locally for inspection, then let Argo CD reconcile the committed configuration and wait for the networking-related Applications to be `Synced` and `Healthy`:

```bash
kubectl kustomize platform/networking
kubectl -n argocd get applications.argoproj.io \
  -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status
kubectl get clusterissuer letsencrypt-staging letsencrypt-production
kubectl -n envoy-gateway-system get gateway,certificate
kubectl -n envoy-gateway-system wait --for=condition=Ready certificate \
  -l networking.kubequest2.io/certificate=public --timeout=10m
kubectl -n envoy-gateway-system describe gateway public-gateway
kubectl -n envoy-gateway-system describe certificate app-certificate
kubectl -n envoy-gateway-system get orders.acme.cert-manager.io,challenges.acme.cert-manager.io
kubectl get httproute -A
```

Both Certificates (`app-certificate`, `internal-certificate`) should become `Ready=True`; inspect `describe certificate`, then its associated Order and Challenge when it does not. Inspect the Gateway listener status for listener or reference errors, and inspect each HTTPRoute's `Accepted` and `ResolvedRefs` conditions after its owning section supplies it.

Validate staging connectivity only after the Laravel HTTPRoute exists. `--insecure` is **staging-only**, because Let's Encrypt staging certificates are intentionally untrusted:

```bash
curl --insecure -I https://app.bxota.com/
```

The expected Laravel response is `200`, `301`, or `302`. A staging Certificate may show an untrusted browser chain; that is expected for Let's Encrypt staging and must not be used as production acceptance.

## Production promotion

Promote only after staging validation succeeds and every relevant Argo CD Application is `Synced` and `Healthy`. Change only the root `platform/networking/kustomization.yaml` resource entry from `overlays/staging` to `overlays/production`, then commit the exact promotion intent:

```bash
git add platform/networking/kustomization.yaml
git commit -m "feat: promote public TLS certificates to letsencrypt production"
```

After Argo CD reconciles, repeat the Gateway, Certificate, Order, Challenge, and HTTPRoute inspections above and wait for both Certificates to become `Ready=True`. Verify production with trusted TLS checks:

```bash
curl -I https://app.bxota.com/
openssl s_client -connect app.bxota.com:443 -servername app.bxota.com \
  -verify_hostname app.bxota.com -verify_return_error </dev/null
# internal names: from a machine on the tailnet
curl -I https://argocd.bxota.com/
```

Production acceptance requires the expected HTTP status and OpenSSL output containing `Verify return code: 0 (ok)`; never use `--insecure` for this check.

## Rollback

If production issuance or public validation fails, revert only the same root Kustomization resource entry from `overlays/production` to `overlays/staging` and commit that inverse path change. Wait for Argo CD to return the networking Applications to `Synced` and `Healthy`, then repeat the staging checks.

Never delete ACME account keys and never churn Certificate resources to force another issuance. Preserve them so cert-manager can reconcile normally and so certificate-rate limits are not needlessly consumed.

## DNS-01 with OVHcloud

`bxota.com` is hosted by OVHcloud (`dns111.ovh.net`, `ns111.ovh.net`). The internal names (`grafana`, `argocd`, `headlamp`, `dex`, `keycloak`, `app-stage`) resolve to kube-1's Tailscale IP, which Let's Encrypt cannot reach: `internal-certificate` proves ownership with a TXT record, written through the OVH API by `cert-manager-webhook-ovh` (`platform/networking/25-ovh-webhook.application.yaml`, solver `ovh`, group `acme.bxota.com`). `app.bxota.com` keeps HTTP-01 through `public-gateway`.

### Create the OVH API token

At <https://eu.api.ovh.com/createToken/>, with the account that owns the zone, grant exactly:

```text
GET    /domain/zone/bxota.com/*
POST   /domain/zone/bxota.com/*
DELETE /domain/zone/bxota.com/*
```

Note the application key, application secret and consumer key.

### Seal the credentials

```sh
kubectl -n cert-manager create secret generic ovh-credentials --dry-run=client -o yaml \
  --from-literal=applicationKey="$OVH_APPLICATION_KEY" \
  --from-literal=applicationSecret="$OVH_APPLICATION_SECRET" \
  --from-literal=applicationConsumerKey="$OVH_CONSUMER_KEY" \
  | kubeseal --cert sealed-secrets/pub-cert.pem --format yaml \
  > platform/networking/22-ovh-credentials.sealedsecret.yaml
```

Then put back the `argocd.argoproj.io/sync-wave: "-1"` and `SkipDryRunOnMissingResource=true` annotations that kubeseal does not write. `26-ovh-webhook-rbac.yaml` lets the webhook's ServiceAccount read only this Secret.

### Verify

```sh
kubectl -n cert-manager get pods -l app.kubernetes.io/name=cert-manager-webhook-ovh
kubectl get apiservice v1alpha1.acme.bxota.com
kubectl -n envoy-gateway-system get certificate internal-certificate
kubectl get challenges -A   # empty once the order is valid
```

### Force a renewal

**Never delete the Secret `internal-tls` (or `app-tls`) to force a renewal.** The Gateway listener then has no certificate until the new one is issued: on 2026-12-04 this took Argo CD, Grafana, Headlamp, Dex and Keycloak down for about ten minutes, and it lasts as long as issuance fails. A renewal triggered properly keeps the current certificate served until the new one is ready.

```sh
cmctl renew -n envoy-gateway-system internal-certificate
```

`cmctl` is not installed on `kube-1`. Without it, set the `Issuing` condition that `cmctl renew` sets:

```sh
kubectl -n envoy-gateway-system patch certificate internal-certificate --subresource status --type json -p '[
  {"op":"add","path":"/status/conditions/-","value":{"type":"Issuing","status":"True","reason":"ManualTrigger",
   "message":"Certificate re-issuance manually triggered","lastTransitionTime":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'"}}]'
kubectl -n envoy-gateway-system get certificate internal-certificate -w   # READY True again once issued
```

### Remove the IONOS webhook left behind

Done on the cluster on 2026-12-04; kept for a rebuild from an older state.

The former `cert-manager-webhook-ionos` Application had no Argo CD finalizer: pruning it leaves its resources in the cluster. Its APIService `v1alpha1.acme.fabmade.de` would then point to a Service with no endpoints, which breaks API discovery (kubectl warnings, namespace deletion stuck). Once the OVH webhook is healthy:

```sh
kubectl delete apiservice v1alpha1.acme.fabmade.de
kubectl -n cert-manager delete deploy,svc,sa,certificate,issuer -l release=cert-manager-webhook-ionos
kubectl delete clusterrole,clusterrolebinding -l release=cert-manager-webhook-ionos
kubectl -n kube-system delete rolebinding -l release=cert-manager-webhook-ionos
kubectl -n cert-manager delete secret ionos-secret cert-manager-webhook-ionos-ca cert-manager-webhook-ionos-webhook-tls
```

## Troubleshooting

| Symptom | Checks and corrective action |
| --- | --- |
| NodePort cannot be reached | Confirm the public security group admits inbound TCP `80` and `443`, the k3s server uses `--kube-apiserver-arg=service-node-port-range=80-32767`, and Envoy's Service exposes those NodePorts with `externalTrafficPolicy: Cluster`. Confirm ready Envoy endpoints exist on workers; `kube-1` need not host Envoy. |
| Gateway is not Programmed | Run `kubectl -n envoy-gateway-system describe gateway public-gateway`; check GatewayClass/Envoy Gateway controller status and the HTTPS listener certificate references. |
| Certificate remains pending | Run `kubectl -n envoy-gateway-system describe certificate <name>`, then inspect `orders.acme.cert-manager.io` and `challenges.acme.cert-manager.io` in that namespace. Confirm the HTTP listener and public port `80` remain reachable for HTTP-01. If cert-manager started before Gateway API CRDs were installed, use the controller restart procedure above. |
| HTTPRoute is not accepted | Run `kubectl -n <namespace> describe httproute <name>`; verify the exact HTTPS parent reference, hostname, Service name, port, and `Accepted`/`ResolvedRefs` conditions. No cross-namespace `ReferenceGrant` is needed. |
| Browser warns after staging issuance | Expected: staging's chain is untrusted. Promote only after staging behavior is otherwise validated, then require `Verify return code: 0 (ok)` from the production OpenSSL check. |
| Argo state does not converge | Check `kubectl -n argocd get applications.argoproj.io`, application events, and the rendered `platform/networking` Kustomization before changing certificates or account keys. |

### DNS-01 issuance

- **Order stuck `pending` after a solver change.** An Order created with the former solver keeps its old Challenges, and their cleanup fails once that solver's credentials are gone (`Error cleaning up challenge: … failed to load secret "cert-manager/ionos-secret"`): the finalizer then blocks them for good. Remove the finalizer of those Challenges only, then delete the CertificateRequest so cert-manager starts a fresh Order with the current solver. The served certificate stays in place meanwhile:

  ```sh
  kubectl get challenges -A -o wide        # note the ones whose REASON names the former solver
  kubectl -n envoy-gateway-system patch challenge <name> --type merge -p '{"metadata":{"finalizers":[]}}'
  kubectl -n envoy-gateway-system delete certificaterequest <certificate>-<n>
  ```

- **DNS-01 challenge `Waiting for DNS-01 challenge propagation`.** Normal for a few minutes. Compare the OVH authoritative server and a public resolver: `dig +short TXT _acme-challenge.grafana.bxota.com @dns111.ovh.net` then `@1.1.1.1`. Empty on `dns111.ovh.net` means the webhook did not write the record: read `kubectl -n cert-manager logs deploy/cert-manager-webhook-ovh` and check the OVH token rights.
