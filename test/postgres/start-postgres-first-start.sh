#!/bin/bash
# start-postgres.sh first-start cases (ayq66p), run in scratch containers.
#
# Each case builds a data volume in the state a real first start can leave it
# in, boots it with this checkout's postgres/start-postgres.sh and init-db.sh on
# the statbus-db image, and asserts where it ends:
#   bootstrap-killed   initdb killed in its bootstrap (base/1 only): re-initializes
#                      by itself to six roles and .statbus-init-complete.
#   initdb-only        initdb finished, init-db.sh never ran: the same.
#   premarker          a complete cluster from before the marker: boots, marker written.
#   premarker-unknown  that cluster with psql failing: exits, data untouched,
#                      and the log names ./sb install.
#   fresh              an empty volume initializes.
#
# Usage: test/postgres/start-postgres-first-start.sh [case ...]
#   STATBUS_DB_IMAGE selects the image (default: this commit's published one).
# Touches only its own container and volume (start-postgres-test*), never a slot's.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
IMG=${STATBUS_DB_IMAGE:-ghcr.io/statisticsnorway/statbus-db:$(git -C "$ROOT" rev-parse --short=8 HEAD)}
C=start-postgres-test
V=start-postgres-test-data
PGD=/var/lib/postgresql/data
ENVS=(-e POSTGRES_PASSWORD=pw -e POSTGRES_APP_DB=statbus_x -e POSTGRES_APP_USER=statbus_x -e POSTGRES_APP_PASSWORD=pw
 -e POSTGRES_NOTIFY_USER=statbus_notify_x -e POSTGRES_NOTIFY_PASSWORD=pw -e POSTGRES_AUTHENTICATOR_PASSWORD=pw
 -e JWT_SECRET=0123456789012345678901234567890123456789 -e JWT_EXP=3600 -e DEPLOYMENT_SLOT_CODE=x -e DEBUG=false
 -e DB_SHARED_BUFFERS=128MB -e DB_EFFECTIVE_CACHE_SIZE=512MB -e DB_TEMP_BUFFERS=16MB -e DB_MAINTENANCE_WORK_MEM=64MB
 -e DB_WORK_MEM=4MB -e DB_WAL_BUFFERS=4MB -e DB_MAX_WAL_SIZE=1GB -e DB_MIN_WAL_SIZE=80MB -e DB_MAX_CONNECTIONS=30)
MOUNTS=(-v $V:$PGD -v "$ROOT/postgres/postgresql.conf:/etc/postgresql/postgresql.conf:ro"
 -v "$ROOT/postgres/pg_hba.conf:/etc/postgresql/pg_hba.conf:ro"
 -v "$ROOT/postgres/init-db.sh:/docker-entrypoint-initdb.d/init-db.sh:ro"
 -v "$ROOT/postgres/start-postgres.sh:/usr/local/bin/start-postgres.sh:ro")
FAILED=0

reset() { docker rm -f $C >/dev/null 2>&1; docker volume rm -f $V >/dev/null; docker volume create $V >/dev/null; }
start() { docker rm -f $C >/dev/null 2>&1; docker run -d --name $C "${ENVS[@]}" "${MOUNTS[@]}" "$@" --entrypoint /usr/local/bin/start-postgres.sh "$IMG" >/dev/null; }
on_disk() { docker run --rm -v $V:$PGD --entrypoint sh "$IMG" -c "$1"; }
# Waits for the container to be ready for clients after init, or to exit.
# Prints "healthy <roles> <markers>" or "exited <code>".
outcome() {
    for _ in $(seq 1 120); do
        if [ "$(docker inspect -f '{{.State.Status}}' $C)" = exited ]; then
            echo "exited $(docker inspect -f '{{.State.ExitCode}}' $C)"; return; fi
        if docker logs $C 2>&1 | tail -1 | grep -q 'ready to accept connections' \
            && docker exec $C pg_isready -U postgres -h localhost >/dev/null 2>&1; then
            echo "healthy $(docker exec $C psql -U postgres -tAc "SELECT count(*) FROM pg_roles WHERE rolname IN ('authenticator','anon','authenticated','notify_reader','statbus_x','statbus_notify_x')") $(docker exec $C sh -c "ls -a $PGD | grep '^.statbus-' | tr '\n' ' '")"
            return; fi
        sleep 1
    done
    echo timeout
}
check() { # name got want
    if [ "$2" = "$3" ]; then echo "PASS $1: $2"; else echo "FAIL $1: got '$2', want '$3'"; docker logs $C 2>&1 | tail -15; FAILED=1; fi
}
complete_cluster_without_marker() {
    reset; start; [ "$(outcome)" = "healthy 6 .statbus-init-complete " ] || { echo "FAIL setup: fresh init"; FAILED=1; }
    docker exec $C rm -f $PGD/.statbus-init-complete; docker stop $C >/dev/null
}

for case in "${@:-bootstrap-killed initdb-only premarker premarker-unknown fresh}"; do for case in $case; do
    case $case in
    bootstrap-killed)
        reset; start
        for _ in $(seq 1 400); do docker logs $C 2>&1 | grep -q 'running bootstrap script' && break; sleep 0.05; done
        docker kill $C >/dev/null
        check "$case setup (killed before any user database)" "$(on_disk "ls $PGD/base | tr '\n' ' '")" "1 "
        start; check "$case" "$(outcome)" "healthy 6 .statbus-init-complete " ;;
    initdb-only)
        reset; on_disk "chown postgres $PGD && gosu postgres initdb -D $PGD >/dev/null"
        start; check "$case" "$(outcome)" "healthy 6 .statbus-init-complete " ;;
    premarker)
        complete_cluster_without_marker
        start; check "$case" "$(outcome)" "healthy 6 .statbus-init-complete " ;;
    premarker-unknown)
        complete_cluster_without_marker
        fake=$(mktemp); printf '#!/bin/sh\necho "psql: error: forced failure" >&2\nexit 2\n' > "$fake"; chmod 755 "$fake"
        start -v "$fake:/usr/local/bin/psql:ro"; check "$case" "$(outcome)" "exited 1"
        check "$case names ./sb install" "$(docker logs $C 2>&1 | grep -c 'then run ./sb install')" 1
        check "$case leaves data untouched" "$(on_disk "ls -a $PGD | grep -c '^.statbus-'")" 0
        rm -f "$fake" ;;
    fresh)
        reset; start; check "$case" "$(outcome)" "healthy 6 .statbus-init-complete " ;;
    *) echo "unknown case $case"; FAILED=1 ;;
    esac
done; done
docker rm -f $C >/dev/null 2>&1; docker volume rm -f $V >/dev/null
[ $FAILED = 0 ] && echo "ALL PASS" || { echo "FAILED"; exit 1; }
