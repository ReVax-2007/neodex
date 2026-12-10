import { describe, expect, it } from "vitest";
import { ligatureRanges } from "../src/lib/ligatures";

describe("ligatureRanges", () => {
  it("joins the longest sequence and doesn't overlap", () => {
    expect(ligatureRanges("a === b")).toEqual([[2, 5]]);
    expect(ligatureRanges("x => y != z")).toEqual([[2, 4], [7, 9]]);
    expect(ligatureRanges("<!-- c -->")).toEqual([[0, 4], [7, 10]]);
  });
  it("leaves plain text alone", () => {
    expect(ligatureRanges("ls -la /tmp")).toEqual([]);
    expect(ligatureRanges("")).toEqual([]);
  });
});
