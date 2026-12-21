import { useEffect, useState } from "react";
import { Globe, Lock, Plus, RefreshCw, Trash2 } from "lucide-react";

import { Button, ErrorState, LoadingState, StatusBadge } from "../../../../components/ui";
import { connectorApiService } from "../../../../services/connectors";
import type { MailAccount, MailProvider } from "../../../../types/connectors";
import catalog from "../ConnectorCatalog.module.css";
import { ConnectorIcon } from "../ConnectorIcon";
import { SchemaFormDialog } from "../SchemaFormDialog";
import { canChangeMailAccount, mailAccountNote, withAddress } from "./mailAccounts";
import styles from "./MailAccountsTab.module.css";

/** A dialog target: a new mailbox on a provider, or an existing one signing in again. */
interface Signing {
  provider: MailProvider;
  account?: MailAccount;
}

/** Connect mailboxes agents read. Any member connects their own (private by default); admins can share one. */
export function MailAccountsTab({ canManage }: { canManage: boolean }) {
  const [providers, setProviders] = useState<MailProvider[]>([]);
  const [accounts, setAccounts] = useState<MailAccount[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [signing, setSigning] = useState<Signing | null>(null);

  const load = async () => {
    setLoading(true);
    setLoadError(null);
    try {
      const [providerData, accountData] = await Promise.all([
        connectorApiService.listMailProviders(),
        connectorApiService.listMailAccounts(),
      ]);
      setProviders(providerData);
      setAccounts(accountData);
    } catch (err) {
      console.error("Error loading mailboxes:", err);
      setLoadError("Failed to load mailboxes. Please try again.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    void load();
  }, []);

  const replace = (saved: MailAccount) =>
    setAccounts((current) =>
      current.some((item) => item.mail_account_id === saved.mail_account_id)
        ? current.map((item) => (item.mail_account_id === saved.mail_account_id ? saved : item))
        : [...current, saved]
    );

  const connect = async (target: Signing, values: Record<string, string>) => {
    const saved = await connectorApiService.connectMailAccount({ provider: target.provider.key, values });
    replace(saved);
    setNotice(`${saved.address} is connected.`);
    setError(null);
    setSigning(null);
  };

  const setVisibility = async (account: MailAccount) => {
    setBusyId(account.mail_account_id);
    setError(null);
    setNotice(null);
    try {
      const saved = await connectorApiService.updateMailAccount(account.mail_account_id, {
        visibility: account.visibility === "shared" ? "personal" : "shared",
      });
      replace(saved);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed to change who can use the mailbox.");
    } finally {
      setBusyId(null);
    }
  };

  const disconnect = async (account: MailAccount) => {
    if (!window.confirm(`Disconnect ${account.address}? Agents will stop reading it.`)) return;
    setBusyId(account.mail_account_id);
    setError(null);
    setNotice(null);
    try {
      await connectorApiService.disconnectMailAccount(account.mail_account_id);
      setAccounts((current) => current.filter((item) => item.mail_account_id !== account.mail_account_id));
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed to disconnect the mailbox.");
    } finally {
      setBusyId(null);
    }
  };

  if (loading) return <LoadingState />;
  if (loadError) return <ErrorState message={loadError} onRetry={load} />;

  const providerFor = (key: string) => providers.find((provider) => provider.key === key);

  return (
    <div className={catalog.catalog}>
      <p className={catalog.subtitle}>
        Let your agents search and read your email. You sign in with an app password, so your real password is never
        shared. Agents only read: nothing is marked read, moved or sent.
      </p>
      {error && <div className={catalog.error}>{error}</div>}
      {notice && <div className={catalog.notice}>{notice}</div>}

      <section className={styles.section}>
        <h2 className={catalog.sectionTitle}>Connect a mailbox</h2>
        {providers.length === 0 ? (
          <p className={catalog.empty}>No mail providers are set up on this server yet.</p>
        ) : (
          <div className={catalog.rows}>
            {providers.map((provider) => {
              const count = accounts.filter((account) => account.provider === provider.key).length;
              return (
                <div key={provider.key} className={catalog.row}>
                  <ConnectorIcon icon={provider.icon} name={provider.display_name} />
                  <div className={catalog.rowText}>
                    <div className={catalog.rowName}>{provider.display_name}</div>
                    <div className={catalog.rowDescription}>{provider.description}</div>
                    <div className={styles.address}>{count === 0 ? "Not connected" : `${count} connected`}</div>
                  </div>
                  <Button
                    variant="outline"
                    size="sm"
                    className={catalog.rowAction}
                    onClick={() => setSigning({ provider })}
                  >
                    <Plus className="h-4 w-4" />
                    {count === 0 ? "Connect" : "Add another"}
                  </Button>
                </div>
              );
            })}
          </div>
        )}
      </section>

      <section className={styles.section}>
        <h2 className={catalog.sectionTitle}>Connected mailboxes</h2>
        {accounts.length === 0 ? (
          <p className={catalog.empty}>No mailboxes connected yet.</p>
        ) : (
          <div className={styles.accounts}>
            {accounts.map((account) => {
              const provider = providerFor(account.provider);
              const note = mailAccountNote(account);
              const mayChange = canChangeMailAccount(account, canManage);
              const busy = busyId === account.mail_account_id;
              return (
                <div key={account.mail_account_id} className={catalog.row}>
                  <ConnectorIcon icon={provider?.icon ?? "mail"} name={provider?.display_name ?? account.provider} />
                  <div className={catalog.rowText}>
                    <div className={catalog.rowName}>
                      {account.display_name}
                      <StatusBadge
                        status={account.status === "active" ? "active" : "warning"}
                        size="sm"
                        label={account.status === "active" ? "Connected" : "Needs sign-in"}
                      />
                    </div>
                    <div className={styles.address}>{account.address}</div>
                    {note && (
                      <div
                        className={`${styles.accountNote} ${account.status === "needs_reconnect" ? styles.accountNoteWarning : ""}`}
                      >
                        {note}
                      </div>
                    )}
                  </div>
                  {mayChange && (
                    <div className={styles.accountActions}>
                      {provider && account.connected_by_me && (
                        <Button variant="outline" size="sm" onClick={() => setSigning({ provider, account })} disabled={busy}>
                          <RefreshCw className="h-4 w-4" />
                          Reconnect
                        </Button>
                      )}
                      {canManage && (
                        <Button variant="outline" size="sm" onClick={() => void setVisibility(account)} disabled={busy}>
                          {account.visibility === "shared" ? (
                            <Lock className="h-4 w-4" />
                          ) : (
                            <Globe className="h-4 w-4" />
                          )}
                          {account.visibility === "shared" ? "Make private" : "Share with account"}
                        </Button>
                      )}
                      <Button variant="destructive" size="sm" onClick={() => void disconnect(account)} disabled={busy}>
                        <Trash2 className="h-4 w-4" />
                        Disconnect
                      </Button>
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </section>

      {signing && (
        <SchemaFormDialog
          key={`${signing.provider.key}:${signing.account?.mail_account_id ?? "new"}`}
          title={signing.account ? `Reconnect ${signing.account.address}` : `Connect ${signing.provider.display_name}`}
          description={
            signing.provider.app_password_url
              ? `Create an app password at ${signing.provider.app_password_url}, then paste it here.`
              : "Sign in with an app password."
          }
          submitLabel={signing.account ? "Reconnect" : "Connect"}
          loadSchema={async () => {
            const schema = await connectorApiService.getMailProviderForm(signing.provider.key);
            return signing.account ? withAddress(schema, signing.account.address) : schema;
          }}
          onSubmit={(values) => connect(signing, values)}
          onClose={() => setSigning(null)}
        />
      )}
    </div>
  );
}
