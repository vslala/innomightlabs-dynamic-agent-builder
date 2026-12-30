import type { PurgedRunCount, RunRetentionSettings } from "../../../types/automation";

export const daysLabel = (count: number) => (count === 1 ? "1 day" : `${count} days`);

/** "10 runs removed in the last 30 days, 42 in total.", or null when retention has never removed one. */
export function purgedRunsNote(purged: PurgedRunCount | null): string | null {
  if (!purged?.removed_total) return null;
  const { days, removed, removed_total } = purged;
  const recent = `${removed === 1 ? "1 run" : `${removed} runs`} removed in the last ${daysLabel(days)}`;
  return removed_total > removed ? `${recent}, ${removed_total} in total.` : `${recent}.`;
}

/** Whether saving `next` would purge runs that `current` keeps, which needs confirming. */
export function purgesMore(current: RunRetentionSettings, next: RunRetentionSettings): boolean {
  return next.enabled && (!current.enabled || next.retention_days < current.retention_days);
}
