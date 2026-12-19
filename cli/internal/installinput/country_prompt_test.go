package installinput

import (
	"bytes"
	"strings"
	"testing"
)

// askScripted drives the installer questions with stdin lines, as an
// operator at a terminal would type them, and returns the answers and the
// screen the operator saw.
func askScripted(t *testing.T, stdin string) (content, screen string) {
	t.Helper()
	noHostZone(t)
	var out bytes.Buffer
	old := Tell
	Tell = &out
	t.Cleanup(func() { Tell = old })
	content = Ask(LinePrompt(strings.NewReader(stdin), &out))
	return content, out.String()
}

// standaloneOn answers the mode and domain, then the given country lines.
func standaloneOn(domain string, lines ...string) string {
	return "\n" + domain + "\n" + strings.Join(lines, "\n") + "\n"
}

func wantCountry(t *testing.T, content, screen, name, code string) {
	t.Helper()
	if get(t, content, "DEPLOYMENT_SLOT_NAME") != name || get(t, content, "DEPLOYMENT_SLOT_CODE") != code {
		t.Fatalf("want %s/%s, got:\n%s\nscreen:\n%s", name, code, content, screen)
	}
	if _, err := Validate(content); err != nil {
		t.Fatalf("answers refused: %v", err)
	}
}

func TestCountryPromptAcceptsTwoLetterCode(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "UG", ""))
	wantCountry(t, content, screen, "Uganda", "ug")
	if !strings.Contains(screen, "UG is Uganda (ug). Press Enter to confirm [ug]: ") {
		t.Errorf("no play-back:\n%s", screen)
	}
	if strings.Count(screen, "\n  "+CountryPrompt+" [") != 1 {
		t.Errorf("the country must be asked once:\n%s", screen)
	}
}

func TestCountryPromptAcceptsThreeLetterCode(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "uga", ""))
	wantCountry(t, content, screen, "Uganda", "ug")
	if !strings.Contains(screen, "uga is Uganda (ug). Press Enter to confirm [ug]: ") {
		t.Errorf("no play-back:\n%s", screen)
	}
}

func TestCountryPromptAcceptsName(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "united kingdom of great britain and northern ireland", ""))
	wantCountry(t, content, screen, "United Kingdom of Great Britain and Northern Ireland", "gb")
	content, screen = askScripted(t, standaloneOn("statbus.example.org", "bahamas", ""))
	wantCountry(t, content, screen, "Bahamas", "bs")
}

func TestCountryPromptDomainSuggestionAcceptedWithEnter(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("no.statbus.org", ""))
	wantCountry(t, content, screen, "Norway", "no")
	if !strings.HasSuffix(screen, "Suggested from the domain no.statbus.org (Norway); press Enter to accept it.\n  Country [no]:   Norway (no)\n") {
		t.Errorf("one Enter must accept the suggestion and play it back on one line:\n%s", screen)
	}
}

func TestCountryPromptQuestionMarkListsEveryCountry(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "?", "et", ""))
	wantCountry(t, content, screen, "Ethiopia", "et")
	if !strings.Contains(screen, "The 249 countries StatBus knows") && !strings.Contains(screen, "countries StatBus knows (code and name):") {
		t.Errorf("no list header:\n%s", screen)
	}
	for _, row := range countryTable {
		entry := strings.ToLower(row[1]) + " " + displayName(row[0])
		if !strings.Contains(screen, entry) {
			t.Errorf("list misses %q", entry)
		}
	}
	// Columns: far fewer lines than countries.
	listLines := 0
	for _, line := range strings.Split(screen, "\n") {
		if strings.HasPrefix(line, "    ") {
			listLines++
		}
	}
	if listLines == 0 || listLines > len(countryTable)/2 {
		t.Errorf("list has %d lines for %d countries; want columns", listLines, len(countryTable))
	}
}

func TestCountryPromptQuestionMarkFilters(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "?king", "gb", ""))
	wantCountry(t, content, screen, "United Kingdom of Great Britain and Northern Ireland", "gb")
	list := screen[strings.Index(screen, "Countries matching king:"):]
	list = list[:strings.Index(list, "\n  "+CountryPrompt)]
	if !strings.Contains(list, "gb United Kingdom") || strings.Contains(list, "no Norway") {
		t.Errorf("filtered list wrong:\n%s", list)
	}
}

func TestCountryPromptRefusesUnknownWithSuggestion(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "uk", "gb", ""))
	wantCountry(t, content, screen, "United Kingdom of Great Britain and Northern Ireland", "gb")
	if !strings.Contains(screen, "uk is not a country StatBus knows. Did you mean gb (United Kingdom of Great Britain and Northern Ireland)") {
		t.Errorf("no refusal with suggestion:\n%s", screen)
	}
	// An operator who never names a country gets no country; validation
	// then refuses, naming the key. An invented code is never written.
	content, _ = askScripted(t, standaloneOn("statbus.example.org", strings.Repeat("test\n", countryAttempts)))
	if _, err := Validate(content); err == nil || !strings.Contains(err.Error(), "DEPLOYMENT_SLOT_NAME") {
		t.Fatalf("want refusal, got %v\n%s", err, content)
	}
}

// Only close countries are suggested: uk names gb (its initials) and no
// country that merely shares a letter, such as ck Cook Islands.
func TestNearestCountriesAreClose(t *testing.T) {
	for in, want := range map[string]string{"uk": "gb", "norw": "no", "ugand": "ug"} {
		var got []string
		for _, c := range nearestCountries(in, 3) {
			got = append(got, c.alpha2)
		}
		if strings.Join(got, ",") != want {
			t.Errorf("nearest %s = %v, want %s only", in, got, want)
		}
	}
}

func TestCountryPromptConfirmTypingAnotherCountry(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "se", "no", ""))
	wantCountry(t, content, screen, "Norway", "no")
}

func TestUnattendedRefusesCodeNotInTable(t *testing.T) {
	base := "CADDY_DEPLOYMENT_MODE=standalone\nSITE_DOMAIN=statbus.example.org\nDEPLOYMENT_SLOT_NAME=United Kingdom\n"
	_, err := Validate(base + "DEPLOYMENT_SLOT_CODE=uk\n")
	if err == nil || !strings.Contains(err.Error(), "DEPLOYMENT_SLOT_CODE=uk is not a country StatBus knows") ||
		!strings.Contains(err.Error(), "gb (United Kingdom of Great Britain and Northern Ireland)") {
		t.Fatalf("want refusal naming gb, got %v", err)
	}
	if _, err := Validate(base + "DEPLOYMENT_SLOT_CODE=gbr\n"); err == nil || !strings.Contains(err.Error(), "DEPLOYMENT_SLOT_CODE=gb") {
		t.Fatalf("three-letter code must name the two-letter one, got %v", err)
	}
	if _, err := Validate(strings.Replace(base, "standalone", "private", 1) + "DEPLOYMENT_SLOT_CODE=test\n"); err == nil {
		t.Fatal("private with an invented code accepted")
	}
	if _, err := Validate(base + "DEPLOYMENT_SLOT_CODE=gb\n"); err != nil {
		t.Fatal(err)
	}
}

func TestDevelopmentStillAcceptsInventedCode(t *testing.T) {
	content, screen := askScripted(t, "development\nlocal.statbus.org\n\nlocal\n")
	if get(t, content, "DEPLOYMENT_SLOT_CODE") != "local" {
		t.Fatalf("got\n%s\n%s", content, screen)
	}
	if strings.Contains(screen, CountryPrompt+" [") {
		t.Errorf("development asked the country:\n%s", screen)
	}
	unattended := "CADDY_DEPLOYMENT_MODE=development\nSITE_DOMAIN=local.statbus.org\nDEPLOYMENT_SLOT_NAME=StatBus\nDEPLOYMENT_SLOT_CODE=local\n"
	if _, err := Validate(unattended); err != nil {
		t.Fatal(err)
	}
}
