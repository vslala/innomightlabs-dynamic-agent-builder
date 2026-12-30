// A body from a VRM file the person added, for example one made in VRoid Studio.

import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { VRMLoaderPlugin, VRMUtils } from '../vendor/three-vrm.module.min.js';

export const describe = { recipe: { type: 'vrm', file: 'the .vrm file saved with the character', height: 'metres (optional)' } };

const EXPRESSIONS = { happy: 'happy', angry: 'angry', sad: 'sad', surprised: 'surprised', blink: 'blink', mouth: 'aa' };

export async function vrmBody(recipe, { url }) {
  const loader = new GLTFLoader();
  loader.register(parser => new VRMLoaderPlugin(parser));
  const gltf = await loader.loadAsync(url(recipe.file));
  const vrm = gltf.userData.vrm;
  if (!vrm) throw new Error(`${recipe.file} is not a VRM character.`);
  VRMUtils.rotateVRM0(vrm);
  const object = new THREE.Group();
  object.add(vrm.scene);
  vrm.scene.traverse(node => { node.frustumCulled = false; });
  object.updateMatrixWorld(true);
  const head = vrm.humanoid.getNormalizedBoneNode('head').getWorldPosition(new THREE.Vector3());
  // The head bone sits at the neck's top, about 85% of the way up.
  const natural = head.y / 0.85;
  const height = recipe.height ?? natural;
  vrm.scene.scale.setScalar(height / natural);
  const bones = {};
  for (const name of Object.keys(vrm.humanoid.humanBones)) bones[name] = vrm.humanoid.getNormalizedBoneNode(name);
  bones.chest ??= bones.upperChest ?? bones.spine;
  bones.neck ??= bones.head;
  const rest = bones.hips.position.clone();
  let clock = null;

  return {
    object,
    height,
    bone: name => bones[name],
    face(weights) {
      for (const [ours, theirs] of Object.entries(EXPRESSIONS)) vrm.expressionManager?.setValue(theirs, weights[ours] ?? 0);
    },
    reset() {
      vrm.humanoid.resetNormalizedPose();
      bones.hips.position.copy(rest);
    },
    settle(_drift, time) {
      // Hair and skirt springs carry state: a jump in time starts them afresh.
      const step = clock === null || time < clock || time - clock > 0.25 ? null : time - clock;
      clock = time;
      if (step === null) {
        vrm.humanoid.update();
        vrm.springBoneManager?.reset();
      }
      vrm.update(step ?? 0);
    },
  };
}
