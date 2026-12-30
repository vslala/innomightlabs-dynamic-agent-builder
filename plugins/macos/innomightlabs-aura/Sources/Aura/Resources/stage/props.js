// Props are models built from simple shapes; sprites are flat pictures drawn in SVG. Both are
// library assets an agent designs, placed in sets, held by characters or thrown as effects.

import * as THREE from 'three';
import { part } from './bodies/materials.js';
import { SceneError } from './core/timeline.js';

export const SHAPES = {
  box: ([x = 1, y = 1, z = 1]) => new THREE.BoxGeometry(x, y, z),
  cylinder: ([radius = 0.5, height = 1, top = radius]) => new THREE.CylinderGeometry(top, radius, height, 24),
  cone: ([radius = 0.5, height = 1]) => new THREE.ConeGeometry(radius, height, 24),
  sphere: ([radius = 0.5]) => new THREE.SphereGeometry(radius, 24, 16),
  dome: ([radius = 0.5]) => new THREE.SphereGeometry(radius, 24, 12, 0, Math.PI * 2, 0, Math.PI / 2),
  capsule: ([radius = 0.2, length = 0.6]) => new THREE.CapsuleGeometry(radius, length, 6, 16),
  ring: ([radius = 0.5, thickness = 0.05]) => new THREE.TorusGeometry(radius, thickness, 8, 48),
  plane: ([x = 1, y = 1]) => new THREE.PlaneGeometry(x, y),
};

export const describe = {
  prop: {
    parts: [{ shape: Object.keys(SHAPES), size: 'box [w,h,d]; cylinder [radius,height,topRadius]; sphere/dome [radius]; capsule [radius,length]; ring [radius,thickness]',
      at: '[x,y,z] metres from the prop origin (its base)', rotate: '[x,y,z] degrees', color: '#rrggbb', glow: 'true for light sources' }],
    use: 'In a set: {"prop":"name","at":[x,y,z],"rotate":[..],"scale":1,"repeat":{"count":n,"step":[..]}}. Held: cast member "holds": [{"prop":"name","bone":"rightHand","at":[..],"rotate":[..]}].',
  },
  sprite: {
    svg: 'a complete <svg> with a viewBox, transparent background',
    use: 'In a set: {"sprite":"name","at":[x,y,z],"size":[w,h]}; as an effect: {"do":"sprite","sprite":"name","at":t,"where":"name.head","size":metres,"rise":metres}.',
  },
};

const radians = THREE.MathUtils.degToRad;

/** A part is a shape placed in its parent. */
export function shapeMesh(parent, piece, where, material) {
  const shape = SHAPES[piece.shape];
  if (!shape) throw new SceneError(`${where}: shape is one of ${Object.keys(SHAPES).join(', ')}.`);
  const color = piece.color ?? '#8890a0';
  const glow = piece.glow ? new THREE.MeshBasicMaterial({ color, toneMapped: false }) : undefined;
  const mesh = part(parent, shape(piece.size ?? []), color, {
    at: piece.at ?? [0, 0, 0], rotate: (piece.rotate ?? [0, 0, 0]).map(radians),
    material: material ?? glow, outline: piece.glow || piece.shape === 'plane' ? 0 : piece.outline ?? 0.012,
  });
  if (piece.glow) mesh.castShadow = false;
  return mesh;
}

export function buildProp(asset, name) {
  const parts = asset?.parts;
  if (!Array.isArray(parts) || !parts.length || parts.length > 200) {
    throw new SceneError(`Prop ${name} needs from 1 to 200 parts.`);
  }
  const group = new THREE.Group();
  parts.forEach((piece, i) => shapeMesh(group, piece, `Prop ${name}, part ${i + 1}`));
  return group;
}

export async function loadSprite(asset, name) {
  const svg = asset?.svg;
  if (typeof svg !== 'string' || !svg.includes('<svg') || svg.length > 200_000) {
    throw new SceneError(`Sprite ${name} needs "svg": a complete <svg> under 200 KB.`);
  }
  const sized = /<svg[^>]*\swidth=/.test(svg) ? svg : svg.replace('<svg', '<svg width="512" height="512"');
  const image = new Image();
  image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(sized)}`;
  try {
    await image.decode();
  } catch {
    throw new SceneError(`Sprite ${name}: the SVG could not be drawn. Check it is well formed and has a viewBox.`);
  }
  const canvas = new OffscreenCanvas(512, Math.round(512 * (image.height / image.width || 1)));
  canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  return { image: canvas, texture, ratio: canvas.height / canvas.width };
}
