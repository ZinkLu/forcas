#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=Scripts/resolve-developer-dir.sh
source "$ROOT_DIR/Scripts/resolve-developer-dir.sh"

echo "==> Testing OrcaProtocol, ForcasCore, ForcasChatUI and Forcas (Swift 6)"
if [[ "$#" -eq 0 ]]; then
  swift test -Xswiftc -warnings-as-errors --skip ForcasPerformanceTests
else
  swift test -Xswiftc -warnings-as-errors "$@"
fi
