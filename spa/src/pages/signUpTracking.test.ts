import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { trackSignUp } from "./signUpTracking";

const values = new Map<string, string>();
const gtag = vi.fn();
beforeEach(() => {
  values.clear(); gtag.mockClear();
  vi.stubGlobal("sessionStorage", {
    getItem: (k: string) => values.get(k) ?? null,
    setItem: (k: string, v: string) => values.set(k, v),
  });
  vi.stubGlobal("window", { gtag });
});
afterEach(() => vi.unstubAllGlobals());

describe("trackSignUp", () => {
  it("fires sign_up once for a new user, with method only", () => {
    const completion = { isNewUser: true, method: "google", signupEventId: "evt-1" };
    trackSignUp(completion);
    trackSignUp(completion);
    expect(gtag).toHaveBeenCalledExactlyOnceWith("event", "sign_up", { method: "google" });
  });
  it("does not fire for a returning user", () => {
    trackSignUp({ isNewUser: false, method: "google", signupEventId: "evt-2" });
    expect(gtag).not.toHaveBeenCalled();
  });
});
