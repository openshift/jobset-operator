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
export JOBSET_CONTROLLER_DIR="${JOBSET_CONTROLLER_DIR:-${SCRIPT_ROOT}/upstream/jobset/src}"

if [ ! -f "${JOBSET_CONTROLLER_DIR}/Makefile" ]; then
  git -C "${SCRIPT_ROOT}" submodule update --init upstream/jobset/src
fi

"${SCRIPT_ROOT}/hack/update-jobset-controller-manifests.sh"

pushd "${SCRIPT_ROOT}"

if [ -n "$(git status --porcelain -- bindata/assets/jobset-controller-generated/)" ];then
    popd
    echo "assets do not match the upstream/jobset/src submodule. Please run make generate-controller-manifests" >&2
    exit 2
fi

if [ -n "$(git status --porcelain -- deploy/)" ];then
    popd
    echo "deploy assets do not match the upstream/jobset/src submodule. Please run make generate-controller-manifests" >&2
    exit 2
fi

popd