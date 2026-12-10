import { describe, expect, it } from "vitest";
import { THEMES, THEME_GROUPS, contrastRatio, cssVars, isLight, terminalTheme } from "../src/lib/themes";

// Small UI text must stay readable in every theme (WCAG AA is 4.5:1).
const AA = 4.5;
const solid = (t: (typeof THEMES)[number]) => t.panel;

describe("themes", () => {
  it("have unique ids and a known group", () => {
    expect(new Set(THEMES.map((t) => t.id)).size).toBe(THEMES.length);
    const groups = THEME_GROUPS.map((g) => g.id) as string[];
    for (const t of THEMES) expect(groups).toContain(t.group);
  });

  it.each(THEMES.map((t) => [t.id, t] as const))("%s: UI text is readable", (_, t) => {
    const v = cssVars(t);
    for (const key of ["--text", "--accent", "--accent-dim", "--muted", "--ok", "--warn", "--danger"]) {
      const c = key === "--text" ? t.text : key === "--accent" ? t.accent : v[key];
      expect(contrastRatio(c, solid(t)), `${key} ${c} on ${t.panel}`).toBeGreaterThanOrEqual(AA - 0.05);
    }
  });

  it("light themes are detected from the background", () => {
    expect(THEMES.filter(isLight).map((t) => t.id).sort()).toEqual(
      THEMES.filter((t) => t.group === "light" || t.id === "paper").map((t) => t.id).sort(),
    );
  });

  it("classic schemes carry all 16 ANSI colours", () => {
    const names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"];
    const all = [...names, ...names.map((n) => "bright" + n[0].toUpperCase() + n.slice(1))];
    for (const t of THEMES.filter((t) => t.group !== "neodex")) {
      const term = terminalTheme(t) as Record<string, string>;
      for (const n of all) expect(term[n], `${t.id} ${n}`).toMatch(/^#[0-9a-f]{6}$/i);
    }
  });
});
