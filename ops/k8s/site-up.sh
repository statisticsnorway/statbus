#!/usr/bin/env bash
# Installs a StatBus site on a cluster from nothing, the way
# doc/kubernetes-install.md describes, so the whole path is one command on a
# development box and the guide's steps are tested by being run (task 3rpv14).
#
#   ops/k8s/site-up.sh <argo|flux> <site-dir> <version>
#
# <site-dir>: a StatBus checkout (at any commit) holding the site's
#   .env.config, .env.credentials and .users.yml. `sb config generate` runs
#   there; `sb k8s seal` writes <site-dir>-repo.
# <version>: the commit_short whose images and chart the site runs.
#
# Uses the current kubeconfig (ops/k8s-box.sh <flavour> env), SOPS_AGE_KEY_FILE
# and SOPS_AGE_RECIPIENTS from that env, and creates in the cluster: the git
# namespace with Soft Serve (the site repository), namespace statbus with the
# decrypted Secrets, the GitOps object pointing at the site repository, the
# upgrader's grant and deploy key, and on argo the Traefik postgres entrypoint.
set -euo pipefail
flavour=${1:?usage: site-up.sh <argo|flux> <site-dir> <version>}
site=$(cd "${2:?site-dir}" && pwd)
version=${3:?version}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
keys=${STATBUS_K8S_SITE_KEYS:-$root/tmp/k8s-site-keys}
repo=${STATBUS_K8S_SITE_REPO:-$site-repo}
ns=statbus
: "${SOPS_AGE_KEY_FILE:?source ops/k8s-box.sh $flavour env first}" "${SOPS_AGE_RECIPIENTS:?}"
step() { printf '\n== %s\n' "$*"; }

step "Keys (operator admin key and upgrader deploy key, in $keys)"
mkdir -p "$keys" && chmod 700 "$keys"
[ -f "$keys/admin_key" ] || ssh-keygen -q -t ed25519 -N '' -C admin -f "$keys/admin_key"
[ -f "$keys/deploy_key" ] || ssh-keygen -q -t ed25519 -N '' -C upgrader -f "$keys/deploy_key"
ssh_opts=(-i "$keys/admin_key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 23231)
# Git reaches Soft Serve through the port-forward below (ssh://localhost:23231).
export GIT_SSH_COMMAND="ssh -i $keys/admin_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"

step "Soft Serve (site repository server, namespace git)"
sed "s|@OPERATOR_SSH_PUBLIC_KEY@|$(cat "$keys/admin_key.pub")|" "$here/soft-serve.yaml" | kubectl apply -f - >/dev/null
kubectl -n git rollout status deploy/soft-serve --timeout=180s >/dev/null
kubectl -n git port-forward svc/soft-serve 23231:23231 >/dev/null 2>&1 &
pf=$!
trap 'kill $pf 2>/dev/null' EXIT
for _ in $(seq 30); do ssh "${ssh_opts[@]}" localhost info >/dev/null 2>&1 && break; sleep 1; done
soft() { ssh "${ssh_opts[@]}" localhost "$@"; }
soft repo list | grep -qx site || soft repo create site >/dev/null
soft user list | grep -qx upgrader || soft user create upgrader -k "'$(cat "$keys/deploy_key.pub")'" >/dev/null
soft repo collab add site upgrader read-write >/dev/null 2>&1 || true

step "Configuration (sb config generate in $site)"
# The site's name follows the box: a rebuilt box has a new IP, so the
# sslip.io name in .env.config is set from K8S_BOX_IP on every run.
if [ -n "${K8S_BOX_IP:-}" ]; then
    name="statbus.${K8S_BOX_IP//./-}.sslip.io"
    sed -i.bak -E "s#^(SITE_DOMAIN=).*#\1$name#; s#^((STATBUS|BROWSER_REST)_URL=https://).*#\1$name#" "$site/.env.config"
    rm -f "$site/.env.config.bak"
    echo "Site name $name (box $K8S_BOX_IP)"
fi
(cd "$site" && ./sb config generate)

step "Site repository ($repo): sb k8s seal, version $version"
if [ ! -d "$repo/.git" ]; then
    git init -q -b main "$repo"
    git -C "$repo" remote add origin ssh://localhost:23231/site
fi
(cd "$site" && ./sb k8s seal "$repo" --age "$SOPS_AGE_RECIPIENTS" --version "$version")
if [ "$flavour" = argo ]; then
    domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
    grep -q '^appArmorProfile:' "$repo/values-site.yaml" || cat >> "$repo/values-site.yaml" <<EOF
appArmorProfile: "Unconfined"   # Ubuntu 26.04 node, see doc/kubernetes-install.md
proxy: {serviceType: ClusterIP}
traefikPassthrough: {enabled: true, domain: "$domain"}
EOF
else
    grep -q '^appArmorProfile:' "$repo/values-site.yaml" || echo 'appArmorProfile: "Unconfined"   # Ubuntu 26.04 node, see doc/kubernetes-install.md' >> "$repo/values-site.yaml"
fi
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
sed -i.bak -E "s#^(traefikPassthrough: \{enabled: true, domain: \").*(\"\})#\1$domain\2#" "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
# Rewritten on every run, so siteURL follows SITE_DOMAIN.
sed -i.bak '/^upgrader:/,/^[^ ]/{/^upgrader:/d;/^  /d;}' "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
cat >> "$repo/values-site.yaml" <<EOF
upgrader:
  enabled: true
  repo: "ssh://soft-serve.git.svc.cluster.local:23231/site.git"
  gitops: "$([ "$flavour" = argo ] && echo argocd || echo flux)"
  siteURL: "https://$domain"
EOF
git -C "$repo" add -A
git -C "$repo" -c user.name=operator -c user.email=operator@statbus commit -q -m "StatBus $version" || true
git -C "$repo" push -q -u origin main

step "Secrets and ConfigMaps (sb k8s apply)"
(cd "$site" && ./sb k8s apply "$repo" -n "$ns")
host_key=$(ssh-keyscan -p 23231 localhost 2>/dev/null | awk '/ed25519/ {print $2" "$3}')
printf '[soft-serve.git.svc.cluster.local]:23231 %s\n' "$host_key" > "$keys/known_hosts"
kubectl -n "$ns" create secret generic statbus-site-deploy-key \
    --from-file=identity="$keys/deploy_key" --from-file=known_hosts="$keys/known_hosts" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null

url=ssh://soft-serve.git.svc.cluster.local:23231/site.git
if [ "$flavour" = argo ]; then
    step "Traefik postgres entrypoint, Argo CD repository and Application"
    kubectl apply -f "$here/traefik-postgres-entrypoint.yaml" >/dev/null
    kubectl -n argocd create secret generic repo-statbus-site \
        --from-literal=type=git --from-literal=url="$url" \
        --from-file=sshPrivateKey="$keys/deploy_key" \
        --dry-run=client -o yaml | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml | kubectl apply -f - >/dev/null
    kubectl -n argocd get cm argocd-ssh-known-hosts-cm -o json \
        | jq --arg l "$(cat "$keys/known_hosts")" '.data.ssh_known_hosts = ((.data.ssh_known_hosts // "") + "\n" + $l)' \
        | kubectl apply -f - >/dev/null
    kubectl apply -f - >/dev/null <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: statbus, namespace: argocd}
spec:
  project: default
  destination: {server: https://kubernetes.default.svc, namespace: $ns}
  source:
    repoURL: $url
    targetRevision: main
    path: chart
    helm: {releaseName: statbus, valueFiles: [../values-site.yaml]}
  syncPolicy: {automated: {prune: false, selfHeal: true}}
EOF
    kubectl apply -f "$here/upgrader-argocd-grant.yaml" >/dev/null
else
    step "Flux GitRepository and HelmRelease"
    kubectl -n flux-system create secret generic statbus-site-git \
        --from-file=identity="$keys/deploy_key" --from-file=known_hosts="$keys/known_hosts" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    kubectl apply -f - >/dev/null <<EOF
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata: {name: statbus-site, namespace: flux-system}
spec:
  interval: 1m
  url: $url
  ref: {branch: main}
  secretRef: {name: statbus-site-git}
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: {name: statbus, namespace: flux-system}
spec:
  interval: 5m
  releaseName: statbus
  targetNamespace: $ns
  timeout: 20m
  chart:
    spec:
      chart: ./chart
      sourceRef: {kind: GitRepository, name: statbus-site}
      valuesFiles: [./values-site.yaml]
      reconcileStrategy: Revision
EOF
    kubectl apply -f "$here/upgrader-flux-grant.yaml" >/dev/null
fi

step "Waiting for the migrations and the site"
for _ in $(seq 120); do
    kubectl -n "$ns" get job "migrate-$version" >/dev/null 2>&1 && break
    sleep 10
done
kubectl -n "$ns" wait --for=condition=complete "job/migrate-$version" --timeout=30m
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
for _ in $(seq 120); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true)
    case "$code" in 200|401) echo "https://$domain answers ($code)"; exit 0 ;; esac
    sleep 10
done
echo "site did not answer within 20 minutes; see kubectl -n $ns get pods" >&2
exit 1
