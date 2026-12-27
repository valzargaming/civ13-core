/**
 * Turns the icons a frame names into the pictures the page needs: for each icon and state in
 * view, its frames in every direction it has. Whole icon files are never sent.
 */
import { readFile, realpath } from 'node:fs/promises';
import path from 'node:path';
import { crc32, deflateSync } from 'node:zlib';

const DIRS = [1, 2, 4, 8, 5, 6, 9, 10];
const CACHE_BYTES = 256 * 1024 * 1024;

/** The file of a game icon named by a world, or null when the name leaves the allowlisted icon folders. */
export async function iconPath(root, source, iconDirs = ['icons']) {
  if (typeof source !== 'string' || !source || source.includes('\0') || !/\.(dmi|png)$/i.test(source)) return null;
  const norm = source.replaceAll('\\', '/');
  if (norm.startsWith('/') || /^[A-Za-z]:/.test(norm) || norm.split('/').some(part => !part || part === '.' || part === '..')) return null;
  const dirs = Array.isArray(iconDirs) && iconDirs.length ? iconDirs : ['icons'];
  let file;
  try { file = await realpath(path.resolve(root, norm)); } catch { return null; }
  for (const dir of dirs) {
    if (typeof dir !== 'string' || !dir) continue;
    try {
      const base = await realpath(path.join(root, ...dir.replaceAll('\\', '/').split('/').filter(Boolean)));
      if (file.startsWith(base + path.sep)) return file;
    } catch { /* folder absent in this root */ }
  }
  return null;
}

export class IconFiles {
  #cache = new Map(); #bytes = 0;
  /** decodeDmi: byond-devtools' DMI reader. */
  constructor(decodeDmi) { this.decode = decodeDmi; }

  /** One dump icon row decoded, or null when it can't be read. */
  async load(root, row, iconDirs = ['icons']) {
    try {
      if (row?.base64) return this.decode(Buffer.from(row.base64, 'base64'), { plainPng: true });
      const file = await iconPath(root, row?.source, iconDirs);
      if (!file) return null;
      const held = this.#cache.get(file);
      if (held) { this.#cache.delete(file); this.#cache.set(file, held); return held; }
      const icon = this.decode(await readFile(file), { plainPng: true });
      this.#cache.set(file, icon);
      this.#bytes += icon.sheet.width * icon.sheet.height * 4;
      while (this.#bytes > CACHE_BYTES && this.#cache.size > 1) {
        const [old, value] = this.#cache.entries().next().value;
        this.#cache.delete(old);
        this.#bytes -= value.sheet.width * value.sheet.height * 4;
      }
      return icon;
    } catch { return null; }
  }
}

const MOVING_BYTES = 1280 * 1024; // a longer animation is shown as its first frame

/** One run of a state: [[frame, milliseconds]], played back as well for a state that rewinds. */
function run(state) {
  const steps = [];
  const add = f => steps.push([f, Math.max(10, (state.delay?.[f - 1] ?? 1) * 100)]);
  for (let f = 1; f <= (state.frames ?? 1); f++) add(f);
  if (state.rewind) for (let f = state.frames - 1; f >= 2; f--) add(f);
  return steps;
}

/**
 * The pictures of one icon state: {icon, state, width, height, dirs: {dir: [picture number per step]},
 * delays: [milliseconds per step], loop, pictures: [base64 RGBA]}. walk: the same of its movement state, which
 * shows while the thing is on its way from one tile to the next.
 */
export function spriteOf(icon, number, name) {
  // As in the game: a state the icon doesn't have shows its unnamed one, which is all a blended body has.
  const moving = icon.findState(name, { movement: true });
  // Some snakes have only a walk; they stand on its first picture.
  const state = icon.findState(name) ?? moving ?? icon.findState('');
  if (!state) return null;
  return { icon: number, state: name, width: icon.width, height: icon.height, ...picturesOf(icon, state, state === moving), ...(moving && { walk: picturesOf(icon, moving) }) };
}

function picturesOf(icon, state, still = false) {
  const facing = DIRS.filter(dir => icon.frameIndex(state, dir, 1, { display: true }) >= 0);
  let steps = run(state);
  if (still || (state.frames ?? 1) * (state.dirs ?? 1) * icon.width * icon.height * 4 > MOVING_BYTES) steps = steps.slice(0, 1);
  const seen = new Map(), pictures = [], dirs = {};
  for (const dir of facing) {
    dirs[dir] = steps.map(([f]) => {
      const at = icon.frameIndex(state, dir, f, { display: true });
      if (!seen.has(at)) { seen.set(at, pictures.length); pictures.push(Buffer.from(icon.frame(state, dir, f, { display: true })).toString('base64')); }
      return seen.get(at);
    });
  }
  return { dirs, delays: steps.map(([, ms]) => ms), loop: state.loop || 0, pictures };
}

/** The first picture of an icon state as a PNG file, or null. */
export function pngOf(icon, name, dir = 2) {
  const state = icon.findState(name) ?? icon.findState('');
  if (!state) return null;
  const useDir = icon.frameIndex(state, dir, 1, { display: true }) >= 0 ? dir : 2;
  const pixels = Buffer.from(icon.frame(state, useDir, 1, { display: true })), line = icon.width * 4, rows = Buffer.alloc((line + 1) * icon.height);
  for (let y = 0; y < icon.height; y++) pixels.copy(rows, y * (line + 1) + 1, y * line, (y + 1) * line);
  const chunk = (type, data) => {
    const out = Buffer.alloc(data.length + 12);
    out.writeUInt32BE(data.length, 0);
    out.write(type, 4, 'latin1');
    data.copy(out, 8);
    out.writeUInt32BE(crc32(out.subarray(4, data.length + 8)), data.length + 8);
    return out;
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(icon.width, 0);
  head.writeUInt32BE(icon.height, 4);
  head.set([8, 6], 8); // eight bits, red green blue alpha
  return Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), chunk('IHDR', head), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))]);
}
