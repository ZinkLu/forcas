import { advance, type FindRequest, installFind, literal } from "../../shared/find";

// Runs in WebKit's isolated content world, in the chat or the preview's opaque srcdoc.
const chat = window === window.top;
const all = "forcas-match";
const current = "forcas-current";

/** Join adjacent inline text (Markdown emphasis, links, syntax spans), never separate blocks.
 *  Keep live ranges out of the DOM so React, selection, layout and scrollbars stay untouched. */
function ranges(root: Element, query: string) {
  const pattern = literal(query);
  const matches: Range[] = [];
  const nodes: { node: Text; start: number }[] = [];
  let text = "";
  const flush = () => {
    if (!text) return;
    let i = 0;
    for (const hit of text.matchAll(pattern)) {
      const end = hit.index + hit[0].length;
      while (i + 1 < nodes.length && nodes[i + 1]!.start <= hit.index) i++;
      const first = nodes[i]!;
      while (i + 1 < nodes.length && nodes[i + 1]!.start < end) i++;
      const last = nodes[i]!;
      const range = new Range();
      range.setStart(first.node, hit.index - first.start);
      range.setEnd(last.node, end - last.start);
      const cut = chat && first.node.parentElement?.closest("[data-cut]");
      if (cut && range.getBoundingClientRect().top >= cut.getBoundingClientRect().bottom) continue;
      matches.push(range);
    }
    nodes.length = 0;
    text = "";
  };
  const visit = (element: Element) => {
    if (
      element.matches('script, style, template, noscript, textarea, select, [hidden], [aria-hidden="true"], br') ||
      (chat && element.matches(".chrome"))
    )
      return flush();
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility !== "visible" || (!chat && style.opacity === "0")) return flush();
    const boundary = style.display !== "inline" && style.display !== "contents";
    if (boundary) flush();
    const collapsed = element.matches("details:not([open])");
    for (const child of element.childNodes) {
      if (collapsed && !(child instanceof Element && child.localName === "summary")) continue;
      if (child instanceof Text && child.length) {
        nodes.push({ node: child, start: text.length });
        text += child.data;
      } else if (child instanceof Element) visit(child);
    }
    if (boundary) flush();
  };
  visit(root);
  flush();
  return matches;
}

function reveal(range: Range, animate: boolean) {
  if (chat) window.dispatchEvent(new Event("forcas-find"));
  const behavior = animate && !matchMedia("(prefers-reduced-motion: reduce)").matches ? "smooth" : "instant";
  // Position the actual occurrence, including within long paragraphs and horizontally scrolling code.
  for (let box = range.startContainer.parentElement; box; box = box.parentElement) {
    const page = box === document.scrollingElement;
    if (box.scrollHeight <= box.clientHeight && box.scrollWidth <= box.clientWidth) continue;
    const style = getComputedStyle(box);
    const rect = range.getBoundingClientRect();
    const bounds = box.getBoundingClientRect();
    let top = page ? 0 : bounds.top;
    let bottom = top + box.clientHeight;
    if (chat && box.id === "scroll") {
      top += parseFloat(style.getPropertyValue("--canvas-inset-top")) || 0;
      bottom -= parseFloat(style.getPropertyValue("--canvas-inset-bottom")) || 0;
    }
    const left = page ? 0 : bounds.left;
    const scrolls = (overflow: string) => page || /auto|scroll/.test(overflow);
    const y = scrolls(style.overflowY) && (rect.top < top || rect.bottom > bottom);
    const x = scrolls(style.overflowX) && (rect.left < left || rect.right > left + box.clientWidth);
    if (x || y)
      box.scrollBy({
        top: y ? (rect.top + rect.bottom - top - bottom) / 2 : 0,
        left: x ? rect.left - left - 12 : 0,
        behavior,
      });
  }
}

let request: FindRequest | undefined;
let matches: Range[] = [];
let active = 0;
let pending: number | undefined;

function paint(move: boolean) {
  const match = matches[active];
  if (match) {
    const selected = new Highlight(match);
    selected.priority = 1;
    CSS.highlights.set(current, selected);
    if (move) reveal(match, !!request?.step);
  } else CSS.highlights.delete(current);
  request?.report(match ? active + 1 : 0, matches.length);
}

// Batches of older rows, streaming tokens and disclosures can all change the visible text.
function rebuild(root: Element, fresh: boolean, step = 0) {
  if (!request) return;
  const previous = matches[active];
  matches = ranges(root, request.query);
  const same =
    previous && !fresh
      ? matches.findIndex((r) => r.startContainer === previous.startContainer && r.startOffset === previous.startOffset)
      : -1;
  active = advance(fresh ? 0 : same >= 0 ? same : active, step, matches.length);
  // Early WebKit versions only accept ranges in the constructor. Avoid spreading large sets
  // into the argument list when the incremental API is available.
  if (typeof Highlight.prototype.add === "function") {
    const marks = new Highlight();
    for (const range of matches) marks.add(range);
    CSS.highlights.set(all, marks);
  } else CSS.highlights.set(all, new Highlight(...matches));
  paint(fresh || !previous || step !== 0);
}

const observer = new MutationObserver(() => {
  pending ??= window.setTimeout(() => {
    pending = undefined;
    if (request) rebuild(root(), false);
  }, 100);
});
const root = () => (chat ? document.getElementById("stream")! : document.body);

if (chat || (window.parent === window.top && location.href === "about:srcdoc")) {
  installFind((next) => {
    const fresh = request?.query !== next.query;
    request = next;
    if (fresh || pending !== undefined) {
      clearTimeout(pending);
      pending = undefined;
      observer.disconnect();
      if (!next.query) {
        matches = [];
        CSS.highlights.delete(all);
        CSS.highlights.delete(current);
        request = undefined;
        return;
      }
      const content = root();
      observer.observe(content, {
        subtree: true,
        childList: true,
        characterData: true,
        attributeFilter: ["hidden", "open", "aria-hidden", "data-cut", "class", "style"],
      });
      rebuild(content, fresh, next.step);
    } else {
      active = advance(active, next.step, matches.length);
      paint(true);
    }
  });
}
