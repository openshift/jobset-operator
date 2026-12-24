all: build
.PHONY: all

SOURCE_GIT_TAG ?=$(shell git describe --long --tags --abbrev=7 --match 'v[0-9]*' || echo 'v1.0.2-$(SOURCE_GIT_COMMIT)')
SOURCE_GIT_COMMIT ?=$(shell git rev-parse --short "HEAD^{commit}" 2>/dev/null)

# Use go.mod go version as a single source of truth of Ginkgo version. 
GINKGO_VERSION ?= $(shell go list -m -f '{{.Version}}' github.com/onsi/ginkgo/v2)

GOLANGCI_LINT = $(shell pwd)/_output/tools/bin/golangci-lint
GOLANGCI_LINT_VERSION ?= v2.16.0

# OS_GIT_VERSION is populated by ART
# If building out of the ART pipeline, fallback to SOURCE_GIT_TAG
ifndef OS_GIT_VERSION
	OS_GIT_VERSION = $(SOURCE_GIT_TAG)
endif

# Include the library makefile
include $(addprefix ./vendor/github.com/openshift/build-machinery-go/make/, \
	golang.mk \
	targets/openshift/images.mk \
	targets/openshift/deps.mk \
)

# Exclude e2e tests from unit testing
GO_TEST_PACKAGES :=./pkg/... ./cmd/...

# Build with FIPS-or-die behaviour and without libopenssl linking. Keeps the
# -trimpath default from build-machinery-go, which this assignment overrides.
GO_BUILD_FLAGS :=-trimpath -tags strictfipsruntime,no_openssl

# Settings every FIPS image must carry. check-payload inspects built binaries
# but cannot detect that these were never set. GO_BUILD_FLAGS is checked
# expanded, not grepped: a later assignment could silently drop the tags.
FIPS_DOCKERFILES     := Dockerfile Dockerfile.ci
FIPS_DOCKER_REQUIRED := GOEXPERIMENT=strictfipsruntime GOFIPS140=v1.26.0 CGO_ENABLED=0
FIPS_BUILD_TAGS      := strictfipsruntime no_openssl
FIPS_FORBIDDEN       := boringcrypto crypto/tls/fipsonly

.PHONY: verify-fips
verify-fips:
	@rc=0; \
	for t in $(FIPS_BUILD_TAGS); do \
		echo '$(GO_BUILD_FLAGS)' | grep -qF -- "$$t" || { echo "FIPS: GO_BUILD_FLAGS is missing build tag '$$t' (expanded to: $(GO_BUILD_FLAGS))"; rc=1; }; \
	done; \
	for f in $(FIPS_DOCKERFILES); do \
		for s in $(FIPS_DOCKER_REQUIRED); do \
			grep -qF -- "$$s" "$$f" || { echo "FIPS: $$f is missing required setting: $$s"; rc=1; }; \
		done; \
		for s in $(FIPS_FORBIDDEN); do \
			if grep -qF -- "$$s" "$$f"; then echo "FIPS: $$f must not use: $$s"; rc=1; fi; \
		done; \
	done; \
	if [ $$rc -ne 0 ]; then echo "FIPS build settings check failed"; exit 1; fi; \
	echo "FIPS build settings OK"

IMAGE_REGISTRY :=registry.ci.openshift.org

# This will call a macro called "build-image" which will generate image specific targets based on the parameters:
# $0 - macro name
# $1 - target name
# $2 - image ref
# $3 - Dockerfile path
# $4 - context directory for image build
$(call build-image,ocp-jobset-operator,$(IMAGE_REGISTRY)/ocp/5.0:jobset-operator, ./Dockerfile.ci,.)

$(call verify-golang-versions,Dockerfile.ci)

GINKGO = $(shell pwd)/_output/tools/bin/ginkgo
.PHONY: ginkgo
ginkgo: ## Download ginkgo locally if necessary.
	test -s $(shell pwd)/_output/tools/bin/ginkgo || GOFLAGS=-mod=readonly GOBIN=$(shell pwd)/_output/tools/bin go install github.com/onsi/ginkgo/v2/ginkgo@$(GINKGO_VERSION)

test-e2e:
	go test -v -timeout 30m ./test/e2e/...
.PHONY: test-e2e

# Runs the upstream operand e2e tests against the deployed operator.
# Excludes the Workload-Aware Scheduling suite, see test-e2e-operand-scheduling.
test-e2e-operand: ginkgo
	RUN_OPERAND_TEST=true GINKGO=$(GINKGO) hack/e2e-test.sh
.PHONY: test-e2e-operand

# Runs the upstream operand's Workload-Aware Scheduling e2e tests
# (./test/e2e/scheduling/...) against the deployed operator.
# Requires a cluster that serves the scheduling.k8s.io/v1beta1 APIs, i.e. an
# OpenShift 5.1+ Tech Preview cluster with the GenericWorkload feature gate on
# the API server and --runtime-config=scheduling.k8s.io/v1beta1=true.
# The operator enables the JobSetWorkloadAwareSchedulingAPI operand feature gate
# automatically when it detects the WAS APIs; this target verifies that and runs
# the scheduling suite.
# Set INSTALL_CERT_MANAGER=false to skip installing cert-manager (e.g. when it is
# already managed by the cert-manager-operator) and DEPLOY_JOBSET_OPERATOR=false
# to skip deploying the operator/operand (e.g. when a prior CI step deployed
# them). Both default to true.
# Skips two specs that cannot pass here: the preemption spec needs a Ready
# untainted node with enough free CPU for the preemption gang (this CI cluster's
# nodes are too small), and the elastic-parallelism spec needs the ElasticJobSet
# feature gate, which the operator does not enable.
test-e2e-operand-scheduling: ginkgo
	RUN_OPERAND_TEST=true REQUIRE_WAS_APIS=true OPERAND_TEST_PATH="./test/e2e/scheduling/..." OPERAND_TEST_SKIP="preempt low-priority JobSet|patch Gang minCount" GINKGO=$(GINKGO) hack/e2e-test.sh
.PHONY: test-e2e-operand-scheduling

regen-crd:
	go build -o _output/tools/bin/controller-gen ./vendor/sigs.k8s.io/controller-tools/cmd/controller-gen
	rm manifests/jobset-operator.crd.yaml
	./_output/tools/bin/controller-gen crd paths=./pkg/apis/openshiftoperator/v1/... output:crd:dir=./manifests
	mv manifests/operator.openshift.io_jobsetoperators.yaml manifests/jobset-operator.crd.yaml
	cp manifests/jobset-operator.crd.yaml deploy/00_jobset-operator.crd.yaml


generate-clients:
	GO=GO111MODULE=on GOFLAGS=-mod=readonly hack/update-codegen.sh
.PHONY: generate-clients

generate-controller-manifests:
	hack/update-jobset-controller-manifests.sh
.PHONY: generate-controller-manifests

update-cluster-service-version:
	hack/update-cluster-service-version.sh
.PHONY: update-cluster-service-version

generate: generate-clients regen-crd generate-controller-manifests update-cluster-service-version
.PHONY: generate

golangci-lint:
		@[ -f $(GOLANGCI_LINT) ] || { \
    	set -e ;\
    	GOBIN=$(shell dirname $(GOLANGCI_LINT)) go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) ;\
    	}
.PHONY: golangci-lint

lint: golangci-lint
	$(GOLANGCI_LINT) run --verbose --print-resources-usage
.PHONY: lint

verify-codegen:
	GO=GO111MODULE=on GOFLAGS=-mod=readonly hack/verify-codegen.sh
.PHONY: verify-codegen

verify-controller-manifests:
	hack/verify-jobset-controller-manifests.sh
.PHONY: verify-controller-manifests

clean:
	$(RM) ./jobset-operator
	$(RM) -r ./_tmp
	$(RM) -r ./_output
.PHONY: clean
