import { readFileSync } from "node:fs";
import { expect, it } from "vitest";
import { ACTIONS } from "../src/lib/defaultBindings";
import { parseShortcut } from "../src/lib/keys";

it("matches the core's action table, and every shortcut parses", () => {
  const rust = readFileSync(new URL("../src-tauri/src/keys.rs", import.meta.url), "utf8").split("pub const ACTIONS")[1].split("];")[0];
  const fromRust = [...rust.matchAll(/\("([a-z-]+)", "([^"]+)", "([^"]*)"\)/g)].map((m) => ({ id: m[1], label: m[2], keys: m[3] }));
  expect(ACTIONS).toEqual(fromRust);
  for (const a of ACTIONS.filter((x) => x.keys)) expect(parseShortcut(a.keys), a.keys).not.toBeNull();
});
