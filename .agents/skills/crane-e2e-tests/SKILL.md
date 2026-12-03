---
name: crane-e2e-tests
description: Create, change, review, and debug Crane end-to-end tests using live source and target minikube clusters when available. Covers Ginkgo, k8s-apps-deployer, plugins, fixtures, and CI verification.
---

# Crane E2E tests

Use this workflow when working on `e2e-tests/` or its GitHub Actions setup.

## Read before editing

1. Read `e2e-tests/README.md` and the nearest tests in the target tier.
2. Read the relevant wrappers in `e2e-tests/framework/` before invoking a command directly.
3. Check `.github/actions/run-crane-e2e-tier/action.yml` when a test needs a new binary, flag, cluster feature, or external repository. This pilot has no active E2E workflow, so a composite-action edit alone is not execution coverage.
4. Check whether the source API exists on minikube. Use a synthetic export fixture for an OpenShift-only source resource that minikube cannot create.
5. Check recent tests for the same resource lifecycle. Do not duplicate helpers or depend on an unexported function from another `_test.go` file.

## Runtime model

The suite uses Ginkgo v2 and Gomega. Tier packages have separate bootstrap files:

- `e2e-tests/tests/tier0`: release-gating migration paths.
- `e2e-tests/tests/tier1`: extended, plugin-specific, or environment-specific coverage.

The retained `run-crane-e2e-tier` composite action documents the normal CI setup:

1. `setup-minikube-clusters` creates `src` and `tgt` profiles on one Docker network. It may also create `src-dev` and `tgt-dev` certificate users.
2. It installs `migtools/k8s-apps-deployer` and invokes its `k8sdeploy` executable. Use the repository and executable names present in the code.
3. It installs the Ginkgo version from `go.mod` and builds Crane.
4. It builds any test-specific plugins and passes their directory through `--plugin-dir`.
5. Ginkgo passes arguments after `--` to the suite's Go flags.

`K8sDeployApp` runs `k8sdeploy deploy`, `validate`, and `remove`. If the binary has a path, it prepends that directory to `PATH` so `ansible-playbook` from the same virtualenv remains available. Do not replace this wrapper with raw commands unless the test needs behavior the wrapper cannot express.

## Use minikube from a Fullsend sandbox

If `CRANE_E2E_ACCESS` is `minikube-cluster-admin` or `minikube-read-only`, use
the injected `KUBECONFIG` and `kubectl`. Check both contexts explicitly before
working with cluster resources:

```bash
kubectl --context=src -n fullsend-smoke --request-timeout=15s get configmap access-probe -o jsonpath='{.data.cluster}{"\n"}'
kubectl --context=tgt -n fullsend-smoke --request-timeout=15s get configmap access-probe -o jsonpath='{.data.cluster}{"\n"}'
kubectl --context=src -n fullsend-smoke --request-timeout=15s get pods -o wide
kubectl --context=tgt -n fullsend-smoke --request-timeout=15s get pods -o wide
```

The ConfigMaps should identify `src` and `tgt` respectively. Use the context
that matches the relevant side of the migration. Report the context, namespace,
and observed resource state or API error. Treat timeouts, TLS errors and
`Forbidden` as distinct results; a failed request does not prove a resource is
absent. Do not dump the kubeconfig or credentials.

- With `minikube-cluster-admin`, use `kubectl --context=src` and
  `kubectl --context=tgt` to create fixtures, run the scenario, inspect the
  resulting state, and clean up the resources you created. Use a fresh
  namespace for each attempt; keep `fullsend-smoke` for the workflow's probes
  and service accounts. For Ginkgo, follow the focused invocation below with
  the supplied admin contexts. The network policy also allows the `crane`,
  `tier0.test`, and `tier1.test` executables to reach both APIs. Check for
  `k8sdeploy`, plugins, and other scenario dependencies before starting. Do not
  pass `src` or `tgt` as a substitute for a non-admin context in an RBAC test.
- With `minikube-read-only`, only read pods and the probe ConfigMap. Report
  inspection separately from a successful Ginkgo scenario.
- If the marker is unset in a Fullsend run, use CI evidence and cluster-free
  checks. Do not use an unrelated default context or assume an earlier job's
  clusters are still running.

### Build and run a focused Go spec

The minikube development sandbox has Go and can fetch public Go modules through
the standard module proxy and checksum database. Build the current checkout
and keep the executable basename `crane` so the sandbox policy permits its API
calls. The following example runs one source-only spec without relying on a
separate Ginkgo CLI installation. Set the package and focus to the spec in
your checkout:

```bash
go build -o /tmp/crane .
go test -count=1 ./e2e-tests/tests/tier0 -run '^TestE2E$' -args \
  --ginkgo.focus='<unique spec description>' \
  --crane-bin=/tmp/crane --source-context=src --verbose-logs
```

Pass `--target-context=tgt` when the spec also uses the target. Confirm the
Ginkgo summary reports that the intended spec ran. A dependency download or
compilation failure is separate from a test assertion failure.

## Choose the test boundary

Use a live migration scenario when both clusters support the source and target APIs. Start with `NewMigrationScenario`, `NewScenarioPaths`, `PrepareSourceApp`, `RunCranePipelineWithChecks`, and `ApplyOutputToTarget`.

Use a synthetic export when the input API is unavailable on CI minikube. Write a realistic source manifest below `paths.ExportDir`, run `CraneRunner.Transform` and `CraneRunner.Apply`, inspect `output.yaml`, then apply the output to `tgt`. This still tests the plugin protocol, Crane stage orchestration, new-resource handling, rendering, and target API acceptance.

Do not install an OpenShift CRD merely to make an input object creatable. That would not test OpenShift API defaulting and adds unrelated cluster setup.

## Scenario rules

- Put the test in the lowest suitable tier and add the matching `Label("tier0")` or `Label("tier1")`.
- Add a behavior label such as `plugin`, `validate`, or `pvc-transfer` when useful.
- Keep feature-specific tests in the existing tier suites. Use labels for selection instead of adding another suite bootstrap or nested suite package.
- Use a unique namespace and temp directory prefix.
- Register `DeferCleanup` immediately after allocating resources. Cleanup must tolerate partial setup and test failure.
- Set `runner.WorkDir = paths.TempDir` so relative Crane artifacts stay isolated.
- Use `config.PluginDir` and `TransformOptions.PluginDir`; never assume a plugin exists in the user's default directory.
- Skip a plugin-specific test with a clear message when its explicit suite flag is absent. Any live CI job using the test must pass the flag.
- Assert behavior, not only command success. Inspect resource GVK, identity, transformed fields, removed source resources, warnings, and the target-cluster object.
- Prefer typed or unstructured YAML decoding over substring-only assertions.
- Use `Eventually` only for asynchronous cluster state. Do not add sleeps.
- Keep constants and helpers inside the spec when only that spec uses them. Move behavior to `framework/` when multiple tests need it; add unit tests for parsing or argument-building helpers.

## Lifecycle and polling

Treat creation, observation, and deletion as separate assertions.

- A final lifecycle assertion must verify that temporary Secrets, Pods, and other helper resources no longer exist. Use `Eventually` because Kubernetes deletion is asynchronous.
- Do not require several short-lived resources to exist in the same polling attempt when the command may delete them independently. A poll can observe one resource before cleanup and query another after cleanup. Retain an observed flag for each resource across attempts, or synchronize the observation before the command reaches garbage collection.
- Do not infer that a PVC is unused from the absence of a `Running` pod. Pending and initializing non-terminal Pods can already reference or mount the claim. Match the product rule against all applicable non-terminal Pods.
- Query object state rather than relying on command timing. If the behavior has both a transient state and a final state, assert both explicitly.

These rules come from human review of [#974](https://github.com/migtools/crane/pull/974), [#918](https://github.com/migtools/crane/pull/918), and [#927](https://github.com/migtools/crane/pull/927).

## Cross-platform coverage

Minikube CI does not cover OpenShift defaulting, SCC behavior, Routes, or downstream plugin packaging.

- For workload or PVC changes, use portable images and security contexts. Run the focused test on OpenShift when SCC admission can alter the result.
- Use `KubectlRunner.IsOpenShift()` only where platform behavior differs. Keep the main scenario and assertions shared.
- Record the OpenShift run in the PR test plan. A screenshot or job reference supplements, but does not replace, assertions in the test.
- Distinguish an upstream plugin installed through `plugin-manager`, a downstream bundled plugin, and a custom plugin build. Do not silently test a different plugin version than the change requires.
- When a product change adds a resource to pipeline output, update the golden manifests and every assertion that assumed the resource was whiteouted or absent.

Relevant review and follow-up changes are in [#1009](https://github.com/migtools/crane/pull/1009), [#1015](https://github.com/migtools/crane/pull/1015), [#991](https://github.com/migtools/crane/pull/991), [#992](https://github.com/migtools/crane/pull/992), [#941](https://github.com/migtools/crane/pull/941), and [#952](https://github.com/migtools/crane/pull/952).

## Test organization

- Do not couple test files through package-private helper definitions. Shared cluster operations belong in `framework/`; shared fixture and semantic comparison code belongs in `utils/`.
- Reuse verifier Pod creation, data reads, and cleanup when another scenario already implements the same operation.
- Keep exact expected CLI output near its test when it is used once. Extract constants only when several tests share the contract.
- For lifecycle scenarios, assert the final absence or retained state in addition to the successful command result.

## Local commands

First run the cluster-free checks from the repository root:

```bash
make build
make test-unit
make test-e2e-compile
make fmt-check
```

Run the focused test only after the two clusters and `k8sdeploy` are available:

```bash
TEST_FILE=e2e-tests/tests/tier0/example_test.go
ginkgo run -v -r --focus-file="$TEST_FILE" e2e-tests/tests -- \
  --k8sdeploy-bin=k8sdeploy \
  --crane-bin="$PWD/crane" \
  --source-context=src \
  --target-context=tgt \
  --verbose-logs
```

Add scenario-specific flags such as `--plugin-dir`, `--cloud-storage`, or `--rclone-config-file` only when required.
For RBAC scenarios, pass `--source-nonadmin-context=src-dev` and
`--target-nonadmin-context=tgt-dev` only when those separate credentials exist
in the active kubeconfig.

Do not use an unqualified `go test ./...` as a local unit-test command. It also runs the Ginkgo E2E suites under `e2e-tests/tests/tier0` and `e2e-tests/tests/tier1`. Some specs require configured clusters, binaries, or suite flags and can fail when that setup is unavailable. Report separately which compile and unit checks passed and whether cluster-backed execution ran.

## Before finishing

Inspect the diff for these common failures:

- A new suite flag exists in only one tier bootstrap.
- The composite action receives a dependency, but no active workflow invokes it in this pilot.
- Cleanup runs only after all setup succeeds.
- The test compares unstable server-generated metadata.
- A source-only OpenShift object is applied to minikube.
- The test checks output text but never validates or applies the rendered manifest.
- One `Eventually` call requires independently deleted resources to coexist.
- PVC-in-use logic considers only `Running` Pods.
- A lifecycle test observes creation but never verifies deletion.
- A tests-only PR does not say so in its title or summary.
- A dependency or plugin version is assumed but not pinned, merged, or documented in the test plan.
