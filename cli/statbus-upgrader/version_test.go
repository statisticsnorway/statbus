package main

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

// The chart runs statbus-upgrader:<upgrader.version>, and the Images
// workflow publishes that tag from the frame's ENV STATBUS_UPGRADER_VERSION:
// the chart's default names the version this tree's frame is.
func TestChartRunsThisFramesVersion(t *testing.T) {
	read := func(rel string) string {
		data, err := os.ReadFile(filepath.Join("..", "..", rel))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	frame := regexp.MustCompile(`(?m)^ENV STATBUS_UPGRADER_VERSION=(\S+)$`).FindStringSubmatch(read("cli/Dockerfile.upgrader"))
	values := regexp.MustCompile(`(?m)^upgrader:\n(?:  .*\n)*?  version: "([^"]+)"`).FindStringSubmatch(read("helm/statbus/values.yaml"))
	helper := regexp.MustCompile(`version: \{\{ default "([^"]+)" \$u\.version`).FindStringSubmatch(read("helm/statbus/templates/_helpers.tpl"))
	if frame == nil || values == nil || helper == nil {
		t.Fatalf("version not found: Dockerfile.upgrader %v, values.yaml %v, _helpers.tpl %v", frame, values, helper)
	}
	if values[1] != frame[1] || helper[1] != frame[1] {
		t.Fatalf("frame version %s; chart values.yaml %s, _helpers.tpl default %s", frame[1], values[1], helper[1])
	}
}
