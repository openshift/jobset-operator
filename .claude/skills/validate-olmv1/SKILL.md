---
name: validate-olmv1
description: Run the OLMv1 lifecycle checks for the JobSet Operator on a live OpenShift 5.x cluster (ClusterExtension install, watchNamespace rules, upgrades and CRD upgrade safety, uninstall without losing workloads, OLMv0 to OLMv1 migration) and produce a pass/fail report. Use when asked to test, reproduce or re-validate OLMv1 support for job-set, or before releasing a bundle that changes install modes, CRDs or the upgrade graph.
---

# Validate the JobSet Operator on OLMv1

`validate-olmv1.sh` installs `job-set` from a catalog through OLMv1
`ClusterExtension`s, runs the scenarios below against the cluster you are logged
into, and writes `results.tsv`, `report.md` and `run.log` to the evidence
directory. The background and the procedures it checks are in
[docs/olmv1.md](../../../docs/olmv1.md).

## Prerequisites

* OpenShift 5.x with OLMv1 (`clusterextensions.olm.operatorframework.io`) and `kube:admin`.
* cert-manager. Without it the operand never becomes Available.
* `oc`, `jq`, `curl`.
* Nothing else on the cluster that you need from `job-set`.

**Destructive:** the script deletes `openshift-jobset-operator`, every CRD the operator owns and every
`JobSet` in the cluster, more than once. `-y` is required.

## Usage

```bash
SK=.claude/skills/validate-olmv1
$SK/validate-olmv1.sh -y                          # all phases (about 25 min)
$SK/validate-olmv1.sh --phase install -y          # one phase; repeat or comma-separate
$SK/validate-olmv1.sh --include-hazard -y         # also reproduce the uninstall hazard
$SK/validate-olmv1.sh --phase cleanup -y          # return the cluster to a clean state
```

Options: `--evidence-dir DIR` (default `./olmv1-evidence-<timestamp>`), `--catalog NAME`
(default `openshift-redhat-operators`; point it at a ClusterCatalog of a candidate build).
Environment overrides for new releases: `CHANNEL`, `FROM_CHANNEL`, `UP_FROM`, `UP_MID`
(optional intermediate hop), `UP_TO`. Current defaults: `CHANNEL=stable-v1.0 FROM_CHANNEL=stable-v1.0 UP_FROM=1.0.0 UP_TO=1.0.1`.

The `catalog` phase reads the install modes of the `UP_TO` bundle from catalogd. Installs set
`watchNamespace` only when the bundle lacks `AllNamespaces`, and the expected outcome of N01
and N02 follows the advertised modes, so the script keeps working when the install modes change.

## Phases and scenarios

| Phase | IDs | Checks |
|---|---|---|
| `catalog` | CAT-01 | versions, channels and install modes of `job-set` |
| `install` | I01–I07 | install; operand; a running `JobSet`; status; uninstall with no workloads; reinstall; uninstall while a workload runs after orphaning the operator-created CRDs (workload must survive, CRD must be re-owned) |
| `install --include-hazard` | I08–I09 | delete the ClusterExtension with a workload running and nothing orphaned; reinstall |
| `negative` | N01–N05 | no `watchNamespace`; a different `watchNamespace`; unknown config key; `spec.namespace` missing then created; second ClusterExtension for the package |
| `upgrade` | U01–U07 | install `UP_FROM` with a running workload; upgrade to `UP_TO` (with `UP_MID` set: direct jump refused, hop through `UP_MID`, a CRD upgrade safety block is recorded as U03a/U04a and retried with `enforcement: None`); new workload after upgrade; downgrade refused under `CatalogProvided`; downgrade with `SelfCertified` |
| `migration` | M01–M04 | OLMv0 Subscription install with a running workload; ClusterExtension for the same version; if it collides, the documented procedure (orphan CRDs, remove and restore the CR, delete colliding objects) must keep the running pods |

`all` runs `cleanup catalog install negative upgrade cleanup migration cleanup`.

## Expected results (OCP 5.1, December 2026)

* CAT-01: versions 1.0.0 and 1.0.1 in `stable-v1.0`; install modes `OwnNamespace`, `SingleNamespace`.
* I01–I07, I09, N01–N05, U01, U04–U06, M01, M03 and M04 pass (U02 and U03 run only when
  `UP_MID` is set). N02 passes because 1.0.x accepts another watch namespace
  (`SingleNamespace`). U07 (informational): the SelfCertified downgrade is accepted.
* **I08 fails by design:** deleting the ClusterExtension deletes `jobsetoperators.operator.openshift.io`,
  then the `cluster` CR, then `jobsets.jobset.x-k8s.io`, and every `JobSet` with it. I07 shows
  that orphaning the CRD first avoids it.
* **M02 fails:** the ClusterExtension won't adopt the `jobsetoperators.operator.openshift.io` CRD
  that OLMv0 left behind (`ObjectCollision`). M03 shows the procedure that keeps workloads.

## Reading failures

* Rejections are reported on the ClusterExtension's `Progressing` condition: `Retrying`
  (transient, for example a missing namespace or an upgrade the graph forbids) or
  `InvalidConfiguration` (terminal, for example bad `watchNamespace`). `Installed` stays empty.
* Collisions name only the phase on the ClusterExtension. The objects are in
  `oc get clusterobjectset -o json` under `.status.observedPhases[].objectDetails`; the
  script saves them to `migration-collisions.txt`.
* `ClusterExtension` errors back off. After fixing the cause, a spec change (the script
  adds an annotation) makes OLM retry at once.
* The validating webhook can be unavailable for a few seconds while the operand rolls out;
  the script retries workload creation for two minutes.
