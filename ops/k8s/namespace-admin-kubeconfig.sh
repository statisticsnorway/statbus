#!/usr/bin/env bash
# Run by the CLUSTER administrator: create namespace <ns> and a kubeconfig
# for the StatBus site administrator that holds only the built-in "admin"
# role in that namespace (no cluster rights), as doc/kubernetes-install.md
# "Namespace-only access" describes. Prints the kubeconfig path.
#
#   ops/k8s/namespace-admin-kubeconfig.sh <ns> <out-file> [server-url]
#
# server-url: the API address the site administrator reaches (default: the
# current context's).
{
set -euo pipefail
ns=${1:?namespace}
out=${2:?output kubeconfig file}
server=${3:-$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')}
kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$ns" create serviceaccount statbus-site-admin --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$ns" create rolebinding statbus-site-admin --clusterrole=admin \
    --serviceaccount="$ns:statbus-site-admin" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
token=$(kubectl -n "$ns" create token statbus-site-admin --duration=720h)
ca=$(kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
umask 077
cat > "$out" <<EOT
apiVersion: v1
kind: Config
clusters:
  - name: site
    cluster: {server: "$server", certificate-authority-data: "$ca"}
users:
  - name: statbus-site-admin
    user: {token: "$token"}
contexts:
  - name: statbus
    context: {cluster: site, user: statbus-site-admin, namespace: "$ns"}
current-context: statbus
EOT
echo "$out"
}
