# Tracking the JobSet operand with a git submodule

## Summary

The operator ships manifests (CRD, webhooks, RBAC, Deployment, cert-manager
resources, ServiceMonitor) for the JobSet controller. Those manifests are
generated from the upstream kustomize config in
[kubernetes-sigs/jobset](https://github.com/kubernetes-sigs/jobset).

We now pin that source as a git submodule at `upstream/jobset/src`, tracking
`main`, following the same pattern as the
[kueue-operator](https://github.com/openshift/kueue-operator)
(`upstream/kueue/src` → `kubernetes-sigs/kueue`).

```
[submodule "upstream/jobset/src"]
	path = upstream/jobset/src
	url = https://github.com/kubernetes-sigs/jobset.git
	branch = main
```

## What it replaces

Previously an `operand-git-ref` file held a branch or tag name (`main`).
The scripts then cloned `openshift/kubernetes-sigs-jobset` at that ref:

- `hack/update-jobset-controller-manifests.sh` expected a clean checkout at
  `~/go/src/sigs.k8s.io/jobset`, ran `git checkout <ref>` in it, edited the
  kustomization files in place, then put them back.
- `hack/verify-jobset-controller-manifests.sh` cloned the fork into a temp dir.
- `hack/e2e-test.sh` cloned the fork again to run the operand e2e suite.

## Why the submodule is better

1. **It pins an exact commit, not a branch name.** `operand-git-ref`
   contained `main`. That is a moving target, not a pin. What the
   generated assets came from depended on when someone ran the script.
   A submodule records an exact SHA in the tree. `git submodule status` shows
   which upstream commit produced `bindata/assets/jobset-controller-generated/`.

2. **It is reproducible and reviewable.** A bump is one PR that contains the
   submodule pointer change and the regenerated assets together. A reviewer
   can see the upstream range (`old-sha..new-sha`) next to the manifest diff.
   With a branch ref, two runs of `verify` could disagree just because upstream
   moved in the meantime.

3. **Verify and e2e test the same source.** Manifest verification and the
   operand e2e suite now both read `upstream/jobset/src`. Before, each script
   made its own clone, so they could resolve `main` to different commits.

4. **No setup on the developer's machine.** You no longer need a clean
   checkout of the operand at a fixed `$GOPATH` path, and the script no longer
   runs `git checkout` in someone else's working tree. Run
   `git submodule update --init` and you're done. The update script also
   builds from a temp copy of `config/`, so it never modifies the submodule.

5. **It works with automated bumps.** `make submodule-workflow` bumps the
   submodule and regenerates the assets in one step. That makes it easy for
   bots or Renovate to open bump PRs, the same way kueue-operator does
   (`Update upstream kueue submodule to <sha>`).

6. **It's consistent across operators.** kueue-operator already works this
   way. One layout (`upstream/<project>/src`) and one set of make targets mean
   less to learn when you move between operators.

7. **No fork to maintain.** Before, someone had to keep rebasing the
   `openshift/kubernetes-sigs-jobset` fork, run `go mod vendor`, and keep its
   carry commits alive. Now the operand is built straight from an upstream
   commit plus an explicit (currently empty) patch set. A bump is just
   `make submodule-workflow`.

## Trade-offs

- Contributors who need the source must clone with `--recurse-submodules` or
  run `git submodule update --init`. The verify and e2e scripts initialize the
  submodule automatically when it is missing.
- Downstream code changes can no longer be commits on a fork branch. They
  become patch files in `upstream/jobset/patch/`, as in kueue-operator. A patch
  that no longer applies after a bump makes the build fail loudly. That is the
  point: every carry stays visible and has to be justified.
- The submodule has its own `go.mod`, so `go build ./...`, `go vet` and
  golangci-lint ignore it. `GO_FILES` in the Makefile excludes `upstream/`
  from gofmt.

## Building the operand image

The operand image is built in this repository, from the submodule, so the
`openshift/kubernetes-sigs-jobset` fork is no longer needed:

| File | Purpose | Replaces (in the fork) |
|------|---------|------------------------|
| `upstream/jobset/build.sh` | Applies `patch/*.patch`, then runs `go build` for `bin/manager` (no tool downloads, so hermetic builds work) | `Makefile-ocp.mk` `build-ocp` |
| `upstream/jobset/utils.sh` | `apply_patches` (idempotent) | — |
| `upstream/jobset/patch/` | Downstream carry patches (none today) | `upstream<carry>` commits |
| `Dockerfile.jobset` | Konflux/production image (registry.redhat.io builder, ubi-minimal, FIPS `strictfipsruntime`, same labels and CPE) | `Dockerfile.ocp` |
| `Dockerfile.ci.jobset` | Prow/CI image | `Dockerfile.ci` |
| `.tekton/jobset-operand-main-{push,pull-request}.yaml` | Konflux `jobset-operand-main` component; runs on changes under `upstream/jobset/` | the fork's `.tekton/` |

Upstream does not vendor dependencies. The hermetic Konflux build prefetches
Go modules with `prefetch-input: {"type": "gomod", "path": "upstream/jobset/src"}`
instead of relying on the fork's `go mod vendor` drop commits.

### What happened to the fork's carry commits

Every commit in `openshift/kubernetes-sigs-jobset` that is not in upstream was
reviewed (as of 2026-12-17, the fork was 11 commits behind upstream `main`):

| Carry | Disposition |
|-------|-------------|
| `Dockerfile.ocp`, `Dockerfile.ci`, `Makefile-ocp.mk` | Ported: `Dockerfile.jobset`, `Dockerfile.ci.jobset`, `build.sh` |
| `.tekton/` Konflux pipelines | Ported to this repo's `.tekton/` |
| `vendor/` (`upstream<drop>: go mod vendor`) | Dropped; replaced by Konflux gomod prefetch |
| `Makefile` tweaks (skip python-sdk, exclude vendor from fmt, pin ginkgo) | Dropped; only needed for the fork's own CI |
| `hack/crdschema`, `pkg/util/crdschema` | Dropped; not referenced by any Makefile target or build path. Generated manifests are identical without it |
| `.snyk` (ignores SHA1 in `jobset_controller.go`) | Dropped; re-add here if Snyk scanning of the operand source is required |
| `OWNERS`, `renovate.json`, `.ci-operator.yaml`, `.gitignore`, `.claude/` | Repo administration; this repo already has its own |

No carry changed the controller's runtime code, so there are no patch files yet.

## Workflow

```bash
# First checkout
git submodule update --init upstream/jobset/src

# Bump to latest upstream main and regenerate manifests
make submodule-workflow

# Regenerate from the currently pinned commit only
make generate-controller-manifests

# Check that the committed assets match the pinned commit
make verify-controller-manifests

# Commit
git add upstream/jobset/src bindata/ deploy/
git commit -m "Update upstream jobset submodule to <sha>"
```

To track a different branch (for example a release branch):

```bash
git config -f .gitmodules submodule.upstream/jobset/src.branch release-0.11
git submodule update --remote upstream/jobset/src
```
