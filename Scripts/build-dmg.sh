#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${FORCAS_VERSION:-$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected a numeric FORCAS_VERSION like 0.1.0." >&2
  exit 1
fi
ARCH="$(uname -m)"
APP_DIR="$ROOT_DIR/dist/Forcas.app"
DMG_PATH="$ROOT_DIR/dist/Forcas-${VERSION}-${ARCH}.dmg"

if [[ ! -d "$APP_DIR" ]]; then
  echo "Missing $APP_DIR — run ./Scripts/build-app.sh first." >&2
  exit 1
fi

plist="$APP_DIR/Contents/Info.plist"
if [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" != "$VERSION" ||
      ( -n "${FORCAS_BUILD_NUMBER:-}" && "$(plutil -extract CFBundleVersion raw "$plist")" != "$FORCAS_BUILD_NUMBER" ) ]]; then
  echo "App version or build number mismatch. Rebuild with make dmg." >&2
  exit 1
fi

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/Forcas-DMG.XXXXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
STAGING="$TEMP_DIR/volume"
IMAGE="$TEMP_DIR/Forcas.dmg"
mkdir "$STAGING"
cp -R "$APP_DIR" "$STAGING/Forcas.app"
ln -s /Applications "$STAGING/Applications"

# Apple moved folder-based image creation to diskutil. Older systems still use hdiutil.
if diskutil image create from --help >/dev/null 2>&1; then
  diskutil image create from --volumeName Forcas --format UDZO "$STAGING" "$IMAGE" >/dev/null
else
  hdiutil create -volname Forcas -srcfolder "$STAGING" -format UDZO "$IMAGE" >/dev/null
fi

test -s "$IMAGE"
identity="${SIGN_IDENTITY:-${CODESIGN_IDENTITY:--}}"
if [[ "$identity" == "Developer ID Application:"* ]]; then
  codesign --force --timestamp --sign "$identity" "$IMAGE"
  codesign --verify --strict "$IMAGE"
fi
hdiutil verify "$IMAGE" >/dev/null
mv -f "$IMAGE" "$DMG_PATH"
echo "Built and verified DMG: $DMG_PATH"
