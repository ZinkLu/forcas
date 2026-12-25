import type { StreamParser } from "@codemirror/language";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { type Tag, tags as t } from "@lezer/highlight";

export interface SyntaxRole {
  tag: Tag | readonly Tag[];
  role: string;
}

/** One syntax table for chat and editor: Lezer tag -> the name after `syntax.` in design/elyx. */
export const syntaxRoles: readonly SyntaxRole[] = [
  { tag: [t.comment, t.meta, t.quote], role: "comment" },
  { tag: [t.keyword, t.macroName, t.deleted], role: "keyword" },
  { tag: [t.string, t.regexp, t.special(t.string), t.monospace], role: "string" },
  { tag: [t.number, t.bool, t.null, t.atom, t.color, t.escape], role: "number" },
  {
    tag: [t.function(t.variableName), t.function(t.propertyName), t.function(t.definition(t.variableName))],
    role: "function",
  },
  { tag: [t.typeName, t.className, t.namespace, t.standard(t.variableName)], role: "type-name" },
  { tag: t.definition(t.variableName), role: "definition" },
  { tag: [t.propertyName, t.attributeName], role: "property" },
  { tag: t.tagName, role: "tag" },
  { tag: t.inserted, role: "added" },
];

/** The Swift legacy mode only recognizes built-in types and reports every
 *  declaration as "def". Refine identifiers without touching strings or comments. */
export const swiftStreamMode: StreamParser<unknown> = {
  ...swift,
  token(stream, state) {
    const token = swift.token(stream, state);
    if (token === "variable" || token === "def" || token === "property") {
      if (/^\.?[A-Z]/.test(stream.current())) return "typeName";
      if (stream.match(/^\s*\(/, false)) return "variableName.function";
    }
    return token;
  },
};
