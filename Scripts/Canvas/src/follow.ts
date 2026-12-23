const TAU = 80;
const still = matchMedia("(prefers-reduced-motion: reduce)");

/** Keeps the end of the stream in view. New text pulls the view down in one smooth glide.
 *  Any upward scroll leaves the end, coming back within 4 px resumes, "Latest" is offered past 48 px. */
export function follow(box: HTMLElement, stream: HTMLElement, onLatest: (show: boolean) => void) {
  let on = true, shown = false, snap = true;
  let frame = 0, then = 0;
  let y = 0, put = -1;                                       // WebKit keeps whole points, so `y` carries the fraction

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

  const glide = (now: number) => {
    frame = 0;
    if (!on) return;
    const to = end(), at = box.scrollTop;
    if (at !== put) y = at;                                  // someone else moved the view, go on from there
    const step = 1 - Math.exp(-Math.min(50, now - then) / TAU);
    y = Math.max(y + (to - y) * step, to - box.clientHeight); // never more than one screen behind
    if (to - y < 0.5) y = to;
    then = now;
    box.scrollTop = y;
    put = box.scrollTop;
    last = read();
    if (y < to) frame = requestAnimationFrame(glide);
  };
  const chase = () => {
    if (snap || still.matches) {
      snap = false;
      box.scrollTop = box.scrollHeight;
    } else if (!frame) {
      put = -1;
      then = performance.now();
      frame = requestAnimationFrame(glide);
    }
  };

  const onScroll = () => {
    const now = read(), resized = now.height !== last.height || now.view !== last.view;
    if (on && !resized && now.top < last.top && now.gap > 4) on = false;
    else if (!on && now.gap <= 4 && now.gap <= last.gap) on = true;
    settle();
  };
  const onWheel = (e: WheelEvent) => {
    if (e.deltaY >= 0 || box.scrollTop <= 0) return;
    on = false;                                              // leave before the next frame can pull back
    settle();
  };
  const size = new ResizeObserver(() => {
    if (on && selecting()) on = false;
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
    stop: () => { on = false; },                             // before a strip opens
    jump: () => { on = true; chase(); settle(); },           // "Latest"
    snap: () => { on = snap = true; },                       // another chat: start at the end, no glide
    dispose: () => {
      cancelAnimationFrame(frame);
      size.disconnect();
      box.removeEventListener("scroll", onScroll);
      box.removeEventListener("wheel", onWheel);
    },
  };
}
