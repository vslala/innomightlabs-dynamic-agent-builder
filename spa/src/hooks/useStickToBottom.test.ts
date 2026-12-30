import { describe, expect, it } from "vitest";

import { followsAfterScroll } from "./useStickToBottom";

describe("followsAfterScroll", () => {
  it("lets go on the smallest scroll up, even close to the bottom", () => {
    expect(followsAfterScroll(true, true, 20)).toBe(false);
  });

  it("follows again once the reader is back near the bottom", () => {
    expect(followsAfterScroll(false, false, 60)).toBe(true);
    expect(followsAfterScroll(false, false, 400)).toBe(false);
  });

  it("stays with a smooth scroll on its way down", () => {
    expect(followsAfterScroll(true, false, 900)).toBe(true);
  });

  it("counts the very bottom as following, however it was reached", () => {
    expect(followsAfterScroll(false, true, 0)).toBe(true);
  });
});
