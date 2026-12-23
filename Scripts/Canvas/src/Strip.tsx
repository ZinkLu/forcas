import { memo, useEffect, useState } from "react";
import { post, store } from "./bridge";
import { Diff } from "./Diff";
import { fold } from "./fold";
import { Glyph } from "./glyph";
import { Images } from "./Images";
import { Markdown } from "./Markdown";
import { Clock } from "./Notes";
import { StepGlyph } from "./StepGlyph";
import { icon, type Body, type Step, type Strip } from "./steps";
import s from "./ActivityStack.module.css";

const MAX = 10;

/** What a screen reader says: the state, then what the hover card shows. The glyphs alone say nothing. */
export function spoken({ steps, summary, totals }: Strip) {
  const last = steps.at(-1);
  const now = last?.state === "running" ? `${last.verb} ${last.target ?? ""}`.trim() : summary;
  return `${now}. ${totals}`;
}

/** The step that just left, kept while it fades. Only text that turned out to be the answer ever leaves.
 *  `back` outlives the glyph, or the label would come in a second time. */
function useLeaving(steps: Step[]) {
  const [seen, setSeen] = useState(steps);
  const [gone, setGone] = useState<Step>(), [back, setBack] = useState(false);
  if (steps !== seen) {
    const last = seen.at(-1);
    const left = last && !steps.some(x => x.id === last.id) ? last : undefined;
    setSeen(steps);
    setGone(left);
    setBack(!!left);
  }
  useEffect(() => {
    if (!gone) return;
    const t = setTimeout(() => setGone(undefined), 180);
    return () => clearTimeout(t);
  }, [gone]);
  return { gone, back };
}

/** The glyphs and the label. `base` is how many steps history brought along; only later ones animate. */
export function StripBody({ strip, base }: { strip: Strip; base: number }) {
  const { steps } = strip, last = steps.at(-1), { gone, back } = useLeaving(steps);
  const hidden = Math.max(0, steps.length - MAX), failed = steps.filter(x => x.state === "failed").length;
  const active = last?.state === "running" ? last : undefined;
  return (
    <>
      <span className={s.steps}>
        {hidden > 0 && <span className={s.more}>+{hidden}</span>}
        {steps.slice(hidden).map((x, i) => (
          <span
            key={x.id} className={s.step} data-step={x.id} data-state={x.state}
            data-enter={i + hidden >= base || undefined}
          >
            <StepGlyph kind={x.kind} state={x.state} />
          </span>
        ))}
        {gone && (
          <span key={gone.id} className={`${s.step} ${s.gone}`} aria-hidden>
            <StepGlyph kind={gone.kind} state={undefined} />
          </span>
        )}
      </span>
      <span key={steps.length} className={s.tail} data-enter={back ? "back" : steps.length > base || undefined}>
        {failed > 0 && <b className={s.failed}>{failed} failed</b>}
        {active ? (
          <>
            <span className={s.now}><b>{active.verb}</b>{active.target && <code>{active.target}</code>}</span>
            <Clock ms={strip.ms ?? 0} />
          </>
        ) : <span>{strip.summary}</span>}
        <span className={s.chevron}><Glyph name="chevron-right" tone="ink-tertiary" /></span>
      </span>
    </>
  );
}

// elyx: blocks/activity-stack.elyx#activitySummary, #activityStepDetail
/** The step under the pointer, or the totals. */
export function CardBody({ strip, at }: { strip: Strip; at?: string }) {
  const step = strip.steps.find(x => x.id === at);
  if (!step) return <span className={s.totals}>{strip.totals}</span>;
  return (
    <>
      <span className={s.now}><b>{step.verb}</b>{step.target && <code>{step.target}</code>}</span>
      <small>
        {step.add !== undefined && <span className={s.add}>+{step.add}</span>}
        {step.del !== undefined && <span className={s.del}>−{step.del}</span>}
        {step.detail}
      </small>
    </>
  );
}

const FEW = 12;
// elyx: blocks/activity-stack.elyx#activityOutput, #activityOutputFailed
/** A result stands at the end, so a long output shows its last lines. Only the newest is in primary ink. */
function Output({ text, failed }: { text: string; failed?: boolean }) {
  const [whole, setWhole] = useState(false), all = text.split("\n");
  const shown = whole ? text : all.slice(-FEW).join("\n"), cut = shown.lastIndexOf("\n") + 1;
  return (
    <div className={s.output} data-failed={failed || undefined}>
      {all.length > FEW && (
        <button type="button" className="chrome" onClick={() => fold(() => setWhole(!whole))}>
          {whole ? "Show Less" : `Show All · ${all.length} lines`}
        </button>
      )}
      <pre>{shown.slice(0, cut)}<b>{shown.slice(cut)}</b></pre>
    </div>
  );
}

// elyx: blocks/activity-stack.elyx#activityThoughtOpen, #activityTasks, #activityEditOpen
function Detail({ body, failed }: { body: Body; failed?: boolean }) {
  switch (body.type) {
    case "output": return <Output text={body.text} failed={failed} />;
    case "thought": case "text": return <div className={s.words}><Markdown source={body.text} /></div>;
    case "diff":
      return body.files.map((f, i) => <Diff key={i} patch={f.patch} path={body.files.length > 1 ? f.path : undefined} />);
    case "tasks":
      return (
        <ul className={s.tasks}>
          {body.tasks.map((t, i) => (
            <li key={i} data-state={t.state}>{t.state === "done" ? <Glyph name="check" /> : <i />}{t.title}</li>
          ))}
        </ul>
      );
  }
}

/** One step. A failed command shows its output at once, everything else waits for a click. */
const Event = memo(function Event({ x, ms }: { x: Step; ms?: number }) {
  const key = `step:${x.id}`, failed = x.state === "failed", note = x.body?.type === "text";
  const [chosen, setOpen] = useState<boolean | undefined>(() => store.isOpen(key) || undefined);
  const open = chosen ?? (failed && x.body?.type === "output");
  const can = !note && !!(x.body || x.more || x.images?.length);
  const missing = open && !!x.more && !x.body;
  useEffect(() => { if (missing) post({ action: "detail", itemId: x.id }); }, [missing, x.id]);
  const toggle = () => {
    if (x.agentId) return post({ action: "openAgent", agentId: x.agentId });
    if (!open && x.more && x.body) post({ action: "detail", itemId: x.id });
    store.open(key, !open);
    fold(() => setOpen(!open));
  };
  return (
    <div className={s.event} data-state={x.state}>
      <span className={s.rail}><Glyph name={icon[x.kind]} /></span>
      <div>
        {!note && (
          <button
            type="button" className={`${s.line} chrome`} disabled={!can && !x.agentId}
            aria-expanded={can ? open : undefined} onClick={toggle}
          >
            <span className={s.now}>
              <span>{x.verb}</span>
              {x.target && (x.kind === "thought" ? <em>{x.target}</em> : <code>{x.target}</code>)}
            </span>
            <span className={s.result}>
              {x.add !== undefined && <small className={s.add}>+{x.add}</small>}
              {x.del !== undefined && <small className={s.del}>−{x.del}</small>}
              {ms === undefined ? x.detail && <small>{x.detail}</small> : <Clock ms={ms} />}
              {(can || x.agentId) && <Glyph name="chevron-right" tone="ink-tertiary" />}
            </span>
          </button>
        )}
        {x.body && (open || note) && <Detail body={x.body} failed={failed} />}
        {open && !!x.images?.length && <div className={s.pictures}><Images images={x.images} /></div>}
        {open && x.path && (
          <button type="button" className={`${s.open} chrome`} onClick={() => post({ action: "openFile", path: x.path! })}>
            Open File
          </button>
        )}
      </div>
    </div>
  );
});

// elyx: blocks/activity-stack.elyx#activityStackOpen, #activityEvent, #activityThought, #activityEdit, #activityNote
/** Its own memo, so a toggle never walks the rows again.
 *  The first screen mounts at once, the rest after the slide. */
export const Events = memo(function Events({ steps, ms = 0, all }: { steps: Step[]; ms?: number; all: boolean }) {
  return (
    <div className={s.rows}>
      {(all ? steps : steps.slice(0, Math.ceil(innerHeight / 28) + 8)).map(x => (
        <Event key={x.id} x={x} ms={x.state === "running" && x === steps.at(-1) ? ms : undefined} />
      ))}
    </div>
  );
});
