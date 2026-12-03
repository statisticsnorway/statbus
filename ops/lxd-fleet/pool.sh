#!/usr/bin/env bash
# Space on the shared LXD pool (statbus-test, sized in up.sh). Sourced by the
# scenario backend (lxd-backend.sh) and by slot admission (admission.sh).
#
# The install refuses below 20 GB free on /var/lib/docker, and a guest's
# statfs on the shared btrfs pool reports the POOL's free space. Every guest
# keeps growing after its own floor check (image pulls, database, backups), so
# a guest is admitted only while the pool holds the floor plus a growth margin
# for itself and for every guest already holding a slot (pr4hvr).
LXD_POOL=${LXD_POOL:-statbus-test}
LXD_INSTALL_FLOOR_BYTES=${LXD_INSTALL_FLOOR_BYTES:-$((20 * 1024 * 1024 * 1024))}
LXD_POOL_GUEST_MARGIN_BYTES=${LXD_POOL_GUEST_MARGIN_BYTES:-$((4 * 1024 * 1024 * 1024))}
# Pure parser: free bytes from `lxc storage info POOL --bytes` on stdin.
_lxd_pool_free_bytes() {
    # LXD prints the values quoted (space used: "9124302848"). Each must be all
    # digits once the quotes are stripped, else the pool is unreadable (exit 1).
    awk -F': *' '/^ *space used:/ {u=$2} /^ *total space:/ {t=$2}
        END { gsub(/"/, "", u); gsub(/"/, "", t)
              if (u !~ /^[0-9]+$/ || t !~ /^[0-9]+$/) exit 1
              printf "%d\n", t - u }'
}
