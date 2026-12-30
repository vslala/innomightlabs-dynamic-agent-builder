import { describe, expect, it } from "vitest";

import type { ConversationResponse } from "../../../types/conversation";
import { groupByRecency } from "./recency";

const now = new Date(2026, 11, 30, 12, 0);

function conversation(id: string, updated: Date): ConversationResponse {
  return {
    conversation_id: id,
    title: id,
    description: null,
    agent_id: "a",
    created_by: "u",
    created_at: new Date(2020, 0, 1).toISOString(),
    updated_at: updated.toISOString(),
  };
}

describe("groupByRecency", () => {
  it("groups by the day last active, newest first, without empty groups", () => {
    const groups = groupByRecency(
      [
        conversation("old", new Date(2026, 5, 1)),
        conversation("morning", new Date(2026, 11, 30, 8)),
        conversation("late-yesterday", new Date(2026, 11, 29, 23, 59)),
        conversation("noon", new Date(2026, 11, 30, 11)),
      ],
      now,
    );

    expect(groups.map((group) => [group.label, group.conversations.map((c) => c.conversation_id)])).toEqual([
      ["Today", ["noon", "morning"]],
      ["Yesterday", ["late-yesterday"]],
      ["Older", ["old"]],
    ]);
  });
});
