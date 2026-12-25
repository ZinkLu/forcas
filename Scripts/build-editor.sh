#!/usr/bin/env bash
# Builds the offline CodeMirror editor bundle from Web/editor into Sources/Forcas/Resources/Editor.
# With --check it builds into a temp directory and byte-compares generated outputs without mutating the tree.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Sources/Forcas/Resources/Editor"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-editor.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/Web/canvas/src" "$STAGE/Web/editor" "$STAGE/Web/shared" "$STAGE/out"
cp "$ROOT/Web/package.json" "$ROOT/Web/package-lock.json" "$ROOT/Web/tsconfig.base.json" "$STAGE/Web/"
cp "$ROOT/Web/canvas/package.json" "$STAGE/Web/canvas/"
cp "$ROOT/Web/canvas/src/tokens.css" "$STAGE/Web/canvas/src/tokens.css"
cp -R "$ROOT/Web/shared/." "$STAGE/Web/shared/"

cd "$ROOT/Web/editor"
cp -R src index.html package.json tsconfig.json tsconfig.node.json vite.config.ts "$STAGE/Web/editor/"

cd "$STAGE/Web"
npm ci --ignore-scripts --no-audit --no-fund
npm --workspace=forcas-shared run --silent types
npm --workspace=forcas-editor run --silent types
OUT="$STAGE/out" DEPS_MANIFEST="$STAGE/editor.deps.json" npm --workspace=forcas-editor run --silent build
cp editor/index.html "$STAGE/out/index.html"
node shared/licenses.mjs \
  "Third-party software in the code editor" \
  "$STAGE/out/Licenses.txt" \
  "$STAGE/editor.deps.json"

for file in index.html editor.js editor.css Licenses.txt; do
  test -s "$STAGE/out/$file"
done

if [[ "${1:-}" == --check ]]; then
  diff -rq "$STAGE/out" "$TARGET" || {
    echo "The editor bundle is out of date. Run 'make editor' and commit the result." >&2
    exit 1
  }
  echo "The editor bundle matches its sources."
  exit 0
fi

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp "$STAGE/out/"* "$TARGET/"
echo "editor.js: $(wc -c < "$TARGET/editor.js") bytes, $(gzip -9c "$TARGET/editor.js" | wc -c) gzip"
echo "editor.css: $(wc -c < "$TARGET/editor.css") bytes, $(gzip -9c "$TARGET/editor.css" | wc -c) gzip"
