# Aura beta: getting started

Aura records your screen, camera and microphone, edits the result on a timeline, and has an AI agent that can make
narrated videos for you.

## What you need

- A Mac with Apple Silicon (M1 or later) and macOS 15 or later.
- For the agent to make videos: the [Cursor CLI](https://cursor.com/cli), signed in with your own Cursor account.
  Recording and editing by hand work without it.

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

1. Install the Cursor CLI and sign in:

   ```sh
   curl https://cursor.com/install -fsS | bash
   agent login
   ```

2. Quit and reopen Aura. In **Settings ▸ Agent**, Cursor should show **Ready**.
3. In the chat, press **Set Up…** to download the agent's own browser (about 260 MB).

**What leaves your Mac.** Whatever the agent reads, including pages and files you attach, goes to Cursor under your
account. The agent cannot open files in your home folder or on other drives beyond the project it is working on, but
it can use the internet. Do not give it documents you would not send to Cursor. When a site needs signing in, Aura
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
