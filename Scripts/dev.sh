#!/usr/bin/env bash
# Hot-reload development supervisor for Forcas v4:
#   - React chat canvas served via Vite HMR (instant CSS/TSX updates, zero Swift rebuild)
#   - Native Swift/SwiftUI built incrementally (Debug) into lightweight .build/dev/Forcas.app
#   - Automatic state snapshot + seamless hot-restart on successful builds (build failure keeps old app alive)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=Scripts/resolve-developer-dir.sh
source "$ROOT_DIR/Scripts/resolve-developer-dir.sh"

DEV_DIR="$ROOT_DIR/.build/dev"
APP_DIR="$DEV_DIR/Forcas.app"
APP_BIN="$APP_DIR/Contents/MacOS/Forcas"
RUN_DIR="$DEV_DIR/run.$$"
EVENT_FIFO="$RUN_DIR/events.fifo"
STATE_FILE="${FORCAS_DEV_STATE_FILE:-$DEV_DIR/dev-state.json}"
VITE_START_PORT="${FORCAS_DEV_PORT:-5173}"
WATCHER_PREF="${FORCAS_DEV_WATCHER:-auto}"
CANVAS_DIR="$ROOT_DIR/Scripts/Canvas"
VITE_BIN="$CANVAS_DIR/node_modules/vite/bin/vite.js"

VITE_PID=""
WATCHER_PID=""
FORCAS_PID=""
CLEANED_UP=0
BIN_DIR=""
BIN_PATH=""
CANVAS_URL=""
WATCHER_LABEL=""

log() {
  printf '[dev %s] %s\n' "$(date +%H:%M:%S)" "$*"
}

now_ms() {
  python3 -c 'import time; print(int(time.time() * 1000))'
}

format_ms() {
  python3 -c 'import sys; ms = int(sys.argv[1]); print(f"{ms / 1000:.2f}s" if ms >= 1000 else f"{ms}ms")' "$1"
}

find_free_port() {
  python3 - "$1" <<'PY'
import socket, sys
start = int(sys.argv[1])
for port in range(start, start + 100):
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(("127.0.0.1", port))
            print(port)
            sys.exit(0)
        except OSError:
            continue
sys.exit(1)
PY
}

wait_for_vite() {
  local url="$1"
  local attempts=0
  local max_attempts=200
  while (( attempts < max_attempts )); do
    if [[ -n "$VITE_PID" ]] && ! kill -0 "$VITE_PID" 2>/dev/null; then
      log "Vite dev server exited unexpectedly." >&2
      return 1
    fi
    if python3 - "$url" <<'PY' >/dev/null 2>&1
import sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=0.5) as r:
    sys.exit(0 if r.status == 200 else 1)
PY
    then
      return 0
    fi
    sleep 0.1
    attempts=$((attempts + 1))
  done
  log "Timed out waiting for Vite dev server at $url" >&2
  return 1
}

ensure_canvas_deps() {
  if [[ ! -f "$VITE_BIN" ]]; then
    log "Installing Canvas dev dependencies (npm ci --ignore-scripts)..."
    (cd "$CANVAS_DIR" && npm ci --ignore-scripts --no-audit --no-fund)
  fi
}

start_vite() {
  local port
  port="$(find_free_port "$VITE_START_PORT")"
  CANVAS_URL="http://127.0.0.1:${port}/"
  log "Starting Vite HMR server at $CANVAS_URL"
  PORT="$port" node "$VITE_BIN" \
    --config "$CANVAS_DIR/vite.dev.config.ts" \
    --host 127.0.0.1 \
    --port "$port" \
    --strictPort &
  VITE_PID=$!
}

prepare_dev_app_skeleton() {
  mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

  # Symlink resource folders directly to Sources/ so asset edits need no copying and assembly stays instant.
  ln -sfn "$ROOT_DIR/Sources/Forcas/Resources/Assets" "$APP_DIR/Contents/Resources/Assets"
  ln -sfn "$ROOT_DIR/Sources/Forcas/Resources/Editor" "$APP_DIR/Contents/Resources/Editor"
  ln -sfn "$ROOT_DIR/Sources/ForcasChatUI/Resources/Render" "$APP_DIR/Contents/Resources/Render"
  ln -sfn "$ROOT_DIR/Sources/ForcasChatUI/Resources/Canvas" "$APP_DIR/Contents/Resources/Canvas"
  ln -sfn "$ROOT_DIR/Resources/ThirdPartyNotices.txt" "$APP_DIR/Contents/Resources/ThirdPartyNotices.txt"

  # Reuse cached icon if a release app already built one; skip slow iconutil generation in dev mode.
  if [[ ! -f "$APP_DIR/Contents/Resources/AppIcon.icns" && -f "$ROOT_DIR/dist/Forcas.app/Contents/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/dist/Forcas.app/Contents/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
  fi

  local plist="$APP_DIR/Contents/Info.plist"
  if [[ ! -f "$plist" \
    || "$ROOT_DIR/VERSION" -nt "$plist" \
    || "$ROOT_DIR/Package.swift" -nt "$plist" \
    || "$ROOT_DIR/Config/Info.plist.template" -nt "$plist" ]]; then
    local version min_macos_major min_macos build_number
    version="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
    min_macos_major="$(sed -nE 's/.*\.macOS\(\.v([0-9]+)\).*/\1/p' "$ROOT_DIR/Package.swift" | head -n 1)"
    min_macos="${min_macos_major:-14}.0"
    build_number="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
    sed \
      -e "s/__VERSION__/$version/g" \
      -e "s/__BUILD_NUMBER__/$build_number/g" \
      -e "s/__MIN_MACOS__/$min_macos/g" \
      "$ROOT_DIR/Config/Info.plist.template" > "$plist"
  fi
}

sync_dev_binary() {
  if [[ -z "$BIN_PATH" ]]; then
    BIN_DIR="$(swift build --show-bin-path)"
    BIN_PATH="$BIN_DIR/Forcas"
  fi
  # Atomic replace via temp file ensures a fresh inode so macOS Apple Silicon never hits stale CS cache.
  local tmp_bin="$APP_DIR/Contents/MacOS/.Forcas.$$.tmp"
  cp "$BIN_PATH" "$tmp_bin"
  chmod +x "$tmp_bin"
  codesign --force --sign - --entitlements "$ROOT_DIR/Config/Forcas.entitlements" "$tmp_bin" >/dev/null 2>&1 || true
  mv -f "$tmp_bin" "$APP_BIN"
}

stop_forcas() {
  local sig="${1:-USR1}"
  if [[ -z "$FORCAS_PID" ]]; then return; fi
  if kill -0 "$FORCAS_PID" 2>/dev/null; then
    kill "-$sig" "$FORCAS_PID" 2>/dev/null || true
    local waited=0
    while kill -0 "$FORCAS_PID" 2>/dev/null && (( waited < 120 )); do
      sleep 0.025
      waited=$((waited + 1))
    done
    if kill -0 "$FORCAS_PID" 2>/dev/null; then
      if [[ "$sig" != "TERM" ]]; then
        kill -TERM "$FORCAS_PID" 2>/dev/null || true
        waited=0
        while kill -0 "$FORCAS_PID" 2>/dev/null && (( waited < 40 )); do
          sleep 0.025
          waited=$((waited + 1))
        done
      fi
      if kill -0 "$FORCAS_PID" 2>/dev/null; then
        kill -KILL "$FORCAS_PID" 2>/dev/null || true
      fi
    fi
  fi
  wait "$FORCAS_PID" 2>/dev/null || true
  FORCAS_PID=""
}

start_forcas() {
  FORCAS_DEV_CANVAS_URL="$CANVAS_URL" \
  FORCAS_DEV_STATE_FILE="$STATE_FILE" \
    "$APP_BIN" &
  FORCAS_PID=$!
}

start_python_watcher() {
  WATCHER_LABEL="python3 (200ms poll, 250ms debounce)"
  python3 -u - "$ROOT_DIR" "$EVENT_FIFO" <<'PY' &
import os, signal, sys, time

root = os.path.realpath(sys.argv[1])
fifo_path = sys.argv[2]

stop = False
def on_sig(_signum, _frame):
    global stop
    stop = True

signal.signal(signal.SIGTERM, on_sig)
signal.signal(signal.SIGINT, on_sig)

EXCLUDED_DIRS = {".git", ".build", "dist", "node_modules"}
CANVAS_RES_REL = os.path.normpath("Sources/ForcasChatUI/Resources/Canvas")
RESOURCE_WATCH_DIRS = [
    os.path.normpath("Sources/Forcas/Resources/Assets"),
    os.path.normpath("Sources/Forcas/Resources/Editor"),
    os.path.normpath("Sources/ForcasChatUI/Resources/Render"),
]
TOKENS_DIR = os.path.normpath("design/elyx/tokens")

def scan():
    snap = {}
    pkg = os.path.join(root, "Package.swift")
    try:
        st = os.stat(pkg)
        snap["Package.swift"] = ("swift", st.st_mtime_ns, st.st_size)
    except OSError:
        pass

    sources_root = os.path.join(root, "Sources")
    for dirpath, dirnames, filenames in os.walk(sources_root):
        rel_dir = os.path.normpath(os.path.relpath(dirpath, root))
        if rel_dir == CANVAS_RES_REL or rel_dir.startswith(CANVAS_RES_REL + os.sep):
            dirnames[:] = []
            continue
        dirnames[:] = [
            d for d in dirnames
            if d not in EXCLUDED_DIRS
            and os.path.normpath(os.path.join(rel_dir, d)) != CANVAS_RES_REL
        ]
        in_watched_res = any(
            rel_dir == r or rel_dir.startswith(r + os.sep) for r in RESOURCE_WATCH_DIRS
        )
        for name in filenames:
            if name.startswith(".") or name.endswith(".swp") or name.endswith("~"):
                continue
            if not (name.endswith(".swift") or in_watched_res):
                continue
            full = os.path.join(dirpath, name)
            rel = os.path.normpath(os.path.join(rel_dir, name))
            try:
                st = os.stat(full)
                snap[rel] = ("swift", st.st_mtime_ns, st.st_size)
            except OSError:
                pass

    tokens_root = os.path.join(root, TOKENS_DIR)
    if os.path.isdir(tokens_root):
        for dirpath, dirnames, filenames in os.walk(tokens_root):
            dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIRS]
            rel_dir = os.path.normpath(os.path.relpath(dirpath, root))
            for name in filenames:
                if name.startswith(".") or name.endswith(".swp") or name.endswith("~"):
                    continue
                full = os.path.join(dirpath, name)
                rel = os.path.normpath(os.path.join(rel_dir, name))
                try:
                    st = os.stat(full)
                    snap[rel] = ("tokens", st.st_mtime_ns, st.st_size)
                except OSError:
                    pass
    return snap

previous = scan()
pending = {}  # kind -> (last_change_mono, sample_rel)
DEBOUNCE_S = 0.25
POLL_S = 0.20

try:
    with open(fifo_path, "w", buffering=1) as out:
        while not stop:
            time.sleep(POLL_S)
            if stop:
                break
            current = scan()
            changed = []
            for path, meta in current.items():
                if previous.get(path) != meta:
                    changed.append((meta[0], path))
            for path, meta in previous.items():
                if path not in current:
                    changed.append((meta[0], path))
            previous = current
            now_mono = time.monotonic()
            for kind, path in changed:
                pending[kind] = (now_mono, path)
            for kind in list(pending.keys()):
                ts_mono, sample = pending[kind]
                if now_mono - ts_mono >= DEBOUNCE_S:
                    del pending[kind]
                    epoch_ms = int(time.time() * 1000)
                    out.write(f"{kind}:{epoch_ms}:{sample}\n")
                    out.flush()
except (BrokenPipeError, OSError):
    pass
PY
  WATCHER_PID=$!
}

start_fswatch_watcher() {
  WATCHER_LABEL="fswatch (250ms debounce)"
  local watch_targets=("$ROOT_DIR/Sources" "$ROOT_DIR/Package.swift")
  if [[ -d "$ROOT_DIR/design/elyx/tokens" ]]; then
    watch_targets+=("$ROOT_DIR/design/elyx/tokens")
  fi
  (
    fswatch -r --latency 0.25 "${watch_targets[@]}" | python3 -u - "$ROOT_DIR" "$EVENT_FIFO" <<'PY'
import os, sys, time

root = os.path.realpath(sys.argv[1])
fifo_path = sys.argv[2]
CANVAS_RES = os.path.normpath("Sources/ForcasChatUI/Resources/Canvas")
RES_DIRS = (
    os.path.normpath("Sources/Forcas/Resources/Assets"),
    os.path.normpath("Sources/Forcas/Resources/Editor"),
    os.path.normpath("Sources/ForcasChatUI/Resources/Render"),
)
TOKENS_DIR = os.path.normpath("design/elyx/tokens")

def classify(path):
    rel = os.path.normpath(os.path.relpath(os.path.realpath(path), root))
    if rel == CANVAS_RES or rel.startswith(CANVAS_RES + os.sep):
        return None
    base = os.path.basename(rel)
    if base.startswith(".") or base.endswith(".swp") or base.endswith("~"):
        return None
    if rel == "Package.swift":
        return ("swift", rel)
    if rel.startswith("Sources" + os.sep):
        if rel.endswith(".swift") or any(rel == d or rel.startswith(d + os.sep) for d in RES_DIRS):
            return ("swift", rel)
    if rel == TOKENS_DIR or rel.startswith(TOKENS_DIR + os.sep):
        return ("tokens", rel)
    return None

last_sent = {}
try:
    with open(fifo_path, "w", buffering=1) as out:
        for line in sys.stdin:
            hit = classify(line.strip())
            if not hit:
                continue
            kind, rel = hit
            now = time.monotonic()
            if now - last_sent.get(kind, 0.0) < 0.25:
                continue
            last_sent[kind] = now
            out.write(f"{kind}:{int(time.time() * 1000)}:{rel}\n")
            out.flush()
except (BrokenPipeError, OSError):
    pass
PY
  ) &
  WATCHER_PID=$!
}

start_watchexec_watcher() {
  WATCHER_LABEL="watchexec (250ms debounce)"
  local -a args=(
    --postpone
    -w "$ROOT_DIR/Sources"
    -w "$ROOT_DIR/Package.swift"
    -i "**/Resources/Canvas/**"
    -i "**/.build/**"
    -i "**/dist/**"
    -i "**/node_modules/**"
  )
  local version
  version="$(watchexec --version 2>/dev/null || true)"
  if [[ "$version" == *" 1."* ]]; then
    args+=(-d 250)
  else
    args+=(--debounce 250ms)
  fi
  # shellcheck disable=SC2016
  watchexec "${args[@]}" -- sh -c \
    'printf "swift:%s:Sources\n" "$(python3 -c "import time; print(int(time.time()*1000))")" >> "$1"' \
    _ "$EVENT_FIFO" &
  WATCHER_PID=$!
}

start_watcher() {
  case "$WATCHER_PREF" in
    python)
      start_python_watcher
      ;;
    fswatch)
      start_fswatch_watcher
      ;;
    watchexec)
      start_watchexec_watcher
      ;;
    auto|*)
      if command -v watchexec >/dev/null 2>&1; then
        start_watchexec_watcher
      elif command -v fswatch >/dev/null 2>&1; then
        start_fswatch_watcher
      else
        start_python_watcher
      fi
      ;;
  esac
}

cleanup() {
  if [[ "$CLEANED_UP" -eq 1 ]]; then return; fi
  CLEANED_UP=1
  trap - INT TERM EXIT
  log "Stopping dev environment..."

  if [[ -n "$WATCHER_PID" ]]; then
    pkill -TERM -P "$WATCHER_PID" 2>/dev/null || true
    kill -TERM "$WATCHER_PID" 2>/dev/null || true
  fi
  if [[ -n "$VITE_PID" ]]; then
    pkill -TERM -P "$VITE_PID" 2>/dev/null || true
    kill -TERM "$VITE_PID" 2>/dev/null || true
  fi

  stop_forcas TERM

  local pid
  for pid in "$WATCHER_PID" "$VITE_PID"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      local waited=0
      while kill -0 "$pid" 2>/dev/null && (( waited < 20 )); do
        sleep 0.05
        waited=$((waited + 1))
      done
      if kill -0 "$pid" 2>/dev/null; then
        pkill -KILL -P "$pid" 2>/dev/null || true
        kill -KILL "$pid" 2>/dev/null || true
      fi
    fi
    if [[ -n "$pid" ]]; then
      wait "$pid" 2>/dev/null || true
    fi
  done

  exec 3<&- 2>/dev/null || true
  rm -rf "$RUN_DIR"
  rm -f "$STATE_FILE"
  log "Stopped cleanly."
}

trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup' EXIT

mkdir -p "$DEV_DIR" "$RUN_DIR"
mkfifo "$EVENT_FIFO"
exec 3<>"$EVENT_FIFO"

ensure_canvas_deps
start_vite

log "Preparing lightweight dev app bundle (.build/dev/Forcas.app)..."
prepare_dev_app_skeleton

log "Building Forcas (Debug)..."
init_build_start_ms="$(now_ms)"
swift build --product Forcas
init_build_end_ms="$(now_ms)"
log "Initial Debug build finished in $(format_ms $((init_build_end_ms - init_build_start_ms)))"

wait_for_vite "$CANVAS_URL"
log "Vite HMR server ready at $CANVAS_URL"

sync_dev_binary
start_forcas
start_watcher

log "Forcas dev running (PID $FORCAS_PID) | Canvas HMR: $CANVAS_URL | Watcher: $WATCHER_LABEL"
log "Edit Scripts/Canvas/** for instant Vite HMR; edit Sources/**/*.swift for incremental rebuild + hot-restart. Ctrl-C to stop."

LAST_BUILD_START_MS="$(now_ms)"

while IFS= read -r event <&3; do
  [[ -z "$event" ]] && continue
  kind="${event%%:*}"
  rest="${event#*:}"
  event_ms="${rest%%:*}"
  changed_path="${rest#*:}"

  if [[ "$kind" == "tokens" ]]; then
    log "Design tokens changed ($changed_path) — run 'make tokens' to regenerate Swift & CSS tokens."
    continue
  fi

  if [[ "$event_ms" =~ ^[0-9]+$ ]] && (( event_ms < LAST_BUILD_START_MS )); then
    continue
  fi

  log "Change detected ($changed_path) — rebuilding Forcas (Debug)..."
  build_start_ms="$(now_ms)"
  LAST_BUILD_START_MS="$build_start_ms"

  if swift build --product Forcas; then
    build_end_ms="$(now_ms)"
    build_ms=$((build_end_ms - build_start_ms))

    restart_start_ms="$(now_ms)"
    sync_dev_binary
    stop_forcas USR1
    start_forcas
    restart_end_ms="$(now_ms)"
    restart_ms=$((restart_end_ms - restart_start_ms))

    log "Built in $(format_ms "$build_ms"), hot-restarted in $(format_ms "$restart_ms") (PID $FORCAS_PID)"
  else
    build_end_ms="$(now_ms)"
    build_ms=$((build_end_ms - build_start_ms))
    if [[ -n "$FORCAS_PID" ]] && kill -0 "$FORCAS_PID" 2>/dev/null; then
      log "Build failed after $(format_ms "$build_ms") — keeping existing Forcas running (PID $FORCAS_PID)."
    else
      log "Build failed after $(format_ms "$build_ms") — waiting for next save."
    fi
  fi
done
