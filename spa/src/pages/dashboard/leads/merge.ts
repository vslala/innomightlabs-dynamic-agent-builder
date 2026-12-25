import type { FormInput } from "../../../types/form";
import type { Capture, CaptureAnswer } from "../../../types/leads";

/** Mirrors api/src/leads/merge.py, which decides the result; this only knows what to ask before sending. */

export function canMerge(first: Capture, second: Capture): boolean {
  return first.capture_id !== second.capture_id
    && Boolean(first.form_id)
    && first.form_id === second.form_id
    && (first.source === "dashboard") === (second.source === "dashboard");
}

/** The fields both leads answered, differently. */
export function conflictingInputs(first: Capture, second: Capture): FormInput[] {
  return first.form_inputs.filter((input) => {
    const mine = first.answers[input.name];
    const theirs = second.answers[input.name];
    return !isBlank(mine) && !isBlank(theirs) && comparable(mine) !== comparable(theirs);
  });
}

function isBlank(answer: CaptureAnswer | undefined): boolean {
  return answer === undefined || answer.length === 0;
}

function comparable(answer: CaptureAnswer): string {
  return JSON.stringify(Array.isArray(answer) ? [...answer].sort() : answer);
}
