import { useCallback, useState, type SetStateAction } from "react";

import { loadDraft, saveDraft } from "../lib/drafts";

/** A composer's text, remembered under `id` until it is sent or cleared. */
export function useDraft(id: string | undefined) {
  const [draft, setDraft] = useState(() => ({ id, text: loadDraft(id) }));
  // Another conversation in the same page instance: swap drafts during render, before the old text can show in it
  if (draft.id !== id) setDraft({ id, text: loadDraft(id) });

  const setText = useCallback((next: SetStateAction<string>) => {
    setDraft((current) => {
      const text = typeof next === "function" ? next(current.text) : next;
      saveDraft(current.id, text);
      return { ...current, text };
    });
  }, []);

  return [draft.text, setText] as const;
}
