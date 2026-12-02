# 9. CI/CD runbook

> This page covers the CI added on top of `lint.yml` and `pin-release.yml`: the security scan of the platform manifests, action versions and dependency updates, the Ansible provisioning smoke test and the post-deployment check. The release flow itself (tag → pin → Argo CD) is in [08-release-process.md](08-release-process.md).

| Workflow | Trigger | What it shows | Fails the build? |
| --- | --- | --- | --- |
| `security-scan.yml` | pull request, push to `main`, Monday 06:23 UTC, manual | Trivy misconfigurations of the rendered platform, in the Security tab | No (report mode) |
| Dependabot (`.github/dependabot.yml`) | Monday | pull requests that bump the action tags | n/a |
| Renovate (`renovate.json`) | Monday, once the app is installed | pull requests that bump the upstream chart versions | n/a |
| `ansible-smoke.yml` | pull request touching `server.yml` or its stubs, Monday 05:41 UTC, manual | `server.yml` brings up a Ready k3s control plane and is idempotent | Yes |
| `post-deploy.yml` | after a successful `pin-release`, manual | from the internet, only `app.bxota.com` answers | Yes |
| `scripts/check-deploy.sh` (by hand, from the tailnet) | after a platform release | `platform` Synced and Healthy on the new tag with a Succeeded sync (hooks included), the other Applications Synced and Healthy, internal hostnames answer | n/a |

## Security scan of the platform manifests

`security-scan.yml` follows the app repo's `security-scan.yml`:

1. `kustomize build platform` (kustomize 5.4.3, as in `lint.yml`) writes `rendered/platform.yaml`;
2. Trivy `config` (Kubernetes checks, HIGH and CRITICAL) prints a table to the job summary and the `trivy-config` artifact;
3. the same scan in SARIF format is uploaded to **Security → Code scanning**, category `trivy-platform-config`. Pull requests from forks skip the upload: their token is read-only.

It is a report, not a gate (`exit-code: '0'`). Set `exit-code: '1'` on the table step once the baseline is clean.

Versions: `aquasecurity/trivy-action` referenced by its `v0.36.0` tag, and Trivy itself pinned to v0.76.2 through `TRIVY_VERSION`. trivy-action v0.36.0 would otherwise install Trivy v0.70.0, which is affected by GHSA-q3fv-x8vg-qqm4, GHSA-mcj4-mphf-j9ff and GHSA-8rc5-4fr6-64pw. Never go below trivy-action v0.35.0: earlier tags were part of the March 2026 Trivy supply-chain compromise (GHSA-69fq-xp46-6x23).

### Current baseline

Three HIGH findings, all on the `monitoring/efs-bootstrap-loki` Job (sync wave 2, creates the Loki directory on the shared EFS):

| Check | Finding | Why it is there |
| --- | --- | --- |
| KSV-0014 | container `mkdir` has no `readOnlyRootFilesystem: true` | it only writes to the EFS volume, so the flag could be set |
| KSV-0118 (×2) | Job and container use the default security context | the Job runs `chown 10001:10001` on the NFS export, which needs root |

Fixing them means giving the Job an explicit security context (root, `readOnlyRootFilesystem`, all capabilities dropped except `CHOWN`, `FOWNER` and `DAC_OVERRIDE`) and checking that the EFS bootstrap still works. That is a platform change, out of scope for the CI work.

### Run it locally

```bash
mkdir -p /tmp/render && kustomize build platform > /tmp/render/platform.yaml
trivy config --severity HIGH,CRITICAL /tmp/render
```

On GitHub: **Actions → Security scan (platform manifests)** for the summary, **Security → Code scanning** with the `trivy-platform-config` category for the alerts.

### Limits

- Only the manifests in this repo are scanned. The workloads of the upstream charts that Argo CD Applications deploy (kube-prometheus-stack, Keycloak, Loki, Alloy, Headlamp, Dex, Envoy Gateway, cert-manager, Sealed Secrets, the IONOS webhook) are not rendered by `kustomize build`, so Trivy never sees them. Next step: render each Application's chart with its `valuesObject`, as `scripts/check-memory-resources.py` already does for four of them, and scan that output as well.
- SARIF locations point to `rendered/platform.yaml`, which only exists inside the job. Use the resource kind and name in the alert to find the source under `platform/`.
- No Checkov: one scanner, the same one as the app repo.

## Action versions and dependency updates

Workflows reference actions by release tag, as the repository did before this work: a major tag for most (`actions/checkout@v4`, `actions/setup-python@v5`, `actions/upload-artifact@v4`, `github/codeql-action/upload-sarif@v4`), an exact tag for `azure/setup-helm@v4.3.0` and `aquasecurity/trivy-action@v0.36.0`.

A tag can be moved to other code; a commit SHA cannot. That is how the March 2026 Trivy compromise (GHSA-69fq-xp46-6x23) reached workflows that used `aquasecurity/trivy-action@<tag>`. Referencing tags keeps that exposure; pinning a full commit SHA (`owner/repo@<sha> # vX.Y.Z`) would remove it, and Dependabot updates both forms.

### Dependabot (GitHub Actions)

`.github/dependabot.yml` checks the `github-actions` ecosystem every Monday. On a major tag such as `@v4`, it only proposes the next major (`@v5`): minor and patch releases reach the workflows through the moving tag, without a pull request. On an exact tag such as `@v4.3.0`, it proposes every new release: minor and patch bumps grouped in one pull request, each major bump in its own. Commits are titled `ci(deps): …`.

A new release is only proposed once it is 7 days old (`cooldown.default-days`; GitHub Actions supports no per-semver cooldown). This only delays Dependabot's pull requests: a release published behind a major tag the workflows already use, `@v4` for example, is used at once. Security updates skip the cooldown.

A Dependabot pull request runs `lint.yml` and `security-scan.yml` like any other. Read the action's release notes before merging a major bump.

### Renovate (Helm charts in Argo CD Applications)

Dependabot cannot read Argo CD Applications, so `renovate.json` covers the upstream chart versions (`spec.source.targetRevision`) with the `argocd` manager only:

- scope: `platform/**/*.application.yaml`, which is the ten upstream charts (Dex, Keycloak, Envoy Gateway, cert-manager, IONOS webhook, kube-prometheus-stack, Loki, Alloy, Headlamp, Sealed Secrets);
- out of scope on purpose: `platform/apps/` (the `platform` tag belongs to `pin-release`, the app chart ranges follow the app repo releases) and `argocd/apps/root.yaml`;
- schedule: Monday before 06:00, Conventional Commit titles (`chore(deps): update helm release …`);
- quarantine: `minimumReleaseAge: 7 days`, like the Dependabot cooldown. It needs a release date: the Helm repositories and Docker Hub publish one, quay.io does not. `minimumReleaseAgeBehaviour: timestamp-optional` lets cert-manager (`quay.io/jetstack/charts`) through without the wait instead of holding it forever.

Renovate stays inactive until the [Renovate GitHub App](https://github.com/apps/renovate) is installed on the repository by an owner. `renovate.json` is already on `main`, so there is no onboarding PR: Renovate opens update PRs and the "Dependency Dashboard" issue directly.

A chart bump changes what Argo CD deploys as soon as the next platform tag is pinned. Review it like a platform change. `lint.yml` re-renders four of these charts at the new version (Keycloak, kube-prometheus-stack, Loki, Alloy; `scripts/check-memory-resources.py`) and checks their memory budgets. The other six get no rendered check.

### Verify

```bash
# the action references in use, and how often
grep -hoE 'uses: [^ ]+' .github/workflows/*.yml | sort | uniq -c
# the commit a tag points to right now (annotated tags dereferenced with ^{})
git ls-remote https://github.com/actions/checkout 'refs/tags/v4' 'refs/tags/v4^{}'
```

On GitHub: **Insights → Dependency graph → Dependabot** lists the last update runs.

### Limits

- The binaries that `lint.yml` and `security-scan.yml` download with `curl` (kustomize, yq, promtool) and the Trivy version in `TRIVY_VERSION` are not tracked by either bot. Bump them by hand, or add Renovate `customManagers` later.
- The actions inside `aquasecurity/trivy-action` (`setup-trivy`, `actions/cache`) are pinned by SHA upstream, not by this repo.

## Ansible provisioning smoke test

The subject requires a cluster that can be torn down and rebuilt with Ansible. `ansible-smoke.yml` runs `playbooks/server.yml` the way `kube-1` does, with `connection: local` and `become`, on a fresh GitHub-hosted runner (an Ubuntu VM with systemd and passwordless sudo):

1. installs `ansible-core` 2.20.11 on Python 3.12;
2. replaces Tailscale with the stubs in `tests/fixtures/` (a runner cannot join the tailnet):
   - `tailscale-stub.sh` becomes `/usr/bin/tailscale`. It reports `BackendState: Running` and the tailnet IP `100.64.0.1`, so the play skips both the install script and `tailscale up`;
   - `tailscaled.service` is a unit that only sleeps, so "Start tailscaled" has something to start;
3. refreshes the apt package lists, then runs `server.yml` with `-e nfs_client_package=nfs-common` (the Ubuntu name of `nfs-utils`). Without the refresh, apt would use the lists baked into the runner image, and a package replaced on the mirror since then fails with a 404 that looks like a regression of `server.yml`;
4. checks that the single node is `Ready` and carries `node-role.kubernetes.io/control-plane:NoSchedule`, that kube-apiserver started with the OIDC flags from `config.yaml`, and that `/readyz` passes;
5. checks that Traefik and servicelb stay disabled. Looking for their workloads right after the play proves nothing: with Traefik enabled, k3s first writes a manifest and a HelmChart, and the Deployment only appears about 20 seconds after the node is Ready. servicelb creates nothing until a `LoadBalancer` Service exists. So the step:
   - waits up to 60 seconds for `/var/lib/rancher/k3s/server/manifests/traefik.yaml` to disappear, and fails if it does not. k3s writes every bundled manifest at startup, Traefik's included, then deletes the disabled ones a few seconds later (about 4 s after the node is Ready on k3s v1.37.2); an enabled Traefik keeps its file. Checking for the file once, right after the play, fails on a correct cluster: that is what happened on the first run of this step on pull request #60. It then fails if the `traefik` HelmChart exists;
   - creates a `LoadBalancer` Service and fails if, within 30 seconds, an `svclb-*` DaemonSet appears or the Service gets an ingress address, then deletes it before the replay.

   The step was run, as written, on fresh k3s v1.37.2 containers started with the play's own `config.yaml` and checked as soon as the node was Ready: it passes with the play's settings, fails after the 60-second wait when Traefik is re-enabled, and fails within 6 seconds when servicelb is re-enabled;
6. replays the play and fails unless the recap says `changed=0`: the idempotency promised in the README.

On failure, the last 200 lines of the k3s journal are printed.

The only change to the play itself is that the NFS client task uses `ansible.builtin.package` with `nfs_client_package` (default `nfs-utils`) instead of `ansible.builtin.dnf`. On Amazon Linux 2023 this resolves to dnf and installs the same package.

It runs on pull requests that touch `server.yml`, the stubs or the workflow, every Monday, and on demand. The weekly run matters because `server.yml` installs whatever k3s release `get.k3s.io` currently ships, exactly as on the lab. An upstream change that breaks the play shows up before the next rebuild, not during the defence.

### Run it locally

The full run installs k3s system-wide, so do it in a throwaway VM, never on a workstation. Without a VM:

```bash
ansible-playbook --syntax-check playbooks/server.yml
bats tests        # k3s-config.bats renders the config.yaml written by server.yml
```

### Limits

- Ubuntu, not Amazon Linux 2023: package names, SELinux and the dnf path are not exercised. A privileged AL2023 container with systemd would be closer, but much more fragile than a runner VM.
- `ansible-core` 2.20.11 from PyPI, whereas the nodes install the Amazon Linux `ansible-core` package with `dnf`.
- Tailscale is stubbed: the `tailscale up` path (auth key, tags, SSH) is never run.
- `agent.yml` is not run. A single runner cannot host a second node, and the join is already proven every time the lab cluster is rebuilt.
- `dex.bxota.com` is only reachable on the tailnet, so the runner cannot reach the OIDC issuer. kube-apiserver starts anyway, because the issuer is fetched in the background: the `server-play` job passed this way on pull request #60. OIDC logins themselves are out of scope here.

## Post-deployment check

The cluster cannot be reached from a GitHub-hosted runner: Argo CD, the Kubernetes API and every internal hostname are served on the tailnet only, and the instances have no public SSH. Verifying a deployment therefore takes two pieces, one per side of the tailnet.

| Option | Verdict |
| --- | --- |
| Self-hosted runner on `kube-1` | Rejected. The repository is public: any pull request could run code on a cluster node. |
| GitHub-hosted runner joining the tailnet (`tailscale/github-action`) | Possible, not enabled. It needs a Tailscale OAuth client, an ACL tag for CI and read-only Kubernetes credentials stored as GitHub secrets: a standing path from CI into the cluster, for a bonus. |
| Script run from the tailnet + public check from a runner | Chosen. No secret, no new access path. |

### From the tailnet: `scripts/check-deploy.sh`

Run it after a platform release, from a team laptop on the tailnet with `kubectl` logged in through OIDC as a `platform-admin` (the `developer` and `viewer` groups cannot read the `argocd` namespace):

```bash
scripts/check-deploy.sh v1.3.6                 # the tag you just pushed
TIMEOUT=1200 scripts/check-deploy.sh v1.3.6    # longer wait
```

The tag is required: right after a release, your local `platform/apps/platform.yaml` still holds the previous tag until you pull the pin commit.

On `kube-1`, point it at the k3s kubectl: `KUBECTL="sudo k3s kubectl" scripts/check-deploy.sh v1.3.6`. The exposure step then needs the internal hostnames to resolve from `kube-1`.

It prints every check and exits 1 if any failed:

1. waits (up to `TIMEOUT`, 900 s by default, polling every `INTERVAL`, 15 s) until:
   - the `platform` Application tracks the tag, has compared against it, is `Synced` and `Healthy`, and its last operation is a `Succeeded` sync of that tag (`.status.operationState.phase` and `.syncResult.source.targetRevision`). Tracking the tag alone is not enough: Argo CD can still report the previous revision as Synced. Sync and health are not enough either: they leave hook resources out (PreSync/PostSync Jobs), so an Application whose sync hook is stuck or failed still shows `Synced` and `Healthy`. A `Failed` or `Error` sync of the tag ends the wait at once, since automated sync does not retry the same revision;
   - `root`, `app-prod` and `app-stage` are `Synced` and `Healthy`. They are polled in the same loop, so a rollout still in progress (an rc on `app-stage`, Envoy restarting after a platform release) has time to settle;
2. runs `scripts/check-exposure.sh inside`: every internal hostname answers with a trusted certificate.

`tests/check-deploy.bats` covers it against a fake `kubectl` and a fake `curl`: the wait across a tag change and a running hook, a hook still running at the timeout, a failed sync of the tag, a Degraded platform, a stale tag, an Application still rolling out, a missing or OutOfSync Application and a failing exposure check.

### From the internet: `post-deploy.yml`

When `pin-release` succeeds (`workflow_run`), `post-deploy.yml` waits 10 minutes: `root` polls Git every 3 minutes, then `platform` syncs wave by wave. It then runs `scripts/check-exposure.sh outside` from the runner. A GitHub-hosted runner is exactly "a machine not on the tailnet": `app.bxota.com` must answer 200, and no internal hostname may answer, either by name or forced onto the public IP. It retries twice, one minute apart, and writes the result to the job summary. It can also be run by hand (**Actions → Post-deployment check (public side) → Run workflow**, optional wait). The wait must be a whole number of minutes from 0 to 15: the wait plus up to about 7 minutes of checks has to fit in the job's 25-minute timeout.

`pin-release` only runs for `vX.Y.Z` tags, so neither does this check: a tag such as `v1.4.0-rc.1` would have pinned `platform` to a revision that the next pin's `sed` cannot replace.

### Limits

- The public check proves the public surface is right after the deployment window, not that the new tag is deployed. Only `check-deploy.sh` proves that, and it is run by hand.
- The lab instances shut down every evening. A tag pushed while they are off makes the public check fail, as it should: nothing was deployed. Re-run it from the Actions tab once the cluster is up.
- `workflow_run` only fires for workflow files on the default branch: `post-deploy.yml` reacts to pins once it is merged to `main`.
