#!/usr/bin/env bash
# Builds the chat page from Web/canvas into the resources of ForcasChatUI.
# With --check it only compares, so a stale product never ships.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Sources/ForcasChatUI/Resources/Canvas"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-canvas.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/Web/canvas/test" "$STAGE/Web/editor" "$STAGE/Web/shared"
cp "$ROOT/Web/package.json" "$ROOT/Web/package-lock.json" "$ROOT/Web/tsconfig.base.json" "$STAGE/Web/"
cp "$ROOT/Web/editor/package.json" "$STAGE/Web/editor/"
cp -R "$ROOT/Web/shared/." "$STAGE/Web/shared/"

cd "$ROOT/Web/canvas"
cp -R code src index.html dev-entry.ts package.json tsconfig.json tsconfig.node.json vite.config.ts vite.dev.config.ts "$STAGE/Web/canvas/"
cp test/swift-samples.ts test/action-samples.ts "$STAGE/Web/canvas/test/"

cd "$STAGE/Web"
npm ci --ignore-scripts --no-audit --no-fund
npm --workspace=forcas-shared run --silent types
npm --workspace=forcas-canvas run --silent types
OUT="$STAGE/out" DEPS_MANIFEST="$STAGE/chat.deps.json" npm --workspace=forcas-canvas exec -- vite build
OUT="$STAGE/out" PART=code DEPS_MANIFEST="$STAGE/code.deps.json" npm --workspace=forcas-canvas exec -- vite build
OUT="$STAGE/out" PART=find DEPS_MANIFEST="$STAGE/find.deps.json" npm --workspace=forcas-canvas exec -- vite build
cp canvas/index.html "$STAGE/out/index.html"
node shared/licenses.mjs \
  "Third-party software in the chat canvas" \
  "$STAGE/out/Licenses.txt" \
  "$STAGE/chat.deps.json" \
  "$STAGE/code.deps.json" \
  "$STAGE/find.deps.json"
for file in index.html chat.js chat.css code.js find.js Licenses.txt; do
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
for file in chat.js code.js find.js; do
  echo "$file: $(wc -c < "$TARGET/$file") bytes, $(gzip -9c "$TARGET/$file" | wc -c) gzip"
done
