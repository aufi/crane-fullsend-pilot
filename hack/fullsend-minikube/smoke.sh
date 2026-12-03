#!/usr/bin/env bash
set -euo pipefail
umask 077

case "${CRANE_E2E_CLUSTER_ADMIN:-false}" in
  true) access=minikube-cluster-admin; account=sandbox-admin ;;
  false) access=minikube-read-only; account=sandbox-reader ;;
  *) echo 'CRANE_E2E_CLUSTER_ADMIN must be true or false.' >&2; exit 1 ;;
esac
export CRANE_E2E_ACCESS="$access"

prepare_only=false
if [[ ${1:-} == --prepare ]]; then
  prepare_only=true
  work=${2:?expected staging directory}
  mkdir -m 700 -- "$work"
else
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
fi

fixtures=$(dirname "${BASH_SOURCE[0]}")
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
  kubectl --context="$profile" -n "$namespace" create serviceaccount "$account"
  if [[ "$access" == minikube-cluster-admin ]]; then
    kubectl --context="$profile" create clusterrolebinding fullsend-sandbox-admin \
      --clusterrole=cluster-admin --serviceaccount="$namespace:$account"
  else
    kubectl --context="$profile" -n "$namespace" create role sandbox-reader \
      --verb=get,list --resource=pods
    kubectl --context="$profile" -n "$namespace" create role probe-reader \
      --verb=get --resource=configmaps --resource-name=access-probe
    for role in sandbox-reader probe-reader; do
      kubectl --context="$profile" -n "$namespace" create rolebinding "$role" \
        --role="$role" --serviceaccount="$namespace:$account"
    done
  fi
  kubectl --context="$profile" -n "$namespace" create configmap access-probe \
    --from-literal="cluster=$profile"
  token=$(kubectl --context="$profile" -n "$namespace" create token "$account" --duration=50m)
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
# OpenShell must refuse to start an admin sandbox if Landlock cannot enforce
# the filesystem policy.
jq --arg access "$access" '{version:1,
  filesystem_policy:{include_workdir:true, read_only:["/usr","/lib","/proc","/dev/urandom","/app","/etc","/var/log"], read_write:["/sandbox","/tmp","/dev/null"]},
  landlock:{compatibility:(if $access == "minikube-cluster-admin" then "hard_requirement" else "best_effort" end)},
  process:{run_as_user:"sandbox",run_as_group:"sandbox"},
  network_policies:{minikube:{name:"minikube",
    binaries:(["/sandbox/workspace/bin/kubectl"] + (if $access == "minikube-cluster-admin" then
      ["**/crane", "**/tier0.test", "**/tier1.test"] else [] end) | map({path:.})),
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

if "$prepare_only"; then
  # Fullsend's pi launcher preserves shell export semantics for .env.d files.
  # These values must reach pi and the commands it starts.
  printf 'export KUBECONFIG=/sandbox/workspace/minikube-kubeconfig.json\nexport CRANE_E2E_ACCESS=%s\n' \
    "$access" > "$work/minikube.env"
  exit 0
fi

cp "$fixtures"/{config.yaml,harness.yaml,agent.md} "$work/"
cp -R "$fixtures/behaviour" "$work/"
run_args=()
if [[ -n "${CRANE_E2E_TASK:-}" ]]; then
  : "${OPENAI_API_KEY:?FULLSEND_OPENAI_API_KEY is required for an E2E task}"
  printf '%s\n' "$CRANE_E2E_TASK" > "$work/e2e-task.txt"
  run_args=(--runtime pi --model openai/gpt-6.1-terra --effort low)
fi

fullsend run minikube-smoke --fullsend-dir "$work" --target-repo "$GITHUB_WORKSPACE" \
  --output-dir "$work/output" --keep-sandbox "${run_args[@]}"

names=$(openshell sandbox list --names)
if [[ -z "$names" || "$names" == *$'\n'* ]]; then
  echo 'Expected exactly one Fullsend sandbox.' >&2
  exit 1
fi

# These commands execute inside the sandbox created by Fullsend, under its
# effective policy. A runner-side check cannot satisfy these assertions.
openshell sandbox exec -n "$names" --no-tty --no-login-shell --timeout 120 -- bash -s -- "$access" <<'BASH'
set -euo pipefail
access=$1
kubectl=(/sandbox/workspace/bin/kubectl --kubeconfig=/sandbox/workspace/minikube-kubeconfig.json --request-timeout=15s)
for profile in src tgt; do
  marker=$("${kubectl[@]}" --context="$profile" get configmap access-probe -o jsonpath='{.data.cluster}')
  [[ "$marker" == "$profile" ]]
  "${kubectl[@]}" --context="$profile" get pods -o name
  if [[ "$access" == minikube-cluster-admin ]]; then
    [[ $("${kubectl[@]}" --context="$profile" auth can-i '*' '*' --all-namespaces) == yes ]]
    probe=$("${kubectl[@]}" --context="$profile" create -o jsonpath='{.metadata.name}' -f - <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  generateName: fullsend-admin-probe-
YAML
)
    [[ "$probe" == fullsend-admin-probe-* ]]
    "${kubectl[@]}" --context="$profile" -n "$probe" create configmap write-probe --from-literal=verified=true
    "${kubectl[@]}" --context="$profile" delete namespace "$probe" --wait=false
    printf 'Verified cluster-admin and wrote a ConfigMap on %s.\n' "$profile"
    continue
  fi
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

if [[ ${#run_args[@]} -gt 0 ]]; then
  # The expected UIDs are available to the agent only by querying both APIs.
  src_uid=$(kubectl --context=src -n "$namespace" get configmap access-probe -o jsonpath='{.metadata.uid}')
  tgt_uid=$(kubectl --context=tgt -n "$namespace" get configmap access-probe -o jsonpath='{.metadata.uid}')
  result="$work/output/$names/iteration-1/output/agent-result.json"
  if ! jq -e --arg src "$src_uid" --arg tgt "$tgt_uid" '
    .src_uid == $src and .tgt_uid == $tgt and (.summary | type == "string" and length > 0)
  ' "$result" >/dev/null; then
    echo 'Agent result does not demonstrate access to both clusters.' >&2
    exit 1
  fi
  printf 'E2E agent summary: %s\n' "$(jq -c '.summary' "$result")"
fi
