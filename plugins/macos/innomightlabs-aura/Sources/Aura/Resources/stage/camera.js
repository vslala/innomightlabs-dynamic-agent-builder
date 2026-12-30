// Camera shots. Each gets where the characters are and how far into the shot it is, and answers
// with where to stand and what to look at. A new move is one entry here.

import * as THREE from 'three';
import { SceneError } from './core/timeline.js';

const smooth = u => u * u * (3 - 2 * u);
const lerp = THREE.MathUtils.lerp;

// The point between the subjects, how far apart they are, and the direction that sees them side on.
function framing(view) {
  const centres = view.subjects.map(name => view.actor(name));
  const middle = centres.reduce((sum, c) => sum.add(c.chest), new THREE.Vector3()).divideScalar(centres.length);
  let spread = 0, side = 0;
  if (centres.length > 1) {
    const across = centres[1].chest.clone().sub(centres[0].chest);
    spread = Math.hypot(across.x, across.z);
    // Perpendicular to the line between them, on the side nearer the front of the set.
    side = Math.atan2(across.x, across.z) + Math.PI / 2;
    if (Math.cos(side) < 0) side += Math.PI;
  }
  return { middle, spread, side, height: Math.max(...centres.map(c => c.height)) };
}

const around = (centre, degreesRadians, distance, up) =>
  new THREE.Vector3(centre.x + Math.sin(degreesRadians) * distance, up, centre.z + Math.cos(degreesRadians) * distance);

const fit = (size, fov) => size / 2 / Math.tan(THREE.MathUtils.degToRad(fov / 2));

export const shots = {
  wide: {
    help: 'Everyone, head to foot, seen side on. distance and height in metres, azimuth in degrees.',
    at(view, shot) {
      const f = framing(view), fov = shot.fov ?? 32;
      const distance = shot.distance ?? Math.max(fit(f.height * 1.5, fov), fit(f.spread + 1.6, fov * 1.7));
      const look = f.middle.clone().setY(f.height * 0.52);
      return { position: around(look, f.side + view.azimuth, distance, shot.height ?? f.height * 0.75), target: look, fov };
    },
  },
  medium: {
    help: 'Waist up, of one character ("of") or both.',
    at(view, shot) {
      const f = framing(view), fov = shot.fov ?? 30;
      const one = shot.of ? view.actor(shot.of) : null;
      const look = (one ? one.chest : f.middle).clone();
      const facing = one ? one.yaw + THREE.MathUtils.degToRad(35) : f.side;
      // Tall enough for one; for two, also wide enough for both on a 16:9 picture.
      const distance = shot.distance ?? fit(Math.max(f.height * 0.75, one ? 0 : (f.spread + 0.9) * 9 / 16), fov);
      return { position: around(look, facing + view.azimuth, distance, shot.height ?? look.y + 0.1), target: look, fov };
    },
  },
  close: {
    help: 'The face of "of", pushing in slowly.',
    at(view, shot) {
      const one = view.actor(shot.of ?? view.subjects[0]), fov = shot.fov ?? 24;
      const distance = (shot.distance ?? fit(one.height * 0.34, fov)) * lerp(1.12, 0.96, smooth(view.progress));
      const facing = one.yaw + THREE.MathUtils.degToRad(shot.angle ?? 22);
      return { position: around(one.head, facing + view.azimuth, distance, one.head.y), target: one.head, fov };
    },
  },
  orbit: {
    help: 'Circles "of" (or both) by "degrees" over "over" video seconds. During slow motion this is the frozen-time sweep.',
    at(view, shot) {
      const f = framing(view), fov = shot.fov ?? 34;
      const one = shot.of ? view.actor(shot.of) : null;
      const look = (one ? one.chest : f.middle).clone();
      const distance = shot.distance ?? fit(f.height * 1.25 + f.spread * 0.4, fov);
      const angle = f.side + view.azimuth + THREE.MathUtils.degToRad((shot.degrees ?? 120) * smooth(view.progress));
      return { position: around(look, angle, distance, shot.height ?? look.y + 0.15), target: look, fov };
    },
  },
  low: {
    help: 'From near the floor, looking up at "of".',
    at(view, shot) {
      const one = view.actor(shot.of ?? view.subjects[0]), fov = shot.fov ?? 42;
      const look = one.chest.clone().lerp(one.head, 0.4);
      const facing = one.yaw + THREE.MathUtils.degToRad(shot.angle ?? 30);
      const distance = shot.distance ?? one.height * 1.35;
      return { position: around(look, facing + view.azimuth, distance, shot.height ?? 0.22), target: look, fov };
    },
  },
  shoulder: {
    help: 'Behind "of", looking at "toward".',
    at(view, shot) {
      const one = view.actor(shot.of ?? view.subjects[0]), other = view.actor(shot.toward ?? view.subjects[1] ?? view.subjects[0]);
      const away = one.head.clone().sub(other.head).setY(0).normalize();
      const right = new THREE.Vector3(away.z, 0, -away.x);
      const position = one.head.clone().addScaledVector(away, shot.distance ?? 1.5).addScaledVector(right, 0.7);
      position.y += 0.18;
      return { position, target: other.chest.clone().lerp(other.head, 0.5), fov: shot.fov ?? 34 };
    },
  },
  fixed: {
    help: 'Stands at "from" [x,y,z] looking at "look" [x,y,z]; with "to" it glides there over the shot.',
    at(view, shot) {
      const position = new THREE.Vector3(...(shot.from ?? [0, 1.5, 5]));
      if (shot.to) position.lerp(new THREE.Vector3(...shot.to), smooth(view.progress));
      return { position, target: new THREE.Vector3(...(shot.look ?? [0, 1, 0])), fov: shot.fov ?? 34 };
    },
  },
};

export const describe = {
  shot: Object.fromEntries(Object.entries(shots).map(([name, s]) => [name, s.help])),
  fields: { at: 'story time or beat', of: 'actor', over: 'video seconds a move takes (default: until the next shot)',
    blend: 'video seconds to glide from the shot before; 0 cuts', azimuth: 'degrees to turn round the subject', roll: 'degrees of tilt',
    drift: 'slow push in, 0 to 0.3' },
};

/** The shot in force at `video` seconds. `shotList` carries each shot's video start and end. */
export function frameCamera(camera, shotList, video, actorAt, subjects) {
  let index = shotList.findIndex(s => video < s.videoEnd);
  if (index < 0) index = shotList.length - 1;
  const pose = i => {
    const shot = shotList[i];
    const elapsed = Math.max(0, video - shot.videoStart);
    const view = {
      actor: name => {
        const found = actorAt(name);
        if (!found) throw new SceneError(`A shot names ${name}, who is not in the cast.`);
        return found;
      },
      subjects: shot.subjects ?? (shot.of && shot.shot === 'wide' ? [shot.of] : subjects),
      progress: Math.min(1, elapsed / Math.max(0.01, shot.over ?? shot.videoEnd - shot.videoStart)),
      azimuth: THREE.MathUtils.degToRad(shot.azimuth ?? 0),
    };
    const result = shots[shot.shot].at(view, shot);
    if (shot.drift) result.position.lerp(result.target, shot.drift * view.progress);
    return { ...result, roll: shot.roll ?? 0 };
  };
  const shot = shotList[index];
  const current = pose(index);
  const blend = shot.blend ?? 0;
  if (index > 0 && blend > 0 && video < shot.videoStart + blend) {
    const previous = pose(index - 1), u = smooth((video - shot.videoStart) / blend);
    current.position.lerpVectors(previous.position, current.position, u);
    current.target.lerpVectors(previous.target, current.target, u);
    current.fov = lerp(previous.fov, current.fov, u);
    current.roll = lerp(previous.roll, current.roll, u);
  }
  // Never under the floor.
  current.position.y = Math.max(0.12, current.position.y);
  camera.position.copy(current.position);
  camera.fov = current.fov;
  camera.updateProjectionMatrix();
  camera.lookAt(current.target);
  camera.rotateZ(THREE.MathUtils.degToRad(current.roll));
  return { ...current, keep: [shot.of, shot.toward, ...(shot.subjects ?? [])] };
}
