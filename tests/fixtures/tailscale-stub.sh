#!/usr/bin/env bash
# Stand-in for the Tailscale CLI in the Ansible smoke test (installed as
# /usr/bin/tailscale): it reports a node already on the tailnet, so
# playbooks/server.yml skips both the install and `tailscale up`.
case "$*" in
  "status --json") echo '{"BackendState":"Running"}' ;;
  "ip -4") echo 100.64.0.1 ;;
  *) echo "tailscale stub: unsupported command: $*" >&2; exit 1 ;;
esac
