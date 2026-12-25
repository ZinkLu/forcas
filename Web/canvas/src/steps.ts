import type { ImageRef } from "./types";

export const icon = {
  thought: "sparkles",
  read: "file-text",
  search: "search",
  edit: "pen-line",
  run: "terminal",
  web: "port-globe",
  mcp: "plug",
  subagent: "network",
  tasks: "list-checks",
  text: "message-square-text",
  compaction: "fold-vertical",
} as const;
export type Body =
  | { type: "output" | "thought"; text: string }
  | { type: "diff"; files: { path: string; patch: string }[] }
  | { type: "tasks"; tasks: { title: string; state: "done" | "now" | "next" }[] }
  /** What the Agent said between two steps. It shows without a click. */
  | { type: "text"; text: string };
export type Step = {
  id: string;
  kind: keyof typeof icon;
  verb: string;
  target?: string;
  detail?: string;
  add?: number;
  del?: number;
  state?: "running" | "failed";
  body?: Body;
  images?: ImageRef[];
  /** There is more than `body` shows. Opening the step asks for it. */
  more?: boolean;
  /** The file this step is about. */
  path?: string;
  /** A subagent has a record of its own. */
  agentId?: string;
  /** Harness identifier for a subagent step, with optional parent-session fallback. */
  agent?: string;
  fallbackAgent?: string;
};
export type Strip = { id: string; steps: Step[]; summary: string; totals: string; ms?: number };
