#!/bin/bash

# rollback_migration_set_check_line is the progress line the rollback writes
# when the restored db.migration equals the source's migration set (k7ajs4):
# the rollback runs no migration, it checks the restored ledger instead.
rollback_migration_set_check_line() {
  printf 'Checking the restored db.migration ... ok'
}

# assert_rollback_retry_order LOG: database restore, then the migration set
# check, then the source services, then the source binary published last.
assert_rollback_retry_order() {
  local log=$1
  local check_line source_binary_line
  check_line=$(rollback_migration_set_check_line)
  source_binary_line='Restoring ./sb from ./sb.old ... ok'
  printf '%s' "$log" | awk -v a='Restoring database' -v b="$check_line" -v c='Starting services' -v d="$source_binary_line" \
    'index($0,a){w=NR} index($0,b){x=NR} index($0,c){y=NR} index($0,d){z=NR} END{exit !(w&&x&&y&&z&&w<x&&x<y&&y<z)}' || {
    echo '✗ retry log order is not database restore < migration set check < service start < source binary restore' >&2
    return 1
  }
}

# Run a command under `set -e` while accepting rollback()'s documented
# EX_TEMPFAIL control exit. The observed code is exported through the global so
# callers and offline tests can prove that 75 was handled rather than erased.
ROLLBACK_CONTROL_EXIT_RC=0
run_accepting_rollback_control_exit() {
  local rc=0
  "$@" || rc=$?
  ROLLBACK_CONTROL_EXIT_RC=$rc
  case "$rc" in
    0|75) return 0 ;;
    *) return "$rc" ;;
  esac
}
