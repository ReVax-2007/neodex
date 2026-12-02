import { readFileSync, readdirSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseGhostty, parseItermcolors, parseThemeFile, toTheme } from "../src/lib/themeImport";
import { contrastRatio, cssVars } from "../src/lib/themes";

const fixture = (f: string) => readFileSync(new URL(`./fixtures/${f}`, import.meta.url), "utf8");

describe("theme import", () => {
  it("reads Ghostty and iTerm2 files of the same scheme alike", () => {
    const g = parseGhostty(fixture("dracula.ghostty"));
    const i = parseItermcolors(fixture("Dracula.itermcolors"));
    expect(g.bg).toBe("#282a36");
    expect(g.ansi).toHaveLength(16);
    // The two exports differ by rounding at most.
    const near = (a: string, b: string) => [1, 3, 5].every((k) => Math.abs(parseInt(a.slice(k, k + 2), 16) - parseInt(b.slice(k, k + 2), 16)) <= 2);
    expect(near(g.bg, i.bg) && near(g.fg, i.fg) && g.ansi.every((c, k) => near(c, i.ansi[k]))).toBe(true);
  });

  it("picks the format from the file name", () => {
    expect(parseThemeFile("Dracula.itermcolors", fixture("Dracula.itermcolors")).ansi).toHaveLength(16);
    expect(parseThemeFile("Dracula", fixture("dracula.ghostty")).bg).toBe("#282a36");
  });

  it("explains broken files", () => {
    expect(() => parseGhostty("background = #000000\n")).toThrow(/foreground/);
    expect(() => parseGhostty("background = #000000\nforeground = #ffffff\npalette = 0=#000000\n")).toThrow(/missing ANSI colours 1/);
  });

  it("builds a readable theme with the file's terminal colours", () => {
    const t = toTheme("ghostty:Dracula", "Dracula", parseGhostty(fixture("dracula.ghostty")));
    expect(t.group).toBe("dark");
    expect((t.ansi as Record<string, string>).brightWhite).toBe("#ffffff");
    expect(contrastRatio(t.accent, t.panel)).toBeGreaterThanOrEqual(4.5);
    expect(contrastRatio(cssVars(t)["--muted"], t.panel)).toBeGreaterThanOrEqual(4.45);
  });

  // Every theme Ghostty ships should import, when Ghostty is installed.
  const dir = "/Applications/Ghostty.app/Contents/Resources/ghostty/themes";
  let names: string[] = [];
  try { names = readdirSync(dir); } catch { /* Ghostty not installed */ }
  it.skipIf(!names.length)("imports all of Ghostty's themes", () => {
    const failed = names.filter((n) => { try { toTheme(n, n, parseGhostty(readFileSync(`${dir}/${n}`, "utf8"))); return false; } catch { return true; } });
    expect(failed).toEqual([]);
  });
});
