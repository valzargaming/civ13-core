#!/usr/bin/env node
/**
 * Render a civ13-core gameplay recording evidence bundle (manifest.json + stream.jsonl)
 * into an MP4/WebM video clip or a PNG still via ffmpeg.
 *
 * Usage:
 *   node tools/recording/export_video.mjs <bundle_dir> --out <out.mp4|out.webm>
 *        [--fps 10] [--scale 2] [--tile-px 24] [--still-at <sec> --still-out <out.png>]
 *        [--ffmpeg ffmpeg] [--allow-unverified]
 */
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import path from 'node:path';

const EXPECTED_SCHEMA = 'civ13.core.recording.v1';

/** Hash a string with sha256 or md5. */
function hashText(alg, text) {
  return createHash(alg === 'md5' ? 'md5' : 'sha256').update(text, 'utf8').digest('hex');
}

/** Deterministic RGB colour derived from an integer appearance/turf id. */
function paletteFor(id, isEntity = false) {
  const n = Math.abs(Number(id) || 0);
  if (n === 0) return isEntity ? [210, 210, 220] : [26, 30, 38];
  const r = (n * 73 + (isEntity ? 90 : 30)) % 180 + (isEntity ? 65 : 25);
  const g = (n * 137 + (isEntity ? 70 : 40)) % 180 + (isEntity ? 60 : 25);
  const b = (n * 199 + (isEntity ? 50 : 50)) % 180 + (isEntity ? 60 : 30);
  return [r & 255, g & 255, b & 255];
}

/** Fill a rectangle in an RGBA pixel buffer. */
function fillRect(buf, width, height, x0, y0, w, h, r, g, b, a = 255) {
  const sx = Math.max(0, Math.floor(x0));
  const sy = Math.max(0, Math.floor(y0));
  const ex = Math.min(width, Math.floor(x0 + w));
  const ey = Math.min(height, Math.floor(y0 + h));
  for (let y = sy; y < ey; y++) {
    let off = (y * width + sx) * 4;
    for (let x = sx; x < ex; x++) {
      buf[off] = r;
      buf[off + 1] = g;
      buf[off + 2] = b;
      buf[off + 3] = a;
      off += 4;
    }
  }
}

/** Draw a 1px border rectangle in an RGBA buffer. */
function strokeRect(buf, width, height, x0, y0, w, h, r, g, b) {
  fillRect(buf, width, height, x0, y0, w, 1, r, g, b);
  fillRect(buf, width, height, x0, y0 + h - 1, w, 1, r, g, b);
  fillRect(buf, width, height, x0, y0, 1, h, r, g, b);
  fillRect(buf, width, height, x0 + w - 1, y0, 1, h, r, g, b);
}

/** Load and parse manifest.json + stream.jsonl from bundleDir. */
export async function loadBundle(bundleDir) {
  const manifestPath = path.join(bundleDir, 'manifest.json');
  const manifest = JSON.parse(await readFile(manifestPath, 'utf8'));
  if (manifest.schema !== EXPECTED_SCHEMA) {
    throw new Error(`Unexpected schema: ${manifest.schema}`);
  }
  const streamPath = path.join(bundleDir, manifest.stream_file || 'stream.jsonl');
  const lines = (await readFile(streamPath, 'utf8')).split(/\r?\n/).filter(l => l.trim().length > 0);
  const alg = manifest.hash_algorithm === 'md5' ? 'md5' : 'sha256';
  let prev = manifest.genesis_hash || '';
  const records = [];
  let verified = true;
  for (const line of lines) {
    const rec = JSON.parse(line);
    if (rec.prev_hash !== prev) verified = false;
    prev = rec.hash || '';
    records.push(rec);
  }
  if (prev !== manifest.head_hash) verified = false;
  return { manifest, records, verified, alg };
}

/** Reconstruct flat visual snapshots + associated events from delta stream records. */
export function buildTimeline(records) {
  const cells = new Map();
  const snapshots = [];
  let pendingEvents = [];
  let lastMeta = { center: [1, 1], radius: 7, me: 0, region: [1, 1, 15, 15, 1] };

  for (const rec of records) {
    if (rec.kind === 'event') {
      pendingEvents.push({ seq: rec.seq, world_time: rec.world_time, ...(rec.payload || {}) });
      continue;
    }
    if (rec.kind !== 'frame') continue;
    const p = rec.payload || {};
    if (p.reset) cells.clear();
    if (Array.isArray(p.gone)) {
      for (const k of p.gone) cells.delete(k);
    }
    if (Array.isArray(p.cells)) {
      for (const cell of p.cells) {
        if (Array.isArray(cell) && cell.length >= 4) {
          cells.set(`${cell[0]},${cell[1]}`, cell);
        }
      }
    }
    if (Array.isArray(p.center)) lastMeta.center = p.center;
    if (Number.isFinite(p.radius)) lastMeta.radius = p.radius;
    if (Number.isFinite(p.me)) lastMeta.me = p.me;
    if (Array.isArray(p.region)) lastMeta.region = p.region;

    snapshots.push({
      seq: rec.seq,
      world_time: rec.world_time,
      realtime: rec.realtime,
      center: [...lastMeta.center],
      radius: lastMeta.radius,
      me: lastMeta.me,
      cells: new Map(cells),
      events: pendingEvents,
    });
    pendingEvents = [];
  }
  if (pendingEvents.length && snapshots.length) {
    snapshots[snapshots.length - 1].events.push(...pendingEvents);
  }
  return snapshots;
}

/** Rasterize one timeline snapshot into an RGBA buffer (width x height). */
export function renderSnapshotRgba(snap, { tilePx = 24, hudHeight = 28 } = {}) {
  const radius = Math.max(1, Math.min(9, snap.radius || 7));
  const tiles = radius * 2 + 1;
  const gridW = tiles * tilePx;
  const gridH = tiles * tilePx;
  const width = gridW + (gridW % 2);
  const height = gridH + hudHeight + ((gridH + hudHeight) % 2);
  const buf = Buffer.alloc(width * height * 4);

  // Dark slate background
  fillRect(buf, width, height, 0, 0, width, height, 14, 17, 23, 255);

  const cx = snap.center[0] || 1;
  const cy = snap.center[1] || 1;
  const minX = cx - radius;
  const minY = cy - radius;

  for (const cell of snap.cells.values()) {
    const tx = cell[0];
    const ty = cell[1];
    const turfApp = cell[3];
    const gx = (tx - minX) * tilePx;
    const gy = (tiles - 1 - (ty - minY)) * tilePx;
    if (gx < 0 || gy < 0 || gx >= gridW || gy >= gridH) continue;
    const [tr, tg, tb] = paletteFor(turfApp, false);
    fillRect(buf, width, height, gx, gy, tilePx - 1, tilePx - 1, tr, tg, tb);

    // Movable entities: stride 5 starting at index 4 -> (app, step_x, step_y, tid, flags)
    for (let i = 4; i + 3 < cell.length; i += 5) {
      const app = cell[i];
      const stepX = Number(cell[i + 1]) || 0;
      const stepY = Number(cell[i + 2]) || 0;
      const tid = cell[i + 3];
      const [er, eg, eb] = paletteFor(app, true);
      const pad = Math.max(2, Math.floor(tilePx * 0.18));
      const ox = gx + pad + Math.round((stepX / 32) * tilePx);
      const oy = gy + pad - Math.round((stepY / 32) * tilePx);
      const ew = Math.max(4, tilePx - pad * 2);
      fillRect(buf, width, height, ox, oy, ew, ew, er, eg, eb);
      if (snap.me && tid === snap.me) {
        strokeRect(buf, width, height, gx, gy, tilePx, tilePx, 255, 220, 64);
      }
    }
  }

  // Bottom moderation HUD bar (colour-coded by anomaly/combat/chat activity)
  const hasAnomaly = snap.events.some(e => e.category === 'anomaly');
  const hasCombat = snap.events.some(e => e.category === 'combat');
  const barColor = hasAnomaly ? [165, 32, 32] : (hasCombat ? [170, 95, 24] : [24, 34, 48]);
  fillRect(buf, width, height, 0, gridH, width, height - gridH, barColor[0], barColor[1], barColor[2]);

  // Event indicator blocks along the HUD bar
  let ex = 8;
  for (const ev of snap.events.slice(0, 16)) {
    const col = ev.category === 'anomaly' ? [255, 80, 80]
      : ev.category === 'combat' ? [255, 165, 64]
      : ev.category === 'chat' ? [96, 175, 255]
      : [110, 220, 140];
    fillRect(buf, width, height, ex, gridH + 6, 10, Math.max(6, hudHeight - 12), col[0], col[1], col[2]);
    ex += 14;
  }

  return { buf, width, height };
}

/** Export bundleDir to MP4/WebM video (or single PNG still) using ffmpeg. */
export async function exportBundleVideo(bundleDir, options = {}) {
  const { manifest, records, verified } = await loadBundle(bundleDir);
  if (!verified && !options.allowUnverified) {
    throw new Error('Bundle failed hash-chain verification (pass --allow-unverified to override)');
  }
  const snapshots = buildTimeline(records);
  if (!snapshots.length) {
    throw new Error('Bundle contains no visual frames to export');
  }
  const fps = Math.max(1, Math.min(60, Number(options.fps) || 10));
  const scale = Math.max(1, Math.min(4, Number(options.scale) || 2));
  const tilePx = Math.max(8, Math.min(64, Number(options.tilePx) || 24));
  const ffmpeg = options.ffmpeg || 'ffmpeg';

  const first = renderSnapshotRgba(snapshots[0], { tilePx });
  const outW = first.width * scale;
  const outH = first.height * scale;

  if (options.stillOut) {
    const idx = Math.max(0, Math.min(snapshots.length - 1, Math.round((Number(options.stillAt) || 0) * fps)));
    const frame = renderSnapshotRgba(snapshots[idx], { tilePx });
    await runFfmpegPipe(ffmpeg, [
      '-y', '-hide_banner', '-loglevel', 'error',
      '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${frame.width}x${frame.height}`, '-i', '-',
      '-vf', `scale=${outW}:${outH}:flags=neighbor`,
      '-frames:v', '1', options.stillOut,
    ], [frame.buf]);
    return { kind: 'still', out: options.stillOut, width: outW, height: outH, frames: 1, verified };
  }

  const outPath = options.out;
  if (!outPath) throw new Error('--out path is required');
  const isWebm = outPath.toLowerCase().endsWith('.webm') || options.format === 'webm';
  const codecArgs = isWebm
    ? ['-c:v', 'libvpx-vp9', '-crf', '30', '-b:v', '0', '-pix_fmt', 'yuv420p']
    : ['-c:v', 'libx264', '-preset', 'fast', '-crf', '18', '-pix_fmt', 'yuv420p'];

  const buffers = snapshots.map(s => renderSnapshotRgba(s, { tilePx }).buf);
  await runFfmpegPipe(ffmpeg, [
    '-y', '-hide_banner', '-loglevel', 'error',
    '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${first.width}x${first.height}`, '-r', String(fps), '-i', '-',
    '-vf', `scale=${outW}:${outH}:flags=neighbor`,
    '-an', ...codecArgs, outPath,
  ], buffers);
  return {
    kind: isWebm ? 'webm' : 'mp4',
    out: outPath,
    width: outW,
    height: outH,
    frames: buffers.length,
    fps,
    verified,
    id: manifest.id,
  };
}

function runFfmpegPipe(ffmpeg, args, buffers) {
  return new Promise((resolve, reject) => {
    const proc = spawn(ffmpeg, args, { stdio: ['pipe', 'ignore', 'pipe'] });
    let stderr = '';
    proc.stderr.on('data', d => { stderr += d.toString(); });
    proc.on('error', reject);
    proc.on('close', code => {
      if (code === 0) resolve();
      else reject(new Error(`ffmpeg exited ${code}: ${stderr.trim()}`));
    });
    for (const buf of buffers) {
      proc.stdin.write(buf);
    }
    proc.stdin.end();
  });
}

function parseCli(argv) {
  const opts = { allowUnverified: false };
  const pos = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--out') opts.out = argv[++i];
    else if (a === '--fps') opts.fps = Number(argv[++i]);
    else if (a === '--scale') opts.scale = Number(argv[++i]);
    else if (a === '--tile-px') opts.tilePx = Number(argv[++i]);
    else if (a === '--format') opts.format = argv[++i];
    else if (a === '--still-at') opts.stillAt = Number(argv[++i]);
    else if (a === '--still-out') opts.stillOut = argv[++i];
    else if (a === '--ffmpeg') opts.ffmpeg = argv[++i];
    else if (a === '--allow-unverified') opts.allowUnverified = true;
    else pos.push(a);
  }
  return { bundleDir: pos[0], opts };
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'))) {
  const { bundleDir, opts } = parseCli(process.argv.slice(2));
  if (!bundleDir) {
    console.error('Usage: node tools/recording/export_video.mjs <bundle_dir> --out <out.mp4|out.webm>');
    process.exit(2);
  }
  exportBundleVideo(bundleDir, opts)
    .then(res => { console.log(JSON.stringify(res, null, 2)); })
    .catch(err => { console.error(err.message); process.exit(1); });
}
