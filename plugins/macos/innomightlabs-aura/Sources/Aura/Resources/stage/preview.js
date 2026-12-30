// What an agent looks at to judge its work: a character from all sides with its expressions, a
// motion frame by frame on a plain figure, or a set from two angles.

export const MANNEQUIN = {
  type: 'aura-toon', height: 1.7, hair: { style: 'none' }, skin: '#c9ccd6', eyes: { color: '#555a6e' },
  top: { style: 'tee', color: '#8d93a8' }, bottom: { color: '#5b6078' }, shoes: { color: '#3b3f52' },
};

const studio = { sky: ['#2b3150', '#59628a'], ground: { color: '#3c4263', lines: '#4c537a' } };

const orbit = (distance, height, look, degrees, fov = 30) => camera => {
  const angle = degrees * Math.PI / 180;
  camera.position.set(Math.sin(angle) * distance, height, Math.cos(angle) * distance);
  camera.fov = fov;
  camera.updateProjectionMatrix();
  camera.lookAt(0, look, 0);
};

/** @returns the script to build, the cells to draw and how they are laid out. */
export function preview(kind, asset, data) {
  if (kind === 'character') {
    const height = (asset.body ?? asset).height ?? 1.68;
    const full = degrees => orbit(height * 2.2, height * 0.62, height * 0.52, degrees);
    const face = degrees => orbit(height * 0.86, height * 0.9, height * 0.885, degrees, 26);
    return {
      data: { ...data, script: { duration: 1, cast: { it: { character: asset, facing: 0 } }, set: studio } },
      cells: () => [
        { view: full(0) }, { view: full(40) }, { view: full(90) }, { view: full(180) },
        { view: face(0) }, { view: face(0), face: { angry: 1, mouth: 0.5 } },
        { view: face(20), face: { happy: 1 } }, { view: face(0), face: { surprised: 1, mouth: 0.6 } },
      ],
      columns: 4, cell: [480, 640],
    };
  }
  if (kind === 'motion') {
    const length = asset.duration + 0.25;
    // A target stands in reach for motions that aim at one.
    const aims = JSON.stringify(asset).includes('"@');
    // Far enough away for a motion that travels towards them.
    const travel = Math.max(0, ...(asset.keys ?? []).map(key => key.move?.[2] ?? 0)) * MANNEQUIN.height;
    const cast = { figure: { character: MANNEQUIN, facing: aims ? 'target' : 0 } };
    if (aims) cast.target = { character: { ...MANNEQUIN, skin: '#e0a9a0' }, at: [0, 0, 0.82 + travel], facing: 'figure' };
    return {
      data: { ...data, script: { duration: length, cast, set: studio, actions: [{ who: 'figure', do: asset, at: 0 }] } },
      cells: stage => Array.from({ length: 8 }, (_, i) => {
        const time = (i / 7) * asset.duration;
        return {
          time: stage.warp.video(time),
          view: camera => {
            const at = stage.position(stage.actors.get('figure'), time);
            orbit(4.2, 1.15, 0.85, aims ? 90 : 65)(camera);
            camera.position.add(at);
          },
          label: `${time.toFixed(2)} s`,
        };
      }),
      columns: 4, cell: [480, 480],
    };
  }
  if (kind === 'set') {
    const view = degrees => orbit(7, 2.1, 1.1, degrees, 40);
    return {
      data: { ...data, script: { duration: 1, cast: { it: { character: MANNEQUIN, facing: 0 } }, set: asset } },
      cells: () => [{ view: view(0) }, { view: view(55) }, { view: view(-55) }, { view: view(180) }],
      columns: 2, cell: [800, 450],
    };
  }
  if (kind === 'prop') {
    // Beside a figure, for scale.
    const set = { ...studio, things: [{ prop: 'it', at: [0.6, 0, 0] }] };
    const view = degrees => orbit(3.6, 1.5, 0.9, degrees, 34);
    return {
      data: { ...data, props: { ...data.props, it: asset }, script: { duration: 1, cast: { figure: { character: MANNEQUIN, at: [-0.6, 0, 0], facing: 0 } }, set } },
      cells: () => [{ view: view(0) }, { view: view(45) }, { view: view(90) }, { view: view(180) }],
      columns: 4, cell: [480, 480],
    };
  }
  if (kind === 'sprite') {
    const set = { ...studio, things: [{ sprite: 'it', at: [0, 1, 0], size: [1.6] }] };
    return {
      data: { ...data, sprites: { ...data.sprites, it: asset }, script: { duration: 1, cast: { figure: { character: MANNEQUIN, at: [-1.6, 0, 0], facing: 0 } }, set } },
      cells: () => [{ view: orbit(4, 1.2, 1, 0, 34) }],
      columns: 1, cell: [800, 600],
    };
  }
  if (kind === 'combo') {
    const roles = asset.roles ?? ['a', 'b'];
    const cast = Object.fromEntries(roles.map((role, i) =>
      [role, { character: { ...MANNEQUIN, skin: i ? '#e0a9a0' : MANNEQUIN.skin }, at: [i ? 0.6 : -0.6, 0, 0] }]));
    const length = Math.max(2, ...(asset.actions ?? []).map(a => (a.at ?? 0) + 1.5));
    return {
      data: { ...data, script: { duration: Math.min(30, length), cast, set: studio, slowmo: false,
        actions: [{ combo: 'it', at: 0, roles: Object.fromEntries(roles.map(r => [r, r])) }] }, combos: { ...data.combos, it: asset } },
      cells: stage => Array.from({ length: 8 }, (_, i) => {
        const time = ((i + 0.5) / 8) * stage.warp.duration;
        return { time, label: `${time.toFixed(2)} s` };
      }),
      columns: 4, cell: [480, 270],
    };
  }
  throw new Error(`There is no preview for a ${kind}.`);
}
