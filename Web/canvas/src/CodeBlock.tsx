import { memo, useEffect, useState, useSyncExternalStore } from "react";
import { post, store } from "./bridge";
import s from "./CodeBlock.module.css";
import { script } from "./script";
import { CopyButton, useAsset } from "./ui";

type Part = [text: string, role: string];
declare global {
  interface Window {
    ForcasCode?: { highlight(code: string, lang?: string): Part[] };
  }
}

const hash = (text: string) => {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 0x01000193);
  return `${(h >>> 0).toString(36)}.${text.length}`;
};
/** Swift draws the diagram. Its source stays until the picture is there, and for good when it can't be drawn. */
export function Diagram({ code }: { code: string }) {
  const theme = useSyncExternalStore(store.sub, () => store.get().theme),
    [still, setStill] = useState("");
  useEffect(() => {
    const t = setTimeout(() => setStill(code), 500); // never while it is being written
    return () => clearTimeout(t);
  }, [code]);
  const { at, asset } = useAsset(still === code ? `mermaid:${theme}:${hash(code)}` : undefined, "mermaid", code);
  return (
    <div
      ref={(e) => {
        at.current = e;
      }}
    >
      {asset ? (
        <button
          type="button"
          className={`${s.diagram} chrome`}
          title="Open in Window"
          aria-label="Open diagram in window"
          onClick={() => post({ action: "openDiagram", text: code })}
        >
          <img src={asset.src} width={asset.width} height={asset.height} alt="" draggable={false} />
        </button>
      ) : (
        <CodeBlock code={code} lang="mermaid" />
      )}
    </div>
  );
}

// elyx: blocks/message-cards.elyx#markdownReply
export const CodeBlock = memo(function CodeBlock({ code, lang }: { code: string; lang?: string }) {
  const [ready, setReady] = useState(!!window.ForcasCode);
  useEffect(() => {
    if (!ready) void script("./code.js").then(() => setReady(!!window.ForcasCode));
  }, [ready]);
  const parts = ready && code.length < 100_000 ? window.ForcasCode!.highlight(code, lang) : undefined;
  return (
    <figure className={s.box}>
      <figcaption className="chrome">
        <span>{lang ?? "text"}</span>
        <CopyButton text={code} label="Copy code" />
      </figcaption>
      <pre>
        <code>
          {parts?.map(([text, role], i) =>
            role ? (
              // biome-ignore lint/suspicious/noArrayIndexKey: syntax highlight tokens are immutable positional spans
              <span key={i} data-syntax={role} style={{ color: `var(--elyx-syntax-${role})` }}>
                {text}
              </span>
            ) : (
              text
            ),
          ) ?? code}
        </code>
      </pre>
    </figure>
  );
});
