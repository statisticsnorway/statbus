package release

import "testing"

func TestLXDTitleProves(t *testing.T) {
	for _, tc := range []struct {
		title, scenario string
		atTarget, want  bool
	}{
		{"LXD Fork Fleet", "5-a", false, true}, // runs before the scenarios input were whole
		{"LXD fault fleet v1-rc.01: all scenarios", "5-a", false, true},
		{"LXD fault fleet v1-rc.01: scenarios 5-a 5-b", "5-b", true, true},
		{"LXD fault fleet v1-rc.01: scenarios 5-a 5-b", "5-c", true, false},
		{"LXD fault fleet v1-rc.01: scenarios 5-a", "5-a", false, false}, // a subset never covers a later RC
		{"LXD fault fleet v1-rc.01: scenarios none", "5-a", true, false},
	} {
		if got := LXDTitleProves(tc.title, tc.scenario, tc.atTarget); got != tc.want {
			t.Errorf("LXDTitleProves(%q, %q, %t) = %t, want %t", tc.title, tc.scenario, tc.atTarget, got, tc.want)
		}
	}
}

func TestLXDRunsProveOnlySuccessfulRuns(t *testing.T) {
	runs := []runAtCommit{
		{ID: 1, Status: "completed", Conclusion: "failure", DisplayTitle: "LXD fault fleet x: all scenarios"},
		{ID: 2, Status: "in_progress", DisplayTitle: "LXD fault fleet x: all scenarios"},
	}
	if ok, _, _ := lxdRunsProve(runs, "5-a", false); ok {
		t.Fatal("failed or running fleet runs are not evidence")
	}
	runs = append(runs, runAtCommit{ID: 3, Status: "completed", Conclusion: "success", DisplayTitle: "LXD fault fleet x: all scenarios", HTMLURL: "u3"})
	if ok, detail, _ := lxdRunsProve(runs, "5-a", false); !ok || detail != "whole LXD fleet passed in run 3 (u3)" {
		t.Fatalf("whole-fleet success must prove and name its run: %v %q", ok, detail)
	}
}
