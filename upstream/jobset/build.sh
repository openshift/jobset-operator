#!/usr/bin/env bash
# shellcheck disable=SC1091
#
# Builds the JobSet controller (operand) binary from the upstream/jobset/src
# submodule. Used by Dockerfile.jobset (Konflux) and Dockerfile.ci.jobset (Prow).
#
# This calls `go build` directly instead of upstream `make build`, because that
# target downloads tools (controller-gen, etc.) and regenerates manifests, which
# does not work in a hermetic build.

set -eou pipefail

cd "$(dirname "$0")"
. utils.sh

apply_patches

GIT_COMMIT="${GIT_COMMIT:-$(git -C src rev-parse HEAD 2>/dev/null || echo unknown)}"
GIT_TAG="${GIT_TAG:-$(git -C src describe --tags --dirty --always 2>/dev/null || echo unknown)}"
LD_FLAGS="-X 'sigs.k8s.io/jobset/pkg/version.GitVersion=${GIT_TAG}' -X 'sigs.k8s.io/jobset/pkg/version.GitCommit=${GIT_COMMIT}'"

cd src
# FIPS settings (GOEXPERIMENT=strictfipsruntime, GOFIPS140, -tags=strictfipsruntime,no_openssl,
# CGO_ENABLED=0) are set by the Dockerfiles, since only the Red Hat Go toolchain supports them.
CGO_ENABLED="${CGO_ENABLED:-1}" \
GOOS="${TARGETOS:-linux}" \
GOARCH="${TARGETARCH:-$(go env GOARCH)}" \
  go build -mod=readonly -ldflags="${LD_FLAGS}" -o bin/manager main.go
