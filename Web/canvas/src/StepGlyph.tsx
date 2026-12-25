import { Children, memo, type ReactElement } from "react";
import { eventPaths } from "./eventPaths";
import { glyphs } from "./glyphs";
import s from "./StepGlyph.module.css";
import { icon, type Step } from "./steps";
import type { Card } from "./types";

const paths = { ...glyphs, ...eventPaths };
export type EventIcon = keyof typeof paths;

// Stable semantic identifiers from Swift `ChatCardRegistry`; display titles never drive icons.
const cardIcons = new Map<string, EventIcon>([
  ["memoryUpdated", "brain-circuit"],
  ["tidyUp", "memory-stick"],
  ["connectorOffer", "cable"],
  ["googleSetup", "key-round"],
  ["composioSetup", "link"],
  ["toolAdded", "wrench"],
  ["webhook", "webhook"],
  ["importPlan", "import"],
  ["importDone", "circle-check"],
  ["botRequest", "message-circle-question"],
  ["sentSessionRequest", "send"],
  ["createOffer", "user-plus"],
  ["agent-start", "user-round"],
  ["agent-handoff", "arrow-right-left"],
  ["subagent", "bot"],
  ["subagent-group", "users-round"],
  ["automationResult", "file-check"],
  ["wait-ended", "alarm-clock-check"],
  ["automation-run-not-started", "clock-alert"],
  ["bot-item-note", "notebook-pen"],
  ["tasks", "list-todo"],
  ["threadGoal", "flag"],
  ["botContext", "layers"],
  ["tookOver", "repo"],
  ["background-task", "square-terminal"],
  ["pullRequest", "git-pull-request"],
  ["mail", "mail"],
]);

export function cardIcon(card: Card): EventIcon {
  const name = card.name;
  if (name === "automation-saved" || name === "automationRun") {
    return card.state?.mark === "working" ? "clock" : "calendar-clock";
  }
  if (name) {
    const mapped = cardIcons.get(name);
    if (mapped) return mapped;
  }
  return card.icon === "sparkles" ? "brain-circuit" : card.icon;
}

// Named motion, delay in ms, then zero-based SVG children that move together.
// Unlisted shapes stay anchored. The same paths render at rest and during work.
type Part = [string | undefined, number, ...number[]];
const motion: Partial<Record<EventIcon, Part[]>> = {
  sparkles: [
    [s.star, 0, 0],
    [s.pop, 140, 1, 2],
    [s.hop, 290, 3],
  ],
  "file-text": [
    [s.corner, 0, 1],
    [s.scan, 60, 2],
    [s.scan, 190, 3],
    [s.scan, 320, 4],
  ],
  search: [
    [s.probe, 0, 0],
    [s.focus, 0, 1],
  ],
  "file-image": [
    [s.pop, 0, 2],
    [s.seat, 150, 3],
  ],
  "book-marked": [
    [s.down, 0, 0],
    [s.seat, 175, 1],
  ],
  "database-zap": [
    [s.scan, 0, 4],
    [s.pop, 160, 3],
  ],
  timer: [
    [s.down, 0, 0],
    [s.hand, 145, 1],
  ],
  "calendar-days": [
    [s.pop, 0, 4, 7],
    [s.pop, 115, 5, 8],
    [s.pop, 230, 6, 9],
  ],
  compass: [
    [s.turn, 0, 0],
    [s.ripple, 170, 1],
  ],
  download: [
    [s.down, 0, 1, 2],
    [s.squeeze, 180, 0],
  ],
  "pen-line": [
    [s.pen, 0, 1],
    [s.ink, 160, 0],
  ],
  terminal: [
    [s.push, 0, 1],
    [s.tap, 180, 0],
  ],
  "port-globe": [
    [s.meridian, 0, 1],
    [s.ripple, 170, 0],
    [s.scan, 90, 2],
  ],
  plug: [
    [s.pin, 0, 3],
    [s.pin, 90, 1],
    [s.seat, 210, 0, 2],
  ],
  network: [
    [s.pop, 0, 2],
    [s.scan, 100, 3, 4],
    [s.hop, 220, 1],
    [s.hop, 350, 0],
  ],
  "list-checks": [
    [s.tick, 0, 4],
    [s.line, 95, 0],
    [s.line, 190, 1],
    [s.tick, 280, 3],
    [s.line, 375, 2],
  ],
  "message-square-text": [
    [s.line, 0, 3],
    [s.line, 145, 1],
    [s.line, 290, 2],
  ],
  "fold-vertical": [
    [s.down, 0, 2, 4],
    [s.up, 0, 1, 3],
    [s.squeeze, 190, 0, 5, 6, 7],
  ],
  "brain-circuit": [
    [s.scan, 0, 7, 8],
    [s.pop, 120, 10, 12],
    [s.pop, 250, 9],
    [s.pop, 380, 11],
  ],
  "memory-stick": [
    [s.pin, 0, 4],
    [s.pin, 105, 6],
    [s.pin, 210, 5],
    [s.scan, 320, 7],
  ],
  cable: [
    [s.down, 0, 3, 4],
    [s.up, 180, 0, 2],
  ],
  "key-round": [[s.turn, 0, 0, 1]],
  link: [
    [s.push, 0, 1],
    [s.pull, 0, 0],
  ],
  wrench: [[s.turn, 0, 0]],
  webhook: [
    [s.hop, 0, 2],
    [s.hop, 140, 0],
    [s.hop, 280, 1],
  ],
  import: [
    [s.down, 0, 0, 1],
    [s.seat, 200, 2],
  ],
  "circle-check": [
    [s.tick, 0, 1],
    [s.ripple, 180, 0],
  ],
  "message-circle-question": [
    [s.turn, 0, 1],
    [s.hop, 160, 2],
  ],
  send: [[s.launch, 0, 0, 1]],
  "user-plus": [
    [s.hop, 0, 1],
    [s.pop, 180, 2, 3],
  ],
  "user-round": [
    [s.hop, 0, 0],
    [s.seat, 180, 1],
  ],
  "arrow-right-left": [
    [s.push, 0, 0, 1],
    [s.pull, 140, 2, 3],
  ],
  bot: [
    [s.turn, 0, 0],
    [s.tap, 160, 5],
    [s.tap, 240, 4],
  ],
  "users-round": [
    [s.hop, 0, 1],
    [s.hop, 180, 2],
  ],
  clock: [[s.hand, 0, 1]],
  "calendar-clock": [
    [s.pin, 0, 2, 1],
    [s.pop, 160, 4, 5],
  ],
  "file-check": [
    [s.corner, 0, 1],
    [s.tick, 180, 2],
  ],
  "alarm-clock-check": [
    [s.turn, 0, 1, 2],
    [s.tick, 170, 5],
  ],
  "clock-alert": [
    [s.turn, 0, 0],
    [s.hop, 190, 2, 3],
  ],
  "notebook-pen": [[s.pen, 0, 5]],
  "list-todo": [
    [s.pop, 0, 0],
    [s.tick, 210, 1],
    [s.line, 325, 4],
  ],
  flag: [[s.wave, 0, 0]],
  layers: [
    [s.up, 0, 0],
    [s.up, 125, 1],
    [s.up, 250, 2],
  ],
  repo: [
    [s.pop, 0, 2],
    [s.pop, 190, 3],
  ],
  "square-terminal": [
    [s.push, 0, 0],
    [s.tap, 140, 1],
  ],
  "git-pull-request": [
    [s.hop, 0, 0],
    [s.scan, 100, 2],
    [s.pop, 250, 1],
  ],
  mail: [[s.flap, 0, 1]],
  "mail-open": [
    [s.flap, 0, 1],
    [s.seat, 190, 0],
  ],
  "send-horizontal": [[s.push, 0, 0, 1]],
  "bot-message-square": [
    [s.hop, 0, 0],
    [s.tap, 190, 3, 4],
  ],
  "clipboard-list": [
    [s.hop, 0, 0],
    [s.line, 110, 2],
    [s.line, 240, 3],
  ],
  "clipboard-check": [
    [s.down, 0, 0],
    [s.tick, 155, 2],
  ],
  "shield-check": [
    [s.seat, 0, 0],
    [s.tick, 140, 1],
  ],
  "external-open": [[s.launch, 0, 0, 1]],
  "circle-help": [
    [s.hop, 0, 1],
    [s.pop, 170, 2],
  ],
  radio: [
    [s.pop, 0, 2],
    [s.ripple, 140, 1, 3],
    [s.ripple, 280, 0, 4],
  ],
  activity: [[s.squeeze, 0, 0]],
};

const watcher = new IntersectionObserver((seen) => {
  for (const e of seen) e.target.toggleAttribute("data-away", !e.isIntersecting);
});
function watch(e: SVGSVGElement | null) {
  if (!e) return;
  watcher.observe(e);
  return () => watcher.unobserve(e);
}

function animated(name: EventIcon) {
  const pieces = Children.toArray((paths[name] as ReactElement<{ children: ReactElement[] }>).props.children);
  const parts: Part[] = motion[name] ?? [[s.pop, 0, ...pieces.keys()]];
  return (
    <>
      {pieces.filter((_, i) => !parts.some((part) => part.includes(i, 2)))}
      {parts.map(([className, delay, ...indices], i) => (
        // biome-ignore lint/suspicious/noArrayIndexKey: static SVG glyph animation groups are fixed per icon
        <g key={i} className={className} style={{ animationDelay: `${delay}ms` }}>
          {indices.map((index) => pieces[index])}
        </g>
      ))}
    </>
  );
}

export const EventGlyph = memo(function EventGlyph({
  name,
  running = false,
  tone,
}: {
  name: EventIcon;
  running?: boolean;
  tone?: string;
}) {
  return (
    <svg
      ref={running ? watch : undefined}
      className={running ? `g ${s.live}` : "g"}
      aria-hidden
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.85"
      strokeLinecap="round"
      strokeLinejoin="round"
      style={tone ? { color: `var(--elyx-${tone})` } : undefined}
    >
      {running ? animated(name) : paths[name]}
    </svg>
  );
});

// ActivityStep retains the tool name only for MCP. Other targets can be arbitrary user text.
const tools = new Map<string, EventIcon>([
  ["memory", "database-zap"],
  ["remember", "database-zap"],
  ["save_memory", "database-zap"],
  ["recall", "book-marked"],
  ["recall_memory", "book-marked"],
  ["search_memory", "book-marked"],
  ["wait", "timer"],
  ["wait_agent", "timer"],
  ["sleep", "timer"],
  ["schedule", "calendar-days"],
  ["schedule_task", "calendar-days"],
  ["browser", "compass"],
  ["fetch", "download"],
]);

export const StepGlyph = memo(function StepGlyph({ step, leaving }: { step: Step; leaving?: boolean }) {
  const { kind, target, state } = step;
  let name: EventIcon = icon[kind];
  if (kind === "mcp" && target) name = tools.get(target.toLowerCase().replace(/^functions\./, "")) ?? name;
  if (kind === "read" && (step.images?.length || /\.(png|jpe?g|gif|webp|heic|avif|bmp|tiff?)$/i.test(target ?? ""))) {
    name = "file-image";
  }
  return (
    <EventGlyph
      name={name}
      running={!leaving && state === "running"}
      tone={state === "failed" ? "accent-error" : undefined}
    />
  );
});
