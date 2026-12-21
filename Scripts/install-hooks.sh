#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

chmod +x "$ROOT_DIR/.githooks/pre-commit"
git config core.hooksPath .githooks
echo "Installed git hooks from .githooks/"
