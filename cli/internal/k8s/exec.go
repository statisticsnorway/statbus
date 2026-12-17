package k8s

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
)

// execProtocol is the API server's exec stream protocol over WebSocket
// (Kubernetes 1.30+). Each message is a channel byte and its data: 0 stdin,
// 1 stdout, 2 stderr, 3 the exit status (a metav1.Status); the client ends
// stdin with the two bytes {255, 0}, which only v5 has. psql reads its SQL
// from stdin until that end.
const execProtocol = "v5.channel.k8s.io"

const (
	chanStdin  = 0
	chanStdout = 1
	chanStderr = 2
	chanStatus = 3
	chanClose  = 255
)

// Exec runs command in a container of pod, with stdin, and returns what it
// wrote to stdout. A command that exits non-zero, or that the API server
// cannot start, is an error carrying its stderr. The command line holds
// only what the caller puts there; secrets belong on stdin.
func (k *Kube) Exec(ctx context.Context, namespace, pod, container string, command []string, stdin string) (string, error) {
	q := url.Values{}
	q.Set("container", container)
	q.Set("stdin", "true")
	q.Set("stdout", "true")
	q.Set("stderr", "true")
	for _, c := range command {
		q.Add("command", c)
	}
	path := fmt.Sprintf("/api/v1/namespaces/%s/pods/%s/exec?%s", namespace, pod, q.Encode())
	conn, err := k.dialWebSocket(ctx, path, execProtocol)
	if err != nil {
		return "", err
	}
	defer func() { _ = conn.Close() }()
	if ctx.Done() != nil {
		stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
		defer stop()
	}
	if stdin != "" {
		if err := conn.writeBinary(append([]byte{chanStdin}, stdin...)); err != nil {
			return "", fmt.Errorf("exec %s/%s: send stdin: %w", pod, container, err)
		}
	}
	if err := conn.writeBinary([]byte{chanClose, chanStdin}); err != nil {
		return "", fmt.Errorf("exec %s/%s: close stdin: %w", pod, container, err)
	}
	var stdout, stderr, status bytes.Buffer
	for {
		msg, err := conn.readMessage()
		if err == io.EOF {
			break
		}
		if err != nil {
			if ctx.Err() != nil {
				return "", fmt.Errorf("exec %s/%s: %w", pod, container, ctx.Err())
			}
			return "", fmt.Errorf("exec %s/%s: read: %w", pod, container, err)
		}
		if len(msg) == 0 {
			continue
		}
		switch msg[0] {
		case chanStdout:
			stdout.Write(msg[1:])
		case chanStderr:
			stderr.Write(msg[1:])
		case chanStatus:
			status.Write(msg[1:])
		}
	}
	if status.Len() == 0 {
		return "", fmt.Errorf("exec %s/%s: the stream ended without an exit status (%s)", pod, container, strings.TrimSpace(stderr.String()))
	}
	var st struct {
		Status  string `json:"status"`
		Message string `json:"message"`
	}
	if err := json.Unmarshal(status.Bytes(), &st); err != nil {
		return "", fmt.Errorf("exec %s/%s: exit status %q: %w", pod, container, status.String(), err)
	}
	if st.Status != "Success" {
		return "", fmt.Errorf("exec %s/%s: %s (%s)", pod, container, st.Message, strings.TrimSpace(stderr.String()))
	}
	return stdout.String(), nil
}

// wsConn is one client WebSocket (RFC 6455) on an upgraded HTTP/1.1
// connection: binary messages out, masked as a client must; messages in,
// reassembled from fragments, with pings answered.
type wsConn struct {
	rw io.ReadWriteCloser
	r  *bufio.Reader
}

const wsGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

// dialWebSocket upgrades a GET of path to a WebSocket speaking protocol.
// The client's own timeout would end the stream mid-command, so the upgraded
// request is bounded by ctx alone.
func (k *Kube) dialWebSocket(ctx context.Context, path, protocol string) (*wsConn, error) {
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	key := base64.StdEncoding.EncodeToString(nonce)
	req, err := http.NewRequestWithContext(ctx, "GET", k.base+path, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+k.token)
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", key)
	req.Header.Set("Sec-WebSocket-Protocol", protocol)
	client := *k.http
	client.Timeout = 0
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		data, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		return nil, &APIError{Status: resp.StatusCode, Method: "GET", Path: path, Body: strings.TrimSpace(string(data))}
	}
	rw, ok := resp.Body.(io.ReadWriteCloser)
	if !ok {
		_ = resp.Body.Close()
		return nil, fmt.Errorf("GET %s: the upgraded connection is not writable", path)
	}
	sum := sha1.Sum([]byte(key + wsGUID))
	if resp.Header.Get("Sec-WebSocket-Accept") != base64.StdEncoding.EncodeToString(sum[:]) {
		_ = rw.Close()
		return nil, fmt.Errorf("GET %s: the server's WebSocket accept key does not match", path)
	}
	if got := resp.Header.Get("Sec-WebSocket-Protocol"); got != protocol {
		_ = rw.Close()
		return nil, fmt.Errorf("GET %s: the API server chose stream protocol %q, want %s (Kubernetes 1.30 or later)", path, got, protocol)
	}
	return &wsConn{rw: rw, r: bufio.NewReader(rw)}, nil
}

func (c *wsConn) Close() error { return c.rw.Close() }

// writeFrame sends one whole frame with the client's masking.
func (c *wsConn) writeFrame(opcode byte, payload []byte) error {
	var hdr []byte
	hdr = append(hdr, 0x80|opcode)
	switch n := len(payload); {
	case n < 126:
		hdr = append(hdr, 0x80|byte(n))
	case n <= 0xFFFF:
		hdr = append(hdr, 0x80|126, byte(n>>8), byte(n))
	default:
		hdr = append(hdr, 0x80|127)
		hdr = binary.BigEndian.AppendUint64(hdr, uint64(n))
	}
	mask := make([]byte, 4)
	if _, err := rand.Read(mask); err != nil {
		return err
	}
	hdr = append(hdr, mask...)
	masked := make([]byte, len(payload))
	for i, b := range payload {
		masked[i] = b ^ mask[i%4]
	}
	_, err := c.rw.Write(append(hdr, masked...))
	return err
}

func (c *wsConn) writeBinary(payload []byte) error { return c.writeFrame(0x2, payload) }

// readMessage returns the next data message, io.EOF when the server closed
// the stream.
func (c *wsConn) readMessage() ([]byte, error) {
	var msg []byte
	for {
		var h [2]byte
		if _, err := io.ReadFull(c.r, h[:]); err != nil {
			if err == io.ErrUnexpectedEOF {
				return nil, io.EOF
			}
			return nil, err
		}
		fin, opcode := h[0]&0x80 != 0, h[0]&0x0F
		n := uint64(h[1] & 0x7F)
		switch n {
		case 126:
			var b [2]byte
			if _, err := io.ReadFull(c.r, b[:]); err != nil {
				return nil, err
			}
			n = uint64(binary.BigEndian.Uint16(b[:]))
		case 127:
			var b [8]byte
			if _, err := io.ReadFull(c.r, b[:]); err != nil {
				return nil, err
			}
			n = binary.BigEndian.Uint64(b[:])
		}
		var mask []byte
		if h[1]&0x80 != 0 {
			mask = make([]byte, 4)
			if _, err := io.ReadFull(c.r, mask); err != nil {
				return nil, err
			}
		}
		if n > 64<<20 {
			return nil, fmt.Errorf("a WebSocket frame of %d bytes", n)
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(c.r, payload); err != nil {
			return nil, err
		}
		for i := range payload {
			if mask != nil {
				payload[i] ^= mask[i%4]
			}
		}
		switch opcode {
		case 0x8: // close
			return nil, io.EOF
		case 0x9: // ping
			if err := c.writeFrame(0xA, payload); err != nil {
				return nil, err
			}
			continue
		case 0xA: // pong
			continue
		}
		msg = append(msg, payload...)
		if fin {
			return msg, nil
		}
	}
}
