---
name: minikube-smoke
description: Inspect the disposable Crane minikube test namespaces.
tools: Bash(kubectl)
---

Read the `access-probe` ConfigMap from the `fullsend-smoke` namespace in the
`src` and `tgt` contexts. Report which cluster each context reached.
