#!/usr/bin/env bash
# Installs a StatBus site on a development box's cluster from nothing:
# prepares what a test box needs (the box's site name, a certificate from
# the box's test CA, the node's AppArmor profiles, Traefik on argo), then
# runs the same install an operator runs from a workstation,
# ./sb install --k8s (doc/kubernetes-install.md), and checks the site
# answers, and its first administrator logs in (task 3rpv14).
#
#   ops/k8s/site-up.sh <argo|flux> <site-dir> <version>
#
# <site-dir>: a StatBus checkout at <version> holding the site's
#   .env.config, .env.credentials and .users.yml. ./sb install --k8s runs
#   there and seals into <site-dir>-repo that checkout's chart, so the
#   checkout must be at <version> (refused otherwise).
# <version>: the commit_short whose images and chart the site runs.
#
# The site repository is a prerequisite the operator provides (decision D4:
# the partner's GitLab, or any Git host). ./sb install --k8s takes only its
# connection inputs, the same for every Git host:
#   STATBUS_SITE_REPO_URL     ssh URL the cluster (GitOps tool, upgrader) uses
#   STATBUS_SITE_DEPLOY_KEY   private key file with write access to it
#   STATBUS_SITE_KNOWN_HOSTS  known_hosts file holding the host's key
#   STATBUS_SITE_PUSH_URL     URL this machine pushes to (default: REPO_URL)
# On a development box, ops/k8s-box.sh up provides them (Soft Serve stands
# in for the Git host) and writes them to its env file, with the current
# kubeconfig, SOPS_AGE_KEY_FILE and SOPS_AGE_RECIPIENTS.
# One block, so bash reads it all before running: agents share this
# checkout, and an edit to the file under a running site-up made bash read
# a shifted line ("secretRef:: command not found", exit 127).
{
set -euo pipefail
flavour=${1:?usage: site-up.sh <argo|flux|manual> <site-dir> <version>}
site=$(cd "${2:?site-dir}" && pwd)
version=${3:?version}
# The chart and ./sb come from <site-dir>: a checkout at another commit would
# deploy that commit's chart under <version>'s images.
head=$(git -C "$site" rev-parse HEAD)
case "$head" in
    "$version"*) ;;
    *) echo "site-up: $site is at ${head:0:9}, not $version; check out $version there (and build its ./sb) first" >&2; exit 2 ;;
esac
# A site is made as the cluster team and the StatBus administrator make
# it: sb k8s cluster-setup, then install --k8s with the namespace-only
# kubeconfig, reading the cluster team's ConfigMap statbus-cluster. The
# version must define that ConfigMap (ClusterInfo in
# cli/internal/k8s/clustersetup.go); one without it cannot be made this
# way. The check reads the tree, not a commit's ancestry, so a rebase that
# rewrites the commit that brought it still finds it.
if ! git -C "$site" grep -q 'ClusterInfo = "statbus-cluster"' HEAD -- cli/internal/k8s/clustersetup.go 2>/dev/null; then
    echo "site-up: $version has no cluster-setup ConfigMap statbus-cluster (ClusterInfo in cli/internal/k8s/clustersetup.go); use a version that has it" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
repo=${STATBUS_K8S_SITE_REPO:-$site-repo}
ns=statbus
: "${SOPS_AGE_KEY_FILE:?source ops/k8s-box.sh $flavour env first}"
step() { printf '\n== %s\n' "$*"; }
# site-up changes the box: it claims it (ops/k8s-box.sh claim), under the
# gate set's claim (K8S_BOX_CLAIM) or its own, given up on exit.
if [ -n "${K8S_BOX_CLAIM:-}" ]; then
    "$root/ops/k8s-box.sh" "$flavour" claim "$K8S_BOX_CLAIM"
else
    claim=site-up-$flavour-$$
    "$root/ops/k8s-box.sh" "$flavour" claim "$claim"
    trap '"$root/ops/k8s-box.sh" "$flavour" unclaim "$claim" >/dev/null 2>&1 || true' EXIT
fi

step "The box's site name and certificate (.env.config in $site)"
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

step "The box's chart values ($repo/values-site.yaml)"
# Values a test box's cluster needs beyond what ./sb install --k8s writes;
# it keeps them. Pods run under the runtime's AppArmor profile (chart
# default RuntimeDefault); an older site file's Unconfined line is dropped.
mkdir -p "$repo"
values=$repo/values-site.yaml
touch "$values"
# set_value KEY LINE: values-site.yaml holds LINE as its KEY; a file that
# already does is left as it is, so a run on a live site changes nothing
# the site repository's history does not already hold.
set_value() {
    grep -qxF -- "$2" "$values" && return 0
    sed -i.bak "/^$1:/d" "$values" && rm -f "$values.bak"
    echo "$2" >> "$values"
}
sed -i.bak '/^appArmorProfile:/d' "$values" && rm -f "$values.bak"
# Test boxes are Ubuntu 26.04 nodes, where RuntimeDefault denies signals
# between processes in one container (helm/statbus/values.yaml
# appArmorProfiles names, per pod, the signals the kernel log showed denied).
set_value appArmorProfiles 'appArmorProfiles: {db: Unconfined, upgrader: Unconfined, app: Unconfined, worker: Unconfined}   # Ubuntu 26.04 node, see doc/kubernetes-install.md'
stack=${K8S_BOX_STACK:-$flavour}
if [ "$stack" = argo ]; then
    # k3s's Traefik takes ports 80 and 443 on an argo box: the site's
    # Caddy sits behind it, and Traefik passes postgres through.
    set_value proxy 'proxy: {serviceType: ClusterIP}'
    set_value traefikPassthrough "traefikPassthrough: {enabled: true, domain: \"$domain\"}"
fi

step "The cluster team's part: sb k8s cluster-setup (doc/kubernetes-cluster-admin.md)"
# The box's root kubeconfig stands for the cluster team's rights, and the
# site's own ./sb (built at <version>) for the release they run. Behind a
# registry mirror (air-gap gates) its check pods pull through the mirror.
gitops=flux; [ "$stack" = argo ] && gitops=argocd
pg=no; [ "$stack" = argo ] && pg=yes
check_image=()
[ -n "${STATBUS_DOCKERHUB_REGISTRY:-}" ] && check_image=(--check-image "$STATBUS_DOCKERHUB_REGISTRY/library/busybox:1.37")
# From the site folder: ./sb judges its freshness against the checkout it
# runs in.
(cd "$site" && ./sb k8s cluster-setup -n "$ns" --gitops "$gitops" --yes \
    --repo-url "$STATBUS_SITE_REPO_URL" --deploy-key "$STATBUS_SITE_DEPLOY_KEY" --known-hosts "$STATBUS_SITE_KNOWN_HOSTS" \
    --sync-timeout 3600 --postgres-entrypoint "$pg" ${check_image[@]+"${check_image[@]}"} --out "$repo-send-back")

step "./sb install --k8s"
# Upgrades are signed releases: the site trusts their signer, as on a
# server (--trust-github-user). STATBUS_K8S_TRUST_GITHUB_USER names it.
# The install ends by reaching the site through its name; the box's site
# certificate is from the test CA, which STATBUS_K8S_SITE_CA names.
# It runs as the StatBus administrator does: with the namespace-only
# kubeconfig cluster-setup sent back, taking the GitOps tool and Traefik's
# address from the ConfigMap statbus-cluster it wrote.
echo "As the StatBus administrator: $repo-send-back/statbus-admin.kubeconfig (namespace $ns only)"
(cd "$site" && KUBECONFIG="$repo-send-back/statbus-admin.kubeconfig" STATBUS_K8S_SITE_REPO=$repo STATBUS_K8S_NAMESPACE=$ns STATBUS_K8S_SITE_CA=$ca_dir/ca.crt \
    ./sb install --k8s --non-interactive --trust-github-user "${STATBUS_K8S_TRUST_GITHUB_USER:-jhf}")

step "The site answers and its administrator logs in"
# The sslip.io name is the box's address; --resolve keeps a local resolver
# that rewrites unknown names (an ISP's error page) out of the check.
resolve=(); [ -z "${K8S_BOX_IP:-}" ] || resolve=(--resolve "$domain:443:$K8S_BOX_IP")
answered=""
for _ in $(seq 120); do
    code=$(curl -s "${resolve[@]}" --cacert "$ca_dir/ca.crt" -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true)
    case "$code" in 200|401) answered=$code; break ;; esac
    sleep 10
done
[ -n "$answered" ] || { echo "site did not answer within 20 minutes; see kubectl -n $ns get pods" >&2; exit 1; }
echo "https://$domain answers ($answered)"
# A working site is one its users can use: the first admin_user of the
# site's .users.yml logs in through the proxy and PostgREST, as the
# browser does.
read -r email password < <(awk '
    /^- / { e=""; p=""; r="" }
    /email:/ { e=$2 } /password:/ { p=$2 } /role:/ { r=$2 }
    e && p && r=="admin_user" { print e, p; exit }' "$site/.users.yml")
[ -n "${email:-}" ] || { echo "site-up: no admin_user in $site/.users.yml" >&2; exit 1; }
login=$(curl -sS "${resolve[@]}" --cacert "$ca_dir/ca.crt" -H 'Content-Type: application/json' -H 'Accept: application/json' \
    -d "$(jq -n --arg e "$email" --arg p "$password" '{email:$e,password:$p}')" "https://$domain/rest/rpc/login" || true)
[ "$(jq -r .is_authenticated <<<"$login" 2>/dev/null)" = true ] || { echo "site-up: $email cannot log in: $login" >&2; exit 1; }
echo "$email logs in"
exit 0
}
