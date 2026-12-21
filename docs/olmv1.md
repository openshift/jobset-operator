# Installing the JobSet Operator with OLMv1

This note covers installing, upgrading, uninstalling and migrating the JobSet
Operator with an OLMv1 `ClusterExtension` on OpenShift 5.x. It is based on a
validation run of `job-set` 1.0.0 and 1.0.1 from the
`openshift-redhat-operators` catalog on OCP 5.1 (December 2026). To repeat the
run, use the [`validate-olmv1` skill](../.claude/skills/validate-olmv1/SKILL.md).

## Summary

| Area | Status |
|---|---|
| Install, operand, `JobSet` workloads | Works. Needs `watchNamespace`, and the namespace must already exist |
| Upgrade 1.0.0 → 1.0.1 | Works with default settings; running pods are kept |
| Uninstall | **Deletes every `JobSet` in the cluster** unless you prepare first |
| Migration from OLMv0 | **Blocked** by an object collision; the fix needs the same preparation |

## Install

The 1.0.x bundles support the `OwnNamespace` and `SingleNamespace` install
modes but not `AllNamespaces`, so the `ClusterExtension` must set
`watchNamespace`. OLMv1 only creates the install namespace when
`spec.namespace` is left out, so create it first:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-jobset-operator
---
apiVersion: olm.operatorframework.io/v1
kind: ClusterExtension
metadata:
  name: job-set
spec:
  namespace: openshift-jobset-operator
  config:
    configType: Inline
    inline:
      watchNamespace: openshift-jobset-operator
  source:
    sourceType: Catalog
    catalog:
      packageName: job-set
      channels:
        - stable-v1.0
```

Then create the operand as usual (`JobSetOperator` named `cluster`).
cert-manager must be installed for the operand to become Available.

What happens if you get this wrong:

- **No `watchNamespace`:** the install fails with
  `required field "watchNamespace" is missing` (`Progressing=False`, reason
  `InvalidConfiguration`).
- **A different `watchNamespace`:** accepted, because the 1.0.x bundles
  advertise `SingleNamespace`. The CSV on `main` advertises only
  `OwnNamespace`, so later bundles will reject it.
- **Namespace missing:** `Progressing` reports
  `namespace "openshift-jobset-operator" not found; when set, spec.namespace must reference an existing namespace`.
  The controller retries after you create it, but its error backoff can delay
  the install by several minutes. Any change to the `ClusterExtension` (for
  example adding an annotation) makes it retry at once.

## Uninstall: deleting the ClusterExtension deletes all workloads

The operator creates `jobsets.jobset.x-k8s.io` with an ownerReference to the
`JobSetOperator` `cluster` CR (`manageCRD` in
`pkg/operator/target_config_reconciler.go`). When the `ClusterExtension` is
deleted:

1. OLMv1 deletes the CRDs that the bundle ships, including
   `jobsetoperators.operator.openshift.io`.
2. That deletes the `cluster` CR.
3. The garbage collector deletes `jobsets.jobset.x-k8s.io`, and with it every
   `JobSet` in the cluster. Their pods are gone within about 45 seconds.

OLMv0 never deleted CRDs on uninstall, so this only happens with OLMv1.

**To uninstall without losing workloads,** remove the ownerReferences from the
operator-created CRD first:

```bash
for crd in $(oc get crd -o json | jq -r '.items[]|select(any(.metadata.ownerReferences[]?; .kind=="JobSetOperator"))|.metadata.name'); do
  oc patch crd "$crd" --type=json -p '[{"op":"remove","path":"/metadata/ownerReferences"}]'
done
oc delete clusterextension job-set
```

The JobSets keep running, without a controller, until the operator is
installed again. On reinstall, create the `cluster` CR again; the operator
takes ownership of the CRD again.

To remove the operator *and* its workloads on purpose, delete the JobSets,
then the `cluster` CR, then the `ClusterExtension`.

## Upgrade

- **1.0.0 → 1.0.1** works with the default settings (`CatalogProvided`,
  `crdUpgradeSafety: Strict`), and running pods are kept.
- Downgrades are refused under `CatalogProvided` and allowed with
  `SelfCertified`.

## Migrating from OLMv0

Deleting the Subscription, CSV and OperatorGroup and then creating a
`ClusterExtension` is not enough. OLMv0 leaves
`jobsetoperators.operator.openshift.io` behind, and OLMv1 refuses to adopt it
(`ObjectCollision`, phase `crds`; it is the only colliding object). Deleting
that CRD unblocks the install, but it starts the cascade above. The procedure
that keeps running workloads:

1. Delete the Subscription, the CSV and the OperatorGroup. The operand and
   the JobSets keep running.
2. Remove the ownerReferences from the operator-created CRD (the loop above).
3. Back up the `cluster` CR, then delete it.
4. Delete `jobsetoperators.operator.openshift.io`.
5. Create the `ClusterExtension` (keep the existing namespace; pin the same
   version and channel the Subscription used) and wait for `Installed`.
6. Restore the `cluster` CR.

## Suggested operator changes

- Stop setting an ownerReference from the `cluster` CR on
  `jobsets.jobset.x-k8s.io`. Deleting the operand would then leave user
  workloads in place, which also removes the hazard on OLMv1 uninstall and
  migration.
- Supporting the `AllNamespaces` install mode would remove the need for
  `watchNamespace`, which OLMv1 treats as the default.
