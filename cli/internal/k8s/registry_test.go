package k8s

import (
	"os"
	"testing"
)

// The preflight answers from the real registry: a published StatBus image
// exists, an unpublished tag does not, and Docker Hub short names resolve.
// Network test; STATBUS_OFFLINE=1 skips it.
func TestImageExistsAgainstPublicRegistries(t *testing.T) {
	if os.Getenv("STATBUS_OFFLINE") == "1" {
		t.Skip("offline")
	}
	for ref, want := range map[string]bool{
		"ghcr.io/statisticsnorway/statbus-db:37c456d0": true,
		"ghcr.io/statisticsnorway/statbus-db:deadbeef": false,
		"postgrest/postgrest:v16.6":                    true,
	} {
		got, err := ImageExists(ref)
		if err != nil {
			t.Errorf("%s: %v", ref, err)
			continue
		}
		if got != want {
			t.Errorf("%s: exists=%v, want %v", ref, got, want)
		}
	}
}

func TestSplitRef(t *testing.T) {
	for ref, want := range map[string][3]string{
		"ghcr.io/statisticsnorway/statbus-db:abc": {"ghcr.io", "statisticsnorway/statbus-db", "abc"},
		"postgrest/postgrest:v16.6":               {"registry-1.docker.io", "postgrest/postgrest", "v16.6"},
		"127.0.0.1:5000/statbus/statbus-db:abc":   {"127.0.0.1:5000", "statbus/statbus-db", "abc"},
	} {
		h, r, tag, err := splitRef(ref)
		if err != nil || [3]string{h, r, tag} != want {
			t.Errorf("%s: %s %s %s %v", ref, h, r, tag, err)
		}
	}
}
