#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

fail() {
  echo "Architecture check failed: $1" >&2
  exit 1
}

echo "==> Checking architecture boundaries and repository hygiene"

# 1. OrcaProtocol import whitelist (no UI, Security, ServiceManagement, or Network).
if grep -rnE '^\s*import\s+(AppKit|SwiftUI|WebKit|Security|ServiceManagement|Network)\b' Sources/OrcaProtocol; then
  fail "Sources/OrcaProtocol must remain a pure protocol library."
fi

# 2. ForcasCore must stay UI-framework independent and not hardcode shell bundle names.
if grep -rnE '^\s*import\s+(AppKit|SwiftUI|WebKit)\b' Sources/ForcasCore; then
  fail "Sources/ForcasCore must not import AppKit, SwiftUI, or WebKit."
fi
if grep -rn 'Forcas_Forcas\.bundle' Sources/ForcasCore; then
  fail "Sources/ForcasCore must not hardcode shell resource bundle names."
fi

# 3. ForcasChatUI must never depend on ForcasCore.
if grep -rnE '^\s*import\s+ForcasCore\b' Sources/ForcasChatUI; then
  fail "Sources/ForcasChatUI must remain independent of ForcasCore."
fi

# 4. Forcas shell must not directly instantiate URLSession or child Process.
if grep -rnE '\b(URLSession|Process\s*\()' Sources/Forcas; then
  fail "Sources/Forcas must delegate networking and process spawning to ForcasCore."
fi

# 5. Forbid unsafe Swift 6 concurrency bypasses across all targets.
if grep -rnE '@unchecked\s+Sendable|nonisolated\s*\(\s*unsafe\s*\)' Sources; then
  fail "Do not introduce @unchecked Sendable or nonisolated(unsafe) in Sources/."
fi

# 6. Minimum macOS deployment version must have a single source of truth in Package.swift.
if ! grep -q '<string>__MIN_MACOS__</string>' Config/Info.plist.template; then
  fail "Config/Info.plist.template must derive LSMinimumSystemVersion from __MIN_MACOS__."
fi
if ! grep -qE '\.macOS\(\.v[0-9]+\)' Package.swift; then
  fail "Package.swift must declare a .macOS(.vXX) minimum deployment target."
fi

# 7. Ensure AGENTS.md documents every production source target in Package.swift.
for target in OrcaProtocol ForcasCore ForcasChatUI Forcas; do
  if ! grep -q "Sources/$target/" AGENTS.md; then
    fail "AGENTS.md is missing target boundary documentation for Sources/$target/."
  fi
done

# 8. Refuse tracked sensitive files.
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git ls-files | grep -iE '(^|/)(pairing\.json|\.env(\..*)?|.*\.(p12|pem|key))$'; then
    fail "Sensitive credential or key file is tracked by git."
  fi
fi

# 9. The chat page ships as built files. SwiftPM copies whatever is there, so a missing one would show an empty chat.
for file in index.html chat.js chat.css code.js Licenses.txt; do
  if [[ ! -s "Sources/ForcasChatUI/Resources/Canvas/$file" ]]; then
    fail "Sources/ForcasChatUI/Resources/Canvas/$file is missing. Run 'make canvas'."
  fi
done
if git ls-files | grep -qE '(^|/)node_modules/'; then
  fail "npm packages are tracked by git."
fi

echo "Architecture and hygiene checks passed."
