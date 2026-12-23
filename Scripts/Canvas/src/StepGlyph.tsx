import { Children, memo, useEffect, useState, type ReactElement } from "react";
import { Glyph } from "./glyph";
import { glyphs } from "./glyphs";
import { icon, type Step } from "./steps";
import s from "./StepGlyph.module.css";

type Name = keyof typeof glyphs;
/** Which shapes of an icon move while its step runs, by their order in the SVG.
 *  Icons without an entry stay still, only their wash breathes. */
const moves: Partial<Record<Name, number[][]>> = {
  sparkles: [[0], [1, 2], [3]],
  "file-text": [[2], [3], [4]],
  search: [[0, 1]],
  edit: [[0, 1]],
  terminal: [[0]],
  "message-square-text": [[3], [1], [2]],
  "fold-vertical": [[2, 4], [1, 3]],
};
const stroke = {
  fill: "none", stroke: "currentColor", strokeWidth: 1.85, strokeLinecap: "round", strokeLinejoin: "round",
} as const;
const shapes = (name: Name) =>
  Children.toArray((glyphs[name] as ReactElement<{ children: ReactElement[] }>).props.children);
const Part = ({ name, only }: { name: Name; only: (i: number) => boolean }) => (
  <svg viewBox="0 0 24 24" {...stroke}>{shapes(name).filter((_, i) => only(i))}</svg>
);

/** Loops pause while they are off screen. */
const watcher = new IntersectionObserver(seen => {
  for (const e of seen) e.target.toggleAttribute("data-away", !e.isIntersecting);
});
const watch = (e: HTMLElement | null) => {
  if (!e) return;
  watcher.observe(e);
  return () => watcher.unobserve(e);
};

// elyx: blocks/activity-stack.elyx#activityStep, #activityStepActive
/** A still icon in secondary ink. While the step runs, a warm copy moves above it.
 *  It fades out in place when the step ends. */
export const StepGlyph = memo(function StepGlyph({ kind, state }: Pick<Step, "kind" | "state">) {
  const name = icon[kind], parts = moves[name] ?? [], running = state === "running";
  const [live, setLive] = useState(running);
  if (running && !live) setLive(true);
  useEffect(() => {
    if (running) return;
    const t = setTimeout(() => setLive(false), 200);
    return () => clearTimeout(t);
  }, [running]);
  return (
    <>
      <span className={s.still}><Glyph name={name} tone={state === "failed" ? "accent-error" : undefined} /></span>
      {live && (
        <span ref={watch} className={s.live} data-kind={kind} data-parts={parts.length || undefined} aria-hidden>
          <Part name={name} only={i => !parts.flat().includes(i)} />
          {parts.map((p, i) => <Part key={i} name={name} only={n => p.includes(n)} />)}
        </span>
      )}
    </>
  );
});
