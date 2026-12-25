#!/usr/bin/env bash
# Builds the offline CodeMirror editor bundle from Web/editor into Sources/Forcas/Resources/Editor.
# With --check it builds into a temp directory and byte-compares generated outputs without mutating the tree.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Sources/Forcas/Resources/Editor"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-editor.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/Web/canvas" "$STAGE/Web/editor" "$STAGE/Web/shared" "$STAGE/out"
cp "$ROOT/Web/package.json" "$ROOT/Web/package-lock.json" "$ROOT/Web/tsconfig.base.json" "$STAGE/Web/"
cp "$ROOT/Web/canvas/package.json" "$STAGE/Web/canvas/"
cp -R "$ROOT/Web/shared/." "$STAGE/Web/shared/"
cp "$ROOT"/Web/editor/{editor.js,index.html,package.json,build.mjs} "$STAGE/Web/editor/"

cd "$STAGE/Web"
npm ci --ignore-scripts --no-audit --no-fund
cd "$STAGE/Web/editor"
node build.mjs "$STAGE/out"
cp index.html "$STAGE/out/index.html"

for file in index.html editor.js Licenses.txt; do
  test -s "$STAGE/out/$file"
done

if [[ "${1:-}" == --check ]]; then
  for file in index.html editor.js Licenses.txt; do
    if ! cmp -s "$STAGE/out/$file" "$TARGET/$file"; then
      echo "The editor bundle ($file) is out of date. Run 'make editor' and commit the result." >&2
      exit 1
    fi
  done
  echo "The editor bundle matches its sources."
  exit 0
fi

mkdir -p "$TARGET"
cp "$STAGE/out/index.html" "$TARGET/index.html"
cp "$STAGE/out/editor.js" "$TARGET/editor.js"
cp "$STAGE/out/Licenses.txt" "$TARGET/Licenses.txt"
echo "editor.js: $(wc -c < "$TARGET/editor.js") bytes, $(gzip -9c "$TARGET/editor.js" | wc -c) gzip"
