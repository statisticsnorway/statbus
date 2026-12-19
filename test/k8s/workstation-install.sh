#!/bin/bash
# The operator's install run again from the workstation on a live gate site
# (test/k8s/run.sh workstation-rerun): the site dir checked out at <version>
# with its ./sb built, then ops/k8s/site-up.sh, which runs ./sb install
# --k8s as install.sh --k8s does. The site's local copy of its repository is
# gate-site.sh's (<site-dir>-repo-hostpod).
#
#   test/k8s/workstation-install.sh <flux|argo> <site-dir> <version>
#
# Needs the box's environment (ops/k8s-box.sh <flavour> env), as gates.sh
# exports it.
{
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
fl=$1; site=$(cd "$2" && pwd); v=$(git -C "$root" rev-parse "$3^{commit}")
git -C "$site" fetch -q origin "$v"
git -C "$site" checkout -q FETCH_HEAD
[ "$(git -C "$site" rev-parse HEAD)" = "$v" ]
(cd "$site" && ./dev.sh build-sb >/dev/null 2>&1)
STATBUS_K8S_SITE_REPO=${STATBUS_K8S_SITE_REPO:-$site-repo-hostpod} "$root/ops/k8s/site-up.sh" "$fl" "$site" "$v"
exit
}
