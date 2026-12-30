import { platform } from "../../platform";

import { trackSignUp } from "../../lib/analytics";

/** A null token means invitation navigation owns the continuation, not checkout. */
export async function redeemLoginSession(
  code: string,
  invitationContinuation: boolean,
  navigate: (path: string, options: { replace: boolean }) => void,
): Promise<string | null> {
  const { signupMethod } = await platform().auth.complete(code);
  // Before any checkout redirect, so someone who pays straight away still counts as a signup.
  if (signupMethod) trackSignUp(signupMethod);
  if (invitationContinuation) {
    navigate("/invitations/accept", { replace: true });
    return null;
  }
  return platform().tokens.accessToken();
}
