package k8s

import (
	"bufio"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/dbroles"
)

// fakeExecAPI is the API server's exec endpoint over WebSocket
// (v5.channel.k8s.io): it records the request, reads stdin until the client
// closes it ({255, 0}), then answers as handle decides, in channel
// messages, and a Status on channel 3.
type fakeExecAPI struct {
	path    string
	command []string
	stdin   string
	handle  func(stdin string) (stdout, stderr, status string)
}

func (f *fakeExecAPI) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.path = r.URL.Path
	f.command = r.URL.Query()["command"]
	if r.Header.Get("Sec-WebSocket-Protocol") != execProtocol || r.Header.Get("Upgrade") != "websocket" {
		http.Error(w, "upgrade required", http.StatusBadRequest)
		return
	}
	sum := sha1.Sum([]byte(r.Header.Get("Sec-WebSocket-Key") + wsGUID))
	conn, rw, err := w.(http.Hijacker).Hijack()
	if err != nil {
		return
	}
	defer func() { _ = conn.Close() }()
	_, _ = rw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
		"Sec-WebSocket-Accept: " + base64.StdEncoding.EncodeToString(sum[:]) + "\r\n" +
		"Sec-WebSocket-Protocol: " + execProtocol + "\r\n\r\n")
	// The API server opens each stream with an empty message.
	for _, ch := range []byte{chanStdout, chanStderr, chanStatus} {
		serverFrame(rw.Writer, 0x2, []byte{ch})
	}
	_ = rw.Flush()
	var stdin strings.Builder
	for {
		msg, err := readClientFrame(rw.Reader)
		if err != nil {
			return
		}
		if len(msg) == 2 && msg[0] == chanClose && msg[1] == chanStdin {
			break
		}
		if len(msg) > 0 && msg[0] == chanStdin {
			stdin.Write(msg[1:])
		}
	}
	f.stdin = stdin.String()
	out, errOut, status := f.handle(f.stdin)
	serverFrame(rw.Writer, 0x9, []byte("ping")) // the client answers and reads on
	serverFrame(rw.Writer, 0x2, append([]byte{chanStdout}, out...))
	if errOut != "" {
		serverFrame(rw.Writer, 0x2, append([]byte{chanStderr}, errOut...))
	}
	serverFrame(rw.Writer, 0x2, append([]byte{chanStatus}, status...))
	serverFrame(rw.Writer, 0x8, nil)
	_ = rw.Flush()
}

// serverFrame writes one unmasked frame, as a server sends.
func serverFrame(w io.Writer, opcode byte, payload []byte) {
	hdr := []byte{0x80 | opcode}
	switch n := len(payload); {
	case n < 126:
		hdr = append(hdr, byte(n))
	case n <= 0xFFFF:
		hdr = append(hdr, 126, byte(n>>8), byte(n))
	default:
		hdr = append(hdr, 127)
		hdr = binary.BigEndian.AppendUint64(hdr, uint64(n))
	}
	_, _ = w.Write(append(hdr, payload...))
}

// readClientFrame reads one frame a client sent, which must be masked.
func readClientFrame(r *bufio.Reader) ([]byte, error) {
	var h [2]byte
	if _, err := io.ReadFull(r, h[:2]); err != nil {
		return nil, err
	}
	if h[1]&0x80 == 0 {
		return nil, io.ErrUnexpectedEOF // an unmasked client frame is a protocol error
	}
	n := uint64(h[1] & 0x7F)
	switch n {
	case 126:
		var b [2]byte
		_, _ = io.ReadFull(r, b[:])
		n = uint64(binary.BigEndian.Uint16(b[:]))
	case 127:
		var b [8]byte
		_, _ = io.ReadFull(r, b[:])
		n = binary.BigEndian.Uint64(b[:])
	}
	mask := make([]byte, 4)
	if _, err := io.ReadFull(r, mask); err != nil {
		return nil, err
	}
	p := make([]byte, n)
	if _, err := io.ReadFull(r, p); err != nil {
		return nil, err
	}
	for i := range p {
		p[i] ^= mask[i%4]
	}
	if h[0]&0x0F == 0xA { // the pong to the server's ping
		return readClientFrame(r)
	}
	return p, nil
}

// The pod's role-password sync runs psql as the admin in the db container
// of db-0, the SQL on stdin and never on the command line, and reads what
// psql printed: the server's `docker compose exec db` through the API.
func TestGitRuntimeAdminPsqlExecsInDBPod(t *testing.T) {
	// Larger than one 16-bit frame, as many roles' SQL could be.
	sql := "SELECT 1; -- " + strings.Repeat("x", 70000)
	f := &fakeExecAPI{handle: func(stdin string) (string, string, string) {
		return "postgres|SCRAM-SHA-256$4096:abc\n", "", `{"metadata":{},"status":"Success"}`
	}}
	srv := httptest.NewServer(f)
	defer srv.Close()
	g := &GitRuntime{Upgrade: &Upgrade{Kube: NewKube(srv.URL, "token", srv.Client()), Namespace: "statbus"}}
	target := dbroles.Target{AdminUser: "postgres", AdminDB: "postgres"}

	out, err := g.AdminPsql()(context.Background(), target, sql)
	if err != nil {
		t.Fatalf("AdminPsql: %v", err)
	}
	if out != "postgres|SCRAM-SHA-256$4096:abc\n" {
		t.Fatalf("stdout %q", out)
	}
	if f.path != "/api/v1/namespaces/statbus/pods/db-0/exec" {
		t.Fatalf("exec path %q, want db-0's", f.path)
	}
	if !reflect.DeepEqual(f.command, dbroles.PsqlCommand(target)) {
		t.Fatalf("command %q, want %q", f.command, dbroles.PsqlCommand(target))
	}
	if f.stdin != sql {
		t.Fatalf("psql read %d bytes on stdin, want the %d-byte SQL", len(f.stdin), len(sql))
	}
}

// A psql that exits non-zero fails the runner with psql's stderr, so the
// sync reports why it could not compare.
func TestGitRuntimeAdminPsqlFailsWithStderr(t *testing.T) {
	f := &fakeExecAPI{handle: func(string) (string, string, string) {
		return "", `psql: error: FATAL:  role "postgres" does not exist`,
			`{"metadata":{},"status":"Failure","message":"command terminated with non-zero exit code: error executing command [psql], exit code 2","reason":"NonZeroExitCode"}`
	}}
	srv := httptest.NewServer(f)
	defer srv.Close()
	g := &GitRuntime{Upgrade: &Upgrade{Kube: NewKube(srv.URL, "token", srv.Client()), Namespace: "statbus"}}

	_, err := g.AdminPsql()(context.Background(), dbroles.Target{AdminUser: "postgres", AdminDB: "postgres"}, "SELECT 1")
	if err == nil || !strings.Contains(err.Error(), "exit code 2") || !strings.Contains(err.Error(), `role "postgres" does not exist`) {
		t.Fatalf("error %v, want the exit status and psql's stderr", err)
	}
}

// An API server that refuses the exec (no pods/exec grant) is an error
// naming the reply.
func TestKubeExecRefused(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, `pods "db-0" is forbidden`, http.StatusForbidden)
	}))
	defer srv.Close()
	k := NewKube(srv.URL, "token", srv.Client())
	_, err := k.Exec(context.Background(), "statbus", "db-0", "db", []string{"psql"}, "SELECT 1")
	var apiErr *APIError
	if err == nil || !errors.As(err, &apiErr) || apiErr.Status != http.StatusForbidden {
		t.Fatalf("error %v, want HTTP 403", err)
	}
}
