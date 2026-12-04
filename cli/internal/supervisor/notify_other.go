//go:build !linux

package supervisor

import "net"

// The supervisor runs on Linux; elsewhere (developer machines running the
// tests) the sender is not known and every message is accepted.
func enableCredentials(*net.UnixConn) error { return nil }

func senderPID([]byte) int { return 0 }
