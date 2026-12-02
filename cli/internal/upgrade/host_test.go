package upgrade

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
)

type recordingHost struct{ calls []string }

func (h *recordingHost) TakeNotify()             { h.calls = append(h.calls, "take") }
func (h *recordingHost) Notify(state string)     { h.calls = append(h.calls, "notify "+state) }
func (h *recordingHost) AnnounceFloor()          { h.calls = append(h.calls, "announce") }
func (h *recordingHost) AnnounceFloorIfChanged() { h.calls = append(h.calls, "announce-if-changed") }
func (h *recordingHost) StampFloor(context.Context, *pgx.Conn, time.Duration) {
	h.calls = append(h.calls, "stamp")
}

// A Service with no host runs on a server: its supervisor messages reach
// systemd's notify socket as before Host existed; a Service given a host
// sends them there instead.
func TestServiceHostDefaultsToServerAndRoutesNotify(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "host")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()
	socketPath := filepath.Join(dir, "n.sock")
	conn, err := net.ListenUnixgram("unixgram", &net.UnixAddr{Name: socketPath, Net: "unixgram"})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = conn.Close() }()
	t.Setenv("NOTIFY_SOCKET", socketPath)
	t.Cleanup(func() { notifySocket = "" })

	d := &Service{projDir: dir}
	if _, ok := d.host().(serverHost); !ok {
		t.Fatalf("default host = %T, want serverHost", d.host())
	}
	d.host().TakeNotify()
	d.host().Notify("READY=1")
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 64)
	n, _, err := conn.ReadFromUnix(buf)
	if err != nil || string(buf[:n]) != "READY=1" {
		t.Fatalf("socket got %q (%v), want READY=1", buf[:n], err)
	}

	h := &recordingHost{}
	d.UseHost(h)
	d.host().Notify("WATCHDOG=1")
	d.host().AnnounceFloorIfChanged()
	if len(h.calls) != 2 || h.calls[0] != "notify WATCHDOG=1" || h.calls[1] != "announce-if-changed" {
		t.Fatalf("host calls = %v", h.calls)
	}
}
