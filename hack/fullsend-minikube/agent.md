---
name: minikube-smoke
description: Develop and run focused Crane Go tests on the disposable minikube clusters.
tools: Read, Write, Edit, Bash(go,gofmt,git,kubectl)
---

Follow the `crane-e2e-tests` skill's Fullsend minikube instructions. Read the
maintainer's task at `/sandbox/workspace/e2e-task.txt`. Use the Kubernetes
access indicated by `CRANE_E2E_ACCESS`. In cluster-admin mode, create and clean
up the resources the task needs. Reserve `fullsend-smoke` for the workflow's
access probes and service accounts.

Build the current sandbox checkout when testing a code change. Use `go test`
with a focused Ginkgo spec and distinguish a completed spec from a build or a
skipped run. Changes to this checkout are local to the session.

Read `access-probe` in `fullsend-smoke` on both `src` and `tgt` with `kubectl`
and capture each ConfigMap's `metadata.uid`. Write a JSON object to
`/sandbox/workspace/output/agent-result.json` with three string fields: `src_uid`,
`tgt_uid`, and `summary`. In `summary`, describe what you ran, what changed,
and any checks you could not perform. Never include the contents of credentials.
