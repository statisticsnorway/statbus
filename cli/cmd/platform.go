package cmd

import (
	"fmt"
	"strings"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// forceServer and forceK8s are the root's --server and --k8s: the platform
// a verb serves, taken as stated (internal/platform, forced mode). Without
// them the verbs whose path differs by platform detect it.
var forceServer, forceK8s bool

// runningVerb is the command being run, as an operator types it after sb
// ("upgrade service"), for messages that say where to run it.
var runningVerb string

// commandPath is runningVerb, "install" before any command ran (tests
// calling a RunE directly).
func commandPath() string {
	if runningVerb == "" {
		return "install"
	}
	return runningVerb
}

// forcePlatform hands --server or --k8s to the platform block; the root's
// PersistentPreRun calls it before every command c.
func forcePlatform(c *cobra.Command) {
	runningVerb = strings.TrimPrefix(c.CommandPath(), c.Root().Name()+" ")
	switch {
	case forceServer:
		platform.Force(platform.Server)
	case forceK8s:
		platform.Force(platform.Kubernetes)
	default:
		platform.Force("")
	}
}

// kubernetesHere is whether this verb serves Kubernetes (platform.Current):
// forced by a flag, else detected; detection's error stops the verb.
func kubernetesHere() (bool, error) {
	c, err := platform.Current()
	if err != nil {
		return false, err
	}
	return c.Platform == platform.Kubernetes, nil
}

// inUpgraderPod refuses a Kubernetes verb outside the statbus-upgrader pod,
// the site's host on Kubernetes: it says where to run the verb.
func inUpgraderPod(verb string) error {
	c, err := platform.Current()
	if err != nil {
		return err
	}
	if c.InPod {
		return nil
	}
	return fmt.Errorf("on Kubernetes, sb %s runs in the statbus-upgrader pod, the site's host: kubectl -n <namespace> exec -it deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb %s' (this machine is not that pod: %s is not %s)",
		verb, verb, platform.PodVariable, platform.PodValue)
}

var platformCmd = &cobra.Command{
	Use:     "platform",
	GroupID: operationsGroupID,
	Short:   "Show the platform sb serves here, server or k8s, and its evidence",
	Long: `Show the platform the shared verbs (install, upgrade, support, upgrader)
serve on this machine, and why.

Without a flag sb detects it: the statbus-upgrader pod (STATBUS_PLATFORM=
kubernetes, set by the chart) is k8s; elsewhere docker on PATH is a server,
and kubectl on PATH with a current context a Kubernetes workstation. Both
or neither is an error: say which with --server or --k8s.

With --server or --k8s the verbs take the platform as stated and do not
detect; sb platform then shows the forced platform and, beside it, what
detection would have found.`,
	Args: cobra.NoArgs,
	RunE: func(cmd *cobra.Command, _ []string) error {
		out := cmd.OutOrStdout()
		c, err := platform.Current()
		if c.Forced != "" {
			_, _ = fmt.Fprintf(out, "%s (forced by %s)\n", c.Platform, c.Forced)
			d := platform.Detect(platform.OS{})
			if d.Err != nil {
				_, _ = fmt.Fprintf(out, "detected: none (%v)\n", d.Err)
			} else {
				_, _ = fmt.Fprintf(out, "detected: %s\n", d.Platform)
			}
			for _, e := range d.Evidence {
				_, _ = fmt.Fprintf(out, "  %s\n", e)
			}
			return nil
		}
		if err != nil {
			return err
		}
		_, _ = fmt.Fprintf(out, "%s (detected)\n", c.Platform)
		for _, e := range c.Detection.Evidence {
			_, _ = fmt.Fprintf(out, "  %s\n", e)
		}
		return nil
	},
}

func init() {
	rootCmd.PersistentFlags().BoolVar(&forceServer, "server", false, "serve a server: the shared verbs take this platform as stated, without detecting it")
	rootCmd.PersistentFlags().BoolVar(&forceK8s, "k8s", false, "serve Kubernetes: the shared verbs take this platform as stated, without detecting it")
	rootCmd.MarkFlagsMutuallyExclusive("server", "k8s")
	rootCmd.AddCommand(platformCmd)
}
