# statbus-egress: the optional egress proxy of the Kubernetes chart
# (helm/statbus/templates/egress.yaml, value egressProxy.enabled, task
# wmjjy4). tinyproxy passes HTTPS CONNECT to port 443 of the allowlisted
# hosts only (filter), without TLS interception, and logs every refusal.
FROM alpine:3.22
# The binary is renamed: a node's AppArmor profile for tinyproxy (Ubuntu
# 26.04 ships one, attached by the path /usr/bin/tinyproxy) confines it
# under appArmorProfile Unconfined and denies our filter file.
RUN apk add --no-cache tinyproxy \
 && mv /usr/bin/tinyproxy /usr/local/bin/statbus-egress-proxy \
 && adduser -S -D -H -u 10001 egress
COPY tinyproxy.conf /etc/tinyproxy/tinyproxy.conf
COPY filter /etc/tinyproxy/filter
USER 10001
EXPOSE 8888
ENTRYPOINT ["statbus-egress-proxy", "-d", "-c", "/etc/tinyproxy/tinyproxy.conf"]
