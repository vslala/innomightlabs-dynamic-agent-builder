import { PillSelect } from "../ui/pill-select";
import type { ChatSettings } from "../../services/agents/AgentApiService";
import type { FormInput } from "../../types/form";

interface ChatSettingsPillsProps {
  inputs: FormInput[];
  values: ChatSettings;
  onChange: (name: string, value: string) => void;
}

/** The backend's chat settings form, as compact pickers for the composer. It only sends select inputs. */
export function ChatSettingsPills({ inputs, values, onChange }: ChatSettingsPillsProps) {
  return inputs.map((input) => (
    <PillSelect
      key={input.name}
      label={input.label}
      value={values[input.name] ?? input.value ?? ""}
      options={input.options ?? []}
      onChange={(value) => onChange(input.name, value)}
    />
  ));
}
