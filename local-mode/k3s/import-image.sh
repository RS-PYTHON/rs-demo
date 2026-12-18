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

set -euo pipefail

cd "$(dirname "$0")/.."
compose_file="${COMPOSE_FILE:-docker-compose.yml}"
if [ "$#" -eq 0 ]; then
    set -- dask-eopf-mockup
fi

for service in "$@"; do
    container=$(docker compose -f "$compose_file" ps -q "$service")
    if [ -z "$container" ]; then
        echo "Compose service $service is not running" >&2
        exit 1
    fi
    image=$(docker inspect --format '{{.Config.Image}}' "$container")
    echo "Importing $image into k3s"
    docker image save "$image" | docker compose -f "$compose_file" exec -T k3s ctr -n k8s.io images import -
done
