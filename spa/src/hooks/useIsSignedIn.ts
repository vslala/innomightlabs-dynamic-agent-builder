import { useSyncExternalStore } from "react";

import { authService } from "../services/auth";

/** Signing in or out is followed by a navigation, which renders again: nothing to listen for. */
const subscribe = () => () => {};

/**
 * Whether someone is signed in, for pages that are prerendered. The prerendered HTML is signed out, and React
 * switches to the browser's answer once it has hydrated.
 */
export function useIsSignedIn(): boolean {
  return useSyncExternalStore(subscribe, () => authService.isAuthenticated(), () => false);
}
