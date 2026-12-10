// Font ligatures for the terminal. xterm draws each cell on its own, so a font's ligatures
// (=> as an arrow in Fira Code or JetBrains Mono) only show when cells are drawn together.
// This marks the common programming ligature sequences to be drawn as one; the font decides
// how they look (a font without ligatures draws them as before).

const SEQUENCES = [
  "<!--", "===", "!==", "=>>", "<<=", ">>=", "...", "->>", "<<-", "|||", "&&&", "<=>", "<->", "-->", "<--", "::=", "/**",
  "==", "!=", "=>", "->", "<-", "<=", ">=", "&&", "||", "::", "//", "/*", "*/", "|>", "<|", "++", "**", "..", "<>", ":=", "=<", "~>", "<~", "#{", "##",
].sort((a, b) => b.length - a.length);

/** [start, end) ranges of `text` to draw as one, longest match first, not overlapping. */
export function ligatureRanges(text: string): [number, number][] {
  const out: [number, number][] = [];
  for (let i = 0; i < text.length - 1; ) {
    const seq = SEQUENCES.find((s) => text.startsWith(s, i));
    if (seq) { out.push([i, i + seq.length]); i += seq.length; }
    else i++;
  }
  return out;
}
