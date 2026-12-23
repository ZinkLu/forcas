import type { Card, Row } from "./types";

// Canvas supplies a fixed descriptor before the optional " · " and user-provided heading.
export const descriptor = (card: Card) => card.title.split(" · ", 1)[0];

export function isItemUpdate(card: Card) {
  const name = descriptor(card);
  return name === "Item" || name === "Item updated" ||
    (card.icon === "list-checks" && /^#\d+ · /.test(card.title));
}

export const isFailedCard = (card: Card) => card.state?.mark === "failed" || descriptor(card) === "Couldn’t start";

export function isAgentMail(card: Card) {
  return descriptor(card) === "Agent mail";
}

// Only these activity cards hang below a collapsed strip. Failures always stay inside.
const linkedCards = {
  worker: (r: Row) => r.kind === "dispatch" || (r.kind === "card" && descriptor(r) === "Worker"),
  inlinePreview: (r: Row) => r.kind === "visual",
  itemUpdated: (r: Row) => r.kind === "card" && isItemUpdate(r),
};

export function isLinked(row: Row) {
  return Object.values(linkedCards).some(matches => matches(row));
}

export function messageKind(row: Row): "conversation" | "divider" | "activity" {
  switch (row.kind) {
    case "user": case "report": case "answer":
    case "approval": case "question": case "taskItem":
    case "working": case "images": return "conversation";
    case "divider": return "divider";
    case "notice":
      // Stops carry a minus glyph. Turn outcomes can also arrive as plain status labels.
      if (row.failed) return "activity";
      return row.icon === "minus" || (!row.icon && /^(?:cancelled|canceled|cancellation|stopped|interrupted)$/i.test(row.text.trim()))
        ? "divider" : "activity";
    case "attention": return row.tone === "needs" ? "conversation" : "activity";
    case "card":
      if (descriptor(row) === "Context") return "divider";
      return isAgentMail(row) || row.state?.mark === "needsYou" ? "conversation" : "activity";
    default: return "activity";
  }
}
