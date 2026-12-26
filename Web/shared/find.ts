/** Native owns the field. The page keeps text, ranges and selection local. */
export type FindRequest = {
  query: string;
  step: number;
  report(position: number, count: number): void;
};

export function installFind(run: (request: FindRequest) => void) {
  type FindHost = {
    webkit?: { messageHandlers?: { forcasFind?: { postMessage(value: string | number[]): void } } };
    forcasFind?: (query: string, step: number, revision: number) => void;
  };
  const host = window as FindHost;
  const channel = host.webkit?.messageHandlers?.forcasFind;
  host.forcasFind = (query, step, revision) =>
    run({ query, step, report: (position, count) => channel?.postMessage([revision, position, count]) });
  channel?.postMessage("ready");
}

/** Literal Unicode matching keeps offsets in the original UTF-16 text, even for case folds. */
export const literal = (query: string) => new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "giu");

export function advance(index: number, step: number, count: number) {
  return count ? (Math.min(index, count - 1) + step + count) % count : 0;
}
