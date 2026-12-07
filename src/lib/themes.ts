import type { ITheme } from "@xterm/xterm";

export interface Theme {
  id: string;
  name: string;
  /** Where it's listed: neoDEX's own sci-fi themes, or classic terminal schemes. */
  group: "neodex" | "dark" | "light";
  bg: string;
  panel: string;
  accent: string;
  text: string;
  muted: string;
  ok: string;
  warn: string;
  danger: string;
  /** ANSI colours and other terminal overrides (otherwise xterm's defaults). */
  ansi?: Partial<ITheme>;
}

export const THEMES: Theme[] = [
  { id: "tron", name: "Tron", group: "neodex", bg: "#05080c", panel: "#09141d", accent: "#3ee6ff", text: "#cfefff", muted: "#5f7d8c", ok: "#5dffb0", warn: "#ffb347", danger: "#ff5c7a" },
  { id: "amber", name: "Amber", group: "neodex", bg: "#0b0603", panel: "#140b05", accent: "#ff9a3c", text: "#ffd9b0", muted: "#8a5a35", ok: "#c8e07a", warn: "#ffd24a", danger: "#ff5a3c",
    ansi: { cyan: "#ffb36b", brightCyan: "#ffd0a0", blue: "#d9813a", brightBlue: "#ffad66" } },
  { id: "ghost", name: "Ghost", group: "neodex", bg: "#0f1316", panel: "#161c20", accent: "#a9cdd6", text: "#dbe8ec", muted: "#647880", ok: "#9fd6b0", warn: "#e6c88a", danger: "#e08a8a" },
  { id: "phosphor", name: "Phosphor", group: "neodex", bg: "#020a04", panel: "#061209", accent: "#3dff7a", text: "#c4ffd4", muted: "#3f7a50", ok: "#3dff7a", warn: "#d8ff5a", danger: "#ff6b5a",
    ansi: { green: "#3dff7a", brightGreen: "#8dffb0", cyan: "#4dffc0", blue: "#2fd07a" } },
  { id: "crimson", name: "Crimson", group: "neodex", bg: "#0c0305", panel: "#160609", accent: "#ff4d5e", text: "#ffd6da", muted: "#8a3f48", ok: "#7de0a0", warn: "#ffb05a", danger: "#ff2a40" },
  { id: "synth", name: "Synth", group: "neodex", bg: "#0b0614", panel: "#140b22", accent: "#c792ff", text: "#eadcff", muted: "#6f5a8f", ok: "#7dffd4", warn: "#ffcf6b", danger: "#ff6bb0",
    ansi: { magenta: "#ff6bd6", brightMagenta: "#ff9be6", cyan: "#6be4ff", blue: "#8f7bff" } },
  { id: "paper", name: "Paper (light)", group: "neodex", bg: "#eef1f2", panel: "#f8fafa", accent: "#1d6b85", text: "#1b2a30", muted: "#6f8790", ok: "#1f8a4c", warn: "#a8650d", danger: "#c0283c",
    ansi: { white: "#5c6b70", brightWhite: "#1b2a30", yellow: "#a8650d", brightYellow: "#c07a10" } },
  // Classic terminal schemes. Palettes from iTerm2-Color-Schemes (github.com/mbadolato/iTerm2-Color-Schemes),
  // the collection Ghostty ships as its built-in themes; UI colours are picked from each palette.
  // Solarized's text and accents are faint for small UI text, so their UI uses Solarized's emphasised
  // tone and a deeper blue while the terminal keeps the published colours.
  { id: "dracula", name: "Dracula", group: "dark", bg: "#282a36", panel: "#30323e", accent: "#bd93f9", text: "#f8f8f2", muted: "#6272a4", ok: "#50fa7b", warn: "#f1fa8c", danger: "#ff5555",
    ansi: { black: "#21222c", red: "#ff5555", green: "#50fa7b", yellow: "#f1fa8c", blue: "#bd93f9", magenta: "#ff79c6", cyan: "#8be9fd", white: "#f8f8f2", brightBlack: "#6272a4", brightRed: "#ff6e6e", brightGreen: "#69ff94", brightYellow: "#ffffa5", brightBlue: "#d6acff", brightMagenta: "#ff92df", brightCyan: "#a4ffff", brightWhite: "#ffffff", selectionBackground: "#44475a", selectionForeground: "#ffffff", cursor: "#f8f8f2" } },
  { id: "nord", name: "Nord", group: "dark", bg: "#2e3440", panel: "#353b47", accent: "#88c0d0", text: "#d8dee9", muted: "#596377", ok: "#a3be8c", warn: "#ebcb8b", danger: "#bf616a",
    ansi: { black: "#3b4252", red: "#bf616a", green: "#a3be8c", yellow: "#ebcb8b", blue: "#81a1c1", magenta: "#b48ead", cyan: "#88c0d0", white: "#e5e9f0", brightBlack: "#596377", brightRed: "#bf616a", brightGreen: "#a3be8c", brightYellow: "#ebcb8b", brightBlue: "#81a1c1", brightMagenta: "#b48ead", brightCyan: "#8fbcbb", brightWhite: "#eceff4", selectionBackground: "#eceff4", selectionForeground: "#4c566a", cursor: "#eceff4" } },
  { id: "catppuccin-mocha", name: "Catppuccin Mocha", group: "dark", bg: "#1e1e2e", panel: "#252536", accent: "#cba6f7", text: "#cdd6f4", muted: "#6c7086", ok: "#a6e3a1", warn: "#f9e2af", danger: "#f38ba8",
    ansi: { black: "#45475a", red: "#f38ba8", green: "#a6e3a1", yellow: "#f9e2af", blue: "#89b4fa", magenta: "#f5c2e7", cyan: "#94e2d5", white: "#bac2de", brightBlack: "#585b70", brightRed: "#f7aec2", brightGreen: "#c2ecbf", brightYellow: "#fcd682", brightBlue: "#aeccfc", brightMagenta: "#f398da", brightCyan: "#b1eae1", brightWhite: "#a6adc8", selectionBackground: "#f5e0dc", selectionForeground: "#1e1e2e", cursor: "#f5e0dc" } },
  { id: "tokyo-night", name: "Tokyo Night", group: "dark", bg: "#1a1b26", panel: "#21222e", accent: "#7aa2f7", text: "#c0caf5", muted: "#565f89", ok: "#9ece6a", warn: "#e0af68", danger: "#f7768e",
    ansi: { black: "#15161e", red: "#f7768e", green: "#9ece6a", yellow: "#e0af68", blue: "#7aa2f7", magenta: "#bb9af7", cyan: "#7dcfff", white: "#a9b1d6", brightBlack: "#414868", brightRed: "#f7768e", brightGreen: "#9ece6a", brightYellow: "#e0af68", brightBlue: "#7aa2f7", brightMagenta: "#bb9af7", brightCyan: "#7dcfff", brightWhite: "#c0caf5", selectionBackground: "#33467c", selectionForeground: "#c0caf5", cursor: "#c0caf5" } },
  { id: "gruvbox-dark", name: "Gruvbox Dark", group: "dark", bg: "#282828", panel: "#302f2e", accent: "#fabd2f", text: "#ebdbb2", muted: "#928374", ok: "#b8bb26", warn: "#fe8019", danger: "#fb4934",
    ansi: { black: "#282828", red: "#cc241d", green: "#98971a", yellow: "#d79921", blue: "#458588", magenta: "#b16286", cyan: "#689d6a", white: "#a89984", brightBlack: "#928374", brightRed: "#fb4934", brightGreen: "#b8bb26", brightYellow: "#fabd2f", brightBlue: "#83a598", brightMagenta: "#d3869b", brightCyan: "#8ec07c", brightWhite: "#ebdbb2", selectionBackground: "#665c54", selectionForeground: "#ebdbb2", cursor: "#ebdbb2" } },
  { id: "one-dark", name: "One Dark", group: "dark", bg: "#21252b", panel: "#272b31", accent: "#61afef", text: "#abb2bf", muted: "#5c6370", ok: "#98c379", warn: "#e5c07b", danger: "#e06c75",
    ansi: { black: "#21252b", red: "#e06c75", green: "#98c379", yellow: "#e5c07b", blue: "#61afef", magenta: "#c678dd", cyan: "#56b6c2", white: "#abb2bf", brightBlack: "#767676", brightRed: "#e06c75", brightGreen: "#98c379", brightYellow: "#e5c07b", brightBlue: "#61afef", brightMagenta: "#c678dd", brightCyan: "#56b6c2", brightWhite: "#abb2bf", selectionBackground: "#323844", selectionForeground: "#abb2bf", cursor: "#528bff" } },
  { id: "solarized-dark", name: "Solarized Dark", group: "dark", bg: "#002b36", panel: "#052f3a", accent: "#3d9be0", text: "#93a1a1", muted: "#586e75", ok: "#859900", warn: "#b58900", danger: "#dc322f",
    ansi: { foreground: "#839496", black: "#073642", red: "#dc322f", green: "#859900", yellow: "#b58900", blue: "#268bd2", magenta: "#d33682", cyan: "#2aa198", white: "#eee8d5", brightBlack: "#335e69", brightRed: "#cb4b16", brightGreen: "#586e75", brightYellow: "#657b83", brightBlue: "#839496", brightMagenta: "#6c71c4", brightCyan: "#93a1a1", brightWhite: "#fdf6e3", selectionBackground: "#073642", selectionForeground: "#93a1a1", cursor: "#839496" } },
  { id: "rose-pine", name: "Rosé Pine", group: "dark", bg: "#191724", panel: "#211f2c", accent: "#c4a7e7", text: "#e0def4", muted: "#6e6a86", ok: "#9ccfd8", warn: "#f6c177", danger: "#eb6f92",
    ansi: { black: "#26233a", red: "#eb6f92", green: "#31748f", yellow: "#f6c177", blue: "#9ccfd8", magenta: "#c4a7e7", cyan: "#ebbcba", white: "#e0def4", brightBlack: "#6e6a86", brightRed: "#eb6f92", brightGreen: "#31748f", brightYellow: "#f6c177", brightBlue: "#9ccfd8", brightMagenta: "#c4a7e7", brightCyan: "#ebbcba", brightWhite: "#e0def4", selectionBackground: "#403d52", selectionForeground: "#e0def4", cursor: "#e0def4" } },
  { id: "monokai-pro", name: "Monokai Pro", group: "dark", bg: "#2d2a2e", panel: "#353236", accent: "#ffd866", text: "#fcfcfa", muted: "#727072", ok: "#a9dc76", warn: "#fc9867", danger: "#ff6188",
    ansi: { black: "#2d2a2e", red: "#ff6188", green: "#a9dc76", yellow: "#ffd866", blue: "#fc9867", magenta: "#ab9df2", cyan: "#78dce8", white: "#fcfcfa", brightBlack: "#727072", brightRed: "#ff6188", brightGreen: "#a9dc76", brightYellow: "#ffd866", brightBlue: "#fc9867", brightMagenta: "#ab9df2", brightCyan: "#78dce8", brightWhite: "#fcfcfa", selectionBackground: "#5b595c", selectionForeground: "#fcfcfa", cursor: "#c1c0c0" } },
  { id: "iterm2", name: "iTerm2 Default", group: "dark", bg: "#000000", panel: "#0a0a0a", accent: "#60fdff", text: "#ffffff", muted: "#686868", ok: "#5ffa68", warn: "#fffc67", danger: "#ff6e67",
    ansi: { black: "#000000", red: "#c91b00", green: "#00c200", yellow: "#c7c400", blue: "#2225c4", magenta: "#ca30c7", cyan: "#00c5c7", white: "#ffffff", brightBlack: "#686868", brightRed: "#ff6e67", brightGreen: "#5ffa68", brightYellow: "#fffc67", brightBlue: "#6871ff", brightMagenta: "#ff77ff", brightCyan: "#60fdff", brightWhite: "#ffffff", selectionBackground: "#c1deff", selectionForeground: "#000000", cursor: "#e5e5e5" } },
  { id: "catppuccin-latte", name: "Catppuccin Latte", group: "light", bg: "#eff1f5", panel: "#e9ebf0", accent: "#8839ef", text: "#4c4f69", muted: "#8c8fa1", ok: "#40a02b", warn: "#df8e1d", danger: "#d20f39",
    ansi: { black: "#bcc0cc", red: "#d20f39", green: "#40a02b", yellow: "#df8e1d", blue: "#1e66f5", magenta: "#ea76cb", cyan: "#179299", white: "#5c5f77", brightBlack: "#acb0be", brightRed: "#e7103f", brightGreen: "#46b02f", brightYellow: "#e49931", brightBlue: "#3878f6", brightMagenta: "#ef95d7", brightCyan: "#19a1a8", brightWhite: "#6c6f85", selectionBackground: "#dc8a78", selectionForeground: "#eff1f5", cursor: "#dc8a78" } },
  { id: "solarized-light", name: "Solarized Light", group: "light", bg: "#fdf6e3", panel: "#f8f2e0", accent: "#1f6fa8", text: "#586e75", muted: "#93a1a1", ok: "#859900", warn: "#b58900", danger: "#dc322f",
    ansi: { foreground: "#657b83", black: "#073642", red: "#dc322f", green: "#859900", yellow: "#b58900", blue: "#268bd2", magenta: "#d33682", cyan: "#2aa198", white: "#bbb5a2", brightBlack: "#002b36", brightRed: "#cb4b16", brightGreen: "#586e75", brightYellow: "#657b83", brightBlue: "#839496", brightMagenta: "#6c71c4", brightCyan: "#93a1a1", brightWhite: "#fdf6e3", selectionBackground: "#eee8d5", selectionForeground: "#586e75", cursor: "#657b83" } },
  { id: "github-light", name: "GitHub Light", group: "light", bg: "#ffffff", panel: "#f7f7f7", accent: "#0969da", text: "#1f2328", muted: "#6e7781", ok: "#1a7f37", warn: "#9a6700", danger: "#cf222e",
    ansi: { black: "#24292f", red: "#cf222e", green: "#116329", yellow: "#4d2d00", blue: "#0969da", magenta: "#8250df", cyan: "#1b7c83", white: "#6e7781", brightBlack: "#57606a", brightRed: "#a40e26", brightGreen: "#1a7f37", brightYellow: "#633c01", brightBlue: "#218bff", brightMagenta: "#a475f9", brightCyan: "#3192aa", brightWhite: "#8c959f", selectionBackground: "#1f2328", selectionForeground: "#ffffff", cursor: "#0969da" } },
  { id: "gruvbox-light", name: "Gruvbox Light", group: "light", bg: "#fbf1c7", panel: "#f4ebc2", accent: "#076678", text: "#3c3836", muted: "#928374", ok: "#79740e", warn: "#b57614", danger: "#9d0006",
    ansi: { black: "#fbf1c7", red: "#cc241d", green: "#98971a", yellow: "#d79921", blue: "#458588", magenta: "#b16286", cyan: "#689d6a", white: "#7c6f64", brightBlack: "#928374", brightRed: "#9d0006", brightGreen: "#79740e", brightYellow: "#b57614", brightBlue: "#076678", brightMagenta: "#8f3f71", brightCyan: "#427b58", brightWhite: "#3c3836", selectionBackground: "#3c3836", selectionForeground: "#fbf1c7", cursor: "#3c3836" } },
];

export const THEME_GROUPS = [
  { id: "neodex", label: "neoDEX" },
  { id: "dark", label: "Dark" },
  { id: "light", label: "Light" },
] as const;

const MIN_TEXT_CONTRAST = 4.6; // WCAG AA for small text, with a little headroom

type Rgb = [number, number, number];
const rgb = (hex: string): Rgb => {
  const n = parseInt(hex.slice(1), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
};
const toHex = (c: Rgb) => "#" + c.map((v) => Math.round(v).toString(16).padStart(2, "0")).join("");
const mix = (a: Rgb, b: Rgb, t: number): Rgb => [0, 1, 2].map((i) => a[i] + (b[i] - a[i]) * t) as Rgb;
function luminance([r, g, b]: Rgb): number {
  const f = (v: number) => ((v /= 255) <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}
function contrast(a: Rgb, b: Rgb): number {
  const [x, y] = [luminance(a), luminance(b)].sort((m, n) => n - m);
  return (x + 0.05) / (y + 0.05);
}

/** `fg`, moved toward `toward` just far enough to reach readable contrast on `bg`. */
function readable(fg: Rgb, bg: Rgb, toward: Rgb): string {
  for (let t = 0; t <= 1; t += 0.05) {
    const c = mix(fg, toward, t);
    if (contrast(c, bg) >= MIN_TEXT_CONTRAST) return toHex(c);
  }
  return toHex(toward);
}

export const isLight = (t: Theme) => luminance(rgb(t.bg)) > 0.5;

export function alpha(hex: string, a: number): string {
  const n = parseInt(hex.slice(1), 16);
  return `rgba(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255}, ${a})`;
}

/** xterm colours for a theme; `opacity` below 1 lets the window's background show through. */
export function terminalTheme(t: Theme, opacity = 1): ITheme {
  return {
    background: opacity < 1 ? alpha(t.bg, opacity) : t.bg,
    foreground: t.text,
    cursor: t.accent,
    cursorAccent: t.bg,
    selectionBackground: alpha(t.accent, 0.3),
    ...t.ansi,
  };
}

/** The CSS variables for a theme; secondary and status text is lifted to readable contrast. */
export function cssVars(t: Theme): Record<string, string> {
  // Secondary text is checked against the panel surface it sits on.
  const surface = mix(rgb(t.panel), rgb(t.bg), 0.18);
  return {
    "--bg": t.bg,
    "--panel": alpha(t.panel, 0.82),
    "--accent": t.accent,
    "--accent-dim": readable(mix(rgb(t.accent), surface, 0.4), surface, rgb(t.accent)),
    "--accent-faint": alpha(t.accent, 0.08),
    "--line": alpha(t.accent, 0.2),
    "--line-hi": alpha(t.accent, 0.45),
    "--text": t.text,
    "--muted": readable(rgb(t.muted), surface, rgb(t.text)),
    // Status colours also carry text (errors, "unsaved", upload rate), so they get the same floor.
    "--ok": readable(rgb(t.ok), surface, rgb(t.text)),
    "--warn": readable(rgb(t.warn), surface, rgb(t.text)),
    "--danger": readable(rgb(t.danger), surface, rgb(t.text)),
  };
}

/** WCAG contrast ratio of two #rrggbb colours. */
export const contrastRatio = (a: string, b: string) => contrast(rgb(a), rgb(b));

export function applyCss(t: Theme) {
  const s = document.documentElement.style;
  for (const [k, v] of Object.entries(cssVars(t))) s.setProperty(k, v);
  document.documentElement.style.colorScheme = isLight(t) ? "light" : "dark";
}
