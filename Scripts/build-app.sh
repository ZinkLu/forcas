#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=Scripts/resolve-developer-dir.sh
source "$ROOT_DIR/Scripts/resolve-developer-dir.sh"

VERSION="${FORCAS_VERSION:-$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected a numeric FORCAS_VERSION like 0.1.0." >&2
  exit 1
fi
MIN_MACOS_MAJOR="$(sed -nE 's/.*\.macOS\(\.v([0-9]+)\).*/\1/p' "$ROOT_DIR/Package.swift" | head -n 1)"
if [[ ! "$MIN_MACOS_MAJOR" =~ ^[0-9]+$ ]]; then
  echo "Could not determine minimum macOS version from Package.swift." >&2
  exit 1
fi
MIN_MACOS="${MIN_MACOS_MAJOR}.0"
CONFIG="${1:-release}"
BUILD_NUMBER="${FORCAS_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "FORCAS_BUILD_NUMBER must be a numeric build identifier." >&2
  exit 1
fi
CODESIGN_IDENTITY="${SIGN_IDENTITY:-${CODESIGN_IDENTITY:--}}"

swift build -c "$CONFIG" -Xswiftc -warnings-as-errors --product Forcas

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/Forcas"
APP_DIR="$ROOT_DIR/dist/Forcas.app"

linked_libraries="$(otool -L "$BIN_PATH")"
if [[ "$linked_libraries" == *QuickLookUI* ]]; then
  echo "Unexpected QuickLookUI linkage in the Forcas executable." >&2
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Forcas"
RESOURCES="$BIN_DIR/Forcas_Forcas.bundle"
for component in Assets Editor; do
  source_dir="$RESOURCES/Contents/Resources/$component"
  [[ -d "$source_dir" ]] || source_dir="$RESOURCES/$component"
  ditto "$source_dir" "$APP_DIR/Contents/Resources/$component"
done
CHAT_RESOURCES="$BIN_DIR/Forcas_ForcasChatUI.bundle"
render_src="$CHAT_RESOURCES/Contents/Resources/Render"
[[ -d "$render_src" ]] || render_src="$CHAT_RESOURCES/Render"
ditto "$render_src" "$APP_DIR/Contents/Resources/Render"
for script in katex.min.js mermaid.min.js mermaid-host.js; do
  test -s "$APP_DIR/Contents/Resources/Render/$script"
  cmp "$ROOT_DIR/Sources/ForcasChatUI/Resources/Render/$script" \
    "$APP_DIR/Contents/Resources/Render/$script"
done
canvas_src="$CHAT_RESOURCES/Contents/Resources/Canvas"
[[ -d "$canvas_src" ]] || canvas_src="$CHAT_RESOURCES/Canvas"
ditto "$canvas_src" "$APP_DIR/Contents/Resources/Canvas"
for file in index.html chat.js chat.css code.js find.js Licenses.txt; do
  test -s "$APP_DIR/Contents/Resources/Canvas/$file"
  cmp "$ROOT_DIR/Sources/ForcasChatUI/Resources/Canvas/$file" \
    "$APP_DIR/Contents/Resources/Canvas/$file"
done
test -s "$APP_DIR/Contents/Resources/Editor/editor.js"
test -s "$APP_DIR/Contents/Resources/Editor/editor.css"
test -s "$APP_DIR/Contents/Resources/Editor/index.html"
test -s "$APP_DIR/Contents/Resources/Editor/Licenses.txt"
for agent in codex claude copilot; do
  test -s "$APP_DIR/Contents/Resources/Assets/$agent.svg"
done
mascots="$APP_DIR/Contents/Resources/Assets/BotMascots"
test -s "$mascots/ORCA-MASCOTS-LICENSE.txt"
for source in "$ROOT_DIR"/Sources/Forcas/Resources/Assets/BotMascots/*.webp; do
  cmp "$source" "$mascots/$(basename "$source")"
done
test -s "$APP_DIR/Contents/Resources/Assets/LUCIDE-LICENSE.txt"
test -s "$APP_DIR/Contents/Resources/Assets/MATERIAL-ICON-THEME-LICENSE.txt"
chmod +x "$APP_DIR/Contents/MacOS/Forcas"
swift -swift-version 6 -warnings-as-errors "$ROOT_DIR/Resources/generate-icon.swift" \
  "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Resources/ThirdPartyNotices.txt" "$APP_DIR/Contents/Resources/ThirdPartyNotices.txt"

sed \
  -e "s/__VERSION__/$VERSION/g" \
  -e "s/__BUILD_NUMBER__/$BUILD_NUMBER/g" \
  -e "s/__MIN_MACOS__/$MIN_MACOS/g" \
  "$ROOT_DIR/Config/Info.plist.template" > "$APP_DIR/Contents/Info.plist"

plutil -lint "$APP_DIR/Contents/Info.plist"
STAMPED_MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP_DIR/Contents/Info.plist")"
if [[ "$STAMPED_MIN_MACOS" != "$MIN_MACOS" ]]; then
  echo "Info.plist LSMinimumSystemVersion ($STAMPED_MIN_MACOS) does not match Package.swift ($MIN_MACOS)." >&2
  exit 1
fi
sign_args=(--force --deep)
if [[ "$CODESIGN_IDENTITY" == "Developer ID Application:"* ]]; then
  sign_args+=(--options runtime --timestamp)
fi
codesign "${sign_args[@]}" --entitlements "$ROOT_DIR/Config/Forcas.entitlements" --sign "$CODESIGN_IDENTITY" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Built & verified standalone app: $APP_DIR (v$VERSION #$BUILD_NUMBER)"
