// A scene: its set, cast, crowd, actions, camera and effects. `draw(t)` paints the picture at video
// time `t` from the script alone, so any moment can be drawn, in any order, and always the same.

import * as THREE from 'three';
import { SceneError, resolveTime, scheduleActions, TimeWarp, random } from './timeline.js';
import { checkMotion, mirrored, sample, blend, STANCE, LIMBS } from './motion.js';
import { expand, formation } from './choreography.js';
import { Crowd } from './crowd.js';
import { reach } from './ik.js';
import { buildBody } from '../bodies/index.js';
import { buildSet } from '../sets.js';
import { buildProp, loadSprite } from '../props.js';
import { shots, frameCamera } from '../camera.js';
import { effects } from '../effects.js';

const BLEND_IN = 0.12, BLEND_OUT = 0.22, TURN = 0.2, MOST_CROWD = 150;
const LIMB_BONES = {
  leftHand: ['leftUpperArm', 'leftLowerArm', 'leftElbow'], rightHand: ['rightUpperArm', 'rightLowerArm', 'rightElbow'],
  leftFoot: ['leftUpperLeg', 'leftLowerLeg', 'leftKnee'], rightFoot: ['rightUpperLeg', 'rightLowerLeg', 'rightKnee'],
};
// Roughly how high each part is, for those not posed: a crowd shares one body.
const HEIGHTS = { head: 0.89, chest: 0.72, hips: 0.53 };
const smooth = u => u * u * (3 - 2 * u);
const vector = new THREE.Vector3(), other = new THREE.Vector3(), rotation = new THREE.Quaternion();
const Y = THREE.Object3D.DEFAULT_UP;

export class Stage {
  /** `data`: the script, the assets it names, the speech, and where files are fetched from. */
  static async build(data, { width, height, url }) {
    const stage = new Stage(data);
    await stage.load(width, height, url);
    return stage;
  }

  constructor(data) {
    this.data = data;
    this.script = data.script;
    this.fps = data.fps ?? 60;
    this.problems = [];
    this.places = new Map();
  }

  asset(kind, reference, what) {
    if (reference && typeof reference === 'object') return reference;
    const found = this.data[kind]?.[reference];
    if (!found) throw new SceneError(`${what}: there is no ${kind.replace(/s$/, '')} "${reference}".`);
    return found;
  }

  async body(recipe, url, what) {
    try {
      const body = await buildBody(recipe.body ?? recipe, { url });
      for (const held of recipe.holds ?? []) this.hold(body, held, what);
      return body;
    } catch (error) {
      throw new SceneError(`${what}: ${error.message}`);
    }
  }

  hold(body, held, what) {
    const bone = body.bone(held.bone ?? 'rightHand');
    if (!bone) throw new SceneError(`${what}: there is no bone ${held.bone}.`);
    const prop = buildProp(this.asset('props', held.prop, what), held.prop);
    prop.position.set(...(held.at ?? [0, 0, 0]));
    prop.rotation.set(...(held.rotate ?? [0, 0, 0]).map(THREE.MathUtils.degToRad));
    prop.scale.setScalar(held.scale ?? 1);
    bone.add(prop);
  }

  async load(width, height, url) {
    const script = this.script;
    const duration = script.duration;
    if (!(duration > 0 && duration <= 120)) throw new SceneError('duration must be from 0 to 120 seconds.');
    const cast = Object.entries(script.cast ?? {});
    if (!cast.length || cast.length > 8) throw new SceneError('cast holds one to eight characters.');

    this.renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true, powerPreference: 'high-performance' });
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    this.scene = new THREE.Scene();
    this.camera = new THREE.PerspectiveCamera(34, 16 / 9, 0.05, 200);
    this.canvas = new OffscreenCanvas(width, height);
    this.paint = this.canvas.getContext('2d', { alpha: false });
    this.resize(width, height);
    this.effectGroup = new THREE.Group();
    this.scene.add(this.effectGroup);
    const set = script.set ? this.asset('sets', script.set, 'set') : {};
    const before = new Set(this.scene.children);
    this.updateSet = await buildSet(this.scene, set, (kind, reference, what) => this.asset(kind, reference, what));
    // What can stand between the camera and the action.
    this.scenery = this.scene.children.filter(o => !before.has(o) && (o.isMesh || o.isGroup) && !o.isInstancedMesh)
      .map(object => ({ object, box: new THREE.Box3().setFromObject(object) }))
      .filter(({ box }) => box.max.y - box.min.y > 0.6 && box.max.x - box.min.x < 8);

    this.actors = new Map();
    this.crowds = [];
    let number = 0;
    const actor = (name, member, body, extra) => {
      const found = {
        name, member, body, actions: [], motions: [], moves: [], faces: [], seed: ++number,
        stance: member.stance ? this.stance(member.stance, name) : null,
        at: new THREE.Vector3(...(member.at ?? [0, 0, 0])), ...extra,
      };
      this.actors.set(name, found);
      return found;
    };
    const resting = body => {
      body.object.updateMatrixWorld(true);
      const hips = body.bone('hips');
      return { rest: hips.position.clone(), scale: hips.parent.getWorldScale(new THREE.Vector3()).y };
    };
    for (const [name, member] of cast) {
      if (!/^[a-z0-9_-]{1,30}$/i.test(name)) throw new SceneError(`Cast name ${name}: use letters, digits, - and _.`);
      const body = await this.body(this.asset('characters', member.character, `cast.${name}.character`), url, `cast.${name}`);
      for (const held of member.holds ?? []) this.hold(body, held, `cast.${name}`);
      this.scene.add(body.object);
      actor(name, member, body, resting(body));
    }
    await this.gather(url, actor, resting);

    const { actions, effects: blows, sounds, time, camera, events, presences } = this.direct();
    this.events = events;
    for (const { who, at, kind } of [...presences].sort((a, b) => a.at - b.at)) {
      const actor = this.actors.get(who);
      (actor.presence ??= []).push({ at, kind });
    }
    const checked = new Set();
    const motionOf = reference => {
      const motion = this.asset('motions', reference, 'An action');
      if (!checked.has(motion)) {
        checkMotion(motion, `Motion ${typeof reference === 'string' ? reference : 'written inline'}`);
        checked.add(motion);
      }
      return motion;
    };
    const scheduled = scheduleActions(actions, motionOf);
    this.beats = scheduled.beats;
    this.warp = new TimeWarp(time.map((w, i) => ({
      speed: w.speed,
      from: resolveTime(w.from, this.beats, `time ${i + 1} from`),
      to: resolveTime(w.to, this.beats, `time ${i + 1} to`),
    })), duration);
    for (const action of scheduled.actions) this.place(action);

    const when = (value, what) => this.warp.video(Math.min(duration, resolveTime(value, this.beats, what)));
    this.shots = (camera.length ? camera : [{ at: 0, shot: 'wide' }]).map((shot, i) => {
      if (!shots[shot.shot]) throw new SceneError(`Camera ${i + 1}: shot is one of ${Object.keys(shots).join(', ')}.`);
      return { ...shot, videoStart: when(shot.at ?? 0, `camera ${i + 1}`) };
    }).sort((a, b) => a.videoStart - b.videoStart);
    this.shots.forEach((shot, i) => { shot.videoEnd = this.shots[i + 1]?.videoStart ?? this.warp.duration; });

    this.lines = (script.lines ?? []).map((line, i) => {
      if (line.who && !this.actors.has(line.who)) throw new SceneError(`Line ${i + 1}: "${line.who}" is not in the cast.`);
      const speech = this.data.speech?.[i];
      return { ...line, video: when(line.at, `line ${i + 1}`), duration: speech?.duration ?? 0, envelope: speech?.envelope ?? [] };
    });
    this.sounds = sounds.map((sound, i) => ({ sound: sound.sound, gain: sound.gain ?? 0.8, at: when(sound.at, `sound ${i + 1}`) }));

    const art = new Map();
    this.effects = [];
    for (const [i, effect] of blows.entries()) {
      const kind = effects[effect.do];
      if (!kind) throw new SceneError(`Effect ${i + 1}: do is one of ${Object.keys(effects).join(', ')}.`);
      const story = Math.min(duration, resolveTime(effect.at, this.beats, `effect ${i + 1}`));
      const made = { ...effect, kind, index: i, video: this.warp.video(story), life: effect.for ?? kind.life };
      if (effect.do === 'sprite') {
        if (!effect.where) throw new SceneError(`Effect ${i + 1}: a sprite needs "where".`);
        if (!art.has(effect.sprite)) {
          art.set(effect.sprite, await loadSprite(this.asset('sprites', effect.sprite, `effect ${i + 1}`), effect.sprite));
        }
        made.art = art.get(effect.sprite);
      }
      if (effect.where) {
        // Where it happened stays put, even as the character moves on.
        this.pose(story);
        made.origin = this.locate(effect.where, `Effect ${i + 1}`);
      }
      this.effects.push(made);
    }
    this.review();
  }

  stance(reference, name) {
    const stance = this.asset('motions', reference, `${name}.stance`);
    checkMotion(stance, `The stance of ${name}`);
    return stance;
  }

  // The crowds: many of one character, standing in rings.
  async gather(url, actor, resting) {
    for (const [name, crowd] of Object.entries(this.script.crowd ?? {})) {
      if (!/^[a-z0-9_-]{1,30}$/i.test(name) || this.actors.has(name)) throw new SceneError(`Crowd name ${name} is taken or not a name.`);
      const count = Math.round(crowd.count ?? 20);
      const already = this.crowds.reduce((sum, c) => sum + c.members.length, 0);
      if (!(count > 0 && count + already <= MOST_CROWD)) throw new SceneError(`Crowds hold at most ${MOST_CROWD} in all.`);
      const recipe = this.asset('characters', crowd.character, `crowd.${name}.character`);
      if ((recipe.body ?? recipe).type !== 'aura-toon') throw new SceneError(`Crowd ${name}: only aura-toon characters can be a crowd.`);
      const body = await this.body(recipe, url, `crowd.${name}`);
      body.face({ angry: 0.45 });
      const centre = this.actors.get(crowd.around)?.at ?? new THREE.Vector3(...(crowd.at ?? [0, 0, 0]));
      const places = formation(count, { centre: [centre.x, centre.z], radius: crowd.radius ?? 3.6, spacing: crowd.spacing ?? 0.95 });
      const group = { body, instances: new Crowd(body, count, this.scene), members: [] };
      const facing = crowd.facing ?? crowd.around ?? Object.keys(this.script.cast)[0];
      const rest = resting(body);
      places.forEach(([x, z], i) => {
        group.members.push(actor(`${name}#${i + 1}`, { facing, stance: crowd.stance ?? 'guard', at: [x, 0, z] }, body,
          { ...rest, crowd: name, index: i }));
      });
      this.crowds.push(group);
    }
  }

  // What the choreography makes of the script.
  direct() {
    const people = {};
    for (const a of this.actors.values()) people[a.name] = { x: a.at.x, z: a.at.z, height: a.body.height, crowd: a.crowd };
    return expand(this.script, people, reference => this.asset('motions', reference, 'A motion'),
      reference => this.asset('combos', reference, 'A combo'));
  }

  // Gives an action its starting place and keeps what it changes where it can be found quickly.
  place(action) {
    const actor = this.actors.get(action.who);
    if (!actor) throw new SceneError(`Action ${action.index + 1}: "${action.who}" is not in the cast.`);
    if (action.mirror && action.motion) action.motion = mirrored(action.motion);
    if (action.face !== undefined && typeof action.face !== 'number' && !this.actors.has(action.face)) {
      throw new SceneError(`Action ${action.index + 1}: face "${action.face}" is not in the cast.`);
    }
    this.places.clear();
    action.from = this.position(actor, action.start);
    action.yaw = this.heading(actor, action.start, false);
    actor.actions.push(action);
    if (action.face !== undefined) actor.faces.push(action);
    if (action.motion) actor.motions.push(action);
    if (action.to || action.motion?.keys.some(k => k.move)) actor.moves.push(action);
    this.places.clear();
  }

  resize(width, height) {
    this.width = width;
    this.height = height;
    this.canvas.width = width;
    this.canvas.height = height;
    this.renderer.setPixelRatio(1);
    this.renderer.setSize(width, height, false);
    this.camera.aspect = width / height;
    // Draws the eye to the middle.
    const shade = this.paint.createRadialGradient(width / 2, height / 2, height * 0.45, width / 2, height / 2, width * 0.7);
    shade.addColorStop(0, 'rgba(6,4,16,0)');
    shade.addColorStop(1, 'rgba(6,4,16,0.34)');
    this.vignette = shade;
  }

  // --- Where and how each character is, in story time ---

  position(actor, story) {
    const known = this.places.get(actor);
    if (known?.story === story) return known.position.clone();
    const position = actor.at.clone();
    let i = actor.moves.length - 1;
    while (i >= 0 && actor.moves[i].start > story) i--;
    if (i >= 0) {
      const action = actor.moves[i];
      const local = Math.min(story - action.start, action.duration);
      if (action.to) {
        const u = local / Math.max(0.01, action.duration);
        position.lerpVectors(action.from, vector.set(action.to[0], 0, action.to[1]), smooth(u));
        if (action.lift) position.y = 4 * action.lift * u * (1 - u);
      } else {
        const move = sample(action.motion, Math.min(local * action.speed, action.motion.duration), undefined, ['move']).move;
        position.copy(vector.set(...move).multiplyScalar(actor.body.height).applyAxisAngle(Y, action.yaw)).add(action.from);
        position.y = Math.max(0, position.y);
      }
    }
    this.places.set(actor, { story, position: position.clone() });
    return position;
  }

  /** The way a character faces, in radians. Travelling somewhere turns it that way. */
  heading(actor, story, travelling = true) {
    const position = this.position(actor, story);
    const towards = facing => {
      if (typeof facing === 'number') return THREE.MathUtils.degToRad(facing);
      const target = this.actors.get(facing);
      if (!target) throw new SceneError(`${actor.name} faces "${facing}", who is not in the cast.`);
      const line = this.position(target, story).sub(position);
      return line.x * line.x + line.z * line.z < 0.0001 ? 0 : Math.atan2(line.x, line.z);
    };
    const turned = (from, to, weight) => from + Math.atan2(Math.sin(to - from), Math.cos(to - from)) * weight;
    const rest = actor.member.facing ?? [...this.actors.values()].find(a => a !== actor && !a.crowd)?.name ?? 0;
    let i = actor.faces.length - 1;
    while (i >= 0 && actor.faces[i].start > story) i--;
    let yaw = towards(i >= 0 ? actor.faces[i].face : rest);
    if (i >= 0 && story - actor.faces[i].start < TURN) {
      yaw = turned(towards(i > 0 ? actor.faces[i - 1].face : rest), yaw, smooth((story - actor.faces[i].start) / TURN));
    }
    if (!travelling) return yaw;
    let m = actor.moves.length - 1;
    while (m >= 0 && actor.moves[m].start > story) m--;
    const action = actor.moves[m];
    if (action?.to && !action.keepFacing) {
      const local = story - action.start;
      const along = other.set(action.to[0] - action.from.x, 0, action.to[1] - action.from.z);
      if (local <= action.duration && along.lengthSq() > 0.04) {
        yaw = turned(yaw, Math.atan2(along.x, along.z), smooth(Math.min(1, local / 0.18, (action.duration - local) / 0.18)));
      }
    }
    return yaw;
  }

  channels(actor, story, resolve) {
    let channels = { ...STANCE };
    if (actor.stance) {
      channels = blend(channels, sample(actor.stance, (story + actor.seed * 0.37) % actor.stance.duration), 1);
    }
    // Breathing.
    const breath = Math.sin(story * 2.1 + actor.seed * 2);
    channels.spine = [channels.spine[0] + breath * 0.9, channels.spine[1], channels.spine[2]];
    for (const hand of ['leftHand', 'rightHand']) channels[hand] = [channels[hand][0], channels[hand][1] + breath * 0.004, channels[hand][2]];

    const reaching = {};
    const motions = actor.motions;
    for (let n = 0; n < motions.length; n++) {
      const action = motions[n];
      const local = story - action.start;
      if (local < 0) break;
      const motion = action.motion;
      // A held pose, such as lying where they fell, lasts until their next action takes over.
      const end = motion.hold ? Math.max(action.duration, (motions[n + 1]?.start ?? Infinity) - action.start) : action.duration;
      if (local >= end + BLEND_OUT) continue;
      let time = Math.min(local, motion.loop ? local : action.duration) * action.speed;
      time = motion.loop ? time % motion.duration : Math.min(time, motion.duration);
      const weight = smooth(Math.min(1, local / BLEND_IN, 1 - Math.max(0, local - end) / BLEND_OUT));
      const found = sample(motion, time, name => resolve?.(action, name) ?? null);
      channels = blend(channels, found, weight);
      for (const limb of LIMBS) {
        if (found.reaching[limb]) reaching[limb] = { action, name: found.reaching[limb] };
        else if (found[limb]) delete reaching[limb];
      }
    }
    return { channels, reaching };
  }

  apply(actor, story, resolve) {
    const { body } = actor;
    const H = body.height, flip = body.flip ?? 1;
    const { channels, reaching } = this.channels(actor, story, resolve);
    const position = this.position(actor, story);
    body.reset();
    body.object.position.copy(position);
    body.object.rotation.y = this.heading(actor, story) + THREE.MathUtils.degToRad(channels.turn);
    body.object.updateMatrixWorld(true);

    const hips = body.bone('hips');
    hips.parent.getWorldQuaternion(rotation).invert();
    vector.set(...channels.hips).multiplyScalar(H).applyQuaternion(body.object.quaternion).applyQuaternion(rotation);
    hips.position.copy(actor.rest).addScaledVector(vector, 1 / actor.scale);

    const angle = (bone, [pitch, yaw, roll], share) => body.bone(bone)?.rotation.set(
      THREE.MathUtils.degToRad(pitch * share) * flip, THREE.MathUtils.degToRad(yaw * share),
      THREE.MathUtils.degToRad(roll * share) * flip, 'YXZ');
    angle('hips', channels.lean, 1);
    angle('spine', channels.spine, 0.5);
    angle('chest', channels.spine, 0.5);
    angle('neck', channels.head, 0.4);
    angle('head', channels.head, 0.6);
    body.object.updateMatrixWorld(true);

    const short = {};
    const world = local => body.object.localToWorld(new THREE.Vector3(...local).multiplyScalar(H));
    for (const [limb, [upper, lower, pole]] of Object.entries(LIMB_BONES)) {
      const towards = new THREE.Vector3(...channels[pole]).applyQuaternion(body.object.quaternion);
      const missed = reach(body.bone(upper), body.bone(lower), body.bone(limb), world(channels[limb]), towards);
      if (reaching[limb]) short[limb] = { missed, ...reaching[limb] };
      if (limb.endsWith('Foot') && channels[limb][1] < 0.12 && Math.abs(channels.lean[0]) < 30) {
        const foot = body.bone(limb);
        foot.parent.getWorldQuaternion(rotation).invert();
        foot.quaternion.copy(rotation).multiply(body.object.quaternion);
        if (flip < 0) foot.quaternion.multiply(new THREE.Quaternion().setFromAxisAngle(Y, Math.PI));
      }
    }
    return { channels, reaching, short };
  }

  // Where a reaching hand or foot goes: onto the other character, stopping at its surface.
  resolver(actor) {
    return (action, name) => {
      const target = this.actors.get(action.target ?? [...this.actors.values()].find(a => a !== actor && !a.crowd)?.name);
      if (!target) return null;
      const point = this.locate(`${target.name}.${name.slice(1)}`, 'A target');
      other.copy(actor.body.object.position).sub(point).setY(0).normalize();
      point.addScaledVector(other, target.body.height * 0.055);
      return actor.body.object.worldToLocal(point).divideScalar(actor.body.height).toArray();
    };
  }

  /** The world position of "name.bone". */
  locate(where, what) {
    const [name, bone = 'chest'] = String(where).split('.');
    const actor = this.actors.get(name);
    if (actor?.crowd) {
      // Its body is shared, so where it is comes from how it stands.
      const point = this.position(actor, this.story ?? 0);
      point.y += actor.body.height * (HEIGHTS[bone] ?? 0.5);
      return point;
    }
    const node = actor?.body.bone(bone);
    if (!node) throw new SceneError(`${what}: "${where}" is not a character's bone, such as name.head or name.rightFoot.`);
    node.updateWorldMatrix(true, false);
    const point = node.getWorldPosition(new THREE.Vector3());
    if (bone === 'head') point.y += actor.body.height * 0.06;
    return point;
  }

  /** Puts the cast where they are at this story time. Those reaching go second, once their targets stand. */
  pose(story) {
    this.story = story;
    const posed = new Map();
    const cast = [...this.actors.values()].filter(a => !a.crowd);
    for (const actor of cast) posed.set(actor, this.apply(actor, story));
    for (const [actor, first] of posed) {
      if (Object.keys(first.reaching).length) posed.set(actor, this.apply(actor, story, this.resolver(actor)));
    }
    return posed;
  }

  clearView(view) {
    const eye = this.camera.position;
    const distance = view ? eye.distanceTo(view.target) : 0;
    const ray = view ? new THREE.Ray(eye.clone(), view.target.clone().sub(eye).normalize()) : null;
    for (const { object, box } of this.scenery) {
      const hit = ray && ray.intersectBox(box, vector);
      object.visible = !hit || vector.distanceTo(eye) > distance * 0.85;
    }
  }

  // How much of a crowd member is there: 0 before it appears or once it has dissolved.
  presence(actor, story) {
    const changes = actor.presence;
    if (!changes) return 1;
    let i = changes.length - 1;
    while (i >= 0 && changes[i].at > story) i--;
    if (i < 0) return changes[0].kind === 'appear' ? 0 : 1;
    const u = Math.min(1, (story - changes[i].at) / 0.35);
    return changes[i].kind === 'appear' ? u : 1 - u;
  }

  // Each member of a crowd in turn takes the shared body. Those in the camera's way are left out.
  poseCrowds(story, view) {
    const eye = this.camera.position;
    const sight = view ? view.target.clone().sub(eye).setY(0) : null;
    const length = sight?.lengthSq() || 1;
    for (const crowd of this.crowds) {
      for (const actor of crowd.members) {
        const there = this.presence(actor, story);
        if (there <= 0.02) {
          crowd.instances.hide(actor.index);
          continue;
        }
        const position = this.position(actor, story);
        if (sight && eye.y < 3 && !view.keep?.includes(actor.name)) {
          vector.copy(position).sub(eye).setY(0);
          // Right against the lens even a fighter is in the way.
          const near = vector.length() < 0.95;
          const along = THREE.MathUtils.clamp(vector.dot(sight) / length, 0, 1);
          const aside = vector.addScaledVector(sight, -along).length();
          if (near || (!this.busy(actor, story) && along > 0.04 && along < 0.72 && aside < 0.42)) {
            crowd.instances.hide(actor.index);
            continue;
          }
        }
        if (Object.keys(this.apply(actor, story).reaching).length) this.apply(actor, story, this.resolver(actor));
        crowd.body.settle(this.drift(actor, story), story);
        // Coming or going, it is drawn out thin and tall.
        crowd.body.object.scale.set(there, 1 + (1 - there) * 0.6, there);
        crowd.instances.keep(actor.index);
        crowd.body.object.scale.setScalar(1);
      }
      crowd.instances.commit();
    }
  }

  // Fighting, falling or getting up: not to be cleared out of the way.
  busy(actor, story) {
    return actor.motions.some(a => !a.motion.loop && story > a.start - 0.3 && (a.motion.hold || story < a.start + a.duration + 0.3));
  }

  drift(actor, story) {
    const now = this.position(actor, story), before = this.position(actor, Math.max(0, story - 0.08));
    this.places.delete(actor);
    return now.sub(before).divideScalar(0.08).applyQuaternion(actor.body.object.quaternion.clone().invert());
  }

  // --- The picture ---

  faceFor(actor, channels, story, video) {
    const face = { ...channels.face };
    const next = random(actor.seed * 13 + Math.floor(story / 3.1));
    const blinkAt = next() * 2.8;
    const since = (story % 3.1) - blinkAt;
    if (since >= 0 && since < 0.13) face.blink = Math.max(face.blink ?? 0, 1);
    for (const line of this.lines) {
      if (line.who !== actor.name) continue;
      const level = line.envelope[Math.floor((video - line.video) * 30)];
      if (level !== undefined && video >= line.video) face.mouth = Math.max(face.mouth ?? 0, level);
    }
    return face;
  }

  // What a camera shot needs to know of someone.
  subject(name, story, posed = true) {
    const actor = this.actors.get(name);
    if (!actor) return null;
    const at = this.position(actor, story), H = actor.body.height;
    // Bodies are framed from where they stand, which is steady; a face from where it really is.
    return {
      chest: at.clone().setY(at.y + H * 0.68),
      head: posed && !actor.crowd ? this.locate(`${name}.head`, 'A shot') : at.clone().setY(at.y + H * 0.89),
      yaw: this.heading(actor, story), height: H,
    };
  }

  frame(video, story, posed = true) {
    const leads = [...this.actors.values()].filter(a => !a.crowd).slice(0, 2).map(a => a.name);
    return frameCamera(this.camera, this.shots, video, name => this.subject(name, story, posed), leads);
  }

  draw(video, override = {}) {
    const story = Math.min(this.script.duration, this.warp.story(video));
    this.places.clear();

    // Ribbons look back, so they are gathered before the characters take this frame's pose.
    const active = this.effects.filter(e => video >= e.video && video < e.video + e.life);
    const trails = new Map();
    for (const effect of active.filter(e => e.do === 'trail')) {
      const points = [];
      for (let i = 0; i <= 10; i++) {
        this.pose(this.warp.story(Math.max(effect.video, video - i * 0.022)));
        points.push(this.locate(effect.where, 'A trail'));
      }
      trails.set(effect, points);
    }

    const posed = this.pose(story);
    for (const [actor, { channels }] of posed) {
      actor.body.face({ ...this.faceFor(actor, channels, story, video), ...override.face });
      actor.body.settle(this.drift(actor, story), story);
    }

    let view = null;
    if (override.view) override.view(this.camera);
    else view = this.frame(video, story);
    this.updateSet(story, this.camera);
    this.clearView(view);
    this.poseCrowds(story, view);

    for (const effect of active) {
      const shake = effect.kind.shake?.({ effect, age: video - effect.video, life: effect.life });
      if (shake) this.camera.position.add(shake);
    }
    for (const child of [...this.effectGroup.children]) {
      this.effectGroup.remove(child);
      child.geometry?.dispose();
      child.material?.dispose();
    }
    for (const effect of active) {
      effect.kind.world?.({
        group: this.effectGroup, effect, age: video - effect.video, life: effect.life, index: effect.index,
        origin: effect.origin, camera: this.camera, past: seconds => trails.get(effect)[Math.round(seconds / 0.022)],
      });
    }
    this.renderer.render(this.scene, this.camera);
    this.paint.drawImage(this.renderer.domElement, 0, 0, this.width, this.height);
    this.paint.fillStyle = this.vignette;
    this.paint.fillRect(0, 0, this.width, this.height);

    for (const effect of active) {
      if (!effect.kind.screen) continue;
      let point = { x: this.width / 2, y: this.height / 2 };
      if (effect.origin) {
        vector.copy(effect.origin).project(this.camera);
        point = { x: (vector.x + 1) / 2 * this.width, y: (1 - vector.y) / 2 * this.height };
      }
      this.paint.save();
      effect.kind.screen({
        draw: this.paint, width: this.width, height: this.height, effect, point, index: effect.index,
        age: video - effect.video, life: effect.life,
      });
      this.paint.restore();
    }
  }

  // --- What would look wrong ---

  review() {
    const seconds = value => `${value.toFixed(1)} s`;
    const cast = [...this.actors.values()].filter(a => !a.crowd);
    for (const actor of cast) {
      for (const action of actor.actions) {
        if (action.generated) continue;
        if (action.start >= this.script.duration) this.problems.push(`${actor.name} has an action after the scene ends.`);
        for (const beat of action.motion?.beats ?? []) {
          const story = action.start + beat.t / action.speed;
          if (story > this.script.duration) continue;
          this.places.clear();
          for (const [limb, { missed }] of Object.entries(this.pose(story).get(actor).short)) {
            if (missed > 0.08) {
              this.problems.push(`${actor.name}'s ${limb} is ${missed.toFixed(2)} m short of its target at ${seconds(this.warp.video(story))} `
                + '(video time). Move them closer before it, with an action\'s "to", or write it as a strike with "result".');
            }
          }
        }
      }
    }
    for (let story = 0; story <= this.script.duration; story += 0.5) {
      this.places.clear();
      for (let i = 0; i < cast.length; i++) {
        for (let j = i + 1; j < cast.length; j++) {
          const gap = this.position(cast[i], story).distanceTo(this.position(cast[j], story));
          if (gap < 0.3) {
            this.problems.push(`${cast[i].name} and ${cast[j].name} overlap (${gap.toFixed(2)} m apart) at ${seconds(this.warp.video(story))}.`);
            story = this.script.duration;
          }
        }
      }
    }
    // The subject of a shot should be in the picture.
    for (let video = 0.2; video < this.warp.duration; video += 0.7) {
      const story = this.warp.story(video);
      this.places.clear();
      this.frame(video, story, false);
      this.camera.updateMatrixWorld(true);
      const shot = this.shots.find(s => video < s.videoEnd);
      // A fixed or over-the-shoulder shot frames what it was told to.
      if (!shot || shot.shot === 'fixed' || shot.shot === 'shoulder') continue;
      const lead = shot.of ?? cast[0].name;
      const subject = this.subject(lead, story, false);
      vector.copy(shot.shot === 'close' ? subject.head : subject.chest).project(this.camera);
      if (Math.abs(vector.x) > 1 || Math.abs(vector.y) > 1.1 || vector.z > 1) {
        this.problems.push(`${lead} is out of the picture at ${seconds(video)}.`);
        video += 4;
      }
    }
    const spoken = this.lines.filter(l => l.duration).sort((a, b) => a.video - b.video);
    spoken.forEach((line, i) => {
      const next = spoken[i + 1];
      if (next && line.video + line.duration > next.video) {
        this.problems.push(`The line at ${seconds(line.video)} runs ${line.duration.toFixed(1)} s, into the next one.`);
      }
      if (line.video + line.duration > this.warp.duration) {
        this.problems.push(`The line at ${seconds(line.video)} runs past the end of the scene.`);
      }
    });
    this.places.clear();
    this.problems = [...new Set(this.problems)].slice(0, 20);
  }

  report() {
    const round = value => Math.round(value * 100) / 100;
    const named = new Set((this.script.actions ?? []).map(a => a.id).filter(Boolean));
    return {
      duration: round(this.warp.duration),
      frames: Math.ceil(this.warp.duration * this.fps),
      fps: this.fps,
      lines: this.lines.map(line => ({ at: round(line.video), duration: round(line.duration) })),
      sounds: this.sounds.map(s => ({ ...s, at: round(s.at) })),
      beats: Object.fromEntries([...this.beats].filter(([name]) => named.has(name.split(':')[0]))
        .map(([name, times]) => [name, times.map(t => round(this.warp.video(t)))])),
      moments: this.events.slice(0, 40).map(e => `${round(this.warp.video(e.t))} ${e.kind} ${e.a}${e.b ? ` > ${e.b}` : ''}`),
      problems: this.problems,
    };
  }
}
