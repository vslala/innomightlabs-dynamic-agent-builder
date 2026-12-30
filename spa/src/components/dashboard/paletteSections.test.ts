import { describe, expect, it } from "vitest";
import type { AgentResponse } from "../../services/agents/AgentApiService";
import type { ConversationResponse } from "../../types/conversation";
import { paletteSections, type PaletteSources } from "./paletteSections";

const agent = (id: string, name: string, extra: Partial<AgentResponse> = {}) =>
  ({
    agent_id: id,
    agent_name: name,
    agent_persona: "Helps out",
    agent_provider: "Bedrock",
    created_at: "2026-01-01T00:00:00Z",
    ...extra,
  }) as AgentResponse;

const chat = (id: string, title: string, agentId = "a1") =>
  ({ conversation_id: id, title, agent_id: agentId, created_at: "2026-01-01T00:00:00Z" }) as ConversationResponse;

const sources: PaletteSources = {
  agents: [
    agent("a1", "Support Sage", { last_used_at: "2026-02-01T00:00:00Z" }),
    agent("a2", "Knowledge Keeper"),
  ],
  favorites: new Set(["a2"]),
  conversations: Array.from({ length: 8 }, (_, i) => chat(`c${i}`, i === 7 ? "Refund policy" : `Chat ${i}`)),
};

const summary = (query: string) =>
  Object.fromEntries(paletteSections(query, sources).map((s) => [s.heading, s.items.map((item) => item.label)]));

describe("paletteSections", () => {
  it("offers actions, favorites, recent work and pages before anything is typed", () => {
    const shown = summary("");
    expect(Object.keys(shown)).toEqual(["Actions", "Favorite agents", "Recent agents", "Recent chats", "Go to"]);
    expect(shown["Favorite agents"]).toEqual(["Knowledge Keeper"]);
    expect(shown["Recent agents"]).toEqual(["Support Sage"]);
    expect(shown["Recent chats"]).toHaveLength(5);
    expect(shown["Go to"]).toContain("Settings");
  });

  it("finds a chat by any part of its title, with the agent's name beside it", () => {
    const [chats] = paletteSections("fund", sources);
    expect(chats).toMatchObject({
      heading: "Chats",
      items: [{ label: "Refund policy", detail: "Support Sage", to: "/dashboard/conversations/c7" }],
    });
  });

  it("matches pages and actions from the start of a word only", () => {
    expect(summary("know")).toEqual({ "Go to": ["Knowledge Bases"], Agents: ["Knowledge Keeper"] });
    expect(summary("new ch")["Go to"]).toEqual(["New chat"]);
    expect(summary("ettings")).toEqual({});
  });

  it("returns nothing when nothing matches", () => {
    expect(paletteSections("zzzz", sources)).toEqual([]);
  });
});
