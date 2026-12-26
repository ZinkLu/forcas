#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

fail() {
  echo "Architecture check failed: $1" >&2
  exit 1
}

echo "==> Checking architecture boundaries and repository hygiene"

# 1-3. Enforce strict Swift import whitelists across all production targets.
# Parses Swift comments and string literals accurately so embedded scripts do not
# false-positive, and catches access modifiers, attributes, and kind-qualified imports
# (e.g. `public import`, `internal import`, `@preconcurrency import`, `import struct ...`).
python3 - <<'PY'
import pathlib
import re
import sys

ALLOWED = {
    "OrcaProtocol": {"CryptoKit", "Darwin", "Foundation", "OSLog"},
    "ForcasCore": {
        "Combine",
        "CoreGraphics",
        "CryptoKit",
        "Darwin",
        "Foundation",
        "GhosttyVt",
        "Network",
        "OSLog",
        "Observation",
        "OrcaProtocol",
        "SQLite3",
        "ServiceManagement",
        "os",
    },
    "ForcasChatUI": {
        "AppKit",
        "CoreTransferable",
        "Foundation",
        "ImageIO",
        "OrcaProtocol",
        "QuartzCore",
        "SwiftUI",
        "UniformTypeIdentifiers",
        "WebKit",
        "os",
    },
}

FORBIDDEN_FORCAS = {"Security", "QuickLookUI"}

IMPORT_RE = re.compile(
    r"^\s*"
    r"(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|internal|fileprivate|private)\s+)?"
    r"import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func|actor)\s+)?"
    r"([A-Za-z_][A-Za-z0-9_]*)"
)


def strip_swift_strings_and_comments(source: str) -> str:
    """Replace Swift comments and string literal bodies with spaces while keeping line numbers."""
    out = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        # Line comment
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                i += 1
            continue
        # Block comment (Swift allows nesting)
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    if source[i] == "\n":
                        out.append("\n")
                    i += 1
            continue
        # Raw or regular string literals (#*"""..."""#* or #*"..."#*)
        if ch == "#" or ch == '"':
            hashes = 0
            j = i
            while j < n and source[j] == "#":
                hashes += 1
                j += 1
            if j < n and source[j] == '"':
                if source[j : j + 3] == '"""':
                    delim = '"""' + ("#" * hashes)
                    i = j + 3
                    out.append(" ")
                    while i < n:
                        if source.startswith(delim, i):
                            i += len(delim)
                            break
                        if source[i] == "\n":
                            out.append("\n")
                        i += 1
                    continue
                else:
                    delim = '"' + ("#" * hashes)
                    esc = "\\" + ("#" * hashes)
                    i = j + 1
                    out.append(" ")
                    while i < n:
                        if source.startswith(esc, i) and i + len(esc) < n:
                            if source[i + len(esc)] == "\n":
                                out.append("\n")
                            i += len(esc) + 1
                            continue
                        if source.startswith(delim, i):
                            i += len(delim)
                            break
                        if source[i] == "\n":
                            out.append("\n")
                        i += 1
                    continue
        out.append(ch)
        i += 1
    return "".join(out)


errors = []

for target, allowed in ALLOWED.items():
    root = pathlib.Path("Sources") / target
    for path in sorted(root.rglob("*.swift")):
        stripped = strip_swift_strings_and_comments(path.read_text(encoding="utf-8"))
        for lineno, line in enumerate(stripped.splitlines(), 1):
            match = IMPORT_RE.match(line)
            if not match:
                continue
            module = match.group(1)
            if module not in allowed:
                errors.append(
                    f"{path}:{lineno}: disallowed import '{module}' in {target} "
                    f"(allowed: {', '.join(sorted(allowed))})"
                )

forcas_root = pathlib.Path("Sources/Forcas")
for path in sorted(forcas_root.rglob("*.swift")):
    stripped = strip_swift_strings_and_comments(path.read_text(encoding="utf-8"))
    for lineno, line in enumerate(stripped.splitlines(), 1):
        match = IMPORT_RE.match(line)
        if not match:
            continue
        module = match.group(1)
        if module in FORBIDDEN_FORCAS:
            errors.append(f"{path}:{lineno}: forbidden import '{module}' in Forcas")

if errors:
    for err in errors:
        print(err, file=sys.stderr)
    sys.exit(1)
PY

if grep -rn 'Forcas_Forcas\.bundle' Sources/ForcasCore; then
  fail "Sources/ForcasCore must not hardcode shell resource bundle names."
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

# 8. Refuse tracked sensitive files and node_modules without pipe/SIGPIPE races under pipefail.
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked_files="$(git ls-files)"
  if grep -iE '(^|/)(pairing\.json|\.env(\..*)?|.*\.(p12|pem|key))$' <<< "$tracked_files"; then
    fail "Sensitive credential or key file is tracked by git."
  fi
  if grep -qE '(^|/)node_modules/' <<< "$tracked_files"; then
    fail "npm packages are tracked by git."
  fi
fi

# 9. Bundled web artifacts ship as built files. SwiftPM copies whatever is there, so a missing one would show an empty surface.
for file in index.html chat.js chat.css code.js find.js Licenses.txt; do
  if [[ ! -s "Sources/ForcasChatUI/Resources/Canvas/$file" ]]; then
    fail "Sources/ForcasChatUI/Resources/Canvas/$file is missing. Run 'make canvas'."
  fi
done
for file in index.html editor.js editor.css Licenses.txt; do
  if [[ ! -s "Sources/Forcas/Resources/Editor/$file" ]]; then
    fail "Sources/Forcas/Resources/Editor/$file is missing. Run 'make editor'."
  fi
done

echo "Architecture and hygiene checks passed."
