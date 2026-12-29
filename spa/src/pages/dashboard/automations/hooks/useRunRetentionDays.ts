import { useEffect, useState } from "react";

import { automationApiService } from "../../../../services/automations";

/** How many days the account keeps a finished run, or null while every run is kept (or that isn't known). */
export function useRunRetentionDays(): number | null {
  const [days, setDays] = useState<number | null>(null);

  useEffect(() => {
    let mounted = true;
    void automationApiService
      .getRunRetention()
      .then((retention) => {
        if (mounted) setDays(retention.enabled ? retention.retention_days : null);
      })
      // Only a note in the runs list depends on this, so a failure just leaves it out
      .catch(() => undefined);
    return () => {
      mounted = false;
    };
  }, []);

  return days;
}
