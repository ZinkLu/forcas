import { memo, useMemo, useState } from "react";
import s from "./Diff.module.css";
import { fold } from "./fold";
import { CopyButton } from "./ui";

type Line = { n?: number; sign: "+" | "-" | " "; text: string };
/** Only lines of code. Headers and `@@` say nothing that the numbers don't. */
function lines(patch: string): Line[] {
  let old = 0,
    now = 0,
    counted = false;
  const out: Line[] = [];
  for (const raw of patch.replace(/\n$/, "").split("\n")) {
    const hunk = raw.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)/);
    if (hunk) {
      [old, now, counted] = [+hunk[1]!, +hunk[2]!, true];
      continue;
    }
    if (/^(diff --git |index |new file|deleted file|similarity|rename |old mode|new mode|\\ )/.test(raw)) {
      counted = false;
      continue;
    }
    if (!counted && /^(---|\+\+\+) /.test(raw)) continue;
    const sign = raw[0],
      text = raw.slice(1);
    if (sign === "+") out.push({ n: counted ? now++ : undefined, sign, text });
    else if (sign === "-") out.push({ n: counted ? old++ : undefined, sign, text });
    else {
      out.push({ n: counted ? now : undefined, sign: " ", text: sign === " " ? text : raw });
      old++;
      now++;
    }
  }
  return out;
}

const FEW = 12;
// elyx: blocks/activity-stack.elyx#activityDiff
export const Diff = memo(function Diff({ patch, path }: { patch: string; path?: string }) {
  const all = useMemo(() => lines(patch), [patch]),
    [whole, setWhole] = useState(false);
  if (!all.length) return null;
  return (
    <figure className={s.diff}>
      {path && <figcaption>{path}</figcaption>}
      <div className={s.code}>
        {(whole ? all : all.slice(0, FEW)).map((l, i) => (
          // biome-ignore lint/suspicious/noArrayIndexKey: static unified diff lines are positional
          <div key={i} data-sign={l.sign}>
            <i>{l.n}</i>
            <code>{l.text}</code>
          </div>
        ))}
      </div>
      <footer className="chrome">
        <small>{whole || all.length <= FEW ? `${all.length} lines` : `${FEW} of ${all.length} lines`}</small>
        {all.length > FEW && (
          <button type="button" onClick={() => fold(() => setWhole(!whole))}>
            {whole ? "Show Less" : "Show All"}
          </button>
        )}
        <CopyButton text={patch} label="Copy diff" />
      </footer>
    </figure>
  );
});
