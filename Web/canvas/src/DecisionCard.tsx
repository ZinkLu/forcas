import { memo, useEffect, useRef, useState } from "react";
import { post } from "./bridge";
import s from "./DecisionCard.module.css";
import { Form, forget } from "./Form";
import { fold } from "./fold";
import { Glyph } from "./glyph";
import { EventGlyph, type EventIcon } from "./StepGlyph";
import type { Approval, Question, Receipt, TaskItem } from "./types";
import { Button, Buttons, Dot, OpenInOrca } from "./ui";

const Head = ({ icon, title, number, busy }: { icon: EventIcon; title: string; number?: string; busy?: boolean }) => (
  <header className={s.head}>
    <EventGlyph running={busy} name={icon} tone="ink-primary" />
    <b>{title}</b>
    {number && <small>{number}</small>}
    <span className={s.status}>
      <Dot mark={busy ? "working" : "needsYou"} />
      {busy ? "Submitting…" : "Needs You"}
    </span>
  </header>
);

// elyx: blocks/decision-cards.elyx#taskItemCard, #taskItemChosen, #taskItemSubmitting, #taskItemOffline, #taskItemOlderHost
/** What a Bot asks about one of its Items. Swift writes the comment and owns the request id,
 *  so sending twice never answers twice. */
export const TaskItemCard = memo(function TaskItemCard({ id, m }: { id: string; m: TaskItem }) {
  if (m.phase === "host") {
    return (
      <div className={s.card}>
        <div className={s.heading}>
          <Head icon="clipboard-list" title={m.title} number={`#${m.number}`} />
          <p className={s.prompt}>{m.asks[0]?.prompt}</p>
        </div>
        <footer className={s.foot}>
          <small>{m.note}</small>
          <OpenInOrca itemId={id} />
        </footer>
      </div>
    );
  }
  const draft = `${m.uid}:${m.questionId}`;
  return (
    <Form
      key={draft}
      draft={draft}
      icon="clipboard-list"
      title={m.title}
      number={`#${m.number}`}
      asks={m.asks}
      phase={m.phase}
      note={m.note}
      waiting={m.waiting}
      onSubmit={(answers) => post({ action: "answerItem", uid: m.uid, questionId: m.questionId, answers })}
    />
  );
});

// elyx: blocks/decision-cards.elyx#askQuestionCard, #askQuestionMultiple, #askQuestionFreeText
export const QuestionCard = memo(function QuestionCard({ id, m }: { id: string; m: Question }) {
  const first = m.asks[0];
  if (m.phase === "host" || !first) {
    return (
      <div className={s.card}>
        <Head icon="circle-help" title={first?.prompt ?? "Question"} />
        <footer className={s.foot}>
          <small>{m.note}</small>
          <OpenInOrca itemId={id} />
        </footer>
      </div>
    );
  }
  return <Asked id={id} m={m} />;
});
function Asked({ id, m }: { id: string; m: Question }) {
  // One question is its own title. Several share the header line.
  const one = m.asks.length === 1 ? m.asks[0]!.prompt : (m.asks[0]!.header ?? "Questions");
  return (
    <Form
      draft={id}
      icon="circle-help"
      title={one}
      asks={m.asks}
      phase={m.phase}
      note={m.note}
      extra={
        m.cancel && (
          <Button
            label="Cancel"
            disabled={m.phase === "submitting"}
            onClick={() => post({ action: "cancelPrompt", itemId: id })}
          />
        )
      }
      onSubmit={(answers) => post({ action: "answerQuestion", itemId: id, answers })}
    />
  );
}

// elyx: blocks/decision-cards.elyx#approvalCard, #planApprovalCard, #approvalSubmitting
export const ApprovalCard = memo(({ id, m }: { id: string; m: Approval }) => {
  const busy = m.phase === "submitting";
  const icon = m.icon === "list-checks" ? "clipboard-check" : m.icon === "shield" ? "shield-check" : m.icon;
  return (
    <div className={s.card} data-busy={busy || undefined}>
      <div className={s.heading}>
        <Head icon={icon} title={m.title} busy={busy} />
        {m.prompt && <p className={s.why}>{m.prompt}</p>}
      </div>
      {m.code.map((c, i) => (
        // biome-ignore lint/suspicious/noArrayIndexKey: approval command snippets are static positional blocks
        <pre key={i} className={s.code} data-mono={c.mono || undefined}>
          {c.text}
        </pre>
      ))}
      {m.notes.map((n, i) => (
        // biome-ignore lint/suspicious/noArrayIndexKey: static approval notes have no separate identifier
        <small key={i}>{n}</small>
      ))}
      <footer className={s.foot}>
        {m.phase !== "host" && (
          <div className={s.choices}>
            <Buttons
              choices={busy ? m.choices.map((c) => ({ ...c, disabled: true })) : m.choices}
              onChoose={(optionId) => post({ action: "decide", itemId: id, optionId })}
            />
            {m.cancel && (
              <Button label="Cancel" disabled={busy} onClick={() => post({ action: "cancelPrompt", itemId: id })} />
            )}
          </div>
        )}
        <small>{m.note}</small>
        {m.phase === "host" && <OpenInOrca itemId={id} />}
      </footer>
    </div>
  );
});

// elyx: blocks/decision-cards.elyx#approvalReceipt, #questionReceipt, #taskItemAnswered, #taskItemAnsweredOpen
export const ReceiptLine = memo(({ id, m, live, rail }: { id: string; m: Receipt; live?: boolean; rail?: boolean }) => {
  const [open, setOpen] = useState(false),
    line = useRef<HTMLButtonElement>(null),
    many = !!m.lines?.length;
  useEffect(() => {
    forget(id);
    // The form is gone, so focus moves to the line that took its place.
    if (live && document.hasFocus() && document.activeElement === document.body)
      line.current?.focus({ preventScroll: true });
  }, [id, live]);
  return (
    <div className={s.answered} data-rail={rail || undefined}>
      <button
        type="button"
        ref={line}
        className={`${s.receipt} ${live ? s.fold : ""}`}
        aria-expanded={many ? open : undefined}
        onClick={() => many && fold(() => setOpen(!open))}
      >
        {!rail && <EventGlyph name={receiptIcon(m)} />}
        <span>{m.lead}</span>
        {m.strong && <b>{m.strong}</b>}
        {m.code && <code>{m.code}</code>}
        {m.time && <small>{m.time}</small>}
        {many && <Glyph name="chevron-right" />}
      </button>
      {open &&
        m.lines!.map((l, i) => (
          // biome-ignore lint/suspicious/noArrayIndexKey: static receipt answer pairs are positional
          <p key={i} className={s.pair}>
            <span>{l.ask}</span>
            <b>{l.reply}</b>
          </p>
        ))}
    </div>
  );
});

export function receiptIcon(m: Receipt): EventIcon {
  switch (m.outcome) {
    case "replaced":
      return "replace";
    case "closed":
      return "circle-slash";
    case "answered":
      return "message-square-reply";
    case "approved":
      return "square-check-big";
    default:
      return m.icon === "check" && m.lines?.length ? "message-square-reply" : m.icon;
  }
}
