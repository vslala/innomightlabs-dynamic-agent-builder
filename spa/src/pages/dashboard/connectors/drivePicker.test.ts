import { describe, expect, it } from "vitest";

import { chooseDriveFiles, type PickerApi } from "./drivePicker";

const session = { access_token: "token", api_key: "key", app_id: "326410163008" };

/** A picker that records how it was set up and answers with the given actions, in order. */
function fakePicker(answers: { action: string; docs?: unknown[] }[]) {
  const calls: unknown[][] = [];
  let callback: (data: { action: string; docs?: unknown[] }) => void = () => {};
  const view = { setIncludeFolders: () => view, setEnableDrives: () => view };
  const builder: Record<string, unknown> = {
    setCallback: (next: typeof callback) => {
      callback = next;
      return builder;
    },
    build: () => ({
      setVisible: () => answers.forEach((answer) => callback(answer)),
      dispose: () => calls.push(["dispose"]),
    }),
  };
  for (const name of ["setAppId", "setDeveloperKey", "setOAuthToken", "addView", "enableFeature"]) {
    builder[name] = (value: unknown) => {
      calls.push([name, value]);
      return builder;
    };
  }
  const api = {
    DocsView: function () {
      return view;
    },
    PickerBuilder: function () {
      return builder;
    },
    Action: { PICKED: "picked", CANCEL: "cancel" },
    Feature: { MULTISELECT_ENABLED: "multi", SUPPORT_DRIVES: "drives" },
  } as unknown as PickerApi;
  return { calls, load: async () => api };
}

describe("chooseDriveFiles", () => {
  it("opens the picker for this app and counts the files chosen", async () => {
    const { calls, load } = fakePicker([{ action: "loaded" }, { action: "picked", docs: [{}, {}] }]);

    await expect(chooseDriveFiles(session, load)).resolves.toBe(2);

    expect(calls).toContainEqual(["setAppId", "326410163008"]);
    expect(calls).toContainEqual(["setOAuthToken", "token"]);
    expect(calls).toContainEqual(["setDeveloperKey", "key"]);
    expect(calls).toContainEqual(["dispose"]);
  });

  it("counts nothing when the person closes it", async () => {
    const { load } = fakePicker([{ action: "cancel" }]);

    await expect(chooseDriveFiles(session, load)).resolves.toBe(0);
  });
});
