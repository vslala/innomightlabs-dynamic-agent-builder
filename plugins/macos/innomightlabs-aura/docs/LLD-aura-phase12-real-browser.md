# Aura phase 12: the person's own browser, sign-in and hand-over

Status: built. How websites are driven is now [phase 13](LLD-aura-phase13-extension.md), which
replaces the plain window, the hand-over to it and the rule that Google is signed into by hand. The
rest stands.

## Why

Google refuses a sign-in in a browser driven by automation ("This browser or app may not be secure"),
and Aura's test browser says it is automated. The agent needs to work on the sites the person really
uses, without ever seeing their passwords.

## Decisions

1. **A real browser with Aura's own profile.** Brave, Chrome or Edge, with a profile under
   `Application Support/Aura/BrowserProfiles/<browser>`, apart from everyday browsing and shared by
   every project. The first installed is used unless Settings says otherwise; the test browser remains.
2. **A hand-over happens inside Aura.** The agent's browser stays open and its page takes the preview
   area: pictures come out of it, and the person's clicks and keys go in. They carry on where the agent
   was, and hand it back from there. The agent can neither look nor act meanwhile.
3. **Where a site refuses a driven browser, the person gets a window with nothing driving it.** That is
   Google, and whatever they choose to move there with "Open in a Window". The agent's browser closes,
   an ordinary window opens on the same profile, and Aura takes the profile back afterwards. It starts
   the page afresh. Aura does not try to disguise its automation.
4. **Aura types a password only where a site accepts it.** It reads what the form asks for, asks the
   person for exactly that, keeps it in the Keychain, fills it and presses the form's button. One-time
   codes are never saved. Google, and any refused sign-in, goes to the person.
5. **One holder per profile.** A browser can have a profile open once, so whoever wants it asks
   `ProfileLeases`: an idle explorer lets go, a take or a sign-in window does not.
6. **Ask before spending or destroying.** A click on a button that deletes or pays
   waits for the person. It goes by the button's words: a safeguard, not a guarantee. Keyboard
   shortcuts and buttons without words are not caught.

## Flow

```mermaid
sequenceDiagram
    participant A as Agent
    participant T as Aura tools
    participant B as Driven browser
    participant P as Person
    A->>T: browser_sign_in
    T->>B: what does the form ask for?
    alt Aura may type it
        T->>P: card with those fields
        P-->>T: values, kept in the Keychain
        T->>B: fill and press the button
    else the person must do it
        T->>B: start steering
        B-->>P: pictures of the page, inside Aura
        P->>B: clicks and keys
        opt the site refuses a driven browser
            T->>B: close
            T->>P: plain window and a floating Hand Back button
        end
        P-->>T: Hand Back to Aura
        T->>B: stop steering, or reopen on the same profile
    end
    T-->>A: where the page is now, never what was typed
```

## Where it lives

| File | Holds |
| --- | --- |
| `Browser/WebBrowser` | Installed browsers, the choice, the profile |
| `Browser/ProfileLeases` | One holder per profile |
| `Browser/SignIn` | The form, the answer, sites only the person can sign into |
| `Browser/BrowserSteering` | What the person does to a page, and the pictures of it |
| `Studio/BrowserScreen`, `Studio/Views/BrowserScreenView` | The page inside Aura |
| `Browser/PlainBrowserWindow` | The undriven window |
| `Browser/RiskyAction` | Which clicks are asked about |
| `Studio/BrowserExplorer` | `handOver`, `moveToWindow`, `handBack`; refusing the agent meanwhile |
| `Studio/HandBackPanel`, `Studio/Views/PersonRequestCards` | What the person sees |
| `App/BrowserSettingsPage` | The choice, signing in ahead of time, forgetting sign-ins |
| `Resources/aura-browser-host.mjs` | Popups, form reading, steering, signing out one site, a full-size real window |

## Using the page inside Aura

- Pictures travel over the host's pipe and stay in memory, newest only, so neither the live-view file
  nor anything else on disk shows what the person does. Input is unanswered and never logged.
- Positions are fractions of the picture. The pictures follow a sign-in popup and come back.
- The editor's window-wide shortcuts stand down while the page has the keyboard.
- What does not work here: a native drop-down list (arrow keys still change it), file pickers,
  passkeys and other system prompts, and copying out of the page. "Open in a Window" covers them.

## The plain window

It opens where the browser was last, not over Aura. The profile restores its last window, which keeps
short-lived sign-ins, and a restored window ignores the position it is launched with. A tab-less
`--app` window does take a position, but shows no address, so a person could not check where they are
typing a password. Closing it brings Aura forward.

Addresses are kept whole, query included, for reopening; the agent's view of a page leaves the query
out. After the window, Aura goes on from the page last in front in it, read from the restored tabs.

## Things a real browser needs that the test browser did not

- The automation library swaps in a mock keychain by default, which cannot read cookies saved by a
  normal launch, so those switches are left out.
- It restores its last tabs, which also keeps session cookies. Work starts on a new blank page and the
  restored ones are closed before any navigation rules apply.
- Its own bars and notices shrink a hidden window. They are switched off in Aura's profile and the page
  area is set exactly, so takes stay 3840×2160.
- "Sign out" and takes that start signed out clear only the site being worked on, never Google's.
- A sign-in window that opens as a popup is allowed, held to the same origin rules, and is the page
  worked on until it closes. It is not filmed.

Aura's own written pages and animated scenes still use the test browser.

## Security

What the agent reads on a signed-in site goes to the agent's provider. A page or message can carry
text meant to steer the agent; the director is told to treat it as material, and the click approval is
the enforced backstop. The shared profile holds live sessions: it is readable only by the user, and
Settings can erase it.

## Not verified

Sessions over days, Chrome and Edge, recording a page's sound in a real browser, a hand-over driven
by a live agent, and whether particular CAPTCHAs accept the page inside Aura.
