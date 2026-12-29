import type { RunRetentionSettings } from "../../../types/automation";

export const daysLabel = (count: number) => (count === 1 ? "1 day" : `${count} days`);

/** Whether saving `next` would purge runs that `current` keeps, which needs confirming. */
export function purgesMore(current: RunRetentionSettings, next: RunRetentionSettings): boolean {
  return next.enabled && (!current.enabled || next.retention_days < current.retention_days);
}
