import { beforeEach, describe, expect, it, vi } from "vitest";
import { useChatSettings as chatSettingsHook } from "./useChatSettings";
import { agentApiService } from "../services/agents/AgentApiService";

const hooks = vi.hoisted(() => ({ states: [] as unknown[], refs: [] as { current: unknown }[], state: 0, ref: 0 }));
vi.mock("react", () => ({
  useEffect: (effect: () => void) => effect(),
  useState: (initial: unknown) => {
    const index = hooks.state++;
    if (!(index in hooks.states)) hooks.states[index] = initial;
    return [hooks.states[index], (value: unknown) => { hooks.states[index] = value; }];
  },
  useRef: (initial: unknown) => (hooks.refs[hooks.ref++] ??= { current: initial }),
}));
vi.mock("../services/agents/AgentApiService", () => ({
  agentApiService: { getChatSettings: vi.fn(), updateChatSettings: vi.fn() },
}));

const input = { input_type: "select" as const, name: "reasoning_effort", label: "Reasoning effort" };
const onError = vi.fn();

function render(agentId?: string, conversationId?: string) {
  hooks.state = 0;
  hooks.ref = 0;
  return chatSettingsHook(agentId, conversationId, onError);
}

/** Renders, lets the load finish, and renders again with what it loaded. */
async function loaded(agentId: string, conversationId?: string) {
  render(agentId, conversationId);
  await Promise.resolve();
  return render(agentId, conversationId);
}

beforeEach(() => {
  hooks.states = [];
  hooks.refs = [];
  vi.clearAllMocks();
  vi.mocked(agentApiService.getChatSettings).mockResolvedValue({
    form_name: "Chat Settings",
    submit_path: "",
    form_inputs: [input],
  });
  vi.mocked(agentApiService.updateChatSettings).mockResolvedValue();
  vi.spyOn(console, "error").mockImplementation(() => {});
});

describe("useChatSettings", () => {
  it("saves a change in a conversation, and keeps the order of changes", async () => {
    const settings = await loaded("a", "c");
    expect(settings.inputs).toEqual([input]);

    settings.change("reasoning_effort", "low");
    const latest = render("a", "c");
    latest.change("reasoning_effort", "high");
    await latest.settled();

    expect(vi.mocked(agentApiService.updateChatSettings).mock.calls).toEqual([
      ["a", "c", { reasoning_effort: "low" }],
      ["a", "c", { reasoning_effort: "high" }],
    ]);
  });

  it("goes back to what it showed when a save fails", async () => {
    vi.mocked(agentApiService.updateChatSettings).mockRejectedValue(new Error("offline"));
    const settings = await loaded("a", "c");

    settings.change("reasoning_effort", "high");
    await settings.settled();

    expect(render("a", "c").values).toEqual({});
    expect(onError).toHaveBeenCalledOnce();
  });

  it("keeps a new chat's choice until the conversation exists", async () => {
    (await loaded("a")).change("reasoning_effort", "high");
    expect(agentApiService.updateChatSettings).not.toHaveBeenCalled();

    await render("a").saveTo("new");

    expect(agentApiService.updateChatSettings).toHaveBeenCalledWith("a", "new", { reasoning_effort: "high" });
  });

  it("saves nothing for a new chat left alone", async () => {
    await (await loaded("a")).saveTo("new");

    expect(agentApiService.updateChatSettings).not.toHaveBeenCalled();
  });

  it("never shows one agent's settings or choice for another", async () => {
    (await loaded("a")).change("reasoning_effort", "high");

    const other = render("b");

    expect(other.inputs).toEqual([]);
    expect(other.values).toEqual({});
  });
});
