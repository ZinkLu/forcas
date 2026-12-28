import type { ReactNode } from "react";
import { post } from "./bridge";
import { jumpToItemInStream } from "./itemJump";
import s from "./Markdown.module.css";

const web = /^(https?:\/\/[^/]|mailto:.)/i;
/** Orca's item link target (`bot-item-references.ts` in Orca): `item:` plus 1–10 digits and no leading zero. */
const itemTarget = /^item:([1-9]\d{0,9})$/;
const botMention = /^bot:([A-Za-z0-9_-]{1,128})$/;
const botChatMention = /^bot-chat:([A-Za-z0-9_-]{1,128})\/([A-Za-z0-9_-]{1,128})$/;
/** Schemes that jump inside Orca or Forcas, never paths on a disk (`item:3` would otherwise pass `:\d+`). */
const appScheme = /^(?:item|bot|bot-chat|conversation|orca|orca-mention|orca-paste|orca-image):/i;

/** The Bot item number an `item:<n>` link target names, or null (`item:0`, `item:01`, `item://3` are not links). */
const itemNumber = (url: string): number | null => {
  const match = itemTarget.exec(url.trim());
  const digits = match?.[1];
  return digits ? Number(digits) : null;
};

/** `Sources/A.swift:12`, `/srv/a.md`, `C:\\a.md` or `file:///srv/a.md`. Swift decides again, and the host has the last word. */
export const isPath = (url: string) =>
  /^file:\/\/[^/]*\/./i.test(url) ||
  /^[a-z]:([\\/]|%5C)/i.test(url) ||
  (!!url && !appScheme.test(url) && !/^(#|\/\/|\\\\)/.test(url) && !/^[^/]*:(?![\d:]+(#|$))/.test(url));

function plainWords(children: ReactNode): string | null {
  if (typeof children === "string") return children;
  if (Array.isArray(children) && children.every((c) => typeof c === "string")) return children.join("");
  return null;
}

function ActionLink({ title, onOpen, children }: { title: string; onOpen: () => void; children?: ReactNode }) {
  return (
    <a
      role="link"
      tabIndex={0}
      title={title}
      // biome-ignore lint/a11y/useValidAnchor: intentionally omits href so custom schemes and local paths never expose WebKit file URLs
      onClick={(e) => {
        e.preventDefault();
        e.stopPropagation();
        onOpen();
      }}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          e.stopPropagation();
          onOpen();
        }
      }}
    >
      {children}
    </a>
  );
}

function MentionChip({ title, onOpen, children }: { title?: string; onOpen?: () => void; children?: ReactNode }) {
  if (!onOpen)
    return (
      <span className={s.mention} title={title}>
        {children}
      </span>
    );
  return (
    // biome-ignore lint/a11y/useSemanticElements: styled mention chip omits href to keep host-routed bot/chat links out of WebKit URL resolution
    <span
      role="link"
      tabIndex={0}
      title={title}
      className={`${s.mention} ${s.mentionLink}`}
      onClick={(e) => {
        e.preventDefault();
        e.stopPropagation();
        onOpen();
      }}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          e.stopPropagation();
          onOpen();
        }
      }}
    >
      {children}
    </span>
  );
}

/** What leads nowhere is not drawn as a link. */
export function Link({ url, children }: { url: string; children?: ReactNode }) {
  const open = () => post({ action: "openLink", url });
  const trimmedUrl = url.trim();

  // `[Title](item:123)`: jumps to the item's Needs You bubble in this stream first. Only when the stream
  // has no bubble for that number does it ask Swift to open the Items drawer. Other `item:` stays text.
  if (/^item:/i.test(trimmedUrl)) {
    const number = itemNumber(trimmedUrl);
    if (number === null) return <>{children}</>;
    const jump = () => {
      if (!jumpToItemInStream(number)) open();
    };
    return (
      <ActionLink title={`Go to item #${number}`} onOpen={jump}>
        {children}
      </ActionLink>
    );
  }
  // Slack mention tokens render as plain mention chips, as in Orca.
  if (trimmedUrl.toLowerCase() === "orca-mention:") return <MentionChip>{children}</MentionChip>;
  // `[Bot: Name](bot-chat:<botId>/<chatId>)`: an accent mention chip that opens that chat of the Bot.
  const chatPick = botChatMention.exec(trimmedUrl);
  if (chatPick) {
    const name = plainWords(children);
    const chatId = chatPick[2] ?? "";
    const label =
      name !== null ? `@${name.startsWith("Bot: ") ? name.slice(5) : name} › chat ${chatId.slice(0, 6)}` : children;
    return (
      <MentionChip title="Open chat" onOpen={open}>
        {label}
      </MentionChip>
    );
  }
  // `[Bot: Name](bot:<botId>)`: a mention chip that opens the Bot on this host.
  const botPick = botMention.exec(trimmedUrl);
  if (botPick) {
    const name = plainWords(children);
    const label = name !== null ? `@${name.startsWith("Bot: ") ? name.slice(5) : name}` : children;
    return (
      <MentionChip title="Open bot" onOpen={open}>
        {label}
      </MentionChip>
    );
  }
  // Bot tokens bound to another paired host stay quiet chips; Forcas cannot open them on this host.
  if (/^bot:/i.test(trimmedUrl)) return <MentionChip>{children}</MentionChip>;

  if (web.test(url))
    return (
      <a
        href={url}
        title={url}
        onClick={(e) => {
          e.preventDefault();
          if (e.isTrusted) open();
        }}
      >
        {children}
      </a>
    );
  if (/^(?:conversation|orca):/i.test(trimmedUrl)) {
    return (
      <ActionLink title={decoded(trimmedUrl)} onOpen={open}>
        {children}
      </ActionLink>
    );
  }
  if (!isPath(url)) return <>{children}</>;
  // Without `href`, which WebKit would complete with the place of this page inside the app.
  return (
    <a
      role="link"
      tabIndex={0}
      title={decoded(url)}
      // biome-ignore lint/a11y/useValidAnchor: intentionally omits href so WebKit never resolves workspace file links against the app bundle URL
      onClick={open}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          open();
        }
      }}
    >
      {children}
    </a>
  );
}
const decoded = (url: string) => {
  try {
    return decodeURI(url);
  } catch {
    return url;
  }
};

/** Where a web address in plain text ends: before a space, a quote or Chinese punctuation. */
const address =
  /https?:\/\/[^\s<>"'`\u3000-\u303f\uff00-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65\u2018-\u201d\u2026]+/gi;
/** The mark that ends a sentence, and a bracket that was opened before the address, do not belong to it. */
function trimmed(url: string) {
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
    out.push(
      text.slice(at, m.index),
      <Link key={m.index} url={url}>
        {url}
      </Link>,
    );
    at = m.index + url.length;
  }
  return (
    <>
      {out}
      {text.slice(at)}
    </>
  );
}

type Node = { type: string; url?: string; value?: string; children?: Node[] };
/** `https://a.com，然后`: GFM ends an address only at a space, so the Chinese words after it became a part of it. */
export const addresses = () => (tree: Node) => {
  const walk = (n: Node) => {
    if (n.type === "link" || n.type === "linkReference") return;
    if (n.children)
      n.children = n.children.flatMap((c) => {
        // GFM does not autolink a bracketed IPv6 address.
        if (c.type === "text" && c.value?.includes("[::1]")) {
          const nodes: Node[] = [];
          let at = 0;
          for (const match of c.value.matchAll(address)) {
            const url = trimmed(match[0]);
            if (!/^https?:\/\/\[::1\]:\d+/i.test(url)) continue;
            nodes.push(
              { type: "text", value: c.value.slice(at, match.index) },
              { type: "link", url, children: [{ type: "text", value: url }] },
            );
            at = match.index + url.length;
          }
          return [...nodes, { type: "text", value: c.value.slice(at) }];
        }
        const words = c.type === "link" && c.children?.length === 1 ? c.children[0]!.value : undefined;
        if (words && words === c.url && /^https?:/i.test(words)) {
          const url = trimmed(words.match(address)?.[0] ?? words);
          if (url.length === words.length) return [c];
          return [
            { ...c, url, children: [{ type: "text", value: url }] },
            { type: "text", value: words.slice(url.length) },
          ];
        }
        walk(c);
        return [c];
      });
  };
  walk(tree);
};
