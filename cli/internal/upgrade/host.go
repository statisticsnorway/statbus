package upgrade

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
)

// Host is what the upgrader asks of the machine it runs on, beside the
// containers Runtime drives (ticket c1b7dx step 3, S3.4): the supervisor
// that restarts it (systemd on a server, the pod's restart policy on
// Kubernetes) and how that supervisor is configured.
//
// The server implementation (serverHost) makes exactly the calls the upgrader
// made before Host existed. A Kubernetes implementation logs one line per
// method saying what the platform does instead, so a skipped step is visible.
//
// On both platforms the upgrade states, the marker, the rollback decisions
// and the database work are one code path. The StatBus clone a Host keeps
// serves discovery and commit signature verification only: migrations always
// come from the running program's own tree (the image is built from that
// commit), never from the clone.
type Host interface {
	// TakeNotify claims the supervisor's notify channel for this process,
	// so the children it starts do not inherit it.
	TakeNotify()
	// Notify sends a supervisor state ("READY=1", "WATCHDOG=1").
	Notify(state string)
	// AnnounceFloor reports at start whether the supervisor's configuration
	// of the upgrader is below the shipped floor (STATBUS-308).
	AnnounceFloor()
	// AnnounceFloorIfChanged reports only a change of that state.
	AnnounceFloorIfChanged()
	// StampFloor publishes that state to public.system_info for the admin
	// page, with the poll interval.
	StampFloor(ctx context.Context, conn *pgx.Conn, interval time.Duration)
}

// serverHost is the Host of a server: systemd and the unit file.
type serverHost struct{ d *Service }

var _ Host = serverHost{}

func (h serverHost) TakeNotify()             { takeNotifySocket() }
func (h serverHost) Notify(state string)     { sdNotify(state) }
func (h serverHost) AnnounceFloor()          { h.d.announceUnitFloor() }
func (h serverHost) AnnounceFloorIfChanged() { h.d.announceUnitFloorIfChanged() }
func (h serverHost) StampFloor(ctx context.Context, conn *pgx.Conn, interval time.Duration) {
	StampUnitFloor(ctx, conn, h.d.projDir, interval)
}

// host returns the Host the service runs on. A Service with no host set
// (NewService and test literals) runs on a server.
func (d *Service) host() Host {
	if d.hst != nil {
		return d.hst
	}
	return serverHost{d: d}
}

// UseHost makes the service run on h (the Kubernetes host); a server keeps
// the default.
func (d *Service) UseHost(h Host) { d.hst = h }
