package releasecmd

import (
	"fmt"

	"github.com/statisticsnorway/statbus/cli/internal/release"
)

// 07334c: every release candidate carries hand-written release notes, reviewed with the candidate by
// the people who try it; stable is refused without them, and release.yaml copies them to the stable
// release (step "Stable release takes its release candidate's notes").

// printReleaseNotesReminder is said after a release candidate is tagged: its notes are written and
// published now, so testers read what is new while they try it.
func printReleaseNotesReminder(tag string) {
	file := release.ReleaseNotesFile(tag)
	fmt.Println()
	fmt.Printf("Write the release notes for %s now: what is new, what to try. Testers read them.\n", tag)
	fmt.Printf("  %s, then: gh release edit %s --notes-file %s\n", file, tag, file)
	fmt.Println("  (once release.yaml has created the release; ./sb release stable needs them)")
}

// checkRCReleaseNotesGate refuses stable while the latest RC's GitHub release carries only the
// generated notes: the notes stable gets are the ones reviewed with the candidate.
func checkRCReleaseNotesGate(rcTag string) gateVerdict {
	notes, err := release.CheckReleaseNotes(rcTag)
	file := release.ReleaseNotesFile(rcTag)
	switch {
	case err != nil:
		fmt.Printf("  ✗ RC %s release notes could not be read: %v\n", rcTag, err)
		return gateFailed
	case !notes.Written:
		fmt.Printf("  ✗ RC %s has no release notes, only GitHub's generated list\n", rcTag)
		fmt.Printf("    Write %s and publish it: gh release edit %s --notes-file %s\n", file, rcTag, file)
		return gateFailed
	}
	fmt.Printf("  ✓ RC %s has release notes\n", rcTag)
	return gatePassed
}
