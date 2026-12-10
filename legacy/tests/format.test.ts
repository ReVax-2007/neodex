import { describe, expect, it } from "vitest";
import { bytes, duration, rate } from "../src/lib/format";

describe("format", () => {
  it("bytes", () => {
    expect(bytes(0)).toBe("0 B");
    expect(bytes(1023)).toBe("1023 B");
    expect(bytes(1536)).toBe("1.5 KB");
    expect(bytes(5 * 1024 ** 3)).toBe("5.0 GB");
    expect(bytes(3 * 1024 ** 5)).toBe("3072.0 TB");
  });
  it("duration", () => {
    expect(duration(59)).toBe("0:00");
    expect(duration(3 * 3600 + 7 * 60)).toBe("3:07");
    expect(duration(13 * 86400 + 9 * 3600)).toBe("13d 9h");
  });
  it("rate", () => expect(rate(2048)).toBe("2.0 KB/s"));
});
