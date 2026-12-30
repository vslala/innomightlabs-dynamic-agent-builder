import { describe, expect, it } from "vitest";
import type { BuilderSession } from "../../../services/builder/BuilderApiService";
import type { FormSchema, SelectOption } from "../../../types/form";
import { startingModel } from "./buildStart";

const option = (value: string, group?: string): SelectOption => ({ value, label: value, group });

const form = (providers: SelectOption[], models: SelectOption[]): FormSchema =>
  ({
    form_inputs: [
      { name: "agent_provider", options: providers },
      { name: "agent_model", options: models },
    ],
  }) as FormSchema;

const two = form(
  [option("Bedrock"), option("Ollama")],
  [option("claude", "Bedrock"), option("llama", "Ollama"), option("qwen", "Ollama")],
);

const session = (provider: string, model: string) => ({ provider, model }) as BuilderSession;

describe("startingModel", () => {
  it("uses the last build's provider and model", () => {
    expect(startingModel(two, session("Ollama", "qwen"))).toEqual({ agent_provider: "Ollama", agent_model: "qwen" });
  });

  it("fills in the only choice there is", () => {
    const one = form([option("Bedrock")], [option("claude", "Bedrock")]);
    expect(startingModel(one, undefined)).toEqual({ agent_provider: "Bedrock", agent_model: "claude" });
  });

  it("chooses nothing for the person when there are several and no history", () => {
    expect(startingModel(two, undefined)).toEqual({});
  });

  it("drops a model that is no longer offered", () => {
    expect(startingModel(two, session("Ollama", "gone"))).toEqual({ agent_provider: "Ollama", agent_model: "" });
    expect(startingModel(two, session("Gone", "qwen"))).toEqual({});
  });
});
