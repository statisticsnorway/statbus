package installinput

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
)

// countryAnswer answers the standalone country questions like an operator.
func countryAnswer(label string) (string, bool) {
	switch {
	case strings.HasSuffix(label, "\n  "+CountryPrompt):
		return "Norway", true
	case strings.HasSuffix(label, CountryConfirmPrompt):
		return "", true
	}
	return "", false
}

func TestPromptsAndRequiredKeysAreSameSet(t *testing.T) {
	asked := map[string]bool{}
	content := Ask(func(label, fallback string) string {
		for _, f := range fields {
			if strings.HasSuffix(label, f.prompt) {
				asked[f.prompt] = true
			}
		}
		// The one country question answers both the name and the code.
		if strings.HasSuffix(label, "\n  "+CountryPrompt) {
			asked[CountryNamePrompt], asked[CountryCodePrompt] = true, true
		}
		if strings.HasSuffix(label, "Domain name") {
			return "example.org"
		}
		if answer, ok := countryAnswer(label); ok {
			return answer
		}
		return fallback
	})
	canonical, err := Validate(content)
	if err != nil {
		t.Fatal(err)
	}
	keys := dotenv.FromString(canonical).Keys()
	prompted := 0
	for _, f := range fields {
		if !f.installationOnly && !f.optional {
			prompted++
		}
	}
	if len(keys) != len(asked) || len(keys) != prompted {
		t.Fatalf("keys=%v prompts=%v", keys, asked)
	}
	for _, f := range fields {
		if f.installationOnly {
			label, fallback := TrustQuestion()
			if label != f.prompt || fallback != f.fallback {
				t.Fatal("trust question drift")
			}
			err := MissingTrustInConfig("/tmp/install-input.env")
			if !strings.Contains(err.Error(), f.key) || !strings.Contains(err.Error(), f.prompt) {
				t.Fatal(err)
			}
			if strings.Contains(err.Error(), "--trust-github-user") || !strings.Contains(err.Error(), TrustExplanation) {
				t.Fatal(err)
			}
			continue
		}
		if f.optional {
			// Optional keys are never prompted and never required.
			if asked[f.prompt] {
				t.Errorf("optional key %s must not be prompted", f.key)
			}
			continue
		}
		if !asked[f.prompt] {
			t.Errorf("key %s has no prompt %q", f.key, f.prompt)
		}
		// Use original lines to remove this key, preserving the exact questionnaire output.
		var lines []string
		for _, line := range strings.Split(content, "\n") {
			if !strings.HasPrefix(line, f.key+"=") {
				lines = append(lines, line)
			}
		}
		_, err := Validate(strings.Join(lines, "\n"))
		if err == nil || !strings.Contains(err.Error(), f.key) || !strings.Contains(err.Error(), f.prompt) {
			t.Errorf("missing %s: %v", f.key, err)
		}
	}
}

func TestExplicitInputRefusals(t *testing.T) {
	content := Ask(func(label, fallback string) string {
		if strings.HasSuffix(label, "Domain name") {
			return "example.org"
		}
		if answer, ok := countryAnswer(label); ok {
			return answer
		}
		return fallback
	})
	tests := []struct{ name, input, want string }{
		{"extra", content + "DEBUG=false\n", "extra key DEBUG"},
		{"fixed output is not input", content + "DEPLOYMENT_SLOT_PORT_OFFSET=1\n", "extra key DEPLOYMENT_SLOT_PORT_OFFSET"},
		{"duplicate", content + "SITE_DOMAIN=other\n", "duplicate key SITE_DOMAIN"},
		{"malformed", content + "unexpected text\n", "expected KEY=VALUE"},
		{"empty", strings.ReplaceAll(content, "SITE_DOMAIN=example.org", "SITE_DOMAIN="), "SITE_DOMAIN (Domain name)"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Validate(tc.input)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("got %v, want %s", err, tc.want)
			}
		})
	}
	_, err := Read("")
	if err == nil || err.Error() != Requirement() {
		t.Fatalf("missing env: %v", err)
	}
	if !strings.Contains(err.Error(), TrustExplanation) {
		t.Errorf("missing signer trust explanation: %v", err)
	}
	for _, f := range fields {
		if !strings.Contains(err.Error(), f.key+"="+RecipeExample(f.key)+"  # "+f.prompt) {
			t.Errorf("missing help for %s", f.key)
		}
	}
	_, err = Read(filepath.Join(t.TempDir(), "missing"))
	if err == nil || !strings.Contains(err.Error(), "read STATBUS_ENV_CONFIG") {
		t.Fatalf("missing file: %v", err)
	}
	path := filepath.Join(t.TempDir(), "input with spaces")
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	got, err := Read(path)
	if err != nil || got != content {
		t.Fatalf("read got %q err %v", got, err)
	}
}

// The operator example must be accepted by the same schema, not a second
// handwritten promise that starts drifting as soon as a prompt changes.
func TestDeploymentDocumentationUsesExactQuestionnaire(t *testing.T) {
	data, err := os.ReadFile("../../../doc/DEPLOYMENT.md")
	if err != nil {
		t.Fatal(err)
	}
	doc := string(data)
	section := strings.SplitN(doc, "#### Unattended install", 2)
	if len(section) != 2 {
		t.Fatal("missing unattended section")
	}
	block := strings.SplitN(section[1], "```dotenv\n", 2)
	if len(block) != 2 {
		t.Fatal("missing input example")
	}
	input := strings.SplitN(block[1], "```", 2)[0]
	if _, err := Validate(input); err != nil {
		t.Fatalf("documented input: %v", err)
	}
	for _, f := range fields {
		if !strings.Contains(section[1], "| `"+f.key+"` | "+f.prompt+" |") {
			if f.key != TrustKey || !strings.Contains(section[1], "| `"+f.key+"` | "+f.prompt+".") {
				t.Errorf("missing documented prompt for %s", f.key)
			}
		}
	}
	if !strings.Contains(section[1], TrustExplanation) {
		t.Error("deployment documentation is missing the signer trust explanation")
	}
}

func TestTrustAnswersAndConflicts(t *testing.T) {
	for _, tc := range []struct {
		flag, file, want string
		bad              bool
	}{
		{"", "", "", false}, {"jhf", "", "jhf", false}, {"", "jhf", "jhf", false}, {"jhf", "jhf", "jhf", false},
		{"jhf", "other", "", true}, {"", "not a username", "", true}, {"../jhf", "", "", true},
	} {
		got, err := ResolveTrust(tc.flag, tc.file)
		if (err != nil) != tc.bad || got != tc.want {
			t.Fatalf("%+v: %q %v", tc, got, err)
		}
	}
	content := Ask(func(label, defaultValue string) string {
		if strings.HasSuffix(label, "Domain name") {
			return "example.org"
		}
		if answer, ok := countryAnswer(label); ok {
			return answer
		}
		return defaultValue
	}) + "TRUST_GITHUB_USER=jhf\n"
	a, err := parse(content, "")
	if err != nil || a.Trust != "jhf" || strings.Contains(a.Config, TrustKey) {
		t.Fatalf("trust input not consumed separately: %+v %v", a, err)
	}
	if _, err := parse(content, "other"); err == nil || !strings.Contains(err.Error(), "conflicts") {
		t.Fatalf("conflict: %v", err)
	}
	help := Requirement()
	for _, text := range []string{"TRUST_GITHUB_USER=jhf", "https://github.com/jhf", "STATBUS_INSTALL_VERSION", "STATBUS_USERS_FILE", "--trust-github-user <github-user>", "re-run the same install command", "never approves"} {
		if !strings.Contains(help, text) {
			t.Errorf("help missing %s", text)
		}
	}
}

func TestSetupChoiceExplanationsAndDefaults(t *testing.T) {
	noHostZone(t)
	var labels []string
	var domainDefault, modeDefault, nameDefault, codeDefault string
	content := Ask(func(label, fallback string) string {
		labels = append(labels, label)
		switch {
		case strings.HasSuffix(label, "Deployment mode (development/standalone/private)"):
			modeDefault = fallback
		case strings.HasSuffix(label, "Domain name"):
			domainDefault = fallback
			return "statbus.stat.fi"
		case strings.HasSuffix(label, "\n  "+CountryPrompt):
			nameDefault = fallback
		case strings.HasSuffix(label, CountryConfirmPrompt):
			codeDefault = fallback
		}
		return fallback
	})
	if modeDefault != "standalone" || domainDefault != "" || nameDefault != "fi" || codeDefault != "fi" {
		t.Fatalf("defaults: mode %q domain %q name %q code %q", modeDefault, domainDefault, nameDefault, codeDefault)
	}
	if _, err := Validate(content); err != nil {
		t.Fatalf("pressing Enter after the domain must give a valid answer set: %v\n%s", err, content)
	}
	all := strings.Join(labels, "\n")
	for _, explained := range []string{
		"development: testing on this computer only", "standalone: this computer serves the public website", "private: another web server forwards visitors",
		"The web address people will use",
		"Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list.",
		"Suggested from the domain statbus.stat.fi (Finland); press Enter to accept it.",
		"fi is Finland (fi). Press Enter to confirm",
	} {
		if !strings.Contains(all, explained) {
			t.Errorf("missing explanation %q in:\n%s", explained, all)
		}
	}
}

// The custom-certificate pair is a legitimate unattended answer for an NSO
// with its own certificate (doc/DEPLOYMENT.md): accepted, emitted when
// present, omitted when absent, and refused half-given.
func TestCustomCertificatePair_STATBUS418(t *testing.T) {
	base := "CADDY_DEPLOYMENT_MODE=standalone\nSITE_DOMAIN=statbus.example.no\nDEPLOYMENT_SLOT_NAME=Norway\nDEPLOYMENT_SLOT_CODE=no\nTRUST_GITHUB_USER=jhf\n"

	withPair := base + "TLS_CERT_FILE=/data/custom-certs/domain.crt\nTLS_KEY_FILE=/data/custom-certs/domain.key\n"
	out, err := Validate(withPair)
	if err != nil {
		t.Fatalf("certificate pair must be accepted: %v", err)
	}
	for _, want := range []string{"TLS_CERT_FILE=/data/custom-certs/domain.crt", "TLS_KEY_FILE=/data/custom-certs/domain.key"} {
		if !strings.Contains(out, want) {
			t.Errorf("emitted config lacks %q:\n%s", want, out)
		}
	}

	out, err = Validate(base)
	if err != nil {
		t.Fatalf("absent pair must be fine: %v", err)
	}
	if strings.Contains(out, "TLS_CERT_FILE") || strings.Contains(out, "TLS_KEY_FILE") {
		t.Errorf("absent pair must not be emitted:\n%s", out)
	}

	for _, lone := range []string{
		base + "TLS_CERT_FILE=/data/custom-certs/domain.crt\n",
		base + "TLS_KEY_FILE=/data/custom-certs/domain.key\n",
	} {
		if _, err := Validate(lone); err == nil || !strings.Contains(err.Error(), "TLS_CERT_FILE and TLS_KEY_FILE must be given together") {
			t.Errorf("half-given pair must refuse with the both-or-neither message, got: %v", err)
		}
	}
}

func TestSuggestedSiteDomain(t *testing.T) {
	for _, tc := range []struct{ fqdn, want string }{
		{"statbus.ubos.org", "statbus.ubos.org"},
		{"  statbus.ubos.org\n", "statbus.ubos.org"},
		{"statbus", ""},
		{"", ""},
		{"not a name.example.org", ""},
	} {
		if got := suggestedSiteDomain(tc.fqdn); got != tc.want {
			t.Errorf("suggestedSiteDomain(%q) = %q, want %q", tc.fqdn, got, tc.want)
		}
	}
}

func TestAskOffersFQDNAsSiteDomainDefault(t *testing.T) {
	original := hostnameFQDN
	defer func() { hostnameFQDN = original }()

	for _, tc := range []struct{ fqdn, wantFallback string }{
		{"statbus.ubos.org", "statbus.ubos.org"},
		{"statbus", ""},
	} {
		hostnameFQDN = func() string { return tc.fqdn }
		var fallback string
		content := Ask(func(label, value string) string {
			if strings.HasSuffix(label, "Domain name") {
				fallback = value
				if value == "" {
					return "local.statbus.org"
				}
				return value
			}
			if value != "" {
				return value
			}
			switch {
			case strings.HasSuffix(label, "\n  "+CountryPrompt):
				return "Norway"
			}
			return ""
		})
		if fallback != tc.wantFallback {
			t.Errorf("SITE_DOMAIN fallback for %q = %q, want %q", tc.fqdn, fallback, tc.wantFallback)
		}
		want := "SITE_DOMAIN=" + tc.wantFallback
		if tc.wantFallback == "" {
			want = "SITE_DOMAIN=local.statbus.org"
		}
		if !strings.Contains(content, want) {
			t.Errorf("Ask for %q produced %q, want %q", tc.fqdn, content, want)
		}
	}
}
