package installinput

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"sort"
	"strings"
	"unicode/utf8"

	"golang.org/x/term"
)

// CountryPrompt is the one country question of a standalone or private
// installation (3y64xw, option C). The answer may be the two-letter code, the
// three-letter code or the name; the installer plays it back as name plus
// two-letter code, and that code becomes DEPLOYMENT_SLOT_CODE.
const CountryPrompt = "Country"

// Tell is where the country question plays back an accepted suggestion
// ("  Norway (no)"), which needs no answer. The terminal by default; tests
// point it at their screen buffer.
var Tell io.Writer = os.Stdout

// CountryConfirmPrompt ends the play-back line, a plain yes/no question
// whose Enter means yes: "nor is Norway (no). Use it? [Y/n]:". No asks the
// country again. Owner 2026-12-19: simple and straightforward for humans.
const CountryConfirmPrompt = "Use it?"

// yesDefault is the fallback of a [Y/n] question: the prompt shows it in
// brackets, and returns it on Enter, which therefore means yes.
const yesDefault = "Y/n"

// countryAttempts bounds the country question so a closed stdin cannot loop
// forever. Listing ('?') and refused answers each use one attempt.
const countryAttempts = 12

// askCountry asks the country once and returns its display name and
// two-letter code, both from countryTable. An answer the table does not know
// is refused, naming the nearest countries. Empty strings when the operator
// never gave a country, so validation then refuses naming the key.
func askCountry(prompt func(label, fallback string) string, domain, previousName, previousCode string) (name, code string) {
	suggestion := ""
	intro := "  Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list."
	if c, ok := lookupCountry(previousCode); ok {
		suggestion = c.alpha2
		intro += "\n  Press Enter to keep the earlier answer, " + c.name + "."
	} else if c, ok := lookupCountry(previousName); ok {
		suggestion = c.alpha2
		intro += "\n  Press Enter to keep the earlier answer, " + c.name + "."
	} else if suggested, reason := SuggestCountry(domain); suggested != "" {
		if c, ok := lookupCountry(suggested); ok {
			suggestion = c.alpha2
			intro += "\n  Suggested " + reason + " (" + c.name + "); press Enter to accept it."
		}
	}
	label := intro + "\n  " + CountryPrompt
	for attempt := 0; attempt < countryAttempts; attempt++ {
		answer := strings.TrimSpace(prompt(label, suggestion))
		switch {
		case answer == "":
			label = "  Please type the country's code or name, for example no or Norway, or ? for the list.\n  " + CountryPrompt
			continue
		case strings.HasPrefix(answer, "?"):
			label = CountryList(strings.TrimSpace(answer[1:])) + "\n  " + CountryPrompt
			continue
		}
		c, ok := lookupCountry(answer)
		if !ok {
			label = "  " + CountryRefusal(answer) + "\n  " + CountryPrompt
			continue
		}
		if suggestion != "" && strings.EqualFold(answer, suggestion) {
			// The suggestion was already named on screen; Enter accepted it,
			// so play it back on one line instead of asking a second time.
			_, _ = fmt.Fprintf(Tell, "  %s (%s)\n", c.name, c.alpha2)
			return c.name, c.alpha2
		}
		question := fmt.Sprintf("  %s is %s (%s). %s", answer, c.name, c.alpha2, CountryConfirmPrompt)
		for ; attempt < countryAttempts; attempt++ {
			switch strings.ToLower(strings.TrimSpace(prompt(question, yesDefault))) {
			case "", strings.ToLower(yesDefault), "y", "yes":
				return c.name, c.alpha2
			case "n", "no":
				label = "  Type another country's code or name, or ? for the list.\n  " + CountryPrompt
			default:
				question = fmt.Sprintf("  Please answer y or n. %s is %s (%s). %s", answer, c.name, c.alpha2, CountryConfirmPrompt)
				continue
			}
			break
		}
	}
	return "", ""
}

// ListWidth is the terminal width the '?' list fits into: the operator's
// terminal, or 80 columns when the output is not a terminal (a pipe, a log).
var ListWidth = func() int {
	if w, _, err := term.GetSize(int(os.Stdout.Fd())); err == nil && w >= 40 {
		return w
	}
	return 80
}

// countryColumns is how many columns the '?' list uses.
const countryColumns = 3

// countryListFullNames is the longest filtered list printed one country per
// line with its whole name; a longer list uses columns.
const countryListFullNames = 10

// CountryList is what '?' prints: every country as "code Name" in columns,
// or, with letters after the '?', only the countries whose code, or a word of
// whose name, starts with them (?n: Norway, New Zealand, North Macedonia).
// Plain lines, so it works on any terminal and in a log.
func CountryList(filter string) string {
	filter = strings.ToLower(filter)
	type listed struct{ entry, key string }
	var found []listed
	for _, row := range countryTable {
		name := displayName(row[0])
		if filter != "" && !countryMatches(filter, name, row[1]) {
			continue
		}
		found = append(found, listed{strings.ToLower(row[1]) + " " + name, sortKey(name)})
	}
	// The order of the names shown, so a reader finds Republic of North
	// Macedonia under R and Åland Islands under A.
	sort.SliceStable(found, func(i, j int) bool { return found[i].key < found[j].key })
	entries := make([]string, len(found))
	for i, f := range found {
		entries[i] = f.entry
	}
	if len(entries) == 0 {
		return "  No country matches " + filter + ". Type ? for the whole list."
	}
	var b strings.Builder
	if filter == "" {
		fmt.Fprintf(&b, "  The %d countries StatBus knows (code and name):\n", len(entries))
	} else {
		fmt.Fprintf(&b, "  Countries matching %s:\n", filter)
	}
	if filter != "" && len(entries) <= countryListFullNames {
		for _, e := range entries {
			b.WriteString("    " + e + "\n")
		}
		return strings.TrimRight(b.String(), "\n")
	}
	const indent, gap = 4, 2
	// Column-major order reads down each column, like a printed index.
	rows := (len(entries) + countryColumns - 1) / countryColumns
	// Each column is as wide as its longest entry. When the three do not fit
	// the terminal, entries longer than a common limit are cut with …, the
	// limit as high as the width allows, so the columns stay straight; the
	// full name is played back when chosen.
	natural := make([]int, countryColumns)
	for i, e := range entries {
		natural[i/rows] = max(natural[i/rows], utf8.RuneCountInString(e))
	}
	limit := 0
	for _, n := range natural {
		limit = max(limit, n)
	}
	total := func(limit int) int {
		sum := indent + gap*(countryColumns-1)
		for _, n := range natural {
			sum += min(n, limit)
		}
		return sum
	}
	for limit > 8 && total(limit) > ListWidth() {
		limit--
	}
	for r := 0; r < rows; r++ {
		line := strings.Repeat(" ", indent)
		for col := 0; col < countryColumns; col++ {
			i := col*rows + r
			if i >= len(entries) {
				break
			}
			cell := entries[i]
			if utf8.RuneCountInString(cell) > limit {
				cell = string([]rune(cell)[:limit-1]) + "…"
			}
			if col < countryColumns-1 && i+rows < len(entries) {
				// Pad by letters, not bytes: Åland Islands lines up too.
				cell += strings.Repeat(" ", min(natural[col], limit)+gap-utf8.RuneCountInString(cell))
			}
			line += cell
		}
		b.WriteString(strings.TrimRight(line, " ") + "\n")
	}
	return strings.TrimRight(b.String(), "\n")
}

// sortKey orders the '?' list by the name shown, letters with accents
// counted as their plain letter (Åland as Aland, Côte as Cote).
func sortKey(name string) string {
	return accentFold.Replace(strings.ToLower(name))
}

var accentFold = strings.NewReplacer(
	"å", "a", "ä", "a", "á", "a", "à", "a", "â", "a", "ã", "a",
	"ç", "c", "é", "e", "è", "e", "ê", "e", "ë", "e",
	"í", "i", "ì", "i", "î", "i", "ï", "i", "ı", "i",
	"ñ", "n", "ó", "o", "ò", "o", "ô", "o", "ö", "o", "õ", "o", "ø", "o",
	"ú", "u", "ù", "u", "û", "u", "ü", "u", "ş", "s",
)

// countryMatches is the '?' filter: the two-letter code, or a word of the
// name, starts with the letters typed. Only what the list shows is matched,
// so every country listed visibly answers the filter.
func countryMatches(filter, name, alpha2 string) bool {
	if strings.HasPrefix(strings.ToLower(alpha2), filter) {
		return true
	}
	for _, w := range strings.FieldsFunc(strings.ToLower(name), func(r rune) bool {
		return r == ' ' || r == '-' || r == ',' || r == '(' || r == ')' || r == '/' || r == '[' || r == ']'
	}) {
		if strings.HasPrefix(w, filter) {
			return true
		}
	}
	return false
}

// CountryRefusal names why an answer is not a country and the nearest ones
// the table does know, for example uk -> gb United Kingdom.
func CountryRefusal(answer string) string {
	msg := fmt.Sprintf("%s is not a country StatBus knows.", answer)
	if near := nearestCountries(answer, 3); len(near) > 0 {
		names := make([]string, len(near))
		for i, c := range near {
			names[i] = c.alpha2 + " (" + c.name + ")"
		}
		msg += " Did you mean " + strings.Join(names, ", ") + "?"
	}
	return msg + " Type the code or name, or ? for the list."
}

// nearestCountries ranks the table against an unknown answer: initials of
// the name (uk -> United Kingdom), then a name or code beginning with it,
// then a name containing it, then a code one letter away. Only the best
// kind found is returned.
func nearestCountries(answer string, limit int) []country {
	a := strings.ToLower(strings.TrimSpace(answer))
	if a == "" {
		return nil
	}
	type scored struct {
		c     country
		score int
		order int
	}
	var found []scored
	for i, row := range countryTable {
		c := country{displayName(row[0]), strings.ToLower(row[1]), strings.ToLower(row[2])}
		name := strings.ToLower(c.name)
		score := 0
		switch {
		case strings.HasPrefix(nameInitials(name), a) && len(a) >= 2:
			score = 1
		case strings.HasPrefix(name, a) || strings.HasPrefix(c.alpha3, a):
			score = 2
		case len(a) >= 3 && strings.Contains(name, a):
			score = 3
		case editDistance(a, c.alpha2) == 1 || editDistance(a, c.alpha3) == 1 ||
			(len(a) >= 4 && editDistance(a, name) <= 2):
			score = 4
		}
		if score > 0 {
			found = append(found, scored{c, score, i})
		}
	}
	sort.SliceStable(found, func(i, j int) bool { return found[i].score < found[j].score })
	var out []country
	for _, f := range found {
		// Only the closest kind of match is shown: uk names gb by its
		// initials, not every code that shares a letter with it.
		if len(out) == limit || f.score != found[0].score {
			break
		}
		out = append(out, f.c)
	}
	return out
}

// nameInitials is the first letter of each significant word: United Kingdom
// of Great Britain and Northern Ireland gives ukgbni.
func nameInitials(name string) string {
	var b strings.Builder
	for _, w := range strings.FieldsFunc(name, func(r rune) bool { return r == ' ' || r == '-' || r == ',' || r == '(' || r == ')' }) {
		switch w {
		case "of", "and", "the":
			continue
		}
		b.WriteString(w[:1])
	}
	return b.String()
}

func editDistance(a, b string) int {
	ra, rb := []rune(a), []rune(b)
	prev := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		cur := make([]int, len(rb)+1)
		cur[0] = i
		for j := 1; j <= len(rb); j++ {
			cost := 1
			if ra[i-1] == rb[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
		}
		prev = cur
	}
	return prev[len(rb)]
}

// CountryCodeRefusal is the unattended rule (answers file or environment):
// a standalone or private installation's DEPLOYMENT_SLOT_CODE must be a
// two-letter code from the country table. Empty when the code is accepted.
// Development may invent a code, so it is never refused here.
func CountryCodeRefusal(mode, code string) string {
	if mode == "development" {
		return ""
	}
	if c, ok := lookupCountry(code); ok {
		if strings.EqualFold(code, c.alpha2) {
			return ""
		}
		return fmt.Sprintf("DEPLOYMENT_SLOT_CODE=%s: a %s installation uses the two-letter country code; %s is %s, so write DEPLOYMENT_SLOT_CODE=%s.", code, mode, code, c.name, c.alpha2)
	}
	msg := fmt.Sprintf("DEPLOYMENT_SLOT_CODE=%s is not a country StatBus knows, and a %s installation serves one country.", code, mode)
	if near := nearestCountries(code, 3); len(near) > 0 {
		names := make([]string, len(near))
		for i, c := range near {
			names[i] = c.alpha2 + " (" + c.name + ")"
		}
		msg += " Nearest: " + strings.Join(names, ", ") + "."
	}
	return msg + " A test installation without a country uses un (United Nations); an invented code needs CADDY_DEPLOYMENT_MODE=development."
}

// LinePrompt asks on out and reads one line from in, the same shape as the
// installer's terminal prompt (PromptLine). One shared reader keeps scripted
// input (a pipe) line by line.
func LinePrompt(in io.Reader, out io.Writer) func(label, fallback string) string {
	r := bufio.NewReader(in)
	return func(label, fallback string) string {
		_, _ = fmt.Fprint(out, PromptLine(label, fallback))
		line, _ := r.ReadString('\n')
		line = strings.TrimSpace(line)
		if line == "" {
			return fallback
		}
		return line
	}
}

// PromptLine is how an installer question ends: "label [default]: ", or
// "label: " when the question has no default, so Enter's effect is shown
// only when there is one.
func PromptLine(label, fallback string) string {
	if fallback == "" {
		return label + ": "
	}
	return label + " [" + fallback + "]: "
}
