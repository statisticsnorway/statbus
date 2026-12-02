package config

import "testing"

func TestDbMemoryEnv(t *testing.T) {
	for _, tc := range []struct{ limit, shared, cache string }{
		{"8G", "2GB", "6GB"},
		{"12G", "3GB", "9GB"},
	} {
		env, err := DbMemoryEnv(tc.limit)
		if err != nil {
			t.Fatal(err)
		}
		got := map[string]string{}
		for _, kv := range env {
			got[kv[0]] = kv[1]
		}
		if got["DB_MEM_LIMIT"] != tc.limit || got["DB_SHARED_BUFFERS"] != tc.shared || got["DB_EFFECTIVE_CACHE_SIZE"] != tc.cache {
			t.Errorf("%s: got %v", tc.limit, got)
		}
	}
	if _, err := DbMemoryEnv("8Gi"); err == nil {
		t.Error("8Gi accepted: the chart passes 8G")
	}
}
