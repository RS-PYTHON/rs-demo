#!/usr/bin/env bash
# Copyright 2023-2026 Airbus, CS Group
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


# Standalone script to run rs-demo tests
# - runs notebooks
# - on failure: dumps last 100 lines of logs for each container
# - always cleans up docker compose

set -euo pipefail

#############################
# Configuration
#############################

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
COMPOSE_FILE="docker-compose-test-tag.yml"
LOG_LINES=200

# Output directory of the executed notebooks
OUTPUT_DIR="${SCRIPT_DIR}/local-mode/notebook-outputs"
rm -rf "${OUTPUT_DIR}"
mkdir -p "${OUTPUT_DIR}"

# Also write the log of this script in the output directory. If the run fails outside of the notebooks
# (e.g. the docker images cannot be pulled), the CI/CD report displays the error from this log
# (RS-PYTHON/actions report-notebooks).
exec > >(tee "${OUTPUT_DIR}/test-rs-demo.log") 2>&1
set -x

#############################
# Checkout branch
#############################

# Try to checkout in rs-demo the same branch name than in rs-server.
# If the branch doesn't exist, it's ok, we stay on the default branch.
git checkout "${BRANCH_NAME:-}" || true
git status

#############################
# Override branch in prefect yaml config files if it exists in rs-client-libraries
#############################

REPO_URL="https://github.com/RS-PYTHON/rs-client-libraries.git"

if [[ -n "${BRANCH_NAME:-}" ]]; then
  echo "Checking if branch '${BRANCH_NAME}' exists in rs-client-libraries..."

  if git ls-remote --exit-code --heads "${REPO_URL}" "${BRANCH_NAME}" >/dev/null 2>&1; then
    echo "✅ Branch exists. Updating YAML files."

    FILES=$(grep -rl "branch: develop" . --include="*.yaml" --include="*.yml" || true)

    for f in ${FILES}; do
      echo "Updating ${f}"
      sed -i "s!branch: develop!branch: ${BRANCH_NAME}!g" "${f}"
    done
  else
    echo "ℹ️ Branch '${BRANCH_NAME}' does not exist in rs-client-libraries. No YAML modification."
  fi
else
  echo "ℹ️ BRANCH_NAME not set. No YAML modification."
fi

#############################
# Start local mode
#############################

cd local-mode
DOCKER_TAG="${DOCKER_TAG:-latest}"
./test-docker-tag.sh "${DOCKER_TAG}"
docker compose -f "${COMPOSE_FILE}" up cicd -d

#############################
# Run notebooks & get status
#############################

set +e
./run-notebooks.sh
NOTEBOOKS_STATUS=$?
set -e

#############################
# Copy notebook logs from container
#############################

# Copy the directory content ('/.'), not the directory itself, because the output directory already exists
docker cp jupyter:/tmp/notebook-outputs/. "${OUTPUT_DIR}/" 2>/dev/null || true

#############################
# Check the blocking calls
#############################

# In the debug docker images, BlockBuster is activated in local mode (INSTALLED_BLOCKBUSTER=true and
# RSPY_LOCAL_MODE=true). It raises a BlockingError when a service calls a blocking function from an asyncio event loop.
# The error and its traceback are written in the service logs: save them (with the lines before, for the traceback).
BLOCKING_LOG="${OUTPUT_DIR}/blocking-errors.log"
docker compose -f "${COMPOSE_FILE}" logs --no-color 2>&1 | grep -B 15 "BlockingError" > "${BLOCKING_LOG}" || true
BLOCKING_ERRORS=$(grep -c "BlockingError" "${BLOCKING_LOG}" || true)

if [[ ${BLOCKING_ERRORS} -ne 0 ]]; then
  set +x
  echo ""
  echo "#############################################"
  echo "# ❌ BlockBuster detected blocking calls in the services (${BLOCKING_ERRORS} BlockingError found)"
  echo "# 📋 Showing the first 300 lines, the full log is in: ${BLOCKING_LOG}"
  echo "#############################################"
  head -n 300 "${BLOCKING_LOG}"
  set -x
fi

#############################
# Handle failure
#############################

if [[ ${NOTEBOOKS_STATUS} -ne 0 ]]; then
  echo ""
  echo "#############################################"
  echo "# ❌ One or more notebooks failed"
  echo "# 📋 Dumping container logs (last ${LOG_LINES} lines)"
  echo "#############################################"

  SERVICES=$(docker compose -f "${COMPOSE_FILE}" ps --services)

  for svc in ${SERVICES}; do
    echo ""
    echo "============================================================"
    echo "🧩 Service: ${svc}"
    echo "============================================================"
    docker compose -f "${COMPOSE_FILE}" logs --tail="${LOG_LINES}" "${svc}"
  done

  echo ""
  echo "#############################################"
  echo "# 🧹 Shutting down docker compose"
  echo "#############################################"

  docker compose -f "${COMPOSE_FILE}" down -v

  exit "${NOTEBOOKS_STATUS}"
fi

#############################
# Success path
#############################

docker compose -f "${COMPOSE_FILE}" down -v

if [[ ${BLOCKING_ERRORS} -ne 0 ]]; then
  echo ""
  echo "#############################################"
  echo "# ❌ Notebooks succeeded but BlockBuster detected blocking calls in the services"
  echo "#############################################"
  exit 1
fi

echo ""
echo "#############################################"
echo "# ✅ All notebooks executed successfully"
echo "#############################################"
