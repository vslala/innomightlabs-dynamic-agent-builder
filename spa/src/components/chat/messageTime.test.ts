import { describe, expect, it } from "vitest";

import { formatMessageTime } from "./messageTime";

const now = new Date(2026, 11, 30, 15, 0);

describe("formatMessageTime", () => {
  it("shows only the time for a message sent today", () => {
    const sent = new Date(2026, 11, 30, 9, 5);
    expect(formatMessageTime(sent.toISOString(), now)).toBe(
      sent.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }),
    );
  });

  it("adds the date for an older message, and the year once it differs", () => {
    expect(formatMessageTime(new Date(2026, 11, 1, 9, 5).toISOString(), now)).toMatch(/1/);
    expect(formatMessageTime(new Date(2024, 2, 1, 9, 5).toISOString(), now)).toMatch(/2024/);
  });

  it("shows nothing for a timestamp it can't read", () => {
    expect(formatMessageTime("not a date", now)).toBe("");
  });
});
