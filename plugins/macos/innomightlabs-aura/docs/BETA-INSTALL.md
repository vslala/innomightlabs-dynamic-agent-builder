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
records only its own hidden browser.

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

Then, in the chat, press **Set Up…** to download the agent's own browser (about 260 MB). Animated scenes are drawn
with it too.

Try: *“Make a 30-second anime-style video with two characters you invent, a few lines of dialogue and music.”*
Characters, sets and moves it designs are kept in the **Library** tab for your next video. Cursor can see the pictures
it makes and checks its own work; InnomightLabs goes by Aura's text reports, so look its videos over.

**What leaves your Mac.** Whatever the agent reads, including pages and files you attach, goes to the agent you chose,
under your account. It works through Aura's own tools and cannot open your other files, but it can use the internet.
Do not give it documents you would not send to that service. When a site needs signing in, Aura
keeps the sign-in in your Keychain and the agent never sees it.

## Downloads you may see

| What | Size | When |
| --- | --- | --- |
| Agent browser | about 260 MB | When you press **Set Up…** |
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
