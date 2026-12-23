import { memo, useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import { post, store } from "./bridge";
import { Glyph } from "./glyph";
import type { AssetKind, Badge, Choice } from "./types";
import s from "./ui.module.css";

/** A pill. The main one is dark and always stands last on the right, except in Permission cards. */
export const Button = ({ label, primary, disabled, small, submit, onClick }: {
  label: string; primary?: boolean; disabled?: boolean; small?: boolean; submit?: boolean; onClick?: () => void;
}) => (
  <button
    type={submit ? "submit" : "button"} className={`${s.button} chrome`} disabled={disabled} onClick={onClick}
    data-primary={primary || undefined} data-small={small || undefined}
  >
    {label}
  </button>
);
export const Buttons = ({ choices, small, onChoose }: {
  choices: Choice[]; small?: boolean; onChoose: (id: string) => void;
}) => (
  <div className={s.buttons}>
    {choices.map(c => <Button key={c.id} {...c} small={small} onClick={() => onChoose(c.id)} />)}
  </div>
);
export const OpenInOrca = ({ itemId, small }: { itemId: string; small?: boolean }) => (
  <Button label="Open in Orca" small={small} onClick={() => post({ action: "openOrca", itemId })} />
);
export const IconButton = ({ icon, label, onClick }: {
  icon: Parameters<typeof Glyph>[0]["name"]; label: string; onClick: () => void;
}) => (
  <button type="button" className={`${s.icon} chrome`} title={label} aria-label={label} onClick={onClick}>
    <Glyph name={icon} />
  </button>
);
/** Says for a moment that it worked. */
export function CopyButton({ text, label = "Copy" }: { text: string; label?: string }) {
  const [done, setDone] = useState(false);
  useEffect(() => {
    if (!done) return;
    const t = setTimeout(() => setDone(false), 1000);
    return () => clearTimeout(t);
  }, [done]);
  return (
    <IconButton
      icon={done ? "check" : "copy"} label={label}
      onClick={() => { post({ action: "copy", text }); setDone(true); }}
    />
  );
}

export const Ring = () => <i className={s.ring} aria-hidden />;
export const Dot = ({ mark }: { mark: Badge["mark"] }) =>
  mark === "working" ? <Ring /> : <i className={s.dot} data-mark={mark} aria-hidden />;
export const Status = ({ badge, plain }: { badge: Badge; plain?: boolean }) => (
  <span className={s.status} data-mark={badge.mark} data-plain={plain || undefined}>
    {(badge.mark === "working" || badge.mark === "needsYou") && <Dot mark={badge.mark} />}{badge.label}
  </span>
);

const near = { rootMargin: "400px" };
/** Asks Swift for a picture once its place comes near the screen. Undefined: on its way. Null: not readable. */
export function useAsset(key: string | undefined, kind: AssetKind, text?: string) {
  const at = useRef<HTMLElement>(null);
  const asset = useSyncExternalStore(store.sub, () => (key === undefined ? null : store.asset(key)));
  useEffect(() => {
    if (!key || asset !== undefined || !at.current) return;
    const seen = new IntersectionObserver(([e]) => {
      if (!e?.isIntersecting) return;
      seen.disconnect();
      store.want(key, kind, text);
    }, near);
    seen.observe(at.current);
    return () => seen.disconnect();
  }, [key, kind, text, asset]);
  return { at, asset };
}

/** The Agent's own mark in one color. `bot` until Swift has sent it. */
export const Avatar = memo(function Avatar({ agent, bare }: { agent?: string; bare?: boolean }) {
  const { at, asset } = useAsset(agent && `agent:${agent}`, "icon", agent);
  const mask = asset ? `url("${asset.src}") center / contain no-repeat` : undefined;
  return (
    <span ref={at} className={`${s.avatar} chrome`} data-bare={bare || undefined} aria-hidden>
      {mask ? <i style={{ mask }} /> : <Glyph name="bot" tone="ink-agent-icon" />}
    </span>
  );
});

/** Title, one line below it, and what can be done. */
export const Banner = ({ tone, title, detail, children, icon }: {
  icon?: ReactNode; tone: "needs" | "error"; title: string; detail?: string; children?: ReactNode;
}) => (
  <div className={s.banner} data-tone={tone}>
    {icon ?? <Dot mark={tone === "error" ? "failed" : "needsYou"} />}
    <div><b>{title}</b>{detail && <small>{detail}</small>}</div>
    {children}
  </div>
);
