// A body made from its recipe: any character an agent can describe, with no files.
// Sizes are fractions of the height; bones carry VRM's names, so one motion suits any body.

import * as THREE from 'three';
import { part, segment, toon, INK } from './materials.js';
import { paintedFace, EYE_SHAPES } from './face.js';

const BUILDS = { lean: 0.88, average: 1, broad: 1.22 };
export const HAIR = ['short', 'spiky', 'long', 'ponytail', 'bob', 'bun', 'none'];
export const TOPS = ['tee', 'jacket', 'coat', 'vest'];
export const BOTTOMS = ['trousers', 'shorts', 'skirt'];
export const EXTRAS = ['scarf', 'gloves', 'belt', 'visor', 'headband'];

export const describe = {
  voice: 'optional, beside "body": {"voice": {"pitch": -4}} shifts the spoken voice by -8 to 8 semitones',
  recipe: {
    type: 'aura-toon', height: 'metres, 0.6 to 2.4', build: Object.keys(BUILDS), headSize: '0.85 to 1.3',
    skin: '#rrggbb',
    eyes: { color: '#rrggbb', shape: Object.keys(EYE_SHAPES) },
    hair: { style: HAIR, color: '#rrggbb' },
    top: { style: TOPS, color: '#rrggbb', trim: '#rrggbb' },
    bottom: { style: BOTTOMS, color: '#rrggbb' },
    shoes: { style: ['boots', 'sneakers'], color: '#rrggbb' },
    extras: [{ kind: EXTRAS, color: '#rrggbb' }],
  },
};

const oneOf = (value, list, what) => {
  if (value !== undefined && !list.includes(value)) throw new Error(`${what} is one of ${list.join(', ')}.`);
  return value ?? list[0];
};

export function toonBody(recipe) {
  const height = recipe.height ?? 1.68;
  if (!(height >= 0.6 && height <= 2.4)) throw new Error('height is from 0.6 to 2.4 metres.');
  const build = BUILDS[oneOf(recipe.build, ['average', 'lean', 'broad'], 'build')];
  const H = height, headScale = THREE.MathUtils.clamp(recipe.headSize ?? 1, 0.85, 1.3);
  const skin = recipe.skin ?? '#f2c9a8';
  const top = { style: 'jacket', color: '#d8d8de', trim: '#2a2a33', ...recipe.top };
  const bottom = { style: 'trousers', color: '#2e3140', ...recipe.bottom };
  const shoes = { style: 'boots', color: '#22222a', ...recipe.shoes };
  const hair = { style: 'short', color: '#2b2230', ...recipe.hair };
  oneOf(top.style, TOPS, 'top.style');
  oneOf(bottom.style, BOTTOMS, 'bottom.style');
  oneOf(hair.style, HAIR, 'hair.style');
  const extras = Object.fromEntries((recipe.extras ?? []).map(extra => [oneOf(extra.kind, EXTRAS, 'extras.kind'), extra]));

  const object = new THREE.Group();
  const bones = {};
  const bone = (name, parent, x, y, z) => {
    const node = new THREE.Group();
    node.name = name;
    node.position.set(x * H, y * H, z * H);
    parent.add(node);
    bones[name] = node;
    return node;
  };

  const hips = bone('hips', object, 0, 0.53, 0);
  const spine = bone('spine', hips, 0, 0.05, 0);
  const chest = bone('chest', spine, 0, 0.08, 0);
  const neck = bone('neck', chest, 0, 0.155, 0);
  const head = bone('head', neck, 0, 0.035, 0);
  const sides = [['left', 1], ['right', -1]];
  for (const [side, s] of sides) {
    const upperArm = bone(`${side}UpperArm`, chest, s * 0.108 * build, 0.122, 0);
    const lowerArm = bone(`${side}LowerArm`, upperArm, s * 0.168, 0, 0);
    bone(`${side}Hand`, lowerArm, s * 0.155, 0, 0);
    const upperLeg = bone(`${side}UpperLeg`, hips, s * 0.056 * build, -0.01, 0);
    const lowerLeg = bone(`${side}LowerLeg`, upperLeg, 0, -0.24, 0);
    bone(`${side}Foot`, lowerLeg, 0, -0.24, 0);
  }

  const r = (value, broad = build) => value * H * broad;
  const line = 0.0032 * H;
  const longSleeves = top.style === 'jacket' || top.style === 'coat';

  // Torso.
  const lathe = (parent, profile, color, squash = 0.68) => part(parent,
    new THREE.LatheGeometry(profile.map(([radius, y]) => new THREE.Vector2(r(radius), y * H)), 24), color,
    { scale: [1, 1, squash], outline: line });
  lathe(hips, [[0.001, -0.045], [0.07, -0.035], [0.078, 0.0], [0.062, 0.055]], bottom.color, 0.74);
  lathe(spine, [[0.063, -0.005], [0.06, 0.03], [0.07, 0.085]], top.color);
  lathe(chest, [[0.069, -0.005], [0.092, 0.075], [0.098, 0.112], [0.075, 0.14], [0.03, 0.156], [0.001, 0.158]], top.color);
  if (top.style !== 'tee') {
    for (const s of [-1, 1]) {
      part(chest, new THREE.BoxGeometry(0.012 * H, 0.085 * H, 0.012 * H), top.trim,
        { at: [s * 0.022 * H, 0.096 * H, r(0.065)], rotate: [-0.14, 0, -s * 0.34], outline: line * 0.5 });
    }
  }
  if (top.style === 'jacket' || top.style === 'coat') {
    part(chest, new THREE.TorusGeometry(0.035 * H, 0.012 * H, 8, 24, Math.PI * 1.5), top.trim,
      { at: [0, 0.15 * H, 0], rotate: [Math.PI / 2, 0, Math.PI * 0.75], outline: line * 0.6 });
  }
  if (extras.belt || bottom.style === 'trousers') {
    part(hips, new THREE.CylinderGeometry(r(0.066), r(0.068), 0.022 * H, 24, 1, true), extras.belt?.color ?? INK,
      { at: [0, 0.045 * H, 0], scale: [1, 1, 0.74], outline: line * 0.5 });
  }

  // Arms and legs.
  for (const [side, s] of sides) {
    const sleeve = top.style === 'vest' ? skin : top.color;
    part(bones[`${side}UpperArm`], new THREE.SphereGeometry(r(0.03), 16, 12), sleeve, { outline: line });
    segment(bones[`${side}UpperArm`], [s, 0, 0], 0.168 * H, r(0.031), r(0.025), sleeve, { outline: line });
    segment(bones[`${side}LowerArm`], [s, 0, 0], 0.155 * H, r(0.025), r(0.018),
      longSleeves ? top.color : skin, { outline: line });
    if (longSleeves) {
      part(bones[`${side}LowerArm`], new THREE.CylinderGeometry(r(0.024), r(0.024), 0.02 * H, 16), top.trim,
        { at: [s * 0.142 * H, 0, 0], rotate: [0, 0, Math.PI / 2], outline: line * 0.6 });
    }
    const hand = bones[`${side}Hand`];
    const glove = extras.gloves ? extras.gloves.color ?? INK : skin;
    part(hand, new THREE.SphereGeometry(0.026 * H, 16, 12), glove,
      { at: [s * 0.022 * H, 0, 0], scale: [1.35, 0.85, 1], outline: line });
    part(hand, new THREE.SphereGeometry(0.01 * H, 10, 8), glove,
      { at: [s * 0.02 * H, -0.006 * H, 0.022 * H], scale: [1.5, 1, 1], outline: line * 0.6 });

    const thigh = bottom.style === 'skirt' ? skin : bottom.color;
    segment(bones[`${side}UpperLeg`], [0, -1, 0], 0.24 * H, r(0.045), r(0.031), thigh, { outline: line });
    segment(bones[`${side}LowerLeg`], [0, -1, 0], 0.232 * H, r(0.03), r(0.02),
      bottom.style === 'trousers' ? bottom.color : skin, { outline: line });
    if (shoes.style === 'boots') {
      segment(bones[`${side}LowerLeg`], [0, -1, 0], 0.11 * H, r(0.034), r(0.028), shoes.color,
        { at: [0, -0.125 * H, 0], outline: line });
    }
    part(bones[`${side}Foot`], new THREE.CapsuleGeometry(0.027 * H, 0.05 * H, 6, 16), shoes.color,
      { at: [0, -0.014 * H, 0.025 * H], rotate: [Math.PI / 2, 0, 0], scale: [1.05, 1, 0.8], outline: line });
  }

  // Cloth and hair that trail behind: each swings by how fast the character is moving.
  const swinging = [];
  const tail = (parent, at, lengths, width, color, rest) => {
    let joint = parent;
    lengths.forEach((length, i) => {
      const node = new THREE.Group();
      node.position.set(...(i === 0 ? at : [0, -lengths[i - 1] * H, 0]));
      joint.add(node);
      segment(node, [0, -1, 0], length * H, width(i) * H, width(i + 1) * H, color, { outline: line });
      swinging.push({ node, rest: i === 0 ? rest : 0.06, gain: 1 / (i + 1), phase: swinging.length * 1.7 });
      joint = node;
    });
  };
  const flap = (parent, x, z, width, length, color, rest) => {
    const node = new THREE.Group();
    node.position.set(x * H, 0.02 * H, z * H);
    parent.add(node);
    part(node, new THREE.BoxGeometry(width * H, length * H, 0.008 * H), color,
      { at: [0, -(length / 2) * H, 0], outline: line * 0.7 });
    swinging.push({ node, rest, gain: z > 0 ? 0.35 : 1, phase: swinging.length });
  };
  if (top.style === 'coat') {
    flap(hips, 0.038, -0.056 * build, 0.072 * build, 0.3, top.color, 0.08);
    flap(hips, -0.038, -0.056 * build, 0.072 * build, 0.3, top.color, 0.08);
    flap(hips, 0.062 * build, 0.035, 0.035, 0.26, top.color, -0.1);
    flap(hips, -0.062 * build, 0.035, 0.035, 0.26, top.color, -0.1);
  }
  if (bottom.style === 'skirt') {
    part(hips, new THREE.CylinderGeometry(r(0.066), r(0.13), 0.14 * H, 24, 1, true), bottom.color,
      { at: [0, -0.035 * H, 0], scale: [1, 1, 0.8], material: toon(bottom.color, { side: THREE.DoubleSide }), outline: line });
  }
  if (extras.scarf) {
    const color = extras.scarf.color ?? '#c8323c';
    part(chest, new THREE.TorusGeometry(0.033 * H, 0.017 * H, 10, 24), color,
      { at: [0, 0.152 * H, 0.004 * H], rotate: [Math.PI / 2, 0, 0], outline: line });
    tail(chest, [0.02 * H, 0.15 * H, -0.045 * H], [0.09, 0.09, 0.08], i => 0.022 - i * 0.004, color, 0.35);
  }

  // Head.
  const skull = 0.072 * H * headScale;
  const centre = skull * 0.82;
  const shaped = geometry => {
    const position = geometry.attributes.position;
    for (let i = 0; i < position.count; i++) {
      const y = position.getY(i) / skull;
      // Narrows to a chin.
      if (y < 0) {
        const keep = 1 + y * 0.42;
        position.setX(i, position.getX(i) * keep);
        position.setZ(i, position.getZ(i) * (1 + y * 0.16));
      }
    }
    geometry.computeVertexNormals();
    return geometry;
  };
  part(head, shaped(new THREE.SphereGeometry(skull, 32, 24)), skin, { at: [0, centre, 0], outline: line });
  segment(neck, [0, 1, 0], 0.045 * H, 0.022 * H, 0.02 * H, skin, { outline: line * 0.6 });
  const face = paintedFace({ eyes: recipe.eyes, brows: hair.color });
  const patch = new THREE.Mesh(
    shaped(new THREE.SphereGeometry(skull * 1.012, 32, 24, Math.PI / 2 - 1.05, 2.1, Math.PI / 2 - 0.86, 1.72)),
    new THREE.MeshBasicMaterial({ map: face.texture, transparent: true, depthWrite: false, toneMapped: false }));
  patch.position.set(0, centre, 0);
  head.add(patch);
  for (const s of [-1, 1]) {
    part(head, new THREE.SphereGeometry(skull * 0.17, 12, 10), skin,
      { at: [s * skull * 0.95, centre - skull * 0.12, 0], scale: [0.5, 1, 0.75], outline: line * 0.6 });
  }

  const crown = new THREE.Group();
  crown.position.set(0, centre, 0);
  head.add(crown);
  const lock = (direction, at, length, width) => {
    const geometry = new THREE.ConeGeometry(width * skull, length * skull, 6, 1);
    geometry.translate(0, (length * skull) / 2, 0);
    const mesh = part(crown, geometry, hair.color, { at: at.map(v => v * skull), outline: line * 0.7 });
    mesh.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), new THREE.Vector3(...direction).normalize());
    mesh.scale.z = 0.55;
  };
  if (hair.style !== 'none') {
    // Over the top and down the back, open at the face.
    part(crown, new THREE.SphereGeometry(skull * 1.12, 32, 16, 0, Math.PI * 2, 0, Math.PI * 0.37), hair.color,
      { at: [0, skull * 0.04, -skull * 0.03], material: toon(hair.color, { side: THREE.DoubleSide }), outline: line });
    part(crown, new THREE.SphereGeometry(skull * 1.085, 32, 16, Math.PI * 0.86, Math.PI * 1.28, Math.PI * 0.3, Math.PI * 0.42),
      hair.color, { at: [0, skull * 0.03, -skull * 0.04], material: toon(hair.color, { side: THREE.DoubleSide }), outline: line });
    // Fringe.
    for (let i = -3; i <= 3; i++) {
      const x = i * 0.25;
      lock([x * 0.45 + 0.06, -1, 0.16], [x, 0.93 - Math.abs(i) * 0.04, 0.6 - Math.abs(i) * 0.07],
        0.56 + (i % 2 ? 0.1 : 0), 0.21);
    }
    for (const s of [-1, 1]) lock([s * 0.12, -1, 0.05], [s * 0.93, 0.42, 0.3], hair.style === 'bob' ? 1.3 : 0.95, 0.2);
  }
  if (hair.style === 'spiky') {
    [[0, 1, 0.3], [0.6, 0.8, 0], [-0.6, 0.8, 0], [0.25, 0.9, -0.55], [-0.3, 0.85, -0.6], [0.75, 0.35, -0.55],
      [-0.75, 0.35, -0.55], [0, 0.45, -1], [0.4, 0, -0.95], [-0.4, 0, -0.95]].forEach((d, i) =>
      lock(d, d.map(v => v * 0.82), 0.62 + (i % 3) * 0.14, 0.34));
  }
  if (hair.style === 'bob' || hair.style === 'long') {
    part(crown, new THREE.CylinderGeometry(skull * 1.07, skull * 1.14, skull * 1.25, 24, 1, true,
      Math.PI * 0.62, Math.PI * 0.76), hair.color,
      { at: [0, -skull * 0.42, -skull * 0.06], material: toon(hair.color, { side: THREE.DoubleSide }), outline: line });
  }
  if (hair.style === 'long') {
    for (const x of [-0.45, 0, 0.45]) {
      tail(crown, [x * skull, -skull * 0.7, -skull * 0.85], [0.085, 0.085], i => 0.03 - i * 0.008, hair.color, 0.12);
    }
  }
  if (hair.style === 'ponytail') {
    part(crown, new THREE.SphereGeometry(skull * 0.3, 16, 12), hair.color, { at: [0, skull * 0.3, -skull * 1.05], outline: line });
    tail(crown, [0, skull * 0.3, -skull * 1.12], [0.09, 0.09, 0.08], i => 0.03 - i * 0.007, hair.color, 0.45);
  }
  if (hair.style === 'bun') {
    part(crown, new THREE.SphereGeometry(skull * 0.45, 20, 16), hair.color, { at: [0, skull * 0.95, -skull * 0.55], outline: line });
  }
  if (extras.visor) {
    const color = extras.visor.color ?? '#7ff0ff';
    part(crown, new THREE.CylinderGeometry(skull * 1.1, skull * 1.1, skull * 0.3, 32, 1, true, -1.15, 2.3), color,
      { at: [0, -skull * 0.04, -skull * 0.02], outline: line * 0.5,
        material: new THREE.MeshBasicMaterial({ color, transparent: true, opacity: 0.62, side: THREE.DoubleSide }) });
  }
  if (extras.headband) {
    part(crown, new THREE.TorusGeometry(skull * 1.06, skull * 0.085, 8, 40), extras.headband.color ?? '#c8323c',
      { at: [0, skull * 0.42, -skull * 0.02], rotate: [Math.PI / 2 - 0.12, 0, 0], outline: line * 0.6 });
  }

  const rest = hips.position.clone();
  return {
    object,
    height: H,
    bone: name => bones[name],
    face: weights => face.express(weights),
    reset() {
      for (const node of Object.values(bones)) node.quaternion.identity();
      hips.position.copy(rest);
    },
    /** `drift` is the character's recent movement in its own frame, metres per second. */
    settle(drift, time) {
      for (const item of swinging) {
        const flutter = Math.sin(time * 7 + item.phase) * 0.03 * (1 + Math.min(2, drift.length()));
        item.node.rotation.x = item.rest + THREE.MathUtils.clamp(drift.z * 0.28 + Math.abs(drift.y) * 0.2, -0.5, 1.3) * item.gain + flutter;
        item.node.rotation.z = THREE.MathUtils.clamp(drift.x * 0.22, -0.9, 0.9) * item.gain;
      }
    },
  };
}
