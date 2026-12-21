#!/bin/bash
# Gate for task cdmzy6: a site fetches StatBus from its own Git mirror and
# reaches nothing on github.com. On the box's Soft Serve (namespace git,
# ops/k8s/soft-serve.yaml) repository statbus stands in for the site's
# mirror; the gate pushes FROM to it, installs the site from nothing at
# FROM with upgrader.statbusRepository set to the mirror, behind the egress
# proxy and at air-gap level 1 (node outbound 80/443 blocked, images only
# through the box's Zot), then pushes the newer commit TO with a release
# tag and upgrades the site to that tag. A site that fetched from
# github.com could not reach it: the egress proxy's allowlist holds no
# GitHub host when the repository is the mirror.
#
#   test/k8s/gate-mirror.sh <flux|argo> FROM TO
#
# FROM and TO as gates.sh's FROM and HAPPY (test/k8s/gate-fixtures.sh): TO
# is a signed commit on FROM with published images. The tag
# (K8S_GATE_TAG, default v2099.01.0-rc.1) exists only on the box's mirror.
# Log: tmp/k8s-gate/<flavour>-mirror-<to>.log; last line PASS or FAIL.
{
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
export PATH=$root/test/k8s/bin:$PATH
fl=${1:?usage: gate-mirror.sh <flux|argo> FROM TO}; from=$(git rev-parse "${2:?}"); to=$(git rev-parse "${3:?}")
tag=${K8S_GATE_TAG:-v2099.01.0-rc.1}
mkdir -p tmp/k8s-gate; log=tmp/k8s-gate/$fl-mirror-${to:0:8}.log; : > "$log"
say() { printf '%s %s\n' "$(date -u +%T)" "$*" | tee -a "$log"; }
fail() { say "FAIL: $*"; exit 1; }
export STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env
# The gate changes the box's site: it claims the box (ops/k8s-box.sh claim)
# and gives it up on exit.
claim=gate-mirror-$fl-$$
ops/k8s-box.sh "$fl" claim "$claim" || exit
trap 'ops/k8s-box.sh "$fl" unclaim "$claim" >/dev/null 2>&1 || true' EXIT
export K8S_BOX_CLAIM=$claim
set -a; eval "$(ops/k8s-box.sh "$fl" env)" >/dev/null; set +a
if [ "$fl" = flux ]; then site=tmp/k8s-prototype/site-flux-parrot; else site=tmp/k8s-prototype/site-argo; fi
ns=statbus
mirror=http://soft-serve-http.git.svc.cluster.local:23232/statbus.git
# The admin's Soft Serve over the tunnel (ops/k8s-box.sh git). Absolute:
# push runs ssh from inside tmp/fixture-clone (git -C).
git_dir=$root/tmp/statbus-k8s-$fl/git
port=${STATBUS_SITE_PUSH_URL#ssh://localhost:}; port=${port%%/*}
admin_ssh="ssh -i $git_dir/admin_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ControlMaster=no -o ControlPath=none"
soft() { $admin_ssh -p "$port" localhost "$@"; }
push() { GIT_SSH_COMMAND=$admin_ssh git -C tmp/fixture-clone push -q --force "ssh://localhost:$port/statbus.git" "$@"; }
db() { kubectl -n $ns exec db-0 -- psql -U postgres -d "$(grep -E '^POSTGRES_APP_DB=' "$site/.env" | cut -d= -f2)" -Atc "$1"; }
upg() { kubectl -n $ns exec deploy/statbus-upgrader -- sh -c "cd ~/statbus && $1"; }

say "mirror: Soft Serve repository statbus holds $from as master"
soft repo list | grep -qx statbus || soft repo create statbus >/dev/null
[ -d tmp/fixture-clone/.git ] || git clone -q "$(git remote get-url origin)" tmp/fixture-clone
git -C tmp/fixture-clone fetch -q origin "$from" "$to"
git -C tmp/fixture-clone tag -d "$tag" >/dev/null 2>&1 || true
push "$from:refs/heads/master" ":refs/tags/$tag" 2>/dev/null || push "$from:refs/heads/master"

say "site from nothing at ${from:0:8}, statbusRepository $mirror, egress proxy on, air-gap level 1"
K8S_GATE_AIRGAP=1 K8S_GATE_EGRESS=1 STATBUS_REPOSITORY=$mirror timeout 1500 test/k8s/gate-site.sh "$fl" "$from" >> "$log" 2>&1 \
    || fail "site-up at ${from:0:8} (see $log)"
allow=$(kubectl -n $ns get cm egress-filter -o jsonpath='{.data.filter}')
echo "$allow" | grep -q github && fail "the egress allowlist names GitHub: $allow"
origin=$(upg 'git remote get-url origin')
[ "$origin" = "$mirror" ] || fail "the checkout's origin is $origin, want $mirror"
say "installed ${from:0:8} from the mirror; origin $origin; allowlist: $(echo "$allow" | tr '\n' ' ')"

say "mirror: push ${to:0:8} with tag $tag; upgrade to $tag"
git -C tmp/fixture-clone tag -f "$tag" "$to" >/dev/null
push "$to:refs/heads/master" "refs/tags/$tag"
git -C tmp/fixture-clone tag -d "$tag" >/dev/null
upg "git fetch -q --tags origin && ./sb upgrade apply $tag" >> "$log" 2>&1 || fail "./sb upgrade apply $tag"
state=""
for _ in $(seq 180); do
    # The upgrade switches db off and on: db-0 is absent for a while.
    state=$(db "select state from public.upgrade where commit_sha = '$to' order by id desc limit 1" 2>/dev/null || true)
    case "$state" in completed|failed|rolled_back) break ;; esac
    sleep 10
done
[ "$state" = completed ] || fail "upgrade row for $tag is '$state': $(db "select coalesce(failure_code::text,'')||': '||coalesce(error,'') from public.upgrade where commit_sha = '$to' order by id desc limit 1")"
running=$(kubectl -n $ns get statefulset db -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://')
[ "$running" = "${to:0:8}" ] || fail "runs $running, want ${to:0:8} ($tag)"
version=$(upg './sb --version' 2>&1 | head -1)
case "$version" in *"${to:0:8}"*) ;; *) fail "./sb is '$version', want commit ${to:0:8}" ;; esac
# The registry runtime judges release builds from the registry, so a tag
# that exists only on the mirror is ready too (93hw46).
[ "$(db "select release_builds_status from public.upgrade where commit_sha = '$to' order by id desc limit 1")" = ready ] || fail "release_builds_status is not ready for $tag"
# Every connection the egress pod tunnelled or refused, none to GitHub.
egress=$(kubectl -n $ns logs deploy/egress 2>&1 | grep -iE 'connect|refused' | grep -i github || true)
[ -z "$egress" ] || fail "the egress proxy saw GitHub: $(echo "$egress" | head -3)"
say "PASS: mirror ($fl) installed ${from:0:8} and upgraded to $tag (${to:0:8}) from $mirror, ./sb from the registry, no GitHub in the allowlist or the egress log"
exit 0
}
