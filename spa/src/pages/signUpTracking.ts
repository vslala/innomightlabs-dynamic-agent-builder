import type { AuthCompletion } from "../platform/types";

declare global {
  interface Window {
    gtag?: (...args: unknown[]) => void;
  }
}

/**
 * Fire the GA4 sign_up event once, only when the server says this login created the account.
 * Secondary conversion: import it in Google Ads, keep the PaymentSuccess Subscribe event primary.
 * No PII: only the OAuth method and a random server-issued dedupe id (kept in sessionStorage,
 * never sent). The one-time login code already prevents a second redemption.
 */
export function trackSignUp(completion: AuthCompletion): void {
  if (!completion.isNewUser) return;
  const key = `ga_sign_up_${completion.signupEventId ?? "once"}`;
  try {
    if (sessionStorage.getItem(key)) return;
    sessionStorage.setItem(key, "1");
  } catch {
    // Storage blocked: the one-time code still prevents a repeat redemption.
  }
  window.gtag?.("event", "sign_up", { method: completion.method ?? "oauth" });
}
