// Bends a two-bone limb (arm or leg) so its end lands on a point, the joint leaning toward a pole.
// Works on any skeleton whose rest rotations are the identity, as VRM's normalised bones are.

import * as THREE from 'three';

const a = new THREE.Vector3(), b = new THREE.Vector3(), c = new THREE.Vector3();
const towards = new THREE.Vector3(), bend = new THREE.Vector3(), elbow = new THREE.Vector3();
const have = new THREE.Vector3(), want = new THREE.Vector3();
const turn = new THREE.Quaternion(), parent = new THREE.Quaternion();

/** Turns `bone` in the world so that the direction `from` comes to point along `to`. */
function aim(bone, from, to) {
  turn.setFromUnitVectors(from.normalize(), to.normalize());
  bone.parent.getWorldQuaternion(parent);
  const local = parent.clone().invert().multiply(turn).multiply(parent);
  bone.quaternion.premultiply(local);
  bone.updateWorldMatrix(false, true);
}

/** @returns how far short of the target the limb fell, in metres. */
export function reach(upper, lower, end, target, pole) {
  upper.updateWorldMatrix(true, true);
  a.setFromMatrixPosition(upper.matrixWorld);
  b.setFromMatrixPosition(lower.matrixWorld);
  c.setFromMatrixPosition(end.matrixWorld);
  const first = a.distanceTo(b), second = b.distanceTo(c);
  towards.subVectors(target, a);
  const distance = towards.length();
  const length = THREE.MathUtils.clamp(distance, Math.abs(first - second) + 1e-4, first + second - 1e-4);
  towards.normalize();
  bend.copy(pole).addScaledVector(towards, -pole.dot(towards));
  if (bend.lengthSq() < 1e-8) bend.set(0, 0, 1).addScaledVector(towards, -towards.z);
  bend.normalize();
  const cos = THREE.MathUtils.clamp((first * first + length * length - second * second) / (2 * first * length), -1, 1);
  elbow.copy(a).addScaledVector(towards, first * cos).addScaledVector(bend, first * Math.sqrt(1 - cos * cos));
  aim(upper, have.subVectors(b, a), want.subVectors(elbow, a));
  b.setFromMatrixPosition(lower.matrixWorld);
  c.setFromMatrixPosition(end.matrixWorld);
  aim(lower, have.subVectors(c, b), want.copy(a).addScaledVector(towards, length).sub(b));
  return Math.max(0, distance - (first + second));
}
