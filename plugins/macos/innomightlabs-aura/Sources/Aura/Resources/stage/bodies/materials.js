// The cel-shaded look: a few flat tones and an ink line round every shape.

import * as THREE from 'three';

export const INK = '#141019';
let ramp;

function tones() {
  if (ramp) return ramp;
  ramp = new THREE.DataTexture(new Uint8Array([105, 175, 255, 255]), 4, 1, THREE.RedFormat);
  ramp.minFilter = ramp.magFilter = THREE.NearestFilter;
  ramp.needsUpdate = true;
  return ramp;
}

export function toon(color, options = {}) {
  return new THREE.MeshToonMaterial({ color: new THREE.Color(color), gradientMap: tones(), ...options });
}

const inks = new Map();

// The back faces of the same shape, pushed out along their normals.
function ink(width) {
  if (!inks.has(width)) {
    const material = new THREE.MeshBasicMaterial({ color: INK, side: THREE.BackSide });
    material.onBeforeCompile = shader => {
      shader.vertexShader = shader.vertexShader.replace('#include <begin_vertex>',
        `#include <begin_vertex>\n transformed += normalize(normal) * ${width.toFixed(5)};`);
    };
    material.customProgramCacheKey = () => `ink-${width}`;
    inks.set(width, material);
  }
  return inks.get(width);
}

/** A toon mesh with its outline, added to `parent`. */
export function part(parent, geometry, color, { at, rotate, scale, outline = 0.006, material } = {}) {
  const mesh = new THREE.Mesh(geometry, material ?? toon(color));
  if (at) mesh.position.set(...at);
  if (rotate) mesh.rotation.set(...rotate);
  if (scale) mesh.scale.set(...scale);
  mesh.castShadow = true;
  if (outline) mesh.add(new THREE.Mesh(geometry, ink(outline)));
  parent.add(mesh);
  return mesh;
}

/** A rounded, tapered limb hanging from `parent` along `direction` for `length`. */
export function segment(parent, direction, length, from, to, color, options = {}) {
  const points = [];
  const steps = 6;
  for (let i = 0; i <= steps; i++) {
    const angle = -Math.PI / 2 + (i / steps) * (Math.PI / 2);
    points.push(new THREE.Vector2(Math.cos(angle) * from, Math.sin(angle) * from));
  }
  for (let i = 0; i <= steps; i++) {
    const angle = (i / steps) * (Math.PI / 2);
    points.push(new THREE.Vector2(Math.cos(angle) * to, length + Math.sin(angle) * to));
  }
  const geometry = new THREE.LatheGeometry(points, 16);
  geometry.computeVertexNormals();
  const mesh = part(parent, geometry, color, options);
  mesh.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), new THREE.Vector3(...direction).normalize());
  return mesh;
}
