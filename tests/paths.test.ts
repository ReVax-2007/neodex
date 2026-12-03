import { describe, expect, it } from "vitest";
import { findPaths, resolvePath } from "../src/lib/paths";

const paths = (s: string) => findPaths(s).map((f) => [f.path, f.line, s.slice(f.start, f.end)]);

describe("findPaths", () => {
  it("finds paths with and without line numbers", () => {
    expect(paths("src/lib/foo.ts:42:7: error TS2304")).toEqual([["src/lib/foo.ts", 42, "src/lib/foo.ts:42:7"]]);
    expect(paths(" M README.md")).toEqual([["README.md", undefined, "README.md"]]);
    expect(paths("see ~/notes/todo.md, then /etc/hosts.")).toEqual([
      ["~/notes/todo.md", undefined, "~/notes/todo.md"],
      ["/etc/hosts", undefined, "/etc/hosts"],
    ]);
  });

  it("skips words, versions, flags and URLs", () => {
    expect(paths("hello world 1.2.3 --force -rf . ..")).toEqual([]);
    expect(paths("open https://example.com/a/b.html now")).toEqual([]);
    expect(paths("git@github.com:me/repo.git")).toEqual([["git@github.com", undefined, "git@github.com"]]);
  });
});

describe("resolvePath", () => {
  it("resolves against the pane folder and home", () => {
    expect(resolvePath("src/a.ts", "/Users/me/p", "/Users/me")).toBe("/Users/me/p/src/a.ts");
    expect(resolvePath("../b.md", "/Users/me/p/", "/Users/me")).toBe("/Users/me/b.md");
    expect(resolvePath("~/x", "/tmp", "/Users/me")).toBe("/Users/me/x");
    expect(resolvePath("/etc/./hosts", "/tmp", "/Users/me")).toBe("/etc/hosts");
  });
});
