#!/bin/bash
# db-image-stop-signal-test.sh: the db image stops PostgreSQL with a fast
# shutdown when its runtime sends the image's own stop signal (1qdkwf).
#
# Kubernetes stops a container with the stop signal the image declares
# (SIGTERM when it declares none), then SIGKILL after the grace period. A
# server's compose names SIGINT itself (postgres/docker-compose.yml), so only
# the image decides what Kubernetes sends. This test plays the Kubernetes
# part: with a session open, it sends the image's declared signal to a running
# db container and requires PostgreSQL to report a fast shutdown and exit
# within STOP_BUDGET_S, and the next start to find a cleanly shut down
# database.
#
# Usage, from a development slot with a generated .env:
#   test/db-image-stop-signal-test.sh [COMMIT_SHORT]
# COMMIT_SHORT names ghcr.io/statisticsnorway/statbus-db:<COMMIT_SHORT>
# (default: the slot's .env). The slot's db container is recreated from that
# image and left running from it; the data volume is kept.
set -euo pipefail
cd "$(dirname "$0")/.."

STOP_BUDGET_S=${STOP_BUDGET_S:-30}
TAG=${1:-$(sed -n 's/^COMMIT_SHORT=//p' .env)}
IMAGE=ghcr.io/statisticsnorway/statbus-db:$TAG
export COMMIT_SHORT=$TAG

fail() { echo "FAIL: $*" >&2; exit 1; }

wait_healthy() {
    local cid=$1
    for _ in $(seq 1 120); do
        [ "$(docker inspect -f '{{.State.Health.Status}}' "$cid" 2>/dev/null)" = healthy ] && return 0
        sleep 1
    done
    fail "db from $IMAGE did not become healthy within 120 s"
}

docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull -q "$IMAGE" >/dev/null
signal=$(docker image inspect -f '{{.Config.StopSignal}}' "$IMAGE")
signal=${signal:-SIGTERM}
echo "image $IMAGE declares stop signal: $signal"

docker compose up -d --force-recreate db >/dev/null 2>&1
cid=$(docker compose ps -q db)
wait_healthy "$cid"

# A session that stays open, as one left by a deleted upgrader pod would.
docker exec -d "$cid" psql -X -U postgres -d postgres -c 'SELECT pg_sleep(600)'
sleep 2

since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
docker kill -s "$signal" "$cid" >/dev/null
t0=$(date +%s)
while [ "$(docker inspect -f '{{.State.Running}}' "$cid")" = true ]; do
    if [ $(( $(date +%s) - t0 )) -ge "$STOP_BUDGET_S" ]; then
        docker kill -s SIGKILL "$cid" >/dev/null 2>&1 || true
        fail "db still running ${STOP_BUDGET_S}s after $signal with a session open (Kubernetes would SIGKILL it at the grace period); log: $(docker logs --since "$since" "$cid" 2>&1 | grep -E 'shutdown request' | head -1)"
    fi
    sleep 1
done
elapsed=$(( $(date +%s) - t0 ))
# Read the log once into a variable: grep -q on a pipe would stop reading
# early, and pipefail would count docker's broken pipe as a failure.
stop_log=$(docker logs --since "$since" "$cid" 2>&1)
grep -q 'received fast shutdown request' <<<"$stop_log" \
    || fail "db exited after $signal without a fast shutdown: $(grep -E 'shutdown' <<<"$stop_log" | head -2)"
echo "  db stopped by $signal in ${elapsed}s with a fast shutdown"

since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
docker compose up -d db >/dev/null 2>&1
wait_healthy "$cid"
start_log=$(docker logs --since "$since" "$cid" 2>&1)
grep -q 'database system was shut down at' <<<"$start_log" \
    || fail "the next start did not find a clean shutdown: $(grep -E 'database system' <<<"$start_log" | head -2)"
echo "  next start found the database cleanly shut down"
echo "PASS: $IMAGE stops PostgreSQL with a fast shutdown on its own stop signal ($signal)"
