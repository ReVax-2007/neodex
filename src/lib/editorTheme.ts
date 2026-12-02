import { EditorView } from "@codemirror/view";
import { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { tags as t } from "@lezer/highlight";

/** CodeMirror styling from neoDEX's CSS variables, so it follows the active theme. */
export const neodexEditorTheme = [
  EditorView.theme({
    "&": { height: "100%", backgroundColor: "var(--bg)", color: "var(--text)", fontSize: "13px" },
    ".cm-scroller": { fontFamily: "var(--mono)", lineHeight: "1.5" },
    ".cm-content": { caretColor: "var(--accent)" },
    ".cm-cursor, .cm-dropCursor": { borderLeftColor: "var(--accent)" },
    "&.cm-focused .cm-selectionBackground, .cm-selectionBackground, ::selection": { backgroundColor: "var(--line-hi) !important" },
    ".cm-gutters": { backgroundColor: "var(--bg)", color: "var(--muted)", border: "none", borderRight: "1px solid var(--line)" },
    ".cm-activeLine": { backgroundColor: "var(--accent-faint)" },
    ".cm-activeLineGutter": { backgroundColor: "var(--accent-faint)", color: "var(--accent)" },
    ".cm-matchingBracket": { outline: "1px solid var(--accent-dim)", backgroundColor: "transparent" },
    ".cm-searchMatch": { backgroundColor: "var(--line-hi)" },
    ".cm-panels": { backgroundColor: "var(--panel)", color: "var(--text)" },
    ".cm-tooltip": { backgroundColor: "var(--panel)", border: "1px solid var(--line-hi)" },
  }),
  syntaxHighlighting(
    HighlightStyle.define([
      { tag: [t.keyword, t.operatorKeyword, t.modifier, t.controlKeyword], color: "var(--accent)" },
      { tag: [t.string, t.special(t.string), t.regexp], color: "var(--ok)" },
      { tag: [t.number, t.bool, t.null, t.atom], color: "var(--warn)" },
      { tag: [t.comment, t.lineComment, t.blockComment], color: "var(--muted)", fontStyle: "italic" },
      { tag: [t.function(t.variableName), t.function(t.propertyName)], color: "var(--text)", fontWeight: "600" },
      { tag: [t.typeName, t.className, t.namespace], color: "var(--accent-dim)" },
      { tag: [t.heading], color: "var(--accent)", fontWeight: "700" },
      { tag: [t.link, t.url], color: "var(--accent)", textDecoration: "underline" },
      { tag: [t.emphasis], fontStyle: "italic" },
      { tag: [t.strong], fontWeight: "700" },
      { tag: [t.invalid], color: "var(--danger)" },
    ]),
  ),
];
