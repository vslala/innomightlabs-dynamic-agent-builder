import type { MailAccount } from "../../../../types/connectors";
import type { FormSchema } from "../../../../types/form";

/** What to tell the person about a mailbox: who can use it, or what to do when sign-in stopped working. */
export function mailAccountNote(account: MailAccount): string | null {
  if (account.status === "needs_reconnect") {
    const why = account.last_error?.trim().replace(/\.$/, "");
    return `${why ? `${why}. ` : ""}Reconnect to keep using this mailbox.`;
  }
  if (account.visibility === "shared") return "Shared with your whole account.";
  if (!account.connected_by_me) return "A colleague's private mailbox. Only they can use it.";
  return "Private: only agents you own can use it.";
}

/** Whether the viewer may reconnect, disconnect or change this mailbox: its owner, or an admin. */
export function canChangeMailAccount(account: MailAccount, canManage: boolean): boolean {
  return account.connected_by_me || canManage;
}

/** The provider's form with the address already filled in, for reconnecting an existing mailbox. */
export function withAddress(schema: FormSchema, address: string): FormSchema {
  return {
    ...schema,
    form_inputs: schema.form_inputs.map((input) => (input.name === "address" ? { ...input, value: address } : input)),
  };
}
