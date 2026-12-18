#!/usr/bin/env bash
# Installs a StatBus site on a cluster from nothing, the way
# doc/kubernetes-install.md describes, so the whole path is one command on a
# development box and the guide's steps are tested by being run (task 3rpv14).
#
#   ops/k8s/site-up.sh <argo|flux> <site-dir> <version>
#
# <site-dir>: a StatBus checkout at <version> holding the site's
#   .env.config, .env.credentials and .users.yml. `sb config generate` runs
#   there; `sb k8s seal` writes <site-dir>-repo and vendors that checkout's
#   chart, so the checkout must be at <version> (refused otherwise).
# <version>: the commit_short whose images and chart the site runs.
#
# The site repository is a prerequisite the operator provides (decision D4:
# the partner's GitLab, or any Git host). site-up.sh takes only its
# connection inputs, the same for every Git host:
#   STATBUS_SITE_REPO_URL     ssh URL the cluster (GitOps tool, upgrader) uses
#   STATBUS_SITE_DEPLOY_KEY   private key file with write access to it
#   STATBUS_SITE_KNOWN_HOSTS  known_hosts file holding the host's key
#   STATBUS_SITE_PUSH_URL     URL this machine pushes to (default: REPO_URL)
# On a development box, ops/k8s-box.sh up provides them (Soft Serve stands
# in for the Git host) and writes them to its env file.
#
# Uses the current kubeconfig (ops/k8s-box.sh <flavour> env), SOPS_AGE_KEY_FILE
# and SOPS_AGE_RECIPIENTS from that env, and creates in the cluster:
# namespace statbus with the decrypted Secrets, the GitOps object pointing at
# the site repository, the upgrader's grant and deploy key, and on argo the
# Traefik postgres entrypoint.
# One block, so bash reads it all before running: agents share this
# checkout, and an edit to the file under a running site-up made bash read
# a shifted line ("secretRef:: command not found", exit 127).
{
set -euo pipefail
flavour=${1:?usage: site-up.sh <argo|flux|partner> <site-dir> <version>}
site=$(cd "${2:?site-dir}" && pwd)
version=${3:?version}
# The chart and ./sb come from <site-dir>: a checkout at another commit would
# deploy that commit's chart under <version>'s images.
head=$(git -C "$site" rev-parse HEAD)
case "$head" in
    "$version"*) ;;
    *) echo "site-up: $site is at ${head:0:9}, not $version; check out $version there (and build its ./sb) first" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
repo=${STATBUS_K8S_SITE_REPO:-$site-repo}
ns=statbus
: "${SOPS_AGE_KEY_FILE:?source ops/k8s-box.sh $flavour env first}" "${SOPS_AGE_RECIPIENTS:?}"
url=${STATBUS_SITE_REPO_URL:?the site repository URL (see the header)}
deploy_key=${STATBUS_SITE_DEPLOY_KEY:?the deploy key file (see the header)}
known_hosts=${STATBUS_SITE_KNOWN_HOSTS:?the known_hosts file (see the header)}
push_url=${STATBUS_SITE_PUSH_URL:-$url}
step() { printf '\n== %s\n' "$*"; }

# This machine pushes with the deploy key, checking the host key.
export GIT_SSH_COMMAND="ssh -i $deploy_key -o IdentitiesOnly=yes -o UserKnownHostsFile=$known_hosts -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none"

step "Configuration (sb config generate in $site)"
# The site's name follows the box: a rebuilt box has a new IP, so the
# sslip.io name in .env.config is set from K8S_BOX_IP on every run.
if [ -n "${K8S_BOX_IP:-}" ]; then
    name="statbus.${K8S_BOX_IP//./-}.sslip.io"
    sed -i.bak -E "s#^(SITE_DOMAIN=).*#\1$name#; s#^((STATBUS|BROWSER_REST)_URL=https://).*#\1$name#" "$site/.env.config"
    rm -f "$site/.env.config.bak"
    echo "Site name $name (box $K8S_BOX_IP)"
fi

# The site's certificate comes from files (TLS_CERT_FILE/TLS_KEY_FILE, the
# partner's setup), issued by a test CA kept per box in $ca_dir: no Let's
# Encrypt rate limits, and scripts trust it with --cacert "$ca_dir/ca.crt".
ca_dir=$root/tmp/statbus-k8s-$flavour/ca
mkdir -p "$ca_dir" "$site/caddy/data/custom-certs"
[ -f "$ca_dir/ca.key" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=StatBus test CA ($flavour box)" \
    -keyout "$ca_dir/ca.key" -out "$ca_dir/ca.crt" 2>/dev/null
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env.config" | cut -d= -f2)
openssl req -newkey rsa:2048 -nodes -subj "/CN=$domain" -keyout "$site/caddy/data/custom-certs/site.key" -out "$ca_dir/site.csr" 2>/dev/null
openssl x509 -req -in "$ca_dir/site.csr" -CA "$ca_dir/ca.crt" -CAkey "$ca_dir/ca.key" -CAcreateserial -days 90 \
    -extfile <(printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth' "$domain") -out "$ca_dir/site.crt" 2>/dev/null
cat "$ca_dir/site.crt" "$ca_dir/ca.crt" > "$site/caddy/data/custom-certs/site.crt"
for kv in TLS_CERT_FILE=/data/custom-certs/site.crt TLS_KEY_FILE=/data/custom-certs/site.key; do
    k=${kv%%=*}
    if grep -q "^$k=" "$site/.env.config"; then sed -i.bak "s#^$k=.*#$kv#" "$site/.env.config" && rm -f "$site/.env.config.bak"; else echo "$kv" >> "$site/.env.config"; fi
done
echo "Certificate for $domain from test CA $ca_dir/ca.crt"
# Upgrades are signed releases: the site trusts their signer, as
# `install --trust-github-user` does on a server (UPGRADE_TRUSTED_SIGNER_*
# in .env.config). STATBUS_K8S_TRUST_GITHUB_USER names the signer.
grep -q '^UPGRADE_TRUSTED_SIGNER_' "$site/.env.config" ||
    (cd "$site" && ./sb upgrade trust-key add "${STATBUS_K8S_TRUST_GITHUB_USER:-jhf}")
(cd "$site" && ./sb config generate)

step "Site repository ($repo): sb k8s seal, version $version"
if [ ! -d "$repo/.git" ]; then
    git init -q -b main "$repo"
    git -C "$repo" remote add origin "$push_url"
fi
(cd "$site" && ./sb k8s seal "$repo" --age "$SOPS_AGE_RECIPIENTS" --version "$version")
# Pods run under the runtime's AppArmor profile (chart default
# RuntimeDefault); an older site file's Unconfined line is dropped.
sed -i.bak '/^appArmorProfile:/d' "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
# Test boxes are Ubuntu 26.04 nodes, where RuntimeDefault denies signals
# between processes in one container (helm/statbus/values.yaml
# appArmorProfiles names, per pod, the signals the kernel log showed denied).
sed -i.bak '/^appArmorProfiles:/d' "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
echo 'appArmorProfiles: {db: Unconfined, upgrader: Unconfined, app: Unconfined, worker: Unconfined}   # Ubuntu 26.04 node, see doc/kubernetes-install.md' >> "$repo/values-site.yaml"
# A site registry mirror (ops/k8s/zot-up.sh on a test box; a partner's
# Harbor): STATBUS_REGISTRY, STATBUS_DOCKERHUB_REGISTRY and the pull
# secret's login STATBUS_REGISTRY_USER/PASSWORD, and STATBUS_REGISTRY_CA
# (its CA file, when not publicly trusted). Unset: ghcr.io and Docker Hub.
sed -i.bak -E '/^(registry|dockerHubRegistry|imagePullSecrets|registryCA):/d' "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
if [ -n "${STATBUS_REGISTRY:-}" ]; then
    cat >> "$repo/values-site.yaml" <<EOF
registry: "$STATBUS_REGISTRY"
dockerHubRegistry: "${STATBUS_DOCKERHUB_REGISTRY:?with STATBUS_REGISTRY}"
imagePullSecrets: [statbus-registry]
EOF
    [ -z "${STATBUS_REGISTRY_CA:-}" ] || echo 'registryCA: statbus-registry-ca' >> "$repo/values-site.yaml"
fi
if [ "${K8S_BOX_STACK:-$flavour}" = argo ]; then
    domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
    grep -q '^traefikPassthrough:' "$repo/values-site.yaml" || cat >> "$repo/values-site.yaml" <<EOF
proxy: {serviceType: ClusterIP}
traefikPassthrough: {enabled: true, domain: "$domain"}
EOF
fi
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
sed -i.bak -E "s#^(traefikPassthrough: \{enabled: true, domain: \").*(\"\})#\1$domain\2#" "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
# Rewritten on every run, so siteURL follows SITE_DOMAIN.
sed -i.bak '/^upgrader:/,/^[^ ]/{/^upgrader:/d;/^  /d;}' "$repo/values-site.yaml" && rm -f "$repo/values-site.yaml.bak"
cat >> "$repo/values-site.yaml" <<EOF
upgrader:
  repo: "$url"
  gitops: "$([ "${K8S_BOX_STACK:-$flavour}" = argo ] && echo argocd || echo flux)"
  siteURL: "https://$domain"
EOF
# A branch runs its own statbus-upgrader frame, tagged by commit
# (cli/Dockerfile.upgrader); unset, the chart's default version.
[ -z "${STATBUS_UPGRADER_VERSION:-}" ] || echo "  version: \"$STATBUS_UPGRADER_VERSION\"" >> "$repo/values-site.yaml"
git -C "$repo" remote set-url origin "$push_url"
git -C "$repo" add -A
git -C "$repo" -c user.name=operator -c user.email=operator@statbus commit -q -m "StatBus $version" || true
# The upgrader commits to the site repository too: build on its commits.
if git -C "$repo" ls-remote --exit-code origin main >/dev/null; then
    git -C "$repo" -c user.name=operator -c user.email=operator@statbus pull -q --rebase origin main
fi
git -C "$repo" push -q -u origin main

step "Secrets and ConfigMaps (sb k8s apply)"
(cd "$site" && ./sb k8s apply "$repo" -n "$ns")
kubectl -n "$ns" create secret generic statbus-site-deploy-key \
    --from-file=identity="$deploy_key" --from-file=known_hosts="$known_hosts" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if [ -n "${STATBUS_REGISTRY:-}" ]; then
    # The registry's pull secret (values-site imagePullSecrets).
    kubectl -n "$ns" create secret docker-registry statbus-registry \
        --docker-server="${STATBUS_REGISTRY%%/*}" --docker-username="$STATBUS_REGISTRY_USER" \
        --docker-password="$STATBUS_REGISTRY_PASSWORD" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    [ -z "${STATBUS_REGISTRY_CA:-}" ] || kubectl -n "$ns" create configmap statbus-registry-ca \
        --from-file=ca.crt="$STATBUS_REGISTRY_CA" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
fi

if [ "${K8S_BOX_STACK:-$flavour}" = argo ]; then
    step "Traefik postgres entrypoint, Argo CD repository and Application"
    kubectl apply -f "$here/traefik-postgres-entrypoint.yaml" >/dev/null
    kubectl -n argocd create secret generic repo-statbus-site \
        --from-literal=type=git --from-literal=url="$url" \
        --from-file=sshPrivateKey="$deploy_key" \
        --dry-run=client -o yaml | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml | kubectl apply -f - >/dev/null
    kubectl -n argocd get cm argocd-ssh-known-hosts-cm -o json \
        | jq --arg l "$(cat "$known_hosts")" '.data.ssh_known_hosts = ((.data.ssh_known_hosts // "") + "\n" + $l)' \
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
    (cd "$site" && ./sb k8s grants --gitops argocd -n "$ns" --out "$repo/../statbus-upgrader-grant.yaml")
else
    step "Flux GitRepository and HelmRelease"
    kubectl -n flux-system create secret generic statbus-site-git \
        --from-file=identity="$deploy_key" --from-file=known_hosts="$known_hosts" \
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
EOF
    # The HelmRelease installs whatever the GitRepository last fetched: a
    # GitRepository left from an earlier site still holds that site's
    # commit, and a HelmRelease created now would install it first (flux box
    # 2026-12-18 01:16: the previous site's version began its first start
    # on the new volumes and left them half installed). Fetch the pushed
    # commit first.
    pushed=$(git -C "$repo" rev-parse HEAD)
    kubectl -n flux-system annotate gitrepository statbus-site --overwrite "reconcile.fluxcd.io/requestedAt=$(date -u +%s)" >/dev/null
    for _ in $(seq 60); do
        rev=$(kubectl -n flux-system get gitrepository statbus-site -o jsonpath='{.status.artifact.revision}' 2>/dev/null || true)
        [ "${rev##*:}" = "$pushed" ] && break
        sleep 2
    done
    [ "${rev##*:}" = "$pushed" ] || { echo "Flux GitRepository statbus-site holds '$rev', not the pushed $pushed" >&2; exit 1; }
    kubectl apply -f - >/dev/null <<EOF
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
    (cd "$site" && ./sb k8s grants --gitops flux -n "$ns" --out "$repo/../statbus-upgrader-grant.yaml")
fi

step "Waiting for the first start (statbus-upgrader pod) and the site"
# The first statbus-upgrader pod clones this version and runs ./sb install,
# as install.sh does on a server (cli/statbus-upgrader firststart.go).
for _ in $(seq 180); do
    # Captured first: grep -q closing the pipe early fails kubectl under pipefail.
    log=$(kubectl -n "$ns" logs deploy/statbus-upgrader 2>/dev/null || true)
    grep -q "First start: installed." <<<"$log" && break
    sleep 10
done
grep -q "First start: installed." <<<"$log" || { tail -20 <<<"$log" >&2; echo "the statbus-upgrader pod did not install StatBus" >&2; exit 1; }
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
# The sslip.io name is the box's address; --resolve keeps a local resolver
# that rewrites unknown names (an ISP's error page) out of the check.
resolve=(); [ -z "${K8S_BOX_IP:-}" ] || resolve=(--resolve "$domain:443:$K8S_BOX_IP")
for _ in $(seq 120); do
    code=$(curl -s "${resolve[@]}" --cacert "$ca_dir/ca.crt" -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true)
    case "$code" in 200|401) echo "https://$domain answers ($code)"; exit 0 ;; esac
    sleep 10
done
echo "site did not answer within 20 minutes; see kubectl -n $ns get pods" >&2
exit 1
}
