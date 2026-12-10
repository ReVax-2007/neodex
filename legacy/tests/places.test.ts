import { afterEach, describe, expect, it, vi } from "vitest";
import { frequent, places, togglePin, visit } from "../src/lib/places.svelte";

afterEach(() => { places.visits = {}; places.pinned = []; vi.useRealTimers(); });

describe("frequent folders", () => {
  it("ranks by visits weighted by recency, leaving out pinned, / and home", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 0, 1));
    for (let i = 0; i < 6; i++) visit("/old");          // 6 visits, a month ago by the end
    vi.setSystemTime(new Date(2026, 1, 1));
    for (let i = 0; i < 2; i++) visit("/recent");       // 2 visits, just now
    visit("/"); visit("/Users/me"); visit("/pinned");
    togglePin("/pinned");
    // /old: 6 × 0.25 = 1.5; /recent: 2 × 4 = 8
    expect(frequent(8, "/Users/me")).toEqual(["/recent", "/old"]);
  });

  it("keeps at most 300 folders", () => {
    for (let i = 0; i < 305; i++) visit(`/d${i}`);
    expect(Object.keys(places.visits)).toHaveLength(300);
  });
});
