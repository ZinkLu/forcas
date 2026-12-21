import { EditorState, RangeSet, StateEffect, StateField } from "@codemirror/state";
import { EditorView, GutterMarker, gutter, keymap, lineNumbers } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { StreamLanguage, HighlightStyle, syntaxHighlighting, indentOnInput } from "@codemirror/language";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { go } from "@codemirror/legacy-modes/mode/go";
import { javascript } from "@codemirror/lang-javascript";
import { python } from "@codemirror/lang-python";
import { rust } from "@codemirror/lang-rust";
import { markdown } from "@codemirror/lang-markdown";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { json } from "@codemirror/lang-json";
import { tags } from "@lezer/highlight";

const languages = {
  swift: () => StreamLanguage.define(swift),
  go: () => StreamLanguage.define(go),
  sh: () => StreamLanguage.define(shell),
  js: javascript, ts: () => javascript({typescript:true}),
  tsx: () => javascript({typescript:true, jsx:true}), jsx: () => javascript({jsx:true}),
  py: python, rs: rust, md: markdown, html, css, json
};
const palette = HighlightStyle.define([
  {tag: [tags.keyword, tags.controlKeyword], color: "var(--keyword)", fontWeight: "500"},
  {tag: [tags.typeName, tags.className, tags.function(tags.variableName)], color: "var(--type)"},
  {tag: [tags.comment, tags.meta], color: "var(--muted)"},
  {tag: [tags.string, tags.number, tags.bool], color: "var(--literal)"}
]);
const theme = EditorView.theme({
  "&": {height: "100%", color: "var(--ink)", backgroundColor: "var(--paper)"},
  "&.cm-focused": {outline: "none"},
  ".cm-scroller": {fontFamily:"ui-monospace, SFMono-Regular, monospace", fontSize:"11px", lineHeight:"24px"},
  ".cm-content": {padding:"12px 0", caretColor:"var(--ink)"},
  ".cm-line": {paddingLeft:"8px"},
  ".cm-gutters": {backgroundColor:"var(--paper)", border:"none", color:"var(--muted)"},
  ".cm-lineNumbers .cm-gutterElement": {minWidth:"52px",padding:"0 20px 0 8px"},
  ".cm-stripes": {width:"2px"},
  ".cm-stripes .cm-gutterElement": {padding:"0",width:"2px"},
  ".cm-stripes .added": {backgroundColor:"var(--add)"},
  ".cm-stripes .modified": {backgroundColor:"var(--modify)"},
  ".cm-cursor": {borderLeftColor:"var(--ink)"}
});
class Stripe extends GutterMarker {
  constructor(status) { super(); this.elementClass = status === "A" ? "added" : "modified"; }
}
const replaceStripes = StateEffect.define();
function changedLines(markers) {
  const build = (state, lines) => RangeSet.of(lines.filter(([line]) => line>0 && line<=state.doc.lines)
    .map(([line, status]) => new Stripe(status).range(state.doc.line(line).from)), true);
  const field = StateField.define({
    create: state => build(state,markers),
    update(value, tr) {
      for (const effect of tr.effects) if (effect.is(replaceStripes)) return build(tr.state, effect.value);
      return value.map(tr.changes);
    }
  });
  return [field, gutter({class:"cm-stripes", markers:view=>view.state.field(field)})];
}
let editor;
let documentId;
let baseline;
const notify = message => window.webkit.messageHandlers.forcas.postMessage(JSON.stringify({id:documentId, ...message}));
window.setScheme = dark => document.documentElement.dataset.theme = dark ? "dark" : "light";
window.setFile = ({id, text, suffix, markers, dark, writable}) => {
  editor?.destroy();
  documentId = id;
  baseline = text;
  window.setScheme(dark);
  const separator = text.includes("\r\n") ? "\r\n" : "\n";
  const save = view => {
    if (writable) notify({action:"save", text:view.state.sliceDoc()});
    return true;
  };
  editor = new EditorView({
    parent:document.body,
    state:EditorState.create({doc:text, extensions:[
      EditorState.lineSeparator.of(separator), EditorState.readOnly.of(!writable),
      EditorView.editable.of(writable),
      EditorView.contentAttributes.of({spellcheck:"false",autocorrect:"off",autocapitalize:"off","aria-label":"File contents"}),
      lineNumbers(), changedLines(markers), theme, history(), indentOnInput(), syntaxHighlighting(palette),
      languages[suffix]?.() ?? [],
      keymap.of([{key:"Mod-s",run:save}, indentWithTab, ...defaultKeymap, ...historyKeymap]),
      EditorView.updateListener.of(update => {
        if (!update.docChanged && !update.selectionSet) return;
        const pos = update.state.selection.main.head;
        const line = update.state.doc.lineAt(pos);
        notify({action:"cursor", line:line.number, column:pos-line.from+1,
          ...(update.docChanged ? {dirty:update.state.sliceDoc()!==baseline} : {})});
      })
    ]})
  });
  // WebKit can defer the first animation frame of an inset or hidden window. Read
  // the first line once so CodeMirror synchronizes gutter heights before first paint.
  editor.coordsAtPos(0);
};
window.requestSave = () => notify({action:"save",text:editor.state.sliceDoc()});
window.saved = (id,text,markers) => {
  if (documentId !== id) return;
  baseline = text;
  const dirty = editor.state.sliceDoc()!==baseline;
  if (!dirty) editor.dispatch({effects:replaceStripes.of(markers)});
  notify({action:"dirty",dirty});
};
