import { Check, X } from "lucide-react";
import type { IlaStep } from "./ilaStatus";
import styles from "./IlaWorking.module.css";
import { useHeldLabel } from "./useHeldLabel";

interface IlaWorkingProps {
  /** What she is doing now; absent once the turn has moved on to her reply. */
  label: string | null;
  /** The tool calls she has finished this turn, shown above the live line. */
  steps?: IlaStep[];
}

/**
 * What Ila is doing: the tool calls she has finished, as a short trace with a tick each, then what she is doing
 * right now as one breathing line. It is the widget's "Using a tool…" in the style of ChatGPT and Claude.
 */
export function IlaWorking({ label, steps = [] }: IlaWorkingProps) {
  return (
    <div className={styles.working} role="status" aria-live="polite">
      {steps.length > 0 && (
        <ul className={styles.steps}>
          {steps.map((step) => (
            <li key={step.id} className={styles.step} data-failed={step.failed || undefined}>
              {step.failed ? <X aria-label="Failed" /> : <Check aria-label="Done" />}
              <span>{step.label}</span>
            </li>
          ))}
        </ul>
      )}
      {label && <LiveLine label={label} />}
    </div>
  );
}

function LiveLine({ label }: { label: string }) {
  const shown = useHeldLabel(label);
  return (
    <div className={styles.line}>
      <span className={styles.pulse} aria-hidden="true" />
      <span key={shown} className={styles.label}>
        {shown}
      </span>
    </div>
  );
}
