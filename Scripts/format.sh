#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=Scripts/resolve-developer-dir.sh
source "$ROOT_DIR/Scripts/resolve-developer-dir.sh"

swift format format \
  --in-place \
  --recursive \
  --configuration "$ROOT_DIR/.swift-format" \
  Package.swift Resources/generate-icon.swift Sources Tests

echo "Formatted package, icon generator, sources and tests."
