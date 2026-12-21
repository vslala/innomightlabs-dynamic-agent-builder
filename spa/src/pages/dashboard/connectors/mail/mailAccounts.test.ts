import { describe, expect, it } from "vitest";

import type { MailAccount } from "../../../../types/connectors";
import type { FormSchema } from "../../../../types/form";
import { canChangeMailAccount, mailAccountNote, withAddress } from "./mailAccounts";

const account: MailAccount = {
  mail_account_id: "a1",
  provider: "gmail",
  address: "me@gmail.com",
  display_name: "me@gmail.com",
  visibility: "personal",
  connected_by_me: true,
  status: "active",
  last_error: null,
  created_at: "2026-12-01T00:00:00Z",
};

describe("mailAccountNote", () => {
  it("explains a private mailbox", () => {
    expect(mailAccountNote(account)).toBe("Private: only agents you own can use it.");
  });

  it("explains a shared mailbox", () => {
    expect(mailAccountNote({ ...account, visibility: "shared" })).toBe("Shared with your whole account.");
  });

  it("explains a colleague's mailbox", () => {
    expect(mailAccountNote({ ...account, connected_by_me: false })).toContain("colleague");
  });

  it("says why a mailbox needs reconnecting", () => {
    const note = mailAccountNote({ ...account, status: "needs_reconnect", last_error: "The password was rejected." });
    expect(note).toBe("The password was rejected. Reconnect to keep using this mailbox.");
  });
});

describe("canChangeMailAccount", () => {
  it("lets the owner and admins change it, nobody else", () => {
    expect(canChangeMailAccount(account, false)).toBe(true);
    expect(canChangeMailAccount({ ...account, connected_by_me: false }, true)).toBe(true);
    expect(canChangeMailAccount({ ...account, connected_by_me: false }, false)).toBe(false);
  });
});

describe("withAddress", () => {
  it("fills only the address field", () => {
    const schema = {
      form_name: "x",
      submit_path: "",
      form_inputs: [
        { input_type: "text", name: "address", label: "Address", value: "" },
        { input_type: "password", name: "password", label: "Password", value: "" },
      ],
    } as unknown as FormSchema;
    const filled = withAddress(schema, "me@gmail.com");
    expect(filled.form_inputs.map((input) => input.value)).toEqual(["me@gmail.com", ""]);
  });
});
