// An anime face painted on a canvas, repainted only when the expression changes.

import * as THREE from 'three';
import { INK } from './materials.js';

const SIZE = 512;
export const EYE_SHAPES = {
  round: { width: 58, height: 72, tilt: 0 },
  sharp: { width: 66, height: 54, tilt: 0.16 },
  narrow: { width: 68, height: 36, tilt: 0.08 },
};

export function paintedFace({ eyes = {}, brows }) {
  const canvas = new OffscreenCanvas(SIZE, SIZE), draw = canvas.getContext('2d');
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.anisotropy = 8;
  const shape = EYE_SHAPES[eyes.shape] ?? EYE_SHAPES.round;
  const iris = eyes.color ?? '#3d7fb8';
  let shown = '';

  function eye(x, side, weights) {
    const y = 262, open = Math.max(0, 1 - weights.blink - weights.happy * 0.25) * (1 + weights.surprised * 0.18);
    const w = shape.width, h = shape.height * open;
    draw.save();
    draw.translate(x, y);
    draw.rotate(side * (shape.tilt + weights.angry * 0.14 - weights.sad * 0.1));
    draw.lineCap = 'round';
    draw.strokeStyle = INK;
    if (h < 7) {
      draw.lineWidth = 10;
      draw.beginPath();
      draw.moveTo(-w, 4);
      draw.quadraticCurveTo(0, weights.happy > 0.4 ? -22 : 18, w, 4);
      draw.stroke();
      draw.restore();
      return;
    }
    draw.beginPath();
    draw.ellipse(0, 0, w, h, 0, 0, Math.PI * 2);
    draw.fillStyle = '#ffffff';
    draw.fill();
    draw.clip();
    const small = 1 - weights.surprised * 0.3;
    const glow = draw.createLinearGradient(0, -h, 0, h);
    glow.addColorStop(0, INK);
    glow.addColorStop(0.55, iris);
    glow.addColorStop(1, '#f4fbff');
    draw.fillStyle = glow;
    draw.beginPath();
    draw.ellipse(-side * 6, 6, w * 0.6 * small, shape.height * 0.92 * small, 0, 0, Math.PI * 2);
    draw.fill();
    draw.fillStyle = INK;
    draw.beginPath();
    draw.ellipse(-side * 6, 8, w * 0.24 * small, shape.height * 0.4 * small, 0, 0, Math.PI * 2);
    draw.fill();
    draw.fillStyle = '#ffffff';
    draw.beginPath();
    draw.arc(-side * 6 - 18, -shape.height * 0.34, 13, 0, Math.PI * 2);
    draw.arc(-side * 6 + 16, shape.height * 0.36, 6, 0, Math.PI * 2);
    draw.fill();
    draw.restore();
    draw.save();
    draw.translate(x, y);
    draw.rotate(side * (shape.tilt + weights.angry * 0.14 - weights.sad * 0.1));
    draw.strokeStyle = INK;
    draw.lineCap = 'round';
    draw.lineWidth = 15;
    draw.beginPath();
    draw.ellipse(0, 0, w + 2, h + 2, 0, Math.PI * 1.06, Math.PI * 1.94);
    draw.stroke();
    draw.lineWidth = 9;
    draw.beginPath();
    draw.moveTo(side * w * 0.92, -h * 0.42);
    draw.lineTo(side * (w + 18), -h * 0.62);
    draw.stroke();
    draw.restore();
  }

  function paint(weights) {
    draw.clearRect(0, 0, SIZE, SIZE);
    // Side -1 is the eye on the left of the picture.
    for (const side of [-1, 1]) {
      const x = 256 + side * 104;
      eye(x, side, weights);
      const inner = weights.angry * 26 - weights.sad * 22, raise = weights.surprised * 24;
      draw.strokeStyle = brows ?? INK;
      draw.lineCap = 'round';
      draw.lineWidth = 12;
      draw.beginPath();
      draw.moveTo(x - side * 46, 160 + inner - raise);
      draw.quadraticCurveTo(x, 146 - raise, x + side * 50, 164 - inner * 0.5 - raise);
      draw.stroke();
    }
    draw.strokeStyle = INK;
    draw.lineWidth = 6;
    draw.beginPath();
    draw.moveTo(262, 338);
    draw.lineTo(254, 350);
    draw.stroke();

    const open = Math.max(weights.mouth, weights.surprised * 0.7);
    const smile = weights.happy - weights.sad - weights.angry * 0.5;
    draw.lineWidth = 8;
    if (open > 0.08) {
      draw.beginPath();
      draw.moveTo(222 - smile * 8, 404 - smile * 12);
      draw.quadraticCurveTo(256, 396 - weights.angry * 10, 290 + smile * 8, 404 - smile * 12);
      draw.quadraticCurveTo(256, 412 + open * 74, 222 - smile * 8, 404 - smile * 12);
      draw.closePath();
      draw.fillStyle = '#5c1f2a';
      draw.fill();
      draw.stroke();
      if (weights.angry > 0.4) {
        draw.fillStyle = '#ffffff';
        draw.fillRect(234, 401, 44, 8);
      }
    } else {
      draw.beginPath();
      draw.moveTo(226, 406 - smile * 10);
      draw.quadraticCurveTo(256, 406 + smile * 26, 286, 406 - smile * 10);
      draw.stroke();
    }
    texture.needsUpdate = true;
  }

  return {
    texture,
    express(face) {
      const weights = Object.fromEntries(['happy', 'angry', 'sad', 'surprised', 'blink', 'mouth']
        .map(name => [name, Math.round(Math.min(1, Math.max(0, face[name] ?? 0)) * 12) / 12]));
      const key = JSON.stringify(weights);
      if (key === shown) return;
      shown = key;
      paint(weights);
    },
  };
}
