// Effects: what flashes, bursts and shakes. An effect draws from its age alone, so any moment can
// be drawn on its own. A new one is one entry here: `screen` paints over the picture, `world`
// adds to the set, `shake` moves the camera.

import * as THREE from 'three';
import { random } from './core/timeline.js';

const fade = (age, life) => Math.max(0, 1 - age / life);

function burst(draw, { x, y }, size, age, life, colour, seed) {
  const next = random(seed), spikes = 16, grow = 0.4 + 0.6 * Math.min(1, age / 0.06);
  draw.save();
  draw.translate(x, y);
  draw.globalAlpha = fade(age, life) ** 0.6;
  draw.beginPath();
  for (let i = 0; i < spikes * 2; i++) {
    const angle = (i / (spikes * 2)) * Math.PI * 2;
    const radius = size * grow * (i % 2 ? 0.28 : 0.65 + next() * 0.7);
    draw[i ? 'lineTo' : 'moveTo'](Math.cos(angle) * radius, Math.sin(angle) * radius);
  }
  draw.closePath();
  draw.fillStyle = colour;
  draw.fill();
  draw.scale(0.52, 0.52);
  draw.fillStyle = '#ffffff';
  draw.fill();
  draw.restore();
}

function speedLines(draw, { x, y }, width, height, strength, time, colour) {
  // New lines twelve times a second, as drawn animation does.
  const next = random(Math.floor(time * 12) + 11);
  const reach = Math.hypot(width, height);
  draw.save();
  draw.globalAlpha = strength * 0.7;
  draw.fillStyle = colour;
  for (let i = 0; i < 70; i++) {
    const angle = next() * Math.PI * 2, inner = reach * (0.24 + next() * 0.2), thick = 0.004 + next() * 0.012;
    draw.beginPath();
    draw.moveTo(x + Math.cos(angle) * inner, y + Math.sin(angle) * inner);
    draw.lineTo(x + Math.cos(angle - thick) * reach, y + Math.sin(angle - thick) * reach);
    draw.lineTo(x + Math.cos(angle + thick) * reach, y + Math.sin(angle + thick) * reach);
    draw.fill();
  }
  draw.restore();
}

export const effects = {
  flash: {
    help: 'A white (or "color") flash.', life: 0.16,
    screen({ draw, width, height, effect, age, life }) {
      draw.globalAlpha = fade(age, life) * (effect.strength ?? 0.75);
      draw.fillStyle = effect.color ?? '#ffffff';
      draw.fillRect(0, 0, width, height);
      draw.globalAlpha = 1;
    },
  },
  impact: {
    help: 'A drawn star burst at "where" with speed lines. For a hit.', life: 0.28,
    screen({ draw, width, height, effect, age, life, point, index }) {
      speedLines(draw, point, width, height, fade(age, life), age, effect.lines ?? '#ffffff');
      burst(draw, point, height * 0.11 * (effect.size ?? 1), age, life, effect.color ?? '#ffd45a', index + 1);
    },
  },
  speedlines: {
    help: 'Lines rushing in around "where" (or the middle) for "for" seconds.', life: 0.8,
    screen({ draw, width, height, effect, age, life, point }) {
      const strength = Math.min(1, age / 0.1, (life - age) / 0.15);
      speedLines(draw, point ?? { x: width / 2, y: height / 2 }, width, height, strength, age, effect.color ?? '#ffffff');
    },
  },
  shake: {
    help: 'Jolts the camera; "strength" 0 to 3.', life: 0.4,
    shake({ effect, age, life }) {
      const amount = 0.035 * (effect.strength ?? 1) * fade(age, life) ** 2;
      return new THREE.Vector3(Math.sin(age * 93), Math.sin(age * 71 + 1.3), Math.sin(age * 57 + 2.1)).multiplyScalar(amount);
    },
  },
  shockwave: {
    help: 'A ring spreading from "where".', life: 0.6,
    world({ group, effect, age, life, origin, camera }) {
      const radius = 0.1 + (1 - fade(age, life) ** 3) * (effect.size ?? 1.3);
      const ring = new THREE.Mesh(new THREE.RingGeometry(radius * 0.86, radius, 64), new THREE.MeshBasicMaterial({
        color: effect.color ?? '#bfe8ff', transparent: true, opacity: fade(age, life), side: THREE.DoubleSide, depthWrite: false,
      }));
      ring.position.copy(origin);
      if (effect.flat) ring.rotation.x = -Math.PI / 2;
      else ring.quaternion.copy(camera.quaternion);
      group.add(ring);
    },
  },
  sparks: {
    help: 'Sparks thrown from "where".', life: 0.8,
    world({ group, effect, age, life, origin, index }) {
      const next = random(index + 101), count = effect.count ?? 34;
      const material = new THREE.MeshBasicMaterial({ color: effect.color ?? '#ffcf5c', transparent: true, opacity: fade(age, life) ** 0.5 });
      const geometry = new THREE.BoxGeometry(0.012, 0.012, 0.09);
      for (let i = 0; i < count; i++) {
        const velocity = new THREE.Vector3(next() - 0.5, next() * 0.8 - 0.2, next() - 0.5).normalize().multiplyScalar(1.6 + next() * 3);
        const spark = new THREE.Mesh(geometry, material);
        spark.position.copy(origin).addScaledVector(velocity, age);
        spark.position.y -= 4 * age * age;
        spark.lookAt(spark.position.clone().add(velocity).setY(spark.position.y + velocity.y - 8 * age));
        group.add(spark);
      }
    },
  },
  trail: {
    help: 'A ribbon following "where" (such as "name.rightFoot") for "for" seconds.', life: 0.6,
    world({ group, effect, age, life, past }) {
      const points = [];
      for (let i = 0; i <= 10; i++) points.push(past(i * 0.022));
      const positions = [], width = effect.size ?? 0.09;
      for (let i = 0; i < points.length - 1; i++) {
        const top = points[i], next = points[i + 1];
        const wide = width * (1 - i / 10), narrow = width * (1 - (i + 1) / 10);
        positions.push(top.x, top.y + wide, top.z, top.x, top.y - wide, top.z, next.x, next.y + narrow, next.z,
          next.x, next.y + narrow, next.z, top.x, top.y - wide, top.z, next.x, next.y - narrow, next.z);
      }
      const geometry = new THREE.BufferGeometry();
      geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
      group.add(new THREE.Mesh(geometry, new THREE.MeshBasicMaterial({
        color: effect.color ?? '#9fe8ff', transparent: true, side: THREE.DoubleSide, depthWrite: false,
        opacity: 0.7 * Math.min(1, (life - age) / 0.15),
      })));
    },
  },
  sprite: {
    help: 'A library sprite popping up at "where" (size in metres, rise in metres).', life: 0.9,
    world({ group, effect, age, life, origin, camera }) {
      const pop = Math.min(1, age / 0.08), size = (effect.size ?? 0.5) * (0.6 + 0.4 * pop);
      const board = new THREE.Mesh(new THREE.PlaneGeometry(size, size * effect.art.ratio), new THREE.MeshBasicMaterial({
        map: effect.art.texture, transparent: true, depthWrite: false, toneMapped: false, opacity: Math.min(1, (life - age) / 0.2),
      }));
      board.userData.keepTexture = true;
      board.position.copy(origin);
      board.position.y += (effect.rise ?? 0.2) * (age / life);
      board.quaternion.copy(camera.quaternion);
      group.add(board);
    },
  },
  letterbox: {
    help: 'Film bars top and bottom for "for" seconds.', life: 3,
    screen({ draw, width, height, age, life }) {
      const bar = height * 0.1 * Math.min(1, age / 0.25, (life - age) / 0.25);
      draw.fillStyle = '#000000';
      draw.fillRect(0, 0, width, bar);
      draw.fillRect(0, height - bar, width, bar);
    },
  },
  title: {
    help: '"text" (and "sub") on screen for "for" seconds. "place": "middle" or "lower".', life: 2.5,
    screen({ draw, width, height, effect, age, life }) {
      const lower = effect.place === 'lower';
      draw.save();
      draw.globalAlpha = Math.max(0, Math.min(1, age / 0.25, (life - age) / 0.3));
      draw.textAlign = 'center';
      draw.lineJoin = 'round';
      draw.strokeStyle = '#141019';
      const line = (text, size, y, colour) => {
        draw.font = `800 ${size}px -apple-system, "Helvetica Neue", sans-serif`;
        draw.lineWidth = size * 0.18;
        draw.strokeText(text, width / 2, y, width * 0.9);
        draw.fillStyle = colour;
        draw.fillText(text, width / 2, y, width * 0.9);
      };
      const y = height * (lower ? 0.82 : 0.47);
      line(String(effect.text ?? ''), height * (lower ? 0.06 : 0.12), y, effect.color ?? '#ffffff');
      if (effect.sub) line(String(effect.sub), height * 0.038, y + height * 0.075, '#ffe0b0');
      draw.restore();
    },
  },
};

export const describe = {
  do: Object.fromEntries(Object.entries(effects).map(([name, e]) => [name, e.help])),
  fields: { at: 'story time or beat', for: 'video seconds', where: '"name.bone", such as kite.head', color: '#rrggbb' },
};
