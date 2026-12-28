import "./tokens.css";
import "./base.css";
import { memo, type ReactNode, useLayoutEffect, useRef, useSyncExternalStore } from "react";
import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { ActivityStack } from "./ActivityStack";
import { runs, timeline } from "./activity";
import { isAgentMail } from "./activityPolicy";
import { DispatchCard, PreviewTrigger, SubagentRow, UserBubble, WorkerReport } from "./Bubbles";
import { apply, loadOlderAtTop, post, store } from "./bridge";
import { ApprovalCard, QuestionCard, ReceiptLine, TaskItemCard } from "./DecisionCard";
import { tail } from "./fold";
import { follow } from "./follow";
import { Images } from "./Images";
import { Markdown } from "./Markdown";
import { AttentionCard, CardLine, ChangesStrip, DividerLine, NoticeLine, WorkingLine } from "./Notes";
import { createSmoothWheel } from "./smoothWheel";
import type { Batch, ForcasGlobal, Row } from "./types";

function body(r: Row, rail = false): ReactNode {
  switch (r.kind) {
    case "user":
      return <UserBubble id={r.id} m={r} />;
    case "answer":
      return (
        <>
          <Markdown source={r.markdown} streaming={r.streaming} />
          {!!r.images?.length && <Images images={r.images} />}
        </>
      );
    case "stack":
      return <ActivityStack strip={r} live={r.live} />;
    case "taskItem":
      return <TaskItemCard id={r.id} m={r} />;
    case "approval":
      return <ApprovalCard id={r.id} m={r} />;
    case "question":
      return <QuestionCard id={r.id} m={r} />;
    case "receipt":
      return <ReceiptLine id={r.id} m={r} live={r.live} rail={rail} />;
    case "dispatch":
      return <DispatchCard id={r.id} m={r} rail={rail} />;
    case "report":
      return <WorkerReport id={r.id} m={r} />;
    case "subagent":
      return <SubagentRow m={r} rail={rail} />;
    case "visual":
      return <PreviewTrigger p={r} rail={rail} />;
    case "divider":
      return <DividerLine m={r} />;
    case "changes":
      return <ChangesStrip id={r.id} m={r} rail={rail} />;
    case "notice":
      return <NoticeLine m={r} rail={rail} />;
    case "card":
      if (isAgentMail(r))
        return (
          <WorkerReport
            id={r.id}
            m={{
              label: "Agent mail",
              name: r.title.split(" · ").slice(1).join(" · ") || "Agent",
              agent: r.agent,
              text: r.lines.join("\n"),
              badge: r.state,
              chips: [],
              older: [],
            }}
          />
        );
      return <CardLine id={r.id} m={r} rail={rail} />;
    case "attention":
      return <AttentionCard id={r.id} m={r} rail={rail} />;
    case "images":
      return <Images images={r.images} />;
    case "working":
      return <WorkingLine m={r} />;
  }
}
const View = memo(({ r }: { r: Row }) => (
  <div className="row" data-row data-id={r.id} data-kind={r.kind}>
    {body(r)}
  </div>
));

const Run = memo(
  function Run({ rows }: { rows: Row[] }) {
    const first = rows[0]!;
    if (rows.length === 1 && first.kind === "stack") return <ActivityStack strip={first} live={first.live} />;
    return <ActivityStack strip={timeline(rows)} live={first.live} renderRow={body} />;
  },
  (a, b) => a.rows.length === b.rows.length && a.rows.every((r, i) => r === b.rows[i]),
);

let wheel: ReturnType<typeof createSmoothWheel> | undefined;
let tailControl: Parameters<typeof apply>[1];
function App() {
  const { rows, waiting, said } = useSyncExternalStore(store.sub, store.get);
  const box = useRef<HTMLDivElement>(null),
    stream = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    const f = follow(
      box.current!,
      stream.current!,
      (show, gap) => post({ action: "latest", show, gap }),
      loadOlderAtTop,
    );
    window.addEventListener("forcas-find", f.stop);
    tail.stop = f.stop;
    const glide = createSmoothWheel(box.current!, f.wheelBy);
    wheel = glide;
    tailControl = {
      ...f,
      jump: () => {
        glide.cancel();
        f.jump();
      },
      suspend: () => {
        glide.suspend();
        f.suspend();
      },
      resume: () => {
        f.resume();
        glide.resume();
      },
    };
    return () => {
      window.removeEventListener("forcas-find", f.stop);
      glide.dispose();
      if (wheel === glide) wheel = undefined;
      f.dispose();
    };
  }, []);
  return (
    <>
      <div id="scroll" ref={box}>
        <div id="stream" ref={stream}>
          {runs(waiting ? rows.slice(waiting) : rows).map((r) =>
            "rows" in r ? <Run key={r.rows[0]!.id} {...r} /> : <View key={r.id} r={r} />,
          )}
        </div>
      </div>
      <div id="said" role="status" aria-live="polite">
        {said}
      </div>
    </>
  );
}

// Drawn at once, so `tailControl` exists before Swift can call apply().
flushSync(() => createRoot(document.getElementById("root")!).render(<App />));
const forcasGlobal: ForcasGlobal = {
  apply: (m: Batch) => apply(m, tailControl),
  wheel: (dx: number, dy: number, x: number, y: number, shift = false) => wheel?.nativeWheel(dx, dy, x, y, shift),
};
window.forcas = forcasGlobal;
