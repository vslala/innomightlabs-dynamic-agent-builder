import { useState } from "react";
import {
  Alert,
  AlertDescription,
  Button,
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Radio,
} from "../../../components/ui";
import { leadsApiService } from "../../../services/leads";
import type { Capture, MergeChoice } from "../../../types/leads";
import { leadsErrorMessage } from "./errors";
import { answerText, captureHeadline, formatWhen } from "./leads";
import { conflictingInputs } from "./merge";
import styles from "./Leads.module.css";

interface MergeDialogProps {
  /** The lead that stays. */
  first: Capture;
  /** The lead merged into it, then removed. */
  second: Capture;
  onClose: () => void;
  onMerged: (merged: Capture, removedId: string) => void;
}

/** Nothing changes until every disagreement has a choice and the merge is confirmed. */
export function MergeDialog({ first, second, onClose, onMerged }: MergeDialogProps) {
  const [choices, setChoices] = useState<Record<string, MergeChoice>>({});
  const [merging, setMerging] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const conflicts = conflictingInputs(first, second);
  const undecided = conflicts.some((input) => !choices[input.name]);
  const describe = (capture: Capture) => `${captureHeadline(capture)} (${formatWhen(capture.created_at)})`;

  const merge = async () => {
    setMerging(true);
    setError(null);
    try {
      const merged = await leadsApiService.mergeCaptures(first.capture_id, { source_id: second.capture_id, choices });
      onMerged(merged, second.capture_id);
    } catch (err) {
      setError(leadsErrorMessage(err, "The leads couldn't be merged."));
      setMerging(false);
    }
  };

  return (
    <Dialog open onOpenChange={(open) => { if (!open && !merging) onClose(); }}>
      <DialogContent className={styles.mergeDialog}>
        <DialogHeader>
          <DialogTitle>Merge leads</DialogTitle>
          <DialogDescription>
            {describe(second)} is merged into {describe(first)} and then removed. This can't be undone.
          </DialogDescription>
        </DialogHeader>

        {conflicts.length === 0 && <p className={styles.muted}>No field has two different answers.</p>}
        {conflicts.map((input) => (
          <fieldset key={input.name} className={styles.conflict}>
            <legend>{input.label}</legend>
            {([
              ["first", `First: ${answerText(first, input)}`],
              ["second", `Second: ${answerText(second, input)}`],
              ["both", "Keep both"],
            ] as const).map(([choice, label]) => (
              <label key={choice} className={styles.choice}>
                <Radio name={`merge-${input.name}`} value={choice} checked={choices[input.name] === choice}
                  onChange={() => setChoices((current) => ({ ...current, [input.name]: choice }))} />
                <span>{label}</span>
              </label>
            ))}
          </fieldset>
        ))}

        {error && <Alert variant="error"><AlertDescription>{error}</AlertDescription></Alert>}
        <DialogFooter>
          <Button type="button" variant="outline" disabled={merging} onClick={onClose}>Cancel</Button>
          <Button type="button" disabled={merging || undecided} onClick={() => void merge()}>
            {merging ? "Merging…" : "Merge"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
