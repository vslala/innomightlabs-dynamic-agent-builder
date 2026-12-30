import type { BuilderSession } from "../../../services/builder/BuilderApiService";
import type { FormSchema } from "../../../types/form";

/** Starting points for someone facing an empty box: things Ila can build. */
export const EXAMPLE_GOALS = [
  {
    label: "Website support agent",
    goal: "Build a support agent that answers visitors' questions from my website's content, with a chat widget for my site.",
  },
  {
    label: "Lead capture",
    goal: "Collect visitors' contact details on my website with a lead form, and let an assistant answer their questions.",
  },
  {
    label: "Team knowledge assistant",
    goal: "Build an assistant my team can ask about our internal documents, which I'll upload to a knowledge base.",
  },
  {
    label: "Daily lead summary",
    goal: "Set up an automation that sends me a summary of the new leads every morning.",
  },
];

/**
 * The provider and model to start the form on: those of the last build while still offered, else the only choice
 * there is. Anything with more than one choice and no history is left for the person.
 */
export function startingModel(form: FormSchema, last: BuilderSession | undefined): Record<string, string> {
  const options = (name: string) => form.form_inputs.find((input) => input.name === name)?.options ?? [];
  const pick = (offered: string[], previous: string | null | undefined) =>
    previous && offered.includes(previous) ? previous : offered.length === 1 ? offered[0] : "";

  const provider = pick(options("agent_provider").map((option) => option.value), last?.provider);
  if (!provider) return {};
  const models = options("agent_model").filter((option) => option.group === provider).map((option) => option.value);
  return { agent_provider: provider, agent_model: pick(models, last?.provider === provider ? last.model : null) };
}
