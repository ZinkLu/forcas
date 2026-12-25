#!/usr/bin/env bash
# Builds the offline CodeMirror editor bundle from Scripts/Editor into Sources/Forcas/Resources/Editor.
# With --check it builds into a temp directory and byte-compares generated outputs without mutating the tree.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Sources/Forcas/Resources/Editor"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/forcas-editor.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/src" "$STAGE/out"
cp "$ROOT"/Scripts/Editor/{editor.js,package.json,package-lock.json,build.mjs} "$STAGE/src/"
cd "$STAGE/src"
npm ci --ignore-scripts --no-audit --no-fund
node build.mjs "$STAGE/out"

for file in editor.js Licenses.txt; do
  test -s "$STAGE/out/$file"
done

if [[ "${1:-}" == --check ]]; then
  for file in editor.js Licenses.txt; do
    if ! cmp -s "$STAGE/out/$file" "$TARGET/$file"; then
      echo "The editor bundle ($file) is out of date. Run 'make editor' and commit the result." >&2
      exit 1
    fi
  done
  echo "The editor bundle matches its sources."
  exit 0
fi

mkdir -p "$TARGET"
cp "$STAGE/out/editor.js" "$TARGET/editor.js"
cp "$STAGE/out/Licenses.txt" "$TARGET/Licenses.txt"
echo "editor.js: $(wc -c < "$TARGET/editor.js") bytes, $(gzip -9c "$TARGET/editor.js" | wc -c) gzip"
