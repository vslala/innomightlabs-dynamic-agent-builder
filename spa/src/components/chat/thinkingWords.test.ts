import { describe, expect, it } from "vitest";
import { THINKING_WORDS, thinkingWord } from "./thinkingWords";

describe("thinkingWord", () => {
  it("starts with Thinking and wraps around", () => {
    expect(thinkingWord(0)).toBe("Thinking");
    expect(thinkingWord(THINKING_WORDS.length)).toBe("Thinking");
    expect(thinkingWord(1)).toBe(THINKING_WORDS[1]);
  });
});
