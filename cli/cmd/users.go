package cmd

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
)

var usersCmd = &cobra.Command{
	Use:     "users",
	Short:   "Manage StatBus users",
	GroupID: operationsGroupID,
}

var usersCreateCmd = &cobra.Command{
	Use:   "create",
	Short: "Create users from .users.yml",
	Long: `Reads .users.yml from the project directory and creates each user
via the public.user_create() database function.

Each entry in .users.yml should have:
  - email: user@example.com
  - display_name: User Name
  - password: secretpassword
  - role: admin_user | regular_user | restricted_user | external_user`,
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		if _, err := os.Stat(filepath.Join(projDir, ".users.yml")); os.IsNotExist(err) {
			return fmt.Errorf(".users.yml not found in %s", projDir)
		}
		return applyUsersYML(projDir)
	},
}

var usersShowPasswordCmd = &cobra.Command{
	Use:   "show-password <email>",
	Short: "Print a saved user's password to the terminal",
	Long: `Reads ~/statbus.users.yml, or the installation's .users.yml as a
fallback, and prints the saved password for one user to the controlling
terminal. Nothing goes to stdout or stderr, so the password never enters the
install log or a support bundle.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		return showSavedUserPassword(args[0])
	},
}

// savedUserPassword finds one user's saved password, preferring the
// operator-home file the installer writes and falling back to the
// installation's .users.yml. Email matching ignores case.
func savedUserPassword(email string) (string, error) {
	email = strings.TrimSpace(email)
	var paths []string
	if homePath, err := operatorUsersFilePath(); err == nil {
		paths = append(paths, homePath)
	}
	if projectPath := filepath.Join(config.ProjectDir(), ".users.yml"); len(paths) == 0 || projectPath != paths[0] {
		paths = append(paths, projectPath)
	}

	var existing, unreadable []string
	for _, path := range paths {
		data, err := os.ReadFile(path)
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			return "", fmt.Errorf("cannot read %s: %w", path, err)
		}
		existing = append(existing, path)
		users, err := parseUsersYAML(string(data))
		if err != nil {
			unreadable = append(unreadable, fmt.Sprintf("%s: %v", path, err))
			continue
		}
		for _, u := range users {
			if strings.EqualFold(u.email, email) {
				return u.password, nil
			}
		}
	}
	if len(existing) == 0 {
		return "", fmt.Errorf("no saved users file was found at %s", strings.Join(paths, " or "))
	}
	if len(unreadable) == len(existing) {
		return "", fmt.Errorf("the saved users file cannot be read: %s", strings.Join(unreadable, "; "))
	}
	return "", fmt.Errorf("user %s was not found in %s", email, strings.Join(existing, " or "))
}

// showSavedUserPassword writes the saved password to the controlling terminal
// only. install.sh tees stdout and stderr into the install log, so this
// command refuses rather than write a secret into that captured stream.
func showSavedUserPassword(email string) error {
	password, err := savedUserPassword(email)
	if err != nil {
		return err
	}
	tty, err := openPasswordTerminal()
	if err != nil {
		return fmt.Errorf("cannot show the password: no controlling terminal is available")
	}
	defer func() { _ = tty.Close() }()
	if _, err := fmt.Fprintln(tty, password); err != nil {
		return fmt.Errorf("cannot write the password to the terminal: %w", err)
	}
	return nil
}

// applyUsersYML reads .users.yml and upserts each entry via
// public.user_create(). Caller is responsible for checking that the file
// exists when missing-is-an-error semantics are wanted; this function
// returns an error from os.ReadFile when the file is absent.
//
// Used by `./sb users create` and by restoreLocal as a post-restore step
// so the operator can sign in with their .users.yml password again after a
// restore replaced auth.user with a foreign deployment's rows.
func applyUsersYML(projDir string) error {
	if err := ensureJWTSecret(projDir); err != nil {
		return fmt.Errorf("ensure JWT secret: %w", err)
	}

	data, err := os.ReadFile(filepath.Join(projDir, ".users.yml"))
	if err != nil {
		return fmt.Errorf("read .users.yml: %w", err)
	}

	sql, err := usersYAMLToSQL(string(data))
	if err != nil {
		return err
	}

	psqlArgs, env, err := migrate.PsqlArgs(projDir)
	if err != nil {
		return err
	}

	return runPsqlSQL(projDir, psqlArgs, env, sql)
}

// usersYAMLToSQL parses simple YAML user entries and generates SQL.
// Handles the basic format:
//
//   - email: user@example.com
//     display_name: User Name
//     password: secret
//     role: admin_user
func usersYAMLToSQL(yaml string) (string, error) {
	users, err := parseUsersYAML(yaml)
	if err != nil {
		return "", err
	}
	var sql string
	for _, u := range users {
		sql += fmt.Sprintf(
			"SELECT * FROM public.user_create(p_display_name => %s, p_email => %s, p_statbus_role => %s, p_password => %s);\n",
			pgQuote(u.displayName), pgQuote(u.email), pgQuote(u.role), pgQuote(u.password))
	}
	return sql, nil
}

type userEntry struct {
	email       string
	displayName string
	password    string
	role        string
}

// parseUsersYAML is the one reader of the users-file format. The installer
// uses it to count and validate a supplied file BEFORE install starts, so a
// file that would create nobody is refused up front (STATBUS-464), and
// usersYAMLToSQL uses it to apply the same entries.
func parseUsersYAML(yaml string) ([]userEntry, error) {
	var users []userEntry
	var current userEntry
	inEntry := false

	lines := splitLines(yaml)
	for _, line := range lines {
		trimmed := trimString(line)
		if trimmed == "" || trimmed[0] == '#' {
			continue
		}

		if len(trimmed) > 2 && trimmed[0] == '-' && trimmed[1] == ' ' {
			if inEntry {
				users = append(users, current)
			}
			current = userEntry{role: "regular_user"}
			inEntry = true
			trimmed = trimString(trimmed[2:])
		}

		key, val := parseYAMLKV(trimmed)
		switch key {
		case "email":
			current.email = val
		case "display_name":
			current.displayName = val
		case "password":
			current.password = val
		case "role":
			current.role = val
		}
	}
	if inEntry {
		users = append(users, current)
	}

	if len(users) == 0 {
		return nil, fmt.Errorf("no users found in .users.yml")
	}
	for _, u := range users {
		if u.email == "" || u.displayName == "" || u.password == "" {
			return nil, fmt.Errorf("user entry missing required fields (email, display_name, password)")
		}
	}
	return users, nil
}

// usersYAMLEntry renders one entry so parseUsersYAML reads back exactly the
// same values. That parser strips one pair of outer quotes and never
// unescapes, so a value is wrapped, never escaped: double quotes when it holds
// no quote or backslash (also valid YAML), single quotes when it holds no
// single quote, otherwise plain outer double quotes, which the parser still
// reads verbatim. Newlines cannot round-trip and are refused by the caller.
func usersYAMLEntry(u userEntry) string {
	q := func(s string) string {
		if !strings.ContainsAny(s, `"\`) {
			return `"` + s + `"`
		}
		if !strings.Contains(s, "'") {
			return "'" + s + "'"
		}
		return `"` + s + `"`
	}
	return fmt.Sprintf("- display_name: %s\n  email: %s\n  password: %s\n  role: %s\n", q(u.displayName), q(u.email), q(u.password), u.role)
}

func pgQuote(s string) string {
	// Escape single quotes by doubling them
	escaped := ""
	for _, c := range s {
		if c == '\'' {
			escaped += "''"
		} else {
			escaped += string(c)
		}
	}
	return "'" + escaped + "'"
}

func parseYAMLKV(line string) (string, string) {
	for i, c := range line {
		if c == ':' {
			key := trimString(line[:i])
			val := trimString(line[i+1:])
			// Strip quotes
			if len(val) >= 2 && ((val[0] == '"' && val[len(val)-1] == '"') || (val[0] == '\'' && val[len(val)-1] == '\'')) {
				val = val[1 : len(val)-1]
			}
			return key, val
		}
	}
	return line, ""
}

func splitLines(s string) []string {
	var lines []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '\n' {
			lines = append(lines, s[start:i])
			start = i + 1
		}
	}
	if start < len(s) {
		lines = append(lines, s[start:])
	}
	return lines
}

func trimString(s string) string {
	start := 0
	for start < len(s) && (s[start] == ' ' || s[start] == '\t' || s[start] == '\r') {
		start++
	}
	end := len(s)
	for end > start && (s[end-1] == ' ' || s[end-1] == '\t' || s[end-1] == '\r') {
		end--
	}
	return s[start:end]
}

func runPsqlSQL(projDir string, psqlArgs []string, env []string, sql string) error {
	// psqlArgs[0] is the command name (psql or docker), rest are prefix args
	if _, err := exec.LookPath(psqlArgs[0]); err != nil {
		return fmt.Errorf("could not save the administrator: %s not found: %w", psqlArgs[0], err)
	}
	// VERBOSITY=sqlstate makes psql report an error as its SQLSTATE only:
	// the cause without the message text, detail or statement, which could
	// echo the submitted secret.
	args := append(psqlArgs[1:], "-q", "-v", "ON_ERROR_STOP=on", "-v", "VERBOSITY=sqlstate")
	cmd, buildErr := migrate.Command(projDir, psqlArgs[0], args...)
	if buildErr != nil {
		return fmt.Errorf("construct users psql command: %w", buildErr)
	}
	cmd.Env = env
	cmd.Stdin = strings.NewReader(sql)
	// user_create returns a password column. Neither it nor SQL errors that
	// could echo the submitted SQL may enter the terminal or install log.
	var stderr strings.Builder
	cmd.Stdout = io.Discard
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("could not save the administrator (%s: %v%s); check the database and run the same install command again", psqlArgs[0], err, psqlSQLState(stderr.String()))
	}
	return nil
}

// psqlSQLState is ", SQLSTATE <code> (<name>)" for the first error psql
// reported with VERBOSITY=sqlstate, or "" when it reported none; a known
// code carries its condition name.
func psqlSQLState(stderr string) string {
	m := regexp.MustCompile(`ERROR:\s+([0-9A-Z]{5})\b`).FindStringSubmatch(stderr)
	if m == nil {
		return ""
	}
	names := map[string]string{"25006": "read_only_sql_transaction", "42P01": "undefined_table", "28P01": "invalid_password", "57P03": "cannot_connect_now", "3D000": "invalid_catalog_name"}
	if n, ok := names[m[1]]; ok {
		return ", SQLSTATE " + m[1] + " " + n
	}
	return ", SQLSTATE " + m[1]
}

// ensureJWTSecret loads the JWT secret from .env.credentials into auth.secrets.
// Idempotent — uses ON CONFLICT DO UPDATE.
func ensureJWTSecret(projDir string) error {
	credsPath := filepath.Join(projDir, ".env.credentials")
	creds, err := dotenv.Load(credsPath)
	if err != nil {
		return fmt.Errorf("load .env.credentials: %w", err)
	}
	jwtSecret, ok := creds.Get("JWT_SECRET")
	if !ok || jwtSecret == "" {
		return fmt.Errorf("JWT_SECRET not found in .env.credentials")
	}

	sql := fmt.Sprintf(`INSERT INTO auth.secrets (key, value, description)
VALUES ('jwt_secret', '%s', 'JWT signing secret')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = clock_timestamp();`,
		strings.ReplaceAll(jwtSecret, "'", "''"))

	psqlArgs, env, err := migrate.PsqlArgs(projDir)
	if err != nil {
		return err
	}
	return runPsqlSQL(projDir, psqlArgs, env, sql)
}

func init() {
	usersCmd.AddCommand(usersCreateCmd, usersShowPasswordCmd)
	rootCmd.AddCommand(usersCmd)
}
