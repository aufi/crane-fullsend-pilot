# Fullsend sandbox access to minikube

Run **Fullsend minikube smoke** in GitHub Actions with **sandbox** checked, or
dispatch it from the CLI:

```bash
gh workflow run fullsend-minikube-smoke.yml --ref main -f sandbox=true
```

The workflow starts `src` and `tgt` on the same GitHub-hosted runner as the
Fullsend sandbox. It creates `fullsend-smoke` on each cluster and stages
`kubectl` and a separate kubeconfig through the harness's `host_files`.
The workflow requests a 50-minute service account token for each cluster. By default
the identity can read pods and the `access-probe` ConfigMap in `fullsend-smoke`.
The runner's admin kubeconfig stays on the runner.

The OpenShell policy allows only the staged `kubectl` executable to connect to
the two Docker API ports that minikube binds on runner loopback. The sandbox
uses the `host.openshell.internal` alias. TLS passes through to each cluster
and `kubectl` verifies the server using the cluster CA. The smoke check reads a
different marker on each cluster. In read-only mode it also requires Kubernetes
to refuse listing Secrets. The runner deletes the sandbox and temporary
kubeconfig, then the workflow deletes both clusters.

## Give a Fullsend session full cluster access

Set `cluster_admin=true` to bind the sandbox's two temporary service accounts
to `cluster-admin`. Use this option with tasks you trust on the disposable
GitHub-hosted runner. The agent can change anything in both minikube clusters,
including workloads and cluster-scoped resources. The sandbox's policy still
restricts access to the two API endpoints, and adds the Crane and tier test
binaries alongside the staged `kubectl`.

```bash
gh workflow run fullsend-minikube-smoke.yml --ref main \
  -f cluster_admin=true \
  -f e2e_task='Create separate test namespaces on src and tgt. Copy a test ConfigMap using kubectl, verify its data on tgt, then delete the test namespaces.'
```

With a task, the workflow uses `pi` with GPT-6.1 Terra and the existing
`FULLSEND_OPENAI_API_KEY`. The agent loads the repository's `crane-e2e-tests`
skill. The job checks the two ConfigMap UIDs in the agent's report against the
live clusters and prints the summary in the job log. Without a task, the
workflow uses `dummy` and needs no inference key. In admin mode the workflow
checks cluster-wide authorization, creates a namespace and ConfigMap on each
cluster, and deletes the probe namespaces. The harness lives outside regular
Fullsend dispatch and creates no PRs or comments. Tests that depend on extra
tools, plugins, ingress, or separate non-admin identities still need those
prerequisites.

### Develop and test Go code in the sandbox

The task runs in a writable sandbox checkout with Go preinstalled. The
`package-registries` provider allows public Go module and checksum downloads,
including redirects to the Go module archive host. For live tests, choose
`cluster_admin=true` and build the CLI as `/tmp/crane`. The sandbox network
policy allows `crane`, the tier test executables, and the staged `kubectl` to
reach the two Kubernetes API endpoints. See the
[focused Go test commands](../../.agents/skills/crane-e2e-tests/SKILL.md#build-and-run-a-focused-go-spec).
The sandbox checkout is temporary; use the issue-driven coder flow to publish
source changes.

## Start a coder run from an issue

Add the `e2e-minikube` label to the issue, then comment `/fs-code` as a user
with repository write access. The coder pre-script provisions the two clusters
in that job and stages `kubectl` and the temporary admin kubeconfig. Fullsend
still uses its regular code validation and PR publishing. Provisioning failure
stops the run before the agent starts. The GitHub-hosted runner is discarded
after the job, including its clusters. Tokens are requested for 50 minutes;
run live checks early, especially if the agent needs another iteration.
