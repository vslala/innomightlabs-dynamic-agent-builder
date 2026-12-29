import { useCallback, useEffect, useState } from "react";
import { AlertCircle, CheckCircle, Loader2 } from "lucide-react";
import { cn } from "../../lib/utils";
import { AlertBanner, Card, CardContent, CardDescription, CardHeader, CardTitle } from "../../components/ui";
import { ConfirmationDialog } from "../../components/ui/confirmation-dialog";
import { SchemaForm } from "../../components/forms";
import type { FormSchema, FormValue } from "../../types/form";
import type { RunRetentionSettings } from "../../types/automation";
import { automationApiService } from "../../services/automations";
import { useCanManageSettings } from "../../hooks/useCanManageSettings";
import { daysLabel, purgesMore } from "./automations/runRetention";
import styles from "./Settings.module.css";

const WHAT_IS_DELETED =
  "A purged run is deleted with its conversation, images and the files it saved to Artifacts. This can't be undone. " +
  "Your automations themselves are kept.";

/** The account's purge policy for automation runs. Admins change it; it covers every member's automations. */
export function AutomationRunRetentionCard() {
  const canManage = useCanManageSettings() === true;
  const [settings, setSettings] = useState<RunRetentionSettings | null>(null);
  const [schema, setSchema] = useState<FormSchema | null>(null);
  const [unconfirmed, setUnconfirmed] = useState<RunRetentionSettings | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const [loadedSettings, loadedSchema] = await Promise.all([
        automationApiService.getRunRetention(),
        automationApiService.getRunRetentionForm(),
      ]);
      setSettings(loadedSettings);
      setSchema(loadedSchema);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed to load run retention settings. Please try again.");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const save = async (next: RunRetentionSettings) => {
    setSaving(true);
    setError(null);
    try {
      await automationApiService.saveRunRetention(next);
      await load();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed to save run retention settings. Please try again.");
    } finally {
      setSaving(false);
      setUnconfirmed(null);
    }
  };

  const submit = async (data: Record<string, FormValue>) => {
    const next = { enabled: data.enabled === "true", retention_days: Number(data.retention_days) };
    if (settings && purgesMore(settings, next)) setUnconfirmed(next);
    else await save(next);
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle>Automation Run Retention</CardTitle>
        <CardDescription>
          Purges automation runs a set number of days after they finish. Off by default: every run is kept.
        </CardDescription>
      </CardHeader>
      <CardContent>
        {error && <AlertBanner message={error} variant="error" />}
        {loading ? (
          <div className={styles.loadingRow}>
            <Loader2 className={styles.sectionLoadingSpinner} />
          </div>
        ) : settings && schema ? (
          <div className={styles.formSection}>
            <div className={styles.statusRow}>
              {settings.enabled ? (
                <CheckCircle className={cn(styles.statusIcon, styles.statusIconSuccess)} />
              ) : (
                <AlertCircle className={styles.statusIcon} />
              )}
              <p className={styles.mutedText}>
                {settings.enabled
                  ? `On. Runs are purged ${daysLabel(settings.retention_days)} after they finish.`
                  : "Off. Every run is kept."}
              </p>
            </div>
            {canManage ? (
              <>
                <SchemaForm
                  key={`${settings.enabled}-${settings.retention_days}`}
                  schema={schema}
                  onSubmit={submit}
                  submitLabel="Save Run Retention"
                  isLoading={saving}
                />
                <p className={styles.mutedText}>{WHAT_IS_DELETED}</p>
              </>
            ) : (
              <p className={styles.mutedText}>Your account&apos;s admins manage this.</p>
            )}
          </div>
        ) : (
          <p className={styles.mutedText}>Run retention settings are unavailable.</p>
        )}
      </CardContent>
      <ConfirmationDialog
        open={unconfirmed !== null}
        onOpenChange={(open) => !open && setUnconfirmed(null)}
        title={`Purge runs older than ${daysLabel(unconfirmed?.retention_days ?? 0)}?`}
        description={`Runs that finished longer ago than this, including existing ones, will be purged. ${WHAT_IS_DELETED}`}
        confirmText="Turn on purging"
        variant="destructive"
        loading={saving}
        loadingText="Saving..."
        onConfirm={() => (unconfirmed ? save(unconfirmed) : undefined)}
      />
    </Card>
  );
}
