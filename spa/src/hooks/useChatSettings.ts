import { useEffect, useRef, useState } from "react";
import { agentApiService, type ChatSettings } from "../services/agents/AgentApiService";
import type { FormInput } from "../types/form";

/**
 * What a chat can set over its agent's own settings. The backend says which settings there are and what each offers.
 *
 * In a conversation a change is saved as it is made. Before a conversation exists (`conversationId` undefined) it is
 * kept here until `saveTo` is called with the new one.
 */
export function useChatSettings(agentId?: string, conversationId?: string, onError?: (message: string) => void) {
  // Kept with what they were loaded for, so another chat's settings never show while this one's load.
  const key = `${agentId}/${conversationId}`;
  const [loaded, setLoaded] = useState<{ key: string; inputs: FormInput[] }>({ key: "", inputs: [] });
  const [chosen, setChosen] = useState<{ key: string; values: ChatSettings }>({ key: "", values: {} });
  const saving = useRef<Promise<void>>(Promise.resolve());
  const values = chosen.key === key ? chosen.values : {};

  useEffect(() => {
    if (!agentId) return;
    let current = true;
    agentApiService
      .getChatSettings(agentId, conversationId)
      .then((form) => current && setLoaded({ key, inputs: form.form_inputs }))
      // The chat works without them, on the agent's own settings.
      .catch((err) => console.error("Error loading chat settings:", err));
    return () => {
      current = false;
    };
  }, [agentId, conversationId, key]);

  const change = (name: string, value: string) => {
    const next = { ...values, [name]: value };
    setChosen({ key, values: next });
    if (!agentId || !conversationId) return;
    // One save at a time, so the last choice is the one kept.
    saving.current = saving.current
      .then(() => agentApiService.updateChatSettings(agentId, conversationId, next))
      .catch((err) => {
        console.error("Error saving chat settings:", err);
        setChosen({ key, values });
        onError?.("Couldn't change that setting. Please try again.");
      });
  };

  const saveTo = async (newConversationId: string) => {
    if (!agentId || Object.keys(values).length === 0) return;
    await agentApiService.updateChatSettings(agentId, newConversationId, values);
  };

  return {
    inputs: loaded.key === key ? loaded.inputs : [],
    values,
    change,
    saveTo,
    /** Resolves once every change is saved; await it before sending a message. */
    settled: () => saving.current,
  };
}
