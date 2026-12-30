import { beforeEach, describe, expect, it } from "vitest";

import { setPlatformForTests } from "../platform";
import { createFakePlatform } from "../platform/testing";
import { loadDraft, saveDraft } from "./drafts";

describe("drafts", () => {
  beforeEach(() => setPlatformForTests(createFakePlatform()));

  it("keeps each conversation's draft apart", () => {
    saveDraft("one", "hello");
    saveDraft("two", "there");
    expect(loadDraft("one")).toBe("hello");
    expect(loadDraft("two")).toBe("there");
  });

  it("forgets a draft once it is emptied", () => {
    saveDraft("one", "hello");
    saveDraft("one", "  ");
    expect(loadDraft("one")).toBe("");
  });

  it("drops the oldest drafts past the limit", () => {
    for (let index = 0; index < 40; index += 1) saveDraft(`c${index}`, "text");
    expect(loadDraft("c0")).toBe("");
    expect(loadDraft("c39")).toBe("text");
  });
});
