import { platform } from "../../platform";

import { trackSignUp } from "../signUpTracking";

/** A null token means invitation navigation owns the continuation, not checkout. */
export async function redeemLoginSession(
  code: string,
  invitationContinuation: boolean,
  navigate: (path: string, options: { replace: boolean }) => void,
): Promise<string | null> {
  const completion = await platform().auth.complete(code);
  // Before any checkout redirect, so a new user who pays straight away still counts as a signup.
  trackSignUp(completion);
  if (invitationContinuation) {
    navigate("/invitations/accept", { replace: true });
    return null;
  }
  return platform().tokens.accessToken();
}
