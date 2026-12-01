#!/usr/bin/env bash
# Prototype installer (task 3rpv14): turns a site's `sb config generate`
# output into the Kubernetes objects the chart reads, then installs the chart.
# It is the prototype of `sb k8s install` (design sheet 9b); everything it
# does by hand is a finding for that command.
#
#   ops/k8s-install.sh render <dir>     write objects to <dir> (no cluster)
#   ops/k8s-install.sh apply            render and apply to the current
#                                       kubeconfig (namespace statbus) and
#                                       helm upgrade --install the chart
#
# Inputs, all in the project root, as on a standalone server:
#   .env, .env.credentials, caddy/config/*  (from ./sb config generate)
#   .users.yml                              (optional, first users)
#
# STATBUS_K8S_VERSION=<commit_short> installs that version's images instead
# of the checkout's COMMIT_SHORT (finding: .env takes the version from the
# checkout it was generated in, so a site needs a way to name a release).
# STATBUS_K8S_MODE=gitops renders objects only; the chart is deployed by
# Argo CD or Flux from the site repository.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
NS=${STATBUS_K8S_NAMESPACE:-statbus}

die() { echo "k8s-install: $*" >&2; exit 1; }
[ -f .env ] && [ -f .env.credentials ] && [ -d caddy/config ] \
    || die "run ./sb config generate first (.env, .env.credentials, caddy/config)"
command -v jq >/dev/null || die "jq required"
COMMIT_SHORT=${STATBUS_K8S_VERSION:-$(grep -E '^COMMIT_SHORT=' .env | cut -d= -f2)}
[ -n "$COMMIT_SHORT" ] || die "COMMIT_SHORT missing from .env"

# One Secret per Compose service, holding exactly the environment Compose
# gives that container (L11: same configuration, no re-typing).
render_service_env() {
    local out=$1 svc
    docker compose --profile all config --format json > "$out/compose.json"
    for svc in db rest app worker proxy; do
        jq --arg ns "$NS" --arg svc "$svc" '{
            apiVersion: "v1", kind: "Secret", type: "Opaque",
            metadata: {name: ("statbus-env-" + $svc), namespace: $ns},
            stringData: .services[$svc].environment }' "$out/compose.json" \
            > "$out/env-$svc.json"
    done
    rm "$out/compose.json"
}

# Files sb reads from its project directory. In the cluster the database is
# the Service "db" on 5432, not Caddy's host-bound plaintext port, so the
# copy given to the migrate Job points there (finding: sb needs a cluster
# address; see design sheet C1).
render_project_files() {
    local out=$1 tmp
    tmp=$(mktemp -d)
    sed -e 's/^CADDY_DB_BIND_ADDRESS=.*/CADDY_DB_BIND_ADDRESS=db/' \
        -e 's/^CADDY_DB_PORT=.*/CADDY_DB_PORT=5432/' .env > "$tmp/.env"
    cp .env.credentials "$tmp/.env.credentials"
    [ -f .users.yml ] && cp .users.yml "$tmp/.users.yml"
    kubectl create secret generic statbus-project-files -n "$NS" \
        --from-file="$tmp" --dry-run=client -o json > "$out/project-files.json"
    rm -rf "$tmp"
}

render_configmaps() {
    local out=$1
    kubectl create configmap statbus-caddy-config -n "$NS" \
        --from-file=caddy/config --dry-run=client -o json > "$out/caddy-config.json"
    kubectl create configmap statbus-postgres-files -n "$NS" \
        --from-file=postgres/postgresql.conf --from-file=postgres/pg_hba.conf \
        --from-file=postgres/init-db.sh --from-file=postgres/start-postgres.sh \
        --dry-run=client -o json > "$out/postgres-files.json"
    kubectl create configmap statbus-maintenance-page -n "$NS" \
        --from-file=ops/maintenance --dry-run=client -o json > "$out/maintenance-page.json"
}

render() {
    local out=$1
    mkdir -p "$out"
    chmod 700 "$out"
    render_service_env "$out"
    render_project_files "$out"
    render_configmaps "$out"
    echo "$COMMIT_SHORT" > "$out/commit_short"
    echo "Rendered to $out (contains secrets; keep it out of Git)."
}

case "${1:-}" in
render)
    render "${2:?usage: render <dir>}"
    ;;
apply)
    out=$ROOT/tmp/k8s-install-objects
    render "$out"
    kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
    kubectl apply -f "$out" -n "$NS"
    if [ "${STATBUS_K8S_MODE:-helm}" = gitops ]; then
        echo "Objects applied for $COMMIT_SHORT in namespace $NS; the GitOps tool deploys the chart."
        exit 0
    fi
    helm upgrade --install statbus helm/statbus -n "$NS" \
        --set commitShort="$COMMIT_SHORT" --wait=false
    echo "Installed chart for $COMMIT_SHORT in namespace $NS."
    ;;
*)
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
    exit 2
    ;;
esac
