import * as HoverCard from "@radix-ui/react-hover-card";
import { memo, useLayoutEffect, useRef, useState } from "react";
import card from "./ActivityStack.module.css";
import s from "./Bubbles.module.css";
import { post, store } from "./bridge";
import { fold } from "./fold";
import { Glyph } from "./glyph";
import { Images } from "./Images";
import { Link, Linked } from "./links";
import { Markdown } from "./Markdown";
import { menu } from "./menus";
import { EventGlyph } from "./StepGlyph";
import type { Dispatch, Mail, Report, Subagent, User, Visual } from "./types";
import { Avatar, Button, Buttons, CopyButton, IconButton, OpenInOrca, Ring, Status } from "./ui";

/** Higher than this folds down to eight lines. */
const TALL = 176;

function MailQueue({
  id,
  queue,
  busy,
  setBusy,
}: {
  id: string;
  queue: Report["queue"];
  busy: boolean;
  setBusy: (busy: boolean) => void;
}) {
  if (!queue) return null;
  return (
    <fieldset className={s.queue} disabled={busy} data-busy={busy || undefined}>
      <Buttons
        small
        choices={queue}
        onChoose={(choice) => {
          // Swift sends the message again with new buttons, or takes it away.
          if (choice !== "edit") {
            setBusy(true);
            setTimeout(() => setBusy(false), 4000);
          }
          post({ action: "choose", itemId: id, choice });
        }}
      />
      {busy && (
        <>
          <Ring />
          <small>Sending…</small>
        </>
      )}
    </fieldset>
  );
}

function ItemAnswer({ text }: { text: string }) {
  const lines = text.split("\n");
  if (!lines.some((line) => line.includes(" → ")) || !lines.every((line) => / →(?: |$)/.test(line)))
    return <Linked text={text} />;
  return lines.map((line, i) => {
    const at = line.indexOf(" →");
    const reply = line.slice(at + 2).trimStart();
    return (
      reply && (
        // biome-ignore lint/suspicious/noArrayIndexKey: static parsed prompt/reply lines are positional
        <div key={i} className={s.pair}>
          <small>{line.slice(0, at)}</small>
          <Linked text={reply} />
        </div>
      )
    );
  });
}

// elyx: blocks/message-cards.elyx#userMessageRow, #userMessageLong
export const UserBubble = memo(({ id, m }: { id: string; m: User }) => {
  const [busy, setBusy] = useState(false);
  const key = `user-message:${id}`,
    words = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(() => store.isOpen(key)),
    [long, setLong] = useState(false);
  // biome-ignore lint/correctness/useExhaustiveDependencies: re-measure height when bubble text or item reply changes
  useLayoutEffect(() => {
    const e = words.current;
    if (!e) return;
    const size = new ResizeObserver(() => setLong(e.scrollHeight > TALL));
    size.observe(e);
    return () => size.disconnect();
  }, [m.text, m.itemReply]);
  const toggle = () => {
    store.open(key, !open);
    fold(() => setOpen(!open));
  };
  return (
    <div className={s.mine}>
      <div className={s.user}>
        {!!m.refs?.length && (
          <span className={s.refs}>
            {m.refs.map((r, i) => (
              // biome-ignore lint/suspicious/noArrayIndexKey: attachment pills may share display labels across paths
              <em key={i} data-skill={r.skill || undefined}>
                {r.label}
              </em>
            ))}
          </span>
        )}
        {m.itemReply && (
          <div className={s.context}>
            <span>Answered ·</span>
            <Link url={`item:${m.itemReply.number}`}>{m.itemReply.title || `#${m.itemReply.number}`}</Link>
          </div>
        )}
        {m.itemReply && (
          <div className={s.words}>
            <ItemAnswer text={m.text} />
          </div>
        )}
        {!m.itemReply && m.text && (
          <div ref={words} className={s.words} data-cut={(long && !open) || undefined}>
            <Linked text={m.text} />
          </div>
        )}
        {!m.itemReply && long && (
          <div className={s.long}>
            <button type="button" className="chrome" aria-expanded={open} onClick={toggle}>
              {open ? "Show Less" : "Show More"}
            </button>
          </div>
        )}
        {!!m.images?.length && <Images images={m.images} />}
        <MailQueue id={id} queue={m.queue} busy={busy} setBusy={setBusy} />
        <div className={`${s.tools} chrome`}>
          {m.time && <small>{m.time}</small>}
          <CopyButton text={[...(m.refs ?? []).map((r) => r.label), m.text].join(" ").trim()} />
          {m.rewind && (
            <IconButton icon="history" label={m.rewind} onClick={() => post({ action: "rewind", itemId: id })} />
          )}
        </div>
      </div>
      <span className={s.human} role="img" aria-label="Human">
        <EventGlyph name="user" tone="ink-agent-icon" />
      </span>
      {m.problem && <small className={s.problem}>{m.problem}</small>}
    </div>
  );
});

const openWorker = (m: Mail) => m.link && post({ action: "openWorker", ...m.link });

/** The words of one message, short or whole. */
function Words({ m, open }: { m: Mail; open: boolean }) {
  return (
    <div className={s.said}>
      {m.subject && <b>{m.subject}</b>}
      {m.text &&
        (open ? (
          <Markdown source={m.text} />
        ) : (
          <p>
            <Linked text={m.text} />
          </p>
        ))}
      {open && m.payload && (
        <pre>
          <Linked text={m.payload} />
        </pre>
      )}
    </div>
  );
}
const Older = ({ list }: { list: Mail[] }) =>
  list.map((m, i) => (
    // biome-ignore lint/suspicious/noArrayIndexKey: older mail updates have no per-entry id from host
    <section key={i} className={s.older}>
      <header>
        <Avatar agent={m.agent} bare />
        <span>{m.label}</span>
        <b>{m.name}</b>
        {m.badge && <Status badge={m.badge} plain />}
        <small>{m.time}</small>
      </header>
      <Words m={m} open />
    </section>
  ));

// elyx: blocks/message-cards.elyx#dispatchCard, #dispatchFailed
/** What a Bot or an Agent gave to a Worker. It belongs to the Agent's side, so it is a strip, not a bubble. */
export const DispatchCard = memo(({ id, m, rail }: { id: string; m: Dispatch; rail?: boolean }) => {
  const [open, setOpen] = useState(() => store.isOpen(id));
  const toggle = () => {
    store.open(id, !open);
    fold(() => setOpen(!open));
  };
  const running = m.badge?.mark === "working",
    failed = m.badge?.mark === "failed";
  const lead = <EventGlyph name="send-horizontal" running={running} />;
  return (
    <div className={s.dispatch}>
      <header className="chrome">
        {!rail && (m.agent ? <Avatar agent={m.agent} bare running={running} failed={failed} fallback={lead} /> : lead)}
        <span>{m.label}</span>
        <b>{m.name}</b>
        {m.chips.length > 0 && <em>for {m.chips.map((c) => `#${c.number}`).join(", ")}</em>}
        <i />
        {m.badge && <Status badge={m.badge} />}
        <small>{m.time}</small>
        {m.link && <IconButton icon="external-open" label="Open Worker" onClick={() => openWorker(m)} />}
        <button
          type="button"
          className={s.toggle}
          aria-label={open ? "Collapse" : "Expand"}
          aria-expanded={open}
          onClick={toggle}
        >
          <Glyph name="chevron-right" />
        </button>
      </header>
      <Words m={m} open={open} />
      {open &&
        m.chips.map((c) => (
          <small key={c.number}>
            #{c.number} · {c.title}
          </small>
        ))}
      {!open && m.older.length > 0 && <small>{m.older.length + 1} updates</small>}
      {open && <Older list={m.older} />}
      {m.shortened && <OpenInOrca itemId={id} small />}
    </div>
  );
});

// elyx: blocks/message-cards.elyx#workerCallbackRow, #workerCallbackBlocked, #agentMailWaiting, #agentMailFailure
/** A Worker talks like a person: on the right, with its face, never as an envelope. */
export const WorkerReport = memo(({ id, m }: { id: string; m: Report }) => {
  const [open, setOpen] = useState(() => store.isOpen(id)),
    [busy, setBusy] = useState(false);
  const toggle = () => {
    store.open(id, !open);
    fold(() => setOpen(!open));
  };
  const own = m.agent && m.agent.toLowerCase() !== m.name.toLowerCase();
  return (
    <div className={s.mine}>
      <div className={`${s.user} ${s.report}`}>
        <header>
          <EventGlyph name="mail-open" running={m.badge?.mark === "working" || busy} />
          <b>
            {m.name}
            {own && <> · {m.agent![0]!.toUpperCase() + m.agent!.slice(1)}</>}
          </b>
          <small>{m.label}</small>
          {m.badge && <Status badge={m.badge} />}
          <button
            type="button"
            className={`${s.toggle} chrome`}
            aria-label={open ? "Collapse" : "Expand"}
            aria-expanded={open}
            onClick={toggle}
          >
            <Glyph name="chevron-right" />
          </button>
        </header>
        <Words m={m} open={open} />
        {!!m.images?.length && <Images images={m.images} />}
        {m.report && (
          <button
            type="button"
            className={`${s.file} chrome`}
            onClick={() => post({ action: "openReport", dispatchId: m.report!.dispatchId })}
          >
            <EventGlyph name="file-output" />
            <span>{m.report.name ?? "View Result"}</span>
            <Glyph name="external-open" />
          </button>
        )}
        <div className={`${s.tools} chrome`}>
          {m.time && <small>{m.time}</small>}
          <CopyButton text={[m.subject, m.text, m.payload].filter(Boolean).join("\n\n")} />
        </div>
        {open && <Older list={m.older} />}
        {((open && m.link) || m.shortened) && (
          <div className={s.more}>
            {m.shortened && <OpenInOrca itemId={id} small />}
            {open && m.link && <Button small label="Open Worker" onClick={() => openWorker(m)} />}
          </div>
        )}
        <MailQueue id={id} queue={m.queue} busy={busy} setBusy={setBusy} />
      </div>
      <Avatar agent={m.agent} />
    </div>
  );
});

// elyx: blocks/message-cards.elyx#subagentCard
export const SubagentRow = memo(({ m, rail }: { m: Subagent; rail?: boolean }) => {
  const running = m.badge?.mark === "working",
    failed = m.badge?.mark === "failed";
  const lead = <EventGlyph name="bot-message-square" running={running} />;
  return (
    <button
      type="button"
      className={`${s.agent} chrome`}
      onClick={() => post({ action: "openAgent", agentId: m.agentId })}
    >
      {!rail &&
        (m.agent || m.fallbackAgent ? (
          <Avatar
            agent={m.agent}
            fallbackAgent={m.fallbackAgent}
            bare
            running={running}
            failed={failed}
            fallback={lead}
          />
        ) : (
          lead
        ))}
      <b>{m.title}</b>
      {m.detail && <span>{m.detail}</span>}
      <i />
      {m.badge && <Status badge={m.badge} plain />}
      {m.tokens && <small>{m.tokens}</small>}
      <Glyph name="chevron-right" tone="ink-tertiary" />
    </button>
  );
});

// elyx: blocks/message-cards.elyx#inlineVisualTrigger, #inlineVisualHover
/** A page the Agent drew. It never runs in here: a click opens it in a window of its own. */
export const PreviewTrigger = memo(({ p, rail }: { p: Visual; rail?: boolean }) => {
  const [open, setOpen] = useState(false),
    dismiss = useRef(() => setOpen(false));
  const change = (next: boolean) => {
    setOpen(next);
    menu(next, dismiss.current);
  };
  return (
    <HoverCard.Root open={open} openDelay={300} closeDelay={120} onOpenChange={change}>
      <HoverCard.Trigger asChild>
        <button
          type="button"
          className={`${s.preview} chrome`}
          onClick={() => {
            change(false);
            post({ action: "openPreview", file: p.file, title: p.title });
          }}
        >
          {!rail && <EventGlyph name="image" />}
          <b>{p.title}</b>
          <small>{p.format}</small>
          <Glyph name="external-open" tone="ink-tertiary" />
        </button>
      </HoverCard.Trigger>
      <HoverCard.Portal>
        <HoverCard.Content className={`${card.card} ${s.glance} chrome`} side="top" align="start" sideOffset={4}>
          <header>
            <b>{p.title}</b>
            <small>{p.format}</small>
          </header>
          <code>{p.file}</code>
          <footer>Click to open</footer>
        </HoverCard.Content>
      </HoverCard.Portal>
    </HoverCard.Root>
  );
});
