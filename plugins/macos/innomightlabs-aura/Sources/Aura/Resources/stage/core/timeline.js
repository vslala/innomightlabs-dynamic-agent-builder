// When things happen. A script is written in story seconds, the time the characters live in; the
// video can run that time slower or faster. Pure.

export class SceneError extends Error {}

/** "spin:contact" for the action with id "spin", or "vesper:contact#2-0.2" counting an actor's. */
const EVENT = /^([a-z0-9_-]+):([a-z0-9_-]+)(?:#(\d+))?\s*([+-]\s*\d+(?:\.\d+)?)?$/i;

export function resolveTime(value, beats, what = 'A time') {
  if (typeof value === 'number' && Number.isFinite(value) && value >= 0) return value;
  const match = typeof value === 'string' && value.trim().match(EVENT);
  if (!match) throw new SceneError(`${what} must be seconds, or a beat such as "name:contact+0.2"; got ${JSON.stringify(value)}.`);
  const [, actor, name, nth, offset] = match;
  const times = beats.get(`${actor}:${name}`) ?? [];
  const time = times[(nth ? Number(nth) : 1) - 1];
  if (time === undefined) {
    const known = [...beats.keys()].join(', ') || 'none';
    throw new SceneError(`${what} waits for ${value}, but there is no such beat. Beats: ${known}.`);
  }
  return Math.max(0, time + (offset ? Number(offset.replace(/\s/g, '')) : 0));
}

/**
 * Gives every action its start and every actor its beats. An action may wait for another's beat,
 * so they are settled in rounds.
 */
export function scheduleActions(actions, motionOf) {
  const beats = new Map();
  const scheduled = [];
  let waiting = actions.map((action, index) => ({ action, index }));
  while (waiting.length) {
    const next = [];
    let error;
    for (const item of waiting) {
      const { action } = item;
      let start;
      try {
        start = resolveTime(action.at, beats, `Action ${item.index + 1}`);
      } catch (e) {
        error = e;
        next.push(item);
        continue;
      }
      const motion = action.do ? motionOf(action.do) : null;
      const speed = action.speed ?? 1;
      if (!(speed > 0)) throw new SceneError(`Action ${item.index + 1}: speed must be above 0.`);
      const duration = action.for ?? (motion ? motion.duration / speed : 1);
      scheduled.push({ ...action, index: item.index, start, duration, speed, motion });
      for (const beat of motion?.beats ?? []) {
        for (const name of [action.who, action.id].filter(Boolean)) {
          const key = `${name}:${beat.name}`;
          const list = beats.get(key) ?? [];
          list.push(start + beat.t / speed);
          beats.set(key, list.sort((a, b) => a - b));
        }
      }
    }
    if (next.length === waiting.length) throw error;
    waiting = next;
  }
  scheduled.sort((a, b) => a.start - b.start || a.index - b.index);
  return { actions: scheduled, beats };
}

/** Maps story time to video time through stretches that run at their own speed. */
export class TimeWarp {
  constructor(warps, duration) {
    const spans = warps.map((w, i) => {
      if (!(w.speed >= 0.05 && w.speed <= 8)) throw new SceneError(`Time change ${i + 1}: speed must be from 0.05 to 8.`);
      return { from: Math.min(w.from, duration), to: Math.min(w.to, duration), speed: w.speed };
    }).filter(s => s.to > s.from).sort((a, b) => a.from - b.from);
    this.pieces = [];
    let story = 0, video = 0;
    const add = (to, speed) => {
      if (to <= story) return;
      this.pieces.push({ story, video, speed, end: to, videoEnd: video + (to - story) / speed });
      video += (to - story) / speed;
      story = to;
    };
    for (const span of spans) {
      if (span.from < story) throw new SceneError('Two time changes overlap.');
      add(span.from, 1);
      add(span.to, span.speed);
    }
    add(duration, 1);
    this.duration = video;
  }

  video(story) {
    const piece = this.pieces.find(p => story <= p.end) ?? this.pieces.at(-1);
    return piece.video + (story - piece.story) / piece.speed;
  }

  story(video) {
    const piece = this.pieces.find(p => video <= p.videoEnd) ?? this.pieces.at(-1);
    return piece.story + (video - piece.video) * piece.speed;
  }
}

/** A repeatable stream of numbers from 0 to 1: the same seed, the same picture. */
export function random(seed) {
  let state = (seed * 2654435761) >>> 0 || 1;
  return () => {
    state ^= state << 13; state >>>= 0;
    state ^= state >>> 17;
    state ^= state << 5; state >>>= 0;
    return state / 4294967296;
  };
}
