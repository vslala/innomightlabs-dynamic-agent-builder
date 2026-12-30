// The renderer's pure parts: when things happen and how a motion is read.
// node --test Tests/Stage.test.mjs

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { resolveTime, scheduleActions, TimeWarp, random, SceneError } from '../Sources/Aura/Resources/stage/core/timeline.js';
import { checkMotion, mirrored, sample, blend, STANCE } from '../Sources/Aura/Resources/stage/core/motion.js';
import { expand, formation } from '../Sources/Aura/Resources/stage/core/choreography.js';

const close = (actual, expected) => assert.ok(Math.abs(actual - expected) < 1e-6, `${actual} is not ${expected}`);
const punch = { duration: 0.5, beats: [{ t: 0.2, name: 'contact' }], keys: [{ t: 0, spine: [0, 0, 0] }] };

test('a time may be seconds or a beat with an offset', () => {
  const beats = new Map([['a:contact', [1, 3]]]);
  close(resolveTime(2, beats), 2);
  close(resolveTime('a:contact', beats), 1);
  close(resolveTime('a:contact#2-0.25', beats), 2.75);
  assert.throws(() => resolveTime('b:contact', beats), /no such beat.*a:contact/);
  assert.throws(() => resolveTime(-1, beats), SceneError);
});

test('an action may wait for a beat of an action written after it', () => {
  const { actions, beats } = scheduleActions(
    [{ who: 'b', do: 'punch', at: 'a:contact+0.1' }, { who: 'a', do: 'punch', at: 1, speed: 2 }], () => punch);
  assert.deepEqual(actions.map(a => a.who), ['a', 'b']);
  close(actions[0].duration, 0.25);
  close(actions[1].start, 1.2);
  assert.deepEqual([...beats.keys()], ['a:contact', 'b:contact']);
  assert.throws(() => scheduleActions([{ who: 'a', do: 'punch', at: 'a:contact' }], () => punch), /no such beat/);
  const named = scheduleActions([{ who: 'a', do: 'punch', at: 0 }, { id: 'second', who: 'a', do: 'punch', at: 1 }], () => punch);
  close(resolveTime('second:contact', named.beats), 1.2);
});

test('slow motion stretches video time and maps back', () => {
  const warp = new TimeWarp([{ from: 1, to: 2, speed: 0.25 }], 3);
  close(warp.duration, 6);
  close(warp.video(1.5), 3);
  close(warp.video(3), 6);
  close(warp.story(3), 1.5);
  close(warp.story(5.5), 2.5);
  assert.throws(() => new TimeWarp([{ from: 0, to: 2, speed: 1 }, { from: 1, to: 3, speed: 2 }], 4), /overlap/);
  assert.throws(() => new TimeWarp([{ from: 0, to: 1, speed: 0 }], 4), /speed/);
});

test('the same seed gives the same numbers', () => {
  const a = random(5), b = random(5);
  assert.deepEqual([a(), a(), a()], [b(), b(), b()]);
});

test('curves pass through every key without overshooting a held pose', () => {
  const motion = { duration: 3, keys: [{ t: 0, hips: [0, 0, 0] }, { t: 1, hips: [0, -1, 0] }, { t: 2, hips: [0, -1, 0] }, { t: 3, hips: [0, 0, 0] }] };
  close(sample(motion, 1).hips[1], -1);
  for (let t = 0; t <= 3; t += 0.05) assert.ok(sample(motion, t).hips[1] >= -1 - 1e-9);
  close(sample(motion, 1.5).hips[1], -1);
});

test('a snap gathers speed into the hit, and a target is resolved and reported', () => {
  const motion = { duration: 1, keys: [{ t: 0, leftHand: [0, 0, 0] }, { t: 1, ease: 'snap', leftHand: '@head' }] };
  const found = sample(motion, 0.5, () => [0, 0, 8]);
  close(found.leftHand[2], 1);
  assert.deepEqual(found.reaching, { leftHand: '@head' });
  assert.deepEqual(sample(motion, 0.5).leftHand, sample(motion, 0.5, () => null).leftHand);
});

test('a mirrored motion swaps sides and turns the other way', () => {
  const [key] = mirrored({ duration: 1, keys: [{ t: 0, turn: 30, spine: [1, 2, 3], leftHand: [0.2, 0.5, 0.1], rightFoot: '@head' }] }).keys;
  assert.deepEqual(key, { t: 0, turn: -30, spine: [1, -2, -3], rightHand: [-0.2, 0.5, 0.1], leftFoot: '@head' });
});

test('blending moves only the channels a motion has', () => {
  const mixed = blend({ ...STANCE }, { hips: [0, -1, 0] }, 0.5);
  assert.deepEqual(mixed.hips, [0, -0.5, 0]);
  assert.deepEqual(mixed.leftHand, STANCE.leftHand);
});

test('a motion that could not be played says why', () => {
  const refused = (motion, message) => assert.throws(() => checkMotion(motion), message);
  refused({ duration: 1, keys: [] }, /keys/);
  refused({ duration: 1, keys: [{ t: 0.5 }, { t: 0.2 }] }, /must rise/);
  refused({ duration: 1, keys: [{ t: 0, tail: [0, 0, 0] }] }, /no channel tail/);
  refused({ duration: 1, keys: [{ t: 0, hips: '@head' }] }, /three numbers/);
  refused({ duration: 1, keys: [{ t: 0, face: { smug: 1 } }] }, /no expression smug/);
  refused({ duration: 1, keys: [{ t: 0 }], beats: [{ t: 2, name: 'x' }] }, /beat/);
});

test('every built-in motion can be played', () => {
  const built = JSON.parse(readFileSync(new URL('../Sources/Aura/Resources/stage/library/motion.json', import.meta.url)));
  for (const [name, asset] of Object.entries(built)) checkMotion(asset.content, name);
});

const library = Object.fromEntries(Object.entries(
  JSON.parse(readFileSync(new URL('../Sources/Aura/Resources/stage/library/motion.json', import.meta.url))))
  .map(([name, asset]) => [name, asset.content]));
const motionOf = reference => (typeof reference === 'object' ? reference : library[reference]);
const duo = { hero: { x: -1.5, z: 0, height: 1.7 }, rival: { x: 1.5, z: 0, height: 1.7 } };
const crowdOf = count => Object.fromEntries([['hero', { x: 0, z: 0, height: 1.7 }],
  ...formation(count, {}).map(([x, z], i) => [`mob#${i + 1}`, { x, z, height: 1.7, crowd: 'mob' }])]);

test('a crowd stands in rings without sharing places', () => {
  const places = formation(100, { radius: 3.5 });
  assert.equal(places.length, 100);
  assert.ok(places.every(([x, z]) => Math.hypot(x, z) > 3.2));
  for (let i = 0; i < places.length; i++) {
    for (let j = i + 1; j < places.length; j++) {
      assert.ok(Math.hypot(places[i][0] - places[j][0], places[i][1] - places[j][1]) > 0.5);
    }
  }
});

test('one strike line brings the approach, the reaction, its effect and its sound', () => {
  const made = expand({ duration: 8, cast: { hero: {}, rival: {} },
    actions: [{ who: 'hero', do: 'cross', at: 2, target: 'rival', result: 'hit' }] }, duo, motionOf);
  const done = made.actions.map(a => `${a.who} ${typeof a.do === 'string' ? a.do : a.do ? 'motion' : 'face'}`);
  assert.deepEqual(done, ['hero run', 'hero motion', 'rival face', 'rival hit-head']);
  assert.ok(made.effects.some(e => e.do === 'impact' && e.where === 'rival.head'));
  assert.deepEqual(made.sounds.map(s => s.sound), ['hit']);
  assert.ok(made.camera.length > 1, 'the camera follows by itself');
});

test('a dodged blow goes where the head was, and a written camera is kept', () => {
  const made = expand({ duration: 8, cast: { hero: {}, rival: {} }, camera: [{ at: 0, shot: 'wide' }],
    actions: [{ who: 'hero', do: 'cross', at: 2, target: 'rival', result: 'dodge' }] }, duo, motionOf);
  const thrown = made.actions.find(a => a.who === 'hero' && typeof a.do === 'object').do;
  assert.ok(!JSON.stringify(thrown).includes('@head'));
  assert.ok(made.actions.some(a => a.who === 'rival' && a.do === 'duck'));
  assert.deepEqual(made.camera, [{ at: 0, shot: 'wide' }]);
});

test('waves and sweeps throw members of a crowd, the same way every time', () => {
  const script = { duration: 30, cast: { hero: {} }, actions: [
    { wave: 'mob', on: 'hero', at: 2, count: 3 }, { sweep: 'mob', by: 'hero', at: 10, radius: 5 }] };
  const made = expand(script, crowdOf(40), motionOf);
  const thrown = made.actions.filter(a => a.who.startsWith('mob#') && ['launched', 'fall-back'].includes(a.do));
  assert.ok(thrown.length > 6, `${thrown.length} thrown`);
  assert.equal(new Set(made.actions.filter(a => a.at >= 10 && a.do === 'launched').map(a => a.who)).size,
    made.actions.filter(a => a.at >= 10 && a.do === 'launched').length);
  assert.ok(made.events.some(e => e.kind === 'sweep'));
  assert.ok(made.time.length > 0, 'heavy blows are slowed');
  assert.deepEqual(expand(script, crowdOf(40), motionOf).actions, made.actions);
});

test('a saved combo plays with this scene\'s names at this time', () => {
  const combo = { roles: ['a', 'b'], actions: [{ who: 'a', do: 'jab', at: 0.5, target: 'b', result: 'block' }],
    effects: [{ at: 1, do: 'flash', where: 'b.head' }] };
  const made = expand({ duration: 8, cast: { hero: {}, rival: {} }, actions: [{ combo: 'x', at: 3, roles: { a: 'rival', b: 'hero' } }] },
    duo, motionOf, () => combo);
  assert.ok(made.actions.some(a => a.who === 'rival' && a.at === 3.5));
  assert.ok(made.effects.some(e => e.at === 4 && e.where === 'hero.head'));
  assert.throws(() => expand({ duration: 8, actions: [{ combo: 'x', at: 1 }] }, duo, motionOf, () => combo), /roles\.a/);
});

test('choreography needs a time in seconds and names that exist', () => {
  assert.throws(() => expand({ duration: 5, actions: [{ sweep: 'mob', by: 'hero' }] }, duo, motionOf), /"at" in seconds/);
  assert.throws(() => expand({ duration: 5, actions: [{ who: 'ghost', do: 'jab', at: 1, target: 'hero', result: 'hit' }] }, duo, motionOf), /ghost/);
});
