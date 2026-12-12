/**
 * Words shown while a turn is in flight. The backend's progress text ("Connecting to AI model...") names internals
 * people don't need, so the chat shows one of these instead and rotates through them.
 */
export const THINKING_WORDS = [
  "Thinking",
  "Pondering",
  "Mulling it over",
  "Cogitating",
  "Ruminating",
  "Noodling",
  "Percolating",
  "Musing",
  "Brewing ideas",
  "Connecting dots",
] as const;

export const THINKING_WORD_INTERVAL_MS = 2500;

/** The word for the nth tick; always "Thinking" first so a short wait never shows anything odd. */
export function thinkingWord(tick: number): string {
  return THINKING_WORDS[tick % THINKING_WORDS.length];
}
