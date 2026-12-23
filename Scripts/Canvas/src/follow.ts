const TAU = 80;
const INSET_MS = 240;                                      // matches --fx-inset (230ms) plus one frame
const SETTLE_WINDOW_MS = 320;                              // keep a fresh reset at rest while insets and tail rows settle
const TOP_TRIGGER_PX = 320;                                // near the top: load the next older page silently
const TOP_REARM_PX = 640;                                  // leave the top zone before another auto-load can arm
const still = matchMedia("(prefers-reduced-motion: reduce)");

/** Keeps the end of the stream in view. New text pulls the view down in one smooth glide.
 *  Any upward scroll leaves the end, coming back within 4 px resumes, "Latest" is offered past 48 px. */
export function follow(
  box: HTMLElement, stream: HTMLElement, onLatest: (show: boolean) => void,
  onNearTop?: () => void,
) {
  let on = true, shown = false, snap = true;
  let frame = 0, then = 0;
  let y = 0, put = -1;                                       // WebKit keeps whole points, so `y` carries the fraction
  let curTop = -1, curBottom = -1;
  let insetFrame = 0, insetUntil = 0, insetActive = false;
  let suspended = false, snapWindowUntil = 0, instantInsetsUntil = 0;
  let topArmed = true, coldReady = false;
  let coldTimer: ReturnType<typeof setTimeout> | undefined;

  const scheduleColdReady = () => {
    if (coldTimer !== undefined) clearTimeout(coldTimer);
    coldReady = false;
    coldTimer = setTimeout(() => {
      coldReady = true;
      coldTimer = undefined;
    }, SETTLE_WINDOW_MS + 140);
  };
  scheduleColdReady();

  const end = () => box.scrollHeight - box.clientHeight;
  const read = () => ({
    top: box.scrollTop, height: box.scrollHeight, view: box.clientHeight,
    gap: Math.max(0, end() - box.scrollTop),
  });
  let last = read();

  const settle = () => {
    last = read();
    const show = !on && last.gap > 48;
    if (show !== shown) onLatest((shown = show));
  };
  const selecting = () => {
    const s = getSelection();
    return !!s && !s.isCollapsed && stream.contains(s.anchorNode);
  };
  const pinEnd = () => {
    cancelAnimationFrame(frame);
    frame = 0;
    box.scrollTop = box.scrollHeight;
    put = box.scrollTop;
    last = read();
  };

  const glide = (now: number) => {
    frame = 0;
    if (!on || suspended) return;
    const to = end(), at = box.scrollTop;
    if (at !== put) y = at;                                  // someone else moved the view, go on from there
    const step = 1 - Math.exp(-Math.min(50, now - then) / TAU);
    y = Math.max(y + (to - y) * step, to - box.clientHeight); // never more than one screen behind
    if (to - y < 0.5) y = to;
    then = now;
    box.scrollTop = y;
    put = box.scrollTop;
    last = read();
    if (y < to && !insetActive) frame = requestAnimationFrame(glide);
  };
  const chase = () => {
    if (suspended) return;
    // While the dock insets transition, stepInset alone rides the curve with the bottom.
    if (insetActive && !still.matches) { settle(); return; }
    if (snap || still.matches || performance.now() < snapWindowUntil) {
      snap = false;
      pinEnd();
    } else if (!frame) {
      put = -1;
      then = performance.now();
      frame = requestAnimationFrame(glide);
    }
  };

  const stepInset = (now: number) => {
    insetFrame = 0;
    if (suspended) { insetActive = false; return; }
    if (on && !selecting()) {
      // Ride along with the CSS padding curve itself, so the last message moves with the dock.
      box.scrollTop = Math.max(0, box.scrollHeight - box.clientHeight);
      put = box.scrollTop;
      last = read();
    }
    if (now < insetUntil) insetFrame = requestAnimationFrame(stepInset);
    else insetActive = false;
  };
  const cancelInset = () => {
    insetActive = false;
    if (insetFrame) { cancelAnimationFrame(insetFrame); insetFrame = 0; }
  };

  const checkTop = () => {
    if (!onNearTop || suspended || !coldReady || insetActive) return;
    const top = box.scrollTop;
    // Rearm only after scrolling well back into the stream, so one visit never chain-fires requests.
    if (top > TOP_REARM_PX) { topArmed = true; return; }
    if (!topArmed || top > TOP_TRIGGER_PX) return;
    topArmed = false;
    onNearTop();
  };

  const onScroll = () => {
    if (suspended) return;
    const now = read(), resized = now.height !== last.height || now.view !== last.view;
    if (insetActive && Math.abs(now.top - put) < 1) {
      last = now;
      settle();
      return;
    }
    if (on && !resized && now.top < last.top && now.gap > 4) on = false;
    else if (!on && now.gap <= 4 && now.gap <= last.gap) on = true;
    settle();
    checkTop();
  };
  const onWheel = (e: WheelEvent) => {
    if (e.deltaY >= 0 || box.scrollTop <= 0) return;
    on = false;                                              // leave before the next frame can pull back
    settle();
  };
  const size = new ResizeObserver(() => {
    if (suspended) { last = read(); return; }
    if (on && selecting()) on = false;
    if (insetActive && !still.matches) {
      if (!on && read().gap <= 4) on = true;
      last = read();
      settle();
      return;
    }
    if (on) {
      // The input box grew: its share moves at once, only new text glides.
      box.scrollTop += last.view - box.clientHeight;
      chase();
    } else if (read().gap <= 4) on = true;
    settle();
  });

  box.addEventListener("scroll", onScroll, { passive: true });
  box.addEventListener("wheel", onWheel, { passive: true });
  size.observe(box);
  size.observe(stream);
  return {
    insets: (top: number, bottom: number, forceInstant = false) => {
      const t = Math.max(0, Math.round(top * 2) / 2), b = Math.max(0, Math.round(bottom * 2) / 2);
      if (t === curTop && b === curBottom) return;
      curTop = t;
      curBottom = b;
      if (forceInstant) instantInsetsUntil = performance.now() + SETTLE_WINDOW_MS;
      const style = document.documentElement.style;
      if (still.matches || forceInstant || performance.now() < instantInsetsUntil) {
        // Commit padding without a CSS transition and pin the end at once, so the first visible frame
        // never animates from default insets to measured ones.
        cancelInset();
        stream.style.transition = "none";
        style.setProperty("--canvas-inset-top", `${t}px`);
        style.setProperty("--canvas-inset-bottom", `${b}px`);
        void stream.offsetHeight;
        stream.style.transition = "";
        if (on && !suspended) {
          snap = false;
          pinEnd();
        } else last = read();
        settle();
        return;
      }
      style.setProperty("--canvas-inset-top", `${t}px`);
      style.setProperty("--canvas-inset-bottom", `${b}px`);
      if (suspended) { last = read(); settle(); return; }
      insetActive = true;
      insetUntil = performance.now() + INSET_MS;
      if (!insetFrame) insetFrame = requestAnimationFrame(stepInset);
    },
    snapToEnd: () => {
      if (suspended) return;
      if (on && !selecting()) {
        snap = false;
        cancelInset();
        pinEnd();
      } else settle();
    },
    suspend: () => {
      suspended = true;
      cancelAnimationFrame(frame);
      frame = 0;
      cancelInset();
    },
    resume: () => {
      // Wake in place: never reset scrollTop here. A cached page must resume on the exact frame
      // that is already on its IOSurface; new tail content glides via ResizeObserver as usual.
      suspended = false;
      cancelInset();
      last = read();
      settle();
    },
    stop: () => { on = false; cancelAnimationFrame(frame); frame = 0; cancelInset(); }, // before a strip opens
    jump: () => { on = true; chase(); settle(); },           // "Latest"
    snap: () => {
      on = snap = true;
      topArmed = true;
      snapWindowUntil = performance.now() + SETTLE_WINDOW_MS;
      scheduleColdReady();
    },                                                       // another chat: start at the end, no glide
    dispose: () => {
      suspended = true;
      if (coldTimer !== undefined) clearTimeout(coldTimer);
      cancelAnimationFrame(frame);
      cancelInset();
      size.disconnect();
      box.removeEventListener("scroll", onScroll);
      box.removeEventListener("wheel", onWheel);
    },
  };
}
