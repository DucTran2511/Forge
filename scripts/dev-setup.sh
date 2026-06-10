#!/usr/bin/env bash
# dev-setup.sh — Set up local development environment for Forge.
#
# Prerequisites:
#   - Go 1.23+
#   - PostgreSQL 16+
#   - golang-migrate CLI
#
# Usage:
#   ./scripts/dev-setup.sh

set -euo pipefail

echo "==> Checking prerequisites..."

command -v go >/dev/null 2>&1 || { echo "ERROR: Go is not installed"; exit 1; }
command -v psql >/dev/null 2>&1 || { echo "ERROR: PostgreSQL client is not installed"; exit 1; }

echo "  Go: $(go version)"
echo "  psql: $(psql --version)"

DB_NAME="forge_dev"
DATABASE_URL="postgres://localhost:5432/${DB_NAME}?sslmode=disable"

echo ""
echo "==> Creating database '${DB_NAME}' (if not exists)..."
createdb "${DB_NAME}" 2>/dev/null || echo "  Database already exists."

echo ""
echo "==> Running migrations..."
if command -v migrate >/dev/null 2>&1; then
    migrate -path migrations -database "${DATABASE_URL}" up
    echo "  Migrations applied."
else
    echo "  SKIP: golang-migrate CLI not found. Install with:"
    echo "    go install -tags 'postgres' github.com/golang-migrate/migrate/v4/cmd/migrate@latest"
fi

echo ""
echo "==> Installing Go dependencies..."
go mod download

echo ""
echo "==> Done. Set your environment:"
echo "  export DATABASE_URL=${DATABASE_URL}"
echo ""
echo "  Then run: make dev"
