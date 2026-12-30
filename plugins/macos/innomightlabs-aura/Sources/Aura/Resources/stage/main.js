// The page Aura opens to look at or film a scene. The browser host calls `window.auraStage`.

import { Stage } from './core/stage.js';
import { preview } from './preview.js';
import { describe as bodyKinds } from './catalog.js';

const url = file => `/${encodeURIComponent(file)}`;
let stage, sheetPlan, encoder, chunks = [], description = null, encodeError = null;

const base64 = bytes => {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
};

async function open() {
  let data = await (await fetch('/scene.json')).json();
  if (data.catalog) return { catalog: bodyKinds() };
  if (data.preview) {
    sheetPlan = preview(data.preview.kind, data.preview.asset, data);
    data = sheetPlan.data;
  }
  stage = await Stage.build(data, { width: data.width ?? 1280, height: data.height ?? 720, url });
  return { report: stage.report() };
}

/** Moments side by side, as one JPEG. */
async function sheet({ times }) {
  const cells = sheetPlan ? sheetPlan.cells(stage) : times.map(time => ({ time, label: `${time.toFixed(2)} s` }));
  const columns = sheetPlan?.columns ?? Math.min(cells.length, cells.length > 4 ? 3 : 2);
  const [width, height] = sheetPlan?.cell ?? [640, 360];
  const sheetCanvas = new OffscreenCanvas(columns * width, Math.ceil(cells.length / columns) * height);
  const draw = sheetCanvas.getContext('2d');
  stage.resize(width, height);
  cells.forEach((cell, i) => {
    const x = (i % columns) * width, y = Math.floor(i / columns) * height;
    stage.draw(cell.time ?? 0, cell);
    draw.drawImage(stage.canvas, x, y);
    if (cell.label) {
      draw.fillStyle = '#000000aa';
      draw.fillRect(x, y, 92, 30);
      draw.fillStyle = '#ffffff';
      draw.font = '18px -apple-system, sans-serif';
      draw.fillText(cell.label, x + 10, y + 21);
    }
  });
  const blob = await sheetCanvas.convertToBlob({ type: 'image/jpeg', quality: 0.82 });
  return base64(new Uint8Array(await blob.arrayBuffer()));
}

async function startEncoder({ width, height, bitrate }) {
  stage.resize(width, height);
  const config = {
    codec: 'avc1.640034', width, height, bitrate, framerate: stage.fps,
    // Frames come out in the order they go in, so they need no reordering afterwards.
    latencyMode: 'realtime', avc: { format: 'avc' }, hardwareAcceleration: 'prefer-hardware',
  };
  if (!(await VideoEncoder.isConfigSupported(config)).supported) throw new Error('This browser cannot encode the video.');
  encoder = new VideoEncoder({
    output(chunk, metadata) {
      const bytes = new Uint8Array(chunk.byteLength);
      chunk.copyTo(bytes);
      chunks.push({ bytes, key: chunk.type === 'key' });
      const found = metadata?.decoderConfig?.description;
      if (found) description = new Uint8Array(found.buffer ?? found, found.byteOffset ?? 0, found.byteLength);
    },
    error(error) { encodeError = error.message; },
  });
  encoder.configure(config);
}

/** Frames `from` to `from + count`, encoded: each as [u32 length][u8 key][H.264 data]. */
async function encode({ from, count, width, height, bitrate = 26_000_000 }) {
  if (from === 0) await startEncoder({ width, height, bitrate });
  for (let i = from; i < from + count; i++) {
    stage.draw(i / stage.fps);
    const frame = new VideoFrame(stage.canvas, { timestamp: Math.round((i * 1e6) / stage.fps), duration: Math.round(1e6 / stage.fps) });
    encoder.encode(frame, { keyFrame: i % (stage.fps * 2) === 0 });
    frame.close();
    while (encoder.encodeQueueSize > 4) await new Promise(resolve => setTimeout(resolve, 1));
  }
  await encoder.flush();
  if (encodeError) throw new Error(encodeError);
  const size = chunks.reduce((sum, c) => sum + 5 + c.bytes.length, 0);
  const packed = new Uint8Array(size), view = new DataView(packed.buffer);
  let at = 0;
  for (const { bytes, key } of chunks) {
    view.setUint32(at, bytes.length);
    view.setUint8(at + 4, key ? 1 : 0);
    packed.set(bytes, at + 5);
    at += 5 + bytes.length;
  }
  chunks = [];
  // A small picture of the last frame, for whoever is watching.
  const small = new OffscreenCanvas(960, 540);
  small.getContext('2d').drawImage(stage.canvas, 0, 0, 960, 540);
  const still = await small.convertToBlob({ type: 'image/jpeg', quality: 0.6 });
  return {
    data: base64(packed),
    description: description && base64(description),
    preview: base64(new Uint8Array(await still.arrayBuffer())),
  };
}

// Problems come back as answers: they are for the agent to read and fix.
const answer = work => async options => {
  try {
    return await work(options ?? {});
  } catch (error) {
    return { problem: String(error?.message ?? error).slice(0, 600) };
  }
};

window.auraStage = { open: answer(open), sheet: answer(async o => ({ jpeg: await sheet(o) })), encode: answer(encode) };
