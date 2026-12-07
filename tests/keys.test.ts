import { describe, expect, it } from "vitest";
import { compile, glyphs, lookup, parseShortcut } from "../src/lib/keys";

const ev = (code: string, mods: Partial<Record<"metaKey" | "ctrlKey" | "altKey" | "shiftKey", boolean>> = {}) =>
  ({ code, metaKey: false, ctrlKey: false, altKey: false, shiftKey: false, ...mods }) as KeyboardEvent;

describe("shortcuts", () => {
  it("parses menu-style text", () => {
    expect(parseShortcut("CmdOrCtrl+Shift+D")).toEqual({ meta: true, ctrl: false, alt: false, shift: true, code: "KeyD" });
    expect(parseShortcut("Ctrl+`")?.code).toBe("Backquote");
    expect(parseShortcut("Cmd+Alt+Left")?.code).toBe("ArrowLeft");
    expect(parseShortcut("CmdOrCtrl+Ctrl+0")).toMatchObject({ meta: true, ctrl: true, code: "Digit0" });
    expect(parseShortcut("Cmd+Shift+Enter")?.code).toBe("Enter");
    expect(parseShortcut("Hyper+X")).toBeNull();
    expect(parseShortcut("Cmd+Nope")).toBeNull();
  });

  it("matches exact modifiers by physical key", () => {
    const b = compile([{ keys: "CmdOrCtrl+Shift+]", action: "next-tab" }, { keys: "CmdOrCtrl+]", action: "next-pane" }, { keys: "Cmd+Left", action: "text:\u0001" }]);
    expect(lookup(ev("BracketRight", { metaKey: true, shiftKey: true }), b)).toBe("next-tab");
    expect(lookup(ev("BracketRight", { metaKey: true }), b)).toBe("next-pane");
    expect(lookup(ev("ArrowLeft", { metaKey: true }), b)).toBe("text:\u0001");
    expect(lookup(ev("ArrowLeft", { metaKey: true, altKey: true }), b)).toBeNull();
  });

  it("shows hints as glyphs", () => {
    expect(glyphs("CmdOrCtrl+Shift+D")).toBe("⇧⌘D");
    expect(glyphs("CmdOrCtrl+Ctrl+Left")).toBe("⌃⌘←");
  });
});
