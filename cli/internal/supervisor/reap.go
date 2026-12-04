package supervisor

import (
	"os"
	"os/signal"
	"syscall"
	"time"
)

// Reap waits for SIGCHLD and reaps every exited child with wait4, handing
// each status to deliver, until stop is closed. As PID 1 the supervisor is
// the parent of every orphan in the pod, so it reaps all children, not only
// its own; exec.Cmd.Wait is never used for the unit's processes.
func Reap(stop <-chan struct{}, deliver func(pid int, ws syscall.WaitStatus)) {
	sig := make(chan os.Signal, 8)
	signal.Notify(sig, syscall.SIGCHLD)
	defer signal.Stop(sig)
	// SIGCHLD can coalesce, and a child can exit before Notify is in
	// place: a slow tick reaps whatever a signal did not announce.
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		for {
			var ws syscall.WaitStatus
			pid, err := syscall.Wait4(-1, &ws, syscall.WNOHANG, nil)
			if pid <= 0 || err != nil {
				break
			}
			deliver(pid, ws)
		}
		select {
		case <-stop:
			return
		case <-sig:
		case <-tick.C:
		}
	}
}
