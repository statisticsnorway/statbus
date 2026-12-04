package supervisor

import (
	"net"
	"os"
)

// ListenNotify opens the notify socket at path (a unixgram socket, as
// systemd's NOTIFY_SOCKET) and hands each message, with the sender's pid
// where the platform reports it (0 otherwise), to deliver until the socket
// is closed.
func ListenNotify(path string, deliver func(pid int, msg string)) (*net.UnixConn, error) {
	_ = os.Remove(path)
	conn, err := net.ListenUnixgram("unixgram", &net.UnixAddr{Name: path, Net: "unixgram"})
	if err != nil {
		return nil, err
	}
	if err := enableCredentials(conn); err != nil {
		_ = conn.Close()
		return nil, err
	}
	go func() {
		buf := make([]byte, 4096)
		oob := make([]byte, 1024)
		for {
			n, oobn, _, _, err := conn.ReadMsgUnix(buf, oob)
			if err != nil {
				return
			}
			deliver(senderPID(oob[:oobn]), string(buf[:n]))
		}
	}()
	return conn, nil
}
