# Public page prerendering

| Field | Value |
| --- | --- |
| Status | ✅ Implemented (not yet deployed) |
| Owner | vslala |
| Last reviewed | 2026-12-29 |
| Scope | `spa/` public pages, `spa/index.html`, the web build |
| Depends on | [Public page meta tags](https://github.com/vslala/innomightlabs-dynamic-agent-builder/pull/22) (independent; either can merge first) |

> **Summary:** innomightlabs.com is a single-page app, so the HTML of every public page was an empty shell: no text
> until JavaScript ran. The web build now renders each indexable page to HTML and writes it into that page's file, and
> the browser hydrates it. Hosting stays static on GitHub Pages. The dashboard and the store apps don't change.

## Decisions

- **Prerender at build time, no server.** Public page content is known when the site is built, and GitHub Pages can't
  run a server. A bot gets the same HTML either way.
- **A separate build step**, `scripts/prerender.mjs`, after `vite build`. It writes into the per-page files the build
  already produces, whatever is in their `<head>`.
- **Not `vite-react-ssg`** (used by `www/`): it needs the routes and entry point restructured around it, and `spa/` also
  holds the dashboard and the native apps.
- **Not a headless-browser snapshot:** it captures one browser's state and gives React nothing reliable to hydrate.
- **Content the API serves stays client-side** for now: pricing plans, the downloads list and plugin details. Their
  HTML holds the page around them.

## Design

```mermaid
flowchart LR
    subgraph Build["yarn build"]
        client["vite build"]:::existing
        shells["index.html and one page.html per indexable page"]:::existing
        ssr["SSR bundle of entry-prerender.tsx"]:::new
        step["scripts/prerender.mjs"]:::new
    end
    subgraph Browser
        inline["inline script in index.html"]:::changed
        entry["main.tsx: hydrateRoot or createRoot"]:::changed
    end

    client --> shells
    client -- "manifest: each page's CSS" --> step
    ssr -- "HTML per path" --> step
    shells -- "read, then written back with content" --> step
    step -- "page.html with data-prerendered=path" --> inline
    inline -- "content kept only for its own path" --> entry

    classDef new fill:#e6f4ea,stroke:#1e7e34,color:#0b3d17
    classDef changed fill:#fff4e5,stroke:#b26a00,color:#4a2c00
    classDef existing fill:#eef2f7,stroke:#5b6b7f,color:#1f2a37
```

Green is new, orange changed.

### Rendering

`App.tsx` splits into `AppContent` (everything inside the router) and `App`, which wraps it in `BrowserRouter`.
`src/entry-prerender.tsx` wraps the same `AppContent` in `StaticRouter`, so server and browser render one tree.
`react-dom/static`'s `prerender` waits for the lazy page components.

### Titles and descriptions

`routes/publicPages.ts` is the one source. The build writes each indexed page's title, description, canonical link and
social tags into its file, and `useDocumentHead` keeps the first three right as someone moves between pages. Other
routes, such as the dashboard, show the home page's title and claim no canonical address.

### Stylesheets

A lazy page's CSS is normally added by JavaScript, so prerendered content would show unstyled first.
`src/routes/publicPageModules.ts` names each indexable page's module; `App.tsx` loads the page from the same list. The step
follows that module through Vite's manifest and links its CSS in the page's `<head>`.

### The browser

| Situation | What happens |
| --- | --- |
| A page's own file | React hydrates the HTML |
| `index.html` reached through the 404 redirect (`/?redirect=/dashboard/...`) | A script in `<head>` hides the content before anything is drawn; once the address is restored, the script after the content empties it and React renders from scratch. Emptying alone isn't enough: on a slow load the landing page showed first |
| Signed-in visitor | Pages are prerendered signed out. A script in `<head>` hides the sign-up button when a token is stored, until the app knows whether it is still valid |
| Light theme | A script in `<head>` sets the theme before anything is drawn |
| Page opened part-way down (reload) | `ScrollToHash` no longer scrolls to the top for the address the app opened on |
| Dev server and native build | Nothing is prerendered, so they render as before |

The Features menu is now always in the page and hidden while closed, so its links are in the HTML.

Sections that fade in on scroll (`.rv` in `StoryPage.module.css`) start hidden only under `@media (scripting: enabled)`,
so they are visible to a reader that runs no scripts.

### Writing a public page

A public page is rendered in Node: don't read `window`, `document` or storage while rendering (use an effect, or
`useBrowserValue`), and add the module to `publicPageModules.ts`.

The HTML must be what the browser draws first, or React reports an error and draws the page again. It can't know the
visitor's session, clock, time zone or query string:

- Read the session or the clock through `useBrowserValue(read, prerendered)`. The footer's year is the build's until
  the app runs.
- Format dates with `timeZone: "UTC"`.
- Make a form `inert` until the app runs. Otherwise the browser submits it itself, putting what was typed into the
  address.

`yarn test` checks that pages render, are listed, look the same in any time zone and have no usable form field.

## Rollout and compatibility

Ships with the next frontend deploy (`prod` branch); the workflow already runs `yarn build`. A page that fails to
render, or whose stylesheet can't be found, fails the build instead of publishing an empty file.

## Validation

- `yarn test`: every indexable page renders in full and signed out, the same in any time zone and with no usable form
  field; the module list, the injection and stylesheet functions, and the inline scripts.
- `yarn build`, then serve `dist/` the way GitHub Pages does and check in a real browser: each page has content without
  JavaScript, hydrates with no errors signed out and signed in, in both themes, in other time zones and with the clock in a
  later year; a dashboard deep link never shows the landing page; with slow JavaScript nothing can be submitted.

## Related documentation

- [Public routes](../spa/src/routes/CONTRIBUTION.md)
- [Mobile-ready app](LLD-mobile-ready-app.md): the native build.
