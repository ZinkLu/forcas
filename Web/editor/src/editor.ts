import "../../canvas/src/tokens.css";
import "./editor.css";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { css } from "@codemirror/lang-css";
import { html } from "@codemirror/lang-html";
import { javascript } from "@codemirror/lang-javascript";
import { json } from "@codemirror/lang-json";
import { markdown, markdownLanguage } from "@codemirror/lang-markdown";
import { python } from "@codemirror/lang-python";
import { rust } from "@codemirror/lang-rust";
import {
  HighlightStyle,
  indentOnInput,
  type Language,
  LanguageSupport,
  StreamLanguage,
  syntaxHighlighting,
} from "@codemirror/language";
import { c, cpp, csharp, java, kotlin, objectiveC, objectiveCpp } from "@codemirror/legacy-modes/mode/clike";
import { diff } from "@codemirror/legacy-modes/mode/diff";
import { go } from "@codemirror/legacy-modes/mode/go";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { standardSQL } from "@codemirror/legacy-modes/mode/sql";
import { toml } from "@codemirror/legacy-modes/mode/toml";
import { xml } from "@codemirror/legacy-modes/mode/xml";
import { yaml } from "@codemirror/legacy-modes/mode/yaml";
import { Compartment, EditorState, RangeSet, StateEffect, StateField, type Text } from "@codemirror/state";
import {
  EditorView,
  GutterMarker,
  gutter,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { tags as t } from "@lezer/highlight";
import { swiftStreamMode, syntaxRoles } from "../../shared/syntax";
import { bindFind, findPlugin } from "./find";

type StripeStatus = "A" | "M";
type StripeMarker = [line: number, status: StripeStatus];

interface FilePayload {
  id: string;
  text: string;
  suffix?: string;
  name?: string;
  markers: StripeMarker[];
  dark: boolean;
  writable: boolean;
  wrapLines?: boolean;
}

type EditorMessage =
  | { action: "cursor"; line: number; column: number; dirty?: boolean }
  | { action: "dirty"; dirty: boolean }
  | { action: "save"; text: string };

declare global {
  interface Window {
    webkit?: {
      messageHandlers?: {
        forcas?: {
          postMessage(body: string): void;
        };
      };
    };
    setScheme: (dark: boolean) => void;
    setLineWrap: (enabled: boolean) => void;
    setFile: (payload: FilePayload) => void;
    requestSave: () => void;
    saved: (id: string, text: string, markers: StripeMarker[]) => void;
  }
}

const swiftMode = StreamLanguage.define(swiftStreamMode);

// Use the same offline parsers for files and fenced Markdown code blocks.
const languages = new Map<string, Language | LanguageSupport>();
function register(names: string, support: Language | LanguageSupport): void {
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
    codeLanguages(name: string) {
      const mode = languages.get(name.toLowerCase());
      if (!mode) return null;
      return mode instanceof LanguageSupport ? mode.language : mode;
    },
  }),
);

// Named after `syntax.*` in design/elyx; shared with Web/canvas/code via Web/shared/syntax.ts.
const palette = HighlightStyle.define([
  ...syntaxRoles.map(({ tag, role }) => ({ tag, color: `var(--elyx-syntax-${role})` })),
  { tag: t.heading, color: "var(--elyx-syntax-property)", fontWeight: "600" },
  { tag: t.strong, fontWeight: "600" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: [t.link, t.url], color: "var(--elyx-syntax-string)", textDecoration: "underline" },
]);

class Stripe extends GutterMarker {
  readonly elementClass: string;
  constructor(status: StripeStatus) {
    super();
    this.elementClass = status === "A" ? "added" : "modified";
  }
}

const replaceStripes = StateEffect.define<StripeMarker[]>();

function changedLines(markers: StripeMarker[]) {
  const build = (state: EditorState, lines: StripeMarker[]) =>
    RangeSet.of(
      lines
        .filter(([line]) => line > 0 && line <= state.doc.lines)
        .map(([line, status]) => new Stripe(status).range(state.doc.line(line).from)),
      true,
    );
  const field = StateField.define<RangeSet<GutterMarker>>({
    create: (state) => build(state, markers),
    update(value, tr) {
      for (const effect of tr.effects) if (effect.is(replaceStripes)) return build(tr.state, effect.value);
      return value.map(tr.changes);
    },
  });
  return [field, gutter({ class: "cm-stripes", markers: (view) => view.state.field(field) })];
}

let editor: EditorView | undefined;
let documentId: string | undefined;
let baselineDoc: Text | undefined;
let isWritable = false;
let lineSeparator = "\n";
const wrapping = new Compartment();
let unwrappedLeft = 0;

const notify = (message: EditorMessage): void => {
  window.webkit?.messageHandlers?.forcas?.postMessage(JSON.stringify({ id: documentId, ...message }));
};

const triggerSave = (): void => {
  if (!editor || !isWritable) return;
  notify({ action: "save", text: editor.state.sliceDoc() });
};

window.setScheme = (dark: boolean): void => {
  document.documentElement.dataset.theme = dark ? "dark" : "light";
};

window.setLineWrap = (enabled: boolean): void => {
  if (!editor || enabled === (wrapping.get(editor.state) === EditorView.lineWrapping)) return;
  if (enabled) unwrappedLeft = editor.scrollDOM.scrollLeft;
  // Anchor the same logical line as its height changes. Reconfiguring only
  // this compartment keeps edits, selection, history and Git markers intact.
  editor.dispatch({ effects: [wrapping.reconfigure(enabled ? EditorView.lineWrapping : []), editor.scrollSnapshot()] });
  editor.coordsAtPos(editor.state.selection.main.head);
  if (!enabled) editor.scrollDOM.scrollLeft = unwrappedLeft;
};

window.setFile = ({ id, text, suffix, name, markers, dark, writable, wrapLines }: FilePayload): void => {
  editor?.destroy();
  documentId = id;
  isWritable = Boolean(writable);
  unwrappedLeft = 0;
  window.setScheme(dark);
  lineSeparator = text.includes("\r\n") ? "\r\n" : "\n";
  const save = (): boolean => {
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
      findPlugin,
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
          ...(update.docChanged && baselineDoc ? { dirty: !update.state.doc.eq(baselineDoc) } : {}),
        });
      }),
    ],
  });
  baselineDoc = initialState.doc;
  editor = new EditorView({ parent: document.body, state: initialState });
  bindFind(editor);
  // WebKit can defer the first animation frame of an inset or hidden window. Read
  // the first line once so CodeMirror synchronizes gutter heights before first paint.
  editor.coordsAtPos(0);
};

window.requestSave = triggerSave;

window.saved = (id: string, text: string, markers: StripeMarker[]): void => {
  if (documentId !== id || !editor) return;
  baselineDoc = EditorState.create({ doc: text, extensions: [EditorState.lineSeparator.of(lineSeparator)] }).doc;
  const dirty = !editor.state.doc.eq(baselineDoc);
  if (!dirty) editor.dispatch({ effects: replaceStripes.of(markers) });
  notify({ action: "dirty", dirty });
};
