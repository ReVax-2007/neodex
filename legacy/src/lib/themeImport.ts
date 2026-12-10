import type { ITheme } from "@xterm/xterm";
import { contrastRatio, type Theme } from "./themes";

// Themes loaded from files: Ghostty's format (`palette = 0=#rrggbb`, `background = …`) and
// iTerm2's `.itermcolors` property lists. The terminal gets the file's colours as they are;
// the UI colours are picked from the palette (and lifted to readable contrast by cssVars).

export interface Palette {
  bg: string; fg: string; cursor?: string; selectionBg?: string; selectionFg?: string;
  /** The 16 ANSI colours. */
  ansi: string[];
}

const HEX = /^#?([0-9a-f]{6})$/i;
const norm = (v: string) => { const m = v.trim().match(HEX); return m ? "#" + m[1].toLowerCase() : undefined; };

export function parseGhostty(text: string): Palette {
  const ansi: string[] = [];
  const kv: Record<string, string> = {};
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq < 0) continue;
    const key = line.slice(0, eq).trim(), value = line.slice(eq + 1).trim();
    if (key === "palette") {
      const m = value.match(/^(\d+)\s*=\s*(.+)$/);
      const c = m && norm(m[2]);
      if (m && c && +m[1] < 16) ansi[+m[1]] = c;
    } else kv[key] = value;
  }
  return finish({ bg: kv.background, fg: kv.foreground, cursor: kv["cursor-color"], selectionBg: kv["selection-background"], selectionFg: kv["selection-foreground"], ansi });
}

export function parseItermcolors(xml: string): Palette {
  const colour = (name: string) => {
    const block = xml.match(new RegExp(`<key>${name}</key>\\s*<dict>([\\s\\S]*?)</dict>`));
    if (!block) return undefined;
    const part = (c: string) => Number(block[1].match(new RegExp(`<key>${c} Component</key>\\s*<real>([\\d.eE+-]+)</real>`))?.[1] ?? NaN);
    const rgb = ["Red", "Green", "Blue"].map(part);
    if (rgb.some((v) => !(v >= 0 && v <= 1.0001))) return undefined;
    return "#" + rgb.map((v) => Math.round(Math.min(1, v) * 255).toString(16).padStart(2, "0")).join("");
  };
  return finish({
    bg: colour("Background Color")!, fg: colour("Foreground Color")!, cursor: colour("Cursor Color"),
    selectionBg: colour("Selection Color"), selectionFg: colour("Selected Text Color"),
    ansi: Array.from({ length: 16 }, (_, i) => colour(`Ansi ${i} Color`)!),
  });
}

function finish(p: { bg?: string; fg?: string; cursor?: string; selectionBg?: string; selectionFg?: string; ansi: (string | undefined)[] }): Palette {
  const bg = p.bg && norm(p.bg), fg = p.fg && norm(p.fg);
  if (!bg || !fg) throw new Error("the theme has no background or foreground colour");
  const missing = Array.from({ length: 16 }, (_, i) => i).filter((i) => !p.ansi[i]);
  if (missing.length) throw new Error(`the theme is missing ANSI colour${missing.length > 1 ? "s" : ""} ${missing.join(", ")}`);
  const opt = (v?: string) => (v ? norm(v) : undefined);
  return { bg, fg, cursor: opt(p.cursor), selectionBg: opt(p.selectionBg), selectionFg: opt(p.selectionFg), ansi: p.ansi as string[] };
}

const mixHex = (a: string, b: string, t: number) =>
  "#" + [1, 3, 5].map((i) => {
    const x = parseInt(a.slice(i, i + 2), 16), y = parseInt(b.slice(i, i + 2), 16);
    return Math.round(x + (y - x) * t).toString(16).padStart(2, "0");
  }).join("");

const ANSI_NAMES = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"] as const;

/** A neoDEX theme from a palette: UI colours from its blues/cyans and status colours. */
export function toTheme(id: string, name: string, p: Palette): Theme {
  const light = contrastRatio(p.bg, "#ffffff") < contrastRatio(p.bg, "#000000");
  const panel = mixHex(p.bg, p.fg, light ? 0.035 : 0.04);
  // Accent: blue, else whichever of cyan / bright blue / magenta reads best on the panel.
  const [blue, ...rest] = [4, 6, 12, 14, 5].map((i) => p.ansi[i]);
  const accent = contrastRatio(blue, panel) >= 4.5 ? blue : [blue, ...rest].sort((a, b) => contrastRatio(b, panel) - contrastRatio(a, panel))[0];
  const ansi: Partial<ITheme> = { foreground: p.fg };
  p.ansi.forEach((c, i) => {
    const n = ANSI_NAMES[i % 8];
    (ansi as Record<string, string>)[i < 8 ? n : "bright" + n[0].toUpperCase() + n.slice(1)] = c;
  });
  if (p.cursor) ansi.cursor = p.cursor;
  if (p.selectionBg) ansi.selectionBackground = p.selectionBg;
  if (p.selectionFg) ansi.selectionForeground = p.selectionFg;
  return {
    id, name, group: light ? "light" : "dark", bg: p.bg, panel, accent, text: p.fg,
    muted: p.ansi[8], ok: p.ansi[2], warn: p.ansi[3], danger: p.ansi[1], ansi,
  };
}

/** Parse a theme file by its name: `.itermcolors` is iTerm2's format, anything else Ghostty's. */
export const parseThemeFile = (fileName: string, text: string): Palette =>
  /\.itermcolors$/i.test(fileName) ? parseItermcolors(text) : parseGhostty(text);
