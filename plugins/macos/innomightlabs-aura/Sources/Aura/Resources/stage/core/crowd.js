// Many copies of one character, drawn as cheaply as one: a single body is posed for each member
// in turn, and every mesh's place is copied into an instanced mesh.

import * as THREE from 'three';

const nowhere = new THREE.Matrix4().makeScale(0, 0, 0);

export class Crowd {
  constructor(body, count, scene) {
    this.body = body;
    this.parts = [];
    body.object.traverse(node => {
      if (!node.isMesh) return;
      const instances = new THREE.InstancedMesh(node.geometry, node.material, count);
      instances.frustumCulled = false;
      instances.renderOrder = node.renderOrder;
      instances.castShadow = node.castShadow;
      scene.add(instances);
      this.parts.push([node, instances]);
    });
  }

  /** Takes the template body as it is posed now for member `index`. */
  keep(index) {
    this.body.object.updateMatrixWorld(true);
    for (const [node, instances] of this.parts) instances.setMatrixAt(index, node.matrixWorld);
  }

  hide(index) {
    for (const [, instances] of this.parts) instances.setMatrixAt(index, nowhere);
  }

  commit() {
    for (const [, instances] of this.parts) instances.instanceMatrix.needsUpdate = true;
  }
}
