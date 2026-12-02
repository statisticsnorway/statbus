package cmd

import (
	"os"

	"github.com/spf13/cobra"

	"github.com/statisticsnorway/statbus/cli/internal/protoupgrade"
)

// protoUpgradeCmd is a PROTOTYPE (task 3rpv14): the Kubernetes upgrader's
// commit-per-step sequence on a server, with docker compose as the desired
// state. Hidden; the real upgrade path (sb upgrade service, its systemd
// unit) never calls it. Run it under a transient systemd unit that starts
// ./sb again on exit 42 or a crash, so the handover and a kill are resumed:
//
//	systemd-run --user --unit=statbus-proto-upgrade --collect \
//	  -p WorkingDirectory=$HOME/statbus -p Restart=on-failure \
//	  -p RestartForceExitStatus=42 -p SuccessExitStatus=42 \
//	  $HOME/statbus/sb proto-upgrade <commit>
var protoUpgradeCmd = &cobra.Command{
	Use:    "proto-upgrade [commit]",
	Short:  "PROTOTYPE: the commit-per-step upgrade sequence on a server (task 3rpv14)",
	Hidden: true,
	Args:   cobra.MaximumNArgs(1),
	// The handover swaps ./sb and the checkout together; the freshness guard
	// must not re-procure in between.
	Annotations: map[string]string{"freshness_probe": "true"},
	Run: func(cmd *cobra.Command, args []string) {
		target := ""
		if len(args) == 1 {
			target = args[0]
		}
		dir, err := os.Getwd()
		if err != nil {
			os.Exit(1)
		}
		u := &protoupgrade.Upgrade{ProjDir: dir, Home: os.Getenv("HOME"), Log: os.Stdout}
		os.Exit(u.Run(target))
	},
}

func init() {
	rootCmd.AddCommand(protoUpgradeCmd)
}
