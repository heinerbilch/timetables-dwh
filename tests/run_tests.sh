#!/bin/bash
# ============================================================
# Test-Runner für timetables-dwh
#
# Usage:  ./tests/run_tests.sh
#
# Voraussetzung: PostgreSQL läuft lokal, pgTAP ist installiert.
# Legt die Test-Datenbank dwh_test an (falls nicht vorhanden),
# spielt tests/setup.sql ein und führt alle test_*.sql aus.
# ============================================================
set -euo pipefail

DB_HOST="${DB_HOST:-localhost}"
DB_USER="${DB_USER:-heiner}"
DB_NAME="${DB_NAME:-dwh_test}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"

# Test-DB anlegen (falls nicht vorhanden)
psql -h "$DB_HOST" -U "$DB_USER" -d postgres -tc \
    "SELECT 1 FROM pg_database WHERE datname = '$DB_NAME'" | grep -q 1 || \
    psql -h "$DB_HOST" -U "$DB_USER" -d postgres -c "CREATE DATABASE $DB_NAME"

# Setup einspielen
psql -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" -q -f "$SCRIPT_DIR/setup.sql"

# Alle Tests ausführen
echo "=== pgTAP Tests ==="
psql -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" -f "$SCRIPT_DIR"/test_*.sql
