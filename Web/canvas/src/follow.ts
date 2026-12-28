const TAU = 80;
const SETTLE_WINDOW_MS = 320; // keep a fresh reset at rest while insets and tail rows settle
const TOP_TRIGGER_PX = 320; // near the top: load the next older page silently
const still = matchMedia("(prefers-reduced-motion: reduce)");

/** Keeps the end of the stream in view. New text pulls the view down in one smooth glide.
 *  Any upward scroll leaves the end, coming back within 4 px resumes, "Latest" is offered past 48 px. */
export function follow(
  box: HTMLElement,
  stream: HTMLElement,
  onLatest: (show: boolean, gap: number) => void,
  onNearTop?: () => boolean | undefined,
) {
  let on = true,
    shown = false,
    snap = true;
  let frame = 0,
    then = 0;
  let y = 0,
    put = -1; // WebKit keeps whole points, so `y` carries the fraction
  let curTop = -1,
    curBottom = -1;
  let lastPadding = 0;
  let suspended = false,
    snapWindowUntil = 0,
    instantInsetsUntil = 0;
  let lastWidth = box.clientWidth;
  let layoutDirty = false;
  let anchor: { id: string; topFromInset: number; ratio: number } | null = null;

  const end = () => box.scrollHeight - box.clientHeight;
  const read = () => ({
    top: box.scrollTop,
    height: box.scrollHeight,
    view: box.clientHeight,
    gap: Math.max(0, end() - box.scrollTop),
  });
  let last = read();

  const captureAnchor = () => {
    if (on) {
      anchor = null;
      return;
    }
    const topInset = Math.max(0, curTop);
    const rows = stream.querySelectorAll<HTMLElement>("[data-row][data-id]");
    for (const el of rows) {
      const rect = el.getBoundingClientRect();
      if (rect.bottom > topInset + 1 && el.dataset.id) {
        const topFromInset = rect.top - topInset;
        const ratio = rect.top < topInset ? (topInset - rect.top) / Math.max(1, rect.height) : -1;
        anchor = { id: el.dataset.id, topFromInset, ratio };
        return;
      }
    }
    anchor = null;
  };
  const restoreAnchor = () => {
    if (on && !selecting()) {
      snap = false;
      pinEnd();
      settle(false);
      return;
    }
    if (anchor) {
      const target = [...stream.querySelectorAll<HTMLElement>("[data-row][data-id]")].find(
        (el) => el.dataset.id === anchor!.id,
      );
      if (target) {
        const rect = target.getBoundingClientRect();
        const topInset = Math.max(0, curTop);
        const desiredTop = anchor.ratio >= 0 ? topInset - anchor.ratio * rect.height : topInset + anchor.topFromInset;
        const delta = rect.top - desiredTop;
        if (Math.abs(delta) > 0.5) {
          box.scrollTop = Math.max(0, box.scrollTop + delta);
          put = box.scrollTop;
        }
      }
    }
    settle(true);
  };
  const settle = (updateAnchor = true) => {
    last = read();
    if (updateAnchor && !suspended && !layoutDirty) captureAnchor();
    const show = !on && last.gap > 48;
    if (show !== shown) {
      shown = show;
      onLatest(shown, last.gap);
    }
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
    const to = end(),
      at = box.scrollTop;
    if (at !== put) y = at; // someone else moved the view, go on from there
    const step = 1 - Math.exp(-Math.min(50, Math.max(1, now - then)) / TAU);
    y = Math.max(y + (to - y) * step, to - box.clientHeight); // never more than one screen behind
    if (to - y < 0.5) y = to;
    then = now;
    box.scrollTop = y;
    put = box.scrollTop;
    last = read();
    if (y < to) frame = requestAnimationFrame(glide);
  };
  const chase = () => {
    if (suspended) return;
    if (snap || still.matches || performance.now() < snapWindowUntil) {
      snap = false;
      pinEnd();
    } else if (!frame) {
      put = -1;
      then = performance.now();
      frame = requestAnimationFrame(glide);
    }
  };

  const onScroll = () => {
    if (suspended) return;
    const now = read(),
      resized = now.height !== last.height || now.view !== last.view;
    const upward = !resized && now.top < last.top;
    if (on && upward && now.gap > 4) on = false;
    else if (!on && now.gap <= 4 && now.gap <= last.gap) on = true;
    settle();
    // Only movement toward history can page. Layout, bottom pinning and anchor compensation cannot.
    if (upward && now.top <= TOP_TRIGGER_PX) onNearTop?.();
  };
  const wheelBy = (deltaY: number) => {
    if (suspended || deltaY >= 0) return;
    // Folded worker steps can fit a whole history page into one line. At the top there may
    // be no scroll event at all, including during the first frames after a session switch.
    const paging = box.scrollTop <= TOP_TRIGGER_PX && onNearTop?.();
    if (box.scrollTop <= 0 && !paging && !frame) return;
    on = false; // leave before the next frame can pull back
    settle();
  };
  const size = new ResizeObserver((entries) => {
    if (suspended) {
      if (box.clientWidth !== lastWidth) layoutDirty = true;
      last = read();
      return;
    }
    // The stream's content box excludes the composer padding. Its border box follows the actual
    // CSS curve, even when a width change or a suspended frame interrupts the transition.
    const measured = entries.find((entry) => entry.target === stream);
    const padding = measured ? measured.borderBoxSize[0]!.blockSize - measured.contentRect.height : lastPadding;
    const dockMoved = padding !== lastPadding;
    lastPadding = padding;
    if (box.clientWidth !== lastWidth) {
      lastWidth = box.clientWidth;
      layoutDirty = false;
      restoreAnchor();
      return;
    }
    if (on && selecting()) on = false;
    if (on) {
      // The last message rides with the dock and viewport. Only new text needs a separate glide.
      if (last.view !== box.clientHeight || (dockMoved && !frame)) pinEnd();
      else chase();
    } else if (read().gap <= 4) on = true;
    settle();
  });

  box.addEventListener("scroll", onScroll, { passive: true });
  size.observe(box);
  size.observe(stream, { box: "border-box" });
  return {
    insets: (top: number, bottom: number, forceInstant = false) => {
      const t = Math.max(0, Math.round(top * 2) / 2),
        b = Math.max(0, Math.round(bottom * 2) / 2);
      if (t === curTop && b === curBottom) return;
      curTop = t;
      curBottom = b;
      if (forceInstant) instantInsetsUntil = performance.now() + SETTLE_WINDOW_MS;
      const style = document.documentElement.style;
      const instant =
        suspended || document.hidden || still.matches || forceInstant || performance.now() < instantInsetsUntil;
      if (instant) {
        // Commit padding without a CSS transition and pin the end at once, so the first visible frame
        // never animates from default insets to measured ones.
        box.style.transition = "none";
        stream.style.transition = "none";
      }
      style.setProperty("--canvas-inset-top", `${t}px`);
      style.setProperty("--canvas-inset-bottom", `${b}px`);
      if (instant) {
        void stream.offsetHeight;
        box.style.transition = "";
        stream.style.transition = "";
        if (on && !suspended && !selecting()) {
          snap = false;
          pinEnd();
        } else last = read();
        settle();
      }
    },
    snapToEnd: () => {
      if (suspended) return;
      if (on && !selecting()) {
        snap = false;
        pinEnd();
      } else settle();
    },
    beforePrepend: () => {
      // hold() will move the scroll offset, possibly before WebKit delivers the user's scroll.
      // Preserve a pending upward move, but leave a running Latest glide alone.
      if (on && box.scrollTop < last.top && read().gap > 4) on = false;
    },
    beforeLayoutChange: () => {
      if (!suspended) captureAnchor();
      layoutDirty = true;
    },
    afterLayoutChange: () => {
      if (suspended) {
        layoutDirty = true;
        return;
      }
      void stream.offsetHeight;
      lastWidth = box.clientWidth;
      layoutDirty = false;
      restoreAnchor();
    },
    suspend: () => {
      captureAnchor();
      suspended = true;
      cancelAnimationFrame(frame);
      frame = 0;
    },
    resume: () => {
      // Reopening at the same width can still change the composer, viewport height or last row.
      // Keep a reader's exact position when no rewrap is necessary.
      suspended = false;
      if (on || layoutDirty || box.clientWidth !== lastWidth) {
        void stream.offsetHeight;
        lastWidth = box.clientWidth;
        layoutDirty = false;
        restoreAnchor();
        return;
      }
      settle();
    },
    stop: () => {
      on = false;
      cancelAnimationFrame(frame);
      frame = 0;
      captureAnchor();
    }, // before a strip opens
    wheelBy, // synchronous leave for both precise and discrete wheels
    jump: () => {
      if (selecting()) getSelection()?.removeAllRanges();
      // Cancel a smooth Find or item jump before it can emit another upward scroll.
      box.scrollTo({ top: box.scrollTop, behavior: "instant" });
      on = true;
      anchor = null;
      if (document.hidden) pinEnd();
      else chase();
      settle();
    }, // "Latest"
    snap: () => {
      on = snap = true;
      anchor = null;
      layoutDirty = false;
      lastWidth = box.clientWidth;
      snapWindowUntil = performance.now() + SETTLE_WINDOW_MS;
    }, // another chat: start at the end, no glide
    dispose: () => {
      suspended = true;
      cancelAnimationFrame(frame);
      size.disconnect();
      box.removeEventListener("scroll", onScroll);
    },
  };
}
