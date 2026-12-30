/**
 * Unsent messages, kept per conversation so a reload or a visit to another page doesn't lose what was being typed.
 */

import { platform } from "../platform";

const STORAGE_KEY = "chat:drafts";
/** The least recently typed drafts are dropped past this, so the stored value stays small. */
const MAX_DRAFTS = 30;

function readDrafts(): Record<string, string> {
  try {
    return JSON.parse(platform().storage.get(STORAGE_KEY) ?? "{}") as Record<string, string>;
  } catch {
    return {};
  }
}

export function loadDraft(id: string | undefined): string {
  return (id && readDrafts()[id]) || "";
}

export function saveDraft(id: string | undefined, text: string): void {
  if (!id) return;
  const drafts = readDrafts();
  // Reinserted rather than updated, so insertion order is recency
  delete drafts[id];
  if (text.trim()) drafts[id] = text;
  const kept = Object.entries(drafts).slice(-MAX_DRAFTS);
  if (kept.length === 0) platform().storage.remove(STORAGE_KEY);
  else platform().storage.set(STORAGE_KEY, JSON.stringify(Object.fromEntries(kept)));
}
