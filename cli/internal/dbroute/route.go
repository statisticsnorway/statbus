// Package dbroute resolves the server-internal PostgreSQL endpoint.
package dbroute

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
)

// Resolve reloads .env on every call, including after recovery regenerates it.
func Resolve(projDir string) (host, port string, err error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", "", fmt.Errorf("load .env: %w", err)
	}
	return FromFile(f)
}

// FromFile rejects missing internal endpoints rather than falling back to SITE_DOMAIN.
//
// STATBUS_DB_HOST and STATBUS_DB_PORT, when both are set in the process
// environment, name the database as seen from inside the container network:
// sb running in a one-off container of the db image (Compose
// `docker compose run --rm db sb ...`, the Kubernetes migrate Job) reaches
// the database as db:5432, not through the host-bound address in .env.
// The runtime that starts the container sets them; a host shell never does.
func FromFile(f *dotenv.File) (host, port string, err error) {
	envHost, envPort := os.Getenv("STATBUS_DB_HOST"), os.Getenv("STATBUS_DB_PORT")
	if envHost != "" || envPort != "" {
		if envHost == "" || envPort == "" {
			return "", "", fmt.Errorf("STATBUS_DB_HOST and STATBUS_DB_PORT must be set together (got host %q, port %q)", envHost, envPort)
		}
		return envHost, envPort, nil
	}
	host, ok := f.Get("CADDY_DB_BIND_ADDRESS")
	if !ok || host == "" {
		return "", "", fmt.Errorf("CADDY_DB_BIND_ADDRESS not found in .env — regenerate with: ./sb config generate")
	}
	port, ok = f.Get("CADDY_DB_PORT")
	if !ok || port == "" {
		return "", "", fmt.Errorf("CADDY_DB_PORT not found in .env — regenerate with: ./sb config generate")
	}
	return host, port, nil
}
