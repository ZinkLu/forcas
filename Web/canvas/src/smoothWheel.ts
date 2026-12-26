/** Silky frame-rate independent smoothing for discrete, notched wheel mice.
 *
 * Trackpads and Magic Mice report precise deltas (`NSEvent.hasPreciseScrollingDeltas == true`) and keep
 * WebKit's native scrolling and inertia untouched. Notched wheel events are intercepted in AppKit and
 * delivered to `nativeWheel` in line units with DOM sign convention (`dy > 0` scrolls down, direction
 * already adjusted by macOS for natural scrolling). The native event is consumed there, so WebKit never
 * dispatches a second DOM `wheel` for it. A DOM `wheel` handler only serves as a line/page fallback and
 * always yields immediately to pixel-precision native scrolling.
 */
const STIFFNESS = 21; // exponential damping rate (s^-1): a single notch settles in ~180ms
const SNAP_PX = 0.5; // remaining distance where the float position snaps to its target
const LINE_PX = 42; // CSS px per wheel line unit (~2 lines of 20px body text)
const LINE_MAX_PX = 240; // per-event cap on converted line delta; rapid notches still accumulate
const MAX_DT_MS = 50; // clamp frame gap so a long stall never leaps across content
const NATIVE_DEDUP_MS = 120; // never apply one notch twice even if a path emitted both native and DOM

type Axis = "y" | "x";
type Track = {
  el: HTMLElement;
  axis: Axis;
  pos: number; // unrounded logical position (WebKit rounds scrollTop to whole points)
  target: number;
  written: number; // DOM scroll value right after our write; any other value is external
};

type SmoothWheel = {
  nativeWheel(dx: number, dy: number, x: number, y: number, shift: boolean): void;
  cancel(): void;
  suspend(): void;
  resume(): void;
  dispose(): void;
};

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const maxOffset = (el: HTMLElement, axis: Axis) =>
  axis === "y" ? Math.max(0, el.scrollHeight - el.clientHeight) : Math.max(0, el.scrollWidth - el.clientWidth);
const readOffset = (el: HTMLElement, axis: Axis) => (axis === "y" ? el.scrollTop : el.scrollLeft);
const writeOffset = (el: HTMLElement, axis: Axis, value: number) => {
  if (axis === "y") el.scrollTop = value;
  else el.scrollLeft = value;
};
const userScrollable = (overflow: string) => overflow === "auto" || overflow === "scroll" || overflow === "overlay";

let offsetActive: ((delta: number) => void) | undefined;
let lastInputAt = -1e9;

/** Called by `hold()` after anchor-compensating `box.scrollTop` when older rows arrive: shift both
 *  `target` and `pos` by the exact applied offset so an in-flight glide keeps its reading anchor and
 *  never springs back toward an unshifted target. */
export const offsetSmoothWheel = (delta: number) => {
  if (Number.isFinite(delta) && delta !== 0) offsetActive?.(delta);
};

/** Last discrete wheel input time, so deferred programmatic recentering never overrides the wheel. */
export const lastSmoothWheelInputAt = () => lastInputAt;

export function createSmoothWheel(box: HTMLElement, onWheelDelta?: (dy: number) => void): SmoothWheel {
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const tracks = new Map<HTMLElement, Track>();
  let frame = 0,
    then = 0,
    lastNativeAt = -1e9;
  let hostSuspended = false,
    disposed = false;

  const inactive = () => disposed || hostSuspended || document.hidden;

  /** Stops every rAF and syncs targets to current positions without ever writing `scrollTop`. */
  const cancel = () => {
    tracks.clear();
    if (frame) {
      cancelAnimationFrame(frame);
      frame = 0;
    }
  };

  const tick = (now: number) => {
    frame = 0;
    if (inactive() || !tracks.size) {
      tracks.clear();
      return;
    }
    // The first frame after a burst starts uses a nominal 120Hz step so vsync clock skew never eats it.
    const elapsed = then === 0 ? 8.3 : Math.min(MAX_DT_MS, Math.max(1, now - then));
    then = now;
    const dt = elapsed / 1000;
    const ease = 1 - Math.exp(-STIFFNESS * dt);
    for (const track of [...tracks.values()]) {
      // Native trackpad scroll, programmatic jump, follow pin or browser clamp moved the view: bow out.
      if (readOffset(track.el, track.axis) !== track.written) {
        tracks.delete(track.el);
        continue;
      }
      const limit = maxOffset(track.el, track.axis);
      track.target = clamp(track.target, 0, limit);
      const remaining = track.target - track.pos;
      track.pos = Math.abs(remaining) <= SNAP_PX ? track.target : track.pos + remaining * ease;
      track.pos = clamp(track.pos, 0, limit);
      writeOffset(track.el, track.axis, track.pos);
      track.written = readOffset(track.el, track.axis);
      if (track.pos === track.target) tracks.delete(track.el);
    }
    if (tracks.size) frame = requestAnimationFrame(tick);
  };

  const schedule = () => {
    if (frame || !tracks.size || inactive()) return;
    then = 0;
    frame = requestAnimationFrame(tick);
  };

  const step = (el: HTMLElement, axis: Axis, deltaPx: number) => {
    if (deltaPx === 0 || !Number.isFinite(deltaPx)) return;
    if (still.matches) {
      cancel();
      writeOffset(el, axis, clamp(readOffset(el, axis) + deltaPx, 0, maxOffset(el, axis)));
      return;
    }
    const domNow = readOffset(el, axis);
    let track = tracks.get(el);
    if (!track || track.axis !== axis || domNow !== track.written) {
      track = { el, axis, pos: domNow, target: domNow, written: domNow };
      tracks.set(el, track);
    }
    const remaining = track.target - track.pos;
    // Opposite wheel direction: drop old momentum at once and turn around from the current position.
    if (remaining !== 0 && Math.sign(deltaPx) !== Math.sign(remaining)) track.target = track.pos;
    track.target = clamp(track.target + deltaPx, 0, maxOffset(el, axis));
    if (track.target === track.pos) {
      tracks.delete(el);
      return;
    }
    schedule();
  };

  const canScroll = (el: HTMLElement, axis: Axis, delta: number) => {
    if (delta === 0) return false;
    const max = maxOffset(el, axis);
    if (max <= 1) return false;
    const current = readOffset(el, axis);
    return delta < 0 ? current > 0.5 : current < max - 0.5;
  };

  const pickTarget = (hit: Element | null, dx: number, dy: number) => {
    if (dx !== 0 && Math.abs(dx) > Math.abs(dy)) {
      // Horizontal intent (including Shift+wheel) only goes to nested horizontal scrollers: outer never
      // scrolls sideways. Once a code block or table hits its edge, further notches simply stop there.
      let node: Element | null = hit;
      while (node && node !== box && node !== document.body && node !== document.documentElement) {
        if (
          node instanceof HTMLElement &&
          userScrollable(getComputedStyle(node).overflowX) &&
          canScroll(node, "x", dx)
        ) {
          return { el: node, axis: "x" as Axis, delta: dx };
        }
        node = node.parentElement;
      }
      return null;
    }
    if (dy === 0) return null;
    // Prefer the deepest child that can still scroll vertically in this direction; otherwise chain out
    // to the stream itself (including when the pointer is over floating header chrome outside `box`).
    let node: Element | null = hit;
    while (node && node !== box && node !== document.body && node !== document.documentElement) {
      if (node instanceof HTMLElement && userScrollable(getComputedStyle(node).overflowY) && canScroll(node, "y", dy)) {
        return { el: node, axis: "y" as Axis, delta: dy };
      }
      node = node.parentElement;
    }
    if (hit && !box.contains(hit)) return null; // floating portal outside the message stream
    // An upward notch at the boundary still asks for history, even if there is no distance to move.
    return dy < 0 || canScroll(box, "y", dy) ? { el: box, axis: "y" as Axis, delta: dy } : null;
  };

  const handle = (dxIn: number, dyIn: number, x: number, y: number, shift: boolean) => {
    if (inactive()) return;
    lastInputAt = performance.now();
    let dx = dxIn,
      dy = dyIn;
    if (shift && Math.abs(dy) > Math.abs(dx)) {
      dx = dy;
      dy = 0;
    }
    const hit = Number.isFinite(x) && Number.isFinite(y) ? document.elementFromPoint(x, y) : null;
    const target = pickTarget(hit, dx, dy);
    if (!target) return;
    // Match `follow`'s native wheel semantics synchronously, before the first animated frame runs.
    if (target.el === box) onWheelDelta?.(target.delta);
    step(target.el, target.axis, target.delta);
  };

  const nativeWheel = (dx: number, dy: number, x: number, y: number, shift: boolean) => {
    if (!Number.isFinite(dx) || !Number.isFinite(dy)) return;
    lastNativeAt = performance.now();
    if (inactive()) return;
    const toPx = (lines: number) => clamp(lines * LINE_PX, -LINE_MAX_PX, LINE_MAX_PX);
    handle(toPx(dx), toPx(dy), x, y, shift);
  };

  const onDomWheel = (e: WheelEvent) => {
    if (disposed) return;
    if (e.deltaMode === 0) {
      // Trackpad, Magic Mouse, or any pixel-precision native scroll takes over immediately.
      cancel();
      if (!inactive() && !e.ctrlKey && !e.shiftKey && e.deltaY < 0 && e.target instanceof Element) {
        if (pickTarget(e.target, e.deltaX, e.deltaY)?.el === box) onWheelDelta?.(e.deltaY);
      }
      return;
    }
    if (e.ctrlKey || inactive()) return; // Ctrl+wheel is pinch/zoom, never touch it
    if (performance.now() - lastNativeAt < NATIVE_DEDUP_MS) {
      e.preventDefault();
      return;
    }
    e.preventDefault();
    const pagePx = Math.max(160, box.clientHeight * 0.85);
    const scale = e.deltaMode === 2 ? pagePx : LINE_PX;
    const cap = e.deltaMode === 2 ? pagePx * 4 : LINE_MAX_PX;
    handle(clamp(e.deltaX * scale, -cap, cap), clamp(e.deltaY * scale, -cap, cap), e.clientX, e.clientY, e.shiftKey);
  };

  const onKeyDown = (e: KeyboardEvent) => {
    if (
      e.key === "ArrowUp" ||
      e.key === "ArrowDown" ||
      e.key === "PageUp" ||
      e.key === "PageDown" ||
      e.key === "Home" ||
      e.key === "End"
    )
      cancel();
  };
  const onVisibility = () => {
    if (document.hidden) cancel();
  };
  const onStillChange = () => {
    if (still.matches) cancel();
  };

  const offsetBy = (delta: number) => {
    if (disposed || !Number.isFinite(delta) || delta === 0) return;
    const track = tracks.get(box);
    if (track?.axis !== "y") return;
    track.pos += delta;
    track.target += delta;
    const limit = maxOffset(box, "y");
    track.pos = clamp(track.pos, 0, limit);
    track.target = clamp(track.target, 0, limit);
    track.written = box.scrollTop; // `hold` just wrote this exact position
  };

  window.addEventListener("wheel", onDomWheel, { capture: true, passive: false });
  window.addEventListener("pointerdown", cancel, { passive: true });
  window.addEventListener("keydown", onKeyDown);
  window.addEventListener("blur", cancel);
  document.addEventListener("visibilitychange", onVisibility);
  still.addEventListener("change", onStillChange);
  offsetActive = offsetBy;

  return {
    nativeWheel,
    cancel,
    suspend: () => {
      hostSuspended = true;
      cancel();
    },
    resume: () => {
      hostSuspended = false;
    }, // wake in place: never touch a cached page's scrollTop
    dispose: () => {
      if (disposed) return;
      disposed = true;
      cancel();
      window.removeEventListener("wheel", onDomWheel, { capture: true });
      window.removeEventListener("pointerdown", cancel);
      window.removeEventListener("keydown", onKeyDown);
      window.removeEventListener("blur", cancel);
      document.removeEventListener("visibilitychange", onVisibility);
      still.removeEventListener("change", onStillChange);
      if (offsetActive === offsetBy) offsetActive = undefined;
    },
  };
}
