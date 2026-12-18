#!/bin/bash
{ # The whole script is one block, read completely before any of it runs: a download cut short (curl | bash) runs nothing. It ends with exit.
# StatBus installer
#
# This is the ONE command for both fresh installs and rescue/upgrade:
#   curl -fsSL https://statbus.org/install.sh | bash                         # stable channel (default)
#   curl -fsSL https://statbus.org/install.sh | bash -s -- --channel prerelease
#   curl -fsSL https://statbus.org/install.sh | bash -s -- --commit <40-hex-sha>
#   curl -fsSL https://statbus.org/install.sh | bash -s -- --version vX.Y.Z
#
# It always runs from the user's home directory (via curl | bash).
# It always targets ~/statbus/ as the installation directory.
#
# Optional certificate input (standalone mode only, STATBUS-429): hand the
# installer your own TLS certificate and the fresh install is born serving
# it, through the same code path as ./sb cert install:
#   STATBUS_TLS_CERT_FILE=/path/fullchain.pem STATBUS_TLS_KEY_FILE=/path/privkey.pem
#   STATBUS_TLS_PFX_FILE=/path/cert.pfx STATBUS_TLS_PFX_PASSWORD=...
# Relative paths resolve against the caller's working directory, exactly like
# STATBUS_ENV_CONFIG and STATBUS_USERS_FILE. See doc/DEPLOYMENT.md.
#
# Two modes, detected automatically:
#   Fresh:   ~/statbus/.git doesn't exist → git clone, download binary, ./sb install
#   Rescue:  ~/statbus/.git exists        → replace binary, ./sb install --version
#
# Separation of concerns:
#   install.sh   → gets the RIGHT binary and RIGHT source code into ~/statbus/
#   ./sb install → handles EVERYTHING else (config, docker, DB, service)
#
# The directory ~/statbus/ is ALWAYS created by git clone — never mkdir.
# The binary /sb is in .gitignore — placing it doesn't dirty the working tree.
#
# Concurrency safety (STATBUS-039): ./sb install's dispatcher handles a
# running upgrader ITSELF — a genuinely-progressing upgrade (flag
# held, unit healthy) makes install REFUSE with a wait-and-retry message; a
# crash-looping unit (NRestarts >= 3) is taken over with a SIGKILL-class
# quiesce and the wedged upgrade is recovered. Callers must NOT stop the
# service first: `systemctl --user stop` sends SIGTERM, which an in-flight
# upgrade catches and answers with a rollback (snapshot restore over the
# live DB) — the deploy-stop footgun that wedged rune. The binary swap
# needs no stop either: this script places ./sb via curl-to-sb.tmp + mv
# (atomic rename), so a running service never causes "text file busy".
# Fresh installs have no service to conflict with.
#
set -euo pipefail

# The StatBus release this installer belongs to. The release workflow stamps the
# tag here when it publishes the script (release.yaml, "Stage the install
# scripts"); a copy taken straight from git keeps the placeholder. It names the
# installer only: which release gets installed is still chosen by --version,
# --channel or the latest stable, and the announcement below shows both when
# they differ. One version: the release tag (STATBUS-537).
STATBUS_RELEASE="@STATBUS_RELEASE@"
# A copy in an installed checkout (~/statbus) names the release that
# installation runs: VERSION in its generated .env, when that is a release tag.
if [[ $STATBUS_RELEASE == "@STATBUS_RELEASE@" ]]; then
    installed_release=$(sed -n 's/^VERSION=\(v[0-9]\{4\}\.[0-9]\{2\}\.[0-9]\{1,\}\(-rc\.[0-9]\{1,\}\)\{0,1\}\)$/\1/p' "$(dirname "${BASH_SOURCE[0]:-.}")/.env" 2>/dev/null || true)
    STATBUS_RELEASE=${installed_release:-$STATBUS_RELEASE}
fi
# The STATBUS_INSTALL_TEST_CLASSIFY_PULL path is a pure function whose stdout
# is the classification alone; the banner belongs to an operator run.
if [ -z "${STATBUS_INSTALL_TEST_CLASSIFY_PULL:-}" ]; then
    if [ "$STATBUS_RELEASE" = "@STATBUS_RELEASE@" ]; then
        echo "StatBus installer: development copy (not a release)"
    else
        echo "StatBus installer $STATBUS_RELEASE"
    fi
fi

# STATBUS-324: git must never stop and ask this box for a username.
#
# OBSERVED on gh, 2026-08-31: the `git fetch` further down died with
#     could not read Username for 'https://github.com'
#     fatal: expected flush after ref listing
# GitHub had REFUSED the anonymous request — every niue slot fetches the public
# repo anonymously from one shared egress IP and GitHub throttles anonymously by
# IP — and git answered that network refusal by falling back to its credential
# prompt. The operator was left holding the word "Username", so a throttling
# problem reads as an authentication problem and the next hour goes into
# credentials that were never involved.
#
# Exported here rather than set per command: it must cover this script's own git
# calls AND everything it launches, ./sb included. The repo is public and all
# access is read-only over HTTPS, so there is no legitimate prompt being
# suppressed — only the misleading fallback.
export GIT_TERMINAL_PROMPT=0

# Merge stderr → stdout so every error (git, curl, ./sb) reaches the
# operator regardless of how the script was invoked. The primary path is
# `curl | bash` over SSH, where cloud.sh captures SSH's
# stdout+stderr via `2>&1` on the outer SSH call. Without this merge,
# there is a narrow window where SSH closes its stderr channel before the
# remote process fully flushes — swallowing e.g. "pathspec 'v…' did not
# match" from git checkout. Merging at the source eliminates that window.
exec 2>&1

# Print the failing command and line number before set -e exits so the
# operator sees exactly which step broke, even when the command itself is
# silent or its error went to stderr before the merge above took effect.
trap 'rc=$?; echo "" >&2; echo "install.sh FAILED at line $LINENO: $BASH_COMMAND (exit $rc)" >&2' ERR

# Parse arguments — install.sh-specific flags are consumed here;
# --trust-github-user and --non-interactive are forwarded to ./sb install.
#
# --version vX.Y.Z   install the explicit tag
# --channel <name>   resolve version from channel. Valid names:
#                      stable     — latest non-prerelease via /releases/latest (default)
#                      prerelease — latest v*-rc.* via /releases API
# --commit <sha>     STATBUS-082: check out the EXACT 40-hex commit
#                    and procure its PUBLISHED statbus-sb image (NO build fallback —
#                    determinism). Mutually exclusive with --version/--channel.
#                    Harness + developer audience; operators use stable/prerelease.
# No flag            equivalent to --channel stable.
# --prerelease       REMOVED. Prints a rename notice and exits 1. Callers must
#                    switch to --channel prerelease (cloud.sh already does so
#                    already do so post-rc.62).
VERSION=""
CHANNEL=""
COMMIT_SHA=""
PLATFORM=""
NON_INTERACTIVE=""
SB_INSTALL_ARGS=()
STATBUS_INSTALL_RERUN_COMMAND='curl -fsSL https://statbus.org/install.sh | bash'
if [ "$#" -gt 0 ]; then
    printf -v _rerun_args ' %q' "$@"
    STATBUS_INSTALL_RERUN_COMMAND="${STATBUS_INSTALL_RERUN_COMMAND} -s --${_rerun_args}"
fi
while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --channel) CHANNEL="$2"; shift 2 ;;
        --commit) COMMIT_SHA="$2"; shift 2 ;;
        --prerelease)
            echo "Error: --prerelease was renamed. Use --channel prerelease instead." >&2
            exit 1
            ;;
        --server|--k8s)
            if [ -n "$PLATFORM" ] && [ "$PLATFORM" != "${1#--}" ]; then
                echo "Error: --server and --k8s name different platforms; pass one." >&2
                exit 1
            fi
            PLATFORM="${1#--}"; shift ;;
        --non-interactive) SB_INSTALL_ARGS+=(--non-interactive); NON_INTERACTIVE=1; shift ;;
        --trust-github-user) SB_INSTALL_ARGS+=(--trust-github-user "$2"); shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# A version is optional in both interfaces. Never silently prefer one explicit
# answer over another; resolve before prerequisites, downloads or cloning.
if [ -n "${STATBUS_INSTALL_VERSION:-}" ]; then
    if [ -n "$VERSION" ] && [ "$VERSION" != "$STATBUS_INSTALL_VERSION" ]; then
        echo "Error: --version '$VERSION' conflicts with STATBUS_INSTALL_VERSION='$STATBUS_INSTALL_VERSION'. Supply one version or matching values." >&2
        exit 1
    fi
    VERSION="$STATBUS_INSTALL_VERSION"
fi
if [ -n "$VERSION" ] && [ -n "$CHANNEL" ]; then
    echo "Error: an explicit version (--version or STATBUS_INSTALL_VERSION) conflicts with --channel '$CHANNEL'." >&2
    exit 1
fi

# Explicit unattended input paths are relative to the caller, not the clone.
# Preserve them through cd and pass them to the Go installer. Validation and
# importing belong to ./sb install, which also serves direct CLI invocations.
# The STATBUS_TLS_* paths name the operator's certificate for the installer's
# Certificate step (STATBUS-429 AC4); STATBUS_TLS_PFX_PASSWORD is not a path
# and is inherited through the environment unchanged.
for input_name in STATBUS_ENV_CONFIG STATBUS_USERS_FILE STATBUS_TLS_CERT_FILE STATBUS_TLS_KEY_FILE STATBUS_TLS_PFX_FILE; do
    input_path="${!input_name:-}"
    if [ -n "$input_path" ]; then
        case "$input_path" in
            /*) ;;
            *) printf -v "$input_name" '%s/%s' "$PWD" "$input_path" ;;
        esac
        export "${input_name?}"
    fi
done

# Interactive certificate answers arrive after install.sh has cd'd into the
# checkout. Keep the directory the operator ran this command from, so a
# relative path they type resolves where they are, not inside ~/statbus.
export STATBUS_INSTALL_CALLER_PWD="$PWD"

# Build the pasteable command only after relative answer paths became absolute.
# STATBUS_TLS_PFX_PASSWORD is deliberately NOT part of the rerun command: a
# password does not belong in a printed, pasteable command line.
_rerun_env_args=""
for _rerun_env in STATBUS_ENV_CONFIG STATBUS_USERS_FILE STATBUS_INSTALL_VERSION STATBUS_TLS_CERT_FILE STATBUS_TLS_KEY_FILE STATBUS_TLS_PFX_FILE; do
    if [ -n "${!_rerun_env:-}" ]; then
        printf -v _rerun_value '%q' "${!_rerun_env}"
        _rerun_env_args="${_rerun_env_args} ${_rerun_env}=${_rerun_value}"
    fi
done
if [ -n "$_rerun_env_args" ]; then
    STATBUS_INSTALL_RERUN_COMMAND="${STATBUS_INSTALL_RERUN_COMMAND/| bash/| env${_rerun_env_args} bash}"
fi
export STATBUS_INSTALL_RERUN_COMMAND

# STATBUS-082: --commit <full-40-hex-sha> names one exact commit — mutually exclusive
# with --version and --channel (any combination refuses), full lowercase hex only
# (commit-is-authoritative doctrine: artifacts are named by full SHA). Its audience
# is the harness + developers; NSO operators stay on stable/prerelease.
if [ -n "$COMMIT_SHA" ]; then
    if [ -n "$VERSION" ] || [ -n "$CHANNEL" ]; then
        echo "Error: --commit is mutually exclusive with --version and --channel — pass only one." >&2
        exit 1
    fi
    case "$COMMIT_SHA" in
        *[!a-f0-9]*)
            echo "Error: --commit '$COMMIT_SHA' is not a full commit SHA — expected ^[a-f0-9]{40}\$ (40 lowercase hex chars)." >&2
            exit 1
            ;;
    esac
    if [ "${#COMMIT_SHA}" -ne 40 ]; then
        echo "Error: --commit '$COMMIT_SHA' is not a full commit SHA — expected ^[a-f0-9]{40}\$ (40 lowercase hex chars)." >&2
        exit 1
    fi
fi

# Default channel when neither --version nor --channel nor --commit supplied.
if [ -z "$VERSION" ] && [ -z "$CHANNEL" ] && [ -z "$COMMIT_SHA" ]; then
    CHANNEL="stable"
fi

# Validate channel name up front so the error message lands before any
# network work.
if [ -n "$CHANNEL" ]; then
    case "$CHANNEL" in
        stable|prerelease) ;;
        *)
            echo "Error: Unknown channel '$CHANNEL'. Valid: stable, prerelease." >&2
            echo "  (The 'edge' channel is retired. To install one specific commit," >&2
            echo "   use --commit <40-hex-sha> instead.)" >&2
            exit 1
            ;;
    esac
fi

# Classify docker pull failures without collapsing auth, absence, and transport
# into the same misleading "no published image" message.
classify_docker_pull_failure() {
    local message="$1"
    if printf '%s\n' "$message" | grep -Eqi 'unauthorized|denied|authentication required|insufficient[_ -]?scope|pull access denied|(^|[^0-9])(401|403)([^0-9]|$)'; then
        printf '%s\n' auth
    elif printf '%s\n' "$message" | grep -Eqi 'manifest unknown|not found|no matching manifest|no such manifest|(^|[^0-9])404([^0-9]|$)'; then
        printf '%s\n' missing
    elif printf '%s\n' "$message" | grep -Eqi 'timeout|timed out|connection reset|connection refused|temporary failure|tls handshake|context deadline|network is unreachable|unexpected eof|i/o timeout|dial tcp'; then
        printf '%s\n' network
    else
        printf '%s\n' unknown
    fi
}

# docker_pull_published_image IMAGE
# Retries every recognized registry class because GHCR platform incidents have
# surfaced as auth and missing as well as transport errors. The final class and
# raw Docker text remain intact, so a genuinely private/missing package still
# fails with its specific remedy after the small bounded window.
docker_pull_published_image() {
    local image="$1" max_attempts="${DOCKER_PULL_MAX_ATTEMPTS:-3}"
    local retry_delay_s="${DOCKER_PULL_RETRY_DELAY_S:-10}"
    local attempt rc output_file
    output_file=$(mktemp)
    DOCKER_PULL_FAILURE_CLASS=unknown
    DOCKER_PULL_FAILURE_OUTPUT=""

    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        : > "$output_file"
        if docker pull "$image" >"$output_file" 2>&1; then
            rm -f "$output_file"
            return 0
        else
            rc=$?
        fi
        DOCKER_PULL_FAILURE_OUTPUT=$(cat "$output_file")
        DOCKER_PULL_FAILURE_CLASS=$(classify_docker_pull_failure "$DOCKER_PULL_FAILURE_OUTPUT")
        echo "Docker pull attempt ${attempt}/${max_attempts} failed [$DOCKER_PULL_FAILURE_CLASS] for $image (rc=$rc)" >&2
        if [ "$DOCKER_PULL_FAILURE_CLASS" = unknown ] || [ "$attempt" -eq "$max_attempts" ]; then
            rm -f "$output_file"
            return "$rc"
        fi
        echo "  retryable registry failure [$DOCKER_PULL_FAILURE_CLASS]; retrying in ${retry_delay_s}s" >&2
        sleep "$retry_delay_s"
    done
}

# curl_release_binary URL OUTPUT
# Bounded retry-with-backoff for the sb release-asset download. GitHub release
# fetches hit 504 storms that outlive a single curl attempt (rc.05 lost the
# baseline hop to five 504s), so the download retries for up to ~6 minutes by
# default — the same 8x45s window the RESCUE git-clone path uses. Every attempt
# is printed; the final attempt's rc is preserved for the caller.
curl_release_binary() {
    local url="$1" output="$2"
    local max_attempts="${CURL_NETWORK_MAX_ATTEMPTS:-8}"
    local retry_delay_s="${CURL_NETWORK_RETRY_DELAY_S:-45}"
    local attempt rc
    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        if curl -fsSL "$url" -o "$output"; then
            return 0
        else
            rc=$?
        fi
        echo "GitHub release download attempt ${attempt}/${max_attempts} failed (rc=$rc)" >&2
        if [ "$attempt" -eq "$max_attempts" ]; then
            return "$rc"
        fi
        echo "  bounded GitHub retry [release-binary] in ${retry_delay_s}s" >&2
        sleep "$retry_delay_s"
    done
}

print_sb_pull_failure() {
    local image="$1" version="$2" class="${DOCKER_PULL_FAILURE_CLASS:-unknown}"
    echo "Error: published statbus-sb image pull failed [$class] for commit ${version}: ${image}" >&2
    echo "  Docker said:" >&2
    printf '%s\n' "${DOCKER_PULL_FAILURE_OUTPUT:-<no docker error text>}" | sed 's/^/    /' >&2
    case "$class" in
        auth)
            echo "  Remedy: the GHCR package must be public for clean installs." >&2
            echo "    GitHub Packages -> statbus-sb -> Package settings -> Change visibility -> Public." >&2
            ;;
        missing)
            echo "  Remedy: wait for the release image to become available." >&2
            ;;
        network)
            echo "  Remedy: the registry or network remained unavailable after bounded retries." >&2
            ;;
        *)
            echo "  Remedy: inspect the preserved Docker error above and correct it." >&2
            ;;
    esac
    echo "  Then run: $STATBUS_INSTALL_RERUN_COMMAND" >&2
    echo "  --commit tests the commit's PUBLISHED image and will not build a different binary locally." >&2
    echo "  Alternatively install a released version: --version <tag>, or --channel stable|prerelease." >&2
}

# Pure/local regression seam. Production invocations never set these variables;
# tests can exercise the exact classifier/retry/formatter without cloning a repo.
if [ "${STATBUS_INSTALL_TEST_CLASSIFY_PULL:-}" = 1 ]; then
    classify_docker_pull_failure "$(cat)"
    exit 0
fi
if [ -n "${STATBUS_INSTALL_TEST_PULL_IMAGE:-}" ]; then
    if docker_pull_published_image "$STATBUS_INSTALL_TEST_PULL_IMAGE"; then
        echo "pull succeeded"
        exit 0
    fi
    print_sb_pull_failure "$STATBUS_INSTALL_TEST_PULL_IMAGE" testshort
    exit 1
fi

echo "StatBus Installer"
echo "================="

# ── PLATFORM (task 0c9xx0) ───────────────────────────────────────────────────────────
#
# StatBus installs on a server (Docker, this machine) or on Kubernetes (from
# this workstation, with kubectl). --server or --k8s is taken as stated.
# Without one, a run with a terminal asks, offering what this machine looks
# like; an unattended run (no terminal, or --non-interactive) takes what it
# looks like, and stops when that is unclear. What it looks like is the rule
# ./sb applies (cli/internal/platform Detect): the statbus-upgrader pod is
# Kubernetes; elsewhere docker on PATH is a server and kubectl with a current
# context a Kubernetes workstation. A platform stated or answered is handed
# to ./sb install as its flag; a detected one ./sb detects alike.
PLATFORM_FLAG=""
[ -z "$PLATFORM" ] || PLATFORM_FLAG="--$PLATFORM"
statbus_detect_platform() {
    local server="" k8s=""
    if [ "${STATBUS_PLATFORM:-}" = kubernetes ]; then echo k8s; return; fi
    command -v docker >/dev/null 2>&1 && server=1
    if command -v kubectl >/dev/null 2>&1 && kubectl config current-context >/dev/null 2>&1; then k8s=1; fi
    case "$server:$k8s" in
        1:) echo server ;;
        :1) echo k8s ;;
        1:1) echo both ;;
        *) echo none ;;
    esac
}
if [ -z "$PLATFORM" ]; then
    detected=$(statbus_detect_platform)
    # The operator's terminal. Pure/local regression seam: a test names a
    # file holding the answer; production never sets the variable.
    platform_tty=${STATBUS_INSTALL_TEST_TTY:-/dev/tty}
    if [ -z "$NON_INTERACTIVE" ] && (: <"$platform_tty") 2>/dev/null; then
        offer=""
        case "$detected" in server|k8s) offer=$detected ;; esac
        exec 7<"$platform_tty"
        # Shaped like ./sb install's questions: what each answer means, then
        # "Question (choices) [default]: ", the brackets empty with no default.
        echo "Where will StatBus run?"
        echo "  server: on this computer, with Docker"
        echo "  k8s: on a Kubernetes cluster, installed from this workstation with kubectl"
        while [ -z "$PLATFORM" ]; do
            printf 'Platform (server/k8s) [%s]: ' "$offer"
            answer=""
            if ! read -r answer <&7 && [ -z "$answer" ] && [ -z "$offer" ]; then
                echo
                echo "No answer. Say which: run the install command again with --server or --k8s." >&2
                exit 1
            fi
            case "${answer:-$offer}" in
                server|k8s) PLATFORM="${answer:-$offer}"; PLATFORM_FLAG="--$PLATFORM" ;;
                *) echo "Answer server or k8s." ;;
            esac
        done
        exec 7<&-
    else
        case "$detected" in
            server|k8s) PLATFORM=$detected ;;
            both)
                echo "This machine looks like both a server (docker on PATH) and a Kubernetes workstation (kubectl with a current context). Say which: run the install command again with --server or --k8s." >&2
                exit 1 ;;
            *)
                echo "No platform found: no docker on PATH (a server) and no kubectl with a current context (a Kubernetes workstation). Install what the platform needs, or say which: run the install command again with --server or --k8s." >&2
                exit 1 ;;
        esac
    fi
fi

# StatBus is installed as its application user; the sentence is identical to
# diskpolicy.RootRefusal, which ./sb install also prints. Checked first, before
# any lock, download or checkout, so a root run leaves nothing behind.
if [ "$PLATFORM" = server ] && [ "$(id -u)" = 0 ]; then
    echo "StatBus is installed as its application user, not root. Switch to that user with sudo -iu statbus (or the user the setup script created), then run the same install command again: ${STATBUS_INSTALL_RERUN_COMMAND}" >&2
    exit 1
fi

# ── DOCKER PREFLIGHT (STATBUS-487) ───────────────────────────────────────────
#
# OBSERVED on the owner's Uganda box, 2026-10-13: Docker was installed and its
# daemon was running, but the install user was not in the docker group. This
# script downloaded the binary, fetched and checked out the release, and only
# then ./sb's disk check stopped with "cannot check disk space at Docker
# storage: Docker root unavailable", which names neither the cause nor a remedy.
#
# So Docker is checked FIRST, before any download, clone or state change:
# the CLI exists, the daemon answers, and THIS user may use it. Each cause gets
# its own sentence and remedy.
#
# DECISION: refuse and point at the documented prerequisite; never install
# Docker here. This script runs as the unprivileged install user, and both
# installing Docker and joining the docker group need root and then a NEW login
# session, which one install run cannot provide; ops/setup-ubuntu-lts.sh
# (doc/setup-ubuntu-lts.md) already does it together with the OS hardening
# StatBus expects.
#
# The three sentences are IDENTICAL to cli/internal/diskpolicy's
# DockerAbsentRefusal / DockerStoppedRefusal / DockerDeniedRefusal, which ./sb
# raises if it meets the same cause later; the exit-78 allow-list below carries
# them anchored. TestInstallShRefusesEachDockerCauseBeforeAnyWork pins both.
STATBUS_DOCKER_SETUP_GUIDE='https://github.com/statisticsnorway/statbus/blob/master/doc/setup-ubuntu-lts.md'
statbus_docker_preflight() {
    local output quote user_name
    if ! command -v docker >/dev/null 2>&1; then
        echo "Docker is not installed. StatBus needs Docker before it can install: run the server setup script as root, which installs it (${STATBUS_DOCKER_SETUP_GUIDE}), then run the same install command again: ${STATBUS_INSTALL_RERUN_COMMAND}"
        exit 1
    fi
    if output=$(docker info --format '{{.DockerRootDir}}' 2>&1); then
        return 0
    fi
    quote=$(printf '%s\n' "$output" | grep -oiE 'permission denied while trying to connect to the docker (api|daemon socket) at unix:///[A-Za-z0-9_./-]+' | head -1 || true)
    if [ -z "$quote" ] && printf '%s\n' "$output" | grep -qi 'permission denied' && printf '%s\n' "$output" | grep -q 'docker\.sock'; then
        quote='permission denied'
    fi
    if [ -n "$quote" ]; then
        user_name=$(id -un 2>/dev/null || true)
        if ! [[ "$user_name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
            user_name='$USER'
        fi
        echo "The user ${user_name} may not use Docker (Docker said: ${quote}). If getent group docker does not list ${user_name}, run sudo usermod -aG docker ${user_name}. Then log out and log in again so id -nG lists docker, and run the same install command again: ${STATBUS_INSTALL_RERUN_COMMAND}"
        exit 1
    fi
    if printf '%s\n' "$output" | grep -qiE 'cannot connect to the docker daemon|is the docker daemon running|docker daemon is not running'; then
        echo "Docker is installed but its service is not running. Start it with sudo systemctl enable --now docker, then run the same install command again: ${STATBUS_INSTALL_RERUN_COMMAND}"
        exit 1
    fi
    # Not one of the three known causes: show Docker's own words rather than
    # guess a remedy. This is the operator's terminal, not the install log.
    echo "Docker did not answer docker info, so StatBus cannot install yet. Docker said:"
    printf '%s\n' "$output" | sed 's/^/    /'
    echo "Make docker info work for this user, then run the same install command again: ${STATBUS_INSTALL_RERUN_COMMAND}"
    exit 1
}

# Prerequisites. A Kubernetes workstation runs kubectl and sops (./sb k8s
# seal and apply); --commit procures ./sb from its image with Docker, as on a
# server, and that ./sb is a Linux program, so that Docker passes the same
# preflight a server's does.
prerequisites="git curl"
[ "$PLATFORM" = k8s ] && prerequisites="git curl kubectl sops"
for cmd in $prerequisites; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: $cmd is required but not installed."
        exit 1
    fi
done
if [ "$PLATFORM" = server ]; then
    statbus_docker_preflight
elif [ -n "$COMMIT_SHA" ]; then
    if [ "$(uname -s)" != Linux ] || ! command -v docker >/dev/null 2>&1; then
        echo "Error: --commit takes ./sb from the commit's published image, a Linux program, with Docker: run it on Linux with Docker, or install a release (--version or --channel)." >&2
        exit 1
    fi
    statbus_docker_preflight
fi

# Detect OS and architecture
OS=$(uname -s | tr '[:upper:]' '[:lower:]')
ARCH=$(uname -m)
case "$ARCH" in
    x86_64)  ARCH="amd64" ;;
    aarch64) ARCH="arm64" ;;
    arm64)   ARCH="arm64" ;;
    *)       echo "Unsupported architecture: $ARCH"; exit 1 ;;
esac

# procure_sb_from_commit_image <version_short8>
#
# STATBUS-082: the binary-procurement step for the --commit path. It checks out a
# git commit, then procures ~/statbus/sb from the commit-tagged image
# ghcr.io/statisticsnorway/statbus-sb:<short8> via docker pull → create → cp — NO
# host Go/make toolchain (mirrors `./sb db seed fetch` and the in-binary
# procureSbFromImage).
#
# An unpublished image is a REFUSAL, never a local build. Determinism is the
# flag's whole point: the harness must test the commit's PUBLISHED image — the
# artifact CI ships and the arc's upgrade legs pull — and a silent in-VM build
# would mask a CI-images gap while testing a DIFFERENT binary.
#
# (The build-fallback branch, and the yes/no argument that selected it, went with
# the edge channel — King, 2026-08-19. Edge was the only caller that passed "yes",
# because an UNPUSHED local master commit legitimately had no image. A named
# commit always has one, or is not ready to be installed.)
procure_sb_from_commit_image() {
    version="$1"
    SB_IMAGE="ghcr.io/statisticsnorway/statbus-sb:${version}"
    echo "Procuring sb from image ${SB_IMAGE} (no toolchain)..."
    if ! docker_pull_published_image "$SB_IMAGE"; then
        print_sb_pull_failure "$SB_IMAGE" "$version"
        exit 1
    fi
    if ! sb_cid=$(docker create "$SB_IMAGE"); then
        echo "Error: docker create $SB_IMAGE failed — no sb binary to extract." >&2
        exit 1
    fi
    docker cp "${sb_cid}:/sb" "${STATBUS_DIR}/sb"
    docker rm "$sb_cid" >/dev/null 2>&1 || true
    chmod +x "${STATBUS_DIR}/sb"
    echo "Installed program: $(./sb --version)"
    echo ""
}

# Resolve version from --version or --channel.
#
# All non-edge paths end with $VERSION set to a v-tag that has a published
# release binary at
#   https://github.com/statisticsnorway/statbus/releases/download/$VERSION/sb-$OS-$ARCH
# The edge path sets $VERSION to "sha-<short>" and builds from source
# (see edge block further down — it doesn't use $BINARY_URL).
STATBUS_DIR="${HOME}/statbus"

# Pure/local seam for the installer-log regression test. Production never sets
# this variable. It writes through install.sh's real public log path, independently
# of the caller's terminal capture, while skipping unrelated bootstrap work.
if [ "${STATBUS_INSTALL_TEST_RUN_GO_INSTALLER:-}" = 1 ]; then
    install_output="$STATBUS_DIR/tmp/install-last-run-output.txt"
    mkdir -p "$STATBUS_DIR/tmp"
    : > "$install_output"
    trap - ERR
    set +e
    "$STATBUS_INSTALL_TEST_SB_PATH" install 2>&1 | tee -a "$install_output"
    sb_rc=${PIPESTATUS[0]}
    exit "$sb_rc"
fi

HARNESS_CERT_FRESH=0
if [ "${STATBUS_HARNESS_CERT_STAGING+x}" = x ]; then
    if [ "$STATBUS_HARNESS_CERT_STAGING" != "$HOME/harness-certs" ] ||
       [ -e "$STATBUS_DIR" ] || [ -L "$STATBUS_DIR" ] ||
       [ ! -f "$STATBUS_HARNESS_CERT_STAGING/domain.crt" ] ||
       [ ! -f "$STATBUS_HARNESS_CERT_STAGING/domain.key" ]; then
        echo "Error: harness certificate staging requires the exact harness path and an absent ~/statbus checkout" >&2
        exit 1
    fi
    HARNESS_CERT_FRESH=1
fi

# ── OWN THE REPOSITORY FOR THIS BOOTSTRAP (STATBUS-323) ──────────────────────
#
# A bootstrap install must not be raced by the very service it is replacing.
#
# OBSERVED on ma, 2026-08-31: `git fetch origin --tags` below died with
#   cannot lock ref 'refs/remotes/origin/master': is at 3bd85bfae but expected 376a18c38
# The box's still-running upgrader fetches THIS SAME REPO on its ~2-minute
# discovery tick, and the two fetches collided on the ref. et and jo ran minutes
# earlier with identical commands and simply won their races — the tell that this
# is a race, not a broken command. It left a genuinely mixed state: the binary was
# already swapped while the worktree stayed at the old tag and the Go installer
# never ran, so the box kept serving the old stack.
#
# WE TAKE THE MUTEX. WE DO NOT SIGNAL THE SERVICE. `systemctl --user stop` sends
# SIGTERM (the unit declares no KillSignal), and an in-flight upgrade catches
# SIGTERM and answers with a ROLLBACK — a snapshot restore over the live DB. That
# is the deploy-stop footgun that wedged rune, and this script's own header has
# forbidden it since. A flag-guarded stop is not good enough either: the guard is
# TOCTOU, and the window it leaves is precisely "restore a snapshot over a running
# database". So the bootstrap acquires the SAME advisory lock the upgrader
# already contends on, and every party blocks or backs off by the existing
# contract instead of one killing another.
#
# THE FLAG FILE IS ALSO THE STATE MARKER, which decides the implementation. The
# install ladder classifies live-upgrade / crashed-upgrade from this file's
# PRESENCE, so merely creating it to lock it would manufacture a state the next
# run misreads as an upgrade in flight. It closes only via the holder field: we
# write the SAME install-held record the Go side writes (holder="install",
# trigger="install", id=0), so anything reading it classifies it correctly as an
# install holding the mutex — not a service mid-upgrade.
#
# PORTABILITY: flock(1) is util-linux and absent on macOS. This is the idiom
# dev.sh already proves for the test-run lock — bash opens the fd, perl (shipped
# on both) fdopens it and takes flock(2). The lock lives with the open file
# DESCRIPTION, so the kernel releases it on process-tree death even under SIGKILL,
# and no EXIT trap can be forgotten.
#
# The descriptor is inherited by the Go installer and adopted only after it
# validates canonical inode and holder routing, then retains exclusive ownership.
STATBUS_REPO_LOCK_HELD=""
STATBUS_REPO_LOCK_OWN_FLAG=""
unset STATBUS_INSTALL_MUTEX_FD STATBUS_INSTALL_MUTEX_TOKEN
unset STATBUS_UPGRADE_MUTEX_FD STATBUS_UPGRADE_MUTEX_TOKEN
STATBUS_INSTALL_MUTEX_TOKEN=""

# Write the install-held record — field-compatible with what AcquireInstallFlag
# writes on the Go side (id/commit_sha/started_at/invoked_by/trigger/holder), so
# every reader classifies this the same way whichever side took the lock.
_statbus_write_install_flag() {
    _now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    # Fixed legacy bridge for rc.16 receivers, not authentication.
    STATBUS_INSTALL_MUTEX_TOKEN="statbus-fd-handoff"
    : >&9
    printf '{"id":0,"commit_sha":"","started_at":"%s","invoked_by":"install.sh:%s","trigger":"install","holder":"install","handoff_token":"%s"}\n' \
        "$_now" "${USER:-unknown}" "$STATBUS_INSTALL_MUTEX_TOKEN" >&9 2>/dev/null || true
}

_statbus_fd9_is_canonical() {
    perl -e 'my ($path) = @ARGV; open(my $fd, "<&=9") or exit 1; my @fd = stat($fd); my @path = stat($path); exit(!(@fd && @path && $fd[0] == $path[0] && $fd[1] == $path[1]));' "$1"
}

statbus_repo_lock_acquire() {
    # Exclude uninstall even when .git is absent. This fixed inode lives outside
    # the checkout and remains locked for the entire bootstrap and Go install.
    command -v perl >/dev/null 2>&1 || { echo 'perl is required for the uninstall mutex.' >&2; exit 1; }
    exec 8<>"$HOME/.statbus-uninstall.lock"
    if ! perl -e 'use Fcntl ":flock"; open(my $f, "<&=8") or exit 2; exit(flock($f, LOCK_EX|LOCK_NB) ? 0 : 1);'; then
        echo 'Uninstall is in progress; refusing install. Retry after removal finishes.' >&2
        exit 78
    fi
    # Fresh installs have no repository and no service, so there is nothing to
    # lock with the repository mutex — the directory does not exist yet.
    [ -d "$STATBUS_DIR/.git" ] || return 0
    if ! command -v perl >/dev/null 2>&1; then
        echo "Warning: perl not found; proceeding without the repository lock." >&2
        echo "  A concurrent upgrade-service fetch could collide with this install." >&2
        return 0
    fi

    mkdir -p "$STATBUS_DIR/tmp" 2>/dev/null || true
    _flag="$STATBUS_DIR/tmp/upgrade-in-progress.json"

    # O_RDWR|O_CREAT WITHOUT truncation: an EXISTING record (a live upgrade's)
    # must survive our opening it. A holder removes the marker while locked, so
    # a waiter can wake holding the now-unlinked inode. Retry immediately until
    # fd 9 and the canonical path are the same inode, matching Go's lock rule.
    _waited=""
    while true; do
        exec 9<>"$_flag" || return 0
        if perl -e 'use Fcntl ":flock"; open(my $f, "<&=9") or exit 2; exit(flock($f, LOCK_EX|LOCK_NB) ? 0 : 1);'; then
            if _statbus_fd9_is_canonical "$_flag"; then
                break
            fi
            exec 9>&-
            continue
        fi

        # A live restart must be reported immediately, not waited out and erased.
        if grep -Eq '"trigger"[[:space:]]*:[[:space:]]*"restart"' "$_flag"; then
            echo "a restart is still running. Wait for it to finish, then run the same install command again: $STATBUS_INSTALL_RERUN_COMMAND" >&2
            exit 78
        fi
        if [ -z "$_waited" ]; then
            echo "Waiting for the upgrade mutex — another party holds it." >&2
            if [ -s "$_flag" ]; then
                echo "  Holder record: $(tr -d '\n' < "$_flag" | cut -c1-300)" >&2
            fi
            echo "  (an upgrade in progress can hold this for several minutes)" >&2
            echo "  Inspect with: lsof $_flag" >&2
            _waited=1
        fi
        if ! perl -e 'use Fcntl ":flock"; open(my $f, "<&=9") or exit 2; exit(flock($f, LOCK_EX) ? 0 : 1);'; then
            echo "Warning: could not acquire the upgrade mutex; continuing without it." >&2
            return 0
        fi
        if _statbus_fd9_is_canonical "$_flag"; then
            break
        fi
        exec 9>&-
    done

    [ -z "$_waited" ] || echo "Upgrade mutex acquired; continuing." >&2
    if [ ! -s "$_flag" ]; then
        _statbus_write_install_flag
        STATBUS_REPO_LOCK_OWN_FLAG=1
    fi
    STATBUS_REPO_LOCK_HELD=1
    return 0
}

# Hand the mutex over cleanly. Removes OUR record only — an install-held flag
# left behind is state the next run has to reason about.
statbus_repo_lock_release() {
    [ -n "$STATBUS_REPO_LOCK_HELD" ] || return 0
    if [ -n "$STATBUS_REPO_LOCK_OWN_FLAG" ]; then
        # The Go upgrade pipeline may have atomically replaced the canonical
        # marker and transferred the flock to a new inode. Remove only the inode
        # still held on fd 9, never a successor's fresh mutex.
        perl -e 'my ($path) = @ARGV; open(my $fd, "<&=9") or exit 0; my @fd = stat($fd); my @path = stat($path); unlink($path) if @fd && @path && $fd[0] == $path[0] && $fd[1] == $path[1];' \
            "$STATBUS_DIR/tmp/upgrade-in-progress.json" 2>/dev/null || true
    fi
    exec 9>&- 2>/dev/null || true
    STATBUS_REPO_LOCK_HELD=""
    STATBUS_REPO_LOCK_OWN_FLAG=""
    unset STATBUS_INSTALL_MUTEX_FD STATBUS_INSTALL_MUTEX_TOKEN
    unset STATBUS_UPGRADE_MUTEX_FD STATBUS_UPGRADE_MUTEX_TOKEN
    STATBUS_INSTALL_MUTEX_TOKEN=""
}

statbus_repo_lock_prepare_handoff() {
    unset STATBUS_INSTALL_MUTEX_FD
    unset STATBUS_UPGRADE_MUTEX_FD STATBUS_UPGRADE_MUTEX_TOKEN
    if [ -n "$STATBUS_REPO_LOCK_HELD" ] && [ -n "$STATBUS_REPO_LOCK_OWN_FLAG" ] && [ -n "$STATBUS_INSTALL_MUTEX_TOKEN" ]; then
        export STATBUS_INSTALL_MUTEX_FD=9
        export STATBUS_INSTALL_MUTEX_TOKEN
    else
        unset STATBUS_INSTALL_MUTEX_TOKEN
        if [ -n "$STATBUS_REPO_LOCK_HELD" ]; then
            # Older target receivers (including rc.16) cannot resume a held
            # restart. Check the actual checked-out entrypoint, just as the
            # terminal filter below falls back for older target source trees.
            if grep -q '^func restartServicesInDirWithLock(' "$STATBUS_DIR/cli/cmd/service_restart.go" 2>/dev/null; then
                export STATBUS_UPGRADE_MUTEX_FD=9
            else
                exec 9>&- 2>/dev/null || true
                STATBUS_REPO_LOCK_HELD=""
            fi
        fi
    fi
}

statbus_repo_lock_acquire

# ── FETCH WITHOUT DEPENDING ON THE BOX BINARY (STATBUS-378) ─────────────────
#
# COMPATIBILITY INVARIANT: install.sh may not use box-binary features newer than
# the oldest supported installed release. The target binary takes over only
# AFTER its download/image extraction and atomic placement in $STATBUS_DIR/sb.
# Before that boundary, an executable already on the box is the OLD product.
#
# OBSERVED on an rc.18 box, 2026-09-19: the served installer called the old
# binary as `sb repo-fetch --tags`; that binary's command surface rejected the
# newer flag with EX_USAGE (64), so the rescue bootstrap could not deliver the
# release that added the capability. Presence is not capability.
#
# Plain git is the compatibility floor. repo-fetch does not add safe.directory,
# GIT_SSH, or credential setup: it runs git in the project directory under the
# inherited environment. This script already exports GIT_TERMINAL_PROMPT=0, and
# -C pins the same directory. The only feature given up here is Go's nicer error
# translation; accepting raw git text is safer than requiring a newer binary to
# bootstrap that binary.
#
# DEFINED BELOW THE ACQUISITION, deliberately. STATBUS-323's
# TestRepoLockAcquiredBeforeAnyRepoOperation scans install.sh for a repo
# operation appearing before the lock is taken, and it reads lines rather than
# executions — so the `git fetch` inside this helper's BODY counts as one no
# matter that a definition runs nothing. Defining the helper here keeps that
# guard exact rather than teaching it to look inside functions: a scanner that
# skips function bodies would also stop seeing a real repo operation someone
# parks in one. Both call sites are far below, so nothing is lost.
statbus_git_with_retry() {
    local label="$1" failure_class="$2"; shift 2
    local max_attempts="${GIT_NETWORK_MAX_ATTEMPTS:-3}"
    local retry_delay_s="${GIT_NETWORK_RETRY_DELAY_S:-10}"
    local attempt rc output_file
    output_file=$(mktemp)
    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        : > "$output_file"
        if "$@" >"$output_file" 2>&1; then
            cat "$output_file"
            rm -f "$output_file"
            return 0
        else
            rc=$?
        fi
        echo "GitHub ${label} attempt ${attempt}/${max_attempts} failed [$failure_class] (rc=$rc)" >&2
        sed 's/^/  /' "$output_file" >&2
        if [ "$rc" -eq 64 ]; then
            echo "  non-transient usage error (rc=64); not retrying [$failure_class]" >&2
            rm -f "$output_file"
            return "$rc"
        fi
        if [ "$attempt" -eq "$max_attempts" ]; then
            rm -f "$output_file"
            return "$rc"
        fi
        # Do not inspect git's wording here. That would create a second, drifting
        # error translator beside explainGitFailure in the Go product. EX_USAGE
        # is structured and non-transient; every other failure gets a small
        # bounded retry with the command's raw diagnostic preserved.
        echo "  bounded GitHub retry [$failure_class] in ${retry_delay_s}s" >&2
        sleep "$retry_delay_s"
    done
}

statbus_git_fetch() {
    statbus_git_with_retry fetch github-fetch-bootstrap \
        git -C "$STATBUS_DIR" fetch --quiet "$@"
}

statbus_git_clone() {
    local destination="$1"; shift
    statbus_clone_destination_prepare "$destination" || return $?
    # git clone removes the directory it created when it fails, so each bounded
    # attempt starts from the same empty destination. Nothing here deletes.
    statbus_git_with_retry clone github-clone-bootstrap git clone --quiet "$@"
}

# The fresh-install clone needs ~/statbus to be absent or empty. An uninstall
# that kept the database backups (an earlier uninstaller left them in
# ~/statbus/dbdumps) leaves only those: they are moved to ~/statbus.dbdumps,
# the kept-backups folder the Go installer moves back into the new checkout
# (STATBUS-419 AC10). The install never deletes a file it did not create, so
# anything else there stops the install with the folder's contents named.
statbus_clone_destination_prepare() {
    local destination="$1" kept="$1.dbdumps" entry name others=""
    [ -e "$destination" ] || return 0
    if [ ! -d "$destination" ]; then
        echo "Error: $destination exists and is not a folder. Move it away, then run the same install command again." >&2
        return 1
    fi
    for entry in "$destination"/* "$destination"/.[!.]* "$destination"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        name=${entry##*/}
        [ "$name" = dbdumps ] && [ -d "$entry" ] && [ ! -L "$entry" ] && continue
        others="${others:+$others, }$name"
    done
    if [ -n "$others" ]; then
        echo "Error: $destination is not a StatBus installation and holds: $others" >&2
        echo "  The installer does not delete files it did not create. Move them out of $destination, then run the same install command again." >&2
        return 1
    fi
    if [ -d "$destination/dbdumps" ]; then
        mkdir -p "$kept" || return 1
        for entry in "$destination/dbdumps"/* "$destination/dbdumps"/.[!.]* "$destination/dbdumps"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            name=${entry##*/}
            [ "$name" = .gitkeep ] && continue
            if [ -e "$kept/$name" ] || [ -L "$kept/$name" ]; then
                if cmp -s "$entry" "$kept/$name"; then continue; fi
                echo "Error: kept backup $entry and $kept/$name differ. Keep one and rename the other, then run the same install command again." >&2
                return 1
            fi
        done
        for entry in "$destination/dbdumps"/* "$destination/dbdumps"/.[!.]* "$destination/dbdumps"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            name=${entry##*/}
            [ "$name" = .gitkeep ] && continue
            if [ -e "$kept/$name" ]; then
                # Identical copy already set aside; this one is the duplicate.
                rm -f -- "$entry" || return 1
            else
                mv -- "$entry" "$kept/$name" || return 1
            fi
        done
        echo "Kept backups from the earlier installation: moved $destination/dbdumps to $kept"
        rm -f -- "$destination/dbdumps/.gitkeep"
        rmdir -- "$destination/dbdumps" || return 1
    fi
    rmdir -- "$destination" || return 1
}

# Pure/local regression seams for the compatibility-sensitive fetch wrapper.
# Production invocations never set this variable.
case "${STATBUS_INSTALL_TEST_GIT_FETCH:-}" in
    tags)
        statbus_git_fetch origin --tags
        exit 0
        ;;
    usage)
        statbus_git_with_retry fetch github-fetch \
            statbus-install-test-usage-command
        exit 0
        ;;
esac
# Pure/local regression seam for the fresh-install clone (STATBUS-419 AC10).
# Production invocations never set this variable.
if [ "${STATBUS_INSTALL_TEST_GIT_CLONE:-}" = 1 ]; then
    statbus_git_clone "$STATBUS_DIR" --depth 1 --no-checkout \
        https://github.com/statisticsnorway/statbus.git "$STATBUS_DIR"
    exit $?
fi

# statbus_release_lookup <api-url> <fallback-url> <fallback-name> prints what
# GitHub answers for a release lookup. GitHub's release API can fail for
# anonymous callers while the rest of GitHub works: the rc.14 gate
# (2026-11-06) got 504 on every /releases call for over 20 minutes and this
# script said "No pre-release published." (STATBUS-582). So the API is asked
# a bounded number of times with a growing pause, then the public fallback
# (the releases feed, or the releases/latest page) is read instead. Returns 1
# only when neither answered, so the caller can tell "GitHub could not be
# reached" from "no such release is published".
RELEASE_LIST_ATTEMPTS="${RELEASE_LIST_ATTEMPTS:-4}"
RELEASE_LIST_RETRY_DELAY_S="${RELEASE_LIST_RETRY_DELAY_S:-5}"
statbus_release_lookup() {
    local api_url="$1" fallback_url="$2" fallback_name="$3" attempt body
    for ((attempt = 1; attempt <= RELEASE_LIST_ATTEMPTS; attempt++)); do
        if body=$(curl -fsSL --connect-timeout 10 --max-time 30 "$api_url" 2>/dev/null); then
            printf '%s\n' "$body"
            return 0
        fi
        [ "$attempt" -lt "$RELEASE_LIST_ATTEMPTS" ] && sleep $((attempt * RELEASE_LIST_RETRY_DELAY_S))
    done
    # The releases/latest page redirects to releases/tag/<tag>, so its final
    # URL names the stable release; the feed lists releases/tag/<tag> links.
    if [ "$fallback_name" = page ]; then
        body=$(curl -fsSL --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}\n' "$fallback_url" 2>/dev/null) || body=""
    else
        body=$(curl -fsSL --connect-timeout 10 --max-time 30 "$fallback_url" 2>/dev/null) || body=""
    fi
    [ -n "$body" ] || return 1
    echo "GitHub's release list did not answer; using the releases $fallback_name instead." >&2
    # Print the tags in the API's "tag_name" shape, so the caller reads both alike.
    printf '%s\n' "$body" | grep -o 'releases/tag/[^"<[:space:]]*' | sed 's|^releases/tag/|"tag_name": "|; s|$|",|'
    return 0
}

if [ -n "$VERSION" ]; then
    echo "Installing specified version: $VERSION"
elif [ "$CHANNEL" = "stable" ]; then
    echo "Checking for latest stable release..."
    if ! RELEASES=$(statbus_release_lookup https://api.github.com/repos/statisticsnorway/statbus/releases/latest \
        https://github.com/statisticsnorway/statbus/releases/latest page); then
        echo "Error: Could not reach GitHub to find the latest StatBus release. Run the same command again when GitHub answers." >&2
        exit 1
    fi
    VERSION=$(printf '%s\n' "$RELEASES" | grep '"tag_name"' | cut -d'"' -f4 | head -1) || true
    if [ -z "$VERSION" ]; then
        echo "Error: No stable release published." >&2
        echo "Options:" >&2
        echo "  --channel prerelease     Install the latest pre-release (v*-rc.*)" >&2
        echo "  --channel edge           Install master HEAD (builds from source)" >&2
        echo "  --version v2026.03.0     Install a specific tag" >&2
        exit 1
    fi
    echo "Latest stable release: $VERSION"
elif [ "$CHANNEL" = "prerelease" ]; then
    echo "Checking for latest pre-release..."
    # Extract newest v*-rc.* tag via the /releases API. Sort numerically
    # by (year, month, patch, rc) to handle cross-month ordering without
    # relying on sort -V being available.
    if ! RELEASES=$(statbus_release_lookup "https://api.github.com/repos/statisticsnorway/statbus/releases?per_page=50" \
        https://github.com/statisticsnorway/statbus/releases.atom feed); then
        echo "Error: Could not reach GitHub to find the newest StatBus release candidate. Run the same command again when GitHub answers." >&2
        exit 1
    fi
    VERSION=$(printf '%s\n' "$RELEASES" \
        | grep '"tag_name"' | cut -d'"' -f4 | grep '\-rc\.' \
        | awk -F'[v.\\-]' '{print $2*1e8 + $3*1e6 + $4*1e4 + $6+0, $0}' \
        | sort -n | tail -1 | awk '{print $2}') || true
    if [ -z "$VERSION" ]; then
        echo "Error: No pre-release published." >&2
        exit 1
    fi
    echo "Latest pre-release: $VERSION"
# (The edge branch stood here and is RETIRED with the channel — King,
# 2026-08-19. It cloned master HEAD, took the bare commit_short as VERSION, and
# procured `sb` from the commit-tagged statbus-sb image. Installing a SPECIFIC
# commit is unaffected and handled by the --commit branch immediately below:
# same toolchain-free image procurement, same recovery lever, but a human names
# the commit instead of the box taking whatever master happened to have.)
elif [ -n "$COMMIT_SHA" ]; then
    # STATBUS-082: --commit is edge-with-a-pin — check out the EXACT sha (not the
    # moving master tip), procure sb from its PUBLISHED image with NO build fallback
    # (determinism: the harness must test the artifact CI ships). Downstream is
    # identical to edge; only the checkout target and the fallback policy differ.
    if [ -d "$STATBUS_DIR/.git" ]; then
        echo "Updating existing installation (commit: ${COMMIT_SHA})..."
        cd "$STATBUS_DIR"
    else
        echo "Cloning StatBus repository (commit: ${COMMIT_SHA})..."
        statbus_git_clone "$STATBUS_DIR" https://github.com/statisticsnorway/statbus.git "$STATBUS_DIR"
        cd "$STATBUS_DIR"
    fi
    # Fetch the exact commit. An UNPUSHED local commit fails here naturally → the
    # refusal says 'push it first' (the harness's preflight_head_on_origin already
    # guarantees this for arc runs).
    if ! statbus_git_fetch origin "$COMMIT_SHA"; then
        echo "Error: git fetch origin ${COMMIT_SHA} failed — is the commit pushed to origin?" >&2
        echo "  --commit checks out an exact origin commit; push it to origin first." >&2
        echo "  Then run: $STATBUS_INSTALL_RERUN_COMMAND" >&2
        exit 1
    fi
    git -c advice.detachedHead=false checkout --quiet --detach "${COMMIT_SHA}^{commit}"
    # Drop the legacy statbus/ namespace from the rollback state branch (mirrors edge).
    git branch -D statbus/pre-upgrade 2>/dev/null || true
    # VERSION = bare commit_short (8-char), the rc.63 convention shared with edge.
    VERSION="$(git rev-parse --short=8 HEAD)"
    echo "Checked out commit $VERSION."
    procure_sb_from_commit_image "$VERSION"
    # Fully resolved — skip the release download-and-checkout block below.
    SKIP_BINARY_DOWNLOAD=1
fi

# A released installer may install another release (--version, --channel, or a
# newer stable); say so, so the operator always sees what gets installed.
if [ "$STATBUS_RELEASE" != "@STATBUS_RELEASE@" ] && [ "$VERSION" != "$STATBUS_RELEASE" ]; then
    echo "This is the $STATBUS_RELEASE installer; it installs $VERSION."
fi

BINARY_URL="https://github.com/statisticsnorway/statbus/releases/download/${VERSION}/sb-${OS}-${ARCH}"

if [ -z "${SKIP_BINARY_DOWNLOAD:-}" ]; then
    # Download binary to temp file (avoids conflict with running daemon)
    echo "Downloading StatBus $VERSION for ${OS}/${ARCH}..."
    curl_release_binary "$BINARY_URL" "${HOME}/sb.tmp"
    chmod +x "${HOME}/sb.tmp"

    if [ -d "$STATBUS_DIR/.git" ]; then
        # RESCUE: directory exists from previous install
        echo "Updating existing installation..."
        mv "${HOME}/sb.tmp" "${STATBUS_DIR}/sb"
        cd "$STATBUS_DIR"
        echo "Installed program: $(./sb --version)"
        echo ""
        echo "Checking out $VERSION..."
        # STATBUS-325: the `git remote set-branches --add origin db-seed` that
        # stood here is GONE, and so is the comment claiming it was idempotent.
        # It was not: --add appends unconditionally, so every rescue run left one
        # more identical db-seed line (gh reached production with three). That
        # false claim is why nobody looked — it asserted the very property whose
        # absence was the bug.
        #
        # remote.origin.fetch is now product-owned derived config, rewritten to
        # canonical by `./sb install` (upgrade.NormalizeRefspecs), which also
        # supplies the wildcard this shallow clone never had. Not guarded here,
        # DELETED here: a guarded shell writer would be a second mechanism for a
        # rule the Go side already enforces exactly.
        #
        # No --force, no --quiet. install-verified moving tag was deleted
        # in rc.62; there is no moving tag to force past anymore. Silent
        # failures hid rune's rc.59 / rc.60 root causes — let fetch and
        # checkout print their own errors.
        statbus_git_fetch origin --tags
        # An installation is fixed at a commit; the tag names that commit and
        # `git describe --exact-match HEAD` reads the tag back. A detached HEAD
        # is therefore the correct release state, not a branch to track.
        git -c advice.detachedHead=false checkout --quiet --detach "${VERSION}^{commit}"
        # Item M (plan-rc.66): drop the legacy statbus/ namespace from the
        # rollback state branch. Idempotent — swallows the "branch not found"
        # error on hosts that never had the legacy name.
        git branch -D statbus/pre-upgrade 2>/dev/null || true
        echo "Checked out $VERSION (commit $(git rev-parse --short=8 HEAD))."
    else
        # FRESH: git clone creates the directory
        echo "Cloning StatBus repository..."
        # `git clone --branch <annotated-tag>` itself prints a false
        # "refs/tags/... is not a commit" warning plus detached-HEAD advice.
        # Clone without checkout, fetch the named tag explicitly, then detach at
        # its peeled commit below. The release remains shallow and fixed.
        statbus_git_clone "$STATBUS_DIR" --depth 1 --no-checkout \
            https://github.com/statisticsnorway/statbus.git "$STATBUS_DIR"
        statbus_git_with_retry fetch github-fetch-bootstrap \
            git -C "$STATBUS_DIR" fetch --quiet --depth 1 origin \
            "refs/tags/${VERSION}:refs/tags/${VERSION}"
        # STATBUS-325: the second `set-branches --add` stood here and is GONE for
        # the same reason as the first. This shallow, no-checkout clone is
        # bootstrap-only; `./sb install` rewrites remote.origin.fetch to
        # canonical, supplying the wildcard and the seed branch together.
        #
        # Keep the release at its fixed tag commit without detached-HEAD advice.
        git -C "$STATBUS_DIR" -c advice.detachedHead=false checkout --quiet --detach "${VERSION}^{commit}"
        echo "Checked out $VERSION (commit $(git -C "$STATBUS_DIR" rev-parse --short=8 HEAD))."
        mv "${HOME}/sb.tmp" "${STATBUS_DIR}/sb"
        cd "$STATBUS_DIR"
        echo "Installed program: $(./sb --version)"
        echo ""
    fi
fi

# On Kubernetes this workstation's checkout holds the site's settings, and
# ./sb install --k8s deploys the site from it and waits until the
# statbus-upgrader pod reports it installed (doc/kubernetes-install.md).
# Nothing below serves a server's own install: it ends here with ./sb's status.
if [ "$PLATFORM" = k8s ]; then
    if [ ! -d "$STATBUS_DIR/cli/internal/platform" ]; then
        echo "Error: $VERSION predates installing StatBus on Kubernetes from a workstation; install a newer version." >&2
        exit 1
    fi
    statbus_repo_lock_release
    trap - ERR
    set +e
    if (: </dev/tty) 2>/dev/null; then
        (exec </dev/tty; STATBUS_INSTALL_PROMPTS_TO_TTY=1 ./sb install --k8s ${SB_INSTALL_ARGS[@]+"${SB_INSTALL_ARGS[@]}"})
    else
        ./sb install --k8s ${SB_INSTALL_ARGS[@]+"${SB_INSTALL_ARGS[@]}"}
    fi
    exit $?
fi
# A platform said on a server (--server, or the answer) reaches ./sb as said;
# a version from before the platform flags has only the server.
if [ -n "$PLATFORM_FLAG" ] && [ -d "$STATBUS_DIR/cli/internal/platform" ]; then
    SB_INSTALL_ARGS+=("$PLATFORM_FLAG")
fi

# A provisioner may stage its own certificate before FRESH creates the checkout.
# This optional input merely places files at the documented Caddy bind mount;
# TLS_CERT_FILE/TLS_KEY_FILE still select the actual production Caddy path.
if [ "$HARNESS_CERT_FRESH" = 1 ]; then
    if [ -L "$STATBUS_DIR/caddy/data/custom-certs" ] ||
       [ -e "$STATBUS_DIR/caddy/data/custom-certs/domain.crt" ] ||
       [ -e "$STATBUS_DIR/caddy/data/custom-certs/domain.key" ]; then
        echo "Error: harness certificate destination already exists; refusing to overwrite" >&2
        exit 1
    fi
    install -d -m 0755 "$STATBUS_DIR/caddy/data/custom-certs"
    install -m 0644 "$STATBUS_HARNESS_CERT_STAGING/domain.crt" "$STATBUS_DIR/caddy/data/custom-certs/domain.crt"
    install -m 0600 "$STATBUS_HARNESS_CERT_STAGING/domain.key" "$STATBUS_DIR/caddy/data/custom-certs/domain.key"
fi

# Clear any stale terminal file from a prior failed run so the banner below
# only reflects invariants fired during THIS install, not ghosts from before.
rm -f "$STATBUS_DIR/tmp/install-terminal.txt" 2>/dev/null || true

# STATBUS-559: the program and checkout now carry the target release. ./sb
# install runs from here; if state detection refuses, the refusal must say what
# was already changed instead of claiming nothing was.
export STATBUS_INSTALL_PROGRAM_AND_CHECKOUT_SWAPPED=1

# Hand the exact held descriptor to the matching target binary. Pre-existing
# recovery/restart intent is carried verbatim only to capable target receivers.
statbus_repo_lock_prepare_handoff

# `curl | bash` uses stdin to carry this script, but the documented quick install
# is interactive. Reconnect the Go installer's stdin to the caller's controlling
# terminal when /dev/tty is actually openable. The `exec` runs in a subshell so
# this parent shell keeps reading the rest of its source from the curl pipe. In
# true unattended execution there is no controlling terminal, so leave stdin
# unchanged and let ./sb install print its precise pipe/unattended remedy.
tty_available=false
if (: </dev/tty) 2>/dev/null; then
    tty_available=true
fi

# The terminal filter is an aid, not a requirement: when this script installs
# an OLDER version (STATBUS_INSTALL_VERSION pinning a previous stable), the
# target tree may predate the filter — degrade to unfiltered output instead of
# dying in awk. (Observed: rc.08's script installing v2026.09.2, 2026-09-27.)
awk_filter='cat'
if [ -f "$STATBUS_DIR/ops/install-terminal-output.awk" ]; then
    awk_filter="$STATBUS_DIR/ops/install-terminal-output.awk"
fi

# Run the Go-side installer. Do NOT replace this parent shell — we need to handle non-zero
# exits and write a named-invariant banner + support bundle so operators
# have something actionable when they come back to "what happened".
set +e
trap - ERR
install_output="$STATBUS_DIR/tmp/install-last-run-output.txt"
mkdir -p "$STATBUS_DIR/tmp"
# Truncate once, then append: ./sb install appends its own diagnostics to this
# file (installDiagnostic, O_APPEND). A truncating tee keeps its own offset and
# overwrites them with later output.
: > "$install_output"
if [ "$tty_available" = true ]; then
    (exec </dev/tty; STATBUS_INSTALL_PROMPTS_TO_TTY=1 ./sb install ${SB_INSTALL_ARGS[@]+"${SB_INSTALL_ARGS[@]}"}) 2>&1 | (exec 9>&-; tee -a "$install_output") | (exec 9>&-; if [ "$awk_filter" = cat ]; then cat; else awk -f "$awk_filter"; fi)
    sb_rc=${PIPESTATUS[0]}
else
    ./sb install ${SB_INSTALL_ARGS[@]+"${SB_INSTALL_ARGS[@]}"} 2>&1 | (exec 9>&-; tee -a "$install_output") | (exec 9>&-; if [ "$awk_filter" = cat ]; then cat; else awk -f "$awk_filter"; fi)
    sb_rc=${PIPESTATUS[0]}
fi
trap 'rc=$?; echo "" >&2; echo "install.sh FAILED at line $LINENO: $BASH_COMMAND (exit $rc)" >&2' ERR
set -e
# Sentinel: we reached here, so every bash-level step above succeeded.
# If the script died before this line (git checkout, curl, mv, etc.) the
# ERR trap fired and printed the failing command. If sb_rc != 0 the
# failure was inside the Go binary — not a bash-level exit.

# Release only after ./sb install returns. The child reuses this hold rather than
# taking a competing flock, so there is no daemon-sized gap in the handoff.
statbus_repo_lock_release

if [ "$sb_rc" -eq 0 ]; then
    # This is public DNS guidance from validated configuration, not arbitrary log output.
    if [ -n "${STATBUS_ENV_CONFIG:-}" ]; then
        grep -E '^  [A-Za-z0-9.-]+ (is not confirmed in public DNS|appears in public DNS)' "$install_output" | tail -1 || true
    fi
    exit 0
fi

# Exit 78 (sysexits EX_CONFIG): ./sb refused during preflight, before the step
# table and before touching the database or services. The settings restore
# that precedes detection may already have written generated files and filled
# missing credentials when it refuses. Its stderr contains the remedy. This is
# not an invariant breach, so do not claim the system is unusable and do not
# generate a support bundle.
if [ "$sb_rc" -eq 78 ]; then
    # ERE-escape a literal value so it can be spliced into a `$`-anchored
    # grep pattern as itself, not as regex syntax. Used below to require an
    # EXACT match of $STATBUS_INSTALL_RERUN_COMMAND at end-of-line — a
    # prefix-only check on a fixed sentence lets arbitrary text ride after
    # that sentence across the install-log boundary (STATBUS-430 review).
    _statbus_ere_escape() {
        printf '%s' "$1" | sed -e 's/[][\.^$*+?(){}|]/\\&/g'
    }
    _statbus_rerun_ere=$(_statbus_ere_escape "$STATBUS_INSTALL_RERUN_COMMAND")

    # A classified cause (same allowlist as a failed step) is the most specific
    # remedy available: the settings restore before detection emits one.
    preflight_cause=$(grep -E '^INSTALL_CAUSE: The custom certificate settings are invalid\.$' "$install_output" | tail -1 | sed 's/^INSTALL_CAUSE: //' || true)
    preflight_fix=$(grep -E '^INSTALL_FIX: Run cd ~/statbus && \./sb cert install <full path to certificate> <full path to key> \(or a single PFX/PKCS#12 file\), then retry\.$' "$install_output" | tail -1 | sed 's/^INSTALL_FIX: //' || true)
    if grep -Fq 'stdin is not a terminal (running under a pipe?). Run interactively with a terminal on stdin, or provide STATBUS_ENV_CONFIG for unattended install.' "$install_output"; then
        echo 'stdin is not a terminal (running under a pipe?). Run interactively with a terminal on stdin, or provide STATBUS_ENV_CONFIG for unattended install.'
    elif [ -n "$preflight_cause" ]; then
        echo "Installation cannot start: $preflight_cause"
        if [ -n "$preflight_fix" ]; then echo "$preflight_fix"; fi
        echo "Then run: $STATBUS_INSTALL_RERUN_COMMAND"
        echo "Installation diagnostics: $install_output"
    elif grep -Eq "^Port [0-9]+ is in use by ([A-Za-z0-9_-]{1,64}|another program)\\. StatBus needs this port\\. Stop that program or move it to another port\\. (Docker service ownership could not be checked\\. )?Your answers are saved\\. Then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output"; then
        # Only these known, single-line operator remedies may cross the
        # install log boundary. Never print an arbitrary exception or
        # traceback. Every member is now FULL-LINE anchored (`^`...`$`),
        # including an exact match of the rerun command itself, so nothing
        # arbitrary can trail a real sentence across this boundary
        # (STATBUS-430 review: the prior prefix-only form let it through).
        grep -E "^Port [0-9]+ is in use by ([A-Za-z0-9_-]{1,64}|another program)\\. StatBus needs this port\\. Stop that program or move it to another port\\. (Docker service ownership could not be checked\\. )?Your answers are saved\\. Then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output" | tail -1
    elif grep -Eq "^Only [0-9]+ GB free on [A-Za-z0-9_./~+-]+\\. StatBus needs at least [0-9]+ GB to install\\. Free some space, then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output"; then
        grep -E "^Only [0-9]+ GB free on [A-Za-z0-9_./~+-]+\\. StatBus needs at least [0-9]+ GB to install\\. Free some space, then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output" | tail -1
    elif grep -Eq "^(Docker is not installed\\. StatBus needs Docker before it can install: run the server setup script as root, which installs it \\(https://github\\.com/statisticsnorway/statbus/blob/master/doc/setup-ubuntu-lts\\.md\\), then|Docker is installed but its service is not running\\. Start it with sudo systemctl enable --now docker, then|The user ([a-z_][a-z0-9_-]{0,31}|\\\$USER) may not use Docker \\(Docker said: [Pp]ermission denied( while trying to connect to the [Dd]ocker ([Aa][Pp][Ii]|[Dd]aemon socket) at unix:///[A-Za-z0-9_./-]+)?\\)\\. If getent group docker does not list ([a-z_][a-z0-9_-]{0,31}|\\\$USER), run sudo usermod -aG docker ([a-z_][a-z0-9_-]{0,31}|\\\$USER)\\. Then log out and log in again so id -nG lists docker, and) run the same install command again: ${_statbus_rerun_ere}\$" "$install_output"; then
        # STATBUS-487: the three Docker causes (absent, daemon stopped, user
        # not permitted on the socket), as diskpolicy.DockerAbsentRefusal /
        # DockerStoppedRefusal / DockerDeniedRefusal build them. FULL-LINE
        # anchored: fixed sentences, a charset-limited user name, the daemon's
        # own permission sentence reduced to a fixed shape, and an EXACT rerun
        # command at end-of-line. Placed BEFORE the disk-unmeasurable bucket so
        # a Docker cause can never be masked by it.
        grep -E "^(Docker is not installed\\. StatBus needs Docker before it can install: run the server setup script as root, which installs it \\(https://github\\.com/statisticsnorway/statbus/blob/master/doc/setup-ubuntu-lts\\.md\\), then|Docker is installed but its service is not running\\. Start it with sudo systemctl enable --now docker, then|The user ([a-z_][a-z0-9_-]{0,31}|\\\$USER) may not use Docker \\(Docker said: [Pp]ermission denied( while trying to connect to the [Dd]ocker ([Aa][Pp][Ii]|[Dd]aemon socket) at unix:///[A-Za-z0-9_./-]+)?\\)\\. If getent group docker does not list ([a-z_][a-z0-9_-]{0,31}|\\\$USER), run sudo usermod -aG docker ([a-z_][a-z0-9_-]{0,31}|\\\$USER)\\. Then log out and log in again so id -nG lists docker, and) run the same install command again: ${_statbus_rerun_ere}\$" "$install_output" | tail -1
    elif grep -Eq '^cannot check disk space at (Docker storage: Docker root unavailable|[A-Za-z0-9_./~+-]+: measurement unavailable)$' "$install_output"; then
        grep -E '^cannot check disk space at (Docker storage: Docker root unavailable|[A-Za-z0-9_./~+-]+: measurement unavailable)$' "$install_output" | tail -1
    elif grep -Eq "^a restart is still running(, or its services could not be restored)?\\. Wait for it to finish, then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output"; then
        grep -E "^a restart is still running(, or its services could not be restored)?\\. Wait for it to finish, then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output" | tail -1
    elif grep -Eq '^the install state could not be determined safely[.;] ' "$install_output"; then
        # STATBUS-430: a state-detection probe failed for a reason OTHER than
        # a proven database outage (e.g. a DB restart mid binary-swap catches
        # it as "the database system is shutting down"). This is caught
        # BEFORE detection classifies anything — it is not evidence the
        # SETTINGS are wrong, and it must never fall through to the generic
        # "Correct the settings" sentence below. It is not necessarily
        # transient either: the same refusal covers malformed flag JSON,
        # permission-denied reads and unexpected probe output, none of which
        # self-heals on rerun.
        #
        # STATBUS-559: this script already swapped the program and checked out
        # the target before calling ./sb install, so nothing-changed would be
        # false. Say what was changed; running services and the database were
        # left alone. The target version is not echoed from the log.
        #
        # We do NOT echo the raw log line here (unlike the bucket above):
        # its trailing support-bundle path is validated below with the same
        # case-pattern technique the generic fallback uses, so it is
        # constructed from trusted shell values, never printed verbatim from
        # the log.
        if [ "${STATBUS_INSTALL_PROGRAM_AND_CHECKOUT_SWAPPED:-}" = 1 ]; then
            echo "the install state could not be determined safely. The program and checkout are already at the target; the running services and the database were not changed. If the database keeps restarting, its own log names what to do: cd ~/statbus && docker compose logs db. Run the same install command again: $STATBUS_INSTALL_RERUN_COMMAND"
        else
            echo "the install state could not be determined safely; nothing was changed. If the database keeps restarting, its own log names what to do: cd ~/statbus && docker compose logs db. Run the same install command again: $STATBUS_INSTALL_RERUN_COMMAND"
        fi
        detect_bundle=$(grep -E '^the install state could not be determined safely[.;] ' "$install_output" | tail -1 | sed -E 's/^.*send this file to StatBus support: //' || true)
        case "$detect_bundle" in
            "$STATBUS_DIR"/support-bundle-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].txt|"$STATBUS_DIR"/tmp/install-last-run-output.txt)
                if [ -f "$detect_bundle" ]; then echo "If it stops again, send this file to StatBus support: $detect_bundle"; fi ;;
        esac
        echo "Installation diagnostics: $install_output"
    elif grep -Eq '^STATBUS_ENV_CONFIG: (extra key [A-Za-z0-9_]+|missing key [A-Z_]+ \(.*\)|missing value for [A-Z_]+ \(.*\)|duplicate key [A-Za-z0-9_]+|TLS_CERT_FILE and TLS_KEY_FILE must be given together \(a certificate needs both parts\))$' "$install_output"; then
        # Answer-file refusals: FULL-LINE anchored, so nothing arbitrary can
        # trail the fixed diagnostic across the log boundary (review round 2).
        # Key names are charset-restricted; prompts are our own fixed strings.
        grep -E '^STATBUS_ENV_CONFIG: (extra key [A-Za-z0-9_]+|missing key [A-Z_]+ \(.*\)|missing value for [A-Z_]+ \(.*\)|duplicate key [A-Za-z0-9_]+|TLS_CERT_FILE and TLS_KEY_FILE must be given together \(a certificate needs both parts\))$' "$install_output" | tail -1
    elif grep -Eq "^(No users file was found and this run cannot ask for the first administrator\\. Set STATBUS_USERS_FILE to your users file, or place it at [A-Za-z0-9_./~+ -]+|STATBUS_USERS_FILE [A-Za-z0-9_./~+ -]+ cannot be read\\. Check the path and its permissions|the users file [A-Za-z0-9_./~+ -]+ cannot be read\\. Check its permissions|the users file [A-Za-z0-9_./~+ -]+ cannot be used: (it lists no users|an entry is missing email, display_name or password)\\. Correct it|the users files [A-Za-z0-9_./~+ -]+ and [A-Za-z0-9_./~+ -]+ list different users\\. Keep one, or make them identical), then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output"; then
        # STATBUS-464 users-input refusals: fixed sentences, charset-limited
        # paths, and an EXACT rerun command at end-of-line.
        grep -E "^(No users file was found and this run cannot ask for the first administrator\\. Set STATBUS_USERS_FILE to your users file, or place it at [A-Za-z0-9_./~+ -]+|STATBUS_USERS_FILE [A-Za-z0-9_./~+ -]+ cannot be read\\. Check the path and its permissions|the users file [A-Za-z0-9_./~+ -]+ cannot be read\\. Check its permissions|the users file [A-Za-z0-9_./~+ -]+ cannot be used: (it lists no users|an entry is missing email, display_name or password)\\. Correct it|the users files [A-Za-z0-9_./~+ -]+ and [A-Za-z0-9_./~+ -]+ list different users\\. Keep one, or make them identical), then run the same install command again: ${_statbus_rerun_ere}\$" "$install_output" | tail -1
    else
        echo "Installation cannot start with the current settings. Correct the settings, then run: $STATBUS_INSTALL_RERUN_COMMAND"
        preflight_bundle=$(grep -F 'send this file to StatBus support: ' "$install_output" | tail -1 | sed -E 's/^.*send this file to StatBus support: //' || true)
        case "$preflight_bundle" in
            "$STATBUS_DIR"/support-bundle-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].txt)
                if [ -f "$preflight_bundle" ]; then echo "Support bundle: $preflight_bundle"; fi ;;
        esac
        echo "Installation diagnostics: $install_output"
    fi
    exit "$sb_rc"
fi

# Exit 75 (sysexits EX_TEMPFAIL): the upgrade attempt failed BUT rollback
# succeeded. System is back at the previous known-good version, services
# are up, maintenance is off. This is Category 2 of the recovery trifecta
# (rc.67) — distinct from a catastrophic ABORT. Print a banner that says
# so, and exit 0 (clean rollback IS a successful outcome of the failure
# path). The progress log printed above already carries the failure
# narrative; this banner just summarises it for an operator skimming the
# scrollback.
if [ "$sb_rc" -eq 75 ]; then
    echo ""
    echo "==============================================================================="
    echo "UPGRADE FAILED — system rolled back to previous version"
    echo "==============================================================================="
    echo ""
    echo "The upgrade attempt did not succeed, but rollback restored the prior"
    echo "version cleanly. Services are running; the maintenance banner is off."
    echo ""
    echo "After addressing the root cause, run:"
    echo "    $STATBUS_INSTALL_RERUN_COMMAND"
    echo "==============================================================================="
    exit 0
fi

# Anything else is a real installer failure. Gather diagnostics silently, then
# give the operator one plain retry command and the support file to send if the
# same step fails again.

# 1. Named failure detail, when a guard site recorded one.
terminal_file="$STATBUS_DIR/tmp/install-terminal.txt"
failed_step=$(grep -E '^\[[0-9]+/[0-9]+\] .+ +FAILED: ' "$install_output" | tail -1 || true)
if [ -n "$failed_step" ]; then
    # Every cause/fix sentence cli/cmd/install_failure_cause.go can emit must
    # be listed here, or the operator gets the generic step line instead (the
    # database-route cause was missing: rc.08 and rc.10
    # 5-install-database-route-interrupted).
    # The following grep ERE is checked against every Go cause and fix sentence.
    # INSTALL_CAUSE_ALLOWLIST: exact classified operator grammar follows.
    failure_detail=$(grep -E '^INSTALL_CAUSE: (Port [0-9]+ is in use by ([A-Za-z0-9_-]{1,64}|another program)\. StatBus needs this port\. Stop that program or move it to another port\.|The database route at (127\.0\.0\.1|localhost|\[::1\]):[0-9]{2,5} is unavailable; the web entry point provides this route\.|The disk ran out of free space\.|Docker is not running\.|The installer cannot access Docker\.|A required image could not be downloaded\.|The database did not become reachable after it started\.|The database rejected its password\.|The user service manager is unavailable\.|The source update could not be fetched\.|The release signature could not be verified\.|The approved release signer did not reach the settings the update service reads\.|The certificate password was not accepted\.|The custom certificate settings are invalid\.|The [A-Za-z +]+ step could not finish; the details are in the support file\.)$' "$install_output" | tail -1 | sed 's/^INSTALL_CAUSE: //' || true)
    failure_fix=$(grep -E '^INSTALL_FIX: (Start or repair the web entry point, then retry the install\.|Free space on the installation disk and Docker storage, then retry\.|Start Docker and then retry\.|Give this user access to the Docker socket, then retry\.|Check registry access, DNS and image credentials, then retry\.|Check Docker and database service health, then retry\.|Check the saved database credentials and synchronize them with the running database, then retry\.|Enable linger for the installation user and start its systemd user manager, then retry\.|Check network access and Git repository permissions, then retry\.|Verify the release signer and approve a trusted signer before retrying\.|Run cd ~/statbus && \./sb config generate, then retry\.|Run the same install command again and type the PFX password when asked\.|Run cd ~/statbus && \./sb cert install <full path to certificate> <full path to key> \(or a single PFX/PKCS#12 file\), then retry\.)$' "$install_output" | tail -1 | sed 's/^INSTALL_FIX: //' || true)
    if [ -z "$failure_detail" ]; then
        failure_detail=$(printf '%s\n' "$failed_step" | sed -E 's/^\[([0-9]+\/[0-9]+)\] ([^ ]([^ ]| +[^ ])*) +FAILED: .*/step \1 (\2) failed: this part of installation could not finish/')
    fi
    if printf '%s\n' "$failure_detail" | grep -Eiq 'INVARIANT|state:|step-table|pgx|\(target=|[A-Z][A-Z0-9]*_[A-Z_]{3,}'; then
        failure_detail="an installation step could not finish"
    fi
    # Match the step by NAME, never by number: the step table changes length
    # and order (STATBUS-468 moved Trusted signers from 16/17 to 7/18, and the
    # hard-coded "[16/17]" then never matched). A Trusted signers failure is a
    # decline only when the operator actually declined; a signer that did not
    # reach the generated settings fails the same step with its own cause.
    if printf '%s\n' "$failed_step" | grep -Eq '^\[[0-9]+/[0-9]+\] Trusted signers +FAILED: ' \
        && grep -Fq 'Approval declined. The installer will stop before changing signer settings.' "$install_output"; then
        failed_step_position=$(printf '%s\n' "$failed_step" | sed -E 's/^\[([0-9]+\/[0-9]+)\].*/\1/')
        failure_detail="step $failed_step_position (Trusted signers) failed: release signer approval was declined"
    fi
else
    # A named upgrade refusal (cli/cmd/install_refusal.go) stops before any
    # step runs, typically inside crash recovery or a restore re-attempt, and
    # prints a fixed cause/fix pair. rc.16's severed-proxy and restore-broke
    # arcs (run 36468921894) showed only the generic line here.
    # The following grep ERE is checked against every Go refusal sentence.
    # INSTALL_REFUSAL_ALLOWLIST: exact refusal operator grammar follows.
    failure_detail=$(grep -E '^INSTALL_CAUSE: (The database connection route is missing: the web server \(proxy\) container was removed while an upgrade was interrupted, and recovery does not recreate it automatically\.|The program files of the previous version cannot be found, so the database restore was refused before anything changed\.|The automatic update service is still running, so the database restore was not attempted\.|The images for the scheduled upgrade are still being published\.|The images for the scheduled upgrade failed to publish\.|Another process already started the scheduled upgrade\.|The automatic update service is starting the scheduled upgrade itself\.|The database cannot be reached, and starting the existing database and web server did not restore the connection\.|The paused upgrade could not be released for a new attempt because the database could not be updated\.|The database restore could not be completed; the system is still degraded\.|The site does not answer with a trusted certificate: the certificate'"'"'s issuer is not in this server'"'"'s trusted authorities\.|The site'"'"'s certificate is expired or not yet valid\.|The site'"'"'s certificate does not cover the site name\.|The site answered with an error page instead of StatBus\.|The site did not answer on this server\.)$' "$install_output" | tail -1 | sed 's/^INSTALL_CAUSE: //' || true)
    failure_fix=$(grep -E '^INSTALL_FIX: (Recreate the web server deliberately: in the StatBus installation directory run docker compose up -d proxy, then retry\.|Keep this box as it is and contact StatBus support with your IT staff\.|Wait for the automatic update service to stop, then retry\.|Wait a few minutes, then retry\.|Register the release again or choose a later release, then retry\.|Wait for it to finish, then retry\.|Check Docker and database service health, then retry\.|Install the full certificate chain with cd ~/statbus && \./sb cert install <file>, or add the issuing authority to this server'"'"'s trusted authorities, then retry\.|Install a current certificate for this name with cd ~/statbus && \./sb cert install <file>, then retry\.|Check that no other web server answers for this name on this server, then retry\.|Check that ports 80 and 443 on this server are free for StatBus, then retry\.)$' "$install_output" | tail -1 | sed 's/^INSTALL_FIX: //' || true)
    if [ -z "$failure_detail" ]; then
        failure_fix=""
        if [ -s "$terminal_file" ]; then
            failure_detail="the installation could not finish its final checks"
        else
            failure_detail="the installer could not finish"
        fi
    fi
fi

# A restore re-attempt that failed again, or one refused because the previous
# version's files are gone, leaves the box degraded on purpose: the operator
# must keep the box as-is and contact support. The closing instruction below
# must not contradict that with "run it again" (review2-state-lines finding 3).
keep_box=0
if grep -Fxq '  The database restore could not be completed; the system is still degraded.' "$install_output"; then
    keep_box=1
    failure_detail="the database restore could not be completed; the system is still degraded"
fi
if [ "${failure_fix:-}" = "Keep this box as it is and contact StatBus support with your IT staff." ]; then
    keep_box=1
fi

# 2. Support bundle, gathered without printing internal diagnostics.
bundle_path=""
if bundle_path=$(./sb support gather --trigger=install 2>/tmp/sb-support-gather.err); then
    :
fi

# 3. Admin-UI state (best-effort — ./sb support write-admin-ui-row exits 0
#    when the DB is unreachable; we ignore the exit code either way).
./sb support write-admin-ui-row \
    --message "$failure_detail" \
    --bundle-path "${bundle_path:-}" \
    >/dev/null 2>&1 || true

# 4. Operator-facing instruction.
if [ "$keep_box" = 1 ]; then
    echo ""
    echo "The installation stopped before it could finish."
    echo "Cause: $failure_detail"
    echo "Keep this box as it is and contact StatBus support with your IT staff."
    if [ -n "$bundle_path" ]; then
        echo "Send this file to StatBus support: $bundle_path"
    else
        echo "Installation diagnostics: $install_output"
    fi
    echo "==============================================================================="
    exit "$sb_rc"
fi
echo ""
echo "The installation stopped before it could finish."
echo "Cause: $failure_detail"
if [ -n "${failure_fix:-}" ]; then echo "Outside fix: $failure_fix"; fi
echo "Then run the same install command again:"
echo "    $STATBUS_INSTALL_RERUN_COMMAND"
if [ -n "$bundle_path" ]; then
    echo "If it stops at the same place again, send this file to StatBus support: $bundle_path"
else
    echo "Installation diagnostics: $install_output"
fi
echo "==============================================================================="

exit "$sb_rc"
exit
}
