# Mail connector Contribution Guide

`connectors/mail/` owns the mailboxes an InnomightLabs account has connected over IMAP and SMTP, so agents can read,
organise, draft and send mail without any Google OAuth scope. Design:
[docs/LLD-mail-imap-smtp-connector.md](../../../../docs/LLD-mail-imap-smtp-connector.md). The agent-facing side is the
`mail` skill, `src/skills/mail/`.

## Layout

```text
src/connectors/mail/
  models.py        MailAccount (DynamoDB item + response), MailCredentials, Visibility, mail_account_id_for
  repository.py    MailAccountRepository: list_all/list_usable/get/get_usable, save (new or reconnect), update, mark_needs_reconnect, delete
  connect.py       parse_form, verify_sign_in, connect_mail_account; MailConnectError carries fixed, secret-free messages
  router.py        /connectors/mail/* (providers, form, test, accounts)
  session.py       MailSession: one signed-in IMAP connection per action (folders, search, read, organise, drafts)
  compose.py       ComposeRequest and build_message: what a draft or an email may contain
  sender.py        send_message over SMTP, with fixed messages for "not sent" and "outcome unknown"
  transport.py     Public-only, verified-TLS IMAP and SMTP sockets (reuses common/outbound.py)
  refs.py          Opaque message ids: folder + UIDVALIDITY + UID
  mutf7.py         IMAP's modified UTF-7 folder names
  auth.py          MailAuth strategies (app password now), AUTH_METHODS, auth_for
  providers/
    base.py        MailProvider protocol, ServerEndpoint, FolderNames, MailSearch, SearchQuery, SearchDialect
    preset.py      PresetProvider: a provider whose servers are constants
    search.py      Search dialects (GmailRawSearch)
    gmail.py       One preset per provider
    __init__.py    PROVIDERS, provider_for, enabled_providers
```

## Conventions

- **Two strategy lists.** A provider says where a mailbox lives and how its server behaves; an auth method says how to
  sign in. `provider_for` and `auth_for` are the only places a key becomes a strategy. Nothing outside `providers/` and
  `auth.py` names a provider or a method, and `session.py` never branches on a provider key.
- **Keys:** `pk=Account#{account_id}`, `sk=MailAccount#{mail_account_id}`, where the id is derived from account,
  provider, address **and the member who connected it**. Connecting again updates in place; a colleague connecting the
  same address gets their own item and can't take over this one. No GSI.
- **Personal by default.** A mailbox is usable by whoever connected it, or by everyone in the account when an admin
  made it `shared`. Check it with `MailAccount.usable_by` (or `get_usable`, which answers None for "not there" and
  "not yours" alike). Never list or use mailboxes by account alone.
- **Secrets.** The app password is stored encrypted (`MailAccount.encrypted_credentials`) and decrypted only inside
  `MailSession.open`. It is never in a response, a log line, a tool result or an error.
- **Errors are fixed text.** A server's own reply can echo the address or message contents, so `MailError`,
  `MailAuthError`, `MailTransportError` and `MailConnectError` carry our words only. Log the provider key and the
  exception type, nothing else.
- **Sockets.** Every connection goes through `transport.py`: public addresses only, TLS verified against the host
  name, mail ports only. imaplib's own default TLS context does not verify certificates, so `open_imap` always passes
  `ssl.create_default_context()`.
- **Blocking I/O.** `imaplib` blocks. A skill action runs a whole session inside `asyncio.to_thread` (`_in_session` in
  `skills/mail/actions.py`).
- **Read-only unless the action changes mail.** Folders are opened with EXAMINE (`readonly=True`) and bodies fetched
  with `BODY.PEEK`, so reading never marks anything read.
- **Never a plain EXPUNGE.** A move uses `MOVE`, or `COPY` then `UID EXPUNGE` of that one message; a server offering
  neither gets a refusal. Nothing is deleted for good.
- **A send is never retried.** Once the message has left, a later failure (filing the sent copy, trashing the draft)
  is reported as a note on a successful send, so nobody sends it twice.
- **The host must allow outbound SMTP** on port 465. Railway does so only on its Pro plan and above; until then `send`
  answers that nothing was sent and suggests saving a draft.
- **Message ids** carry the folder's UIDVALIDITY; every action checks it and answers "out of date" rather than touch
  whichever message now has that UID.
- Settings are in `config/settings.py` (`MAIL_*`) and set by `scripts/deploy_prod_railway.sh` from `PROD_*` values only.

## Add a provider (the common change)

1. Copy `providers/gmail.py`. Fill in `ServerEndpoint`s (IMAP must be implicit TLS on 993), `FolderNames` fallbacks,
   `smtp_saves_sent_copy`, `archive_by_leaving_inbox` and `app_password_url`; check each against the provider's
   published settings.
2. If its server searches differently, add a `SearchDialect` in `providers/search.py`; otherwise add the generic IMAP
   dialect the first non-Gmail provider needs.
3. Register it in `PROVIDERS` in `providers/__init__.py`. The connect form, listing and skill options follow.
4. Add the provider to the cases in `tests/test_mail_providers.py` (when it exists) and a `FakeImap` scenario in
   `tests/mail_fakes.py` if its server behaves differently.

## Add a sign-in method

Implement `MailAuth` in `auth.py`, register it in `AUTH_METHODS`, and name its key in the providers that accept it
(`auth_methods`). A method that needs tokens adds optional fields to `MailCredentials`.

## Testing

```bash
uv run pytest tests/test_mail_*.py -q
uv run ruff check src/connectors/mail src/skills/mail && uv run mypy src/connectors/mail src/skills/mail
```

`tests/mail_fakes.py` has `FakeImap`, which answers like a server (folders, UIDVALIDITY, SEARCH, FETCH in both literal
layouts), `make_message` and `gmail_inbox`. Patch `src.connectors.mail.session.open_imap` to hand a session a fake.
Never open a real connection in a test. `team_account` (in `conftest.py`) is a shared account with an admin and a member.
