#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-editor.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
cp "$ROOT"/Scripts/Editor/{editor.js,package.json,package-lock.json,build.mjs} "$STAGE/"
cd "$STAGE"
npm ci --ignore-scripts --no-audit --no-fund
node build.mjs "$ROOT/Sources/Forcas/Resources/Editor"
