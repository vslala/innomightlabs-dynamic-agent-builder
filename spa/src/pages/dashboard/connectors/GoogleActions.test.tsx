import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import type { ConnectorStatus } from "../../../types/connectors";
import { GoogleActions } from "./GoogleActions";

const gmail: ConnectorStatus = {
  connector_id: "google_mail",
  provider_name: "GoogleMail",
  display_name: "Gmail",
  connected: false,
  connect_path: "/connectors/google_mail/start",
  icon: "mail",
  own_client: { in_use: false, summary: "", plain_sign_in_label: "Sign in for labels only" },
};

function buttons(connector: ConnectorStatus): string[] {
  const noop = () => undefined;
  const markup = renderToStaticMarkup(
    <GoogleActions
      connector={connector}
      busy={false}
      canChooseFiles
      onSignIn={noop}
      onUseOwnClient={noop}
      onChooseFiles={noop}
      onDisconnect={noop}
    />
  );
  return [...markup.matchAll(/<button[^>]*>(.*?)<\/button>/g)].map(([, inner]) => inner.replace(/<svg.*?<\/svg>/g, ""));
}

describe("GoogleActions", () => {
  it("offers both ways to connect Gmail", () => {
    expect(buttons(gmail)).toEqual(["Connect with your Google client", "Sign in for labels only"]);
  });

  it("lets a labels-only connection move to the person's own client", () => {
    expect(buttons({ ...gmail, connected: true })).toEqual([
      "Connect with your Google client",
      "Reconnect",
      "Disconnect",
    ]);
  });

  it("lets a connection with their own client change it", () => {
    expect(buttons({ ...gmail, connected: true, own_client: { ...gmail.own_client!, in_use: true } })[0]).toBe("Change Google client");
  });

  it("offers files, not a client, for Drive", () => {
    const drive = { ...gmail, own_client: null, connected: true, has_file_picker: true };

    expect(buttons(drive)).toEqual(["Choose files", "Reconnect", "Disconnect"]);
  });
});
