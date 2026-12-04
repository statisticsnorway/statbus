package supervisor

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
)

// The control socket carries systemctl commands from the systemctl program
// of the image to the supervisor, as systemctl reaches the user manager over
// its private bus socket. One request per connection: the arguments in, the
// output and exit status back.

type controlRequest struct {
	Args []string `json:"args"`
}

type controlReply struct {
	Stdout string `json:"stdout"`
	Stderr string `json:"stderr"`
	Exit   int    `json:"exit"`
}

// ServeControl answers systemctl commands on the unix socket at path until
// the listener is closed.
func ServeControl(path string, m *Manager) (net.Listener, error) {
	_ = os.Remove(path)
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	// Only the pod's user reaches it (the pod runs as that one user).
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
	defer c.Close()
	var req controlRequest
	if err := json.NewDecoder(c).Decode(&req); err != nil {
		_ = json.NewEncoder(c).Encode(controlReply{Stderr: fmt.Sprintf("systemctl: bad request: %v\n", err), Exit: 1})
		return
	}
	var out, errb bytes.Buffer
	code := m.Systemctl(req.Args, &out, &errb)
	_ = json.NewEncoder(c).Encode(controlReply{Stdout: out.String(), Stderr: errb.String(), Exit: code})
}

// SystemctlClient is the systemctl program: it sends args to the
// supervisor at path and prints its answer. With no supervisor listening it
// answers as systemctl does where no user manager runs.
func SystemctlClient(path string, args []string, stdout, stderr io.Writer) int {
	c, err := net.Dial("unix", path)
	if err != nil {
		fmt.Fprintf(stderr, "Failed to connect to bus: No such file or directory (the statbus-upgrader supervisor at %s: %v)\n", path, err)
		return 1
	}
	defer c.Close()
	if err := json.NewEncoder(c).Encode(controlRequest{Args: args}); err != nil {
		fmt.Fprintf(stderr, "Failed to send to the statbus-upgrader supervisor: %v\n", err)
		return 1
	}
	var rep controlReply
	if err := json.NewDecoder(c).Decode(&rep); err != nil {
		fmt.Fprintf(stderr, "Failed to read the statbus-upgrader supervisor's answer: %v\n", err)
		return 1
	}
	_, _ = io.WriteString(stdout, rep.Stdout)
	_, _ = io.WriteString(stderr, rep.Stderr)
	return rep.Exit
}
