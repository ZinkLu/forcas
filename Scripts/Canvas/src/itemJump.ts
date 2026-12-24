import { revealWaitingRows, store } from "./bridge";
import { messageKind } from "./activityPolicy";
import { tail } from "./fold";
import { lastSmoothWheelInputAt } from "./smoothWheel";
import type { Row } from "./types";

/** The item number a row belongs to (`taskItem` cards carry it, item cards and receipts get it from Swift). */
function rowNumber(row: Row): number | undefined {
  if ("number" in row && typeof row.number === "number") return row.number;
  if (row.kind === "card") {
    const match = /^#(\d+) · /.exec(row.title);
    if (match?.[1]) return Number(match[1]);
  }
  return undefined;
}

function score(row: Row, number: number): number {
  if (rowNumber(row) !== number) return 0;
  if (row.kind === "taskItem") {
    return row.phase === "open" ? 300 : row.phase === "submitting" ? 250 : 200;
  }
  if (row.kind === "card") return 150;
  if (row.kind === "receipt") return 100;
  return 0;
}

/** Index of the row for this item in the current stream: live Needs You card first, newest on ties. */
function findItemRow(rows: Row[], number: number): number {
  let best = -1, bestScore = 0;
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    if (!row) continue;
    const value = score(row, number);
    if (value > 0 && value >= bestScore) { best = i; bestScore = value; }
  }
  return best;
}

const byDataId = (selector: string, id: string): HTMLElement | null => {
  for (const el of document.querySelectorAll<HTMLElement>(selector)) {
    if (el.dataset.id === id) return el;
  }
  return null;
};
const rowElement = (id: string): HTMLElement | null => byDataId("[data-row][data-id]", id);

/** `Run` groups activity rows into one `ActivityStack` whose `data-id` is `activity:<firstRowId>`. */
function runStackId(rows: Row[], index: number): string | null {
  const row = rows[index];
  if (!row || row.kind === "stack" || messageKind(row) !== "activity") return null;
  let first = index;
  while (first > 0) {
    const prev = rows[first - 1];
    if (!prev || prev.kind === "stack" || messageKind(prev) !== "activity") break;
    first--;
  }
  const head = rows[first];
  return head ? "activity:" + head.id : null;
}

let flashed: HTMLElement | null = null, flashTimer: ReturnType<typeof setTimeout> | undefined;

/** A quiet, short halo on the bubble that just answered a jump; only one row glows at a time. */
function flash(el: HTMLElement) {
  if (flashTimer !== undefined) clearTimeout(flashTimer);
  if (flashed && flashed !== el) flashed.removeAttribute("data-flash");
  flashed = el;
  el.removeAttribute("data-flash");
  void el.offsetWidth;
  el.setAttribute("data-flash", "");
  flashTimer = setTimeout(() => {
    if (flashed === el) el.removeAttribute("data-flash");
    flashed = null;
  }, 1600);
}

const stillMotion = () =>
  window.matchMedia("(prefers-reduced-motion: reduce)").matches
  || document.documentElement.dataset.motion === "off";

function centerOn(el: HTMLElement, glow = true) {
  tail.stop();
  el.scrollIntoView({ behavior: stillMotion() ? "auto" : "smooth", block: "center" });
  if (glow) flash(el);
}

/**
 * Jumps to an item's bubble in the current message stream, opening a collapsed run if it hides there.
 * Returns false only when no bubble for this item number exists in the stream at all (caller then
 * falls back to the Items drawer). Never opens external Orca.
 */
export function jumpToItemInStream(number: number): boolean {
  if (!Number.isInteger(number) || number < 1) return false;
  const rows = store.get().rows;
  const at = findItemRow(rows, number);
  if (at < 0) return false;
  const target = rows[at];
  if (!target) return false;
  revealWaitingRows();

  const found = rowElement(target.id);
  if (found) { centerOn(found); return true; }

  // A folded row (such as an older answered receipt) lives inside a closed activity run: open it first.
  const stackId = runStackId(rows, at);
  const stack = stackId ? byDataId('div[data-kind="stack"]', stackId) : null;
  const trigger = stack?.querySelector<HTMLButtonElement>(":scope > button[aria-expanded]");
  if (trigger && trigger.getAttribute("aria-expanded") !== "true") trigger.click();

  // Give React one frame (and one short window for spring layout) to mount the unfolded row.
  const started = performance.now();
  let moved = false, recentered = false, touched = false;
  const scrollBox = document.getElementById("scroll");
  const onTouch = () => { touched = true; };
  scrollBox?.addEventListener("wheel", onTouch, { passive: true });
  scrollBox?.addEventListener("pointerdown", onTouch, { passive: true });
  const done = () => {
    scrollBox?.removeEventListener("wheel", onTouch);
    scrollBox?.removeEventListener("pointerdown", onTouch);
  };

  const step = () => {
    const el = rowElement(target.id);
    const elapsed = performance.now() - started;
    if (el && !moved) {
      moved = true;
      centerOn(el);
    } else if (el && moved && !recentered && !touched && lastSmoothWheelInputAt() < started && elapsed >= 260) {
      // One quiet recenter after the unfolded run settles to its final height.
      recentered = true;
      const rect = el.getBoundingClientRect(), mid = window.innerHeight / 2;
      if (Math.abs(rect.top + rect.height / 2 - mid) > 140) centerOn(el, false);
    }
    if (elapsed < 600) { requestAnimationFrame(step); return; }
    if (!moved && stack) centerOn(stack); // Stream has the bubble but its run kept it hidden: point at the run.
    done();
  };
  requestAnimationFrame(step);
  return true;
}
