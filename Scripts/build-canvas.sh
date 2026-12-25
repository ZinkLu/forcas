#!/usr/bin/env bash
# Builds the chat page from Scripts/Canvas into the resources of ForcasChatUI.
# With --check it only compares, so a stale product never ships.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Sources/ForcasChatUI/Resources/Canvas"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-canvas.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/page/test"
cd "$ROOT/Scripts/Canvas"
cp -R code scripts src index.html dev-entry.ts package.json package-lock.json tsconfig.json tsconfig.node.json vite.config.ts vite.dev.config.ts "$STAGE/page/"
cp test/swift-samples.ts test/action-samples.ts "$STAGE/page/test/"
cd "$STAGE/page"
npm ci --ignore-scripts --no-audit --no-fund
npm run --silent types
OUT="$STAGE/out" npm run --silent build
cp index.html "$STAGE/out/index.html"
node scripts/licenses.mjs "$STAGE/out/Licenses.txt"
for file in index.html chat.js chat.css code.js Licenses.txt; do
  test -s "$STAGE/out/$file"
done

if [[ "${1:-}" == --check ]]; then
  diff -rq "$STAGE/out" "$TARGET" || {
    echo "The chat page is out of date. Run 'make canvas' and commit the result." >&2
    exit 1
  }
  echo "The chat page matches its sources."
  exit 0
fi
# The old page stays until the new one is complete.
rm -rf "$TARGET"
mkdir -p "$TARGET"
cp "$STAGE/out/"* "$TARGET/"
for file in chat.js code.js; do
  echo "$file: $(wc -c < "$TARGET/$file") bytes, $(gzip -9c "$TARGET/$file" | wc -c) gzip"
done
