import { memo, useEffect, useReducer, useRef, useState } from "react";
import { post, store, type State } from "./bridge";
import { fold } from "./fold";
import { Glyph } from "./glyph";
import type { Attention, Card, Changes, Divider, Notice, Working } from "./types";
import { Avatar, Banner, Button, Buttons, OpenInOrca, Ring, Status } from "./ui";
import s from "./Notes.module.css";

const clock = (ms: number) => {
  const s = Math.floor(ms / 1000), m = Math.floor(s / 60);
  const two = (n: number) => String(n % 60).padStart(2, "0");
  return m < 60 ? `${m}:${two(s)}` : `${Math.floor(m / 60)}:${two(m)}:${two(s)}`;
};
/** Counts on from the time Swift sent, so a running step costs no message per second. */
export function Clock({ ms }: { ms: number }) {
  const sent = useRef({ ms, at: performance.now() });
  const [, tick] = useReducer((n: number) => n + 1, 0);
  if (sent.current.ms !== ms) sent.current = { ms, at: performance.now() };
  const now = sent.current.ms + performance.now() - sent.current.at;
  useEffect(() => {
    const t = setTimeout(tick, 1000 - (now % 1000));
    return () => clearTimeout(t);
  });
  return <small>{clock(now)}</small>;
}

// elyx: blocks/message-cards.elyx#turnWorking
export const WorkingLine = memo(({ m }: { m: Working }) => (
  <div className={s.working}><Ring /><b>{m.label}</b><Clock ms={m.ms} />{m.tokens && <small>{m.tokens}</small>}</div>
));

// elyx: blocks/message-cards.elyx#earlierMessages, #historyLoading, #historyFailure
/** Not a row: when it goes, the row below it is what must stay in place. */
export function Earlier({ state }: { state: State["older"] }) {
  if (state === "none") return null;
  if (state === "failed") {
    return (
      <div>
        <Banner tone="error" title="Couldn’t load earlier messages">
          <Button small primary label="Retry" onClick={store.loadOlder} />
        </Banner>
      </div>
    );
  }
  return (
    <div className={`${s.earlier} chrome`}>
      {state === "loading"
        ? <><Ring /><small>Loading earlier messages…</small></>
        : <button type="button" onClick={store.loadOlder}>Earlier messages</button>}
    </div>
  );
}

// elyx: blocks/message-cards.elyx#harnessSwitchedDivider, #forkedFromDivider, #contextClearedDivider
export const DividerLine = memo(({ m }: { m: Divider }) => (
  <div className={s.divider} role="separator" aria-label={m.text}>
    <span>{m.agent ? <Avatar agent={m.agent} bare /> : m.icon && <Glyph name={m.icon} />}{m.text}</span>
  </div>
));

// elyx: blocks/message-cards.elyx#turnReceipt, #turnStopped, #turnInterrupted
export const NoticeLine = memo(({ m }: { m: Notice }) => (
  <div className={s.notice} data-failed={m.failed || undefined}>
    {m.icon && <Glyph name={m.icon} tone={m.failed ? "accent-error" : undefined} />}<span>{m.text}</span>
  </div>
));

const Count = ({ add, del }: { add?: number; del?: number }) => (
  <>
    {add !== undefined && <small className={s.add}>+{add}</small>}
    {del !== undefined && <small className={s.del}>−{del}</small>}
  </>
);
// elyx: blocks/message-cards.elyx#turnChanges, #turnChangesExpanded
export const ChangesStrip = memo(({ id, m }: { id: string; m: Changes }) => {
  const [open, setOpen] = useState(() => store.isOpen(id));
  const toggle = () => { store.open(id, !open); fold(() => setOpen(!open)); };
  return (
    <div className={s.changes}>
      <button type="button" className={`${s.strip} chrome`} aria-expanded={open} onClick={toggle}>
        <Glyph name="diff-file" /><span>{m.summary}</span><Count add={m.add} del={m.del} />
        <Glyph name="chevron-right" tone="ink-tertiary" />
      </button>
      {open && m.files.map((f, i) => (
        <button key={i} type="button" className={`${s.changed} chrome`} title={f.name} disabled={!f.path}
          onClick={() => post({ action: "openFile", path: f.path })}>
          <span className={s.rail}><Glyph name="edit" /></span>
          <span>Edited</span><code>{f.name}</code><i /><Count add={f.add} del={f.del} />
          {f.path && <Glyph name="chevron-right" tone="ink-tertiary" />}
        </button>
      ))}
    </div>
  );
});

// elyx: blocks/message-cards.elyx#processEvent, #processEventExpanded, #connectorOfferCard, #pullRequestCard
export const CardLine = memo(({ id, m }: { id: string; m: Card }) => {
  const [open, setOpen] = useState(() => store.isOpen(id)), more = m.lines.length > 0;
  const toggle = () => { store.open(id, !open); fold(() => setOpen(!open)); };
  return (
    <div className={s.card} data-host={m.host || undefined}>
      <div>
        <button type="button" className={`${s.title} chrome`} disabled={!more} aria-expanded={more ? open : undefined}
          onClick={toggle}>
          <Glyph name={m.icon} /><span>{m.title}</span>
          {m.state && <Status badge={m.state} plain />}
          {more && <Glyph name="chevron-right" tone="ink-tertiary" />}
        </button>
        {m.host && <OpenInOrca itemId={id} small />}
      </div>
      {open && more && <p>{m.lines.join("\n")}</p>}
    </div>
  );
});

// elyx: blocks/message-cards.elyx#recoveryCard, #failureRecoveryCard, #usageResume, #interruptedResume, #unknownCard
/** Something has to be done before the chat goes on. The main button stands last, on the far right. */
export const AttentionCard = memo(({ id, m }: { id: string; m: Attention }) => (
  <Banner tone={m.tone} title={m.title} detail={m.detail}>
    <Buttons small choices={m.buttons} onChoose={choice => post({ action: "choose", itemId: id, choice })} />
  </Banner>
));
