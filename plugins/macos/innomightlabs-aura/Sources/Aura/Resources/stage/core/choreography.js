// Turns the few lines a director writes into everything the scene needs: each blow gets its
// approach, the other side's reaction, its effect and sound; a crowd attacks, surrounds and is
// thrown; the camera follows. Pure, and repeatable: the same script gives the same fight.

import { SceneError, random } from './timeline.js';

export const RESULTS = ['hit', 'block', 'dodge', 'knockdown', 'launch'];
export const describe = {
  note: 'Each entry of "actions" is one of these. Choreography entries need "at" in seconds.',
  move: { who: 'name', do: 'motion', at: 'time', to: '[x, z] travel there', for: 'seconds', face: 'name to turn to', lift: 'metres of jump height while travelling' },
  strike: { who: 'name', do: 'an attack motion', at: 's', target: 'name', result: RESULTS },
  exchange: { exchange: ['name', 'name'], at: 's', moves: '2 to 12 traded blows', finish: RESULTS },
  wave: { wave: 'crowd', on: 'name', at: 's', count: 'attackers', every: 'seconds (default 1.5)', finish: RESULTS },
  sweep: { sweep: 'crowd', by: 'name', at: 's', do: 'attack motion (default spin-kick)', radius: 'metres', count: 'most thrown' },
  surround: { surround: 'crowd', on: 'name', at: 's', radius: 'metres', for: 'seconds to get there' },
  swarm: { swarm: 'crowd', on: 'name', at: 's', count: 'how many rush in', for: 'seconds' },
  leap: { leap: 'name', at: 's', to: '[x, z]', height: 'metres', for: 'seconds' },
  combo: { combo: 'library combo', at: 's', roles: { '<role>': 'name in this scene' } },
  appear: { appear: 'crowd', at: 's', over: 'seconds the ripple takes', from: 'name it spreads out from', color: '#rrggbb' },
  vanish: { vanish: 'crowd', at: 's', over: 'seconds', from: 'name', color: '#rrggbb' },
  what: 'strike: the attacker steps into range, the target reacts, with effect, sound and slow motion on heavy blows. wave: crowd members attack one after another and are countered. sweep: one move that throws everyone near.',
};

const HIGH_LEVEL = ['combo', 'exchange', 'wave', 'sweep', 'surround', 'swarm', 'leap', 'appear', 'vanish'];
const EXCHANGE_MOVES = ['jab', 'cross', 'front-kick', 'jab', 'elbow', 'roundhouse', 'cross', 'spin-kick'];
const COUNTERS = ['cross', 'front-kick', 'roundhouse', 'palm-burst', 'elbow', 'spin-kick'];
const RUN = 3.6, WALK = 1.4;

/** Concentric rings round a point: where a crowd stands to begin with. */
export function formation(count, { centre = [0, 0], radius = 3.5, spacing = 0.95, seed = 3 } = {}) {
  const next = random(seed), places = [];
  for (let ring = 0; places.length < count; ring++) {
    const r = radius + ring * spacing;
    const holds = Math.min(count - places.length, Math.max(6, Math.floor((2 * Math.PI * r) / spacing)));
    for (let i = 0; i < holds; i++) {
      const angle = (i / holds) * Math.PI * 2 + ring * 0.37 + (next() - 0.5) * 0.08;
      const out = r + (next() - 0.5) * spacing * 0.25;
      places.push([centre[0] + Math.sin(angle) * out, centre[1] + Math.cos(angle) * out]);
    }
  }
  return places;
}

// A saved combo's actions, effects and sounds, moved to its time and given this scene's names.
function unfold(actions, comboOf, world) {
  return actions.flatMap((entry, index) => {
    if (entry.combo === undefined) return [entry];
    const where = `Action ${index + 1}`;
    if (typeof entry.at !== 'number') throw new SceneError(`${where}: a combo needs "at" in seconds.`);
    const combo = comboOf(entry.combo);
    const roles = entry.roles ?? {};
    const missing = (combo.roles ?? []).find(role => !roles[role]);
    if (missing) throw new SceneError(`${where}: the combo needs roles.${missing}.`);
    const name = value => {
      if (typeof value !== 'string') return value;
      const [first, ...rest] = value.split('.');
      return [roles[first] ?? first, ...rest].join('.');
    };
    const cast = item => Object.fromEntries(Object.entries(item).map(([key, value]) =>
      [key, ['who', 'target', 'face', 'on', 'by', 'leap', 'where'].includes(key) ? name(value)
        : key === 'exchange' ? value.map(name) : key === 'at' ? entry.at + value : value]));
    world.effects.push(...(combo.effects ?? []).map(cast));
    world.sounds.push(...(combo.sounds ?? []).map(cast));
    return (combo.actions ?? []).map(cast);
  });
}

/**
 * @param script the scene as written.
 * @param people name → { x, z, height, crowd? } as the scene begins.
 * @param motionOf a motion by name, or one written inline.
 * @returns plain actions, effects, sounds and time changes, the moments that matter, and, unless
 *   the script gives its own, the camera.
 */
export function expand(script, people, motionOf, comboOf) {
  const world = new World(script, people, motionOf);
  const written = unfold(script.actions ?? [], comboOf, world);
  const timed = written.map((entry, index) => ({ entry, index, at: typeof entry.at === 'number' ? entry.at : Infinity }))
    .sort((a, b) => a.at - b.at || a.index - b.index);
  for (const { entry, index, at } of timed) {
    const where = `Action ${index + 1}`;
    const kind = HIGH_LEVEL.find(k => entry[k] !== undefined);
    if ((kind || entry.result) && at === Infinity) throw new SceneError(`${where}: give "at" in seconds.`);
    if (kind) world[kind](entry, where);
    else if (entry.result) world.strike(entry, where);
    else world.plain(entry, at, where);
  }
  return world.finished();
}

class World {
  constructor(script, people, motionOf) {
    this.script = script;
    this.motionOf = motionOf;
    this.actions = [];
    this.effects = [...(script.effects ?? [])];
    this.sounds = [...(script.sounds ?? [])];
    this.time = [...(script.time ?? [])];
    this.events = [];
    this.presences = [];
    this.next = random(script.seed ?? 11);
    this.serial = 0;
    this.people = new Map(Object.entries(people).map(([name, p]) =>
      [name, { ...p, name, path: [{ t: 0, x: p.x, z: p.z }], free: 0, home: [p.x, p.z] }]));
  }

  person(name, where) {
    const found = this.people.get(name);
    if (!found) throw new SceneError(`${where}: "${name}" is not in the cast.`);
    return found;
  }

  members(crowd, where) {
    const found = [...this.people.values()].filter(p => p.crowd === crowd);
    if (!found.length) throw new SceneError(`${where}: there is no crowd "${crowd}".`);
    return found;
  }

  at(person, t) {
    const path = person.path;
    let i = path.length - 1;
    while (i > 0 && path[i].t > t) i--;
    const a = path[i], b = path[i + 1];
    if (!b || t <= a.t) return [a.x, a.z];
    const u = Math.min(1, (t - a.t) / Math.max(0.001, b.t - a.t));
    return [a.x + (b.x - a.x) * u, a.z + (b.z - a.z) * u];
  }

  moveTo(person, from, to, [x, z]) {
    const [fx, fz] = this.at(person, from);
    person.path = person.path.filter(p => p.t < from);
    person.path.push({ t: from, x: fx, z: fz }, { t: to, x, z });
  }

  add(action) {
    this.actions.push({ ...action, generated: action.generated ?? true });
  }

  motion(name, where) {
    try {
      return this.motionOf(name);
    } catch (error) {
      throw new SceneError(`${where}: ${error.message}`);
    }
  }

  // Where a motion that travels leaves whoever does it, facing `towards`.
  carried(person, motion, start, duration, towards) {
    const move = [...motion.keys].reverse().find(k => k.move)?.move;
    if (!move) return;
    const [x, z] = this.at(person, start);
    const yaw = towards ? Math.atan2(towards[0] - x, towards[1] - z) : 0;
    const forward = move[2] * person.height, side = move[0] * person.height;
    this.moveTo(person, start, start + duration, [
      x + Math.sin(yaw) * forward + Math.cos(yaw) * side, z + Math.cos(yaw) * forward - Math.sin(yaw) * side]);
  }

  travel(person, to, start, seconds, extra = {}) {
    const [x, z] = this.at(person, start);
    const distance = Math.hypot(to[0] - x, to[1] - z);
    if (distance < 0.05) return;
    this.add({ who: person.name, do: distance > 0.9 ? 'run' : 'walk', at: start, to, for: seconds, ...extra });
    this.moveTo(person, start, start + seconds, to);
    person.free = Math.max(person.free, start + seconds);
  }

  plain(entry, at, where) {
    this.actions.push(entry);
    if (at === Infinity || !entry.who) return;
    const person = this.person(entry.who, where);
    const motion = entry.do ? this.motion(entry.do, where) : null;
    const duration = entry.for ?? (motion ? motion.duration / (entry.speed ?? 1) : 1);
    if (entry.to) this.moveTo(person, at, at + duration, entry.to);
    else if (motion) {
      const other = entry.target ?? entry.face;
      this.carried(person, motion, at, duration, other ? this.at(this.person(other, where), at) : null);
    }
    person.free = Math.max(person.free, at + duration);
  }

  /** One blow and everything that goes with it. */
  strike(entry, where) {
    const attacker = this.person(entry.who, where), target = this.person(entry.target, where);
    const motion = this.motion(entry.do ?? 'cross', where);
    const result = entry.result ?? 'hit';
    if (!RESULTS.includes(result)) throw new SceneError(`${where}: result is one of ${RESULTS.join(', ')}.`);
    const blow = motion.strike ?? { part: 'head', range: 0.8, power: 2 };
    const at = entry.at;
    const contact = at + (motion.beats?.find(b => b.name === 'contact')?.t ?? motion.duration * 0.45);
    const size = (attacker.height + target.height) / 3.4;
    const range = blow.range * size;

    // Step into range, keeping to the line between them.
    const [tx, tz] = this.at(target, at), [ax, az] = this.at(attacker, at);
    let dx = ax - tx, dz = az - tz;
    const apart = Math.hypot(dx, dz) || 1;
    dx /= apart;
    dz /= apart;
    if (apart - range > 0.2 || range - apart > 0.15) {
      const gap = Math.abs(apart - range);
      const seconds = Math.min(1.1, Math.max(0.22, gap / (gap > 0.9 ? RUN : WALK)));
      const start = Math.max(0, at - seconds);
      this.travel(attacker, [tx + dx * range, tz + dz * range], start, at - start || 0.2, { face: target.name });
    }

    // A dodged blow goes where the head was, not after it.
    let thrown = motion;
    if (result === 'dodge') {
      const miss = [0, blow.part === 'head' ? 0.9 : 0.72, (range / attacker.height) * 0.9];
      thrown = { ...motion, keys: motion.keys.map(key => Object.fromEntries(
        Object.entries(key).map(([k, v]) => [k, typeof v === 'string' && v.startsWith('@') ? miss : v]))) };
    }
    const id = entry.id ?? `b${++this.serial}`;
    this.add({ id, who: attacker.name, do: thrown, at, target: target.name, face: target.name, speed: entry.speed, generated: !entry.id });
    this.carried(attacker, motion, at, motion.duration, this.at(target, at));
    attacker.free = at + motion.duration;

    const react = (name, start, duration) => {
      const reaction = this.motion(name, where);
      this.add({ who: target.name, do: name, at: start, face: attacker.name, for: duration });
      this.carried(target, reaction, start, duration ?? reaction.duration, this.at(attacker, start));
      target.free = start + (duration ?? reaction.duration);
    };
    this.add({ who: target.name, at: Math.max(0, at - 0.3), face: attacker.name, for: 0.3 });
    const head = `${target.name}.head`, struck = `${target.name}.${blow.part === 'head' ? 'head' : 'chest'}`;
    const heavy = result === 'launch' || result === 'knockdown' || (result === 'hit' && blow.power >= 3);
    if (result === 'block') {
      react('block', Math.max(0, contact - 0.14));
      this.effects.push({ at: contact, do: 'sparks', where: head, count: 16, for: 0.35 });
      this.sounds.push({ at: contact, sound: 'hit', gain: 0.55 });
    } else if (result === 'dodge') {
      react(blow.part === 'head' ? 'duck' : 'sidestep', Math.max(0, contact - 0.24));
      this.sounds.push({ at: Math.max(0, contact - 0.12), sound: 'whoosh', gain: 0.6 });
    } else {
      const reaction = result === 'launch' ? 'launched' : result === 'knockdown' ? 'fall-back'
        : blow.power >= 3 ? 'skid-back' : blow.part === 'head' ? 'hit-head' : 'hit-body';
      react(reaction, contact);
      this.effects.push({ at: contact, do: 'impact', where: struck, color: heavy ? '#bfe8ff' : '#ffd45a', size: heavy ? 1.25 : 0.9 });
      this.effects.push({ at: contact, do: 'shake', strength: heavy ? 1.6 : 0.8 });
      this.sounds.push({ at: contact, sound: heavy ? 'boom' : 'hit', gain: heavy ? 0.95 : 0.8 });
      if (heavy) this.effects.push({ at: contact, do: 'flash', strength: 0.45 });
      if (result === 'launch' || blow.power >= 3) {
        this.effects.push({ at: contact, do: 'shockwave', where: struck, size: 1.4 });
      }
    }
    this.events.push({ t: contact, start: at, kind: 'strike', a: attacker.name, b: target.name, power: heavy ? 3 : blow.power });
    return contact;
  }

  exchange(entry, where) {
    const names = entry.exchange;
    if (!Array.isArray(names) || names.length !== 2) throw new SceneError(`${where}: exchange takes two names.`);
    const moves = Math.min(12, Math.max(2, entry.moves ?? 4));
    let at = entry.at, turn = 0;
    const offset = Math.floor(this.next() * EXCHANGE_MOVES.length);
    for (let i = 0; i < moves; i++) {
      const last = i === moves - 1;
      const name = last ? entry.do ?? 'spin-kick' : EXCHANGE_MOVES[(offset + i) % EXCHANGE_MOVES.length];
      const result = last ? entry.finish ?? 'hit' : this.next() < 0.6 ? 'block' : 'dodge';
      this.strike({ who: names[turn], do: name, at, target: names[1 - turn], result }, where);
      at += this.motion(name, where).duration * 0.82 + 0.12;
      if (this.next() < 0.75) turn = 1 - turn;
    }
  }

  standing(crowd, t, where) {
    return this.members(crowd, where).filter(p => p.free <= t);
  }

  nearest(found, [x, z], t) {
    const distance = p => Math.hypot(this.at(p, t)[0] - x, this.at(p, t)[1] - z);
    return [...found].sort((a, b) => distance(a) - distance(b));
  }

  // A thrown member lies there, gets up and goes back to the edge of the fight.
  recover(member, centre, from) {
    const down = from + 2.6 + this.next() * 2;
    if (down > this.script.duration - 2) return;
    this.add({ who: member.name, do: 'get-up', at: down });
    const [x, z] = this.at(member, down);
    const angle = Math.atan2(x - centre[0], z - centre[1]);
    const radius = 3.6 + this.next() * 2.4;
    this.travel(member, [centre[0] + Math.sin(angle) * radius, centre[1] + Math.cos(angle) * radius], down + 1.6, 1.4);
  }

  wave(entry, where) {
    const hero = this.person(entry.on, where);
    const count = Math.min(20, Math.max(1, entry.count ?? 3)), every = Math.max(0.9, entry.every ?? 1.5);
    const offset = Math.floor(this.next() * COUNTERS.length);
    for (let i = 0; i < count; i++) {
      const at = entry.at + i * every;
      if (at > this.script.duration - 1) break;
      const centre = this.at(hero, at);
      const free = this.standing(entry.wave, at - 0.8, where);
      // Not the same side every time: the second or third nearest, now and then.
      const member = this.nearest(free, centre, at)[Math.floor(this.next() * Math.min(5, free.length))];
      if (!member) break;
      const attack = ['jab', 'cross', 'front-kick'][Math.floor(this.next() * 3)];
      const range = (this.motion(attack, where).strike?.range ?? 0.8);
      const [mx, mz] = this.at(member, at - 0.8);
      const away = Math.hypot(mx - centre[0], mz - centre[1]) || 1;
      this.travel(member, [centre[0] + ((mx - centre[0]) / away) * range, centre[1] + ((mz - centre[1]) / away) * range],
        Math.max(0, at - 0.8), 0.8, { face: hero.name });
      const contact = this.strike({ who: member.name, do: attack, at, target: hero.name, result: this.next() < 0.5 ? 'block' : 'dodge' }, where);
      const counter = COUNTERS[(offset + i) % COUNTERS.length];
      const finish = entry.finish ?? (i % 3 === 2 ? 'launch' : 'knockdown');
      const thrown = this.strike({ who: hero.name, do: counter, at: contact + 0.14, target: member.name, result: finish }, where);
      this.recover(member, centre, thrown);
    }
  }

  sweep(entry, where) {
    const hero = this.person(entry.by, where);
    const name = entry.do ?? 'spin-kick';
    const motion = this.motion(name, where);
    const at = entry.at;
    const contact = at + (motion.beats?.find(b => b.name === 'contact')?.t ?? motion.duration * 0.55);
    const centre = this.at(hero, at);
    const radius = entry.radius ?? 2.4;
    const near = this.nearest(this.standing(entry.sweep, at, where), centre, contact);
    const thrown = near.filter(p => Math.hypot(this.at(p, contact)[0] - centre[0], this.at(p, contact)[1] - centre[1]) <= radius)
      .slice(0, entry.count ?? 30);
    this.add({ who: hero.name, do: name, at, target: thrown[0]?.name ?? near[0]?.name, face: thrown[0]?.name ?? near[0]?.name });
    hero.free = at + motion.duration;
    thrown.forEach((member, i) => {
      // The blow ripples outward.
      const start = contact + i * 0.025;
      const reaction = i % 4 === 3 ? 'fall-back' : 'launched';
      this.add({ who: member.name, do: reaction, at: start, face: hero.name });
      this.carried(member, this.motion(reaction, where), start, this.motion(reaction, where).duration, centre);
      member.free = start + 2.5;
      this.recover(member, centre, start);
    });
    const hips = `${hero.name}.hips`;
    this.effects.push({ at: contact, do: 'shockwave', where: hips, size: radius * 1.25, flat: true, for: 0.8 });
    this.effects.push({ at: contact, do: 'shockwave', where: `${hero.name}.chest`, size: radius * 0.8 });
    this.effects.push({ at: contact, do: 'flash', strength: 0.55 });
    this.effects.push({ at: contact, do: 'shake', strength: 2, for: 0.55 });
    this.effects.push({ at: contact, do: 'speedlines', for: 0.5 });
    this.sounds.push({ at: contact, sound: 'boom', gain: 1 }, { at: Math.max(0, contact - 0.2), sound: 'whoosh', gain: 0.9 });
    this.events.push({ t: contact, start: at, kind: 'sweep', a: hero.name, b: thrown[0]?.name, power: 3 });
  }

  appear(entry, where) {
    this.presence(entry, entry.appear, 'appear', where);
  }

  vanish(entry, where) {
    this.presence(entry, entry.vanish, 'vanish', where);
  }

  // A crowd coming into being, or dissolving, spreading outward from someone.
  presence(entry, crowd, kind, where) {
    const source = entry.from ?? Object.keys(this.script.cast ?? {})[0];
    const centre = this.at(this.person(source, where), entry.at);
    const members = this.nearest(this.members(crowd, where), centre, entry.at);
    const over = entry.over ?? 1.5;
    members.forEach((member, i) => {
      const at = entry.at + (i / Math.max(1, members.length - 1)) * over;
      this.presences.push({ who: member.name, at, kind });
      member.free = kind === 'vanish' ? Infinity : at + 0.3;
      if (i % 6 === 0) {
        this.effects.push({ at, do: 'shockwave', where: `${member.name}.hips`, size: 0.8, flat: true, color: entry.color ?? '#bfe8ff' });
        this.effects.push({ at, do: 'sparks', where: `${member.name}.chest`, count: 14, color: entry.color ?? '#bfe8ff' });
      }
    });
    this.sounds.push({ at: entry.at, sound: 'whoosh', gain: 0.85 }, { at: entry.at + over * 0.5, sound: 'chime', gain: 0.5 });
    this.events.push({ t: entry.at + over * 0.35, start: entry.at, kind: 'surround', a: source, power: 2 });
  }

  surround(entry, where) {
    const hero = this.person(entry.on, where);
    const centre = this.at(hero, entry.at);
    const found = this.nearest(this.standing(entry.surround, entry.at, where), centre, entry.at);
    const places = formation(found.length, { centre, radius: entry.radius ?? 2.6 });
    const free = [...places];
    for (const member of found) {
      const [x, z] = this.at(member, entry.at);
      // Each takes the nearest place left, so they do not cross through one another.
      let best = 0;
      free.forEach((p, i) => { if (Math.hypot(p[0] - x, p[1] - z) < Math.hypot(free[best][0] - x, free[best][1] - z)) best = i; });
      const [to] = free.splice(best, 1);
      this.travel(member, to, entry.at + this.next() * 0.3, entry.for ?? 1.8, { face: hero.name });
    }
    this.events.push({ t: entry.at + 0.5, start: entry.at, kind: 'surround', a: hero.name, power: 2 });
  }

  swarm(entry, where) {
    const hero = this.person(entry.on, where);
    const centre = this.at(hero, entry.at);
    const found = this.nearest(this.standing(entry.swarm, entry.at, where), centre, entry.at).slice(0, entry.count ?? 14);
    const seconds = entry.for ?? 1.4;
    found.forEach((member, i) => {
      const angle = (i / found.length) * Math.PI * 2 + 0.2;
      const radius = i % 2 ? 1.35 : 0.85;
      this.travel(member, [centre[0] + Math.sin(angle) * radius, centre[1] + Math.cos(angle) * radius],
        entry.at + this.next() * 0.2, seconds, { face: hero.name });
      member.free = entry.at + seconds;
    });
    this.sounds.push({ at: entry.at, sound: 'whoosh', gain: 0.7 });
    this.events.push({ t: entry.at + seconds * 0.6, start: entry.at, kind: 'surround', a: hero.name, power: 2 });
  }

  leap(entry, where) {
    const person = this.person(entry.leap, where);
    const seconds = entry.for ?? 1.2;
    if (!Array.isArray(entry.to)) throw new SceneError(`${where}: leap needs "to": [x, z].`);
    this.add({ who: person.name, do: 'leap', at: entry.at, to: entry.to, for: seconds, lift: entry.height ?? 2 });
    this.moveTo(person, entry.at, entry.at + seconds, entry.to);
    person.free = entry.at + seconds;
    this.sounds.push({ at: entry.at, sound: 'whoosh', gain: 0.9 });
    this.effects.push({ at: entry.at + seconds, do: 'shockwave', where: `${person.name}.hips`, size: 1.6, flat: true });
    this.events.push({ t: entry.at + seconds * 0.45, start: entry.at, kind: 'leap', a: person.name, power: 2 });
  }

  finished() {
    this.events.sort((a, b) => a.t - b.t);
    if (this.script.slowmo !== false) this.slowMotion();
    const camera = Array.isArray(this.script.camera) && this.script.camera.length ? this.script.camera : null;
    return {
      actions: this.actions, effects: this.effects, sounds: this.sounds, time: this.time, events: this.events,
      presences: this.presences,
      camera: camera ?? direct(this.events, this.script, this.people),
    };
  }

  // Heavy blows are slowed, unless time there is already spoken for.
  slowMotion() {
    const taken = this.time.filter(w => typeof w.from === 'number' && typeof w.to === 'number').map(w => [w.from, w.to]);
    let last = -10;
    for (const event of this.events.filter(e => e.power >= 3)) {
      const from = Math.max(0, event.t - 0.07), to = event.t + (event.kind === 'sweep' ? 0.4 : 0.22);
      if (from - last < 2.5 || taken.some(([a, b]) => from < b && to > a)) continue;
      this.time.push({ from, to, speed: event.kind === 'sweep' ? 0.22 : 0.3 });
      taken.push([from, to]);
      last = to;
    }
  }
}

/** Cuts the camera to the action: close for a trade of blows, sweeping round for the big ones. */
export function direct(events, script, people) {
  const hero = Object.keys(script.cast ?? {})[0];
  const crowded = [...people.values()].some(p => p.crowd);
  const shots = [{ at: 0, shot: 'orbit', of: hero, degrees: 70, over: 3.5, distance: crowded ? 7.5 : 4.5, height: crowded ? 3.4 : 1.8, fov: 40 }];
  let cut = 0, side = 1, turn = 0;
  const push = (at, shot) => {
    shots.push({ at: Math.max(0, at), ...shot });
    cut = Math.max(0, at);
    side = -side;
  };
  const spoken = (script.lines ?? []).filter(l => l.who && typeof l.at === 'number')
    .map(l => ({ t: l.at, start: l.at, kind: 'line', a: l.who, power: 4 }));
  for (const event of [...events, ...spoken].sort((a, b) => a.t - b.t)) {
    const lead = event.kind === 'line' ? 0 : Math.min(0.55, event.t - event.start + 0.1);
    const at = event.t - lead;
    const gap = at - cut;
    // A long quiet stretch gets a slow turn round the hero.
    if (gap > 6) push(cut + 3, { shot: 'orbit', of: hero, degrees: 60 * side, over: 4, distance: 5.2, height: 2.2 });
    if (at - cut < (event.power >= 3 ? 0.9 : 1.5) && shots.length > 1) continue;
    const pair = event.b ? [event.a, event.b] : [event.a];
    if (event.kind === 'line') push(at, { shot: 'close', of: event.a, angle: 26 * side });
    else if (event.kind === 'sweep') push(at, { shot: 'orbit', of: event.a, degrees: 150 * side, over: 2.6, distance: 5.6, height: 2.5, fov: 40 });
    else if (event.kind === 'surround') push(at, { shot: 'wide', subjects: [event.a], distance: 8.5, height: 4.6, fov: 40, azimuth: 30 * side, drift: 0.18 });
    else if (event.kind === 'leap') push(at, { shot: 'low', of: event.a, angle: 55 * side, distance: 4.2, height: 0.35, fov: 48 });
    else if (event.power >= 3) push(at, { shot: 'orbit', of: event.b, degrees: 100 * side, over: 1.8, distance: 3.6, height: 1.7 });
    else {
      const choice = turn++ % 4;
      if (choice === 0) push(at, { shot: 'medium', subjects: pair, azimuth: 16 * side });
      else if (choice === 1) push(at, { shot: 'wide', subjects: pair, azimuth: 24 * side, distance: 4.6, height: 1.5, drift: 0.14 });
      else if (choice === 2) push(at, { shot: 'low', subjects: pair, of: event.b, angle: 70 * side, distance: 2.6, height: 0.55 });
      else push(at, { shot: 'shoulder', of: event.a, toward: event.b });
    }
  }
  const end = script.duration;
  if (end - cut > 5) push(cut + 2.5, { shot: 'wide', subjects: [hero], distance: crowded ? 9 : 5, height: crowded ? 4.8 : 2, azimuth: 20, drift: 0.2 });
  return shots;
}
