#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=Scripts/resolve-developer-dir.sh
source "$ROOT_DIR/Scripts/resolve-developer-dir.sh"

echo "==> Running swift-format lint (--strict)"
swift format lint \
  --strict \
  --recursive \
  --configuration "$ROOT_DIR/.swift-format" \
  Package.swift Resources/generate-icon.swift Sources Tests

"$ROOT_DIR/Scripts/check-architecture.sh"

echo "Lint passed with zero diagnostics."
