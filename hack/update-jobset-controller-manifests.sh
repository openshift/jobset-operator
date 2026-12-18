#!/usr/bin/env bash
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
JOBSET_ASSETS_DIR="${SCRIPT_ROOT}/bindata/assets/jobset-controller-generated"
JOBSET_DEPLOY_DIR="${SCRIPT_ROOT}/deploy"
JOBSET_CONTROLLER_DIR="${JOBSET_CONTROLLER_DIR:-${SCRIPT_ROOT}/upstream/jobset/src}"
JOBSET_NAMESPACE="${JOBSET_NAMESPACE:-openshift-jobset-operator}"

# Ensure yq is installed
if ! command -v yq &> /dev/null; then
    echo "yq is not installed. Installing yq..."
    go install -mod=readonly github.com/mikefarah/yq/v4@v4.45.1
fi

if [ ! -f "${JOBSET_CONTROLLER_DIR}/Makefile" ]; then
  echo "${JOBSET_CONTROLLER_DIR} is not populated. Run 'git submodule update --init upstream/jobset/src'" >&2
  exit 1
fi

# Work on a copy of the upstream kustomize config so the submodule is never modified.
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
cp -r "${JOBSET_CONTROLLER_DIR}/config" "${WORK_DIR}/config"

# ensure kustomize exists or download it (installed into the submodule's gitignored bin/)
GOFLAGS='-mod=readonly' make -C "${JOBSET_CONTROLLER_DIR}" kustomize
KUSTOMIZE="${JOBSET_CONTROLLER_DIR}/bin/kustomize"

if [ -d "${JOBSET_ASSETS_DIR}" ];then
  rm -r "${JOBSET_ASSETS_DIR}"
fi
mkdir -p "${JOBSET_ASSETS_DIR}"

pushd "${WORK_DIR}/config/default"
  "${KUSTOMIZE}" edit add patch --path "webhookcainjection_patch.yaml"
  "${KUSTOMIZE}" edit add patch --path "certmanager_metrics_manager_patch.yaml"
  "${KUSTOMIZE}" edit set namespace "${JOBSET_NAMESPACE}"
  "${KUSTOMIZE}" edit remove resource "../components/internalcert"
  "${KUSTOMIZE}" edit add resource "../components/certmanager"
  "${KUSTOMIZE}" edit add resource "../prometheus"
popd
pushd "${WORK_DIR}/config/components/manager"
  "${KUSTOMIZE}" edit set image controller='${CONTROLLER_IMAGE}:latest'
popd
pushd "${WORK_DIR}/config/components/prometheus"
  "${KUSTOMIZE}" edit add patch --path monitor_tls_patch.yaml --kind ServiceMonitor
popd
"${KUSTOMIZE}" build "${WORK_DIR}/config/default" -o "${JOBSET_ASSETS_DIR}"

# post processing
pushd "${JOBSET_ASSETS_DIR}"
  # we don't need the namespace object
  rm ./v1_namespace_openshift-jobset-operator.yaml
  # we supply our own config
  rm ./v1_configmap_jobset-manager-config.yaml

  # mirror operand RBAC to the operator
  rm -f "${JOBSET_DEPLOY_DIR}/06_operand_clusterrole.yaml"
  rm -f "${JOBSET_DEPLOY_DIR}/08_operand_role.yaml"

cat >"${JOBSET_DEPLOY_DIR}/06_operand_clusterrole.yaml" <<EOL
kind: ClusterRole
apiVersion: rbac.authorization.k8s.io/v1
metadata:
  name: jobset-operand
rules:
EOL
cat >"${JOBSET_DEPLOY_DIR}/08_operand_role.yaml" <<EOL
kind: Role
apiVersion: rbac.authorization.k8s.io/v1
metadata:
  name: jobset-operand
  namespace: openshift-jobset-operator
rules:
EOL

  for clusterRole in rbac.authorization.k8s.io_v1_clusterrole_*.yaml; do
    yq -oyaml ".rules" "$clusterRole" >> "${JOBSET_DEPLOY_DIR}/06_operand_clusterrole.yaml"
  done
  for role in rbac.authorization.k8s.io_v1_role_*.yaml; do
    yq -oyaml ".rules" "$role" >> "${JOBSET_DEPLOY_DIR}/08_operand_role.yaml"
  done
popd
