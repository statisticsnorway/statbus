#!/bin/bash
# Put a test box's site at version $2 from nothing for the gates
# (test/k8s/gates.sh), as the install-recovery harness gives each scenario a
# fresh guest: remove the site from the cluster (its GitOps object and
# namespace, with the volumes), check out a site dir at that commit and
# build its sb, reset the local copy of the site repository to what the
# upgrader last pushed, then run ops/k8s/site-up.sh. The statbus-upgrader
# pod's first start installs StatBus at $2 on fresh volumes.
#
# From nothing, because a host-pod site cannot be put back to an earlier
# version in place: its checkout on the upgrader's home volume is at the
# version the last gate left, as a server's is.
#
#   test/k8s/gate-site.sh <flux|argo> <commit>
#
# The box's credentials stay under tmp/ (ops/k8s-box.sh). K8S_GATE_AIRGAP=1
# installs behind the box's registry mirror with the node's outbound HTTP(S)
# blocked (ops/k8s/zot-up.sh).
{
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
# kubectl that rides out a dropped tunnel (test/k8s/bin/kubectl), for
# this script and site-up and sb.
export PATH=$root/test/k8s/bin:$PATH
fl=$1; v=$(git rev-parse "$2")
# The box's environment (kubeconfig, SOPS, site repository, K8S_BOX_IP for
# the site's name). set -a: the env lists the mirror (STATBUS_REGISTRY,
# zot-up.sh) after its export lines, and site-up must see it.
export STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env
case $fl in flux|argo) set -a; eval "$(ops/k8s-box.sh "$fl" env)" >/dev/null; set +a ;; esac
# gate-site removes the box's site: it claims the box (ops/k8s-box.sh claim),
# under the gate set's claim (K8S_BOX_CLAIM) or its own, given up on exit.
if [ -n "${K8S_BOX_CLAIM:-}" ]; then
    ops/k8s-box.sh "$fl" claim "$K8S_BOX_CLAIM"
else
    claim=gate-site-$fl-$$
    ops/k8s-box.sh "$fl" claim "$claim"
    own_claim=$claim   # given up by keep_evidence, the EXIT trap below
    trap 'ops/k8s-box.sh "$fl" unclaim "$own_claim" >/dev/null 2>&1 || true' EXIT
    export K8S_BOX_CLAIM=$claim   # site-up below claims under it
fi
case $fl in
flux)
    S=tmp/k8s-prototype/site-flux-parrot
    [ -d $S ] || git clone -q "$root" $S
    for f in .env.config .env.credentials .users.yml; do [ -f tmp/k8s-prototype/site-flux/$f ] && cp tmp/k8s-prototype/site-flux/$f $S/; done ;;
argo)
    S=tmp/k8s-prototype/site-argo ;;
*) echo "gate-site: flavour is flux or argo" >&2; exit 2 ;;
esac
# The local copy of the site repository (site-up's STATBUS_K8S_SITE_REPO,
# an absolute path: seal writes there from the site dir).
R=$root/$S-repo-hostpod
export STATBUS_K8S_SITE_REPO=$R
if [ -n "${K8S_GATE_AIRGAP:-}" ]; then
    # Zot's own image comes from the internet, so the mirror first, then the
    # block; the install below pulls only through the mirror.
    if ! grep -q '^STATBUS_REGISTRY=' tmp/statbus-k8s-$fl/env; then
        ops/k8s/zot-up.sh $fl
        set -a
        # shellcheck source=/dev/null
        . tmp/statbus-k8s-$fl/env
        set +a
    fi
    [ -n "${STATBUS_REGISTRY:-}" ] || { echo "gate-site: no Zot mirror (STATBUS_REGISTRY) for $fl" >&2; exit 1; }
    ops/k8s/zot-up.sh $fl firewall on
fi

# Remove the site: the GitOps object first, so nothing recreates what the
# namespace deletion removes; the namespace takes the volumes with it.
if [ "${K8S_BOX_STACK:-$fl}" = argo ]; then
    kubectl -n argocd delete application statbus --ignore-not-found --wait=true >/dev/null
else
    # The GitRepository goes too: kept, it still holds the removed site's
    # artifact, and the HelmRelease that cluster-setup recreates builds
    # that old revision before the next poll sees the recreated, empty
    # repository. cluster-setup (site-up.sh) recreates it.
    kubectl -n flux-system delete helmrelease statbus --ignore-not-found --wait=true >/dev/null
    kubectl -n flux-system delete gitrepository statbus-site --ignore-not-found --wait=true >/dev/null
fi
kubectl delete namespace statbus --ignore-not-found --wait=true --timeout=10m >/dev/null
for _ in $(seq 60); do
    [ -z "$(kubectl get pv -o jsonpath='{range .items[*]}{.spec.claimRef.namespace}{"\n"}{end}' | grep -x statbus)" ] && break
    sleep 5
done
[ -z "$(kubectl get pv -o jsonpath='{range .items[*]}{.spec.claimRef.namespace}{"\n"}{end}' | grep -x statbus)" ] || { echo "gate-site: volumes of namespace statbus remain" >&2; exit 1; }

git -C $S fetch -q origin "$v"; git -C $S checkout -q FETCH_HEAD; [ "$(git -C $S rev-parse HEAD)" = "$v" ]; (cd $S && ./dev.sh build-sb >/dev/null 2>&1)
# The local copy of the removed site's repository is moved aside (kept as
# evidence), and site-up starts a new one.
export GIT_SSH_COMMAND="ssh -i $STATBUS_SITE_DEPLOY_KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$STATBUS_SITE_KNOWN_HOSTS -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none"
# The removed site's repository goes too: the site is installed as a first
# install meets it, an empty site repository. A kept one would still name
# the removed site's version, which the GitOps objects the cluster team's
# sb k8s cluster-setup applies (site-up.sh) deploy again before the install
# pushes FROM; the install then rightly finds a live site at another
# version. Soft Serve recreates it as ops/k8s-box.sh git_host_up makes it.
if git ls-remote --exit-code "$STATBUS_SITE_PUSH_URL" main >/dev/null 2>&1; then
    git_port=${STATBUS_SITE_PUSH_URL##*:}; git_port=${git_port%%/*}
    ssh -i "tmp/statbus-k8s-$fl/git/admin_key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ControlMaster=no -o ControlPath=none -p "$git_port" localhost repo delete site
    ops/k8s-box.sh "$fl" git >/dev/null
fi
[ -d $R ] && mv "$R" "$R.$(date -u +%Y%m%dT%H%M%S)"
unset GIT_SSH_COMMAND
# K8S_GATE_EGRESS=1 (test/k8s/gate-mirror.sh) puts the site behind the
# egress proxy: only the egress pod leaves the cluster, and the upgrader
# reaches directly the Kube API, the git namespace (site repository and the
# StatBus mirror) and the box's registry mirror. A site with its own Git
# mirror (STATBUS_REPOSITORY, written by ./sb install --k8s) then has
# nothing on github.com in its allowlist (task cdmzy6).
if [ -n "${K8S_GATE_EGRESS:-}" ]; then
    mkdir -p $R && touch $R/values-site.yaml
    awk '/^egressProxy:/ {skip=1; next} skip && /^ / {next} {skip=0; print}' $R/values-site.yaml > $R/values-site.yaml.new
    cat >> $R/values-site.yaml.new <<EOT
egressProxy:
  enabled: true
  upgraderEgress:
    - to: [{ipBlock: {cidr: 0.0.0.0/32}}, {ipBlock: {cidr: 10.43.0.0/16}}]
      ports: [{protocol: TCP, port: 6443}, {protocol: TCP, port: 443}]
    - to: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: git}}}]
      ports: [{protocol: TCP, port: 23231}, {protocol: TCP, port: 23232}]
    - to: [{ipBlock: {cidr: $K8S_BOX_IP/32}}, {namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: registry}}}]
      ports: [{protocol: TCP, port: 30500}, {protocol: TCP, port: 5000}]
EOT
    mv $R/values-site.yaml.new $R/values-site.yaml
fi
# The upgrader's Kube API egress (a site with egressProxy.upgraderEgress)
# names the node's address, which changes when
# the box is recreated: write the current one (kubectl get endpoints kubernetes).
api=$(kubectl get endpoints kubernetes -n default -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null)
[ -n "$api" ] || { echo "gate-site: no Kube API endpoint" >&2; exit 1; }
if [ -f $R/values-site.yaml ] && grep -q '^  upgraderEgress:' $R/values-site.yaml; then
sed -i.bak -E "s#^(    - to: \[\{ipBlock: \{cidr: )[0-9.]+(/32\}\}, \{ipBlock: \{cidr: 10\.43\.)#\1$api\2#" $R/values-site.yaml && rm -f $R/values-site.yaml.bak
grep -q "cidr: $api/32" $R/values-site.yaml || { echo "gate-site: values-site.yaml has no Kube API egress for $api" >&2; exit 1; }
fi
# Evidence of the install, kept whatever its outcome: a restarted container's
# earlier log is gone once the namespace is (eqhs2j lost its first attempt
# that way). In tmp/k8s-gate/site-<flavour>-<time>/: every pod's restarts,
# each restarted container's previous log, each pod's log, and the events.
# Gathering is best effort and keeps the script's exit status: a pod that
# is still initializing has no log yet (argo 2026-12-18 02:32, where set -e
# turned a passing site-up into a failure).
diag=$root/tmp/k8s-gate/site-$fl-$(date -u +%Y%m%dT%H%M%S)
keep_evidence() {
    set +e
    mkdir -p "$diag"
    kubectl -n statbus get pods -o jsonpath='{range .items[*]}{.metadata.name} {.status.containerStatuses[0].restartCount}{"\n"}{end}' > "$diag/restarts.txt" 2>&1
    while read -r p n; do
        kubectl -n statbus logs "$p" > "$diag/$p.log" 2>&1 < /dev/null
        [ "${n:-0}" = 0 ] || kubectl -n statbus logs "$p" --previous > "$diag/$p.previous.log" 2>&1 < /dev/null
    done < "$diag/restarts.txt"
    kubectl -n statbus get events --sort-by=.lastTimestamp > "$diag/events.txt" 2>&1
    echo "gate-site: evidence in $diag"
    [ -z "${own_claim:-}" ] || ops/k8s-box.sh "$fl" unclaim "$own_claim" >/dev/null 2>&1
}
# This trap replaces the claim's: keep_evidence gives the claim up.
trap keep_evidence EXIT
ops/k8s/site-up.sh $fl $S "${v:0:8}"
# site-up returns once the site answers: wait for every workload to run this
# version's images from the site's registry and be ready: each StatBus
# image at this version's tag, the upgrader's at the digest seal wrote
# (upgraderDigest, 0edbym).
reg=ghcr.io; grep -q '^registry:' $R/values-site.yaml && reg=${STATBUS_REGISTRY%%/*}
dig=$(sed -n 's/^upgraderDigest: *"\{0,1\}\(sha256:[0-9a-f]*\)"\{0,1\}$/\1/p' $R/values-site.yaml)
[ -n "$dig" ] || { echo "gate-site: values-site.yaml names no upgraderDigest" >&2; exit 1; }
for _ in $(seq 90); do
    stale=$(kubectl -n statbus get deploy,sts -o jsonpath='{range .items[*]}{.metadata.name}={.spec.template.spec.containers[0].image} {.status.readyReplicas}/{.spec.replicas}{"\n"}{end}' | grep -E 'statbus-' | grep -vE "=$reg/[^ ]*(:${v:0:8}|/statbus-upgrader@$dig) " ; kubectl -n statbus get pods --no-headers | grep -v ' 1/1 ' || true)
    [ -z "$stale" ] && break
    sleep 10
done
[ -z "$stale" ] || { echo "gate-site: not rolled out to ${v:0:8}: $stale" >&2; exit 1; }
# A site from nothing installs on its first start: a pod that restarted
# on the way (a first start that failed and ran again) is a defect.
restarted=$(kubectl -n statbus get pods -o jsonpath='{range .items[*]}{.metadata.name}={.status.containerStatuses[0].restartCount}{"\n"}{end}' | grep -v '=0$' || true)
[ -z "$restarted" ] || { echo "gate-site: restarted while installing: $(echo "$restarted" | tr '\n' ' ')" >&2; exit 1; }
exit
}
