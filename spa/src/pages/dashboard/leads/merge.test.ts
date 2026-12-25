import { describe, expect, it } from "vitest";
import type { Capture } from "../../../types/leads";
import { canMerge, conflictingInputs } from "./merge";

const lead: Capture = {
  capture_id: "lead-1", account_id: "account-1", form_id: "form-1", form_name: "Quote",
  form_inputs: [
    { input_type: "text", name: "name", label: "Name" },
    { input_type: "text", name: "budget", label: "Budget" },
    { input_type: "choice", name: "topics", label: "Topics" },
  ],
  answers: { name: "Jane", budget: "100", topics: ["a", "b"] }, files: [], agent_id: "agent-1",
  actor_kind: "visitor", actor_id: "visitor-1", source: "widget", status: "new", created_at: "2026-11-03T10:00:00Z",
};
const other: Capture = { ...lead, capture_id: "lead-2", answers: { name: "Jane", budget: "250", topics: ["b", "a"] } };

describe("merging leads", () => {
  it("offers only another lead of the same form and kind", () => {
    expect(canMerge(lead, other)).toBe(true);
    expect(canMerge(lead, lead)).toBe(false);
    expect(canMerge(lead, { ...other, form_id: "form-2" })).toBe(false);
    expect(canMerge({ ...lead, form_id: null }, { ...other, form_id: null })).toBe(false);
    expect(canMerge(lead, { ...other, source: "dashboard" })).toBe(false);
  });

  it("asks only about fields answered differently", () => {
    expect(conflictingInputs(lead, other).map((input) => input.name)).toEqual(["budget"]);
    expect(conflictingInputs(lead, { ...other, answers: {} })).toEqual([]);
  });
});
