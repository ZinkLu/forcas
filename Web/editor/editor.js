import { Compartment, EditorState, RangeSet, StateEffect, StateField } from "@codemirror/state";
import {
  EditorView,
  GutterMarker,
  gutter,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { StreamLanguage, HighlightStyle, syntaxHighlighting, indentOnInput } from "@codemirror/language";
import { c, cpp, csharp, java, kotlin, objectiveC, objectiveCpp } from "@codemirror/legacy-modes/mode/clike";
import { diff } from "@codemirror/legacy-modes/mode/diff";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { go } from "@codemirror/legacy-modes/mode/go";
import { standardSQL } from "@codemirror/legacy-modes/mode/sql";
import { toml } from "@codemirror/legacy-modes/mode/toml";
import { xml } from "@codemirror/legacy-modes/mode/xml";
import { yaml } from "@codemirror/legacy-modes/mode/yaml";
import { javascript } from "@codemirror/lang-javascript";
import { python } from "@codemirror/lang-python";
import { rust } from "@codemirror/lang-rust";
import { markdown, markdownLanguage } from "@codemirror/lang-markdown";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { json } from "@codemirror/lang-json";
import { tags as t } from "@lezer/highlight";

// The stream mode only recognizes Swift's built-in types and reports every
// declaration as "def". Refine identifiers without touching strings or comments.
const swiftMode = StreamLanguage.define({
  ...swift,
  token(stream, state) {
    const token = swift.token(stream, state);
    if (token === "variable" || token === "def" || token === "property") {
      if (/^\.?[A-Z]/.test(stream.current())) return "typeName";
      if (stream.match(/^\s*\(/, false)) return "variableName.function";
    }
    return token;
  },
});

// Use the same offline parsers for files and fenced Markdown code blocks.
const languages = new Map();
function register(names, support) {
  for (const name of names.split(" ")) languages.set(name, support);
}
register("swift", swiftMode);
register("js javascript mjs cjs", javascript());
register("ts typescript mts cts", javascript({ typescript: true }));
register("jsx", javascript({ jsx: true }));
register("tsx", javascript({ typescript: true, jsx: true }));
register("json jsonl ndjson geojson", json());
register("py pyi pyw python", python());
register("rs rust", rust());
register("html htm", html());
register("css", css());
register("go golang", StreamLanguage.define(go));
register("yaml yml", StreamLanguage.define({ ...yaml, tokenTable: { atom: t.propertyName } }));
register("toml", StreamLanguage.define(toml));
register("sh shell bash zsh command .bashrc .zshrc .zprofile .bash_profile .profile", StreamLanguage.define(shell));
register("sql", StreamLanguage.define(standardSQL));
register("c h", StreamLanguage.define(c));
register("cpp c++ cc cxx hpp hh hxx", StreamLanguage.define(cpp));
register("m objc", StreamLanguage.define(objectiveC));
register("mm", StreamLanguage.define(objectiveCpp));
register("java", StreamLanguage.define(java));
register("kt kts kotlin", StreamLanguage.define(kotlin));
register("cs csharp", StreamLanguage.define(csharp));
register("xml plist svg xhtml xsl xsd storyboard xib entitlements", StreamLanguage.define(xml));
register("diff patch", StreamLanguage.define(diff));
register(
  "md markdown mdown",
  markdown({
    base: markdownLanguage,
    codeLanguages(name) {
      const mode = languages.get(name.toLowerCase());
      return mode?.language ?? mode;
    },
  }),
);

// Named after `syntax.` in design/elyx. Web/canvas/code/index.ts gives chat the same table.
const palette = HighlightStyle.define([
  { tag: [t.comment, t.meta, t.quote], color: "var(--comment)" },
  { tag: [t.keyword, t.macroName, t.deleted], color: "var(--keyword)" },
  { tag: [t.string, t.regexp, t.special(t.string), t.monospace], color: "var(--string)" },
  { tag: [t.number, t.bool, t.null, t.atom, t.color, t.escape], color: "var(--number)" },
  {
    tag: [t.function(t.variableName), t.function(t.propertyName), t.function(t.definition(t.variableName))],
    color: "var(--function)",
  },
  { tag: [t.typeName, t.className, t.namespace, t.standard(t.variableName)], color: "var(--type-name)" },
  { tag: t.definition(t.variableName), color: "var(--definition)" },
  { tag: [t.propertyName, t.attributeName], color: "var(--property)" },
  { tag: t.tagName, color: "var(--tag)" },
  { tag: t.heading, color: "var(--property)", fontWeight: "600" },
  { tag: t.strong, fontWeight: "600" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: [t.link, t.url], color: "var(--string)", textDecoration: "underline" },
  { tag: t.inserted, color: "var(--added)" },
]);
class Stripe extends GutterMarker {
  constructor(status) {
    super();
    this.elementClass = status === "A" ? "added" : "modified";
  }
}
const replaceStripes = StateEffect.define();
function changedLines(markers) {
  const build = (state, lines) =>
    RangeSet.of(
      lines
        .filter(([line]) => line > 0 && line <= state.doc.lines)
        .map(([line, status]) => new Stripe(status).range(state.doc.line(line).from)),
      true,
    );
  const field = StateField.define({
    create: (state) => build(state, markers),
    update(value, tr) {
      for (const effect of tr.effects) if (effect.is(replaceStripes)) return build(tr.state, effect.value);
      return value.map(tr.changes);
    },
  });
  return [field, gutter({ class: "cm-stripes", markers: (view) => view.state.field(field) })];
}
let editor;
let documentId;
let baselineDoc;
let isWritable = false;
let lineSeparator = "\n";
const wrapping = new Compartment();
let unwrappedLeft = 0;
const notify = (message) =>
  window.webkit.messageHandlers.forcas.postMessage(JSON.stringify({ id: documentId, ...message }));
const triggerSave = () => {
  if (!editor || !isWritable) return;
  notify({ action: "save", text: editor.state.sliceDoc() });
};
window.setScheme = (dark) => (document.documentElement.dataset.theme = dark ? "dark" : "light");
window.setLineWrap = (enabled) => {
  if (!editor || enabled === (wrapping.get(editor.state) === EditorView.lineWrapping)) return;
  if (enabled) unwrappedLeft = editor.scrollDOM.scrollLeft;
  // Anchor the same logical line as its height changes. Reconfiguring only
  // this compartment keeps edits, selection, history and Git markers intact.
  editor.dispatch({ effects: [wrapping.reconfigure(enabled ? EditorView.lineWrapping : []), editor.scrollSnapshot()] });
  editor.coordsAtPos(editor.state.selection.main.head);
  if (!enabled) editor.scrollDOM.scrollLeft = unwrappedLeft;
};
window.setFile = ({ id, text, suffix, name, markers, dark, writable, wrapLines }) => {
  editor?.destroy();
  documentId = id;
  isWritable = Boolean(writable);
  unwrappedLeft = 0;
  window.setScheme(dark);
  lineSeparator = text.includes("\r\n") ? "\r\n" : "\n";
  const save = () => {
    triggerSave();
    return true;
  };
  const initialState = EditorState.create({
    doc: text,
    extensions: [
      EditorState.lineSeparator.of(lineSeparator),
      EditorState.readOnly.of(!isWritable),
      EditorView.editable.of(isWritable),
      EditorView.contentAttributes.of({
        spellcheck: "false",
        autocorrect: "off",
        autocapitalize: "off",
        "aria-label": "File contents",
      }),
      lineNumbers(),
      changedLines(markers),
      highlightActiveLine(),
      highlightActiveLineGutter(),
      history(),
      indentOnInput(),
      syntaxHighlighting(palette),
      languages.get((suffix || name || "").toLowerCase()) ?? [],
      wrapping.of(wrapLines ? EditorView.lineWrapping : []),
      keymap.of([{ key: "Mod-s", run: save }, indentWithTab, ...defaultKeymap, ...historyKeymap]),
      EditorView.updateListener.of((update) => {
        if (!update.docChanged && !update.selectionSet) return;
        const pos = update.state.selection.main.head;
        const line = update.state.doc.lineAt(pos);
        notify({
          action: "cursor",
          line: line.number,
          column: pos - line.from + 1,
          ...(update.docChanged ? { dirty: !update.state.doc.eq(baselineDoc) } : {}),
        });
      }),
    ],
  });
  baselineDoc = initialState.doc;
  editor = new EditorView({ parent: document.body, state: initialState });
  // WebKit can defer the first animation frame of an inset or hidden window. Read
  // the first line once so CodeMirror synchronizes gutter heights before first paint.
  editor.coordsAtPos(0);
};
window.requestSave = triggerSave;
window.saved = (id, text, markers) => {
  if (documentId !== id) return;
  baselineDoc = EditorState.create({ doc: text, extensions: [EditorState.lineSeparator.of(lineSeparator)] }).doc;
  const dirty = !editor.state.doc.eq(baselineDoc);
  if (!dirty) editor.dispatch({ effects: replaceStripes.of(markers) });
  notify({ action: "dirty", dirty });
};
