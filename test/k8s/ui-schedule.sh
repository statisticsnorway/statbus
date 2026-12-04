#!/usr/bin/env bash
# Schedule an upgrade the way the web UI's "Upgrade" button does (task
# c1b7dx check 3): an admin user logs in through the site's HTTPS URL and
# POSTs /rest/rpc/upgrade_schedule with the same body as scheduleUpgrade()
# in app/src/app/admin/upgrades/upgrade-schedule.ts. The upgrader is then
# notified by the database trigger, as on a server.
#
#   test/k8s/ui-schedule.sh <flavour> <site-dir> <commit-sha>
#
# test/k8s/run.sh calls it from start_upgrade when K8S_GATE_START=ui, so
# every scenario's assertions (claimed, completed, data kept, serving)
# apply to a UI-scheduled upgrade too.
#
# The UI schedules only a candidate the site knows (a public.upgrade row);
# discovery normally writes it. The script registers the candidate with
# sb upgrade register in the upgrader pod, the operator's way to make a
# commit known (the UI's own refusal text names it), then schedules it
# through the UI's path only.
{
set -euo pipefail
flavour=${1:?usage: ui-schedule.sh <flavour> <site-dir> <commit-sha>}
site=$(cd "${2:?}" && pwd)
sha=${3:?}
root=$(cd "$(dirname "$0")/../.." && pwd)
ns=statbus
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
cacert=$root/tmp/statbus-k8s-$flavour/ca/ca.crt
# The first admin_user of the site's .users.yml.
read -r email password < <(awk '
    /^- / { e=""; p=""; r="" }
    /email:/ { e=$2 } /password:/ { p=$2 } /role:/ { r=$2 }
    e && p && r=="admin_user" { print e, p; exit }' "$site/.users.yml")
[ -n "${email:-}" ] || { echo "ui-schedule: no admin_user in $site/.users.yml" >&2; exit 1; }

kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrade register "$1"' sh "$sha" >&2

jar=$(mktemp)
trap 'rm -f "$jar"' EXIT
login=$(curl -sS --fail-with-body --cacert "$cacert" -c "$jar" \
    -H 'Content-Type: application/json' -H 'Accept: application/json' \
    -d "$(jq -n --arg e "$email" --arg p "$password" '{email:$e,password:$p}')" \
    "https://$domain/rest/rpc/login")
[ "$(jq -r .is_authenticated <<<"$login")" = true ] || { echo "ui-schedule: login refused: $login" >&2; exit 1; }

resp=$(curl -sS --fail-with-body --cacert "$cacert" -b "$jar" \
    -H 'Content-Type: application/json' \
    -d "$(jq -n --arg s "$sha" '{p_commit_sha:$s,p_recreate:false}')" \
    "https://$domain/rest/rpc/upgrade_schedule")
result=$(jq -r 'if length==1 then .[0].schedule_result else "rows:\(length)" end' <<<"$resp")
echo "ui-schedule: upgrade_schedule $sha -> $result" >&2
[ "$result" = scheduled ] || { echo "ui-schedule: want scheduled: $resp" >&2; exit 1; }
}
