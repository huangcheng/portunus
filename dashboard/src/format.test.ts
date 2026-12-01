import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { fmtAge, fmtBytes, fmtDurationMs, fmtUptime } from "./format.ts";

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

describe("fmtAge", () => {
  it("formats second, minute, hour, and day boundaries", () => {
    assert.equal(fmtAge(-3), "0s ago");
    assert.equal(fmtAge(59), "59s ago");
    assert.equal(fmtAge(60), "1m ago");
    assert.equal(fmtAge(125), "2m 5s ago");
    assert.equal(fmtAge(3600), "1h ago");
    assert.equal(fmtAge(3660), "1h 1m ago");
    assert.equal(fmtAge(86400), "1d ago");
    assert.equal(fmtAge(86400 + 7200), "1d 2h ago");
  });
});

describe("fmtDurationMs", () => {
  it("formats sub-10ms, ms, and second durations without rounding past unit boundaries", () => {
    assert.equal(fmtDurationMs(-2), "0.0 ms");
    assert.equal(fmtDurationMs(4.26), "4.3 ms");
    assert.equal(fmtDurationMs(9.96), "10 ms");
    assert.equal(fmtDurationMs(42.4), "42 ms");
    assert.equal(fmtDurationMs(999.6), "1.00s");
    assert.equal(fmtDurationMs(1250), "1.25s");
  });
});
