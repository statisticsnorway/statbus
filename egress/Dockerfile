# statbus-egress: the optional egress proxy of the Kubernetes chart
# (helm/statbus/templates/egress.yaml, value egressProxy.enabled, task
# wmjjy4). tinyproxy passes HTTPS CONNECT to port 443 of the allowlisted
# hosts only (filter), without TLS interception, and logs every refusal.
FROM alpine:3.22
RUN apk add --no-cache tinyproxy \
 && adduser -S -D -H -u 10001 egress
COPY tinyproxy.conf /etc/tinyproxy/tinyproxy.conf
COPY filter /etc/tinyproxy/filter
USER 10001
EXPOSE 8888
ENTRYPOINT ["tinyproxy", "-d", "-c", "/etc/tinyproxy/tinyproxy.conf"]
