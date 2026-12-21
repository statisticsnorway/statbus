package runtimecontract

import "testing"

// TestCasesNameTheirDifferences: a case that gives one runtime its own
// outcome says why in Differs, and every Apply case says how its call site
// is tied to it (SiteProof).
func TestCasesNameTheirDifferences(t *testing.T) {
	for _, c := range Cases {
		if (c.WantDocker != nil || c.WantGit != nil) && c.Differs == "" {
			t.Errorf("%s: WantDocker or WantGit is set but Differs does not say why", c.Name)
		}
		if (c.Site == "") != (c.SiteProof == "") {
			t.Errorf("%s: Site %q has SiteProof %q; each call site names how it is tied to the case", c.Name, c.Site, c.SiteProof)
		}
	}
}
