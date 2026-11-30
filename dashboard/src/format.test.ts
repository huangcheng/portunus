import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { fmtBytes, fmtUptime } from "./format.ts";

describe("fmtBytes", () => {
  it("scales through B, KiB, MiB, GiB", () => {
    assert.equal(fmtBytes(300), "300 B");
    assert.equal(fmtBytes(2048), "2 KiB");
    assert.equal(fmtBytes(48 * 1024 ** 2), "48 MiB");
    assert.equal(fmtBytes(1.5 * 1024 ** 3), "1.5 GiB");
  });

  it("never shows 1024 in a smaller unit", () => {
    assert.equal(fmtBytes(1024 ** 2 - 1), "1023 KiB");
    assert.equal(fmtBytes(1024 ** 3 - 1), "1023 MiB");
  });
});

describe("fmtUptime", () => {
  it("keeps sub-minute uptime visible", () => {
    assert.equal(fmtUptime(20), "20s");
    assert.equal(fmtUptime(0), "0s");
  });

  it("uses the two largest units", () => {
    assert.equal(fmtUptime(125), "2m");
    assert.equal(fmtUptime(2 * 3600 + 10 * 60), "2h 10m");
    assert.equal(fmtUptime(3 * 86400 + 5 * 3600), "3d 5h");
  });
});
