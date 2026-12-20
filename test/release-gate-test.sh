# shellcheck shell=bash
# 10wcf9: the CI tier of a SQL test follows from its number, nothing else.
# 9xx = long-running real-data imports and speed floors (900 import benchmark,
# 901 BRREG selection speed, 902 Norway history, 904 Albania import). Their cost
# or runner-sensitive floors make a per-push verdict slow or noisy, so they gate
# each release candidate (`./dev.sh test release-gate`,
# .github/workflows/rc-speed-tests.yaml, required by `./sb release stable`).
# Every other number runs per push in PG Tests (`./dev.sh test pg`). New
# ordinary tests take the next free number below 900; a new long-running test
# takes the next free 9xx number, and the commit adding it says so in a
# Release-gate-test: line (.githooks/commit-msg), so a test lands in 9xx only on
# purpose.
#
# Sourced by dev.sh and .githooks/commit-msg, so both read one rule.

# is_release_gate_test NAME: NAME is a test's basename, e.g. 900_import_benchmark.
is_release_gate_test() { [[ "$1" == 9[0-9][0-9]_* ]]; }
