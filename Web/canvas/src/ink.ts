/** Swift sends text about every 60 ms. Each part fades in over 180 ms, and the parts of one flush start
 *  spread over the 60 ms until the next one, so the edge moves evenly and never types letter by letter. */
export const INK_MS = 180,
  FLUSH_MS = 60;
export type Chunk = { from: number; to: number; born: number };

export class InkLedger {
  private text = "";
  private chunks: Chunk[] = [];
  latest = 0;

  /** `visible` is the rendered text of the last block, not its Markdown source. */
  update(visible: string, now = performance.now()): Chunk[] {
    const kept = this.chunks.filter((c) => now - c.born < INK_MS);
    const from = this.text.length,
      count = visible.length - from;
    if (!visible.startsWith(this.text)) {
      this.chunks = kept.filter((c) => c.to <= visible.length); // the text was rewritten: show it at once
    } else {
      const parts = Math.min(6, Math.ceil(count / 8));
      const at = (i: number) => from + Math.round((count * i) / parts);
      const fresh = Array.from({ length: parts }, (_, i) => ({
        from: at(i),
        to: at(i + 1),
        born: now + (FLUSH_MS * i) / parts,
      }));
      this.chunks = [...kept, ...fresh];
    }
    this.latest = this.chunks.at(-1)?.born ?? this.latest;
    this.text = visible;
    return this.chunks;
  }
}
