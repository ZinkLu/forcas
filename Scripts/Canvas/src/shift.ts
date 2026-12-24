import { flushSync } from "react-dom";
import { offsetSmoothWheel } from "./smoothWheel";

const near = (b: DOMRect) => b.bottom > -innerHeight && b.top < innerHeight * 2;
let slides: Animation[] = [];

/** Runs a state change, then slides every row from where it was to where it is.
 *  One extra layout, then transform only. */
export function shift(update: () => void, ms = 220) {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return update();
  const rows = [...document.querySelectorAll<HTMLElement>("[data-row]")];
  const boxes = () => rows.map(r => r.getBoundingClientRect());
  const before = boxes();                                    // includes a slide that is still running
  flushSync(update);
  slides.forEach(a => a.cancel());
  const after = boxes();
  slides = rows.flatMap((r, i) => {
    const dy = before[i]!.top - after[i]!.top;
    const seen = near(before[i]!) || near(after[i]!);        // closing a long list brings rows back from far below
    if (!r.isConnected || !seen || Math.abs(dy) < 0.5) return [];
    return r.animate([{ transform: `translateY(${dy}px)` }, { transform: "none" }], {
      duration: ms, easing: "cubic-bezier(.22, 1, .36, 1)",
    });
  });
  // The list's CSS animation and these slides must share one start time,
  // taken in the frame that first paints them.
  const fresh = document.getAnimations().filter(a => a.pending);
  requestAnimationFrame(() => {
    const start = document.timeline.currentTime;
    for (const a of fresh) if (a.playState !== "idle") a.startTime = start;
  });
}

/** Older rows arrive above the reader. The first visible row must not move,
 *  so the scroller moves by the same amount. */
export function hold(update: () => void) {
  const box = document.querySelector("#scroll")!;
  const row = [...box.querySelectorAll("[data-row]")].find(r => r.getBoundingClientRect().bottom > 0);
  const top = row?.getBoundingClientRect().top ?? 0;
  const before = box.scrollTop;
  flushSync(update);
  // One exact compensation from the pre-insert offset: the anchor row lands on the very same pixel.
  if (row?.isConnected) {
    box.scrollTop = before + (row.getBoundingClientRect().top - top);
    offsetSmoothWheel(box.scrollTop - before);
  }
}
