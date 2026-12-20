package cmd

import (
	"encoding/json"
	"testing"
)

// The storage check's reader mounts the claim read-only while the writer
// holds it read-write, as the db mounts upgrader-home beside the upgrader
// (helm/statbus/templates/db.yaml): a class whose driver cannot mount one
// device read-only and read-write on a node (Hetzner CSI: "Resource busy")
// fails the check, not the install.
func TestStorageProbeReaderMountsAsTheDbDoes(t *testing.T) {
	var pod struct {
		Spec struct {
			Volumes []struct {
				PersistentVolumeClaim struct {
					ReadOnly bool `json:"readOnly"`
				} `json:"persistentVolumeClaim"`
			} `json:"volumes"`
			Containers []struct {
				VolumeMounts []struct {
					ReadOnly bool `json:"readOnly"`
				} `json:"volumeMounts"`
			} `json:"containers"`
		} `json:"spec"`
	}
	for _, c := range []struct {
		name     string
		readOnly bool
	}{{storageWriter, false}, {storageReader, true}} {
		if err := json.Unmarshal(storageProbePod("ns", c.name, "img", "n1"), &pod); err != nil {
			t.Fatal(err)
		}
		if got := pod.Spec.Volumes[0].PersistentVolumeClaim.ReadOnly; got != c.readOnly {
			t.Fatalf("%s: claim readOnly %v, want %v", c.name, got, c.readOnly)
		}
		if got := pod.Spec.Containers[0].VolumeMounts[0].ReadOnly; got != c.readOnly {
			t.Fatalf("%s: mount readOnly %v, want %v", c.name, got, c.readOnly)
		}
	}
}
