# Sourced by ops/k8s-box.sh (and test/k8s/tunnel-ports-test.sh): frees a
# box's local tunnel ports from that box's own leftover ssh.
#
#   free_box_ports KNOWN_HOSTS PORT...
#
# Why: each box's tunnel is an ssh whose command line names the box's own
# known_hosts file (tmp/statbus-k8s-<box>/known_hosts). A leftover one of
# those (a dropped tunnel, an earlier run) holds the box's ports and is
# killed. An ssh naming another known_hosts is another box's live tunnel:
# killing it cut that box's kubectl over to whatever bound the port next
# (h1dzn7: a gate site-up's calls reached another box mid-run), so the
# port is refused, naming who holds it. Anything other than ssh is reported,
# never killed.
free_box_ports() {
    local own=$1 port pid args
    shift
    for port in "$@"; do
        pid=$(lsof -nP -t -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | head -1 || true)
        [ -n "$pid" ] || continue
        args=$(ps -o args= -p "$pid")
        case "$(ps -o comm= -p "$pid")" in
        ssh* | */ssh)
            case "$args" in
            *"UserKnownHostsFile=$own "*)
                kill "$pid" 2>/dev/null || true
                ;;
            *)
                echo "Port $port is held by another box's tunnel (pid $pid: $args); give this box other ports or stop that tunnel first." >&2
                return 1
                ;;
            esac
            ;;
        *)
            echo "Port $port is used by $(ps -o comm= -p "$pid") (pid $pid), not by an ssh tunnel; set it free first." >&2
            return 1
            ;;
        esac
    done
}
