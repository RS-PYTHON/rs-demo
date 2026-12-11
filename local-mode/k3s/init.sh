#!/bin/sh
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

set -eu
umask 077

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

kube() {
    kubectl --server=https://k3s:6443 "$@"
}

for i in $(seq 1 120); do
    if [ -s "$KUBECONFIG" ] && kube get --raw=/readyz >/dev/null 2>&1; then
        break
    fi
    if [ "$i" = 120 ]; then
        echo "k3s API did not become ready" >&2
        exit 1
    fi
    sleep 2
done

kube apply -f /config/rbac.yaml
: "${S3_ACCESSKEY:?S3_ACCESSKEY is required}"
: "${S3_SECRETKEY:?S3_SECRETKEY is required}"
kube create secret generic rs-dpr-service-obs -n processing \
    --from-literal="S3_ACCESSKEY=$S3_ACCESSKEY" \
    --from-literal="S3_SECRETKEY=$S3_SECRETKEY" --dry-run=client -o yaml | kube apply -f -

for i in $(seq 1 60); do
    token=$(kube get secret rs-dpr-service-token -n processing -o 'jsonpath={.data.token}')
    ca=$(kube get secret rs-dpr-service-token -n processing -o 'jsonpath={.data.ca\.crt}')
    if [ -n "$token" ] && [ -n "$ca" ]; then
        break
    fi
    if [ "$i" = 60 ]; then
        echo "ServiceAccount token was not populated" >&2
        exit 1
    fi
    sleep 2
done
printf '%s' "$token" | base64 -d > /out/token
printf '%s' "$ca" | base64 -d > /out/ca.crt
printf '%s' processing > /out/namespace
chmod 0444 /out/token /out/ca.crt /out/namespace
