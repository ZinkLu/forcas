const num = (v) => (v !== null && typeof v === "object" ? v.value : v);
const rgba = (s) =>
  s
    .match(/[\d.]+/g)
    .map(Number)
    .concat(1)
    .slice(0, 4);
const isIcon = (n) => !!n.asset || ["glyph", "chevron", "open", "mark"].includes(n.name);
const weights = { Regular: 400, Medium: 500, Semibold: 600 };

/** What the design sets on a layer of `elyx tree --depth full`.
 *  `tall`, `pitch` and `skip` come from the pair's notes. */
export function wanted(n, { tall, pitch = 0, skip = [] } = {}) {
  const out = {},
    box = n.layout ?? {},
    font = n.text?.font,
    height = n.resolvedSize.height;
  const { borders, cornerRadius, fills } = n.style;
  const fill = fills.findLast((f) => f.visible && f.color),
    line = borders.find((b) => b.visible);
  const kids = n.children.filter((c) => !c.hidden && !c.ignoreStack),
    gap = box.gap ?? box.columnGap;
  if (fill) out[font || isIcon(n) ? "ink" : "fill"] = rgba(fill.color.value);
  if (font) {
    out.size = num(font.size);
    out.weight = weights[font.style];
    out.line = Math.round(num(font.size) * num(font.lineHeight)) + pitch;
  }
  if (cornerRadius) out.radius = Math.min(num(cornerRadius), height / 2);
  if (line) {
    out.strokeWidth = num(line.width);
    out.strokeColor = rgba(line.color.value);
  }
  if (tall || (!font && Number.isFinite(num(n.size.height)))) out.height = height;
  if (box.padding?.left || box.padding?.right) {
    out.left = num(box.padding.left);
    out.right = num(box.padding.right);
  }
  if (kids.length > 1 && gap) out.gap = gap;
  for (const key of skip) delete out[key];
  return out;
}

/** The same facts from the page. Runs in the browser.
 *  A CSS border counts as padding, because it pushes the content in. */
export const read = (selectors) =>
  selectors.map((selector) => {
    const e = document.querySelector(selector);
    if (!e) return null;
    const c = getComputedStyle(e),
      px = (k) => parseFloat(c[k]) || 0,
      height = e.getBoundingClientRect().height;
    const ring = /((?:rgba?|color)\([^)]*\)) (-?[\d.]+)px (-?[\d.]+)px 0px (-?[\d.]+)px inset/;
    const inset = c.boxShadow.match(ring);
    const side = ["Top", "Left", "Bottom", "Right"].find((k) => px(`border${k}Width`));
    let strokeWidth = 0,
      strokeColor = "rgb(0 0 0 / 0)";
    if (inset) [strokeWidth, strokeColor] = [Math.max(...inset.slice(2).map((v) => Math.abs(v))), inset[1]];
    else if (c.outlineStyle !== "none") [strokeWidth, strokeColor] = [px("outlineWidth"), c.outlineColor];
    else if (side) [strokeWidth, strokeColor] = [px(`border${side}Width`), c[`border${side}Color`]];
    const opacity = parseFloat(c.opacity);
    const ink =
      opacity < 1
        ? (() => {
            const ch = c.color.match(/[\d.]+/g).map(Number);
            const alpha = (ch[3] ?? 1) * opacity;
            return `rgba(${ch[0]}, ${ch[1]}, ${ch[2]}, ${alpha})`;
          })()
        : c.color;
    return {
      fill: c.backgroundColor,
      ink,
      size: px("fontSize"),
      weight: +c.fontWeight,
      line: px("lineHeight"),
      radius: Math.min(px("borderTopLeftRadius"), height / 2),
      strokeWidth,
      strokeColor,
      height,
      left: px("borderLeftWidth") + px("paddingLeft"),
      right: px("borderRightWidth") + px("paddingRight"),
      gap: c.columnGap === "normal" ? px("rowGap") : px("columnGap"),
    };
  });

/** Lengths must match to 0.05 px. Colors may differ by one step, since WebKit keeps alpha in 8 bits. */
export function compare(node, seen, notes) {
  return Object.entries(wanted(node, notes)).map(([key, want]) => {
    const got = typeof want === "number" ? seen[key] : rgba(seen[key]);
    const near = (v, i) => Math.abs(v - got[i]) <= (i < 3 ? 1 : 0.006);
    const equal = typeof want === "number" ? Math.abs(got - want) < 0.05 : want.every(near);
    return { key, want: String(want), got: String(got), equal };
  });
}
