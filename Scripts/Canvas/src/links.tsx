import type { ReactNode } from "react";
import { post } from "./bridge";

const web = /^(https?:\/\/[^/]|mailto:.)/i;
/** `Sources/A.swift:12`, `/srv/a.md`, `C:\\a.md` or `file:///srv/a.md`. Swift decides again, and the host has the last word. */
export const isPath = (url: string) =>
  /^file:\/\/[^/]*\/./i.test(url) || /^[a-z]:([\\/]|%5C)/i.test(url)
  || (!!url && !/^(#|\/\/|\\\\)/.test(url) && !/^[^/]*:(?![\d:]+(#|$))/.test(url));

/** What leads nowhere is not drawn as a link. */
export function Link({ url, children }: { url: string; children?: ReactNode }) {
  const open = () => post({ action: "openLink", url });
  if (web.test(url)) return <a href={url} title={url} onClick={e => { e.preventDefault(); open(); }}>{children}</a>;
  if (!isPath(url)) return <>{children}</>;
  // Without `href`, which WebKit would complete with the place of this page inside the app.
  return (
    <a
      role="link" tabIndex={0} title={decoded(url)} onClick={open}
      onKeyDown={e => { if (e.key === "Enter") { e.preventDefault(); open(); } }}
    >{children}</a>
  );
}
const decoded = (url: string) => { try { return decodeURI(url); } catch { return url; } };

/** Where a web address in plain text ends: before a space, a quote or Chinese punctuation. */
const address = /https?:\/\/[^\s<>"'`\u3000-\u303f\uff00-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65\u2018-\u201d\u2026]+/gi;
/** The mark that ends a sentence, and a bracket that was opened before the address, do not belong to it. */
export function trimmed(url: string) {
  for (;;) {
    const end = url.at(-1)!;
    const open = end === ")" ? "(" : end === "]" ? "[" : "";
    if (/[.,;:!?*_~]/.test(end) || (open && url.split(end).length > url.split(open).length)) url = url.slice(0, -1);
    else return url;
  }
}
/** Text that is not Markdown, with its web addresses as links. */
export function Linked({ text }: { text: string }) {
  const out: ReactNode[] = [];
  let at = 0;
  for (const m of text.matchAll(address)) {
    const url = trimmed(m[0]);
    if (!/^https?:\/\/./i.test(url)) continue;
    out.push(text.slice(at, m.index), <Link key={m.index} url={url}>{url}</Link>);
    at = m.index + url.length;
  }
  return <>{out}{text.slice(at)}</>;
}

type Node = { type: string; url?: string; value?: string; children?: Node[] };
/** `https://a.com，然后`: GFM ends an address only at a space, so the Chinese words after it became a part of it. */
export const addresses = () => (tree: Node) => {
  const walk = (n: Node) => {
    if (n.children) n.children = n.children.flatMap(c => {
      const words = c.type === "link" && c.children?.length === 1 ? c.children[0]!.value : undefined;
      if (words && words === c.url && /^https?:/i.test(words)) {
        const url = trimmed(words.match(address)?.[0] ?? words);
        if (url.length === words.length) return [c];
        return [{ ...c, url, children: [{ type: "text", value: url }] }, { type: "text", value: words.slice(url.length) }];
      }
      walk(c);
      return [c];
    });
  };
  walk(tree);
};
