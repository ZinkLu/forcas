import { javascriptLanguage, tsxLanguage, typescriptLanguage } from "@codemirror/lang-javascript";
import { StreamLanguage, type Language } from "@codemirror/language";
import { json } from "@codemirror/legacy-modes/mode/javascript";
import { python } from "@codemirror/legacy-modes/mode/python";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { highlightCode, tagHighlighter, tags as t } from "@lezer/highlight";

/** One table for chat and editor: Lezer tag -> the name after `syntax.` in tokens/colors.elyx. */
export const roles = tagHighlighter([
  { tag: [t.comment, t.meta, t.quote], class: "comment" },
  { tag: [t.keyword, t.macroName, t.deleted], class: "keyword" },
  { tag: [t.string, t.regexp, t.special(t.string)], class: "string" },
  { tag: [t.number, t.bool, t.null, t.atom, t.escape], class: "number" },
  {
    tag: [t.function(t.variableName), t.function(t.propertyName), t.function(t.definition(t.variableName))],
    class: "function",
  },
  { tag: [t.typeName, t.className, t.namespace], class: "type-name" },
  { tag: t.definition(t.variableName), class: "definition" },
  { tag: [t.propertyName, t.attributeName], class: "property" },
  { tag: t.tagName, class: "tag" },
  { tag: t.inserted, class: "added" },
]);

/** The Swift mode knows no types and no calls. A capitalized name is a type, a name before "(" is a call. */
const swiftMode: typeof swift = {
  ...swift,
  token(stream, state) {
    const kind = swift.token(stream, state);
    if (kind !== "variable" && kind !== "def") return kind;
    if (/^[A-Z]/.test(stream.current())) return "typeName";
    return stream.peek() === "(" ? "variableName.function" : kind;
  },
};
const shellLanguage = StreamLanguage.define(shell),
  pythonLanguage = StreamLanguage.define(python);
const languages: Record<string, Language> = {
  swift: StreamLanguage.define(swiftMode),
  json: StreamLanguage.define(json),
  python: pythonLanguage,
  py: pythonLanguage,
  sh: shellLanguage,
  bash: shellLanguage,
  zsh: shellLanguage,
  js: javascriptLanguage,
  ts: typescriptLanguage,
  tsx: tsxLanguage,
  jsx: tsxLanguage,
};

function highlight(code: string, lang = "") {
  const language = languages[lang.toLowerCase()],
    out: [text: string, role: string][] = [];
  if (!language) return [[code, ""]];
  highlightCode(
    code,
    language.parser.parse(code),
    roles,
    (text, role) => out.push([text, role]),
    () => out.push(["\n", ""]),
  );
  return out;
}
Object.assign(window, { ForcasCode: { highlight } });
