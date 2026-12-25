#!/usr/bin/env bash
# Hot-reload development supervisor for Forcas v4:
#   - React chat canvas served via Vite HMR (instant CSS/TSX updates, zero Swift rebuild)
#   - Native Swift/SwiftUI built incrementally (Debug) into lightweight .build/dev/Forcas.app
#   - Automatic state snapshot + seamless hot-restart on successful builds (build failure keeps old app alive)
#   - Unsaved editor edit guard: defers hot-restart and avoids SIGKILL while dirty/saving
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
DIRTY_FILE="${STATE_FILE}.dirty"
VITE_START_PORT="${FORCAS_DEV_PORT:-5173}"
WEB_DIR="$ROOT_DIR/Web"
CANVAS_DIR="$WEB_DIR/canvas"
WEB_LOCKFILE="$WEB_DIR/package-lock.json"
WEB_DEPS_STAMP="$WEB_DIR/node_modules/.forcas-lockfile.sha256"
VITE_BIN="$WEB_DIR/node_modules/vite/bin/vite.js"

VITE_PID=""
WATCHER_PID=""
FORCAS_PID=""
CLEANED_UP=0
PENDING_RESTART=0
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
  local expected_hash current_hash=""
  expected_hash="$(shasum -a 256 "$WEB_LOCKFILE" | awk '{print $1}')"
  if [[ -f "$WEB_DEPS_STAMP" ]]; then
    current_hash="$(tr -d '[:space:]' < "$WEB_DEPS_STAMP")"
  fi
  if [[ ! -f "$VITE_BIN" || "$current_hash" != "$expected_hash" ]]; then
    log "Installing Web workspace dependencies (npm ci --ignore-scripts)..."
    (cd "$WEB_DIR" && npm ci --ignore-scripts --no-audit --no-fund)
    printf '%s\n' "$expected_hash" > "$WEB_DEPS_STAMP"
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

has_unsaved_edits() {
  [[ -f "$DIRTY_FILE" ]]
}

unsaved_edit_reason() {
  local reason=""
  if [[ -f "$DIRTY_FILE" ]]; then
    reason="$(tr -d '[:space:]' < "$DIRTY_FILE" 2>/dev/null || true)"
  fi
  printf '%s' "${reason:-unsaved edits}"
}

# Returns 0 when stopped (or already exited), 2 when deferred to protect unsaved editor edits.
stop_forcas() {
  local sig="${1:-USR1}"
  if [[ -z "$FORCAS_PID" ]]; then return 0; fi
  if kill -0 "$FORCAS_PID" 2>/dev/null; then
    if [[ "$sig" == "USR1" ]] && has_unsaved_edits; then
      # Notify Forcas so it exits cleanly on its own once edits are saved or discarded.
      kill -USR1 "$FORCAS_PID" 2>/dev/null || true
      return 2
    fi
    kill "-$sig" "$FORCAS_PID" 2>/dev/null || true
    local waited=0
    while kill -0 "$FORCAS_PID" 2>/dev/null && (( waited < 120 )); do
      sleep 0.025
      waited=$((waited + 1))
    done
    if kill -0 "$FORCAS_PID" 2>/dev/null; then
      if has_unsaved_edits; then
        return 2
      fi
      if [[ "$sig" != "TERM" ]]; then
        kill -TERM "$FORCAS_PID" 2>/dev/null || true
        waited=0
        while kill -0 "$FORCAS_PID" 2>/dev/null && (( waited < 40 )); do
          sleep 0.025
          waited=$((waited + 1))
        done
      fi
      if kill -0 "$FORCAS_PID" 2>/dev/null; then
        if has_unsaved_edits; then
          return 2
        fi
        kill -KILL "$FORCAS_PID" 2>/dev/null || true
      fi
    fi
  fi
  wait "$FORCAS_PID" 2>/dev/null || true
  FORCAS_PID=""
  return 0
}

start_forcas() {
  rm -f "$DIRTY_FILE"
  FORCAS_DEV_CANVAS_URL="$CANVAS_URL" \
  FORCAS_DEV_STATE_FILE="$STATE_FILE" \
    "$APP_BIN" &
  FORCAS_PID=$!
}

attempt_deferred_restart() {
  if (( PENDING_RESTART == 0 )); then return; fi
  if [[ -z "$FORCAS_PID" ]] || ! kill -0 "$FORCAS_PID" 2>/dev/null; then
    if [[ -n "$FORCAS_PID" ]]; then
      wait "$FORCAS_PID" 2>/dev/null || true
      FORCAS_PID=""
    fi
    PENDING_RESTART=0
    start_forcas
    log "Unsaved edits cleared — hot-restarted Forcas (PID $FORCAS_PID)"
  elif ! has_unsaved_edits; then
    local stop_rc=0
    stop_forcas USR1 || stop_rc=$?
    if (( stop_rc == 0 )); then
      PENDING_RESTART=0
      start_forcas
      log "Unsaved edits cleared — hot-restarted Forcas (PID $FORCAS_PID)"
    fi
  fi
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
EDITOR_WATCH_DIRS = [
    os.path.normpath("Web/editor"),
    os.path.normpath("Web/shared"),
]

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

    for watch_dir in EDITOR_WATCH_DIRS:
        editor_root = os.path.join(root, watch_dir)
        if os.path.isdir(editor_root):
            for dirpath, dirnames, filenames in os.walk(editor_root):
                dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIRS]
                rel_dir = os.path.normpath(os.path.relpath(dirpath, root))
                for name in filenames:
                    if name.startswith(".") or name.endswith(".swp") or name.endswith("~"):
                        continue
                    full = os.path.join(dirpath, name)
                    rel = os.path.normpath(os.path.join(rel_dir, name))
                    try:
                        st = os.stat(full)
                        snap[rel] = ("editor", st.st_mtime_ns, st.st_size)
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

  local stop_rc=0
  stop_forcas TERM || stop_rc=$?
  if (( stop_rc == 2 )); then
    log "Keeping Forcas running (PID $FORCAS_PID) because editor has unsaved edits ($(unsaved_edit_reason)) — save or close it manually."
  else
    rm -f "$DIRTY_FILE"
  fi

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
start_python_watcher

log "Forcas dev running (PID $FORCAS_PID) | Canvas HMR: $CANVAS_URL | Watcher: $WATCHER_LABEL"
log "Edit Web/canvas/** for instant Vite HMR; Web/editor/** rebuilds automatically; Sources/**/*.swift rebuilds + hot-restarts. Ctrl-C to stop."

LAST_BUILD_START_MS="$(now_ms)"

while true; do
  event=""
  if (( PENDING_RESTART == 1 )); then
    if ! IFS= read -t 1 -r event <&3; then
      attempt_deferred_restart
      continue
    fi
    attempt_deferred_restart
  else
    IFS= read -r event <&3 || break
  fi
  [[ -z "$event" ]] && continue

  kind="${event%%:*}"
  rest="${event#*:}"
  event_ms="${rest%%:*}"
  changed_path="${rest#*:}"

  if [[ "$kind" == "tokens" ]]; then
    log "Design tokens changed ($changed_path) — run 'make tokens' to regenerate Swift & CSS tokens."
    continue
  fi

  if [[ "$kind" == "editor" ]]; then
    log "Editor source changed ($changed_path) — rebuilding Editor bundle..."
    if "$ROOT_DIR/Scripts/build-editor.sh"; then
      log "Editor bundle updated."
    else
      log "Editor rebuild failed — keeping previous bundle."
    fi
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
    stop_rc=0
    stop_forcas USR1 || stop_rc=$?
    if (( stop_rc == 2 )); then
      PENDING_RESTART=1
      log "Built in $(format_ms "$build_ms") — hot-restart paused while editor has unsaved edits ($(unsaved_edit_reason)); save or discard in Forcas to apply."
    else
      PENDING_RESTART=0
      start_forcas
      restart_end_ms="$(now_ms)"
      restart_ms=$((restart_end_ms - restart_start_ms))
      log "Built in $(format_ms "$build_ms"), hot-restarted in $(format_ms "$restart_ms") (PID $FORCAS_PID)"
    fi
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
