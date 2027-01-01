# Aura phase 13: the person's browser, driven by Aura's extension

Status: built. Proven with Brave; Microsoft Edge is not tried. Replaces how phase 12 drives websites.

## Why

The hidden browser is turned away: Cloudflare challenges a headless browser, and Google refuses one
that reports it is automated. A hand-over to a second window lost the person's place. A normal
browser with an extension does neither: `navigator.webdriver` is false, a Cloudflare-protected
sign-in loads, a covered window still draws, and 4K frames come out.

## Decisions

1. **Websites run in the person's browser, not headless**, with Aura's own profile, behind Aura's
   window. The person sees it in the middle of Aura while the agent works, and uses it there when
   asked or when they choose ("Take Over"). There is no second window to hand over to. macOS cannot
   put another app's window inside Aura's, so what is shown is its picture, and clicks and keys go
   back to it.
2. **An extension drives it**, with `chrome.debugger` and native messaging. No debugging port is
   opened, so no other program can simply connect.
3. **Playwright stays.** `connectOverCDP` takes a custom transport, so page reading, clicking,
   sign-in and filming are the same code as before. The transport answers the browser-wide messages
   an extension cannot forward and passes the rest to the tab.
4. **One link, one connection.** The browser starts Aura's native host, which connects to a Unix
   socket named in the browser's environment. The socket accepts that one connection and then closes.
5. **Nothing pretends.** No user-agent override, no hidden automation flags, no CAPTCHA solving. What
   a site still refuses goes to the person, on the same page.
6. **Aura types passwords on Google too.** A real browser is not refused, so the Keychain card works
   there like anywhere else.
7. **The person's default browser, where it can run the extension**, else another installed one, else
   Aura's own downloaded Chromium, run the same way. Nothing opens websites headless any more. Any
   Chromium app can be chosen. Each browser has its own Aura profile, never the person's.
8. **A browser that will not load the extension gets it from the person**, once. Settings opens that
   browser on Aura's profile with no automation and a page saying how; the person drags in the folder
   Aura publishes to `Application Support/Aura/Extension`. Aura sees it in the profile's preferences.

Aura's own written pages and animated scenes keep using the test browser.

## Flow

```mermaid
flowchart LR
    subgraph Aura
        App[Swift app] <-->|JSON lines| Host[browser host, Node]
        Host --- PW[Playwright]
        PW <-->|custom transport| Link[extension link]
    end
    Link <-->|Unix socket| Native[native host]
    subgraph Browser[Brave, Aura's profile]
        Ext[Aura extension] <-->|chrome.debugger| Page[the page]
    end
    Native <-->|native messaging| Ext
```

## Where it lives

| File | Holds |
| --- | --- |
| `Resources/extension/` | The extension: opens a window to work in, forwards commands and events, follows popups |
| `Resources/aura-extension-link.mjs` | Starts the browser, the socket, the transport Playwright connects over |
| `Resources/aura-native-host.mjs` | Passes bytes between the browser and the socket |
| `Resources/aura-browser-host.mjs` | Uses the link for the person's browser; rules, actions and filming |
| `Browser/BrowserDriving` (`BrowserExtension`) | Where those files are, and where the window goes |
| `Studio/BrowserExplorer` | Hand-over, take over, and refusing the agent meanwhile |
| `Studio/Views/BrowserPanel`, `Studio/LiveBrowser` | The browser framed inside Aura, watched or used |
| `Browser/WebBrowser` | Installed, default and chosen browsers; which are ready |
| `Browser/ExtensionSetup` | Publishing the extension, seeing it was added, the window for adding it |
| `App/BrowserSettingsPage` | Choosing a browser and adding the extension |

## Things that were not obvious

- **Message order.** The transport delivers one message a turn, replies in place among events. Out of
  order, a popup's script context is lost and reading it hangs.
- **The window must fit the page exactly.** Screencast frames are of everything in the window: too
  small cuts the page, too large shrinks it into a grey margin. The extension measures and resizes. A
  popup-style window keeps the frame thin. A screen too small for 1440×810 cannot film, and says so.
- **Screen focus.** The browser takes it on starting; Aura takes it back with the deprecated
  `activate(ignoringOtherApps:)`, the only call macOS honours there.
- **Starting without a window loses sign-ins**, so the browser starts normally and its own window is
  closed once it is up.
- **Brave is quit with an interrupt.** Stopped with `SIGTERM` it can end without writing what was
  last signed into. Normal cookies then survive a restart; cookies meant to last one session may not.
- **Brave reads native messaging manifests from Google Chrome's folder**,
  `Application Support/Google/Chrome/NativeMessagingHosts`. Aura writes one file there and in its own
  profile.
- **One debugger session serves every Playwright session of a tab**, so request interception and
  screencast frames go only to the session that asked. Request routing is not used here; the document
  guard alone holds where a page may go.
- **Google Chrome ignores `--load-extension`** since 137, so it takes the manual step. One added that
  way stays over restarts; one added by a debugging command does not, which makes it untestable by
  script. It was proven by hand with Brave: added, quit, and connected three times with no switch.
- An extension loaded unpacked is only as safe as the files it is loaded from. This protects against
  casual access, not against a malicious program running as the person.

## What the person sees

While the agent browses, the panel has the left and middle of the studio and the chat stays on the
right; the file list and timeline come back when it returns to the video. The panel says what is being
done and where, with the tab and address, **Stop** and **Take Control**. Back, forward and reload work
while the person has the page. The chat shows a small picture of the browser with **Open Browser**, and
says when a saved sign-in was used.

A one-time code is asked for on a card: the host finds the field (or a row of one-character boxes),
refuses if the page has left the site that was named, types the code and presses the form's button. It
is asked for after a sign-in that leads to such a page, or when the agent calls `browser_enter_code`.
The code is not saved, logged or returned to the agent.

## Limits

- The browser window is behind Aura, not inside it. It has its own Dock icon, and a minimised or
  hidden browser stops drawing.
- A drop-down list or file picker would open in the browser's window, so neither does: the host
  reports it and Aura shows a menu or an open panel, and sends back the choice. While the agent has
  the page, a file picker chooses nothing. A list inside another site's frame is not caught.
- Finding a code field goes by its words and shape: "Postal code" and "Promo code" are left alone, and
  a page it does not recognise is handed to the person.
- A popup takes the screen. Aura takes it back when what opened it was done from Aura; the popup's
  page is shown and used in Aura like any other.
- Passkey prompts appear in the browser's window; "Show in Brave" brings it forward.
- Safari and Firefox cannot run the extension.

## Testing

Host tests run the extension in Chrome for Testing: actions, popups, steering, the document guard,
filming size, sign-ins kept over a restart, and that no port is listening. Brave was checked through
the built app: opening, the view inside Aura, typing, handing back and a 4K frame.

Chrome for Testing all but stops drawing while the screen is locked, so the extension test skips
then; Brave goes on drawing and filming. `AURA_EXTENSION_BROWSER` runs that test in Brave.

Not verified: Google sign-in through the extension (it passed over a debugging port), sessions over
days, a page's sound in a take, a hand-over driven by a live agent, Edge, and real Google Chrome.
