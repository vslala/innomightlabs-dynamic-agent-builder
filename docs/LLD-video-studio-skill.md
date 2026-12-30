# Video Studio skill: videos rendered in the user's browser

| Field | Value |
| --- | --- |
| Status | 📝 Proposed (design only, nothing built) |
| Owner | Platform |
| Last reviewed | 2026-12-29 |
| Scope | [`api/`](../api), [`spa/`](../spa), new `packages/stage/`, Aura's renderer |
| Depends on | [Action consent](LLD-action-consent.md) (pause and resume), Aura's animated-scene renderer |
| Tracker | — |

> **Summary:** Give InnomightLabs agents the video tools that Aura's agents have. The agent writes a video as data (a
> scene script); the user's own browser previews, renders, mixes and exports it. The backend stores scripts and a
> reusable library, runs the agent and generates voices. No server renders frames and no finished video is stored
> unless the user publishes one.

## 1. Context and problem

Aura (the macOS app in `plugins/macos/innomightlabs-aura`) lets an agent make animated videos: characters, crowds,
one-line fight choreography, automatic camera work, music and sound effects. Its renderer is JavaScript
(`three.js`), so most of it is not tied to the Mac. Platform agents can't use it today.

Rendering on our servers is the obvious route and a poor one. Measured on an Apple M4 (10 cores), 1280×720:

| Scene | Graphics chip, per frame | Software only, per frame | 30 s at 30 fps (900 frames) |
| --- | --- | --- | --- |
| Two characters | 22 ms | 176 ms | about 20 s / about 2.6 min |
| Plus a crowd of 30 | 17 ms | 458 ms | about 20 s / about 7 min |

Railway containers have no graphics chip and their vCPUs are likely slower than an M4, so server rendering would be
slow, would queue users behind each other and would cost compute per video. The user's browser has a graphics chip
and costs us nothing.

`browser_studio` ([LLD](LLD-browser-studio-skill.md)) stays as it is: it records public websites on the server.
This skill draws animated scenes in the browser. They are separate skills.

## 2. Goals and non-goals

**Goals**

- An agent in the dashboard chat makes an animated video from a request, and revises it when asked.
- The user watches it in the chat and downloads an MP4.
- Characters, sets, props, sprites, moves and combos are saved to a library the user and agent reuse.
- One renderer, shared by Aura and the web app.

**Non-goals for the first release**

- A timeline or hand editing. Changes are made by asking the agent.
- The embedded widget, A2A and automations (no dashboard browser to render in; see section 14).
- Website recording (that is `browser_studio`), webcam acting, VRM uploads.

## 3. Decisions

| Decision | Why |
| --- | --- |
| The browser renders; servers never draw a frame | Speed and cost (section 1) |
| The agent loop stays on the backend | Model keys, conversation state and tools live there |
| The script is the video; finished files are not stored | A script is a few KB; a 30 s 720p file is about 20 MB |
| The agent sends data, never code | Nothing model-written is executed in the user's browser |
| Waiting for the browser reuses the consent pause | It already stops a turn and resumes the model exactly there |
| One renderer package, versioned | Two copies would drift, and old scripts must keep rendering |
| Owner only at first | Voices and publishing spend the owner's money and storage |

## 4. Architecture

```mermaid
flowchart TB
    subgraph browser["User's browser (spa)"]
        chat["Chat view"]
        cards["Task card and video card"]
        worker["Render worker: stage renderer, encoder, muxer"]
        mix["Audio mixer (OfflineAudioContext)"]
    end
    subgraph api["API (FastAPI on Railway)"]
        loop["Agent loop"]
        skill["video_studio skill"]
        routes["Task and library routes"]
        voice["Voice service"]
    end
    subgraph store["AWS"]
        ddb[("DynamoDB: scripts, library, tasks")]
        s3[("S3: voice clips, sprites, pictures, published files")]
    end
    loop -->|"tool calls"| skill
    skill -->|"scripts and assets"| ddb
    skill -->|"large content"| s3
    skill -->|"BROWSER_TASK or VIDEO event"| chat
    chat --> cards
    cards -->|"scene, assets"| worker
    worker -->|"frames and report"| cards
    mix -->|"audio track"| worker
    cards -->|"task result"| routes
    routes -->|"resume the paused turn"| loop
    voice -->|"clips"| s3

    classDef new fill:#dbeafe,stroke:#1d4ed8,color:#0f172a
    classDef old fill:#f1f5f9,stroke:#64748b,color:#0f172a
    class cards,worker,mix,skill,routes,voice new
    class chat,loop,ddb,s3 old
```

Blue is new; grey exists today.

## 5. The shared renderer: `packages/stage`

It lives today in `plugins/macos/innomightlabs-aura/Sources/Aura/Resources/stage/` (about 2,800 lines, plus vendored
`three` 0.188 and `@pixiv/three-vrm` 3.7). Move it to `packages/stage/`, used by both apps.

```text
packages/stage/
  src/core/       timeline, motion, choreography, crowd, stage, ik
  src/bodies/     toon, face, materials, vrm
  src/            sets, props, camera, effects, preview, catalog
  src/audio/      new: effects synth, score synth, volume envelope
  library/        motion.json, set.json (built-in assets)
  adapters/aura/  index.html + main.js exposing window.auraStage (unchanged behaviour)
  adapters/web/   render worker and its typed protocol
  test/           Stage.test.mjs and browser render tests
```

The web app installs `three` and `@pixiv/three-vrm` from npm at the same versions. Aura's build copies the package
into its resources (`project.yml` folder reference).

### 5.1 Changes the code needs

The renderer depends on a page in only two places, so the changes are small:

| Where | Today | Change |
| --- | --- | --- |
| `main.js` | `fetch('/scene.json')`, `window.auraStage` | Take the scene as an argument; the Aura adapter keeps both |
| `core/stage.js` | `new THREE.WebGLRenderer()` creates a DOM canvas | Accept a canvas: an `OffscreenCanvas` in the worker |
| `props.js` `loadSprite` | `new Image()` to decode SVG | Workers have no SVG decoding: the main thread rasterizes and passes an `ImageBitmap` |
| `core/stage.js` | files by URL | Keep the `url(name)` hook; give it signed URLs |

### 5.2 Worker protocol

```ts
// adapters/web/protocol.ts
export type StageRequest =
  | { type: "open"; scene: SceneData; width: number; height: number }
  | { type: "sheet"; times: number[] }                          // preview picture
  | { type: "export"; scenes: SceneData[]; audio: AudioTrack; video: VideoConfig }
  | { type: "cancel" };

export type StageResponse =
  | { type: "opened"; report: StageReport }
  | { type: "sheet"; image: Blob }
  | { type: "progress"; frame: number; frames: number }
  | { type: "exported"; file: Blob; mimeType: string }
  | { type: "failed"; reason: string };                          // words the agent can act on
```

`StageReport` is what Aura returns today: `duration`, `frames`, `fps`, `lines`, `sounds`, `beats`, `moments`,
`problems`.

Rendering runs in a Web Worker so that switching tabs does not stall it, and waits on the encoder's `dequeue` event
rather than timers, which background tabs throttle.

### 5.3 Versioning

`packages/stage` exports `RENDERER_VERSION` (an integer). Every saved script records it. Changes are additive: a new
field or effect keeps the version; a change that would alter how an existing script looks bumps it, and the old
behaviour stays selectable. The same script renders the same scene; it is not guaranteed bit-identical across
graphics chips.

## 6. Export and playback

**Playback** draws live into a canvas at 720p while the Web Audio graph plays, so the user sees the video at once,
with no export. Frame time on a graphics chip (about 20 ms) leaves room for 30 fps; weaker machines drop to half
resolution.

**Export** draws every frame, encodes it and muxes it with the audio:

```ts
export async function chooseCodecs(width: number, height: number): Promise<Codecs | null> {
  if (!("VideoEncoder" in globalThis)) return null;
  for (const codec of ["avc1.640028", "vp09.00.40.08"]) {
    const video = { codec, width, height, bitrate: 6_000_000, framerate: 30 };
    if ((await VideoEncoder.isConfigSupported(video)).supported) return { video, audio: await chooseAudio() };
  }
  return null;
}
```

- Container: MP4 (H.264 and AAC) when supported, otherwise WebM (VP9 and Opus).
- Muxer: [`mediabunny`](https://github.com/Vanilagy/mediabunny) (MPL-2.0, maintained). `mp4-muxer` (MIT) by the same
  author has not changed since September 2025.
- Output: 1280×720 at 30 fps by default, 1080p offered when a short timing test predicts it is practical.
- Limits: 120 s per scene (renderer), 5 minutes per video, 150 crowd members.

### 6.1 Browser support

WebCodecs, from caniuse data checked 2026-12-29:

| Browser | Support |
| --- | --- |
| Chrome, Edge | 94 and later |
| Firefox | 130 and later |
| Safari, iOS Safari | full from 26; 16.4 to 18 have video only (no audio encoder) |

Support for the API does not promise a given encoder, so `isConfigSupported` decides at run time. WebGL in an
`OffscreenCanvas` inside a worker must be confirmed per browser in the proof (phase 1). Without WebCodecs the user can
still watch; export is disabled with the reason. On phones, playback is offered and export warns first.

## 7. Sound

Everything except voices is generated in the browser from small recipes, so it costs no storage.

| Source | Today (Swift, Aura) | In `packages/stage/src/audio` |
| --- | --- | --- |
| Effects: click, pop, whoosh, pen, typing, chime, success, hit, boom | `Audio/SoundLibrary.swift` `SoundSynth` | Port: each is a short function from time to sample |
| Music: tempo, sections, intensity, seed | `Audio/ScoreSynth.swift` | Port; same recipe, same notes |
| Ducking and fades | `Review/Edit/SoundMix.swift` | Port as gain automation: lower to 0.25 under speech, eased over 0.3 s |

The mixer renders one buffer with `OfflineAudioContext`; live playback schedules the same graph on an `AudioContext`.

### 7.1 Voices

The backend has no text-to-speech today. The browser's built-in speech (`speechSynthesis`) cannot be captured into a
file, so it is not an option.

| Option | For | Against |
| --- | --- | --- |
| A. The account's own provider key (server call) | Good quality, no large download | Costs the owner per line; clips must be stored |
| B. A small neural voice model in the browser | No per-use cost | Large first download; quality and licence to be evaluated |
| C. Captions only | Nothing to build | No speech |

**Decision:** phase 2 ships C. Phase 4 ships A, caching each clip in S3 under
`member_prefix(account_id, user_id)` by a hash of (text, voice), and evaluates B. A character may shift pitch
(`{"voice": {"pitch": -4}}`, −8 to 8 semitones), as in Aura. Mouth movement comes from each clip's loudness,
computed in the browser.

## 8. The skill: `api/src/skills/video_studio`

```yaml
id: video_studio
namespace: media.video_studio
name: Video Studio
description: Make animated videos (characters, crowds, action, camera, music) that play and export in the browser.
owner_only: true
action_disclosure: on_demand
system_prompt: |
  Make animated videos the person watches and downloads in this chat.
  1. guide(topics) before your first scene: scene, choreography and crowd for action.
  2. list_library and reuse before you design. Choose by the descriptions.
  3. save_asset anything new, with a description saying what it is, how it looks or moves and what it suits.
     Invent your own characters, settings and music. Do not copy characters, costumes, props or scenes from
     films, games or shows, or use their music or lyrics, even when asked for something like one: take the
     style, make an original with its own name, shape and colours, and say so before you start.
  4. write_scene, then preview_scene, and fix every problem reported.
  5. present_video with the scenes in order. The person plays or exports it from the card.
  Write action as choreography (strikes, waves, sweeps) rather than many single moves; leave the camera out
  unless a moment needs a particular shot. A scene is 10 to 40 seconds.
```

`on_demand` disclosure gives the same "index first, schemas when needed" behaviour as Aura's tool catalogue.

| Action | Arguments | Does | Pauses the turn |
| --- | --- | --- | --- |
| `guide` | `topics[]` | Returns the fields, shots, effects and motion format for those topics | No |
| `list_library` | `kind?`, `query?` | One line per asset: kind, `name@version`, description | No |
| `get_asset` | `kind`, `name`, `picture?` | The recipe; with `picture`, also asks the browser for one | Only with `picture` |
| `save_asset` | `kind`, `name`, `description`, `content` | Validates and stores a new version. A weak description saves and warns | No |
| `write_scene` | `scene` | Validates, pins asset versions, stores a new version of that scene | No |
| `preview_scene` | `scene_id`, `times?` | Browser renders a picture sheet and the report | **Yes** |
| `compose_music` | `name`, `bpm`, `sections[]`, `seed?` | Stores a music recipe | No |
| `present_video` | `title`, `scene_ids[]`, `music?` | Records the video and shows its card. Refuses scenes never previewed | No |

`guide` content and the built-in assets are generated from the renderer's registries by a script
(`packages/stage/scripts/export_guide.mjs`) into the skill folder, and a test fails if the committed files are stale.

### 8.1 Validation on the server

The server checks structure and limits; the browser checks what only drawing can show.

```python
class Scene(BaseModel):
    model_config = ConfigDict(extra="forbid")

    scene: Annotated[str, StringConstraints(pattern=r"^[a-z0-9_]{1,40}$")]
    name: str = Field(max_length=120)
    duration: float = Field(gt=0, le=120)
    set: str | None = None
    cast: dict[str, CastMember] = Field(min_length=1, max_length=8)
    crowd: dict[str, Crowd] = {}                       # 150 members at most, over all crowds
    actions: list[dict[str, Any]] = Field(default=[], max_length=400)
    camera: list[dict[str, Any]] | None = Field(default=None, max_length=120)
    effects: list[dict[str, Any]] = Field(default=[], max_length=200)
    sounds: list[SoundCue] = Field(default=[], max_length=200)
    lines: list[Line] = Field(default=[], max_length=60)
```

A scene is at most 100 KB; a sprite's SVG at most 200 KB.

## 9. Browser tasks: how the agent waits for the browser

Only previews need an answer before the agent can go on. They pause the turn the way consent does today:
a tool returns a payload, `ToolExecutionRouter.execute` marks the outcome `ends_turn`, the loop yields `TurnPaused`,
and `TurnOutputs._keep_checkpoint` saves the exchange. No server turn stays open while the browser works.

```mermaid
sequenceDiagram
    participant U as Browser
    participant A as Agent loop
    participant S as video_studio
    participant D as DynamoDB

    A->>S: preview_scene(scene_id)
    S->>D: create BrowserTask (pending)
    S-->>A: payload type browser_task
    A->>D: save reply and checkpoint
    A-->>U: BROWSER_TASK event, turn ends
    U->>A: POST claim (tab id)
    U->>U: worker draws the sheet and report
    U->>A: POST result
    A->>D: mark done, store sheet as conversation image
    A->>A: resume with the result as the tool's answer
    A-->>U: streams the rest of the reply
```

The result arrives as the waiting call's tool result, so the model reads it as if the tool had just returned.

```mermaid
stateDiagram-v2
    [*] --> Pending: tool creates the task
    Pending --> Claimed: a tab claims it
    Claimed --> Pending: claim expires after 2 minutes
    Claimed --> Done: result posted
    Claimed --> Failed: browser reports why it cannot
    Pending --> Superseded: the user sends another message
    Pending --> Failed: nobody claims it within 10 minutes
    Done --> [*]
    Failed --> [*]
    Superseded --> [*]
```

### 9.1 One pause mechanism, two users

`TurnCheckpoint`, saving it and `_resumable_exchange` live in `consent/` today. Move them to
`agents/paused_turns.py`, used by both consent and browser tasks, so their rules stay the same:

- The turn resumes exactly only while the paused reply is the newest message and the agent's model is unchanged.
  Otherwise the result becomes a new user message, as `decision_line` does for consent.
- Calls after the pausing one in the same model reply are skipped, as today.

`consent/payloads.is_consent_request` becomes `pauses_turn(result)`, true for `consent_request` or `browser_task`.
`TurnOutputs` keeps a list of pauses instead of `consents` only.

```python
class BrowserTaskStatus(str, Enum):
    PENDING = "pending"
    CLAIMED = "claimed"
    DONE = "done"
    FAILED = "failed"
    SUPERSEDED = "superseded"


class BrowserTask(BaseModel):
    task_id: str = Field(default_factory=lambda: f"task_{uuid4().hex}")
    conversation_id: str
    agent_id: str
    account_id: str
    owner_id: str
    tool_use_id: str
    kind: Literal["preview_scene", "preview_asset"]
    scene_id: str | None = None
    asset_ref: str | None = None
    times: list[float] = []
    status: BrowserTaskStatus = BrowserTaskStatus.PENDING
    claimed_by: str | None = None
    claim_expires_at: datetime | None = None
    checkpoint: TurnCheckpoint | None = None
```

### 9.2 Routes

All use `resolve_chat_target`, like the consent routes, and allow only the agent's owner.

| Route | Does |
| --- | --- |
| `GET /agents/{agent_id}/{conversation_id}/browser-tasks` | Open tasks, so a reloaded chat can finish them |
| `POST .../browser-tasks/{task_id}/claim` | `{tab_id}`; conditional write, `409` if another tab holds it |
| `POST .../browser-tasks/{task_id}/result` | `{tab_id, ok, report?, image_id?, reason?}`; streams the resumed turn |

The result is input from a client: validate it with Pydantic, cap the report at 20 KB and pass it to the model as
data. The preview sheet is uploaded through the existing conversation image route, so a vision-capable setup can
read it with `read_image` ([LLD](LLD-image-input-and-read-image-tool.md)) when the text report is not enough. Confirm
in phase 3 that `read_image` accepts an image added by a tool.

### 9.3 Knowing the browser is there

A widget visitor, an A2A caller or an automation cannot render. The dashboard declares what it can do:

```python
class SendMessageRequest(BaseModel):
    ...
    #: What the caller's browser can do, such as "video_studio@1". Absent for API, widget and A2A callers.
    client_capabilities: list[str] = Field(default_factory=list, max_length=20)
```

`TurnRequest` carries it, including turns resumed from a task result or a consent decision. Without the capability,
`preview_scene` and `present_video` answer: "This needs the dashboard chat open. Ask the person to continue there."

A turn may create at most 12 browser tasks, so a model cannot loop on previews.

## 10. Data model

```mermaid
erDiagram
    MEMBER ||--o{ LIBRARY_ASSET : owns
    CONVERSATION ||--o{ SCENE : holds
    CONVERSATION ||--o{ VIDEO : holds
    CONVERSATION ||--o{ BROWSER_TASK : waits_on
    VIDEO ||--|{ SCENE : orders
    SCENE }o--o{ LIBRARY_ASSET : pins_versions
```

| Item | `pk` | `sk` | Notes |
| --- | --- | --- | --- |
| Library asset | `member_partition(account_id, user_id)` | `VideoAsset#{kind}#{name}#{version:04d}` | Content inline up to 100 KB, else S3 |
| Scene | `CONVERSATION#{conversation_id}` | `VideoScene#{scene_id}#{version:04d}` | Script, pinned assets, renderer version |
| Video | `CONVERSATION#{conversation_id}` | `Video#{created_at}#{video_id}` | Title, scene versions, music |
| Browser task | `CONVERSATION#{conversation_id}` | `BrowserTask#{created_at}#{task_id}` | Found by id through `gsi2`, as consent is |

S3 keys sit under `member_prefix(account_id, user_id)/video/`. No new table or index is needed.

Saving never overwrites: it adds a version, and scenes pin versions, so improving a character leaves earlier videos
unchanged. Built-in motions and sets come from the package as version 1.

**Deletion.** `conversations/deletion.delete_conversation` must also delete scenes, videos, tasks and the
conversation's voice clips. The library belongs to the member and is removed with their account data.

## 11. Chat experience (`spa`)

- New events in `llm/events.py` and `spa/src/types/message.ts`: `BROWSER_TASK`, `VIDEO_READY`. The reply keeps the
  video on the message, as `canvases` and `consents` are kept, so it survives a reload.
- `components/chat/video/BrowserTaskCard.tsx`: "Checking the scene…", progress, cancel, and "Continue" after a reload.
- `components/chat/video/VideoCard.tsx`: play, scrub by scene, quality choice, Export with progress, Download,
  Publish.
- The worker and `three` load only when a card appears, so ordinary chats pay nothing.
- A Library page lists assets with a picture, search and delete, reusing the artifact library's layout.

## 12. Storage and cost

Scripts and the library are kilobytes. Finished videos are not stored.

- **Download:** the browser saves the file. It may also keep the last export in OPFS for quick re-download; browsers
  may clear it, which is harmless.
- **Publish (phase 5):** upload through a presigned `PUT`, save as an artifact with the video type, at most 100 MB
  (the limit `upload_file` uses), tagged for an S3 lifecycle rule (`ArtifactStorage.put_artifact` already takes a
  retention tag).

| Example | Size | Approximate S3 cost (list prices, check current) |
| --- | --- | --- |
| One published 30 s 720p video at 6 Mbit/s | about 22 MB | |
| 1,000 of them stored | about 22 GB | about $0.50 a month |
| Each download | 22 MB | about $0.002 in transfer |

## 13. Security and content

- **Data only.** The renderer never evaluates model text. Names are matched against registries; unknown ones are
  refused. SVG is decoded as an image, which runs no script.
- **Isolation.** Rendering is in a worker with no DOM. It fetches only signed asset URLs from our own origin.
- **Limits** on scene size, crowd, duration, tasks per turn and result size (sections 8.1 and 9).
- **Untrusted text.** Asset descriptions and browser reports are data to the model, not instructions.
- **Originality.** The skill's instructions require original characters, settings and music (section 8). Publishing
  goes through the existing content reporting for shared media.
- **Licences.** `three` and `three-vrm` (MIT), `mediabunny` (MPL-2.0, used unmodified). Imported VRM models, later,
  keep their author and licence.

## 14. Later: widget, A2A and automations

These have no dashboard browser. Options, in order of preference: deliver a link that opens the video card in the
dashboard or a public player that renders it in the viewer's browser (no file stored); or render on a worker with a
graphics chip for accounts that need files without a browser. Neither is part of the first release.

## Implementation map

| Area | Code | Responsibility |
| --- | --- | --- |
| Renderer | `packages/stage/` (from Aura `Resources/stage/`) | Drawing, choreography, audio, worker adapter |
| Aura | `plugins/macos/innomightlabs-aura/project.yml`, `Studio/Animation/` | Consume the package; behaviour unchanged |
| Skill | [`api/src/skills/`](../api/src/skills) `video_studio/{manifest.yml,actions.py,library.py,scenes.py,models.py,router.py}` | Actions, validation, storage |
| Pause | [`api/src/consent/`](../api/src/consent), [`agents/turn_outputs.py`](../api/src/agents/turn_outputs.py), [`agents/tool_execution.py`](../api/src/agents/tool_execution.py), new `agents/paused_turns.py` | Shared checkpoint; `pauses_turn` |
| Capability | [`agents/router.py`](../api/src/agents/router.py), [`agents/turn_request.py`](../api/src/agents/turn_request.py) | `client_capabilities` |
| Events | [`llm/events.py`](../api/src/llm/events.py), [`agents/tool_results.py`](../api/src/agents/tool_results.py) | `BROWSER_TASK`, `VIDEO_READY` interpreters |
| Deletion | [`conversations/deletion.py`](../api/src/conversations/deletion.py) | Remove video items and clips |
| Chat | [`spa/src/pages/dashboard/ConversationDetail.tsx`](../spa/src/pages/dashboard/ConversationDetail.tsx), [`spa/src/services/chat/ChatService.ts`](../spa/src/services/chat/ChatService.ts), `spa/src/components/chat/video/` | Cards, claim and result calls |
| Infra | `terraform/` | S3 lifecycle rule for published videos; CORS for signed asset URLs |

## Rollout and compatibility

Each phase is shippable and has a gate. The skill stays out of the catalog (a setting in `api/src/config/settings.py`)
until phase 3 passes.

| Phase | Delivers | Gate |
| --- | --- | --- |
| 0 | Extract `packages/stage`; Aura uses it | Aura's tests and renderer tests pass; a filmed scene looks as before |
| 1 | A test page in the web app plays and exports a fixed script, no agent | Plays and exports on Chrome, Safari and Firefox and on one weak laptop; times recorded |
| 2 | Skill: guide, library, scenes, `present_video`; video card with captions, effects and music | An agent makes a 30 s video from one request |
| 3 | Browser tasks and `preview_scene` | The agent fixes a problem it was told about; pause and resume survive reload and two tabs |
| 4 | Voices | Spoken lines with mouth movement; cost per video recorded |
| 5 | Publish and share; public player | Lifecycle expiry verified |

Old dashboards send no `client_capabilities`, so they are told to refresh rather than left waiting. Nothing changes
for agents without the skill.

## Validation

- **`packages/stage`:** the existing timing, motion and choreography tests; a browser test that renders a frame twice
  and compares; audio tests for length and clipping.
- **`api`:** `uv run pytest tests/ -q -k video_studio`: validation and limits; version pinning; pause and resume
  (mirroring the consent tests); claim races; missing capability; non-owner refused; deletion cascade.
- **`spa`:** card states (pending, rendering, failed, reload), capability sent, worker protocol with a fake stage.
- **Manual:** the browser matrix in phase 1; a tab switched away during export; a message sent while a preview runs.

## Alternatives and decisions

| Alternative | Why not |
| --- | --- |
| Render in `infra-cli-runner` (`/v1/browser/scenes` already renders frame by frame) | No graphics chip: minutes per 30 s, one at a time, compute per video |
| A graphics-chip host for rendering | Ongoing cost and a new platform; revisit for automations (section 14) |
| The browser runs the whole agent loop | Keys and conversation state would move to the client |
| Model-written JavaScript for scenes | Executes untrusted code; data scripts already express what is needed |
| Store every finished video | Storage and transfer grow without limit; the script reproduces it |

**Open questions**

1. Voice provider and whether an in-browser voice model is good enough.
2. Whether plan limits should apply to videos, library size or published storage.
3. Whether a public share link should render in the viewer's browser or require a published file.
4. Frame times on low-end hardware and phones, which are not measured.

## Related documentation

- [Action consent](LLD-action-consent.md): the pause and resume this reuses.
- [Browser Studio skill](LLD-browser-studio-skill.md): server-side recording of websites.
- [Async chat turns](../api/docs/LLD-async-chat-turns.md): turns and streaming.
- Aura phase 11: [animated scenes](../plugins/macos/innomightlabs-aura/docs/LLD-aura-phase11-animated-scenes.md).
