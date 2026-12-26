import { flushSync } from "react-dom";
import { offsetSmoothWheel } from "./smoothWheel";

const near = (b: DOMRect) => b.bottom > -innerHeight && b.top < innerHeight * 2;
let slides: Animation[] = [];

/** Runs a state change, then slides every row from where it was to where it is.
 *  One extra layout, then transform only. */
export function shift(update: () => void, ms = 220) {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return update();
  const rows = [...document.querySelectorAll<HTMLElement>("[data-row]")];
  const boxes = () => rows.map((r) => r.getBoundingClientRect());
  const before = boxes(); // includes a slide that is still running
  flushSync(update);
  for (const a of slides) a.cancel();
  const after = boxes();
  slides = rows.flatMap((r, i) => {
    const dy = before[i]!.top - after[i]!.top;
    const seen = near(before[i]!) || near(after[i]!); // closing a long list brings rows back from far below
    if (!r.isConnected || !seen || Math.abs(dy) < 0.5) return [];
    return r.animate([{ transform: `translateY(${dy}px)` }, { transform: "none" }], {
      duration: ms,
      easing: "cubic-bezier(.22, 1, .36, 1)",
    });
  });
  // The list's CSS animation and these slides must share one start time,
  // taken in the frame that first paints them.
  const fresh = document.getAnimations().filter((a) => a.pending);
  requestAnimationFrame(() => {
    const start = document.timeline.currentTime;
    for (const a of fresh) if (a.playState !== "idle") a.startTime = start;
  });
}

/** Older rows arrive above the reader. The first visible row must not move,
 *  so the scroller moves by the same amount. */
export function hold(update: () => void) {
  const box = document.querySelector("#scroll")!;
  // The leading stack can be replaced when an earlier page starts the same run of steps.
  // Keep the other visible rows as anchors in case React unmounts that first one.
  const anchors = [],
    height = box.clientHeight;
  for (const row of box.querySelectorAll("[data-row]")) {
    const { top, bottom } = row.getBoundingClientRect();
    if (bottom > 0) anchors.push({ row, top });
    if (top >= height) break;
  }
  flushSync(update);
  for (const { row, top } of anchors) {
    if (!row.isConnected) continue;
    const before = box.scrollTop;
    box.scrollTop += row.getBoundingClientRect().top - top;
    offsetSmoothWheel(box.scrollTop - before);
    break;
  }
}
