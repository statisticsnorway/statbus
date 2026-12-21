package monitor

import (
	"fmt"
	"strconv"
	"strings"
)

// metricsFileName is the Prometheus text exposition of the same reading as
// monitor.json, written by WriteReading next to it and served by Caddy at
// /metrics. One writer and one reading keep /monitor and /metrics agreeing.
const metricsFileName = "monitor.prom"

// gibibyte converts the probes' whole-GiB free space (diskpolicy and the
// volume probe divide by 1024^3) to the bytes Prometheus names its base unit.
const gibibyte = 1 << 30

// metricHelp is the HELP line of every metric family the reading can carry,
// in exposition order. A check's Values must use a name listed here.
var metricHelp = []struct{ name, help string }{
	{"statbus_check_status", "Status of one health check: 0 ok, 1 warning, 2 critical, 3 unknown."},
	{"statbus_status", "Overall status, the worst check: 0 ok, 1 warning or upgrading, 2 critical, 3 unknown."},
	{"statbus_upgrading", "1 while the upgrader applies a planned upgrade, else 0."},
	{"statbus_reading_timestamp_seconds", "Unix time the reading was measured; the upgrader refreshes it every minute."},
	{"statbus_info", "The StatBus version that produced the reading."},
	{"statbus_services_running", "Required services running (ready, on Kubernetes)."},
	{"statbus_services_required", "Required services."},
	{"statbus_certificate_expiry_seconds", "Time until the site's TLS certificate expires, in whole days."},
	{"statbus_disk_free_bytes", "Free space on the server's disk, in whole GiB."},
	{"statbus_volume_used_ratio", "Fraction of a volume in use (0 to 1)."},
	{"statbus_volume_free_bytes", "Free space on a volume, in whole GiB."},
	{"statbus_backup_age_seconds", "Age of the newest logical backup."},
	{"statbus_worker_tasks_failed_last_hour", "Worker tasks that failed in the last hour."},
	{"statbus_worker_tasks_stuck", "Worker tasks stuck in processing."},
}

// RenderPrometheus renders a reading in the Prometheus text exposition
// format (version 0.0.4): every family is a gauge with its HELP and TYPE,
// followed by its samples.
func RenderPrometheus(reading Reading) string {
	samples := map[string][]string{}
	add := func(metric, labelName, labelValue string, number float64) {
		line := metric
		if labelName != "" {
			line += "{" + labelName + `="` + escapeLabel(labelValue) + `"}`
		}
		samples[metric] = append(samples[metric], line+" "+formatNumber(number))
	}
	upgrading := 0.0
	if reading.Status == StatusUpgrading {
		upgrading = 1
	}
	for _, check := range reading.Checks {
		add("statbus_check_status", "check", check.Name, float64(check.Status.Severity()))
	}
	add("statbus_status", "", "", float64(reading.Status.Severity()))
	add("statbus_upgrading", "", "", upgrading)
	if !reading.CheckedAt.IsZero() {
		add("statbus_reading_timestamp_seconds", "", "", float64(reading.CheckedAt.UnixMilli())/1000)
	}
	add("statbus_info", "version", reading.Version, 1)
	for _, check := range reading.Checks {
		for _, v := range check.Values {
			add(v.Metric, v.LabelName, v.LabelValue, v.Number)
		}
	}

	var b strings.Builder
	for _, family := range metricHelp {
		lines := samples[family.name]
		if len(lines) == 0 {
			continue
		}
		fmt.Fprintf(&b, "# HELP %s %s\n# TYPE %s gauge\n", family.name, family.help, family.name)
		for _, line := range lines {
			b.WriteString(line)
			b.WriteString("\n")
		}
	}
	return b.String()
}

func formatNumber(n float64) string { return strconv.FormatFloat(n, 'f', -1, 64) }

func escapeLabel(s string) string {
	return strings.NewReplacer(`\`, `\\`, `"`, `\"`, "\n", `\n`).Replace(s)
}
