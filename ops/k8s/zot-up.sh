#!/usr/bin/env bash
# Test prerequisite for the air-gap work (task wmjjy4, level 1): Zot on the
# box as the site's registry mirror, standing in for the partner's Harbor.
#
#   ops/k8s/zot-up.sh <argo|flux>                 install Zot, trust it on the node
#   ops/k8s/zot-up.sh <argo|flux> firewall on|off  block the node's own
#       outbound HTTP(S) (image pulls by containerd), so every image must come
#       through Zot; pods (Zot itself, the egress proxy) are not affected
#
# Writes to tmp/statbus-k8s-<flavour>/env: STATBUS_REGISTRY (the chart's
# registry value), STATBUS_DOCKERHUB_REGISTRY, STATBUS_REGISTRY_USER and
# STATBUS_REGISTRY_PASSWORD (the pull secret's login).
{
set -euo pipefail
flavour=${1:?usage: zot-up.sh <argo|flux> [firewall on|off]}
root=$(cd "$(dirname "$0")/../.." && pwd)
box=$root/tmp/statbus-k8s-$flavour
# shellcheck disable=SC1091
set -a; . "$box/env"; set +a
# The box's own known_hosts (ops/k8s-box.sh records the key at up).
ssh_box() { ssh -o UserKnownHostsFile="$K8S_BOX_KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new "root@$K8S_BOX_IP" "$@"; }

if [ "${2:-}" = firewall ]; then
    rule=(OUTPUT -p tcp -m multiport --dports 80,443 ! -d "$K8S_BOX_IP" -m addrtype ! --dst-type LOCAL -j REJECT)
    rule6=(OUTPUT -p tcp -m multiport --dports 80,443 -m addrtype ! --dst-type LOCAL -j REJECT)
    case "${3:?on|off}" in
    on)  ssh_box "iptables -C ${rule[*]} 2>/dev/null || iptables -I ${rule[*]}; ip6tables -C ${rule6[*]} 2>/dev/null || ip6tables -I ${rule6[*]}"
         echo "node outbound 80/443 blocked (IPv4 and IPv6)" ;;
    off) ssh_box "while iptables -D ${rule[*]} 2>/dev/null; do :; done; while ip6tables -D ${rule6[*]} 2>/dev/null; do :; done"
         echo "node outbound 80/443 open" ;;
    esac
    exit 0
fi

host=$K8S_BOX_IP:30500
ca_dir=$box/ca
mkdir -p "$ca_dir"
[ -f "$ca_dir/ca.key" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=StatBus test CA ($flavour box)" \
    -keyout "$ca_dir/ca.key" -out "$ca_dir/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$K8S_BOX_IP" -keyout "$ca_dir/zot.key" -out "$ca_dir/zot.csr" 2>/dev/null
openssl x509 -req -in "$ca_dir/zot.csr" -CA "$ca_dir/ca.crt" -CAkey "$ca_dir/ca.key" -CAcreateserial -days 90 \
    -extfile <(printf 'subjectAltName=IP:%s\nextendedKeyUsage=serverAuth' "$K8S_BOX_IP") -out "$ca_dir/zot.crt" 2>/dev/null
[ -f "$box/registry-password" ] || (umask 077; openssl rand -hex 16 > "$box/registry-password")
password=$(cat "$box/registry-password")
htpasswd=$(ssh_box "command -v htpasswd >/dev/null || apt-get install -y -qq apache2-utils >/dev/null; htpasswd -nbB statbus '$password'")

kubectl apply -f "$root/ops/k8s/zot.yaml" >/dev/null
kubectl -n registry create secret tls zot-tls --cert="$ca_dir/zot.crt" --key="$ca_dir/zot.key" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n registry create secret generic zot-auth --from-literal=htpasswd="$htpasswd" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n registry rollout restart deploy/zot >/dev/null
kubectl -n registry rollout status deploy/zot --timeout=300s >/dev/null

# containerd on the node trusts the test CA for this registry and pulls
# docker.io through it (k3s registries.yaml), as a partner's nodes do with
# their Harbor. The node's own images come from docker.io too: k3s's load
# balancer (rancher/klipper-lb) starts with the site's proxy Service, and
# under the firewall only the mirror can serve it.
scp -q -o UserKnownHostsFile="$K8S_BOX_KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new "$ca_dir/ca.crt" "root@$K8S_BOX_IP:/etc/rancher/k3s/statbus-test-ca.crt"
ssh_box "umask 077; cat > /etc/rancher/k3s/registries.yaml <<EOT
mirrors:
  docker.io:
    endpoint: [\"https://$host\"]
    rewrite:
      \"^(.*)\\\$\": \"dockerhub/\\\$1\"
configs:
  \"$host\":
    tls:
      ca_file: /etc/rancher/k3s/statbus-test-ca.crt
    auth:
      username: statbus
      password: $password
EOT
systemctl restart k3s"
for _ in $(seq 60); do kubectl get nodes >/dev/null 2>&1 && break; sleep 5; done

grep -v '^STATBUS_REGISTRY\|^STATBUS_DOCKERHUB_REGISTRY' "$box/env" > "$box/env.new" || true
cat >> "$box/env.new" <<EOT
STATBUS_REGISTRY=$host/ghcr/statisticsnorway
STATBUS_DOCKERHUB_REGISTRY=$host/dockerhub
STATBUS_REGISTRY_USER=statbus
STATBUS_REGISTRY_PASSWORD=$password
STATBUS_REGISTRY_CA=$ca_dir/ca.crt
EOT
mv "$box/env.new" "$box/env"; chmod 600 "$box/env"
code=$(curl -s --cacert "$ca_dir/ca.crt" -u "statbus:$password" -o /dev/null -w '%{http_code}' "https://$host/v2/")
echo "Zot at https://$host (login statbus, /v2/ answers $code); registry value $host/ghcr/statisticsnorway"
}
