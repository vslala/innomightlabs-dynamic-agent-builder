# Aura Phase 10: Agent-driven video studio

| | |
| --- | --- |
| **Status** | 📝 Proposed |
| **Owner** | vslala |
| **Last reviewed** | 2026-12-27 |
| **Depends on** | Phase 3/4 edit model, Phase 8 `SpeechSynthesizing`, Phase 9 browser demo recorder (branch `feature/aura-video-maker-playwright-recorder`, not merged) |

> **Summary:** A person describes a video. An agent they choose (Cursor on their Mac over ACP, or an InnomightLabs
> cloud agent) explores the site, writes a storyboard, and after approval produces the video with Aura's tools:
> browser recording, narration in the person's cloned voice, slides, zoom and cursor effects, and rendering.
> Aura owns one video framework. Each agent is an interchangeable driver of it. ACP with Cursor is built first.

## Implementation notes

### Agent-first studio (built 2026-12-25)

The owner's direction: **the agent is the recorder.** The person makes projects and talks; the agent explores,
records and edits on its own. What that changes from the design below:

- **No approval gate.** The agent records without asking; the person asks for changes afterwards. `storyboard_propose`,
  approval digests and project allow-lists are not built. A take may visit only the sites the agent explored.
  Exploring may visit any https site.
- **One window** (`Studio/Views`) holds the studio and the editor, and opens maximized at launch: projects on the
  left, the preview in the middle, tabs on the right (**Chat**, **Transcript**, **Activity**, **Live**,
  **Scripts**, **Segments**) and the editor's timeline across the bottom, with a chip for each scene above it.
  The top bar holds Record, Add Recording, undo, redo and Export. The separate editor window, the manual
  browser-demo window and demonstration capture are removed. The menu bar recorder stays.
- **A video is scenes.** Each is scripted, recorded and redone on its own, and kept as
  `project/scenes/scene_NN_name/{scripts,videos}`: `script.md` (narration and what happens on screen),
  `script.json` (what the recorder replays) and one video per take (the take as it was recorded).
- **Signing in per scene.** A scene that shows signing in starts signed out. One whose sign-in comes first keeps
  the project's session, signs in off camera only if it lapsed, and films from its start page.
- **Editing** is always on the whole video (see [The shared timeline](#the-shared-timeline)). There is **one editor
  per recording in the app** (`TakeLibrary`): the edit file is written whole, so two editors would overwrite each
  other.
- **Tools** (`Studio/Tools`), served over MCP: `browser_open`, `browser_look` (optionally with a screenshot),
  `browser_click`, `browser_type`, `browser_press`, `browser_scroll`, `browser_sign_in`, `browser_sign_out`,
  `list_scenes`, `record_scene`, `get_script`, `reorder_scenes`, `delete_scene`, `video_timeline`, `video_edit`,
  `export_video`, `write_page`, `read_page`, `draw_diagram`, `draw_board`, `set_pronunciation`, `list_pronunciations`, `ask_user`, `show_attachment`, `browser_hand_over`, `job_status`. A scene's script is `SceneScript`, turned into a `DemoSpec`. Long work is a job
  because Cursor abandons a tool call after about 60 s.
- **Transport:** Aura's own binary run with `--aura-mcp-bridge` pipes the agent's stdio to a private Unix socket.
  The MCP protocol is small enough to speak directly; no SDK.
- **Permissions and confinement.** An agent reads pages and documents that others wrote, so it is confined by
  macOS, not by instructions. Every session runs under `sandbox-exec` (`Confinement`): nothing under `/Users` or
  `/Volumes` can be opened except the project's workspace, the agent's own settings and install, the Keychain and
  Aura itself. Cursor also gets its own settings and data folders (`~/Library/Application Support/Aura/Agent`),
  which refuse commands and file writes and allow Aura's tools; the person's settings, MCP servers and history are
  not used. This replaces the earlier claim that anything else is shown to the person: a person's own Cursor
  settings can allow everything without asking, and did. Cursor still asks before a tool Aura has not allowed,
  which Aura shows. Project hooks do not run over ACP. Network is not restricted: the agent's web access is Aura's
  browser, so what it can read in the project could still be sent somewhere by opening an address.
  Conversations begun before this cannot be resumed and start afresh. `sandbox-exec` is deprecated by Apple,
  though present and working in current macOS.
  Cursor may ask before it names the server, so `CursorProvider` also reads its MCP call title.
- **Edits** run through the editor's own view model (`TakeEditor`), and captions follow narration edits.
- **Takes are filmed from a hidden browser, in 4K.** The take's browser is headless and draws a 1440×810 page at
  3840×2160; `BrowserFrameSource` writes its screencast frames into the ordinary recorder at 60 fps, so pause,
  timing, events and the editor are unchanged. It needs no Screen Recording permission, works with the screen
  locked, and shows no window. Capturing the on-screen window gave 1440×812 on a non-Retina display. Window
  finding, viewport calibration and manual handover are removed: a hidden browser cannot be handed over. A sign-in
  that fails ends the take; the person signs in through the visible exploring browser, whose profile the take
  shares. Exploring is still on screen.
- **The agent writes its own pages** (`write_page`, `read_page`) for slides, title cards and diagrams, so a video
  is not limited to websites and the agent needs no shell or file access. They live in `project/pages/` and Aura's
  browser serves them to itself from `https://pages.aura.invalid`: no server, no port. CSS animations are held at
  their first frame until filming starts. A sign-in is never typed into one. No `.pptx` files are produced.
- **Explaining by drawing.** `draw_diagram` (mermaid flowchart or sequence, hand-drawn look) and `draw_board`
  (shapes placed on a whiteboard) make a page whose parts have names; each returns the names, layout problems and a
  picture. A scene's `draw` step strokes parts onto the screen for as long as its line takes to say, and `trace`
  runs a dot along arrows. The recorder performs both, so speech and drawing are in step without the agent
  estimating times; parts a scene will draw are hidden before filming, and `shown` keeps earlier ones. The stage is
  `aura-stage.js`, with mermaid 11.17.2 and rough.js 4.6.6 bundled (MIT, `drawing-licenses.txt`), so nothing is
  fetched. Diagram labels are SVG text: HTML labels in a scaled drawing lost their last letters at a take's scale.
  The real agent made a 50 s two-scene explanation this way, unprompted beyond the request.
- **Pronunciation.** Chatterbox reads spelling and takes no phonemes ("API" was heard as "appy", "SDK" as "state
  key"), so words are respelled just before speaking (`Pronunciations`); scripts and captions keep what was written.
  Capitals are spelled by letter name ("ay pee eye"), which was heard right 20 times in 20 where spaced capitals
  managed 10, with a small built-in list for words such as JSON and SQL. The person's entries win, edited in
  Settings ▸ Voice or by the agent (`set_pronunciation`). Takes still vary: AWS, LLM and OAuth were sometimes wrong.
- **Clarify, then produce** (supersedes "no approval gate" above). The agent researches, asks what the request
  means, agrees a plan, then records without further stops. `ask_user` puts questions it wrote for this request on a
  card in the conversation: options with what each means, a suggested one, room for "Other", and Skip. The tool
  returns at once and the agent ends its turn, so nothing times out while the person thinks; answers arrive as the
  next message. The first recording in a project is refused once if nothing was asked, as a reminder.
- **Attached documents.** PDFs, Word, PowerPoint, images and plain text are attached with the paperclip or by
  dragging, copied into `project/workspace/attachments/`, and given to the agent as paths, which it reads with its
  own tools (tested: PDF text and scanned pages). Word and PowerPoint it cannot open, so their text is written
  beside them when attached. `show_attachment` turns a page or picture into a file a slide can show. Excel, Keynote
  and Pages files are refused with advice to export them. A cloud agent would need the files uploaded instead.
- **The browser stays out of the way.** Exploring is hidden like filming, unless the person turns on "Show the
  browser window". The Live tab shows what the browser is doing either way, from a small preview the browser host
  keeps up to date. Keychain sign-in is unchanged. For a one-time code or CAPTCHA the agent calls
  `browser_hand_over`: the window appears at the sign-in page, started afresh with the password filled, the person
  finishes and presses Continue, and the window closes when the agent's turn ends. A site that asks for more no
  longer counts as a wrong password, so the saved one is kept.
- **Scrolling glides,** after waiting for the page to be tall enough: much of a page arrives after it loads.
- **Re-recording by talking.** The agent is told which scene is open. Speech rewritten in the editor is written
  back into that take's script, so recording again keeps the new words. Lines added afterwards belong to no step.
- **The conversation** renders markdown blocks, starts a new message after each action, and shows the agent's
  thinking dimmed.
- **Only Cursor** (ACP) is connected. The InnomightLabs cloud backend is not built.

Spikes answered: Cursor connects to the MCP server passed in `session/new`, asks permission for each call, passes
image results to the model, and times out a call after about 60 s.

Verified with the real Cursor agent on a local practice site, before scenes: explore, sign in, record a narrated
tour and change its closing line. With scenes, the agent's planning, exploring and sign-in were seen live, but the
screen was locked, so **no scene has yet been recorded by it**; rendering, joining, export and editing were checked
with generated stand-in takes. With the hidden recorder, the real agent then recorded two 3840×2160 scenes on the
practice site and re-recorded one on request, and a scripted scene on innomightlabs.com's public pages scrolled,
zoomed and clicked (9 s of video, 22 s to produce). **Not yet run on a real site with a real account**, or with the
Voice Studio voice.

### The shared timeline

The person and the agent work on the same video, on the same timeline. What is kept is each scene's own recording and
edit; `SharedTimeline` keeps the whole video and the scenes saying the same thing.

```mermaid
flowchart LR
    Person(["Person: timeline and transcript"]) --> W
    Agent(["Agent: video_timeline, video_edit"]) --> W
    Record(["Agent: record_scene<br/>Person: Record, Add Recording"]) --> S
    W["Whole video recording<br/>segments are hard links<br/>edit.json, transcript.json, cursor.json"]
    S["Scene recordings<br/>one edit.json each"]
    W -- "split what changed" --> S
    S -- join --> W
```

- **A real session folder** in `~/Movies/Aura` (`WholeRecording`): the scenes' files as segments (`screen.mov`,
  `screen-1.mov`, ...), `track_start` events placing them, a marker naming each scene and the markers the person set
  while recording.
- **Scenes are the record; the whole is derived.** `timeline.json` in the project remembers what both sides last
  agreed. A sync first hands each scene the fields that changed on its stretch of the whole (`WholeTimeline.part`
  and `apply`, pure), then rejoins if any scene changed. A cut across two scenes is split, and is one again when
  rejoined. When clips are added, removed or re-recorded the folder is rewritten and the open editor reloads in place.
- **The agent edits the same timeline** (`agentEdit`). Its changes apply at once, undo as one step, and are told
  apart from the person's: a scene edited by hand is marked, and `record_scene` refuses to record over it until the
  person has agreed.
- **The agent knows where the person is.** Each message carries the playhead, the scene under it and any selection.
- **Export** renders the whole recording, so every edit is in the file.
- **Recordings** are projects. A finished recording opens as a new one, or becomes a scene of the project whose
  Record button started it; an older one opens from the menu bar, or joins a project with Add Recording. The project
  gets a copy (`RecordingImport`, an APFS clone), so the original is never edited. Deleting a project removes its
  copies and keeps the originals and takes unless the person asks for them to go too.

Limits: one screen crop and one camera style apply to the whole video. Recording a scene again starts it with a fresh
edit: cuts and zooms made by hand on the old take stay with that take.

### Narration is the video's voice

What the agent speaks is not baked into the picture: the take's `screen.mov` has no sound, and each line is its own
clip placed by the edit (`NarrationLine`). It edits as a recorded voice does.

- **One Voice track.** The waveform is the microphone's and every line's clip together; lines sit on it as blocks,
  clicked to rewrite and dragged to move, without being spoken again. A dragged line stays between its neighbours.
  Level and mute apply to the lines too.
- **Room** (`NarrationLayout`, pure). A line has the time up to the next line, or the end. One longer than that holds
  the picture there while it finishes (`TimeMap` holds, as speech replacement does), so a longer rewrite is never
  refused and two lines never talk at once. Nothing is stored for this: it follows from the lines.
- **Word times** (`WordTimer`). After a line is spoken its clip is transcribed on this Mac and matched to the written
  words (`WordAlignment`), and saved on the line, so cutting a word is exact. Recordings made earlier get them when
  opened. A line that holds the picture has its words fitted into its room, so cuts there are approximate.
- **Remove silences** cuts the gaps between lines, and quiet on the microphone, taking the picture with it.

### Sound

Besides the voice, a video carries what a page plays and effects placed on it.

- **Page sound.** A scene with `sound: true` lets the hidden browser play (without `--mute-audio`), keeps a silent
  stream open so it has an audio process from the start, and takes only that process tree with a Core Audio process
  tap (`ProcessAudioTap`), muted at the speakers. The take records it as the system-audio track
  (`BrowserSoundSource`), ducking under narration. Written pages start sounds on the `aura:play` event, fired as
  filming starts. macOS asks once for permission to record audio (`NSAudioCaptureUsageDescription`).
- **Sync.** Filmed frames reach Aura a little after the browser draws them. Each carries its draw time; the median
  lateness moves the captured sound (and drawing sounds) later to match. Measured within 40 ms.
- **Effects** (`SoundEffect`) are on the edit like narration lines, each with its own copy in the recording's
  `effects/`, on an **Effects** track: added from the **Add Sound** menu, dragged or dropped from Finder, set and
  removed by hand or by the agent (`set_effect`, `remove_effects`).
- **Library** (`SoundLibrary`). Aura's sounds are synthesized (`SoundSynth`), so videos carry no licence. The
  person's files live in `Movies/Aura/Sounds`, shared by every project; attaching audio to a project adds it.
- **Mixing** (`VolumeEnvelope`, pure). Lanes keep their level keyframes; **volume ranges** lower, mute or fade a
  stretch with short ramps, and **ducking** lowers a lane while anyone speaks, from narration and the recorded
  voice's words. Effects duck unless turned off; page sound ducks on agent takes.
- **Drawing sounds** (`drawing_sounds`) place pen and pop effects as parts are drawn, so each can be edited.

### Browser demo, sign-in and narration (built 2026-12-25)

The Phase 9 recorder is merged. Departures from the design below:

- **The storyboard is the Phase 9 `DemoSpec`** for now: one browser scene. `StoryboardKit` and other scene kinds
  come when a video needs more than a browser.
- **Aura's own Chromium, not Google Chrome.** `BrowserEngineInstaller` downloads Node, `playwright-core` 1.66.1 and
  Chrome for Testing 161 with pinned hashes, on consent. Its password manager is switched off in each profile: its
  "Save password?" prompt was filmed, showing the username, and it would have kept its own copy.
- **Sign-in** is a spec action, `{"action": "signIn", "doneWhen": …}`, not a tool. When the sign-in is filmed, the session is cleared
  before rehearsal and take, so both sign in the same way. The take pauses while signing in. A saved sign-in that fails
  once is forgotten and the browser handed to the person.
- **Login Keychain, not the data protection keychain**, which refused development builds
  (`errSecMissingEntitlement`, -34018). Another program reading an item makes macOS ask the person. Revisit with
  Developer ID signing.
- **Narration uses the Voice Studio voice** when there is one, joined by `SpeechStitcher`; otherwise a macOS voice.
- **Captions** come from the narration lines, written as the take's `transcript.json`.

Verified end to end on a local practice site with a test password and a macOS voice: rehearsal, sign-in, recording,
and an MP4 with SRT exported from the editor. No filled sign-in field appears in any frame.

## Terms

| Term | Meaning here |
| --- | --- |
| ACP ([Agent Client Protocol](https://agentclientprotocol.com)) | JSON-RPC between an app and a coding agent. **Aura is the ACP client.** The agent CLI (`agent acp`) is the ACP server, started by Aura as a child process. |
| MCP | How an agent is given tools. **Aura is the MCP server** for its video tools. |
| Backend | A way of reaching an agent: `acp` or `innomightlabs`. |
| Aura tool | One capability Aura offers an agent, such as `scene_record`. |
| Storyboard | The declarative description of a video. |

Neither backend calls a model directly. Both talk to an agent that runs its own loop.

## Goals and non-goals

Goals

1. A person picks their agent: **Cursor (ACP)** or **InnomightLabs (cloud)**.
2. Adding another ACP agent is one descriptor. Adding a tool, effect or scene kind is one file plus one registration.
3. Both backends use the same tools, the same validation and the same approval rules.
4. The agent explores a site and drafts the flow and script. Nothing is recorded before the person approves.
5. Narration in the person's own voice, produced on the Mac.
6. Deterministic takes: no model is in the loop while recording.
7. Aura signs in to sites with credentials the person saved. No agent ever sees them.
8. A free, downloadable, notarized app.

Non-goals (this phase): music, vertical formats, multiple narrators, unattended generation, browsers other than
Google Chrome, Intel Macs.

## What was verified

Checked on 2026-12-25 with Cursor CLI `2026.12.23-045d656`.

| Fact | How |
| --- | --- |
| `agent acp` speaks ACP protocol version 1 | `initialize` handshake |
| It advertises `loadSession`, image prompts, and MCP over HTTP and SSE | same |
| Its auth method is `cursor_login` (reuses `agent login`) | same |
| It does **not** advertise `sessionCapabilities.systemPrompt` | same |
| All ACP agents must support stdio MCP servers passed in `session/new` | [Session setup](https://agentclientprotocol.com/protocol/v1/session-setup) |
| `session/request_permission` is optional for agents; remembered decisions belong to the agent | [Tool calls](https://agentclientprotocol.com/protocol/v1/tool-calls) |

Credential spike (2026-12-25, same version):

| Finding | Consequence |
|---|---|
| `session/new` works with only `CURSOR_AUTH_TOKEN`, or only the stored `agent login` | No `authenticate` in the handshake |
| Without either, it fails with `-32000` | Aura reports that sign-in is needed |
| `session/new` needs a trusted workspace | Start `agent acp --trust` in the workspace folder |
| `session/load` in a new process restores the conversation | Sessions can be resumed |

The CLI also tries to save a supplied token to the Keychain. Whether a token for another account replaces the stored
login was not tested. An app opened from Finder does not see shell variables, so the stored login is the normal path.

Not verified, and resolved by the [phase 0](#delivery) spikes:

| Question | If the answer is no |
| --- | --- |
| Does Cursor connect to the MCP server passed in `session/new`? | Write `.cursor/mcp.json` in the workspace folder. |
| Does it ask permission for MCP calls, and can Aura's own tools be told apart reliably? | The person answers each request. |
| How long may an MCP call run before Cursor gives up? | Long tools are already jobs; lower `wait_seconds`. |
| Do image results from MCP tools reach the model? | `preview_frame` also returns a text description of the layout. |
| Does `agent --sandbox enabled acp` confine its commands? | State that commands are unconfined (see Safety). |
| Does it use client-provided `terminal/*` when offered? | Keep `terminal: false`. |
| Can a Developer ID build of Aura use the data protection keychain (it needs an entitlement and a provisioning profile)? | Revisit [Sign-in](#sign-in): the older keychain protects secrets less well. |

Cursor's model runs on Cursor's servers. ACP makes tool execution local, which removes round trips per tool call. It
does not make the model itself faster, and usage counts against the person's Cursor plan.

## Design

### Components

```mermaid
flowchart TB
    subgraph ui [Aura UI]
        Dash[Dashboard]
        Chat[AgentPanel]
    end
    subgraph agentkit [AgentKit]
        Sess[AgentSession]
        Acp[ACPBackend]
        Cloud[InnomightLabsBackend]
    end
    subgraph toolkit [ToolKit]
        Mcp[MCPAdapter]
        Host[ToolHost]
        Tools[AuraTools]
    end
    subgraph engines [Engines]
        Board[StoryboardKit]
        Browser[PlaywrightHost]
        Voice[Chatterbox]
        Render[ProjectRenderer]
    end
    Cursor[["agent acp"]]
    Api[["InnomightLabs API"]]

    Dash --> Chat
    Chat --> Sess
    Acp -.->|implements| Sess
    Cloud -.->|implements| Sess
    Acp <-->|"ACP over stdio"| Cursor
    Cursor <-->|"MCP over stdio shim"| Mcp
    Cloud <-->|"SSE and HTTPS"| Api
    Cloud -->|client tool calls| Host
    Mcp --> Host
    Host --> Tools
    Tools --> Board
    Tools --> Browser
    Tools --> Voice
    Tools --> Render

    classDef new fill:#e6f4ea,stroke:#2e7d32,color:#1b3a1f
    classDef existing fill:#e8eef7,stroke:#3a5a8c,color:#1a2b45
    classDef external fill:#fdf2e3,stroke:#b26a00,color:#4a2c00
    class Dash,Chat,Sess,Acp,Cloud,Mcp,Host,Tools,Board,Voice new
    class Browser,Render existing
    class Cursor,Api external
```

Green is new, blue extends existing code, orange runs outside Aura. Both backends reach the engines only through
`ToolHost`.

### Modules

A local Swift package, so dependency direction is enforced by the compiler rather than by review.

```text
plugins/macos/innomightlabs-aura/Packages/AuraCore/Sources/
  AgentKit/        AgentBackend, AgentSession, AgentEvent, JSONRPCPeer, LineProcess
  AgentACP/        ACPBackend, ACPAgentDescriptor, ACP message types
  AgentCloud/      InnomightLabsBackend, sign-in, SSE
  ToolKit/         AuraTool, ToolHost, PermissionGate, JobStore, ToolJournal
  ToolKitMCP/      MCP server adapter
  StoryboardKit/   model, validation, compile (no AVFoundation, no SwiftUI)
  aura-mcp/        stdio-to-socket shim, bundled in the app
```

`AgentKit` and `AgentACP` are built; the rest follow their phases. `AgentKit` knows nothing about video. `ToolKit` knows nothing about agents. The app target implements the tools and
connects the two. `LineProcess` (spawn, newline-delimited JSON, process-group teardown) serves ACP agents, and the
branch's `PlaywrightBrowserHost` moves onto it when merged.

## Agent layer

```swift
public protocol AgentBackend: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// Never throws: the result is what the picker shows.
    func readiness() async -> AgentReadiness      // .ready, .notInstalled, .needsSignIn(hint), .failed
    /// Interactive. Only when the person asks to sign in.
    func signIn() async throws
    func openSession(_ request: SessionRequest) async throws -> any AgentSession
}

public protocol AgentSession: Sendable {
    /// Persisted with the project and passed back in `SessionRequest.resuming`.
    var resumeToken: String? { get }
    func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error>
    func cancel() async
    func close() async
}

public enum AgentEvent: Sendable {
    case text(String)
    case thought(String)
    case plan([PlanEntry])
    case tool(ToolActivity)                  // started, updated, finished
    case permission(PermissionRequest)       // answered through request.respond(_:)
    case finished(StopReason)
}
```

The UI renders `AgentEvent` and never sees ACP or SSE. This also replaces the A2A transport behind `EditSuggesting`,
so the chat works with either backend.

### Choosing an agent

There is one settings window, opened from the studio or the menu bar. **Agent** lists what `AgentSelection` offers,
with readiness and sign-in: every ACP provider, and **InnomightLabs**, whose keys are entered on the same card.
**Voice** holds Voice Studio, pronunciations and Speech Replacement.

The chat uses the agent chosen there. An ACP agent works with Aura's tools. InnomightLabs is an `EditingAgent`: it
cannot call tools yet, so over A2A it is sent a digest of the whole video, answers with edit operations, and Aura
makes them at once. It cannot record or browse until [client tools](#innomightlabs-backend) are built.

### ACP backend

`ACPBackend` is the one ACP client. Each vendor is a strategy, `ACPProvider`, that says only where it departs from
the protocol. Adding an agent is one conforming type and one entry in `ACPProviders.all`.

```mermaid
flowchart LR
    UI[Dashboard] --> Reg[ACPProviders]
    Reg --> Cur[CursorProvider]
    Cur -.->|implements| Prov[ACPProvider]
    Back[ACPBackend] -->|asks for vendor behaviour| Prov
    Back --> Sess[ACPSession]
    Sess --> Peer[JSONRPCPeer]
    Peer --> Proc[LineProcess]
    Proc <-->|"ACP over stdio"| Cli[["agent CLI"]]

    classDef new fill:#e6f4ea,stroke:#2e7d32,color:#1b3a1f
    classDef external fill:#fdf2e3,stroke:#b26a00,color:#4a2c00
    class UI,Reg,Cur,Prov,Back,Sess,Peer,Proc new
    class Cli external
```

*The dashboard is not built yet. Everything right of it is in `Packages/AuraCore`.*

| `ACPProvider` member | Plain ACP default | Cursor |
|---|---|---|
| `executableCandidates`, `arguments` | none, required | `agent` in its usual folders, `acp --trust` |
| `authMethodID`, `signInHint` | none, required | `cursor_login` |
| `environmentKeys` | none | `CURSOR_AUTH_TOKEN`, `CURSOR_API_KEY`, `CURSOR_API_ENDPOINT` |
| `prepare(workspace:instructions:)` | nothing | writes `AGENTS.md` |
| `preface(for:)` | the instructions | points at `AGENTS.md` |
| `isSignInRequired(_:)` | error `-32000` | default |
| `handle(_:_:)` (vendor extensions) | method not found | default |

- **Discovery.** An app opened from Finder does not inherit the shell `PATH`, so Aura checks
  `executableCandidates`. A candidate is accepted only if its `initialize` response offers `authMethodID`.
  Choosing a file by hand comes with the dashboard.
- **Handshake.** `initialize` with `fs` and `terminal` false, then `session/new` with `cwd` and `mcpServers`.
  `authenticate` is **not** part of it: it starts a browser login even when already signed in. `signIn()` calls it,
  only when the person asks.
- **Process.** It starts in the workspace folder, because `--trust` applies to the process's directory and not to the
  `cwd` in `session/new`. It leads its own process group and inherits only basic variables and the provider's keys.
- **Streaming.** `session/update` maps to `AgentEvent`. An unknown update kind is ignored.
- **Requests from the agent.** `session/request_permission` becomes `.permission`. Other methods go to the provider,
  and an unhandled one is answered with `-32601`, so it degrades instead of hanging.
- **Cancel.** Send `session/cancel`, answer every pending permission request with `cancelled` (required by the
  protocol), and keep reading updates until the prompt returns.
- **Resume.** `session/load` when `loadSession` is advertised. The MCP server list is sent again.

### Instructions

One file, `director.md`, describes how to make a good video: explore before scripting, one idea per scene, narration
under two sentences per step, propose before recording, check frames before rendering.

| Backend | Delivery |
| --- | --- |
| Agent advertising `systemPrompt` | `session/new` with mode `append` |
| Cursor (does not) | `AGENTS.md` written into the workspace, MCP server `instructions`, and a short preface on the first prompt |
| InnomightLabs | The blueprint's `instructions` |

## Tool framework

A tool is defined once and served to both backends.

```swift
public protocol AuraTool: Sendable {
    associatedtype Input: Decodable & Sendable
    var spec: ToolSpec { get }       // name, description, JSON schema, risk
    func run(_ input: Input, in context: ToolContext) async throws -> ToolOutput
}

public enum ToolRisk: Sendable { case reads, changesProject, drivesBrowser, usesVoice, usesCredential }
```

`ToolHost.call(name, arguments)` is the only way a tool runs. In order: look up, decode strictly (unknown fields are
errors), check preconditions and consent, run, cap the output size, journal the call. Errors are typed and name the
field and the fix, because the agent repairs its own mistakes from them.

| Tool | Purpose |
| --- | --- |
| `project_read` | Storyboard, scene states, assets |
| `storyboard_apply` | A list of `ProjectOperation`s; one undo step |
| `storyboard_propose` | Show the storyboard to the person and end the turn |
| `browser_open`, `browser_inspect`, `browser_act` | Explore an allowed site; `inspect` returns elements with verified targets |
| `browser_sign_in` | Ask Aura to sign in on the current page; returns status only ([Sign-in](#sign-in)) |
| `scene_record` | Rehearse and record one approved browser scene |
| `slide_render` | Render an HTML slide or animation from the workspace |
| `narration_speak` | Synthesise the narration lines of a scene |
| `preview_frame` | One rendered still |
| `video_render` | Render the project |
| `asset_import` | Bring a workspace file or cloud artifact into the project |
| `session_read`, `edit_suggest` | Digest and edit suggestions for an existing recording |
| `job_status` | Wait up to 25 s for a long job |

- **Long work is a job.** Recording and rendering return `job_id` at once. No agent's tool timeout matters.
- **Approval is a turn boundary, not a waiting call.** `storyboard_propose` returns `awaiting_approval` and the turn
  ends. Aura sends the next prompt when the person decides.
- **Approval is enforced in code.** It stores a digest of every browser action, target, parameter and allowed
  origin. `scene_record` refuses when the current digest differs. Changing narration or effects needs no new
  approval. The record lives in Application Support, outside the agent's workspace.

### MCP adapter

The app serves MCP over a Unix socket. `aura-mcp` is a byte pipe from stdio to that socket, so it works with every
ACP agent and opens no TCP port.

```json
{"name": "aura", "command": "/Applications/Aura.app/Contents/MacOS/aura-mcp", "args": [],
 "env": [{"name": "AURA_MCP_SOCKET", "value": "<path>"}, {"name": "AURA_MCP_TOKEN", "value": "<per session>"}]}
```

The socket directory is `0700`, the socket name is short (macOS limits the path to 104 bytes) and the first line must
carry the token.

Dependency (CONTRIBUTION.md §9):

```text
Need: an MCP server.
Why the existing stack is insufficient: Aura has no MCP implementation.
Why this choice is the smallest adequate solution: modelcontextprotocol/swift-sdk is already resolved transitively
  (0.12.1, through speech-swift), so it becomes a direct dependency without a new download.
New operational/conceptual cost: a protocol version to keep current; a small shim binary to sign.
```

The ACP client is written by hand: newline-delimited JSON-RPC and about a dozen message types.

### A full turn

```mermaid
sequenceDiagram
    autonumber
    participant U as Person
    participant A as Aura
    participant C as Cursor
    participant T as ToolHost

    A->>C: initialize, authenticate
    A->>C: session/new (cwd, mcpServers)
    U->>A: Make a demo of creating a chatbot
    A->>C: session/prompt
    C->>T: browser_inspect, browser_act
    T-->>C: elements with targets
    C->>T: storyboard_apply
    C->>T: storyboard_propose
    C-->>A: stopReason end_turn
    A->>U: Review scenes, sites and script
    U->>A: Approve
    A->>C: session/prompt (approved)
    C->>T: narration_speak, scene_record
    T-->>C: job_id
    C->>T: job_status, preview_frame
    C->>T: video_render
    T-->>A: finished video
```

*Cursor reaches `ToolHost` through the MCP shim. `session/update` notifications stream to the UI throughout.*

## InnomightLabs backend

The cloud agent already has tools: research, code execution, image generation and files. They run in the cloud. Aura
adds only what must happen on the Mac: the storyboard, browser recording, voice, preview and rendering. Cloud-made
files arrive with `asset_import`.

**Sign-in.** Native PKCE, as the mobile app does. The API supports one native app today, so `auth/apps.py`,
`auth/app_tokens.py` and settings gain a second app name and scheme (`aura`). Pasted A2A and API keys are removed.

**Setup in one step.** The API owns the agent's prompt and skills, as a blueprint
`api/src/blueprints/examples/aura-video-director.yaml` with `provider` and `model` parameters.

1. `GET /settings/providers`. If none is configured, send the person to Settings.
2. `GET /blueprints/examples/aura-video-director`.
3. `POST /blueprints/deployments`. The kit it creates gives versioned updates and removal.

The prompt and cloud tools can then change without an app release. A contract test keeps the blueprint's
instructions equal to `director.md`, which Aura copies from the repository at build time.

**Client tools.** New in `api/src/client_tools/`:

- The message declares capabilities. Tools are offered only then, only to the `OWNER` actor, through a `ToolFamily`
  in `agents/architectures/krishna_memgpt_families.py`.
- Schemas are server-owned: a manifest generated from the Swift registry and committed to the API, with a contract
  test on each side.
- A handler emits `CLIENT_TOOL_CALL` and waits while the turn stays alive. Aura claims the call (once), runs it
  through `ToolHost`, and posts the result.
- Results are wrapped as `{"ok": true, "client_result": …}`, so page text cannot trigger consent cards or job
  polling (`agents/tool_results.py`).
- Waits send keepalives. Stop cancels. A backend restart loses the turn; the project on disk survives.

The consent pause (`consent/`) is not reused: it ends the turn on every call and pauses only one call per batch.

## Storyboard

```json
{"format": "aura-video/v1", "title": "Create a chatbot",
 "allowedOrigins": ["https://app.innomightlabs.com"],
 "scenes": [
   {"id": "intro", "kind": "slide", "source": "slides/intro.html", "seconds": 3},
   {"id": "create", "kind": "browser", "startURL": "https://app.innomightlabs.com/dashboard",
    "steps": [{"id": "s1", "action": "click", "target": {"candidates": [{"role": "button", "name": "New agent"}]},
               "narration": "Create a new agent."}],
    "effects": [{"type": "zoom", "on": {"step": "s1"}, "strength": "medium"}],
    "transition_in": {"type": "crossfade", "seconds": 0.4}}]}
```

- The agent never writes coordinates or timestamps. It names steps; `compile` resolves positions and times from the
  take's action log.
- Scene kinds: `browser`, `slide`, `animation`, `image`, `video`. Effects: zoom, cursor, click ripple, highlight,
  captions. Transitions: cut, crossfade, fade to black.
- Each kind of scene and effect is one strategy (schema, validate, compile), chosen by one function.
- The person and the agent both edit through `ProjectOperation`, with undo, mirroring `EditOperation`.
- Unknown fields are errors. Errors name the scene, step and field.

On disk:

```text
~/Library/Application Support/Aura/Projects/<id>/   storyboard.json, approvals.json, journal.jsonl
~/Movies/Aura/Projects/<id>/workspace/              agent's cwd: AGENTS.md, slides/, assets/
~/Movies/Aura/Projects/<id>/{takes,narration,renders}/
```

Each take is an ordinary Aura session, so the existing editor can fine-tune it.

## Production engines

**Browser.** Start from the Phase 9 branch. Keep `BrowserDriving`, `PlaywrightBrowserHost`, the viewport calibrator,
zoom and cursor rendering and the narration cache. Split `ReplayEngine.swift` (627 lines) and
`aura-browser-host.mjs` (764 lines) by responsibility. Its `snapshot()` returns only tag names, so the agent cannot
see the page: copy `infra-cli-runner/src/infra_cli_runner/studio/inventory.js` in at build time and port the target
verification from `studio/targets.py`. Sign-in is described in [Sign-in](#sign-in).

**Rendering.** Extract a headless `SessionRenderer` (probe, load edit, resolve, build, export) from
`Review/ReviewViewModel.swift`, which is the only place that sequence exists today. `ProjectRenderer` appends each
scene's composition at an offset, with alternating A/B tracks for transitions. Stills and slides are pre-rendered to
`.mov`. Inserted scenes never enter a take's `TimeMap`; splitting a take makes two scenes over ranges of it.

**Slides and animations.** HTML rendered frame by frame in Chrome with a faked clock, as
`infra-cli-runner/.../studio/scenes.py` does, encoded with `AVAssetWriter`.

**Python.** A pinned, hash-checked Python with Pillow, matplotlib and numpy, installed on consent. Aura puts it on
the ACP agent's `PATH`, so the agent's own shell produces charts and images into the workspace.

**Voice.** `ChatterboxSpeechEngine` conforms to `SpeechSynthesizing`; `ChatterboxTTS` is in the already pinned
`speech-swift`. Voice Studio is the **Voice** page of the settings window (built 2026-12-25):

1. **Install.** `SpeechEngineInstaller` with `SpeechModelBundle.chatterbox`, on consent. Each bundle has its own
   folder and consent record, and its own `SpeechEngineHub`. The model loads from the verified folder
   (`fromPretrained(localDir:)`), so the library downloads nothing itself.
2. **Sample.** Record while reading a shown script, or upload a file of up to three hours. `VoiceSampleCheck`
   refuses fewer than 10 s of speech, a level that is too low and clipping, warns about noise, trims, and keeps at
   most 20 s. A recording ends with a consent sentence checked by on-device transcription (last, so the model's
   opening seconds are narration); an upload needs a ticked statement that it is the person's voice or they have
   permission.
3. **Profile.** Chatterbox is zero-shot: nothing is trained. `VoiceProfileStore` keeps the prepared reference, the
   chosen style, one spoken sample per style, and sometimes a longer reference. The conditioning is recomputed for
   each sentence, inside the library's `clone`; caching it would mean copying that function.

4. **Style.** `VoiceStyle` (steady, natural, expressive) is a preset of `exaggeration` and `cfgWeight`. One sentence
   is spoken in each and the person picks by ear.
5. **Try it.** Type a script, create the audio, then play or save it. The model speaks a sentence at a time; all
   are made first and `SpeechStitcher` joins them, replacing the model's dead air with a pause that follows the
   punctuation. Playing while still generating was dropped: generation is slower than speech, so it stuttered.

The sample and profile never leave the Mac. Voice Studio speaks English only for now. Narration and speech
replacement do not use it yet.

Measured on the owner's Mac (16 GB, Release build, synthetic `say` voice): a sentence takes about 1.2 times its
own length to make, more on the first call while the model loads.
A Debug build is slower, about 1.7 times. Peak process footprint was 4.9 GB, with the transcriber also loaded.

**Apple Silicon only.** `speech-swift`'s Chatterbox sources do not compile for Intel, so `scripts/package.sh`
archives with `ARCHS=arm64`. A project setting does not reach package targets.

#### Uploads

```mermaid
flowchart LR
    File[Uploaded file] --> Scan[SoundScanning<br/>speech and music per window]
    Scan --> Clean[CleanSpeech<br/>stretches without music]
    Clean --> Pick[Up to 5 parts<br/>person plays and picks one]
    Pick --> Short[reference.wav<br/>up to 20 s]
    Clean --> Match[SpeakerComparing<br/>same voice as the pick]
    Pick --> Match
    Match --> Long[reference-long.wav<br/>pick first, up to 60 s]
```

*Nothing is learnt until the person picks a part.*

- **Music.** `SystemSoundScanner` uses the classifier built into macOS (`SoundAnalysis`), 1 s windows overlapping by
  half. It streams the file. `CleanSpeech` drops windows with a music score of 0.38 or more, so talking over music is
  dropped too. Music is skipped, not removed from under speech.
- **Several people.** The classifier only hears "speech". Parts are offered from across the file, each is checked
  for a change of voice and labelled, and the person picks by ear.
- **Longer sample.** The model's first 10 s decide most of the delivery; only the voice fingerprint reads the whole
  reference. So the pick always comes first, and other stretches are added only when their fingerprint matches it
  (cosine similarity 0.86 or more). The person compares both by ear; the shorter one is used until they choose.

Measured on 2026-12-25 with synthetic voices and music (a mock podcast: intro, host over music, host, guest, host,
outro): music and talking over it were left out; the one part spanning a change of speaker was flagged; no guest audio
reached the host's longer sample; one voice against itself scored 0.93 or more and different voices 0.84 or less; an
hour scanned in 12 s. **Not yet measured on a real podcast**, whose voices vary more and whose classifier scores may
differ, so both thresholds may need adjusting.

| | F5-TTS (today) | Chatterbox |
| --- | --- | --- |
| Model licence | CC BY-NC 4.0 | MIT |
| Download for the Swift port | about 0.7 GB | about 1.85 GB (MLX fp16, with the speech tokenizer) |
| Reference | audio and its transcript | audio only |
| Upstream | maintained code | declared retired research, August 2026 |

Chatterbox replaces F5 if it passes a listening test on the owner's voice; F5 is then removed. Upstream Chatterbox
watermarks its output; no watermarking was found in the Swift port's decoder, so the consent step matters.

One `PinnedDownloadInstaller` replaces `SpeechEngineInstaller` and `BrowserEngineInstaller`, and also installs
Python.

## Sign-in

The person enters only a username and password. Aura reads the host from the browser, saves the sign-in for that
host in the macOS Keychain, and fills it in whenever that host asks again. The agent calls `browser_sign_in` with no
arguments and learns only whether it worked. This replaces the Phase 9 rule that sign-in is always a manual handover;
handover remains the fallback.

```swift
/// Shown in Aura's UI. No tool returns it.
struct SavedSignIn: Sendable {
    let id: UUID
    let username: String     // to choose between accounts on one host
    let hosts: [String]      // read from the browser, never typed or supplied by an agent
}

protocol CredentialVault: Sendable {
    func signIns(for host: String) async throws -> [SavedSignIn]
    func save(username: Secret, password: Secret, host: String) async throws -> SavedSignIn
    /// Called only by the sign-in code. `Secret` is not Codable and prints as "<redacted>".
    func secrets(for id: UUID) async throws -> (username: Secret, password: Secret)
}
```

**Which host.** The host of the frame that holds the sign-in field, so a redirect to an identity provider or an
embedded login form is recorded correctly. It matches exactly: a subdomain or a shared hosting domain never matches
by suffix.

- Nothing saved for the host: Aura shows the host in large type with username and password fields. The tool returns
  `waiting_for_person` and the turn ends, as for storyboard approval. The sign-in is saved only after it succeeds.
- Saved: Aura fetches it and fills it straight away, without asking. With several accounts for one host it uses the
  project's last choice, or else the most recently used one; the person can switch in Aura.
- A saved password that fails is tried once, never in a loop that could lock the account. Aura then asks the person to
  update it.
- A flow that reaches a host with nothing saved asks for it, as above. If that host is not one of the project's
  allowed sites (a redirect), the prompt says which site sent the browser there.

Saving a sign-in is the consent to use it. After that, what limits an agent is the project's allowed sites.

**Storage.** The person types into a secure field in Aura, never into the chat. Each sign-in is one Keychain item in
the data protection keychain (`kSecUseDataProtectionKeychain`, Aura's access group only,
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), so other programs, including an agent's shell, cannot ask for it.
The hosts are stored inside the same item: in a file, an agent with a shell could add its own. The current
`Keychain` helper in `Agent/AgentSettings.swift` uses the older keychain, where another program can ask for an item
and the person can choose "Always Allow". The vault does not reuse it as it stands.

```mermaid
sequenceDiagram
    autonumber
    participant Ag as Agent
    participant T as ToolHost
    participant V as CredentialVault
    participant B as BrowserHost
    participant U as Person

    Ag->>T: browser_sign_in()
    T->>B: which host holds the sign-in field?
    B-->>T: host over https
    T->>V: signIns(for host)
    alt nothing saved
        T->>U: ask for username and password, showing the host
        U-->>T: typed into Aura
    else saved
        T->>V: secrets(id)
        V-->>T: username, password
    end
    T->>B: fill and submit (stdio pipe)
    B-->>T: signed in, or needs the person
    T->>V: save, if new and successful
    T-->>Ag: status only
```

*The secret goes from the Keychain to the page through Aura. Nothing in the agent's direction carries it.*

Rules the sign-in code enforces:

- Fill only over `https`, and only when the field's own frame is on a saved host. A prompt injection or lookalike
  page finds nothing saved, and the person sees its real host before typing anything.
- A password goes only into `input[type=password]`. Otherwise a confused agent could put it into a comment box.
- One-time codes are not stored. The person types them into Chrome.
- Aura picks the fields from standard form attributes and does the whole fill and submit. The agent supplies no
  selectors. A form it cannot recognise, a CAPTCHA, a passkey or a refused automated browser is handed to the person.
- While sign-in runs, every other browser and preview tool is refused. A field still holding a secret after a failed
  sign-in is cleared before the agent regains control.
- No tool returns a field value. Secrets are left out of the tool journal and the action log. Recording has not
  started, or is paused.

A storyboard step `{"action": "sign_in"}` is covered by the approval digest, and the project remembers which account
was chosen, so a re-take signs in without asking again. The Chrome profile is kept per site, so most sessions need no
sign-in at all. "Forget" deletes both the Keychain item and the profile. Passkeys, SMS codes and device approval stay
manual.

Two things this does not protect:

- **The signed-in pages.** Inspection results and preview frames go to the agent, and so to its model provider.
- **The session.** Cookies live in the Chrome profile on disk. An agent with an unrestricted shell could try to
  reuse them. Recommend a demo account.

## Safety and privacy

**An ACP agent's own tools are not under Aura's control.** It runs as the person, with its own shell and file
access, and its own settings decide whether it asks first. On the machine checked, Cursor was in `allowlist`
approval mode with its sandbox disabled; a person who chose "run everything" is never asked. The protocol makes
permission requests optional. The agent also reads web pages, which may carry instructions aimed at it.

What Aura does:

- Says this plainly before the first ACP session.
- Sets `cwd` to the project workspace. Never passes `--force`, `--yolo` or `--approve-mcps`.
- Enables the agent's sandbox if the spike shows it works in ACP mode.
- Shows every permission request with the full command, and every tool call in an activity list.
- Never chooses `allow_always` on the person's behalf.

What Aura does guarantee, for its own tools: sites must be allowed before the browser opens them; recording needs an
approved digest; credentials are never returned by a tool (see [Sign-in](#sign-in)); the voice sample is never
returned by any tool. Storing approvals outside the workspace prevents accidents, not an agent with an unrestricted shell.

The cloud agent runs no commands on the Mac.

Exploring and rehearsing perform real actions on the site, so Aura recommends a demo account.

## Extending

| To add | Change |
| --- | --- |
| Another ACP agent | One `ACPAgentDescriptor` and its handshake fixture |
| A tool | One `AuraTool` type and its registration; regenerate the API manifest |
| An effect or scene kind | One strategy in `StoryboardKit` and its renderer |
| Another kind of backend | One `AgentBackend` conformer |

## Existing defects to fix on the way

Found by reading the code, not reproduced. Each gets a failing test first. Phase numbers refer to
[Delivery](#delivery).

| Phase | Defect |
| --- | --- |
| 2 | The agent digest receives the edited duration, so words near the end drop out after cuts |
| 2 | An unreadable or newer `edit.json` can be overwritten by a blank one |
| 1 | Undoing a narration rewrite still plays the new audio |
| 1 | Accepting several narration drafts runs them concurrently |
| 1 | A partial `set_cursor_style` resets the other fields |

## Validation

- **ACP.** A scripted fake agent process covers handshake, streaming, permission, cancel, unknown methods, a crash
  mid-turn and resume. A manual run against the installed Cursor CLI before each release.
- **ToolKit.** Unknown fields, missing approval, a changed digest, output caps and jobs. An MCP client round trip
  through the real shim. A wrong token is refused.
- **StoryboardKit.** Golden storyboard-to-timeline tests and every validation error.
- **Sign-in.** Against local test pages with a fake vault: a saved sign-in is not filled on another host, over
  `http`, on a lookalike or sibling subdomain, in an iframe from another host or into a non-password field; the host
  comes from the browser, never from a tool argument; a failed sign-in saves nothing and leaves no value in the page;
  the secret appears in no tool result, journal or log. A manual check that another program cannot read the item.
- **API.** Claim once, timeout, never offered to a non-owner, results cannot trigger consent, both contract tests.
- **Video.** Checked by eye and ear: sync, zoom framing, captions, voice quality.

## Decisions

- **The cloud agent runs no code on the Mac** (owner, 2026-12-25). It gets Aura's video tools only; its code and
  images run in the cloud. This keeps a command sandbox out of Aura.

## Open questions

1. Do users need agents beyond Cursor at release? A second descriptor is the cheapest proof that the seam holds.

## Delivery

Phase 0 is throwaway spikes. Every later phase ships tested and usable.

| Phase | Contents | Done when |
|---|---|---|
| 0. Spikes | The unverified questions in [What was verified](#what-was-verified); Developer ID signing with the Keychain entitlement; a downloaded Node and Python under the hardened runtime on a notarized build; Chatterbox listening test | Every unknown has an answer and this LLD is updated |
| 1. Merge the recorder | Merge the Phase 9 branch, split `ReplayEngine.swift` and `aura-browser-host.mjs`, move the browser host onto `LineProcess`, fix the narration and cursor [defects](#existing-defects-to-fix-on-the-way) | `main` has the recorder, with tests passing |
| 2. Agents over ACP | `AgentKit`, `AgentACP`, agent picker and panel, permission requests, the safety warning, the digest and `edit.json` defects | Cursor answers in the chat |
| 3. Tool framework | `ToolKit`, jobs, journal, MCP shim, `session_read`, `edit_suggest` | Cursor suggests edits to a recording through tools |
| 4. Storyboard rendering | `SessionRenderer`, `StoryboardKit`, `ProjectRenderer` | A hand-written storyboard renders to video, with no agent |
| 5. Agent-made video | Browser tools, page inventory and target checks, allowed sites, propose and approve with the digest, `scene_record`, project dashboard | A prompt becomes a video, with system voice and manual sign-in |
| 6. Saved sign-in | `CredentialVault`, `browser_sign_in`, the hostile-page tests | Aura signs in without the agent seeing credentials |
| 7. Voice Studio | Chatterbox, installer consolidation, remove F5 | The video uses the person's voice |
| 8. Slides and animations | `slide_render`, Python environment | Title cards, charts, animations |
| 9. InnomightLabs backend | Second native app sign-in, blueprint, client tools | The same flow with the cloud agent |
| 10. Release | Notarization pipeline, auto-update (Sparkle, with its justification), onboarding | Downloadable app |

```mermaid
flowchart LR
    P0[0 Spikes] --> P1[1 Merge recorder] --> P2[2 ACP] --> P3[3 Tools] --> P4[4 Rendering] --> P5[5 Agent video]
    P5 --> P6[6 Saved sign-in]
    P2 --> P7[7 Voice]
    P5 --> P8[8 Slides]
    P5 --> P9[9 Cloud agent]
    P6 --> P10[10 Release]
    P7 --> P10
    P8 --> P10
    P9 --> P10
```

*Arrows mean "must finish before"; phases on separate paths can run in parallel.*

- **Why this order.** `AgentKit` and `AgentACP` were built ahead of the merge (owner, 2026-12-25), with their own
  `LineProcess`; the recorder's browser host adopts it when merged. Signing and voice quality are spiked first
  because either can change the design.
- **Voice Studio is next** (owner, 2026-12-25), ahead of phases 3 to 6, which it does not depend on. It doubles as
  the listening test: F5 is removed only after Chatterbox passes it, and installer consolidation waits for the merge.
- **Approval is not deferred.** Allowed sites and the approval digest ship in phase 5, with the first agent-driven
  browser action.
- **Earlier release (option).** Phase 10 can follow phase 7, with phases 8 and 9 shipped as updates.
- **Merge.** Phase 1 merges in a separate worktree. The branch is 113 commits behind `main`, and `main` has not
  touched `plugins/macos` since it forked.
