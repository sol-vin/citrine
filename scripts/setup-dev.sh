#!/usr/bin/env bash
# Citrine PlayStation 2 Developer Environment Setup Script (Linux / macOS / WSL)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo "======================================================================"
echo " Citrine PS2 Toolkit - Developer Environment Setup"
echo " Repo Root: $REPO_ROOT"
echo "======================================================================"

if [ -f "$REPO_ROOT/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.env"
  set +a
fi

command -v crystal >/dev/null 2>&1 || { echo "Error: crystal is required."; exit 1; }
command -v shards  >/dev/null 2>&1 || { echo "Error: shards is required."; exit 1; }

echo "[1/2] Installing Crystal shards..."
shards install --ignore-crystal-version

echo "[2/2] Building bin/citrine..."
mkdir -p bin
crystal build src/citrine.cr -o bin/citrine --no-debug

echo "[OK] Built $(./bin/citrine version)"
