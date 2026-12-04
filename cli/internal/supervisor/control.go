package supervisor

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"syscall"
)

// The control socket carries sb's UpgraderManager operations to the
// supervisor: one JSON request per connection, one reply. Only the pod's
// user reaches it (mode 0600; the pod runs as that one user).

// Operations on the control socket.
const (
	OpStart       = "start"
	OpStop        = "stop"
	OpKill        = "kill"
	OpResetFailed = "reset-failed"
	OpHold        = "hold"
	OpRelease     = "release"
	OpEnable      = "enable"
	OpDisable     = "disable"
	OpReload      = "reload"
	OpState       = "state"
	OpJournal     = "journal"
)

// Request is one operation on a unit (Reload takes none).
type Request struct {
	Op      string `json:"op"`
	Unit    string `json:"unit,omitempty"`
	NoBlock bool   `json:"no_block,omitempty"`
	Signal  int    `json:"signal,omitempty"`
	Lines   int    `json:"lines,omitempty"`
}

// Reply is the outcome: Error empty on success; State for OpState, Lines for
// OpJournal.
type Reply struct {
	Error    string   `json:"error,omitempty"`
	NotFound bool     `json:"not_found,omitempty"`
	State    *State   `json:"state,omitempty"`
	Lines    []string `json:"lines,omitempty"`
}

// ServeControl answers operations on the unix socket at path until the
// listener is closed.
func ServeControl(path string, m *Manager) (net.Listener, error) {
	_ = os.Remove(path)
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	_ = os.Chmod(path, 0o600)
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go serveOne(c, m)
		}
	}()
	return l, nil
}

func serveOne(c net.Conn, m *Manager) {
	defer func() { _ = c.Close() }()
	var req Request
	if err := json.NewDecoder(c).Decode(&req); err != nil {
		_ = json.NewEncoder(c).Encode(Reply{Error: fmt.Sprintf("bad request: %v", err)})
		return
	}
	_ = json.NewEncoder(c).Encode(m.Do(req))
}

// Do performs one request.
func (m *Manager) Do(req Request) Reply {
	var (
		rep Reply
		err error
	)
	switch req.Op {
	case OpStart:
		err = m.Start(req.Unit, req.NoBlock)
	case OpStop:
		err = m.Stop(req.Unit, req.NoBlock)
	case OpKill:
		err = m.Kill(req.Unit, syscall.Signal(req.Signal))
	case OpResetFailed:
		err = m.ResetFailed(req.Unit)
	case OpHold, OpRelease:
		err = m.Hold(req.Unit, req.Op == OpHold)
	case OpEnable:
		err = m.Enable(req.Unit)
	case OpDisable:
		err = m.Disable(req.Unit)
	case OpReload:
		err = m.Reload()
	case OpState:
		var st State
		st, err = m.State(req.Unit)
		rep.State = &st
	case OpJournal:
		rep.Lines, err = m.JournalTail(req.Unit, req.Lines)
	default:
		err = fmt.Errorf("unknown operation %q", req.Op)
	}
	if err != nil {
		rep.Error = err.Error()
		rep.NotFound = errors.Is(err, ErrNotFound)
	}
	return rep
}

// Client sends operations to the supervisor listening at Path.
type Client struct {
	Path string
}

// Do sends req and returns the reply; a refused operation is an error
// (wrapping ErrNotFound for a unit with no file).
func (c Client) Do(req Request) (Reply, error) {
	conn, err := net.Dial("unix", c.Path)
	if err != nil {
		return Reply{}, fmt.Errorf("reach the statbus-upgrader supervisor at %s: %w", c.Path, err)
	}
	defer func() { _ = conn.Close() }()
	if err := json.NewEncoder(conn).Encode(req); err != nil {
		return Reply{}, fmt.Errorf("send %s to the statbus-upgrader supervisor: %w", req.Op, err)
	}
	var rep Reply
	if err := json.NewDecoder(conn).Decode(&rep); err != nil {
		return Reply{}, fmt.Errorf("read the statbus-upgrader supervisor's answer to %s: %w", req.Op, err)
	}
	if rep.Error != "" {
		if rep.NotFound {
			return rep, fmt.Errorf("%s: %w", rep.Error, ErrNotFound)
		}
		return rep, errors.New(rep.Error)
	}
	return rep, nil
}
