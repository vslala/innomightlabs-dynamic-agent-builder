import { describe, expect, it } from "vitest";

import { daysLabel, purgesMore } from "./runRetention";

const on = (retention_days: number) => ({ enabled: true, retention_days });
const off = (retention_days: number) => ({ enabled: false, retention_days });

describe("purgesMore", () => {
  it("needs confirming when purging is turned on or runs are kept for less time", () => {
    expect(purgesMore(off(30), on(90))).toBe(true);
    expect(purgesMore(on(30), on(7))).toBe(true);
  });

  it("needs no confirming when nothing kept now would go", () => {
    expect(purgesMore(on(30), on(30))).toBe(false);
    expect(purgesMore(on(30), on(90))).toBe(false);
    expect(purgesMore(on(30), off(1))).toBe(false);
  });
});

describe("daysLabel", () => {
  it("reads one day in the singular", () => {
    expect([daysLabel(1), daysLabel(30)]).toEqual(["1 day", "30 days"]);
  });
});
