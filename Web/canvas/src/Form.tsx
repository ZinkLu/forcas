import { type ReactNode, useId, useLayoutEffect, useRef, useState } from "react";
import s from "./DecisionCard.module.css";
import { fold } from "./fold";
import { Glyph } from "./glyph";
import { EventGlyph, type EventIcon } from "./StepGlyph";
import type { Ask, Phase, Pick } from "./types";
import { Button, Dot, Ring } from "./ui";

/** What was chosen so far. Another chat and back again must not lose it. */
const drafts = new Map<string, Pick[]>();
export const forget = (key: string) => {
  drafts.delete(key);
};

const filled = (p?: Pick) => !!p && (p.picks.length > 0 || p.reply !== undefined);
const blank = (asks: Ask[]): Pick[] =>
  asks.map((a) => {
    const own = a.text && (a.initial || (!a.options.length && a.allowEmpty));
    return { picks: [], reply: own ? (a.initial ?? "") : undefined };
  });
/** Safari ends a Chinese or Japanese word with a Return that no longer says it is composing. */
const composing = (e: { nativeEvent: KeyboardEvent; keyCode: number }) =>
  e.nativeEvent.isComposing || e.keyCode === 229;

type Props = {
  draft: string;
  icon: EventIcon;
  title: ReactNode;
  number?: string;
  asks: Ask[];
  phase: Phase;
  note?: string;
  waiting?: boolean;
  extra?: ReactNode;
  onSubmit: (picks: Pick[]) => void;
};
/** One question after the other, with replies to choose and a line for own words.
 *  Digits choose, Return goes on, Escape gives the keys back to the card. */
export function Form({ draft, icon, title, number, asks, phase, note, waiting, extra, onSubmit }: Props) {
  const [picks, setPicks] = useState(() => drafts.get(draft) ?? blank(asks)),
    [at, setAt] = useState(0);
  const id = useId(),
    form = useRef<HTMLFormElement>(null),
    own = useRef<HTMLTextAreaElement>(null);
  const ask = asks[at] ?? asks[0]!,
    pick = picks[at] ?? { picks: [] };
  const busy = phase === "submitting",
    last = at >= asks.length - 1;
  const valid = (p: Pick | undefined, a: Ask) =>
    filled(p) && (a.allowEmpty || p!.reply === undefined || !!p!.reply.trim());
  const ready = !busy && valid(pick, ask);

  const change = (next: Pick) => {
    const all = asks.map((_, i) => (i === at ? next : (picks[i] ?? { picks: [] })));
    drafts.set(draft, all);
    setPicks(all);
  };
  const choose = (i: number) => {
    if (busy) return;
    if (!ask.multiple) return change({ picks: [i] });
    const some = pick.picks.includes(i) ? pick.picks.filter((x) => x !== i) : [...pick.picks, i].sort((a, b) => a - b);
    change({ ...pick, picks: some });
  };
  const write = (text: string) => {
    const reply = text || ask.allowEmpty ? text : undefined;
    change({ picks: ask.multiple ? pick.picks : [], reply });
  };
  const go = (to: number) => {
    fold(() => setAt(to));
    form.current?.focus({ preventScroll: true });
  };
  const advance = (skip = false) => {
    if (busy || !(skip || ready)) return;
    const all = asks.map((_, i) => (skip && i === at ? { picks: [] } : (picks[i] ?? { picks: [] })));
    if (skip) {
      drafts.set(draft, all);
      setPicks(all);
    }
    if (!last) return go(at + 1);
    if (all.some(filled)) onSubmit(all.map((p) => (p.reply === undefined ? { picks: p.picks } : p)));
  };

  // Grows with its text up to eight lines.
  // biome-ignore lint/correctness/useExhaustiveDependencies: re-measure textarea scrollHeight when reply or active question changes
  useLayoutEffect(() => {
    const e = own.current;
    if (!e) return;
    e.style.height = "0";
    e.style.height = `${Math.min(8 * 16, Math.max(ask.multiline ? 3 * 16 : 16, e.scrollHeight))}px`;
  }, [pick.reply, at, ask.multiline]);

  const count = asks.length > 1 ? `${at + 1} of ${asks.length}` : "";
  const hint = note ?? [count, ask.multiple ? "Choose any" : ""].filter(Boolean).join(" · ");
  const lead = typeof title === "string" && title !== ask.prompt ? ask.prompt : undefined;
  return (
    <form
      ref={form}
      className={s.card}
      tabIndex={-1}
      aria-labelledby={id}
      data-busy={busy || undefined}
      onSubmit={(e) => {
        e.preventDefault();
        advance();
      }}
      onKeyDown={(e) => {
        if (composing(e) || e.repeat) return;
        const typing = e.target === own.current;
        if (e.key === "Escape") return e.currentTarget.focus();
        if (e.key === "Enter" && (typing ? (ask.multiline ? e.metaKey : !e.shiftKey) : e.target === e.currentTarget)) {
          e.preventDefault();
          return advance();
        }
        if (typing || e.metaKey || e.ctrlKey || e.altKey) return;
        const n = +e.key;
        if (n >= 1 && n <= ask.options.length) choose(n - 1);
        else if (ask.text && n === ask.options.length + 1) own.current?.focus();
        else return;
        e.preventDefault();
      }}
    >
      <div className={s.heading}>
        <header className={s.head}>
          <EventGlyph running={busy} name={icon} tone="ink-primary" />
          <b id={id}>{title}</b>
          {number && <small>{number}</small>}
          <span className={s.status}>
            <Dot mark={busy ? "working" : "needsYou"} />
            {busy ? "Submitting…" : "Needs You"}
          </span>
        </header>
        {ask.header && ask.header !== title && <small>{ask.header}</small>}
        {lead && <p className={s.prompt}>{lead}</p>}
      </div>
      <fieldset key={at} className={s.options} disabled={busy}>
        {ask.options.map((o, i) => (
          // biome-ignore lint/suspicious/noArrayIndexKey: form choice picks are indexed by option position
          <label key={i} className={s.option}>
            <input
              type={ask.multiple ? "checkbox" : "radio"}
              name={`${id}${at}`}
              checked={pick.picks.includes(i)}
              onChange={() => choose(i)}
            />
            <kbd>{i + 1}</kbd>
            <span>
              <b>{o.label}</b>
              {o.detail && <small>{o.detail}</small>}
              {o.preview && <pre>{o.preview}</pre>}
            </span>
            {o.recommended && <em>Recommended</em>}
            <Glyph name="check" tone="ink-primary" />
          </label>
        ))}
        {ask.text && (
          <label className={s.reply}>
            <Glyph name="edit" />
            <textarea
              ref={own}
              rows={1}
              value={pick.reply ?? ""}
              aria-label={ask.placeholder ?? "Something else"}
              placeholder={ask.placeholder ?? (ask.options.length ? "Something else…" : "Your answer…")}
              onChange={(e) => write(e.target.value)}
            />
          </label>
        )}
      </fieldset>
      <footer className={s.foot}>
        <small role="status">
          {waiting && <Ring />}
          {hint}
        </small>
        {extra}
        {at > 0 && <Button label="Back" disabled={busy} onClick={() => go(at - 1)} />}
        {ask.skippable && (
          <Button
            label="Skip"
            onClick={() => advance(true)}
            disabled={busy || (last && !picks.some((p, i) => i !== at && filled(p)))}
          />
        )}
        <Button submit primary label={last ? "Submit" : "Next"} disabled={!ready} />
      </footer>
    </form>
  );
}
