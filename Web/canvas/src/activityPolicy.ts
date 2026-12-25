import type { Card, Row } from "./types";

export function isItemUpdate(card: Card) {
  return card.name === "bot-item-note" || !!card.entries?.length;
}

export const isFailedCard = (card: Card) => card.state?.mark === "failed" || card.name === "automation-run-not-started";

export function isAgentMail(card: Card) {
  return card.name === "mail";
}

// Only these activity cards hang below a collapsed strip. Failures always stay inside.
const linkedCards = {
  worker: (r: Row) => r.kind === "dispatch" || (r.kind === "card" && r.name === "agent-start"),
  inlinePreview: (r: Row) => r.kind === "visual",
  itemUpdated: (r: Row) => r.kind === "card" && isItemUpdate(r),
};

export function isLinked(row: Row) {
  return Object.values(linkedCards).some((matches) => matches(row));
}

export function messageKind(row: Row): "conversation" | "divider" | "activity" {
  switch (row.kind) {
    case "user":
    case "report":
    case "answer":
    case "approval":
    case "question":
    case "taskItem":
    case "working":
    case "images":
      return "conversation";
    case "divider":
      return "divider";
    case "notice":
      if (row.failed) return "activity";
      return row.icon === "minus" ? "divider" : "activity";
    case "attention":
      return row.tone === "needs" ? "conversation" : "activity";
    case "card":
      if (row.name === "botContext") return "divider";
      return isAgentMail(row) || row.state?.mark === "needsYou" ? "conversation" : "activity";
    default:
      return "activity";
  }
}
