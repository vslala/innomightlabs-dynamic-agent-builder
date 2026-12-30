// The kinds of body. Each builder takes a recipe and returns
// { object, height, bone(name), face(weights), reset(), settle(drift, time) }.
// A new style of character is a new file and one line here.

import * as toon from './toon.js';
import * as vrm from './vrm.js';

export const bodies = {
  'aura-toon': { build: toon.toonBody, describe: toon.describe },
  vrm: { build: vrm.vrmBody, describe: vrm.describe },
};

export async function buildBody(recipe, files) {
  const kind = bodies[recipe?.type];
  if (!kind) throw new Error(`A body's type is one of ${Object.keys(bodies).join(', ')}.`);
  return kind.build(recipe, files);
}
