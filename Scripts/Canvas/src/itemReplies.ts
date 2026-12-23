import { isAgentMail } from "./activityPolicy";
import type { Mail, Row, User } from "./types";

type Reply = Pick<User, "text" | "itemReply">;
const envelope = /^─* *From: ORCA:ITEMS \(orca:items\)/i;
const owner = /^Your owner changed (?:item [1-9]\d* "|\d+ items:)/m;

// Orca batches status changes and comments. Only an answer event (or a comment
// that resumed Needs You) owns the following fence. Its width exceeds every
// run of '>' in the answer, so quoted fences in user text stay intact.
function replies(mail: Pick<Mail, "text" | "subject" | "payload" | "link">): Reply[] {
  const text = mail.text?.trim().replaceAll("\r\n", "\n");
  if (!text || !text.includes("changed ")) return [];
  const sourced = /"ownerSourced"\s*:\s*true/.test(mail.payload ?? "");
  const raw = envelope.test(text);
  if (raw && /\n──── From: /.test(text)) return []; // Never drop a second unsplit delivery.
  if (mail.link && mail.link.address !== "orca:items") return [];
  if (!sourced) {
    if (!owner.test(text) || !(raw || text.startsWith("Your owner changed ") || text.startsWith("Subject: Your owner "))) return [];
    if (mail.subject && !mail.subject.startsWith("Your owner ")) return [];
  }
  if (mail.payload && /"ownerSourced"\s*:\s*false/.test(mail.payload)) return [];

  const resumed = text.includes(" replied on the item, so it moved to In progress.");
  const event = /^- item ([1-9]\d{0,9}) "(.*)": (answered your question[^\n]*?|commented)(?: \(event [^)\n]+\))?:\s*(<{3,})[ \t\n]/gm;
  const result: Reply[] = [];
  for (let match; (match = event.exec(text));) {
    const [, number, title, action, fence] = match;
    const close = ">".repeat(fence!.length);
    const end = text.indexOf(close, event.lastIndex);
    if (end < 0) return [];
    const answer = text.slice(event.lastIndex, end).trim();
    event.lastIndex = end + close.length;
    if (!answer || (action === "commented" && !resumed)) return [];
    result.push({ text: answer, itemReply: { number: Number(number), title: title! } });
  }
  return result;
}

// Split deliveries before activity grouping. The last row retains the host id,
// attachments and queue actions. Non-answer members keep their own attribution.
const projections = new WeakMap<Row, Row[]>();

export function* itemReplies(rows: Row[]): Generator<Row> {
  for (const row of rows) {
    if (row.kind !== "report" && row.kind !== "card" && row.kind !== "user") {
      yield row;
      continue;
    }
    let projected = projections.get(row);
    if (!projected) {
      projected = [...project(row)];
      projections.set(row, projected);
    }
    yield* projected;
  }
}

function* project(row: Row): Generator<Row> {
  if (row.kind === "report") {
    const members = [...row.older].reverse().concat(row);
    const answers = members.map(replies);
    if (answers.some(group => group.length)) {
      for (const [i, mail] of members.entries()) {
        const id = mail === row ? row.id : row.id + "#mail" + i;
        const group = answers[i]!;
        if (!group.length) {
          yield { kind: "report", chips: [], ...mail, id, older: [] };
          continue;
        }
        yield* bubbles(id, group, mail === row ? row : {});
      }
      return;
    }
  } else if (row.kind === "card" && isAgentMail(row)) {
    const group = replies({ text: row.lines.join("\n") });
    if (group.length) { yield* bubbles(row.id, group, {}); return; }
  } else if (row.kind === "user" && envelope.test(row.text)) {
    const group = replies(row);
    if (group.length) { yield* bubbles(row.id, group, row); return; }
  }
  yield row;
}

function* bubbles(id: string, group: Reply[], source: Pick<User, "images" | "time" | "queue">): Generator<Row> {
  for (const [i, answer] of group.entries()) {
    const last = i === group.length - 1;
    yield {
      kind: "user", id: last ? id : id + "#reply" + i, ...answer, time: source.time,
      images: last ? source.images : undefined, queue: last ? source.queue : undefined,
    };
  }
}
