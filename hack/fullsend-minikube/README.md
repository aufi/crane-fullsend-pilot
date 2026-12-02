# Fullsend sandbox access to minikube

Run **Fullsend minikube smoke** in GitHub Actions with **sandbox** checked, or
dispatch it from the CLI:

```bash
gh workflow run fullsend-minikube-smoke.yml --ref main -f sandbox=true
```

The workflow starts `src` and `tgt` on the same GitHub-hosted runner as the
Fullsend sandbox. It creates `fullsend-smoke` on each cluster and stages
`kubectl` and a separate kubeconfig through the harness's `host_files`.
Kubernetes issues the sandbox identity a 20-minute service account token for
each cluster. In its test namespace the identity can read pods and the
`access-probe` ConfigMap. The runner's admin kubeconfig stays on the runner.

The OpenShell policy allows only the staged `kubectl` executable to connect to
the two Docker API ports that minikube binds on runner loopback. The sandbox
uses the `host.openshell.internal` alias. TLS passes through to each cluster
and `kubectl` verifies the server using the cluster CA. The smoke check reads a
different marker on each cluster and requires Kubernetes to refuse listing
Secrets. The runner deletes the sandbox and temporary kubeconfig, then the
workflow deletes both clusters.

The test harness lives outside the regular Fullsend dispatch configuration. It
uses the `dummy` runtime so the test needs no inference key and creates no PR
or comments. Use this harness as the starting point for a dedicated E2E agent
when a test requires API verbs or resources beyond this read-only probe.
