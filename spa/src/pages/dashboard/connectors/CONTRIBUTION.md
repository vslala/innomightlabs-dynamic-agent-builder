# Connector Page Helpers Guide

These helpers support parent `../ConnectorsPage.tsx` at `/dashboard/connectors`; they are not nested routes. Account connections are configured here, while agent attachment/delegation lives in `agent-detail/`.

## Layout and flow

- `CustomMCPDialog.tsx`: custom HTTP/stdio connection create/edit, credentials and OAuth discovery; submits through `connectorApiService` and can restart a hosted runtime after saving.
- `mcpConnectionForm.ts`: typed editable state, rows/arguments, create/update request construction, delivery choices. `mcpConnectionForm.test.ts` covers these transformations.
- `catalogItems.ts`: one `CatalogItem` type for Google accounts and MCP providers, plus `buildCatalog`, `filterCatalog` (name, description, tags) and `groupCatalog` (Popular, then categories). Tested in `catalogItems.test.ts`.
- `ConnectorCatalog.tsx`: search, the installed strip, category rows (`+` installs, `…` manages) and the "Your own server" section. `ConnectorCatalog.test.tsx` covers the controls members and admins see.
- `ConnectorDetailsDialog.tsx` / `MCPConnectionCard.tsx`: what one connector has installed, with sign-in, settings, runtime and uninstall. A Google connector's dialog footer offers Reconnect and Disconnect (`DELETE /connectors/{id}`).
- `ConnectorIcon.tsx`: local SVG/PNG brand marks from `src/assets/connectors/<icon>.svg|png`, a server symbol for custom MCP connections, otherwise a lettered tile. Google Ads also accepts the legacy `megaphone` account key. Asset sources and padding rules are in `src/assets/connectors/README.md`; `ConnectorIcon.test.tsx` checks coverage against backend icon definitions.
- `social/`: the Social tab. `SocialAccountsTab.tsx` renders `GET /connectors/social/networks` (a network appears once the API lists it, nothing here names one) and the connected accounts, with Connect / Reconnect / Disconnect for admins; `socialAccounts.ts` holds the tested helpers (the account note: token expiry, or why it needs a new sign-in from `last_error`; the message for an OAuth return, by `reason`, counting the accounts one sign-in added). The page's tabs (`?tab=mcp|social|mail`) are chosen with `connectorsTabFromSearch` in `connectorUrls.ts`; social sign-ins return to `?tab=social` and leave `social_oauth` parameters the tab reads once.
- `mail/`: the Email tab. `MailAccountsTab.tsx` lists `GET /connectors/mail/providers` and the mailboxes, connecting through the provider's own form (`SchemaFormDialog`, `GET /connectors/mail/providers/{key}/form`). Any member connects a private mailbox; its owner or an admin reconnects or disconnects it; only admins share it with the account. `mailAccounts.ts` holds the tested helpers (the note on who can use a mailbox, who may change it, pre-filling the address on reconnect).
- `SchemaFormDialog.tsx`: async schema loading/submission and visible loading/error states for provider install/settings.
- `MCPRuntimeStatus.tsx`: runtime status fetch/restart affordance.
- `GoogleActions.tsx`: the details dialog's buttons for a Google account. A connector with `own_client` in its status (Gmail) offers two sign-ins, so its **+** opens the dialog instead of going straight to Google: the person's own OAuth client (a `SchemaFormDialog`, full mail access) or InnomightLabs' sign-in (labels only). The wording and setup steps come from the API.
- `drivePicker.ts`: Google's file picker, loaded only when an admin presses **Choose files** on the Drive connector (web only, shown when the API says `has_file_picker`). Drive's sign-in reaches only created or chosen files (`drive.file`), and choosing is what grants access, so nothing is sent back to the API. The details dialog closes first, because a modal dialog would swallow the picker's clicks. Covered by `drivePicker.test.ts`.
- `connectorUi.tsx`: provider icons and small Field/Hint/IconBox helpers.
- `connectorUrls.ts`: constructs return-to-connectors URLs.
- `connectionIcon.ts`: chooses the same local provider mark for hand-added connections by exact MCP hostname, with a server fallback. Used in Installed, Your own server and custom details; this does not change provider membership or authentication. Covered by `connectionIcon.test.ts` and catalog rendering tests.

The parent loads ordinary connector statuses, MCP connections, and providers; starts installs and authorization and refreshes after writes. Install state is derived from connections, not from the providers' `installed_count`. Service contracts are in `src/services/connectors/ConnectorApiService.ts` and `src/types/connectors.ts`. Preserve the distinction between connection config, authorization, runtime state, and agent enablement.

## Extension and styles

Put request conversion in `mcpConnectionForm.ts` and test create/update cases, especially existing-secret preservation and stdio credentials. Backend schemas/policy own credential and allowlist validation; browser checks should only aid input. Use existing authorization return helpers instead of hardcoding redirect origins. Preserve `useCanManageSettings` behavior in the parent and never display/log secret values unnecessarily.

Layout lives in `ConnectorCatalog.module.css`. Add semantic local styling there rather than leaking generic global dialog/input rules.

## Verification

From `spa/`: `yarn test src/pages/dashboard/connectors`, `yarn eslint src/pages/dashboard/connectors src/pages/dashboard/ConnectorsPage.tsx`, then `yarn test`, `yarn lint`, `yarn build`. Check create/edit for HTTP and stdio, OAuth discovery failure/return, provider schema errors, runtime restart, and restricted settings access.
