# shellcheck shell=bash
# Host-portable shell helpers for the install-recovery self-tests that run ops/ scripts on the
# developer's machine as well as on CI's Ubuntu (pbemqb). Source it; it defines BASH4 and in_pty.
#
# BASH4: the first bash on PATH whose major version is 4 or more. ops/setup-ubuntu-lts.sh is
# written for Ubuntu's /bin/bash (5.x) and uses bash 4 features (declare -A); macOS's /bin/bash is
# 3.2, and which bash `bash` names depends on PATH order, so a test names BASH4 instead.
BASH4=""
for _b in $(type -ap bash); do
    if [ "$("$_b" -c 'echo "${BASH_VERSINFO[0]}"')" -ge 4 ] 2>/dev/null; then BASH4=$_b; break; fi
done
unset _b

# in_pty INPUT CMD [ARG...]: runs CMD under a pseudo-terminal with INPUT typed on it, and returns
# CMD's exit status. bash writes a `read -p` prompt only when stdin is a terminal, so a prompt is
# observed this way, not assumed. Uses util-linux script (Linux) or BSD script (macOS).
# The input ends only when CMD has finished: CMD's wrapper writes to the fifo `done`, which the
# input's `cat` waits on. BSD script turns the end of its input into an end-of-file on the terminal
# at once, so a line not yet read would be lost with it, and it runs until its input ends.
in_pty() {
    local input=$1 dir rc
    shift
    dir=$(mktemp -d "${TMPDIR:-/tmp}/in-pty.XXXXXX")
    mkfifo "$dir/done"
    set -- "$BASH4" -c '"${@:2}"; rc=$?; : > "$1"; exit "$rc"' in_pty "$dir/done" "$@"
    if script -q -e -c true /dev/null < /dev/null > /dev/null 2>&1; then
        { printf '%s' "$input"; cat "$dir/done"; } | script -q -e -c "$(printf '%q ' "$@")" /dev/null
    else
        { printf '%s' "$input"; cat "$dir/done"; } | script -q /dev/null "$@"
    fi
    rc=$?
    rm -r "$dir"
    return "$rc"
}
