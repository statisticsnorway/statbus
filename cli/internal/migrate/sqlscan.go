package migrate

import (
	"strings"
	"unicode"
)

// sqlUnit is one unit psql executes from a migration file: an SQL statement (its text up to and
// including the terminating semicolon, or to the end of the file) or a backslash meta-command line.
// Start and End are byte offsets into the file, so a unit can be located and text inserted before it.
type sqlUnit struct {
	Start, End int
	Meta       bool
	Text       string
}

// keyword returns the unit's first SQL word in upper case ("" for a meta-command or an empty unit).
func (u sqlUnit) keyword() string {
	if u.Meta {
		return ""
	}
	fields := strings.Fields(stripLeadingComments(u.Text))
	if len(fields) == 0 {
		return ""
	}
	return strings.ToUpper(strings.TrimRight(fields[0], ";"))
}

// secondKeyword returns the unit's second SQL word in upper case.
func (u sqlUnit) secondKeyword() string {
	fields := strings.Fields(stripLeadingComments(u.Text))
	if len(fields) < 2 {
		return ""
	}
	return strings.ToUpper(strings.TrimRight(fields[1], ";"))
}

func stripLeadingComments(s string) string {
	for {
		s = strings.TrimLeftFunc(s, unicode.IsSpace)
		switch {
		case strings.HasPrefix(s, "--"):
			if i := strings.IndexByte(s, '\n'); i >= 0 {
				s = s[i+1:]
			} else {
				return ""
			}
		case strings.HasPrefix(s, "/*"):
			if i := strings.Index(s, "*/"); i >= 0 {
				s = s[i+2:]
			} else {
				return ""
			}
		default:
			return s
		}
	}
}

// scanPsqlUnits splits a migration file the way psql's lexer does for the constructs migrations
// use: quoted strings (”, E”, ""), dollar quotes, -- and nested /* */ comments, parentheses
// (a semicolon inside them does not end a statement) and backslash meta-commands (to the end of
// their line; \g, \gset and \gexec end the statement before them). Units holding only whitespace
// and comments are dropped. CREATE ... BEGIN ATOMIC bodies are not tracked; transactionShape
// rejects a file using them.
func scanPsqlUnits(src string) []sqlUnit {
	var units []sqlUnit
	start := 0
	depth := 0
	emit := func(end int, meta bool) {
		text := src[start:end]
		if meta || strings.TrimSpace(stripLeadingComments(text)) != "" {
			units = append(units, sqlUnit{Start: start, End: end, Meta: meta, Text: text})
		}
		start = end
	}
	i := 0
	for i < len(src) {
		c := src[i]
		switch {
		case c == '-' && i+1 < len(src) && src[i+1] == '-':
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case c == '/' && i+1 < len(src) && src[i+1] == '*':
			nest := 0
			for i < len(src) {
				if src[i] == '/' && i+1 < len(src) && src[i+1] == '*' {
					nest++
					i += 2
					continue
				}
				if src[i] == '*' && i+1 < len(src) && src[i+1] == '/' {
					nest--
					i += 2
					if nest == 0 {
						break
					}
					continue
				}
				i++
			}
		case c == '\'':
			escapes := i > 0 && (src[i-1] == 'E' || src[i-1] == 'e') && (i < 2 || !isIdentChar(src[i-2]))
			i++
			for i < len(src) {
				if escapes && src[i] == '\\' {
					i += 2
					continue
				}
				if src[i] == '\'' {
					if i+1 < len(src) && src[i+1] == '\'' {
						i += 2
						continue
					}
					break
				}
				i++
			}
			i++
		case c == '"':
			i++
			for i < len(src) && src[i] != '"' {
				i++
			}
			i++
		case c == '$' && (i == 0 || !isIdentChar(src[i-1])):
			j := i + 1
			for j < len(src) && isIdentChar(src[j]) && (j != i+1 || src[j] < '0' || src[j] > '9') {
				j++
			}
			if j < len(src) && src[j] == '$' {
				tag := src[i : j+1]
				if k := strings.Index(src[j+1:], tag); k >= 0 {
					i = j + 1 + k + len(tag)
				} else {
					i = len(src)
				}
			} else {
				i++
			}
		case c == '(':
			depth++
			i++
		case c == ')':
			if depth > 0 {
				depth--
			}
			i++
		case c == ';' && depth == 0:
			i++
			emit(i, false)
		case c == '\\':
			lineEnd := strings.IndexByte(src[i:], '\n')
			end := len(src)
			if lineEnd >= 0 {
				end = i + lineEnd + 1
			}
			// The statement before a meta-command on the same unit ends there.
			if strings.TrimSpace(stripLeadingComments(src[start:i])) != "" {
				emit(i, false)
			} else {
				start = i
			}
			i = end
			emit(i, true)
		default:
			i++
		}
	}
	if start < len(src) {
		emit(len(src), false)
	}
	return units
}

func isIdentChar(b byte) bool {
	return b == '_' || b >= '0' && b <= '9' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b >= 0x80
}
