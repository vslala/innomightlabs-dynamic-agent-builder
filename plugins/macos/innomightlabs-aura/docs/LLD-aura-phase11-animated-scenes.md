# Aura phase 11: animated scenes and a character library

Status: built and used by an agent to make a 3-minute video. Webcam acting, motion file import and 2D bodies are not built.

## Goal

An agent makes videos with its own characters: a presentation, an action scene, or both in one video.
It designs a character once, saves it, improves it later and casts it again. The person can act a
movement and the agent takes it from there. Any agent that uses Aura's tools gets the same abilities.

The first test is an original 30-second anime fight: two characters of our own, in our own setting,
with slow motion, an orbiting camera and sound.

## What was measured

A throwaway experiment in the hidden browser on an Apple M4, with two toon-shaded VRM characters
(`three` 0.188, `@pixiv/three-vrm` 3.7, both MIT) at 3840×2160:

| Way of making the picture | Result |
| --- | --- |
| Real time, screencast (how websites are filmed) | 53.75 of 60 frames captured per second |
| Frame by frame, encoded in the page (H.264, 40 Mbit/s) | 18 ms per frame |

A real scene adds a set and effects, so real time would drop more frames. Frame by frame takes longer
instead: 30 seconds is 1,800 frames, about half a minute at the measured speed.

## Decisions

1. **A scene is data; the picture is a function of time.** The renderer draws time `t` from the script
   and the assets alone: no timers, no random state without a seed. Slow motion is exact, a re-render
   is identical, and any moment can be previewed without playing up to it.
2. **Animated scenes end as ordinary recordings.** The renderer writes a session folder, so the
   timeline, narration, sound effects, zooms and export work unchanged.
3. **Everything reusable is a library asset.** Characters, motions and sets are saved, versioned and
   shared across projects, like sounds.
4. **New kinds are added, not branched on.** Body types, camera moves, effects and sets each sit in a
   registry: one file plus one line.

```mermaid
flowchart LR
    Agent["Any agent"] -->|tools| Library["Asset library"]
    Agent -->|tools| Script["Stage script"]
    Library --> Renderer["Stage renderer, hidden browser"]
    Script --> Renderer
    Renderer --> Session["Session folder"]
    Session --> Editor["Timeline and export"]
    Webcam["Webcam acting"] -.later.-> Library
    Files["VRM and motion files"] -.import.-> Library
```

## Library

`~/Movies/Aura/Library/<kind>/<name>/<version>/asset.json`, plus its files and a thumbnail.

```json
{ "kind": "character", "name": "vesper", "version": 3,
  "description": "Courier, amber jacket, short silver hair",
  "credit": "Made in Aura", "licence": "own",
  "body": { "type": "aura-toon", "height": 1.68, "build": "lean",
            "hair": { "style": "short", "color": "#d9dde6" },
            "outfit": { "top": "#e8a13a", "bottom": "#2b2f4a" } } }
```

- Saving never overwrites: it adds a version. A scene pins `vesper@3`, so improving a character does
  not change videos already made.
- Imported files carry their licence and credit, read from the VRM file where it has them.
- Characters that copy someone else's are not something Aura ships; built-ins are original.

## Characters

A character is a humanoid with the VRM bone and expression names, whatever draws it. That contract is
what lets one motion play on any character.

```js
// stage/bodies/index.js
export const bodies = { 'aura-toon': toonBody, vrm: vrmBody };
// Every builder returns the same shape:
//   { root, bone(name), express(name, weight), lookAt(point), update(t) }
```

| Body | Made by | Used for |
| --- | --- | --- |
| `aura-toon` | Aura's code from the recipe: mesh, toon shading, ink outline, painted face | Characters the agent designs from nothing |
| `vrm` | A `.vrm` file the person adds, for example from VRoid Studio | Higher quality, with recolouring |
| `aura-2d` (later) | Flat SVG character | The 2D cartoon style |

## Motion

One format, whoever makes it: keyframes on bone names, the hip position, expressions and named beats.

```json
{ "kind": "motion", "name": "rising-kick", "duration": 0.9,
  "keys": [
    { "t": 0.0, "spine": [0, 12, 0], "rightFoot": [-0.1, 0.04, -0.1] },
    { "t": 0.35, "ease": "snap", "rightFoot": "@head" }
  ],
  "beats": [ { "t": 0.35, "name": "contact" } ] }
```

- The torso is given as angles (`spine`, `head`, `lean`, `turn`). Hands and feet are given as places,
  in body heights from the floor, and the engine solves the joints. `"@head"`, `"@chest"` or `"@hips"`
  in place of a position aims at the other character, so a kick lands whatever their height. This
  also makes motion far easier to write.
- Keys are joined by smooth curves, so speed carries through instead of stopping at each pose.
- Beats drive the rest: a `contact` can trigger a sound, a flash, a camera shake and a reaction.
- Producers: the agent (now), motion files such as VRMA (later), webcam acting (later). Consumers see
  only the format.
- `move` carries the character along, and it stays there. `hold` keeps the last pose, such as lying
  where they fell, until the next action.
- Aura ships a starter set (guard, walk, run, punches, kicks, block, duck, sidestep, reactions, fall,
  get up, and two gestures), written for it. Hand-written motion looks stylised; acted or captured
  motion would look more natural.

## Stage script

```json
{ "scene": "depot_duel", "name": "Duel at the tram depot", "set": "tram-depot@1",
  "cast": { "vesper": { "character": "vesper@3", "at": [-1.2, 0, 0] },
            "kite":   { "character": "kite@1",   "at": [1.2, 0, 0], "facing": "vesper" } },
  "actions": [ { "id": "kick", "who": "vesper", "do": "rising-kick@1", "at": 3.0, "target": "kite" } ],
  "camera": [ { "at": 0, "shot": "wide" },
              { "at": 2.8, "shot": "orbit", "around": "kite", "degrees": 140, "over": 2.0 } ],
  "time": [ { "from": 3.1, "to": 3.6, "speed": 0.25 } ],
  "effects": [ { "at": "kick:contact", "do": "impact", "where": "kite.head" } ],
  "sounds": [ { "at": "kick:contact", "sound": "hit" } ],
  "lines": [ { "at": 0.5, "say": "Last tram. No tickets left." } ],
  "duration": 30 }
```

Any time may be seconds or a beat: `"kick:contact+0.2"` by the action's id, or
`"vesper:contact#2"` counting a character's. Naming is the safer of the two, as the test showed.

Camera shots (`wide`, `medium`, `close`, `orbit`, `low`, `shoulder`, `fixed`), effects and set shapes
are registries like `bodies`. Unknown names are refused with the list of known ones. The renderer also
reports what would look or sound wrong: a hand or foot that falls short of its target, characters
standing inside each other, lines that overlap. `stage_guide` is assembled from the registries, so it
cannot drift from them, and Swift reads only the asset names and the lines.

## Crowds and choreography

A `crowd` is up to 150 of one `aura-toon` character. One body is posed for each member in turn and its
meshes are copied into instanced meshes, so a hundred figures cost about as much to draw as one.

`actions` also takes one-line choreography, expanded by `core/choreography.js`, which is pure:

| Entry | Becomes |
| --- | --- |
| a strike with `result` | approach, attack, the other side's reaction, effect, sound, slow motion |
| `exchange` | blows traded between two |
| `wave` | crowd members attacking in turn, each countered and thrown, who later get up |
| `sweep` | one move that throws everyone near |
| `surround`, `swarm`, `leap` | crowd and hero movement |
| `appear`, `vanish` | a crowd coming into being or dissolving |
| `combo` | saved choreography played with this scene's names |

Without a `camera`, shots are cut from these moments. Crowd members and scenery that block the view are
left out of that frame.

## Rendering

A host command, `scene`, beside the screencast:

1. Aura writes `scene.json` and the assets to a temporary folder, served to the hidden browser only,
   and the renderer's page (`aura/stage/`) loads it.
2. For each frame: draw `t`, encode it in the page (WebCodecs H.264, 26 Mbit/s), and the host appends
   the bytes to a file, thirty frames at a time.
3. Aura puts those frames into `screen.mov` without re-encoding and writes `events.jsonl`,
   `effects.json` and `narration.json` from the renderer's report, so sound is exact to the frame.

Sun shadows, a rim light and a soft vignette. A frame with a hundred figures takes about 28 ms at 4K
on an Apple M4.

## Voices, sound and music

Lines are spoken before rendering and their loudness opens the speaker's mouth. A character may shift
the narration voice's pitch. `compose_music` generates an original score (chords, bass, drums, a lead)
from tempo, sections and intensity into the sound library. Music that runs past its scene is carried
over when that scene is filmed again. Filming and exporting check free disk space first.

## Tools

An agent always sees five tools: `ask_user`, `list_scenes`, `job_status`, `find_tools`, `use_tool`.
The rest are in a catalogue of groups (`animation`, `library`, `audio`, `editing`, `scenes`, `web`,
`pages`), described in one line each and loaded on demand. This works with any MCP agent, with no
change to the tool list while it runs.

- `stage_guide` returns one topic at a time, assembled from the renderer's registries.
- `preview_animation` and `look_at_video` answer with pictures, so the agent can check its work.
- When an agent ends its turn with a job still running, Aura waits and tells it the outcome.

InnomightLabs exchanges only text over Agent2Agent, so it gets the same tools through
`Agent/TextToolSession`: it asks for a tool in a fenced block, Aura runs it and sends the result as the
next message. It cannot see pictures, so it goes by the reports, and Aura waits for its jobs. This needs
no backend change and works for any text-only agent.

## Library for the person

The kinds are character, motion, set, prop (a model made of shapes), sprite (SVG) and combo. Assets an
agent writes out inside a scene are saved when it is filmed, with the video they were made for and a
picture. Agents choose by description, so a missing or thin one is warned about, never refused. The inspector's Library tab lists them with search, "Use in this video" and delete.

## Swift

| File | Holds |
| --- | --- |
| `Studio/Animation/AssetLibrary` | Versions, built-ins, thumbnails, VRM import |
| `Studio/Animation/StageScript` | The scene: pinning versions and saving what it writes out |
| `Studio/Animation/StageSession`, `AnimationProducer` | The hidden browser, voices, the session folder |
| `Studio/Animation/EncodedMovie` | Encoded frames into a movie |
| `Studio/Tools/ToolCatalogue`, `AnimationTools`, `MusicTools` | The tools |
| `Studio/Views/LibraryView` | The Library tab |
| `Audio/ScoreSynth`, `Audio/VoicePitch` | Music and character voices |
| `Resources/stage/` | The renderer, with `three` and `three-vrm` and their licences |

Website and animated scenes share one path for creating a scene and keeping its take. A take keeps
either `script` or `animation`, so old takes decode as before.

## Testing

- `AnimationTests` and `StudioTests`: library versions, harvest, pinning, catalogue, music, voices,
  disk check, and a real render checked for size, length and the time of its sound.
- `Stage.test.mjs`: timing, motion curves, formations and choreography.

End to end, the Cursor agent was given a short brief for a one-against-a-hundred fight in a new
project. It designed its own characters, court, moves and music and filmed six scenes, 3 minutes at 4K,
in about 20 minutes. A second brief had it redesign the rival, add `appear` and `vanish`, check the
video and export it. The gaps those runs showed are what the job follow-up, music carry-over, disk
check, `look_at_video`, `appear` and `vanish` fix.

InnomightLabs, given the tools as text, made a 30-second animated video from one brief.

Not verified: the sound mix by ear, and a `.vrm` model in the app.

## Next

1. Webcam acting and motion file import.
2. 2D cartoon bodies.
3. More bodies and faces to design with, and more natural motion.

## Risks

- **Looks:** generated bodies are plain beside hand-made models.
- **Motion:** weight and follow-through are the hard part.
- **Disk:** a 3-minute 4K video takes 2 to 3 GB with its takes, and old takes are kept until deleted.
