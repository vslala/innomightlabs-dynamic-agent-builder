# Aura beta: getting started

Aura records your screen, camera and microphone, edits the result on a timeline, and has an AI agent that can make
narrated videos for you: website walkthroughs, slides, and animated scenes with characters, fights and music.

## What you need

- A Mac with Apple Silicon (M1 or later) and macOS 15 or later.
- For the agent to make videos, one of:
  - an [InnomightLabs](https://innomightlabs.com) agent of your own, or
  - the [Cursor CLI](https://cursor.com/cli), signed in with your own Cursor account.

  Recording and editing by hand work without either.
- Free disk space. 4K video is large: allow about 1 GB for each minute you make.

## Install

1. Open `Aura.dmg` and drag **Aura** to **Applications**.
2. Open Aura. If macOS says it cannot be opened, go to **System Settings ▸ Privacy & Security**, scroll down and
   choose **Open Anyway**, then open Aura again.

   If there is no such button, run this in Terminal once:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Aura.app
   ```

3. Aura opens its studio window and adds an icon to the menu bar.

## Permissions

macOS asks the first time Aura uses your microphone or camera. For screen recording, turn Aura on under
**System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording**, then quit and reopen Aura.

When the agent first records the sound of a page, macOS asks to let Aura record audio from other apps. Allow it; Aura
records only the browser it is driving.

## The agent

Open **Settings ▸ Agent** and choose one.

**InnomightLabs.** On innomightlabs.com, create an agent, turn on Agent2Agent for it and make a key. In Aura, paste the
**Agent API key** (`pk_live_…`) and the **A2A client secret** (`a2a_live_…`), press **Save**, then **Test
Connection**. Keep the secret to yourself.

**Cursor.** Install the Cursor CLI and sign in, then quit and reopen Aura; Cursor should show **Ready**:

```sh
curl https://cursor.com/install -fsS | bash
agent login
```

Then, in the chat, press **Set Up…** to download Aura's own browser (about 260 MB). Animated scenes are drawn
with it too.

Try: *“Make a 30-second anime-style video with two characters you invent, a few lines of dialogue and music.”*
Characters, sets and moves it designs are kept in the **Library** tab for your next video. Cursor can see the pictures
it makes and checks its own work; InnomightLabs goes by Aura's text reports, so look its videos over.

**What leaves your Mac.** Whatever the agent reads, including pages and files you attach, goes to the agent you chose,
under your account. It works through Aura's own tools and cannot open your other files, but it can use the internet.
Do not give it documents you would not send to that service. When a site needs signing in, Aura
keeps the sign-in in your Keychain and the agent never sees it.

## The browser

Websites open in a browser that stays behind Aura; you see and use its page inside Aura. While the agent works, the
page fills the left of the window with the chat beside it, and **Take Control** hands it to you. When a site sends you a
one-time code, type it into the card in the chat: Aura enters it and the agent never sees it. Aura gives the browser a profile of its own, so the agent sees only
what you sign into there, never your everyday browsing.

**Settings ▸ Browser** shows which one. Your default browser is used if it can be:

- **Brave or Microsoft Edge** work as they are.
- **Google Chrome**, or another browser built on Chromium (**Choose Another Browser…**), needs Aura's extension added
  once. Press **Open**, and in that window go to `chrome://extensions`, turn on **Developer mode**, drag in the folder
  that **Show Extension Folder** reveals, then press **Done**.
- **Safari and Firefox** cannot be used. Aura uses its own browser instead.

Aura asks you before a click that pays for or deletes something.

## Downloads you may see

| What | Size | When |
| --- | --- | --- |
| Aura's browser | about 260 MB | When you press **Set Up…** |
| Transcription model | about 150 MB | The first time Aura writes down what was said, without asking |
| Voice Studio (narration in your voice) | about 1.9 GB | Only if you turn it on |
| Speech Replacement (rewrite what you said) | about 700 MB | Only if you turn it on; free, non-commercial use only |

Without Voice Studio, narration uses a macOS voice. Voice models need about 3 GB of free memory while speaking.

## Beta notes

- Recordings and projects are in `Movies/Aura`.
- There is no automatic update. To update, quit Aura and drag the new copy to Applications. If macOS asks for
  permissions again, grant them again.
- To remove Aura, delete the app. `Movies/Aura` and `~/Library/Application Support/Aura` hold your videos and
  downloads.

## Reporting a problem

Say what you did, what you expected and what happened, with a screenshot if you can. The **Activity** tab shows what
the agent did and why a step failed.
