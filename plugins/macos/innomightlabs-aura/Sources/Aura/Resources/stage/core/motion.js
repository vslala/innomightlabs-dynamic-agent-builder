// A motion: keyframes of where the body is and where hands and feet go. Pure.
//
// Positions are in body heights, from the floor under the hips, as the character sees it:
// +x their left, +y up, +z forward. So one motion fits a character of any size.

import { SceneError } from './timeline.js';

export const LIMBS = ['leftHand', 'rightHand', 'leftFoot', 'rightFoot'];
export const POLES = ['leftElbow', 'rightElbow', 'leftKnee', 'rightKnee'];
const ANGLES = ['lean', 'spine', 'head'];
const VECTORS = ['hips', 'move', ...ANGLES, ...LIMBS, ...POLES];
export const CHANNELS = [...VECTORS, 'turn', 'face'];
export const FACES = ['happy', 'angry', 'sad', 'surprised', 'blink', 'mouth'];
export const TARGETS = ['@head', '@chest', '@hips'];

/** Standing at ease; what a channel is when no motion moves it. */
export const STANCE = {
  hips: [0, 0, 0], turn: 0, lean: [0, 0, 0], spine: [0, 0, 0], head: [0, 0, 0], move: [0, 0, 0], face: {},
  leftHand: [0.13, 0.47, 0.02], rightHand: [-0.13, 0.47, 0.02],
  leftFoot: [0.065, 0.04, 0], rightFoot: [-0.065, 0.04, 0],
  leftElbow: [1, -0.2, -0.8], rightElbow: [-1, -0.2, -0.8],
  leftKnee: [0.12, 0, 1], rightKnee: [-0.12, 0, 1],
};

const isVector = v => Array.isArray(v) && v.length === 3 && v.every(n => Number.isFinite(n) && Math.abs(n) <= 720);

/** Refuses a motion that could not be played, saying what to change. */
export function checkMotion(motion, name = 'The motion') {
  if (!(motion?.duration > 0 && motion.duration <= 60)) throw new SceneError(`${name}: duration must be from 0 to 60 seconds.`);
  if (!Array.isArray(motion.keys) || !motion.keys.length) throw new SceneError(`${name} needs keys.`);
  let previous = -1;
  motion.keys.forEach((key, i) => {
    const where = `${name}, key ${i + 1}`;
    if (!(Number.isFinite(key.t) && key.t >= 0 && key.t <= motion.duration && key.t > previous)) {
      throw new SceneError(`${where}: t must rise from key to key and stay within the duration.`);
    }
    previous = key.t;
    for (const [channel, value] of Object.entries(key)) {
      if (channel === 't') continue;
      if (channel === 'ease') {
        if (value !== 'smooth' && value !== 'snap') throw new SceneError(`${where}: ease is "smooth" or "snap".`);
      } else if (channel === 'turn') {
        if (!Number.isFinite(value)) throw new SceneError(`${where}: turn is degrees.`);
      } else if (channel === 'face') {
        const unknown = Object.keys(value ?? {}).find(f => !FACES.includes(f));
        if (unknown) throw new SceneError(`${where}: no expression ${unknown}. Expressions: ${FACES.join(', ')}.`);
      } else if (VECTORS.includes(channel)) {
        const target = LIMBS.includes(channel) && TARGETS.includes(value);
        if (!target && !isVector(value)) {
          const also = LIMBS.includes(channel) ? ` or one of ${TARGETS.join(', ')}` : '';
          throw new SceneError(`${where}: ${channel} is three numbers${also}.`);
        }
      } else {
        throw new SceneError(`${where}: there is no channel ${channel}. Channels: ${CHANNELS.join(', ')}.`);
      }
    }
  });
  for (const beat of motion.beats ?? []) {
    if (!(Number.isFinite(beat.t) && beat.t >= 0 && beat.t <= motion.duration && /^[a-z0-9_-]{1,30}$/i.test(beat.name ?? ''))) {
      throw new SceneError(`${name}: each beat needs a short name and a t within the duration.`);
    }
  }
}

/** The same motion done with the other side of the body. */
export function mirrored(motion) {
  const swap = channel => channel.replace(/^(left|right)/, side => (side === 'left' ? 'right' : 'left'));
  return {
    ...motion,
    keys: motion.keys.map(key => Object.fromEntries(Object.entries(key).map(([channel, value]) => {
      if (channel === 'turn') return [channel, -value];
      if (!VECTORS.includes(channel) || typeof value === 'string') return [swap(channel), value];
      // Angles turn about y and z the other way; positions flip across the body.
      const flipped = ANGLES.includes(channel) ? [value[0], -value[1], -value[2]] : [-value[0], value[1], value[2]];
      return [swap(channel), flipped];
    }))),
  };
}

// A curve through the values that never overshoots a key: it slows into a held pose and carries
// speed through one it only passes.
function curve(points, t) {
  const last = points.length - 1;
  if (t <= points[0].t) return points[0].v;
  if (t >= points[last].t) return points[last].v;
  let i = 0;
  while (points[i + 1].t < t) i++;
  const a = points[i], b = points[i + 1], span = b.t - a.t, u = (t - a.t) / span;
  const slope = k => (points[k + 1].v - points[k].v) / (points[k + 1].t - points[k].t);
  const tangent = k => {
    if (k === 0 || k === last) return 0;
    const before = slope(k - 1), after = slope(k);
    return before * after <= 0 ? 0 : (2 * before * after) / (before + after);
  };
  // A hit: gathers speed all the way in.
  if (b.ease === 'snap') return a.v + (b.v - a.v) * u * u * u;
  const u2 = u * u, u3 = u2 * u;
  return (2 * u3 - 3 * u2 + 1) * a.v + (u3 - 2 * u2 + u) * span * tangent(i)
    + (-2 * u3 + 3 * u2) * b.v + (u3 - u2) * span * (b.ease === 'smooth' || b.ease === undefined ? tangent(i + 1) : 0);
}

/**
 * The channels this motion moves, at `t`.
 * @param resolve turns "@head" and the like into a position, or null when there is nobody to reach.
 * @returns channels, plus `reaching`: the limbs aimed at another character right now.
 */
export function sample(motion, t, resolve = () => null, only = CHANNELS) {
  const out = {}, reaching = {};
  for (const channel of only) {
    const keys = motion.keys.filter(k => k[channel] !== undefined);
    if (!keys.length) continue;
    if (channel === 'face') {
      out.face = Object.fromEntries(FACES.map(name =>
        [name, curve(keys.map(k => ({ t: k.t, v: k.face[name] ?? 0, ease: k.ease })), t)]));
      continue;
    }
    if (channel === 'turn') {
      out.turn = curve(keys.map(k => ({ t: k.t, v: k.turn, ease: k.ease })), t);
      continue;
    }
    const values = keys.map(k => {
      const value = k[channel];
      return { t: k.t, ease: k.ease, v: typeof value === 'string' ? resolve(value) ?? STANCE[channel] : value, target: typeof value === 'string' };
    });
    out[channel] = [0, 1, 2].map(axis => curve(values.map(p => ({ t: p.t, v: p.v[axis], ease: p.ease })), t));
    // Aimed while arriving at, or leaving, a key that names a target.
    const after = values.findIndex(p => p.t >= t);
    const near = after < 0 ? [values.at(-1)] : [values[after], values[after - 1]];
    const aimed = near.find(p => p?.target);
    if (aimed) reaching[channel] = keys[values.indexOf(aimed)][channel];
  }
  return { ...out, reaching };
}

/** `base` moved `weight` of the way to what a motion says. */
export function blend(base, over, weight) {
  const mixed = { ...base };
  for (const channel of CHANNELS) {
    if (over[channel] === undefined) continue;
    if (channel === 'turn') mixed.turn = base.turn + (over.turn - base.turn) * weight;
    else if (channel === 'face') {
      mixed.face = Object.fromEntries(FACES.map(f => [f, (base.face[f] ?? 0) + ((over.face[f] ?? 0) - (base.face[f] ?? 0)) * weight]));
    } else mixed[channel] = base[channel].map((v, i) => v + (over[channel][i] - v) * weight);
  }
  return mixed;
}
