import { describe, expect, it } from "vitest";

import { daysLabel, purgedRunsNote, purgesMore } from "./runRetention";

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

describe("purgedRunsNote", () => {
  const note = (removed: number, removed_total: number) => purgedRunsNote({ days: 30, removed, removed_total });

  it("says how many went in the period, and the total when it is more", () => {
    expect(note(10, 10)).toBe("10 runs removed in the last 30 days.");
    expect(note(1, 42)).toBe("1 run removed in the last 30 days, 42 in total.");
    expect(note(0, 5)).toBe("0 runs removed in the last 30 days, 5 in total.");
  });

  it("says nothing until a run has been removed", () => {
    expect(note(0, 0)).toBeNull();
    expect(purgedRunsNote(null)).toBeNull();
  });
});
