import { describe, expect, it } from "vitest";
import { glob, matchProfile, sshHost } from "../src/lib/profiles";

describe("profiles", () => {
  it("globs", () => {
    expect(glob("prod-*", "prod-db1")).toBe(true);
    expect(glob("*.example.com", "a.example.com")).toBe(true);
    expect(glob("*.example.com", "example.com")).toBe(false);
    expect(glob("~/work/*", "~/work/client/api")).toBe(true);
  });

  it("finds the ssh destination", () => {
    expect(sshHost(["ssh", "prod-db"])).toBe("prod-db");
    expect(sshHost(["ssh", "-p", "2222", "-i", "~/.ssh/k", "me@prod-db"])).toBe("prod-db");
    expect(sshHost(["/usr/bin/ssh", "-vA", "ssh://me@host.example.com:22"])).toBe("host.example.com");
    expect(sshHost(["ssh", "-p2222", "user@[::1]"])).toBe("::1");
    expect(sshHost(["vim", "prod-db"])).toBeNull();
    expect(sshHost(["ssh"])).toBeNull();
  });

  it("prefers host matches, then folders", () => {
    const ps = [{ name: "work", dir: "~/work/*", theme: "nord" }, { name: "prod", host: "prod-*", theme: "crimson" }];
    expect(matchProfile(ps, { cwd: "/Users/me/work/api", host: "prod-db", home: "/Users/me" })?.name).toBe("prod");
    expect(matchProfile(ps, { cwd: "/Users/me/work/api", host: null, home: "/Users/me" })?.name).toBe("work");
    expect(matchProfile(ps, { cwd: "/tmp", host: "staging", home: "/Users/me" })).toBeNull();
  });
});
