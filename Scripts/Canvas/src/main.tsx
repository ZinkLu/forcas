import "./tokens.css";
import "./base.css";
import { memo, useLayoutEffect, useRef, useSyncExternalStore, type ReactNode } from "react";
import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { runs, timeline } from "./activity";
import { isAgentMail } from "./activityPolicy";
import { ActivityStack } from "./ActivityStack";
import { apply, loadOlderAtTop, post, store } from "./bridge";
import { DispatchCard, PreviewTrigger, SubagentRow, UserBubble, WorkerReport } from "./Bubbles";
import { ApprovalCard, QuestionCard, ReceiptLine, TaskItemCard } from "./DecisionCard";
import { tail } from "./fold";
import { follow } from "./follow";
import { Images } from "./Images";
import { Markdown } from "./Markdown";
import { AttentionCard, CardLine, ChangesStrip, DividerLine, NoticeLine, WorkingLine } from "./Notes";
import type { Batch, Row } from "./types";

function body(r: Row): ReactNode {
  switch (r.kind) {
    case "user": return <UserBubble id={r.id} m={r} />;
    case "answer":
      return <><Markdown source={r.markdown} streaming={r.streaming} />{!!r.images?.length && <Images images={r.images} />}</>;
    case "stack": return <ActivityStack strip={r} live={r.live} />;
    case "taskItem": return <TaskItemCard id={r.id} m={r} />;
    case "approval": return <ApprovalCard id={r.id} m={r} />;
    case "question": return <QuestionCard id={r.id} m={r} />;
    case "receipt": return <ReceiptLine id={r.id} m={r} live={r.live} />;
    case "dispatch": return <DispatchCard id={r.id} m={r} />;
    case "report": return <WorkerReport id={r.id} m={r} />;
    case "subagent": return <SubagentRow m={r} />;
    case "visual": return <PreviewTrigger p={r} />;
    case "divider": return <DividerLine m={r} />;
    case "changes": return <ChangesStrip id={r.id} m={r} />;
    case "notice": return <NoticeLine m={r} />;
    case "card":
      if (isAgentMail(r)) return <WorkerReport id={r.id} m={{
        label: "Agent mail", name: r.title.split(" · ").slice(1).join(" · ") || "Agent",
        text: r.lines.join("\n"), badge: r.state, chips: [], older: [],
      }} />;
      return <CardLine id={r.id} m={r} />;
    case "attention": return <AttentionCard id={r.id} m={r} />;
    case "images": return <Images images={r.images} />;
    case "working": return <WorkingLine m={r} />;
  }
}
const View = memo(({ r }: { r: Row }) => <div className="row" data-row data-id={r.id} data-kind={r.kind}>{body(r)}</div>);

const Run = memo(function Run({ rows }: { rows: Row[] }) {
  const first = rows[0]!;
  if (rows.length === 1 && first.kind === "stack") return <ActivityStack strip={first} live={first.live} />;
  return <ActivityStack strip={timeline(rows)} live={first.live} renderRow={body} />;
}, (a, b) => a.rows.length === b.rows.length && a.rows.every((r, i) => r === b.rows[i]));

let end: ReturnType<typeof follow>;
function App() {
  const { rows, waiting, said } = useSyncExternalStore(store.sub, store.get);
  const box = useRef<HTMLDivElement>(null), stream = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    end = follow(box.current!, stream.current!, show => post({ action: "latest", show }), loadOlderAtTop);
    tail.stop = end.stop;
    return end.dispose;
  }, []);
  return (
    <>
      <div id="scroll" ref={box}>
        <div id="stream" ref={stream}>
          {runs(waiting ? rows.slice(waiting) : rows).map(r => "rows" in r
            ? <Run key={r.rows[0]!.id} {...r} /> : <View key={r.id} r={r} />)}
        </div>
      </div>
      <div id="said" role="status" aria-live="polite">{said}</div>
    </>
  );
}

// Drawn at once, so `end` exists before Swift can call apply().
flushSync(() => createRoot(document.getElementById("root")!).render(<App />));
Object.assign(window, { forcas: { apply: (m: Batch) => apply(m, end) } });
