import { flushSync } from "react-dom";
import { closeMenu } from "./menus";
import { hold, shift } from "./shift";
import type { Action, AssetKind, Batch, DevAction, Op, Row } from "./types";

type Host = { webkit?: { messageHandlers?: { canvas?: { postMessage(m: string): void } } } };
const dispatch = (a: Action | DevAction) =>
  (window as unknown as Host).webkit?.messageHandlers?.canvas?.postMessage(JSON.stringify(a));
export const post = (a: Action) => dispatch(a);
export const postDev = (a: DevAction) => dispatch(a);

type Asset = { src: string; width?: number; height?: number } | null;
type State = {
  rows: Row[];
  /** Older turns are drawn in chunks. This many rows still wait. */
  waiting: number;
  older: "none" | "more" | "loading" | "failed";
  /** Read aloud once: a finished answer, or a card that waits for the user. */
  said: string;
  /** Diagrams are drawn once for each. */
  theme: "light" | "dark";
};
let state: State = { rows: [], waiting: 0, older: "none", said: "", theme: "light" };
let session = "",
  rev = -1,
  opened = new Set<string>();
let backgrounded = false,
  motionPaused = false,
  compactMode = false;
let lastOlderAttemptAt = 0;
let assets = new Map<string, Asset>(),
  wanted = new Set<string>();
const subs = new Set<() => void>();
const wake = () => {
  for (const f of subs) f();
};
const set = (next: Partial<State>) => {
  state = { ...state, ...next };
  wake();
};
export const store = {
  get: () => state,
  sub: (f: () => void) => {
    subs.add(f);
    return () => {
      subs.delete(f);
    };
  },
  asset: (key: string) => assets.get(key),
  /** Several rows can show the same picture. It is asked for once. */
  want: (key: string, kind: AssetKind, text?: string) => {
    if (wanted.has(key)) return;
    wanted.add(key);
    post({ action: "asset", key, kind, text, width: document.querySelector("#stream")?.clientWidth });
  },
  isOpen: (key: string) => opened.has(key),
  /** Kept by Swift too, so it survives another chat. */
  open: (key: string, open: boolean) => {
    if (open) opened.add(key);
    else opened.delete(key);
    post({ action: "disclosure", key, open });
  },
};

/** Commits every row still held back by progressive fill so an in-page jump can find and land on it. */
export function revealWaitingRows() {
  if (!state.waiting) return;
  cancelFill();
  flushSync(() => set({ waiting: 0 }));
}

/** The request itself is the guard. A short page need not move the reader out of the top zone. */
export function loadOlderAtTop() {
  if (backgrounded || state.waiting) return;
  if (state.older === "failed") {
    if (Date.now() - lastOlderAttemptAt < 15_000) return;
  } else if (state.older !== "more") return;
  lastOlderAttemptAt = Date.now();
  set({ older: "loading" });
  post({ action: "loadOlder", session });
  return true;
}

/** How many rows stand before the last `turns` turns. */
const TURNS = 10;
const before = (rows: Row[], end = rows.length) => {
  for (let i = end - 1, turns = 0; i > 0; i--) if (rows[i]!.kind === "user" && ++turns === TURNS) return i;
  return 0;
};
let idle: ReturnType<typeof setTimeout> | undefined;
const cancelFill = () => {
  clearTimeout(idle);
  idle = undefined;
};
const fill = () => {
  // Swift can stream every 60 ms. Never postpone an already scheduled chunk on the next batch.
  if (idle !== undefined || !state.waiting) return;
  idle = setTimeout(() => {
    idle = undefined;
    if (backgrounded || !state.waiting) return;
    hold(() => set({ waiting: before(state.rows, state.waiting) }));
    fill();
  }, 80);
};

const place = (list: Row[], row: Row, after?: string) => {
  const old = list.find((r) => r.id === row.id);
  if (old) return list.map((r) => (r === old ? { ...row, live: old.live } : r));
  const at = after === undefined ? list.length : list.findIndex((r) => r.id === after) + 1;
  return [...list.slice(0, at), { ...row, live: true }, ...list.slice(at)];
};
/** These rows change their height at one stroke, so the rows below slide. */
const folding = new Set<Row["kind"]>(["taskItem", "approval", "question", "receipt", "attention"]);

const news = (old: Row[], next: Row[]) => {
  const known = new Map(old.map((r) => [r.id, r]));
  const said: string[] = [];
  for (const row of next) {
    const was = known.get(row.id);
    if (was === row) continue;
    if (row.kind === "answer" && !row.streaming && was?.kind === "answer" && was.streaming) said.push(row.markdown);
    else if (!was && row.kind === "approval" && row.phase !== "submitting") said.push(`Needs You. ${row.title}`);
    else if (!was && row.kind === "question") said.push(`Needs You. ${row.asks[0]?.prompt ?? ""}`);
    else if (row.kind === "taskItem" && was?.kind !== "taskItem") said.push(`Needs You. ${row.title}`);
    else if (!was && row.kind === "notice") said.push(row.text);
  }
  return said.join("\n");
};

type Tail = {
  snap(): void;
  jump(): void;
  stop(): void;
  insets?(top: number, bottom: number, instant?: boolean): void;
  suspend?(): void;
  resume?(): void;
  snapToEnd?(): void;
  beforePrepend?(): void;
  beforeLayoutChange?(): void;
  afterLayoutChange?(): void;
};
/** Swift owns the order. A gap in `rev`, or text of another length, asks for a full reset instead of guessing.
 *  `tail` is what follow() returns. */
export function apply(m: Batch, tail: Tail) {
  const has = (...kinds: Op["op"][]) => m.ops.some((o) => kinds.includes(o.op));
  const first = m.ops[0],
    reset = first?.op === "reset" ? first : undefined;
  if (!reset && m.session === session && m.rev <= rev) return;
  const resync = () => {
    post({ action: "resync", session: m.session });
  };
  if (!reset && (m.session !== session || m.rev !== rev + 1)) return resync();

  let next = state.rows,
    { waiting, older, theme } = state;
  let inset: { top: number; bottom: number } | undefined;
  let nextBackground: boolean | undefined;
  let layoutChanged = false;
  const latest = has("latest");
  const pictures = new Map<string, Asset>();
  for (const o of m.ops) {
    if (o.op === "reset") {
      next = o.rows;
      waiting = before(next);
      older = o.older ? "more" : "none";
    } else if (o.op === "prepend") {
      next = [...o.rows, ...next];
      waiting = waiting ? waiting + o.rows.length : before(next, o.rows.length);
      older = o.failed ? "failed" : o.older ? "more" : "none";
    } else if (o.op === "remove") {
      const at = next.findIndex((r) => r.id === o.id);
      if (at >= 0 && at < waiting) waiting--;
      next = next.filter((r) => r.id !== o.id);
    } else if (o.op === "upsert") {
      const size = next.length;
      next = place(next, o.row, o.after);
      if (next.length > size && next.findIndex((r) => r.id === o.row.id) < waiting) waiting++;
    } else if (o.op === "append") {
      const row = next.find((r) => r.id === o.id);
      if (row?.kind !== "answer" || row.markdown.length !== o.base) return resync();
      next = next.map((r) => (r === row ? { ...row, markdown: row.markdown + o.text } : r));
    } else if (o.op === "asset") {
      pictures.set(o.key, o.src === null ? null : { src: o.src, width: o.width, height: o.height });
    } else if (o.op === "environment") {
      const { contrast, solid, paused } = o;
      const nextCompact = !!o.compact;
      theme = o.theme;
      motionPaused = paused;
      if (nextCompact !== compactMode) {
        if (!layoutChanged) tail.beforeLayoutChange?.();
        compactMode = nextCompact;
        layoutChanged = true;
      }
      const flags = {
        contrast: contrast ? "more" : "",
        material: solid ? "solid" : "",
        motion: paused || backgrounded ? "off" : "",
        compact: compactMode ? "true" : "",
      };
      Object.assign(document.documentElement.dataset, { theme, ...flags });
    } else if (o.op === "insets") {
      if (Number.isFinite(o.top) && Number.isFinite(o.bottom))
        inset = { top: Math.max(0, o.top), bottom: Math.max(0, o.bottom) };
    } else if (o.op === "background") {
      if (typeof o.hidden === "boolean") nextBackground = o.hidden;
    } else if (o.op === "closeMenu") closeMenu();
  }
  // Insets land before rows are committed. On a reset or window-mode switch they apply without a
  // CSS transition, so the stream is already at its true height when its scroll anchor is settled.
  if (inset) tail.insets?.(inset.top, inset.bottom, !!reset || layoutChanged);
  if (reset) {
    cancelFill();
    opened = new Set(reset.open);
    if (m.session !== session) [assets, wanted] = [new Map(), new Set()];
    tail.snap();
  }
  for (const [key, picture] of pictures) assets.set(key, picture);
  const said = reset ? "" : news(state.rows, next);
  session = m.session;
  rev = m.rev;

  const target = m.ops.find((o) => o.op === "reveal" || o.op === "focus");
  // Swift cancels the outgoing session's read. The pooled page must not wake up still waiting for it.
  if (nextBackground && older === "loading") older = "more";
  if (target && "id" in target && next.findIndex((r) => r.id === target.id) < waiting) waiting = 0;
  const notify = () => set({ rows: next, waiting, older, theme, said: reset ? "" : said || state.said });
  const { rows } = state;
  const changed = next !== rows || older !== state.older || theme !== state.theme || pictures.size > 0;
  // An unparked WKWebView can still be occluded while its panel moves on screen. WebKit pauses
  // animation frames and resize notifications there, so commit and position the pending rows together.
  const hiddenUpdate = changed && document.hidden && !(nextBackground ?? backgrounded);
  if (reset || target || latest)
    flushSync(notify); // committed in DOM before we position it
  else if (has("prepend") || waiting !== state.waiting) {
    // Compensate history without changing intent. The reader may have sent a message
    // or returned to the end since requesting this page.
    tail.beforePrepend?.();
    hold(notify);
  } else if ((nextBackground === false && changed) || hiddenUpdate) flushSync(notify);
  else if (has("remove") || m.ops.some((o) => o.op === "upsert" && folding.has(o.row.kind))) shift(notify);
  else if (changed) notify();
  if (target && "id" in target) {
    const row = [...document.querySelectorAll<HTMLElement>("[data-id]")].find((e) => e.dataset.id === target.id);
    if (target.op === "reveal") {
      tail.stop();
      row?.scrollIntoView({ block: "center" });
    } else row?.querySelector<HTMLElement>("form")?.focus({ preventScroll: true });
  }
  if (nextBackground !== undefined && nextBackground !== backgrounded) {
    backgrounded = nextBackground;
    document.documentElement.dataset.motion = backgrounded || motionPaused ? "off" : "";
    if (backgrounded) {
      cancelFill();
      tail.suspend?.();
    } else {
      tail.resume?.();
    }
  } else if ((reset || hiddenUpdate) && !target) tail.snapToEnd?.();
  if (layoutChanged && !reset && !target) tail.afterLayoutChange?.();
  if (latest) tail.jump();
  if (!backgrounded) {
    fill();
    const atSession = session,
      atRev = rev,
      isTarget = !!target;
    if (reset) {
      // Ready-and-positioned handshake: two frames after commit, still at the target place and not superseded.
      requestAnimationFrame(() => {
        if (backgrounded || session !== atSession || rev !== atRev) return;
        if (!isTarget) tail.snapToEnd?.();
        requestAnimationFrame(() => {
          if (backgrounded || session !== atSession || rev !== atRev) return;
          if (!isTarget) tail.snapToEnd?.();
          post({ action: "painted", session: atSession, rev: atRev });
        });
      });
    } else {
      requestAnimationFrame(() => {
        if (backgrounded || session !== atSession) return;
        post({ action: "painted", session: atSession, rev: atRev });
      });
    }
  }
}
