import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { script } from "./script";
import s from "./Markdown.module.css";

/** `$…$`, `\(…\)` and `\[…\]` turn into `$$…$$`, so remark-math never has to guess.
 *  Code and finished `$$…$$` stay. No space just inside the marks and no letter, digit or `$`
 *  just outside, so prices and shell variables stay text. */
const marks = new RegExp(
  [
    /(?<fence>^ {0,3}(?<f>`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^ {0,3}\k<f>[`~]*[ \t]*$|$(?![\s\S])))/, // finished or not
    /(?<code>(?<!`)(?<c>`+)(?!`)[\s\S]{0,2000}?[^`]\k<c>(?!`))/,
    /(?<done>\$\$[^$]{1,2000}\$\$)/,
    /\\\[(?<block>[\s\S]{1,2000}?)\\\]/,
    /\\\((?<paren>\S|\S[^\n]{0,500}?\S)\\\)/,
    /(?<![\w$])\$(?<dollar>[^\s$]|[^\s$][^$\n]{0,500}?\S)\$(?![\w$])/,
    /\\[\s\S]/,
    /(?<stray>\$\$)/,
  ]
    .map((r) => r.source)
    .join("|"),
  "gm",
);
export function math(source: string) {
  if (!/\$|\\[([]/.test(source)) return source;
  return source.replace(marks, (all, ...rest) => {
    const { block, paren, dollar, stray } = rest.at(-1) as Record<string, string | undefined>;
    const inline = paren ?? dollar;
    if (block) return `\n$$\n${block.trim()}\n$$\n`;
    if (inline) return `$$${inline}$$`;
    return stray ? "\\$\\$" : all;
  });
}

declare global {
  interface Window {
    katex?: { render(tex: string, at: HTMLElement, options: object): void };
  }
}
const options = { output: "mathml", trust: false, throwOnError: false, maxExpand: 500, maxSize: 12 };

/** A formula up to here fits into every line. */
const SHORT = 16,
  lines = "p, li, td, th, h1, h2, h3, h4, h5, h6, [data-row]";

/** MathML needs no fonts and no stylesheet. The source stays readable until the script is in. */
export function Formula({ tex, display = false }: { tex: string; display?: boolean }) {
  const at = useRef<HTMLSpanElement>(null),
    [ready, setReady] = useState(!!window.katex);
  useEffect(() => {
    if (!ready) void script("../Render/katex.min.js").then(() => setReady(!!window.katex));
  }, [ready]);
  useLayoutEffect(() => {
    if (ready) window.katex!.render(tex, at.current!, { ...options, displayMode: display });
  }, [ready, tex, display]);
  useLayoutEffect(() => {
    const e = at.current!,
      line = e.closest(lines),
      inner = e.firstElementChild;
    if (!ready || display || tex.length < SHORT || !line || !inner) return;
    const size = new ResizeObserver(() => {
      e.toggleAttribute("data-wide", inner.getBoundingClientRect().width > line.clientWidth);
    });
    size.observe(line);
    return () => size.disconnect();
  }, [ready, tex, display]);
  const state = ready ? "math" : "tex"; // another key, so KaTeX never writes into a node React owns
  return (
    <span key={state} ref={at} className={s.formula} data-display={display || undefined}>
      {ready ? null : tex}
    </span>
  );
}
