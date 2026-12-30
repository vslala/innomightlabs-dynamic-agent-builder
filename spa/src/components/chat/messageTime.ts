/** When a message was sent, as short as it can be while still unambiguous: the date is left off for today's. */
export function formatMessageTime(createdAt: string, now: Date = new Date()): string {
  const sent = new Date(createdAt);
  if (Number.isNaN(sent.getTime())) return "";
  const time = sent.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  if (sent.toDateString() === now.toDateString()) return time;
  const date = sent.toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    year: sent.getFullYear() === now.getFullYear() ? undefined : "numeric",
  });
  return `${date}, ${time}`;
}
