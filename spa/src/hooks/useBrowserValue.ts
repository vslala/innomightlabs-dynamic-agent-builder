import { useSyncExternalStore } from "react";

/** None of these values change by themselves: they are read again whenever the component renders. */
const subscribe = () => () => {};

/**
 * A value only the visitor's browser knows: their session, their clock, or simply that the app is running.
 * The public pages are prerendered with `prerendered`; React hydrates with that too, so the HTML matches, and
 * then renders again with what `read` returns. `read` must return a primitive, or the same object each time.
 */
export function useBrowserValue<T>(read: () => T, prerendered: T): T {
  return useSyncExternalStore(subscribe, read, () => prerendered);
}
