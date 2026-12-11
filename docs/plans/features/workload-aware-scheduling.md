# Test Plan: Workload Aware Scheduling (WAS) for JobSet Operator

## References

- Feature Strategy: [OCPSTRAT-3478](https://issues.redhat.com/browse/OCPSTRAT-3478)
- Epic: [OCPKUEUE-736](https://issues.redhat.com/browse/OCPKUEUE-736)
- Implementation PR: [openshift/jobset-operator#534](https://github.com/openshift/jobset-operator/pull/534)
- Release PR (1.1.0): [openshift/jobset-operator#530](https://github.com/openshift/jobset-operator/pull/530)
- Upstream JobSet scheduling tests: [openshift/kubernetes-sigs-jobset test/e2e/scheduling/](https://github.com/openshift/kubernetes-sigs-jobset/tree/main/test/e2e/scheduling)
- LWS WAS test plan (reference): [kannon92/lws-operator workload-aware-scheduling.md](https://github.com/kannon92/lws-operator/blob/e8cca220e53a835d5ccf5000e00d8681f57ea308/docs/plans/features/workload-aware-scheduling.md)

## Introduction

This test plan covers the Workload Aware Scheduling (WAS) feature for the JobSet Operator. WAS enables gang scheduling of JobSets through the `scheduling.k8s.io/v1beta1` APIs (`Workload` and `PodGroup`), allowing JobSet pods to be scheduled together as a cohesive unit.

The JobSet Operator detects at runtime whether the cluster serves the `scheduling.k8s.io/v1beta1` API group (discovery-based detection). When present, the operator renders the `jobset-manager-config` ConfigMap with the feature gate `JobSetWorkloadAwareSchedulingAPI: true`, triggering an operand rollout. On clusters without the WAS APIs, the ConfigMap is left unchanged and scheduling is unaffected.

**Key implementation details (from PR #534):**

- Discovery-based API detection via `isWorkloadAwareSchedulingAPIAvailable()` — checks for both `Workload` and `PodGroup` resources in `scheduling.k8s.io/v1beta1`
- Feature gate: `JobSetWorkloadAwareSchedulingAPI`
- ConfigMap: `jobset-manager-config`, key `controller_manager_config.yaml`, with `featureGates` block
- Unlike LWS, JobSet does **not** require a `schedulerProvider` configuration — only the feature gate toggle is needed
- ConfigMap resourceVersion annotation tracked on the operand Deployment pod template to trigger automatic rollout on config change

## Test Strategy

Testing covers three layers:

1. **Upstream e2e tests** — Rebased from `kubernetes-sigs/jobset` and executed downstream in the `openshift/kubernetes-sigs-jobset` fork.
2. **Downstream unit tests** — Validate the operator-level logic for WAS API discovery, feature gate rendering, and ConfigMap management.
3. **Downstream e2e tests** — Executed via `make test-e2e-operand-scheduling`, which runs the upstream scheduling suite against a real OCP cluster with Kueue installed.

## Test Scope

### Upstream E2E Tests

The upstream scheduling tests live in `test/e2e/scheduling/scheduling_test.go` within the `openshift/kubernetes-sigs-jobset` fork. The downstream CI runs these via the Makefile target `test-e2e-operand-scheduling`:

```
make test-e2e-operand-scheduling
```

This target sets:

- `REQUIRE_WAS_APIS=true` — preflight check that the cluster serves `scheduling.k8s.io/v1beta1`
- `OPERAND_TEST_PATH="./test/e2e/scheduling/..."` — scope to scheduling suite
- `OPERAND_TEST_SKIP="preempt low-priority JobSet|patch Gang minCount"` — skipped specs (see below)

**Specs that run (7 of 9):**

| ID | Test Spec | What It Validates |
|----|-----------|-------------------|
| U1 | should create per-RJ PodGroups when leaf overrides are present | Per-ReplicatedJob scheduling overrides produce distinct PodGroups |
| U2 | should create a single PodGroup when top-level gang with no leaf overrides | Top-level gang scheduling creates a single PodGroup for the whole JobSet |
| U3 | should create a single PodGroup with computed minCount when scheduling is empty | Empty scheduling field still produces a PodGroup with correct computed minCount |
| U4 | should not create scheduling objects when JobSet is suspended and recreate on resume | Suspend/resume lifecycle of scheduling objects |
| U5 | should gang-schedule a single ReplicatedJob with multiple pods | Multi-pod ReplicatedJob gang scheduling |
| U6 | should use per-RJ Gang PodGroups when DependsOn is configured with per-RJ scheduling | DependsOn + per-RJ scheduling interaction |
| U9 | should create one PodGroup per Job when job is set (Gang-of-Gangs per-Job model) | Per-Job gang scheduling model |

**Specs that are skipped (2 of 9):**

| ID | Test Spec | Skip Reason |
|----|-----------|-------------|
| U7 | should preempt low-priority JobSet when high-priority JobSet needs resources | Requires specific node capacity sizing and PodSecurity label configuration not available in the CI environment |
| U8 | should patch Gang minCount in place when ElasticJobSet changes parallelism | Requires the `ElasticJobSet` feature gate, which is not enabled in this test lane |

### Downstream Unit Tests

Three unit tests in `pkg/operator/target_config_reconciler_test.go` validate the operator's WAS integration logic:

| Test | What It Validates |
|------|-------------------|
| `TestIsWorkloadAwareSchedulingAPIAvailable` | Discovery logic correctly identifies presence/absence of `scheduling.k8s.io/v1beta1` APIs (Workload and PodGroup) |
| `TestEnableWorkloadAwareSchedulingFeatureGate` | Feature gate rendering: confirms `featureGates: { JobSetWorkloadAwareSchedulingAPI: true }` is correctly written into the ConfigMap data |
| `TestManageConfigMapWorkloadAwareSchedulingFeatureGate` | End-to-end ConfigMap management: creates/updates the `jobset-manager-config` ConfigMap with the correct feature gate based on WAS API availability |

### Downstream E2E Harness Functions

The test harness (`hack/e2e-test.sh`) includes WAS-specific helper functions:

| Function | Purpose |
|----------|---------|
| `require_was_apis` | Fail-fast preflight: queries the cluster's `/apis/scheduling.k8s.io/v1beta1` endpoint and aborts the run if the API group is not served |
| `verify_operand_was_gate_enabled` | Post-deploy verification: reads the `jobset-manager-config` ConfigMap and asserts `JobSetWorkloadAwareSchedulingAPI: true` is present |

### Manual Test Scenarios

| Scenario | Steps | Expected Result |
|----------|-------|-----------------|
| WAS-enabled cluster (Kueue installed) | Deploy JobSet Operator on a cluster with Kueue and WAS APIs. Create a JobSet with `spec.scheduling` configured for gang scheduling. | Operator detects WAS APIs, sets feature gate to true, operand rolls out. PodGroups are created for the JobSet. Pods are gang-scheduled. |
| Non-WAS cluster (no Kueue) | Deploy JobSet Operator on a cluster without Kueue/WAS APIs. Create a standard JobSet. | Operator does not detect WAS APIs, ConfigMap is unchanged, feature gate is not set. JobSet pods schedule normally via default scheduler. |
| WAS API removal | Start with a WAS-enabled cluster, then remove Kueue (or the scheduling API). Redeploy the operator. | Operator detects WAS APIs are no longer available, removes the feature gate from the ConfigMap, operand rolls out with WAS disabled. |

## Out of Scope

- **ElasticJobSet feature gate**: The `ElasticJobSet` feature is gated separately and not part of this WAS test plan. The spec that exercises elastic parallelism changes (U8) is skipped.
- **Preemption with specific node sizing**: The preemption test (U7) requires precise node capacity and PodSecurity label configuration that is not feasible in the standard CI environment.
- **Scheduler plugin internals**: Testing of the Kueue scheduler plugin itself (priority, fairness, quota) is covered by the Kueue Operator test plans, not here.
- **Multi-cluster or federation**: WAS behavior across multiple clusters or in a federated setup is not tested.

## Target Environments

| Environment | Description |
|-------------|-------------|
| OCP 5.1+ cluster with TechPreviewNoUpgrade | Required for `GenericWorkload` support. Kueue must be installed so the `scheduling.k8s.io/v1beta1` APIs are served. |
| CI: `test-e2e-operand-scheduling` lane | Automated lane triggered by the Makefile target. Runs the upstream scheduling suite against a live OCP cluster. |
| CI: standard unit test lane | Runs `make test` including the three downstream unit tests. |

## Test Deliverables

- Upstream e2e scheduling tests rebased in `openshift/kubernetes-sigs-jobset` (existing in `test/e2e/scheduling/`)
- Downstream unit tests in `pkg/operator/target_config_reconciler_test.go` (delivered with PR #534)
- Makefile target `test-e2e-operand-scheduling` (delivered with PR #534)
- Harness functions `require_was_apis` and `verify_operand_was_gate_enabled` in `hack/e2e-test.sh` (delivered with PR #534)
- This test plan document

## Test Tasks

| Task | Status | Notes |
|------|--------|-------|
| Implement downstream unit tests | Done | PR #534 |
| Add `test-e2e-operand-scheduling` Makefile target | Done | PR #534 |
| Add WAS harness functions to `hack/e2e-test.sh` | Done | PR #534 |
| Rebase upstream scheduling e2e suite | Done | Tests live in `openshift/kubernetes-sigs-jobset` |
| Validate on OCP 5.1 with Kueue + TechPreviewNoUpgrade | In Progress | Requires release-5.1 branch (PR #530) |
| Run manual test scenarios | To Do | WAS-enabled, non-WAS, and API-removal scenarios |

## Pass/Fail Criteria

**Pass:**

- All 7 upstream e2e scheduling specs pass in the `test-e2e-operand-scheduling` lane.
- All 3 downstream unit tests pass.
- Harness preflight (`require_was_apis`) correctly detects WAS API availability.
- Post-deploy verification (`verify_operand_was_gate_enabled`) confirms the feature gate is set.
- Manual test scenarios confirm expected behavior on WAS-enabled, non-WAS, and API-removal clusters.

**Fail:**

- Any upstream e2e scheduling spec (excluding the 2 skipped) fails.
- Any downstream unit test fails.
- The operator fails to detect WAS APIs or incorrectly sets/omits the feature gate.
- The operand does not roll out after ConfigMap changes.
- PodGroups are not created for a gang-scheduled JobSet on a WAS-enabled cluster.

## Risks

| Risk | Mitigation |
|------|------------|
| CI environment may not have Kueue installed (WAS APIs unavailable) | `REQUIRE_WAS_APIS=true` preflight check ensures the test lane fails fast and clearly if the APIs are absent. |
| Upstream test suite changes after rebase | Pin to a known upstream commit in the rebase. Monitor upstream for breaking changes. |
| TechPreviewNoUpgrade requirement limits test environments | Document the prerequisite clearly. CI lane must use a TechPreview-enabled cluster. |
| Skipped specs may mask real bugs | U7 (preemption) and U8 (elastic) are well-understood limitations. Track them for future enablement when CI infrastructure supports the requirements. |
| ConfigMap rendering drift between LWS and JobSet operators | JobSet intentionally uses a simpler config (feature gate only, no schedulerProvider). Validate independently rather than assuming parity with LWS. |
