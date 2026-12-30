// A set is data: sky, ground, light, shapes and drifting particles.

import * as THREE from 'three';
import { toon } from './bodies/materials.js';
import { SHAPES, shapeMesh, buildProp, loadSprite } from './props.js';
import { random, SceneError } from './core/timeline.js';

export const PARTICLES = ['dust', 'rain', 'petals', 'embers'];

export const describe = {
  sky: ['top colour', 'horizon colour'],
  fog: { color: '#rrggbb', near: 'metres', far: 'metres' },
  ground: { color: '#rrggbb', lines: '#rrggbb (optional tile lines)' },
  light: { color: '#rrggbb', intensity: '0 to 6', from: '[x, y, z]' },
  ambient: { color: '#rrggbb', intensity: '0 to 6' },
  rim: { color: '#rrggbb', intensity: 'light from behind that edges the figures' },
  things: [{ shape: Object.keys(SHAPES), at: '[x, y, z] metres', size: 'as for prop parts', color: '#rrggbb',
    glow: 'true for lamps and signs', rotate: '[x, y, z] degrees', repeat: { count: 'n', step: '[x, y, z]' } },
  { prop: 'library prop', at: '[x,y,z]', rotate: '[..]', scale: 1 }, { sprite: 'library sprite', at: '[x,y,z]', size: '[w,h]' }],
  particles: { kind: PARTICLES, count: 'up to 2000', color: '#rrggbb' },
  note: 'Metres, y up, the ground at 0. Characters stand near the middle; keep the nearest 3 m clear.',
};

function sky([top = '#1b2140', horizon = '#e89a6b'] = []) {
  const canvas = new OffscreenCanvas(4, 256), draw = canvas.getContext('2d');
  const fade = draw.createLinearGradient(0, 0, 0, 256);
  fade.addColorStop(0, top);
  fade.addColorStop(0.72, horizon);
  fade.addColorStop(1, horizon);
  draw.fillStyle = fade;
  draw.fillRect(0, 0, 4, 256);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  return texture;
}

/**
 * @param find gives a prop or sprite asset by its reference.
 * @returns `update(time)`, for what moves.
 */
export async function buildSet(scene, set, find) {
  scene.background = sky(set.sky);
  if (set.fog) scene.fog = new THREE.Fog(set.fog.color, set.fog.near ?? 8, set.fog.far ?? 40);
  const light = set.light ?? {};
  const sun = new THREE.DirectionalLight(light.color ?? '#fff2e0', light.intensity ?? 2.4);
  sun.position.set(...(light.from ?? [3, 6, 4])).setLength(20);
  sun.castShadow = true;
  sun.shadow.mapSize.set(4096, 4096);
  Object.assign(sun.shadow.camera, { left: -14, right: 14, top: 14, bottom: -14, near: 1, far: 50 });
  sun.shadow.bias = -0.0004;
  sun.shadow.normalBias = 0.03;
  const rim = new THREE.DirectionalLight(set.rim?.color ?? '#9fc0ff', set.rim?.intensity ?? 1.1);
  rim.position.set(-4, 3, -6);
  scene.add(rim);
  const ambient = set.ambient ?? {};
  scene.add(sun, new THREE.AmbientLight(ambient.color ?? '#8d93c4', ambient.intensity ?? 1.1));

  const ground = set.ground ?? { color: '#3a3f52' };
  const floor = new THREE.Mesh(new THREE.PlaneGeometry(120, 120), toon(ground.color ?? '#3a3f52'));
  floor.rotation.x = -Math.PI / 2;
  floor.receiveShadow = true;
  scene.add(floor);
  if (ground.lines) {
    const grid = new THREE.GridHelper(60, 60, ground.lines, ground.lines);
    grid.position.y = 0.002;
    scene.add(grid);
  }

  const things = set.things ?? [];
  if (things.length > 400) throw new SceneError('A set holds at most 400 things.');
  const billboards = [];
  for (const [i, thing] of things.entries()) {
    const where = `Set thing ${i + 1}`;
    const count = Math.min(60, thing.repeat?.count ?? 1);
    const step = thing.repeat?.step ?? [0, 0, 0];
    const place = n => (thing.at ?? [0, 0, 0]).map((v, axis) => v + step[axis] * n);
    const prop = thing.prop ? buildProp(find('props', thing.prop, where), thing.prop) : null;
    const sprite = thing.sprite ? await loadSprite(find('sprites', thing.sprite, where), thing.sprite) : null;
    for (let n = 0; n < count; n++) {
      if (prop) {
        const copy = prop.clone();
        copy.position.set(...place(n));
        copy.rotation.set(...(thing.rotate ?? [0, 0, 0]).map(THREE.MathUtils.degToRad));
        copy.scale.setScalar(thing.scale ?? 1);
        scene.add(copy);
      } else if (sprite) {
        const [width = 1, height = width * sprite.ratio] = [thing.size].flat().filter(Number.isFinite);
        const board = new THREE.Mesh(new THREE.PlaneGeometry(width, height),
          new THREE.MeshBasicMaterial({ map: sprite.texture, transparent: true, alphaTest: 0.02, side: THREE.DoubleSide, toneMapped: false }));
        board.position.set(...place(n));
        scene.add(board);
        billboards.push(board);
      } else {
        shapeMesh(scene, { ...thing, at: place(n) }, where);
      }
    }
  }
  const turn = camera => billboards.forEach(b => b.rotation.set(0, Math.atan2(camera.position.x - b.position.x, camera.position.z - b.position.z), 0));

  const particles = set.particles;
  if (!particles) return (_time, camera) => turn(camera);
  if (!PARTICLES.includes(particles.kind)) throw new SceneError(`Particles are one of ${PARTICLES.join(', ')}.`);
  const count = Math.min(2000, particles.count ?? 300), next = random(7);
  const seeds = Array.from({ length: count }, () => [next() * 24 - 12, next() * 7, next() * 24 - 12, next()]);
  const rain = particles.kind === 'rain';
  const geometry = rain ? new THREE.BoxGeometry(0.006, 0.22, 0.006)
    : particles.kind === 'petals' ? new THREE.CircleGeometry(0.04, 6) : new THREE.SphereGeometry(0.012, 6, 4);
  const mesh = new THREE.InstancedMesh(geometry, new THREE.MeshBasicMaterial({
    color: particles.color ?? (rain ? '#aac4ff' : '#ffe2b0'), transparent: true, opacity: rain ? 0.5 : 0.8, side: THREE.DoubleSide,
  }), count);
  mesh.frustumCulled = false;
  scene.add(mesh);
  const fall = { dust: 0.06, rain: 7, petals: 0.5, embers: -0.45 }[particles.kind];
  const dummy = new THREE.Object3D();
  return (time, camera) => {
    turn(camera);
    seeds.forEach(([x, y, z, phase], i) => {
      const height = (((y - time * fall * (0.7 + phase * 0.6)) % 7) + 7) % 7;
      const sway = rain ? 0 : Math.sin(time * 0.9 + phase * 9) * 0.25;
      dummy.position.set(x + sway, height, z + (rain ? 0 : Math.cos(time * 0.7 + phase * 7) * 0.25));
      dummy.rotation.set(rain ? 0 : time * 2 * phase, 0, rain ? 0 : time * phase * 3);
      dummy.updateMatrix();
      mesh.setMatrixAt(i, dummy.matrix);
    });
    mesh.instanceMatrix.needsUpdate = true;
  };
}
