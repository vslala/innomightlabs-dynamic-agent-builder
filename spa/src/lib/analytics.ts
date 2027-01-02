/** Events for the Google tag, which index.html loads. It is absent in the store apps and on the invitation page. */

declare global {
  interface Window {
    gtag?: (...args: unknown[]) => void;
  }
}

/** GA4 `sign_up`, a secondary conversion: Google Ads' primary one stays Subscribe, on payment. */
export function trackSignUp(method: string): void {
  window.gtag?.("event", "sign_up", { method });
}

/** The Google Ads Subscribe conversion, once per checkout session: the success page can be reloaded. */
export function trackSubscribeConversion(sessionId: string): void {
  const key = `gads_conversion_${sessionId}`;
  if (sessionStorage.getItem(key)) return;
  sessionStorage.setItem(key, "1");
  window.gtag?.("event", "conversion", { send_to: "AW-880600478/SYbjCNTo-4odEJ7L86MD", transaction_id: sessionId });
}

/** A lead was recorded successfully, not merely a CTA click or a confirmed calendar booking. No contact details are sent. */
export function trackDiscoveryRequest(): void {
  window.gtag?.("event", "generate_lead", { lead_type: "ai_discovery_session" });
}
