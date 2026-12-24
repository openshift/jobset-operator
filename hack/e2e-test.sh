#!/usr/bin/env bash

# Copyright 2025 The Kubernetes Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_ROOT="$(realpath "$(dirname "$(readlink -f "$0")")"/..)"

# Upstream tests use kubectl instead of oc.
# We need to symlink oc to kubectl
KUBECTL_PATH="$(mktemp -d)"
export PATH=${KUBECTL_PATH}:${PATH}
if ! which kubectl >/dev/null; then
  ln -s "$(which oc)" "${KUBECTL_PATH}/kubectl"
fi

if [ -z "$KUBECONFIG" ]; then
  echo "KUBECONFIG is empty"
  exit 1
fi

# Installation toggles. Both default to "true" (install) so existing CI
# callers are unaffected. Set either to "false" to skip the corresponding
# step when the cluster already provides it, e.g. cert-manager installed via
# the cert-manager-operator, or the jobset operator/operand deployed by a
# prior CI step.
INSTALL_CERT_MANAGER="${INSTALL_CERT_MANAGER:-true}"
DEPLOY_JOBSET_OPERATOR="${DEPLOY_JOBSET_OPERATOR:-true}"

function is_true {
  case "${1,,}" in
    true|1|yes) return 0 ;;
    *) return 1 ;;
  esac
}

if is_true "${DEPLOY_JOBSET_OPERATOR}"; then
  if [ -z "$RELATED_IMAGE_OPERAND_IMAGE" ]; then
    echo "RELATED_IMAGE_OPERAND_IMAGE is empty"
    exit 1
  fi
  if [ -z "$OPERATOR_IMAGE" ]; then
    echo "OPERATOR_IMAGE is empty"
    exit 1
  fi
fi

# Operand test suites (Ginkgo packages, relative to the operand repository
# root) to run, e.g. "./test/e2e/scheduling/...". When unset, the script runs
# the upstream default e2e suite followed by the feature-gated customconfigs
# suite (with operator reconciliation paused). The Workload-Aware Scheduling
# suite (./test/e2e/scheduling/...) is deliberately excluded from the default
# because it requires a cluster that serves the scheduling.k8s.io/v1beta1 APIs.
# Use OPERAND_TEST_PATH to override (see the test-e2e-operand-scheduling
# Makefile target).
OPERAND_TEST_PATH="${OPERAND_TEST_PATH:-}"

# Spec description regular expression passed to ginkgo --skip to exclude specs
# that cannot pass in this environment (e.g. missing feature gates or cluster
# capacity). Leave empty to run everything.
OPERAND_TEST_SKIP="${OPERAND_TEST_SKIP:-}"

OPERAND_CLONE_PATH=""
OPERATOR_RECONCILIATION_PAUSED="false"

GINKGO_JUNIT_OPTS=""
GINKGO_JUNIT_OPTS_CUSTOMCONFIGS=""
GINKGO_SKIP_ARGS=()
if [ -n "${OPERAND_TEST_SKIP}" ]; then
  GINKGO_SKIP_ARGS=(--skip "${OPERAND_TEST_SKIP}")
fi
if [ -n "${ARTIFACT_DIR:-}" ]; then
  GINKGO_JUNIT_OPTS="--junit-report=${ARTIFACT_DIR}/junit_report.xml"
  GINKGO_JUNIT_OPTS_CUSTOMCONFIGS="--junit-report=${ARTIFACT_DIR}/junit_report_customconfigs.xml"
fi

cleanup() {
  if [ "${OPERATOR_RECONCILIATION_PAUSED}" == "true" ]; then
    resume_operator_reconciliation || true
  fi
  if [ -n "$OPERAND_CLONE_PATH" ]; then
    rm -rf "${OPERAND_CLONE_PATH}"
  fi
  rm -rf "${KUBECTL_PATH}"
}
trap "cleanup" EXIT SIGINT

function require_was_apis {
  echo "Checking that the cluster serves the Workload-Aware Scheduling APIs (scheduling.k8s.io/v1beta1)..."
  local discovered
  if ! discovered="$(oc get --raw /apis/scheduling.k8s.io/v1beta1 2>&1)"; then
    cat <<EOF
ERROR: unable to query /apis/scheduling.k8s.io/v1beta1 on the cluster.

The scheduling e2e tests require a cluster that serves the Kubernetes
Workload-Aware Scheduling APIs, e.g. an OpenShift 5.1+ Tech Preview cluster
with the GenericWorkload feature gate on the API server and
--runtime-config=scheduling.k8s.io/v1beta1=true.

Error from the API server: ${discovered}
EOF
    exit 1
  fi
  local missing=()
  for kind in workloads podgroups; do
    if ! echo "${discovered}" | grep -q "\"name\":\"${kind}\""; then
      missing+=("${kind}")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    cat <<EOF
ERROR: the cluster does not serve the scheduling.k8s.io/v1beta1 resources: ${missing[*]}

The scheduling e2e tests require a cluster that serves the Kubernetes
Workload-Aware Scheduling APIs, e.g. an OpenShift 5.1+ Tech Preview cluster
with the GenericWorkload feature gate on the API server and
--runtime-config=scheduling.k8s.io/v1beta1=true.
EOF
    exit 1
  fi
  echo "scheduling.k8s.io/v1beta1 Workload and PodGroup APIs are served."
}

function verify_operand_was_gate_enabled {
  echo "Verifying the operator enabled the JobSetWorkloadAwareSchedulingAPI feature gate in the operand configuration..."
  if ! oc get configmap jobset-manager-config -n openshift-jobset-operator -o yaml | grep -q "JobSetWorkloadAwareSchedulingAPI"; then
    cat <<EOF >&2
ERROR: the operand configuration (ConfigMap jobset-manager-config, key
controller_manager_config.yaml) does not have the JobSetWorkloadAwareSchedulingAPI
feature gate enabled.

The operator enables the gate only when it detects the Workload-Aware
Scheduling APIs. Check the operator logs and make sure the cluster serves
scheduling.k8s.io/v1beta1.
EOF
    exit 1
  fi
  echo "JobSetWorkloadAwareSchedulingAPI feature gate is enabled in the operand configuration."
}

function cert_manager_deploy {
  oc apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.17.0/cert-manager.yaml
  oc -n cert-manager wait --for condition=ready pod -l app.kubernetes.io/instance=cert-manager --timeout=2m
}

function deploy_jobset_operator {
  echo "Define operator and operand images built in CI"
  sed -i -e "s|\${OPERAND_IMAGE}|$RELATED_IMAGE_OPERAND_IMAGE|g" -e "s|\${OPERATOR_IMAGE}|$OPERATOR_IMAGE|g" deploy/12_deployment.yaml

  echo "Apply the resources under deploy directory"
  # Error is totally expected in here. Because we are applying
  # ordered resources in an unordered way (i.e. CRD should be ready when CR is applied).
  # A few simply retry should work.
  RETRY_COUNT=0
  while true; do
      if oc apply -f deploy/ --server-side; then
          break
      else
          RETRY_COUNT=$((RETRY_COUNT + 1))
          if [[ $RETRY_COUNT -ge 3 ]]; then
              exit 1
          fi
          sleep 1
      fi
  done
  echo "Wait for the deployments to be available"
  oc wait deployment jobset-operator -n openshift-jobset-operator --for=create --timeout=2m
  oc wait deployment jobset-operator -n openshift-jobset-operator --for=condition=Available --timeout=5m
  oc wait deployment jobset-controller-manager -n openshift-jobset-operator --for=create --timeout=2m
  oc wait deployment jobset-controller-manager -n openshift-jobset-operator --for=condition=Available --timeout=5m
}

function pause_operator_reconciliation {
  echo "Pausing jobset-operator reconciliation (managementState: Unmanaged)"
  oc patch jobsetoperator.operator.openshift.io cluster --type=merge -p '{"spec":{"managementState":"Unmanaged"}}'
  OPERATOR_RECONCILIATION_PAUSED="true"
}

function resume_operator_reconciliation {
  echo "Resuming jobset-operator reconciliation (managementState: Managed)"
  oc patch jobsetoperator.operator.openshift.io cluster --type=merge -p '{"spec":{"managementState":"Managed"}}'
  OPERATOR_RECONCILIATION_PAUSED="false"
  oc -n openshift-jobset-operator wait deployment/jobset-operator --for=condition=Available --timeout=5m
}

function run_e2e_operand_tests() {
  OPERAND_CLONE_PATH="$(mktemp -d)"
  BRANCH="$(cat "${SCRIPT_ROOT}/operand-git-ref")"
  git clone -b "${BRANCH}" "https://github.com/openshift/kubernetes-sigs-jobset" "${OPERAND_CLONE_PATH}"
  pushd "${OPERAND_CLONE_PATH}"
    GO_VERSION=$(grep "^go " go.mod | awk '{print $2}')
    # extract the version in "1.24" format
    MAJOR_GO_VERSION=$(echo "${GO_VERSION}" | awk -F'.' '{print $1"."$2}')
    echo "GO_VERSION: $GO_VERSION MAJOR_GO_VERSION: $MAJOR_GO_VERSION"
    if ! go version | grep -q "go${MAJOR_GO_VERSION}"; then
      wget https://go.dev/dl/go"${GO_VERSION}".linux-amd64.tar.gz
      tar -xzf "go${GO_VERSION}.linux-amd64.tar.gz"
      export PATH=${OPERAND_CLONE_PATH}/go/bin:$PATH
    fi
    if [ -n "${OPERAND_TEST_PATH}" ]; then
      # Custom suite selection (e.g. the Workload-Aware Scheduling suite via
      # the test-e2e-operand-scheduling Makefile target). These suites run
      # against the operator-managed configuration, so the operator
      # reconciliation is left enabled.
      echo "Running e2e tests for operand: ${OPERAND_TEST_PATH}"
      NAMESPACE=openshift-jobset-operator $GINKGO ${GINKGO_JUNIT_OPTS} "${GINKGO_SKIP_ARGS[@]}" -v ${OPERAND_TEST_PATH}
    else
      # Default suite runs against the operator-managed (shipped) configuration.
      echo "Running e2e tests for operand: ./test/e2e"
      NAMESPACE=openshift-jobset-operator $GINKGO ${GINKGO_JUNIT_OPTS} "${GINKGO_SKIP_ARGS[@]}" -v "./test/e2e"

      # The customconfigs suite enables alpha feature gates (InPlaceRestart, RestartJob,
      # ExecutionAttemptsTracking) by patching the jobset-manager-config configmap and
      # restarting the operand deployment, and restores the configuration in AfterSuite.
      # Pause the operator reconciliation around this suite so it does not revert
      # those temporary changes back to the defaults.
      pause_operator_reconciliation
      NAMESPACE=openshift-jobset-operator $GINKGO ${GINKGO_JUNIT_OPTS_CUSTOMCONFIGS} -v "./test/e2e/customconfigs/..."
      resume_operator_reconciliation
    fi
  popd
}

if [ "${REQUIRE_WAS_APIS:-}" == 'true' ]; then
  require_was_apis
fi
if is_true "${INSTALL_CERT_MANAGER}"; then
  cert_manager_deploy
else
  echo "Skipping cert-manager installation (INSTALL_CERT_MANAGER=${INSTALL_CERT_MANAGER})"
fi
if is_true "${DEPLOY_JOBSET_OPERATOR}"; then
  deploy_jobset_operator
else
  echo "Skipping jobset operator deployment (DEPLOY_JOBSET_OPERATOR=${DEPLOY_JOBSET_OPERATOR})"
fi
if [ "${REQUIRE_WAS_APIS:-}" == 'true' ]; then
  verify_operand_was_gate_enabled
fi
if [ "${RUN_OPERAND_TEST:-}" == 'true' ]; then
  run_e2e_operand_tests
fi
