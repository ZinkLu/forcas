import { EditorSelection, StateEffect } from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, ViewPlugin, type ViewUpdate } from "@codemirror/view";
import { advance, type FindRequest, installFind, literal } from "../../shared/find";

const search = StateEffect.define<FindRequest>();
const match = Decoration.mark({ class: "cm-findMatch" });
const current = Decoration.mark({ class: "cm-findCurrent" });

/** Count across the entire document, but only decorate the ranges CodeMirror is drawing. */
export const findPlugin = ViewPlugin.fromClass(
  class {
    decorations = Decoration.none;
    request?: FindRequest;
    offsets: number[] = [];
    index = 0;

    update(update: ViewUpdate) {
      const command = update.transactions.flatMap((tr) => tr.effects).find((effect) => effect.is(search))?.value;
      const fresh = command && this.request?.query !== command.query;
      if (command) this.request = command;
      if (!this.request) return;
      const { query, report } = this.request;
      if (!query) {
        this.request = undefined;
        this.offsets = [];
        this.decorations = Decoration.none;
        return;
      }
      if (fresh || update.docChanged) {
        // CodeMirror positions count a line break as one unit even in CRLF files.
        this.offsets = Array.from(update.state.doc.toString().matchAll(literal(query)), (m) => m.index);
      }
      if (command || update.docChanged) {
        this.index = advance(fresh ? 0 : this.index, command?.step ?? 0, this.offsets.length);
        report(this.offsets.length ? this.index + 1 : 0, this.offsets.length);
      }
      if (command || update.docChanged || update.viewportChanged)
        this.decorations = this.draw(update.view, query.length);
    }

    draw(view: EditorView, length: number): DecorationSet {
      const marks = [];
      for (const { from, to } of view.visibleRanges) {
        let i = 0;
        let end = this.offsets.length;
        while (i < end) {
          const mid = (i + end) >>> 1;
          if (this.offsets[mid]! + length <= from) i = mid + 1;
          else end = mid;
        }
        for (; i < this.offsets.length && this.offsets[i]! < to; i++) {
          const at = this.offsets[i]!;
          marks.push((i === this.index ? current : match).range(at, at + length));
        }
      }
      return Decoration.set(marks);
    }
  },
  { decorations: (plugin) => plugin.decorations },
);

export function bindFind(view: EditorView) {
  installFind((request) => {
    view.dispatch({ effects: search.of(request) });
    const plugin = view.plugin(findPlugin);
    const at = plugin?.offsets[plugin.index];
    if (at === undefined) return;
    // Reveal without selecting or stealing the native field's keyboard or changing edit history.
    const range = EditorSelection.range(at, at + request.query.length);
    view.dispatch({ effects: EditorView.scrollIntoView(range, { y: "center" }) });
  });
}
