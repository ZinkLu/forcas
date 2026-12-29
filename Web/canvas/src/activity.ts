import { isFailedCard, isItemUpdate, isLinked, messageKind } from "./activityPolicy";
import { receiptIcon } from "./DecisionCard";
import { cardIcon, type EventIcon } from "./StepGlyph";
import type { Step, Strip } from "./steps";
import type { Card, Row } from "./types";

export type Entry = Step & { row?: Row; glyph?: EventIcon; folded?: boolean; ms?: number };
export type Timeline = Omit<Strip, "steps"> & { steps: Entry[] };

/** Linked entries stay below a closed strip. A bodyless Writing step already has a separate streaming answer. */
export function isLinkedEntry(step: Entry) {
  return step.row ? !step.folded : step.body?.type === "text";
}

/** A single strip times its last running step. Merged timelines carry each strip's clock on its entries. */
export function stepTime(strip: Strip, step: Step) {
  return step.state === "running" && step === strip.steps.at(-1) ? (strip.ms ?? 0) : undefined;
}

function entry(row: Row): Entry {
  const card = (glyph: EventIcon, verb: string, mark?: string, agent?: string, fallbackAgent?: string): Entry => ({
    id: `row:${row.id}`,
    kind: "text",
    row,
    glyph,
    verb,
    folded: mark === "failed" || !isLinked(row),
    state: mark === "working" ? "running" : mark === "failed" ? "failed" : undefined,
    agent,
    fallbackAgent,
  });
  switch (row.kind) {
    case "dispatch":
      return card("send-horizontal", row.label, row.badge?.mark, row.agent);
    case "subagent":
      return card("bot-message-square", row.title, row.badge?.mark, row.agent, row.fallbackAgent);
    case "visual":
      return card("image", row.title);
    case "card":
      return card(
        isItemUpdate(row) ? "notebook-pen" : cardIcon(row),
        row.title,
        isFailedCard(row) ? "failed" : row.state?.mark,
        row.agent,
        row.fallbackAgent,
      );
    case "receipt":
      return card(receiptIcon(row), row.lead);
    case "attention":
      return card(
        row.name === "auth" ? "lock-keyhole" : row.name === "usageLimit" ? "gauge" : "alert-circle",
        row.title,
        row.tone === "error" ? "failed" : undefined,
      );
    case "changes":
      return card("diff-file", row.summary);
    case "notice": {
      const failed = !!row.failed;
      return card(
        row.icon === "minus"
          ? "circle-stop"
          : row.icon === "check"
            ? "app-window"
            : failed
              ? "alert-circle"
              : "triangle-alert",
        row.text,
        failed ? "failed" : undefined,
      );
    }
    default:
      throw new Error("Unexpected activity row");
  }
}

function itemUpdateNumbers(card: Card): number[] {
  if (card.entries?.length) {
    return [...new Set(card.entries.map((e) => e.number))];
  }
  if (card.number !== undefined) return [card.number];
  const match = /^#(\d+)\b/.exec(card.title);
  return match ? [Number(match[1])] : [];
}

export function timeline(rows: Row[]): Timeline {
  const steps = rows.flatMap<Entry>((r) =>
    r.kind === "stack" ? r.steps.map((x) => (x.state === "running" ? { ...x, ms: r.ms } : x)) : [entry(r)],
  );
  // Within one uninterrupted activity run, keep only the newest visible card per item below the
  // collapsed strip; earlier transitions on the same item remain visible when the strip is opened.
  const seenItems = new Set<number>();
  for (let i = steps.length - 1; i >= 0; i--) {
    const step = steps[i]!;
    if (step.folded || !step.row || step.row.kind !== "card" || !isItemUpdate(step.row)) continue;
    const numbers = itemUpdateNumbers(step.row);
    if (!numbers.length) continue;
    if (numbers.every((n) => seenItems.has(n))) {
      steps[i] = { ...step, folded: true };
    } else {
      for (const n of numbers) seenItems.add(n);
    }
  }
  const summary = steps.length + (steps.length === 1 ? " step" : " steps");
  const head = rows[0]!;
  const id = head.kind === "stack" ? head.id : `activity:${head.id}`;
  const failures = steps.filter((x) => x.state === "failed").length;
  return { id, steps, summary, totals: failures ? `${summary} · ${failures} failed` : summary };
}

export type Run = { rows: Row[] };

/** The host can send context compaction inside a tool strip, including while it runs. */
function* splitCompactions(rows: Iterable<Row>): Generator<Row> {
  for (const row of rows) {
    if (row.kind !== "stack" || !row.steps.some((step) => step.kind === "compaction")) {
      yield row;
      continue;
    }
    let start = 0;
    for (let i = 0; i <= row.steps.length; i++) {
      const step = row.steps[i];
      if (step && step.kind !== "compaction") continue;
      if (i > start) {
        const steps = row.steps.slice(start, i);
        const summary = steps.length + (steps.length === 1 ? " step" : " steps");
        yield {
          ...row,
          id: start === 0 ? row.id : `stack:${steps[0]!.id}`,
          steps,
          summary,
          totals: summary,
          ms: step ? undefined : row.ms,
        };
      }
      if (step) {
        const running = step.state === "running";
        yield {
          kind: "divider",
          id: i === 0 ? row.id : `compaction:${step.id}`,
          live: row.live,
          icon: "fold-vertical",
          text: running ? "Compacting" : "Context compacted",
          running,
        };
      }
      start = i + 1;
    }
  }
}

/** A stack is exactly one uninterrupted sequence of activity rows. */
export function runs(rows: Row[]): (Row | Run)[] {
  const result: (Row | Run)[] = [];
  for (const row of splitCompactions(rows)) {
    const kind = messageKind(row);
    if (kind !== "activity") {
      result.push(
        kind === "divider" && row.kind === "notice"
          ? { kind: "divider", id: row.id, text: row.text, icon: "circle-stop", live: row.live }
          : row,
      );
      continue;
    }
    const previous = result.at(-1);
    if (previous && "rows" in previous) previous.rows.push(row);
    else result.push({ rows: [row] });
  }
  return result;
}
