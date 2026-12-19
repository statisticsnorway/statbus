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
	if !strings.Contains(screen, "UG is Uganda (ug). Use it? [Y/n]: ") {
		t.Errorf("no play-back:\n%s", screen)
	}
	if strings.Count(screen, "\n  "+CountryPrompt+": ") != 1 {
		t.Errorf("the country must be asked once:\n%s", screen)
	}
}

func TestCountryPromptAcceptsThreeLetterCode(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "uga", ""))
	wantCountry(t, content, screen, "Uganda", "ug")
	if !strings.Contains(screen, "uga is Uganda (ug). Use it? [Y/n]: ") {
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
	checkColumns(t, CountryList(""), 80)
}

// checkColumns asserts a '?' list: far fewer lines than countries, each line
// within the terminal width, every column starting at the same place on every
// line, and every listed entry either whole or cut with … at its end.
func checkColumns(t *testing.T, list string, width int) {
	t.Helper()
	lines := strings.Split(list, "\n")[1:]
	if len(lines) == 0 || len(lines) > len(countryTable)/2 {
		t.Errorf("list has %d lines for %d countries; want columns", len(lines), len(countryTable))
	}
	// Column starts from the first line: a two-letter code after spaces.
	first := []rune(lines[0])
	var starts []int
	for i := 4; i < len(first); i++ {
		if first[i-1] == ' ' && first[i] != ' ' && (i == 4 || first[i-2] == ' ' || first[i-2] == '…') && i+2 < len(first) && first[i+2] == ' ' {
			starts = append(starts, i)
		}
	}
	if len(starts) != 3 {
		t.Fatalf("want 3 columns on the first line, found starts %v: %q", starts, lines[0])
	}
	cells := 0
	for _, line := range lines {
		r := []rune(line)
		if len(r) > width {
			t.Errorf("line wider than %d columns (%d): %q", width, len(r), line)
		}
		for _, start := range starts {
			if start < len(r) {
				if r[start-1] != ' ' || r[start] == ' ' {
					t.Errorf("a column does not start at %d: %q", start, line)
				}
				cells++
			}
		}
	}
	if cells != len(countryTable) {
		t.Errorf("list shows %d countries, want %d", cells, len(countryTable))
	}
}

// The list uses the terminal's width: a wide terminal shows every name whole,
// a narrow one cuts only as much as it must.
func TestCountryListUsesTerminalWidth(t *testing.T) {
	old := ListWidth
	t.Cleanup(func() { ListWidth = old })
	ListWidth = func() int { return 200 }
	wide := CountryList("")
	if strings.Contains(wide, "…") {
		t.Errorf("a 200-column terminal needs no cut names:\n%s", wide)
	}
	for _, row := range countryTable {
		if entry := strings.ToLower(row[1]) + " " + displayName(row[0]); !strings.Contains(wide, entry) {
			t.Errorf("wide list misses %q", entry)
		}
	}
	checkColumns(t, wide, 200)
	ListWidth = func() int { return 80 }
	checkColumns(t, CountryList(""), 80)
}

// The list reads in the order of the names it shows, accents aside:
// Republic of North Macedonia under R, Åland Islands under A.
func TestCountryListSortedByShownName(t *testing.T) {
	old := ListWidth
	t.Cleanup(func() { ListWidth = old })
	ListWidth = func() int { return 200 }
	// ?north is short, so one country per line in reading order.
	list := CountryList("north")
	mp, mk, kk := strings.Index(list, "mp Northern Mariana Islands"), strings.Index(list, "mk Republic of North Macedonia"), strings.Index(list, "kk Turkish Republic")
	if !(mp >= 0 && mp < mk && mk < kk) {
		t.Errorf("want Northern Mariana Islands, Republic of North Macedonia, Turkish Republic... in that order:\n%s", list)
	}
	full := CountryList("")
	if !(strings.Index(full, "ax Åland Islands") < strings.Index(full, "al Albania")) {
		t.Errorf("Åland Islands must sort as Aland, before Albania:\n%s", full)
	}
}

// A ? filter matches the start of a code or of a word in the name, so one
// letter narrows the list instead of matching almost every name.
func TestCountryListFilterMatchesWordStarts(t *testing.T) {
	for filter, want := range map[string][]string{
		"n":  {"no Norway", "na Namibia", "mk Republic of North", "nz New Zealand"},
		"fr": {"fr France", "pf French Polynesia", "mf Saint Martin (French part)"},
	} {
		list := CountryList(filter)
		for _, w := range want {
			if !strings.Contains(list, w) {
				t.Errorf("?%s misses %q:\n%s", filter, w, list)
			}
		}
		got := strings.Count(list, "\n")
		if filter == "n" && got > 40 {
			t.Errorf("?n lists %d countries; it should list only names with a word starting with n:\n%s", got, list)
		}
		// Only what the list shows is matched: South Africa has fr inside a
		// word, Faroe Islands only in its three-letter code FRO.
		if filter == "fr" && (strings.Contains(list, "South Africa") || strings.Contains(list, "Faroe")) {
			t.Errorf("?fr lists a country that shows no word or code starting with fr:\n%s", list)
		}
	}
}

// A short filtered list prints one country per line with its full name.
func TestCountryListShortFilterShowsFullNames(t *testing.T) {
	list := CountryList("king")
	if !strings.Contains(list, "\n    gb United Kingdom of Great Britain and Northern Ireland") {
		t.Errorf("want the full name on its own line:\n%s", list)
	}
}

// A question without a default shows no empty brackets.
func TestCountryPromptWithoutDefaultShowsNoBrackets(t *testing.T) {
	_, screen := askScripted(t, standaloneOn("statbus.example.org", "ug", ""))
	if strings.Contains(screen, "[]") {
		t.Errorf("empty brackets on screen:\n%s", screen)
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

// The play-back is a yes/no question. No (n or no, never Norway's code
// there) asks the country again; anything else asks for y or n.
func TestCountryPromptConfirmNoAsksAgain(t *testing.T) {
	content, screen := askScripted(t, standaloneOn("statbus.example.org", "nor", "no", "se", "y"))
	wantCountry(t, content, screen, "Sweden", "se")
	if !strings.Contains(screen, "nor is Norway (no). Use it? [Y/n]: ") ||
		!strings.Contains(screen, "Type another country's code or name, or ? for the list.\n  Country: ") ||
		!strings.Contains(screen, "se is Sweden (se). Use it? [Y/n]: ") {
		t.Errorf("want Norway refused with no, then Sweden asked and confirmed:\n%s", screen)
	}
	content, screen = askScripted(t, standaloneOn("statbus.example.org", "nor", "maybe", "n", "fin", ""))
	wantCountry(t, content, screen, "Finland", "fi")
	if !strings.Contains(screen, "Please answer y or n. nor is Norway (no). Use it? [Y/n]: ") {
		t.Errorf("an answer other than y or n must ask again for y or n:\n%s", screen)
	}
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
