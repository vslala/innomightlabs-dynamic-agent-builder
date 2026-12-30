// Everything a script and the library assets may say, gathered from the registries themselves.

import { bodies } from './bodies/index.js';
import { describe as sets } from './sets.js';
import { describe as camera } from './camera.js';
import { describe as effects } from './effects.js';
import { CHANNELS, FACES, TARGETS, STANCE } from './core/motion.js';
import { describe as models } from './props.js';
import { describe as choreography } from './core/choreography.js';

export function describe() {
  return {
    character: {
      note: 'A character asset is { "body": <recipe>, "voice": { "pitch": semitones, -8 to 8, optional }, "holds": [ { "prop", "bone" } ] }.',
      bodies: Object.fromEntries(Object.entries(bodies).map(([name, kind]) => [name, kind.describe.recipe])),
    },
    motion: {
      shape: { duration: 'seconds', loop: 'true for walks and stances', hold: 'true to stay in the last pose until the next action',
        keys: [{ t: 'seconds', ease: '"snap" for a hit' }], beats: [{ t: 's', name: 'contact' }] },
      channels: CHANNELS,
      units: 'Positions are in body heights from the floor under the hips, as the character sees it: +x their left, +y up, +z forward. So a head is at about y 0.89, chest 0.72, hips 0.53; a full arm reaches about 0.36 from the shoulder at [±0.11, 0.78, 0].',
      meaning: {
        hips: 'offset of the hips from standing, e.g. [0,-0.1,0] crouches', turn: 'degrees the whole body turns left',
        lean: '[tip forward, twist, roll] degrees of the whole upper body from the hips; -85 with hips [0,-0.45,0] lies on the back',
        spine: '[bend forward, twist left, lean] degrees', head: 'the same for the head',
        'leftHand/rightHand': `where the hand goes, or ${TARGETS.join(' / ')} of the other character`,
        'leftFoot/rightFoot': 'where the ankle goes (0.04 is on the floor), or a target',
        'leftElbow/rightElbow/leftKnee/rightKnee': 'direction the joint points',
        move: 'how far the character has travelled since the motion began; it stays there afterwards',
        face: `0 to 1 of ${FACES.join(', ')}`,
      },
      stance: STANCE,
      tips: 'Wind up before a hit (hips and spine the other way), arrive with ease "snap", then follow through. Only write the channels that change.',
    },
    set: sets,
    prop: models.prop,
    sprite: models.sprite,
    combo: { note: 'Choreography to reuse, with roles instead of names; times are from its start.',
      shape: { roles: ['a', 'b'], actions: [{ who: 'a', do: 'jab', at: 0, target: 'b', result: 'block' }], effects: [], sounds: [] } },
    choreography,
    camera,
    effects,
    crowd: { shape: { '<crowd name>': { character: 'an aura-toon character', count: 'up to 150', around: 'cast name', radius: 'metres to the first ring', spacing: 'metres', stance: 'motion' } },
      note: 'Members are "<crowd name>#1", "#2", … and may be named in actions and camera. Direct them together with wave, sweep, surround and swarm.' },
    scene: {
      written_out: 'An asset written inside the scene instead of named should have "description" (what it is, how it looks or moves, what it suits) and may have "name"; it is saved to the library with them.',
      scene: 'short lowercase id', name: 'title', duration: 'story seconds, up to 120', set: 'set asset name',
      cast: { '<name>': { character: 'asset name', at: '[x, 0, z] metres', facing: 'another cast name, or degrees', stance: 'motion asset to rest in' } },
      actions: 'movement and choreography; see the choreography topic. A plain move: ',
      move: [{ id: 'name it if anything waits for its beats, such as "spin"', who: 'cast name',
        do: 'motion asset (or a motion written inline)', at: 'seconds, or "spin:contact+0.1" (an action id), or "cast name:contact#2"', target: 'who "@" targets mean', speed: '1',
        mirror: 'true swaps sides', to: '[x, z] travel there (with "do": "walk" or "run")', for: 'seconds', keepFacing: 'true to back away' }],
      crowd: 'see the crowd topic', camera: 'see the camera topic; omit it and the camera follows the action by itself',
      slowmo: 'false to stop heavy blows being slowed automatically', seed: 'a number; another gives the choreography different choices',
      time: [{ from: 'time or beat', to: 'time or beat', speed: '0.25 is slow motion' }],
      effects: 'see the effects topic; strikes add their own',
      sounds: [{ at: 'time or beat', sound: 'a name from list_sounds', gain: '0 to 1' }],
      lines: [{ at: 'time or beat', who: 'cast name whose mouth moves; omit for a narrator', say: 'text' }],
    },
  };
}
