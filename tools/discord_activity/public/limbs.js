// Moving limbs as the page draws them (code/modules/agent_control/agent_discord_limbs.dm): somebody dressed is drawn into
// one picture, cut into pieces along the game's masks, and every piece goes where the game sends it. No drawing here.
const SIZE = 32, NORTH = 1, SOUTH = 2, EAST = 4, WEST = 8; // SIZE: of a body, unless its masks are larger
const FILL = 4, WIDE_ROW = 21; // /datum/limb_joints: how far trunk is moved in behind the near arm (or as the row says), and the row under the hands
/** The affine map `inner` then `outer`, each [a, b, c, d, e, f]: x' = ax + by + c, y' = dx + ey + f. */
export const chain = (i, o) => [o[0] * i[0] + o[1] * i[3], o[0] * i[1] + o[1] * i[4], o[0] * i[2] + o[1] * i[5] + o[2],
  o[3] * i[0] + o[4] * i[3], o[3] * i[1] + o[4] * i[4], o[3] * i[2] + o[4] * i[5] + o[5]];
const REST = [1, 0, 0, 0, 1, 0], HIGH = 3; // pixels off the ground from which somebody has a shadow
const EASES = { in: t => t * t, out: t => 1 - (1 - t) * (1 - t), line: t => t, loop: t => t };
const ease = (t, kind) => (EASES[kind] ?? (v => (1 - Math.cos(v * Math.PI)) / 2))(t);
const between = (a, b, t) => t <= 0 ? a : t >= 1 ? b : [
  a[0] + (b[0] - a[0]) * t,
  a[1] + (b[1] - a[1]) * t,
  a[2] + (b[2] - a[2]) * t,
  a[3] + (b[3] - a[3]) * t,
  a[4] + (b[4] - a[4]) * t,
  a[5] + (b[5] - a[5]) * t,
];

/** One piece on its way: through the stretches of a track, or round the keys of a gait. */
class Piece {
  constructor() { this.to([[...REST]], 0, 0, 'line'); }
  /** track: [transform and its share of the time]. ms: how long all of it takes; at: when it began. */
  to(track, at, ms, kind, phase = 0) {
    const from = this.track ? this.at(at) : REST;
    Object.assign(this, { track, start: at, ms, kind, phase, from: ms && kind !== 'loop' ? from : track[0] });
  }
  at(now) {
    const { track, ms, kind } = this, n = track.length;
    if (!n) return REST;
    const gone = Math.max(0, now - this.start);
    if (kind === 'loop') {
      if (ms <= 0 || n === 1) return track[0];
      const key = gone / ms, i = Math.floor(key);
      return between(track[(this.phase + i) % n], track[(this.phase + i + 1) % n], key - i);
    }
    if (ms <= 0 || gone >= ms) return track[n - 1];
    let t = gone / ms, from = this.from;
    if (n === 1) return between(from, track[0], ease(t, kind));
    for (const stretch of track) {
      const share = stretch[6];
      if (share > 0 && t < share) return between(from, stretch, t / share);
      t -= share;
      from = stretch;
    }
    return from;
  }
  moving(now) { return this.kind === 'loop' || (this.ms > 0 && now - this.start < this.ms); }
}

/** Somebody whose limbs move. */
export class Limbs {
  constructor() { Object.assign(this, { moves: new Map(), pieces: [], look: null, masks: null, size: SIZE, fill: FILL, facing: SOUTH, spot: [0, 0, 0] }); }

  /** Takes what the land told of them; tracks: every movement it has sent. */
  apply(row, tracks, now) {
    this.layer = row.layer;
    this.spot = row.spot ?? [0, 0, 0];
    for (const [part, ago, track, time, kind, phase] of row.moves) {
      const seq = tracks[track - 1];
      if (!seq?.length) continue;
      this.#move(part).to(seq, now - ago * 100, time * 100, kind, phase);
    }
    if (typeof row.masks === 'string') this.masks = row.masks || null;
    if (!row.pieces) return;
    this.facing = row.facing;
    this.look = row.look ?? null;
    this.fill = row.fill ?? FILL;
    this.pieces = [...row.pieces].sort((a, b) => a[1] - b[1]);
  }

  #move(part) {
    if (!this.moves.has(part)) this.moves.set(part, new Piece());
    return this.moves.get(part);
  }

  /** Where a piece's own points go, from the bottom left of the body's picture. */
  affine(part, now) {
    // Both turn about the middle of the body's picture.
    const pm = this.moves.get(part)?.at(now) ?? REST, bm = this.moves.get('body')?.at(now) ?? REST;
    const [a, b, c, d, e, f] = chain(pm, bm), m = this.size / 2;
    return [a, b, m + c - (a + b) * m + this.spot[0], d, e, m + f - (d + e) * m + this.spot[1]];
  }

  get high() { return this.spot[2] > HIGH; }
  moving(now) { for (const move of this.moves.values()) if (move.moving(now)) return true; return false; }
}

const blank = size => new Uint8Array(size * size * 4);
/** Lays one colour over the pixel at i. */
function over(to, i, r, g, b, a) {
  if (!a) return;
  const under = to[i + 3] * (255 - a) / 255, all = a + under;
  to[i] = (r * a + to[i] * under) / all;
  to[i + 1] = (g * a + to[i + 1] * under) / all;
  to[i + 2] = (b * a + to[i + 2] * under) / all;
  to[i + 3] = all;
}

/** Draws pictures of an appearance (Scene.tree) that need no turn into one picture of `size`, the lowest layer first. first(sprite, dir) gives the pixels. */
export function flat(draws, first, size = SIZE) {
  const out = blank(size);
  for (const { sprite, dir, affine, matrix, width, height } of [...draws].sort((p, q) => p.layer - q.layer)) {
    const from = sprite && first(sprite, dir);
    if (!from) continue;
    const left = Math.round(affine[2]), low = Math.round(affine[5]);
    const yBase = size - low - height;
    const y0 = Math.max(0, -yBase), y1 = Math.min(height, size - yBase);
    const x0 = Math.max(0, -left), x1 = Math.min(width, size - left);
    for (let y = y0; y < y1; y++) {
      const tyRow = (yBase + y) * size, syRow = y * width;
      for (let x = x0; x < x1; x++) {
        const k = (syRow + x) * 4, a0 = from[k + 3];
        if (!a0) continue;
        let r = from[k], g = from[k + 1], b = from[k + 2], a = a0;
        if (matrix) {
          const nr = r * matrix[0] + g * matrix[4] + b * matrix[8] + a * matrix[12] + 255 * matrix[16];
          const ng = r * matrix[1] + g * matrix[5] + b * matrix[9] + a * matrix[13] + 255 * matrix[17];
          const nb = r * matrix[2] + g * matrix[6] + b * matrix[10] + a * matrix[14] + 255 * matrix[18];
          const na = r * matrix[3] + g * matrix[7] + b * matrix[11] + a * matrix[15] + 255 * matrix[19];
          r = nr < 0 ? 0 : nr > 255 ? 255 : nr;
          g = ng < 0 ? 0 : ng > 255 ? 255 : ng;
          b = nb < 0 ? 0 : nb > 255 ? 255 : nb;
          a = na < 0 ? 0 : na > 255 ? 255 : na;
        }
        over(out, (tyRow + x + left) * 4, r, g, b, a);
      }
    }
  }
  return out;
}

/**
 * The pieces of a body drawn into one picture, as /datum/limb_outfit cuts them: {part: pixels}. bare: the same without
 * what covers the hands, or null; hem: the first row under a skirt, 0 for none; masks(part) gives the pixels of a mask.
 * fill: how far trunk is moved in behind the near arm.
 */
export function cut(whole, bare, hem, facing, masks, size = SIZE, fill = FILL) {
  const out = {}, side = facing === EAST ? 1 : facing === WEST ? -1 : 0;
  const keep = (from, mask, y0 = 0, y1 = size, shift = 0) => {
    const to = blank(size);
    const x0 = Math.max(0, -shift), x1 = Math.min(size, size - shift);
    for (let y = y0; y < y1; y++) {
      const row = y * size;
      for (let x = x0; x < x1; x++) {
        const at = (row + x) * 4, ma = mask[at + 3];
        if (!ma) continue;
        const k = (row + x + shift) * 4;
        to[at] = from[k];
        to[at + 1] = from[k + 1];
        to[at + 2] = from[k + 2];
        to[at + 3] = from[k + 3] * ma / 255;
      }
    }
    return to;
  };
  const legY0 = hem ? Math.max(0, Math.min(size, hem)) : 0;
  const trunkY1 = bare ? WIDE_ROW : size;
  for (const part of ['head', 'r_upper', 'l_upper']) out[part] = keep(whole, masks(part));
  for (const part of ['r_fore', 'l_fore']) out[part] = keep(bare ?? whole, masks(part));
  for (const part of ['r_thigh', 'r_shin', 'l_thigh', 'l_shin']) out[part] = keep(whole, masks(part), legY0, size);
  out.torso = keep(whole, masks('torso'), 0, trunkY1);
  if (hem) out.r_skirt = out.l_skirt = keep(whole, masks(bare ? 'lower_wide' : 'lower'), 0, Math.max(0, Math.min(size, hem)));
  out.fill = keep(whole, masks('fill'), 0, size, side * fill);
  if (side) {
    // At the near arm's own edge what hangs on the back stays there: a pack or a cloak.
    const near = side > 0 ? 'r' : 'l', arm0 = masks(`${near}_upper`), arm1 = masks(`${near}_fore`), torso = out.torso, behind = out.fill, filled = blank(size);
    const bx0 = Math.max(0, side), bx1 = Math.min(size, size + side);
    for (let y = 0; y < size; y++) {
      const row = y * size;
      for (let x = 0; x < size; x++) {
        const at = (row + x) * 4;
        if (x >= bx0 && x < bx1 && (arm0[at + 3] || arm1[at + 3])) {
          const k = (row + x - side) * 4;
          over(filled, at, torso[k], torso[k + 1], torso[k + 2], torso[k + 3]);
        }
        over(filled, at, behind[at], behind[at + 1], behind[at + 2], behind[at + 3]);
      }
    }
    out.fill = filled;
  }
  return out;
}
export { NORTH, SOUTH, EAST, WEST };
