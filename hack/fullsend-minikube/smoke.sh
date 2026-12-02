#!/usr/bin/env bash
set -euo pipefail
umask 077

# This job owns a fresh gateway and both disposable cluster profiles.
names=$(openshell sandbox list --names)
if [[ -n "$names" ]]; then
  echo 'Expected an empty OpenShell gateway for the smoke job.' >&2
  exit 1
fi
work=$(mktemp -d "${RUNNER_TEMP:?}/fullsend-minikube.XXXXXXXX")
cleanup() {
  local rc=$? name names
  if names=$(openshell sandbox list --names); then
    while IFS= read -r name; do
      [[ -z "$name" ]] || openshell sandbox delete "$name" || rc=1
    done <<< "$names"
  else
    rc=1
  fi
  rm -rf -- "$work" || rc=1
  exit "$rc"
}
trap cleanup EXIT

fixtures=$(dirname "${BASH_SOURCE[0]}")
cp "$fixtures"/{config.yaml,harness.yaml,agent.md} "$work/"
cp -R "$fixtures/behaviour" "$work/"
install -m 755 "$(command -v kubectl)" "$work/kubectl"

namespace=fullsend-smoke
for profile in src tgt; do
  # OpenShell resolves its host gateway alias to runner loopback on Linux.
  # Reuse Minikube's existing Docker port mapping instead of exposing a port.
  endpoint=$(docker port "$profile" 8443/tcp)
  if [[ ! "$endpoint" =~ ^127\.0\.0\.1:([0-9]+)$ ]]; then
    echo "Expected a loopback-only Docker API port for $profile." >&2
    exit 1
  fi
  port=${BASH_REMATCH[1]}
  ca=$(kubectl --context="$profile" config view --raw --minify --flatten \
    -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  test -n "$ca"
  kubectl --context="$profile" create namespace "$namespace"
  kubectl --context="$profile" -n "$namespace" create serviceaccount sandbox-reader
  kubectl --context="$profile" -n "$namespace" create role sandbox-reader \
    --verb=get,list --resource=pods
  kubectl --context="$profile" -n "$namespace" create role probe-reader \
    --verb=get --resource=configmaps --resource-name=access-probe
  for role in sandbox-reader probe-reader; do
    kubectl --context="$profile" -n "$namespace" create rolebinding "$role" \
      --role="$role" --serviceaccount="$namespace:sandbox-reader"
  done
  kubectl --context="$profile" -n "$namespace" create configmap access-probe \
    --from-literal="cluster=$profile"
  token=$(kubectl --context="$profile" -n "$namespace" create token sandbox-reader --duration=20m)
  echo "::add-mask::$token"
  jq -n --arg profile "$profile" --arg port "$port" --arg ca "$ca" --arg ns "$namespace" \
    --rawfile token <(printf '%s' "$token") '{
      cluster: {name: $profile, cluster: {
        server: ("https://host.openshell.internal:" + $port),
        "tls-server-name": "127.0.0.1", "certificate-authority-data": $ca}},
      user: {name: $profile, user: {token: $token}},
      context: {name: $profile, context: {cluster: $profile, user: $profile, namespace: $ns}}
    }' > "$work/$profile.json"
  unset token
done

jq -s '{apiVersion:"v1", kind:"Config", clusters:map(.cluster), users:map(.user),
  contexts:map(.context), "current-context":"src"}' "$work/src.json" "$work/tgt.json" > "$work/kubeconfig.json"
rm -- "$work/src.json" "$work/tgt.json"

# TCP passthrough keeps TLS verification between kubectl and each API server.
jq '{version:1,
  filesystem_policy:{include_workdir:true, read_only:["/usr","/lib","/proc","/dev/urandom","/app","/etc","/var/log"], read_write:["/sandbox","/tmp","/dev/null"]},
  landlock:{compatibility:"best_effort"}, process:{run_as_user:"sandbox",run_as_group:"sandbox"},
  network_policies:{minikube:{name:"minikube",binaries:[{path:"/sandbox/workspace/bin/kubectl"}],
    endpoints:[.clusters[].cluster.server | capture("^https://host\\.openshell\\.internal:(?<port>[0-9]+)$") |
      {host:"host.openshell.internal",port:(.port|tonumber),protocol:"tcp",tls:"skip"}]}}}' \
  "$work/kubeconfig.json" > "$work/policy.json"

# Prove the same scoped kubeconfig and TLS work from the runner first. This
# separates setup errors from failures specific to the sandbox network.
for profile in src tgt; do
  server=$(kubectl --kubeconfig="$work/kubeconfig.json" --context="$profile" config view --minify \
    -o jsonpath='{.clusters[0].cluster.server}')
  marker=$(kubectl --kubeconfig="$work/kubeconfig.json" --context="$profile" \
    --server="${server/host.openshell.internal/127.0.0.1}" \
    --request-timeout=15s get configmap access-probe -o jsonpath='{.data.cluster}')
  [[ "$marker" == "$profile" ]]
done

fullsend run minikube-smoke --fullsend-dir "$work" --target-repo "$GITHUB_WORKSPACE" \
  --output-dir "$work/output" --keep-sandbox

names=$(openshell sandbox list --names)
if [[ -z "$names" || "$names" == *$'\n'* ]]; then
  echo 'Expected exactly one Fullsend sandbox.' >&2
  exit 1
fi

# These commands execute inside the sandbox created by Fullsend, under its
# effective policy. A runner-side check cannot satisfy these assertions.
openshell sandbox exec -n "$names" --no-tty --no-login-shell --timeout 120 -- bash -s <<'BASH'
set -euo pipefail
kubectl=(/sandbox/workspace/bin/kubectl --kubeconfig=/sandbox/workspace/minikube-kubeconfig.json --request-timeout=15s)
for profile in src tgt; do
  marker=$("${kubectl[@]}" --context="$profile" get configmap access-probe -o jsonpath='{.data.cluster}')
  [[ "$marker" == "$profile" ]]
  "${kubectl[@]}" --context="$profile" get pods -o name
  if error=$("${kubectl[@]}" --context="$profile" get secrets 2>&1); then
    echo "Unexpected permission to list Secrets on $profile." >&2
    exit 1
  fi
  if [[ "$error" != *'Error from server (Forbidden)'* ]]; then
    printf 'Expected a Kubernetes RBAC denial on %s; got: %s\n' "$profile" "$error" >&2
    exit 1
  fi
  printf 'Verified sandbox read access and Secrets denial on %s.\n' "$profile"
done
BASH
