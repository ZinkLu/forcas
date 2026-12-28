import { marked } from "marked";
import { memo, type ReactNode, useEffect, useMemo, useRef, useState } from "react";
import ReactMarkdown, { type Components, type Options } from "react-markdown";
import remarkCjk from "remark-cjk-friendly";
import remarkGfm from "remark-gfm";
import remarkMath from "remark-math";
import remend from "remend";
import { CodeBlock, Diagram } from "./CodeBlock";
import { NamedImage } from "./Images";
import { FLUSH_MS, INK_MS, InkLedger } from "./ink";
import { addresses, isPath, Link } from "./links";
import s from "./Markdown.module.css";
import { Formula, math } from "./math";

type Node = {
  type: string;
  value?: string;
  tagName?: string;
  properties?: Record<string, unknown>;
  data?: unknown;
  children?: Node[];
};
const text = (n: Node): string => n.value ?? (n.children ?? []).map(text).join("");
const element = (tagName: string, properties: Node["properties"], children: Node[]): Node => ({
  type: "element",
  tagName,
  properties,
  children,
});
const words = (value: string): Node => ({ type: "text", value });

/** `> [!NOTE]` becomes a callout, as on GitHub. */
const callouts = () => (tree: Node) => {
  for (const quote of tree.children ?? []) {
    const first = quote.type === "blockquote" ? quote.children?.[0]?.children?.[0] : undefined;
    const kind = first?.value?.match(/^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/i);
    if (!first || !kind) continue;
    first.value = first.value!.slice(kind[0].length);
    const title = kind[1]![0]!.toUpperCase() + kind[1]!.slice(1).toLowerCase();
    quote.data = { hName: "aside", hProperties: { title } };
  }
};
const plugins = [
  remarkGfm,
  addresses,
  remarkCjk,
  [remarkMath, { singleDollarTextMath: false }],
  callouts,
] as Options["remarkPlugins"];

/** Raw HTML shows as text, so `Array<String>` stays whole and nothing runs. Only `<br>` keeps its meaning. */
const literal = () => (tree: Node) => {
  const walk = (n: Node) => {
    n.children = n.children?.map((c) => {
      if (c.type !== "raw") {
        walk(c);
        return c;
      }
      if (/^<br\s*\/?>$/i.test(c.value!)) return element("br", {}, []);
      return n === tree ? element("p", {}, [words(c.value!)]) : words(c.value!);
    });
  };
  walk(tree);
};

const isBlock = (n: Node) =>
  n.type === "element" && /^(p|h[1-6]|[uo]l|li|blockquote|aside|pre|table|hr)$/.test(n.tagName!);

/** Wraps the newest characters of the last block in spans and puts the bead behind them. Code is left alone. */
const ink = (ledger: InkLedger) => () => (tree: Node) => {
  const chunks = ledger.update(text(tree));
  let at = 0;
  const cut = (value: string): Node[] => {
    const start = at;
    at += value.length;
    const end = at;
    const out: Node[] = [];
    let p = start;
    for (const c of chunks) {
      const a = Math.max(c.from, p),
        b = Math.min(c.to, end);
      if (a >= b) continue;
      if (a > p) out.push(words(value.slice(p - start, a - start)));
      out.push(element("span", { "data-ink": c.born }, [words(value.slice(a - start, b - start))]));
      p = b;
    }
    if (p < end) out.push(words(value.slice(p - start)));
    return out;
  };
  const walk = (n: Node) => {
    if (n.tagName === "pre") {
      at += text(n).length;
      return;
    }
    n.children = n.children?.flatMap((c) => {
      if (c.type === "text") return cut(c.value!);
      walk(c);
      return [c];
    });
  };
  walk(tree);
  // The bead ends the last line and arrives with it, so it never runs ahead of text that is still clear.
  let end: Node = tree;
  for (let next: Node | undefined = tree; next; next = next.children?.findLast(isBlock)) end = next;
  if (end === tree || /^(pre|table|hr)$/.test(end.tagName!)) return;
  end.children!.push(element("span", { "data-bead": ledger.latest }, []));
};

/** The delay is negative for text that was mounted again, so a new parse never restarts a fade. */
function Ink({ born, children }: { born: number; children?: ReactNode }) {
  const [delay] = useState(() => born - performance.now());
  if (delay <= -INK_MS) return children;
  return (
    <span className={s.ink} style={{ animationDelay: `${delay}ms` }}>
      {children}
    </span>
  );
}
function Bead({ born }: { born: number }) {
  const [delay] = useState(() => born - performance.now());
  return <span className={s.bead} style={{ animationDelay: `${delay}ms` }} aria-hidden />;
}

/** The last flush finishes its fade before the block turns into plain text. */
function useLinger(on: boolean, ms: number) {
  const [late, setLate] = useState(on);
  if (on && !late) setLate(true);
  useEffect(() => {
    if (on) return;
    const t = setTimeout(() => setLate(false), ms);
    return () => clearTimeout(t);
  }, [on, ms]);
  return on || late;
}

const picture = /\.(png|jpe?g|gif|webp|avif|heic|bmp|tiff?)$/i;
const components: Components = {
  a: ({ href, children }) => <Link url={href ?? ""}>{children}</Link>,
  // A picture from the web is never fetched. One from the folder of the chat comes through Swift.
  img: ({ src, alt }) => {
    const url = String(src ?? ""),
      link = <Link url={url}>{alt || url}</Link>;
    return isPath(url) && picture.test(url) ? (
      <NamedImage path={url} alt={alt}>
        {link}
      </NamedImage>
    ) : (
      link
    );
  },
  aside: ({ title, children }) => (
    <aside className={s.callout}>
      <b>{title}</b>
      <div>{children}</div>
    </aside>
  ),
  table: ({ children }) => (
    <div className={s.table}>
      <table>{children}</table>
    </div>
  ),
  code: ({ node, className, children }) =>
    className?.includes("math-inline") ? (
      <Formula tex={text(node as Node)} />
    ) : /^https?:\/\/\S+$/i.test(text(node as Node)) ? (
      <Link url={text(node as Node)}>
        <code>{children}</code>
      </Link>
    ) : (
      <code>{children}</code>
    ),
  pre: ({ node }) => {
    const code = node?.children[0] as Node | undefined,
      names = (code?.properties?.className ?? []) as string[];
    if (names.includes("math-display")) return <Formula tex={text(code!)} display />;
    const lang = names[0]?.slice("language-".length),
      source = code ? text(code).replace(/\n$/, "") : "";
    return lang?.toLowerCase() === "mermaid" ? <Diagram code={source} /> : <CodeBlock lang={lang} code={source} />;
  },
  span: ({ node, children }) => {
    const { "data-ink": born, "data-bead": bead } = (node?.properties ?? {}) as Record<string, unknown>;
    if (typeof bead === "number") return <Bead key={bead} born={bead} />;
    return typeof born === "number" ? (
      <Ink key={born} born={born}>
        {children}
      </Ink>
    ) : (
      <span>{children}</span>
    );
  },
};

/** `Link` decides what an address may do. The usual filter would empty those of files. */
// remark encodes IPv6 brackets even in the authority. Restore only that host, leaving the path untouched.
const keep = (url: string) => url.replace(/^(https?:\/\/)%5B::1%5D(?=[:/?#]|$)/i, "$1[::1]");
const Block = memo(({ source, tail, ledger }: { source: string; tail: boolean; ledger: InkLedger }) => {
  const rehype = useMemo(() => (tail ? [literal, ink(ledger)] : [literal]), [tail, ledger]);
  return (
    <ReactMarkdown remarkPlugins={plugins} rehypePlugins={rehype} components={components} urlTransform={keep}>
      {tail ? remend(source, { htmlTags: false }) : source}
    </ReactMarkdown>
  );
});

/** Lines inside `$$` can look like a list, so an open formula takes the next block along. */
const split = (source: string) => {
  const out: string[] = [];
  for (const t of marked.lexer(source, { gfm: true })) {
    const open = t.type !== "code" && out.at(-1)?.match(/^\$\$$/gm)?.length === 1;
    if (open) out[out.length - 1] += t.raw;
    else if (t.raw.trim()) out.push(t.raw);
  }
  return out;
};

/** Text marked inside the block being written stays put until it is released.
 *  Otherwise a new parse would drop the selection. */
function useHeld(latest: string, streaming: boolean, box: { current: HTMLElement | null }) {
  const now = useRef(latest),
    [held, hold] = useState<string>();
  now.current = latest;
  useEffect(() => {
    if (!streaming && held === undefined) return;
    const check = () => {
      const m = getSelection(),
        end = box.current?.lastElementChild;
      const inside = m && !m.isCollapsed && end && (end.contains(m.anchorNode) || end.contains(m.focusNode));
      hold((h) => (inside ? (h ?? now.current) : undefined));
    };
    document.addEventListener("selectionchange", check);
    return () => document.removeEventListener("selectionchange", check);
  }, [streaming, held, box]);
  return held ?? latest;
}

// elyx: blocks/message-cards.elyx#markdownReply, #streamingTextLiquidInk
/** Finished blocks keep their React element. Only the last block is parsed again. */
type Props = { source: string; streaming?: boolean };
export const Markdown = memo(function Markdown({ source, streaming = false }: Props) {
  const box = useRef<HTMLDivElement>(null),
    shown = useHeld(source, streaming, box);
  const blocks = useMemo(() => split(math(shown)), [shown]);
  const ledgers = useRef<InkLedger[]>([]),
    inking = useLinger(streaming, INK_MS + FLUSH_MS);
  return (
    <div className={s.md} data-live={streaming || undefined} ref={box}>
      {blocks.map((b, i) => {
        let ledger = ledgers.current[i];
        if (!ledger) {
          ledger = new InkLedger();
          ledgers.current[i] = ledger;
        }
        // biome-ignore lint/suspicious/noArrayIndexKey: streaming markdown blocks are append-only and keyed to per-index ink ledgers
        return <Block key={i} source={b} tail={inking && i === blocks.length - 1} ledger={ledger} />;
      })}
    </div>
  );
});
