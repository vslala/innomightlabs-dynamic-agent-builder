import { FolderOpen, KeyRound, LogIn, RefreshCw, Unplug } from "lucide-react";

import { Button } from "../../../components/ui";
import type { ConnectorStatus } from "../../../types/connectors";

interface GoogleActionsProps {
  connector: ConnectorStatus;
  busy: boolean;
  /** Google's file picker only runs in a browser. */
  canChooseFiles: boolean;
  onSignIn: () => void;
  onUseOwnClient: () => void;
  onChooseFiles: () => void;
  onDisconnect: () => void;
}

/** What an admin can do with one Google account: connect it, and then manage the connection. */
export function GoogleActions({
  connector,
  busy,
  canChooseFiles,
  onSignIn,
  onUseOwnClient,
  onChooseFiles,
  onDisconnect,
}: GoogleActionsProps) {
  const { connected, own_client: ownClient } = connector;
  return (
    <>
      {connected && connector.has_file_picker && canChooseFiles && (
        <Button onClick={onChooseFiles} disabled={busy}>
          <FolderOpen className="h-4 w-4" />
          Choose files
        </Button>
      )}
      {ownClient && (
        <Button variant={ownClient.in_use ? "outline" : "default"} onClick={onUseOwnClient} disabled={busy}>
          <KeyRound className="h-4 w-4" />
          {ownClient.in_use ? "Change Google client" : "Connect with your Google client"}
        </Button>
      )}
      {connected ? (
        <>
          <Button variant="outline" onClick={onSignIn} disabled={busy}>
            <RefreshCw className="h-4 w-4" />
            {busy ? "Opening..." : "Reconnect"}
          </Button>
          <Button variant="outline" onClick={onDisconnect} disabled={busy}>
            <Unplug className="h-4 w-4" />
            Disconnect
          </Button>
        </>
      ) : (
        <Button variant="outline" onClick={onSignIn} disabled={busy}>
          <LogIn className="h-4 w-4" />
          {busy ? "Opening..." : (ownClient?.plain_sign_in_label ?? "Sign in with Google")}
        </Button>
      )}
    </>
  );
}
