#!/usr/bin/env python3
"""Render the pinned descheduler chart and check its policy keeps its guard rails.

Every rule asserted here protects a workload that a move would harm
(see docs/runbooks/worker-memory.md). Requires Helm and PyYAML.
"""
import os
from pathlib import Path
import subprocess
import tempfile

import yaml

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "platform/scheduling/00-descheduler.application.yaml"
NEVER_EVICTED = {"identity", "app", "app-stage", "kube-system", "envoy-gateway-system"}


def render():
    app = yaml.safe_load(APP.read_text())
    source = app["spec"]["source"]
    with tempfile.TemporaryDirectory() as tmp:
        values = Path(tmp) / "values.yaml"
        values.write_text(source["helm"]["values"])
        chart = Path(os.environ.get("CHART_CACHE", tmp)) / f'{source["chart"]}-{source["targetRevision"]}.tgz'
        args = [str(chart)] if chart.exists() else [source["chart"], "--repo", source["repoURL"], "--version", source["targetRevision"]]
        return subprocess.check_output([
            "helm", "template", source["helm"]["releaseName"], *args,
            "--namespace", app["spec"]["destination"]["namespace"],
            "--kube-version", "1.36.0", "-f", str(values),
        ], text=True)


def main():
    objects = [o for o in yaml.safe_load_all(render()) if o]
    policy = yaml.safe_load(next(o for o in objects if o["kind"] == "ConfigMap")["data"]["policy.yaml"])
    cronjob = next(o for o in objects if o["kind"] == "CronJob")
    args = cronjob["spec"]["jobTemplate"]["spec"]["template"]["spec"]["containers"][0]["args"]

    assert policy["nodeSelector"] == "!node-role.kubernetes.io/control-plane", "Only workers may be balanced"
    assert 0 < policy["maxNoOfPodsToEvictTotal"] <= 2, "Keep evictions per run bounded"
    (profile,) = policy["profiles"]
    assert profile["plugins"] == {"balance": {"enabled": ["LowNodeUtilization"]}}, "Only LowNodeUtilization is enabled"
    config = {c["name"]: c.get("args", {}) for c in profile["pluginConfig"]}

    evictor = config["DefaultEvictor"]
    assert {"key": "statefulset.kubernetes.io/pod-name", "operator": "DoesNotExist"} in ((evictor.get("labelSelector") or {}).get("matchExpressions") or []), \
        "StatefulSet pods must never be evicted (Keycloak H2, MySQL, Loki, Argo CD controller)"
    assert "PodsWithPVC" in ((evictor.get("podProtections") or {}).get("extraEnabled") or []), "Pods with PVCs must stay protected"
    assert evictor.get("nodeFit") is True, "nodeFit must stay on"

    low = config["LowNodeUtilization"]
    missing = NEVER_EVICTED - set(low["evictableNamespaces"]["exclude"])
    assert not missing, f"Namespaces must stay excluded: {sorted(missing)}"
    assert low["thresholds"]["memory"] < low["targetThresholds"]["memory"], "Thresholds must leave a gap"
    assert not any(a.startswith("--dry-run") for a in args), "Dry-run left enabled"
    print("descheduler policy OK")


if __name__ == "__main__":
    main()
