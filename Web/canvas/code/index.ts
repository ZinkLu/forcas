import { javascriptLanguage, tsxLanguage, typescriptLanguage } from "@codemirror/lang-javascript";
import { type Language, StreamLanguage } from "@codemirror/language";
import { json } from "@codemirror/legacy-modes/mode/javascript";
import { python } from "@codemirror/legacy-modes/mode/python";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { highlightCode, tagHighlighter } from "@lezer/highlight";
import { swiftStreamMode, syntaxRoles } from "../../shared/syntax";

/** One table for chat and editor: Lezer tag -> the name after `syntax.` in tokens/colors.elyx. */
export const roles = tagHighlighter(syntaxRoles.map(({ tag, role }) => ({ tag, class: role })));

const shellLanguage = StreamLanguage.define(shell),
  pythonLanguage = StreamLanguage.define(python);
const languages: Record<string, Language> = {
  swift: StreamLanguage.define(swiftStreamMode),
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
