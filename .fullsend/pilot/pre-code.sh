#!/usr/bin/env bash
set -euo pipefail

pilot_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# Keep the fleet's normal pre-script checks when adding a runner-side step.
fleet_ref=8f5ebd4ad8021d6d593e1f692e81bb22ce2549da
curl -fsSL --retry 3 --max-time 60 \
  "https://raw.githubusercontent.com/fullsend-ai/agents/$fleet_ref/scripts/pre-code.sh" \
  -o "$scratch/pre-code.sh"
printf '%s  %s\n' 5beea3c51b08f7e8a8979d0ad5682fa4acca08e15573a9dad200fed613f0328d \
  "$scratch/pre-code.sh" | sha256sum --check --status
bash "$scratch/pre-code.sh"
if [[ -n "${FULLSEND_PRESCRIPT_OUTPUT:-}" ]] && grep -qx 'skip=true' "$FULLSEND_PRESCRIPT_OUTPUT"; then
  exit 0
fi

[[ "${GITHUB_EVENT_NAME:-}" == issue_comment && "${GITHUB_ACTIONS:-}" == true ]] || exit 0
if ! jq -e '
  .action == "created" and .issue.pull_request == null and .comment.user.type == "User"
  and (.comment.body | test("^\\s*/fs-code([.,;:!?]+)?(\\s|$)"))
  and any(.issue.labels[]?; .name == "e2e-minikube")
' "$GITHUB_EVENT_PATH" >/dev/null; then
  exit 0
fi

repo=$(jq -er '.repository.full_name' "$GITHUB_EVENT_PATH")
actor=$(jq -er '.comment.user.login' "$GITHUB_EVENT_PATH")
issue=$(jq -er '.issue.number' "$GITHUB_EVENT_PATH")
[[ "$repo" == "$GITHUB_REPOSITORY" && "$actor" =~ ^[A-Za-z0-9-]+$ && "$issue" =~ ^[1-9][0-9]*$ ]]
permission=$(gh api "repos/$repo/collaborators/$actor/permission" --jq '.permission')
case "$permission" in
  admin|maintain|write) ;;
  *) echo 'Skipping minikube: /fs-code author does not have repository write access.'; exit 0 ;;
esac
# Recheck the label on GitHub in case it was removed after dispatch.
labels=$(gh api "repos/$repo/issues/$issue" --jq '.labels[].name')
grep -qx 'e2e-minikube' <<< "$labels" || exit 0
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$(uname -m)" == x86_64 ]] || {
  echo 'E2E minikube requires a disposable x86-64 GitHub-hosted runner.' >&2
  exit 1
}

download_tool() {
  local name=$1 url=$2 digest=$3
  curl -fsSL --retry 3 --max-time 90 "$url" -o "$scratch/$name"
  printf '%s  %s\n' "$digest" "$scratch/$name" | sha256sum --check --status
  chmod 755 "$scratch/$name"
}
download_tool minikube https://storage.googleapis.com/minikube/releases/v1.39.0/minikube-linux-amd64 \
  b738496da01be06bbaf80c688f57ce25acd3849fbb518155f3a88e03ef555aa4
download_tool kubectl https://dl.k8s.io/release/v1.37.0/bin/linux/amd64/kubectl \
  6129359f4e1f3848a5572ccb0b26cf28b8ca08cef38c95a765b2f64a2c961a2f
export PATH="$scratch:$PATH"
cd -- "$pilot_dir/../.."
ENABLE_OLM=false MINIKUBE_DRIVER=docker MINIKUBE_CPUS=2 MINIKUBE_MEMORY=4096 \
  SRC_K8S_VERSION=v1.37.0 TGT_K8S_VERSION=v1.37.0 make setup-minikube-same-network
CRANE_E2E_CLUSTER_ADMIN=true bash hack/fullsend-minikube/smoke.sh \
  --prepare "${RUNNER_TEMP:?}/crane-e2e"
cp -- "$RUNNER_TEMP/crane-e2e/policy.json" "$pilot_dir/policy.yaml"
echo 'Minikube src and tgt are ready for the Fullsend sandbox.'
