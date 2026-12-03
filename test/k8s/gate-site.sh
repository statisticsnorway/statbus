#!/bin/bash
# Put a test box's site at version $2 for the gates (test/k8s/gates.sh):
# check out a site dir at that commit, build its sb, reset the local copy of
# the site repository to what the upgrader last pushed, then run
# ops/k8s/site-up.sh. The box's credentials stay under tmp/ (ops/k8s-box.sh).
#
#   test/k8s/gate-site.sh <flux|argo> <commit>
{
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
fl=$1; v=$(git rev-parse "$2")
case $fl in
flux)
    set -a; . tmp/statbus-k8s-flux/env; set +a
    S=tmp/k8s-prototype/site-flux-parrot
    [ -d $S ] || git clone -q "$root" $S
    for f in .env.config .env.credentials .users.yml; do [ -f tmp/k8s-prototype/site-flux/$f ] && cp tmp/k8s-prototype/site-flux/$f $S/; done ;;
argo)
    export STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env
    eval "$(ops/k8s-box.sh argo env)" >/dev/null
    S=tmp/k8s-prototype/site-argo ;;
*) echo "gate-site: flavour is flux or argo" >&2; exit 2 ;;
esac
R=$S-repo
git -C $S fetch -q origin "$v"; git -C $S checkout -q FETCH_HEAD; [ "$(git -C $S rev-parse HEAD)" = "$v" ]; (cd $S && ./dev.sh build-sb >/dev/null 2>&1)
# The upgrader's own commits are on the site repository: start from them.
export GIT_SSH_COMMAND="ssh -i $STATBUS_SITE_DEPLOY_KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$STATBUS_SITE_KNOWN_HOSTS -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none"
if [ -d $R/.git ]; then git -C $R fetch -q origin && git -C $R reset -q --hard origin/main; else git clone -q "$STATBUS_SITE_PUSH_URL" $R; fi
unset GIT_SSH_COMMAND
# The upgrader's Kube API egress names the node's address, which changes when
# the box is recreated: write the current one (kubectl get endpoints kubernetes).
api=$(kubectl get endpoints kubernetes -n default -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null)
[ -n "$api" ] || { echo "gate-site: no Kube API endpoint" >&2; exit 1; }
sed -i.bak -E "s#^(    - to: \[\{ipBlock: \{cidr: )[0-9.]+(/32\}\}, \{ipBlock: \{cidr: 10\.43\.)#\1$api\2#" $R/values-site.yaml && rm -f $R/values-site.yaml.bak
grep -q "cidr: $api/32" $R/values-site.yaml || { echo "gate-site: values-site.yaml has no Kube API egress for $api" >&2; exit 1; }
ops/k8s/site-up.sh $fl $S "${v:0:8}"
exit
}
