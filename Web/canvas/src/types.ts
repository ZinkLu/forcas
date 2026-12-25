/** Everything Swift and the page say to each other. `CanvasProjection.swift` writes the rows,
 *  `CanvasBridge.swift` reads the actions. Swift builds every sentence, so native lists say the same. */
import type { Strip } from "./steps";

/** `asset` brings the picture. Without a key there is nothing to load. */
export type ImageRef = { key?: string; alt?: string };
export type Choice = { id: string; label: string; primary?: boolean; disabled?: boolean };
export type Badge = { label: string; mark: "idle" | "working" | "needsYou" | "done" | "failed" };
/** Where a Worker's record opens. */
export type Link = { address: string; messageIds?: string[] };

export type User = {
  itemReply?: { number: number; title: string };
  queue?: Choice[];
  text: string;
  refs?: { label: string; skill?: boolean }[];
  images?: ImageRef[];
  time?: string;
  /** What the button says. Without it the message can't be rewound. */
  rewind?: string;
  problem?: string;
};
export type Reply = { label: string; detail?: string; preview?: string; recommended?: boolean };
/** One page of a form. `multiple` allows several replies, `text` one in own words. */
export type Ask = {
  id: string;
  prompt: string;
  header?: string;
  options: Reply[];
  multiple?: boolean;
  text?: boolean;
  skippable?: boolean;
  allowEmpty?: boolean;
  multiline?: boolean;
  initial?: string;
  placeholder?: string;
};
/** `host`: only Orca can take the answer. */
export type Phase = "open" | "submitting" | "host";
export type TaskItem = {
  uid: string;
  number: number;
  title: string;
  questionId: string;
  asks: Ask[];
  phase: Phase;
  owner?: string;
  note?: string;
  /** The note is about something still going on. */
  waiting?: boolean;
};
export type Question = { asks: Ask[]; phase: Phase; note?: string; cancel?: boolean };
export type Approval = {
  icon: "shield" | "list-checks" | "external-open";
  title: string;
  prompt?: string;
  code: { text: string; mono: boolean }[];
  notes: string[];
  choices: Choice[];
  phase: Phase;
  note?: string;
  cancel?: boolean;
};
/** What stays of a card that was answered: `Allowed once `git push` 14:32`. */
export type Receipt = {
  icon: "check" | "x-close" | "minus";
  lead: string;
  strong?: string;
  code?: string;
  time?: string;
  number?: number;
  outcome?: "answered" | "approved" | "replaced" | "closed";
  lines?: { ask: string; reply: string }[];
};
export type Mail = {
  label: string;
  name: string;
  agent?: string;
  badge?: Badge;
  subject?: string;
  text?: string;
  payload?: string;
  time?: string;
  link?: Link;
  /** A Worker's result. `name` is a file name, never a path. */
  report?: { dispatchId?: string; name?: string };
  /** The host sent only a part. */
  shortened?: boolean;
};
export type Dispatch = Mail & { chips: { number: number; title: string }[]; older: Mail[] };
/** `queue` holds the buttons of a message the Agent has not read yet. */
export type Report = Dispatch & { queue?: Choice[]; images?: ImageRef[] };
export type Subagent = {
  agentId: string;
  title: string;
  agent?: string;
  fallbackAgent?: string;
  detail?: string;
  badge?: Badge;
  tokens?: string;
};
export type Visual = { file: string; title: string; format: string };
export type Divider = {
  text: string;
  running?: boolean;
  icon?: "branch" | "refresh" | "fold-vertical" | "skip-forward" | "circle-stop";
  agent?: string;
};
export type Changes = { summary: string; add: number; del: number; files: FileChange[] };
export type FileChange = { path: string; name: string; add?: number; del?: number };
export type Notice = { icon?: "check" | "minus" | "alert-circle"; text: string; failed?: boolean };
export type CardItemEntry = { number: number; title: string; status: string; comment?: string };
export type Card = {
  /** Stable semantic identifier from Swift `ChatCardRegistry`. Drives icon, grouping, and failure state. */
  name?: string;
  icon: Glyphs;
  title: string;
  state?: Badge;
  lines: string[];
  number?: number;
  entries?: CardItemEntry[];
  agent?: string;
  fallbackAgent?: string;
  /** Orca is the only place where this goes on. */
  host?: boolean;
};
export type Attention = {
  name?: "auth" | "usageLimit" | "approvalFailed";
  tone: "needs" | "error";
  title: string;
  detail?: string;
  buttons: Choice[];
};
export type Working = { label: string; ms: number; tokens?: string };
export type Glyphs = keyof typeof import("./glyphs").glyphs;

export type Row = { id: string; live?: boolean } & (
  | ({ kind: "user" } & User)
  | { kind: "answer"; markdown: string; streaming?: boolean; images?: ImageRef[] }
  | ({ kind: "stack" } & Strip)
  | ({ kind: "taskItem" } & TaskItem)
  | ({ kind: "approval" } & Approval)
  | ({ kind: "question" } & Question)
  | ({ kind: "receipt" } & Receipt)
  | ({ kind: "dispatch" } & Dispatch)
  | ({ kind: "report" } & Report)
  | ({ kind: "subagent" } & Subagent)
  | ({ kind: "visual" } & Visual)
  | ({ kind: "divider" } & Divider)
  | ({ kind: "changes" } & Changes)
  | ({ kind: "notice" } & Notice)
  | ({ kind: "card" } & Card)
  | ({ kind: "attention" } & Attention)
  | { kind: "images"; images: ImageRef[] }
  | ({ kind: "working" } & Working)
);

export type Op =
  | { op: "reset"; rows: Row[]; open?: string[]; older?: boolean }
  | { op: "upsert"; row: Row; after?: string }
  | { op: "append"; id: string; base: number; text: string }
  | { op: "remove"; id: string }
  /** `failed`: the page could not be read, so offer to try again. */
  | { op: "prepend"; rows: Row[]; older: boolean; failed?: boolean }
  | { op: "latest" }
  | { op: "reveal"; id: string }
  | { op: "focus"; id: string }
  | { op: "asset"; key: string; src: string | null; width?: number; height?: number }
  | { op: "closeMenu" }
  | { op: "insets"; top: number; bottom: number }
  | { op: "background"; hidden: boolean }
  | {
      op: "environment";
      theme: "light" | "dark";
      contrast: boolean;
      solid: boolean;
      paused: boolean;
      compact?: boolean;
    };
export type Batch = { session: string; rev: number; ops: Op[] };

export type Pick = { picks: number[]; reply?: string };
export type AssetKind = "image" | "mermaid" | "icon";
export type Action =
  | { action: "answerItem"; uid: string; questionId: string; answers: Pick[] }
  | { action: "decide"; itemId: string; optionId: string }
  | { action: "answerQuestion"; itemId: string; answers: Pick[] }
  | { action: "cancelPrompt"; itemId: string }
  | { action: "openWorker"; address: string; messageIds?: string[] }
  | { action: "openReport"; dispatchId?: string }
  | { action: "openAgent"; agentId: string }
  | { action: "openPreview"; file: string; title: string }
  /** A drawn diagram in a window of its own. */
  | { action: "openDiagram"; text: string }
  /** One picture large, with the others of its row beside it. */
  | { action: "openImage"; key: string }
  | { action: "openFile"; path: string }
  | { action: "openLink"; url: string }
  | { action: "openOrca"; itemId: string }
  | { action: "copy"; text: string }
  | { action: "loadOlder"; session: string }
  | { action: "asset"; key: string; kind: AssetKind; text?: string; width?: number }
  | { action: "detail"; itemId: string }
  | { action: "rewind"; itemId: string }
  | { action: "choose"; itemId: string; choice: string }
  | { action: "disclosure"; key: string; open: boolean }
  | { action: "menu"; open: boolean }
  | { action: "latest"; show: boolean }
  | { action: "painted"; session: string; rev: number }
  | { action: "resync"; session: string };

/** DEBUG-only lifecycle handshake sent by `dev-entry.ts` on Vite HMR load/reload. */
export type DevAction = { action: "ready" };

/** Methods exposed on `window.forcas` for Swift's `CanvasBridge` and `CanvasWebView`. */
export type ForcasGlobal = {
  apply: (batch: Batch) => void;
  wheel: (dx: number, dy: number, x: number, y: number, shift?: boolean) => void;
};

declare global {
  interface Window {
    forcas?: ForcasGlobal;
  }
}
