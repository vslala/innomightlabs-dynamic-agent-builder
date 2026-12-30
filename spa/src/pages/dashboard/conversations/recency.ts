import type { ConversationResponse } from "../../../types/conversation";

export interface ConversationGroup {
  label: string;
  conversations: ConversationResponse[];
}

const DAY_MS = 24 * 60 * 60 * 1000;

const lastActivity = (conversation: ConversationResponse) =>
  new Date(conversation.updated_at ?? conversation.created_at).getTime();

/** Conversations under "Today", "Yesterday" and so on, newest first. Empty groups are left out. */
export function groupByRecency(conversations: ConversationResponse[], now: Date = new Date()): ConversationGroup[] {
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const buckets = [
    { label: "Today", since: today },
    { label: "Yesterday", since: today - DAY_MS },
    { label: "Previous 7 days", since: today - 7 * DAY_MS },
    { label: "Previous 30 days", since: today - 30 * DAY_MS },
    { label: "Older", since: -Infinity },
  ].map((bucket) => ({ ...bucket, conversations: [] as ConversationResponse[] }));

  for (const conversation of [...conversations].sort((a, b) => lastActivity(b) - lastActivity(a))) {
    buckets.find((bucket) => lastActivity(conversation) >= bucket.since)?.conversations.push(conversation);
  }
  return buckets
    .filter((bucket) => bucket.conversations.length > 0)
    .map(({ label, conversations }) => ({ label, conversations }));
}
