// What the page knows of the world around the character: the tiles, things and HUD the frames
// told it, where each thing is drawn at a moment, and what lies under a pointer. No drawing here
// (paint.js) and no page, so tests can run it.
import { colorMatrix, composeMatrix, maptextLines, parseScreenLoc, viewSize } from './ingame-render.js';
import { chain, cut, flat, Limbs } from './limbs.js';
import { Cloud } from './particles.js';
import { DOOR, faces, FOOT, RAISED, SQUASH, TOP, way, WINDOW } from './tilt.js';

export const TILES = 15, TILE = 32, VIEW = TILES * TILE;
const FLOAT_PLANE = -32767, RESET_COLOR = 2, RESET_TRANSFORM = 8, KEEP_TOGETHER = 32;
const STEP_MS = 60; // how long a thing that moved is seen moving when the world doesn't say
const MIDDLE = 24; // on a tilted screen the character stands this much under the middle, since walls reach up
const WALK_GAP_MS = 200; // steps closer together than this are one walk
const LEAVE_MS = 400; // tiles that scrolled out are kept until the view has caught up
const BLENDS = { 0: 1, 1: 1, 2: 2, 3: 3, 4: 4, 5: 5 }; // 1 overlay, 2 add, 3 subtract, 4 multiply, 5 inset
/** The plane of the light: what is drawn there darkens what is under it. */
export const LIGHT = 4;
const alphaMatrix = alpha => alpha === 255 || alpha == null ? null : [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, alpha / 255, 0, 0, 0, 0];
/** The colours and the see-through of an appearance; a matrix has its alpha in it already. */
const tint = a => Array.isArray(a.color) ? colorMatrix(a.color) || null : composeMatrix(colorMatrix(a.color) || null, alphaMatrix(a.alpha));

/** A place that moves: it goes from where it is seen to where it is told over `ms`. */
class Place {
  constructor(x, y) { Object.assign(this, { x, y, fromX: x, fromY: y, start: 0, ms: 0, walking: 0 }); }
  at(now) {
    const t = this.ms ? Math.min(1, (now - this.start) / this.ms) : 1;
    return [this.fromX + (this.x - this.fromX) * t, this.fromY + (this.y - this.fromY) * t];
  }
  go(x, y, now, ms) {
    if (x === this.x && y === this.y) return;
    const [seenX, seenY] = this.at(now), near = Math.max(Math.abs(x - this.x), Math.abs(y - this.y)) <= TILE * 1.5;
    if (now - this.start > this.ms + WALK_GAP_MS) this.walking = now; // or the walk it was on goes on
    Object.assign(this, { fromX: near ? seenX : x, fromY: near ? seenY : y, x, y, start: now, ms: near ? ms : 0 });
  }
  moving(now) { return this.ms > 0 && now - this.start < this.ms; }
}

export class Scene {
  /** `spare(name)` says which parts of the game's overlay the page has its own buttons for. */
  constructor(spare = null) { this.spare = spare; this.clear(); }

  clear() {
    this.cols = TILES; // how many tiles wide the view is; it is always TILES high
    this.sprites = new Map(); // "icon\nstate" -> sprite
    this.appearances = [];
    this.tones = new Map(); // appearance number -> its middle colour and how much of a tile it covers
    this.trees = []; // appearance number -> its flat list of pictures
    this.cells = new Map(); // "x,y" -> the tile's row, with `left` once it scrolled out
    this.places = new Map(); // thing number -> Place
    this.appSince = new Map(); // thing number -> { app, since } so re-entered animations restart at frame 0
    this.hud = [];
    this.overlay = []; // the HUD as the land sent it
    this.fov = null;
    this.fovSprite = null;
    this.knows = false; // the land takes every button of the page
    this.limbs = new Map(); // thing number -> Limbs, for those whose limbs move
    this.flicks = new Map(); // thing number -> { app, since }: a state it plays once, over what it looks like
    this.until = Infinity; // when the first of those is over
    this.particles = []; // the particle sets the land has sent
    this.clouds = new Map(); // thing number -> Cloud, for those that give off smoke
    this.wet = new Map(); // thing number -> how many of its lowest rows are under water
    this.names = new Map(); // thing number -> display name
    this.turfNames = new Map(); // "x,y" -> turf display name
    this.kinds = new Map(); // thing number -> how it stands, when the view is tilted
    this.walls = new Map(); // "x,y" -> what is raised there
    this.bricks = null; // material -> sprite, once the land said what stands: then the view is tilted
    this.tracks = []; // the movements of limbs the land has sent
    this.outfits = new Map(); // a look seen from one side -> its pieces as sprites
    this.dot = null; // a particle without a picture
    this.masks = null; // state -> sprite, what a body is cut along
    this.maskSets = {}; // optional named mask sets for multi-species limbs
    this.masters = new Map();
    this.camera = null;
    this.center = null;
    this.me = 0;
    this.draws = null; // sorted, or null when it must be made again
    this.cuts = []; // sprites the painter hasn't got yet
  }

  /** Takes one frame of the service (server.mjs). Returns the sprites that are new. */
  apply(frame, now) {
    if (frame.reset) { const seen = this.camera; this.clear(); this.camera = seen; }
    for (const sprite of frame.sprites) { sprite.since = now; this.sprites.set(`${sprite.icon}\n${sprite.state}`, sprite); }
    for (const a of frame.appearances) this.appearances.push(a);
    this.cols = frame.cols ?? TILES;
    const [x1, y1, x2, y2, z] = frame.region, [cx, cy] = frame.center, moved = this.z === z && this.center;
    const inside = (x, y) => x >= x1 && y >= y1 && x <= x2 && y <= y2;
    if (this.z !== z) { this.cells.clear(); this.turfNames.clear(); }
    this.z = z;
    this.region = frame.region;
    this.plane_masters = frame.plane_masters ?? [];
    this.lit = !!frame.light; // a land that isn't updated yet tells the light of when it started
    if (!frame.delta) this.cells.clear(); // a land that isn't updated yet sends every tile each time
    for (const key of frame.gone ?? []) {
      const cell = this.cells.get(key);
      if (cell && !inside(cell.row[0], cell.row[1])) cell.left ??= now; else this.cells.delete(key);
    }
    let glide = 0;
    const known = id => this.places.has(id), before = new Set(Object.keys(frame.giving_off ?? {}).map(Number).filter(known));
    for (let row of frame.cells) {
      if (!frame.flat) row = [...row.slice(0, 4), ...row[4].flatMap(([app, sx, sy]) => [app, sx, sy, 0, 0])];
      const [x, y] = row;
      this.cells.set(`${x},${y}`, { row, left: undefined });
      for (let i = 4; i < row.length; i += 5) {
        const id = row[i + 3], px = x * TILE + row[i + 1], py = y * TILE + row[i + 2], ms = row[i + 4] * 100 || STEP_MS, place = this.places.get(id);
        if (!id) continue;
        const prevApp = this.appSince.get(id);
        if (!prevApp || prevApp.app !== row[i]) this.appSince.set(id, { app: row[i], since: now });
        if (id === frame.me) glide = ms;
        if (place) place.go(px, py, now, ms); else this.places.set(id, new Place(px, py));
      }
    }
    for (const [id, app, ago] of frame.flicks ?? []) {
      const since = now - ago * 100, stands = this.appSince.get(id);
      if (stands?.app !== app) { this.flicks.set(id, { app, since }); continue; }
      stands.since = since; // what it looks like anyway, from the start: this ends what else it played
      this.flicks.delete(id);
    }
    for (const set of frame.particles ?? []) this.particles.push(set);
    if (frame.giving_off) {
      for (const [id, cloud] of this.clouds) if (!frame.giving_off[id]) cloud.turn(null);
      for (const [key, number] of Object.entries(frame.giving_off)) {
        const id = Number(key), set = this.particles[number - 1], cloud = this.clouds.get(id);
        if (cloud) cloud.turn(set); else if (set) this.clouds.set(id, new Cloud(set, now, !before.has(id)));
      }
    }
    if (frame.wet) this.wet = new Map(Object.entries(frame.wet).map(([id, rows]) => [Number(id), rows]));
    for (const [id, name] of Object.entries(frame.names ?? {})) this.names.set(Number(id), name);
    for (const [key, name] of Object.entries(frame.turf_names ?? {})) this.turfNames.set(key, name);
    for (const [id, kind] of Object.entries(frame.kinds ?? {})) this.kinds.set(Number(id), kind);
    for (const [key, wall] of Object.entries(frame.walls ?? {})) if (wall) this.walls.set(key, wall); else this.walls.delete(key);
    if (frame.kinds || frame.walls) this.bricks ??= { '': this.#blank() };
    for (const sprite of frame.bricks ?? []) this.bricks[sprite.state] = sprite;
    if (frame.masks) this.masks = Object.fromEntries(frame.masks.map(sprite => [sprite.state, sprite]));
    if (frame.mask_sets) {
      for (const [setKey, list] of Object.entries(frame.mask_sets)) {
        this.maskSets[setKey] = Object.fromEntries(list.map(sprite => [sprite.state, sprite]));
      }
    }
    for (const track of frame.tracks ?? []) this.tracks.push(track);
    for (const [id, row] of Object.entries(frame.limbs ?? {})) {
      if (!row) { this.limbs.delete(Number(id)); continue; }
      if (!this.limbs.has(Number(id))) this.limbs.set(Number(id), new Limbs());
      this.limbs.get(Number(id)).apply(row, this.tracks, now);
    }
    const left = cx * TILE, bottom = cy * TILE;
    if (moved && this.camera) this.camera.go(left, bottom, now, glide || STEP_MS); else this.camera = new Place(left, bottom);
    this.center = frame.center;
    this.me = frame.me ?? 0;
    // "CENTER+-1" is how a game's own sums come out: the parser knows only "CENTER-1".
    if (frame.screen) this.overlay = frame.screen.map(([look, loc, ...rest]) => [look, String(loc).replace(/\+\s*-/g, '-'), ...rest]);
    if (!frame.playing) this.overlay = [];
    if (frame.play?.on) this.knows = true;
    this.sift();
    this.masters = new Map();
    for (const { appearance } of frame.plane_masters ?? []) {
      const a = this.appearances[appearance - 1];
      if (a && (a.invisibility ?? 0) <= frame.see_invisible) this.masters.set(a.plane, { matrix: tint(a), blend: BLENDS[a.blend_mode || 1] ?? 1 });
    }
    this.see = frame.see_invisible;
    if (this.places.size > 4000) this.#forget();
    this.draws = null;
  }

  /** How wide the view is, in the game's pixels. It is VIEW high. */
  get width() { return this.cols * TILE; }

  /** Every sprite there is, for a painter that lost its own. */
  *pictures() {
    yield* this.sprites.values();
    if (this.fovSprite) yield this.fovSprite;
    if (this.dot) yield this.dot;
    yield* Object.values(this.masks ?? {});
    for (const set of Object.values(this.maskSets ?? {})) yield* Object.values(set);
    yield* Object.values(this.bricks ?? {});
    for (const cut of this.outfits.values()) yield* Object.values(cut);
  }

  /** Drops the places of things that are nowhere in view. */
  #forget() {
    const seen = new Set();
    for (const { row } of this.cells.values()) for (let i = 7; i < row.length; i += 5) seen.add(row[i]);
    for (const id of this.places.keys()) if (!seen.has(id)) { this.places.delete(id); this.names.delete(id); this.appSince.delete(id); this.clouds.delete(id); this.flicks.delete(id); }
  }

  /** Overlays that float at their owner's layer (below 0), the lowest first as the game draws them: they come in the order they were put on. */
  #floating(ids) {
    const layer = id => Math.min(this.appearances[id - 1]?.layer ?? 0, 0);
    return ids.length < 2 ? ids : [...ids].sort((p, q) => layer(p) - layer(q));
  }

  /** The pictures of one appearance tree, back to front, placed from the bottom left of its tile. */
  tree(id, dir = 0) {
    if (dir) return this.#tree(id, dir); // turned another way than it says itself
    return this.trees[id] ??= this.#tree(id, 0);
  }

  #tree(id, turned) {
    const out = [];
    const walk = (number, parent) => {
      const a = this.appearances[number - 1];
      if (!a) return;
      const flags = a.appearance_flags || 0, plane = parent && a.plane === FLOAT_PLANE ? parent.plane : a.plane, layer = parent && a.layer < 0 ? parent.layer : a.layer;
      const own = tint(a);
      const ox = (a.pixel_x || 0) + (a.pixel_w || 0), oy = (a.pixel_y || 0) + (a.pixel_z || 0);
      const sprite = a.icon ? this.sprites.get(`${a.icon}\n${a.icon_state}`) : null, w = sprite?.width ?? TILE, h = sprite?.height ?? TILE, t = a.transform;
      // A transform turns the picture about its middle.
      const local = t ? [t[0], t[1], w / 2 + ox + t[2] - t[0] * w / 2 - t[1] * h / 2, t[3], t[4], h / 2 + oy + t[5] - t[3] * w / 2 - t[4] * h / 2] : [1, 0, ox, 0, 1, oy];
      const above = !parent ? [1, 0, 0, 0, 1, 0] : flags & RESET_TRANSFORM ? [1, 0, parent.flatX, 0, 1, parent.flatY] : parent.affine;
      const node = {
        plane, layer, dir: parent && (a.dir == null || a.dir === 2) ? parent.dir : (!parent && turned) || (a.dir ?? 2),
        matrix: parent && !(flags & RESET_COLOR) ? composeMatrix(own, parent.matrix) : own,
        affine: chain(local, above), flatX: (parent?.flatX ?? 0) + ox, flatY: (parent?.flatY ?? 0) + oy,
        blend: a.blend_mode ? BLENDS[a.blend_mode] ?? 1 : parent?.blend ?? 1, group: parent?.group ?? null,
      };
      if (!node.group && flags & KEEP_TOGETHER && (a.overlays.length || a.underlays.length)) node.group = { plane, layer, blend: node.blend, inset: false };
      for (const u of this.#floating(a.underlays)) { const n = out.length; walk(u, node); for (const d of out.slice(n)) d.under = true; }
      if (sprite && (plane !== LIGHT || this.lit)) {
        if (node.group && node.blend === 5) node.group.inset = true;
        out.push({ ...node, sprite, width: w, height: h });
      }
      if (typeof a.maptext_text === 'string' && a.maptext_text) {
        const box = [a.maptext_x || 0, a.maptext_y || 0, a.maptext_width || TILE, a.maptext_height || TILE];
        out.push({ ...node, affine: chain([1, 0, box[0], 0, 1, box[1]], node.affine), text: a.maptext_text, width: box[2], height: box[3] });
      }
      for (const o of this.#floating(a.overlays)) walk(o, node);
    };
    walk(id, null);
    // A group with an inset picture is composed by itself, at its owner's plane and layer.
    for (const d of out) {
      if (!d.group) continue;
      if (d.group.inset) Object.assign(d, { inner: d.layer, plane: d.group.plane, layer: d.group.layer });
      else d.group = null;
    }
    return out;
  }

  /** The pieces of what somebody wears, seen from one side: {part: sprite}. New ones go to `cuts` for the painter. */
  #outfit([look, bare, hem, wide], { facing, masks: maskKey, size, fill }) {
    const key = `${maskKey ?? ''} ${look} ${bare} ${hem} ${wide} ${facing}`;
    if (this.outfits.has(key)) return this.outfits.get(key);
    const made = this.dress([look, bare, hem], { facing, masks: maskKey, size, fill });
    const sprites = Object.fromEntries(Object.entries(made).map(([part, rgba]) => [part, { width: size, height: size, dirs: { 2: [0] }, delays: [100], loop: 0, since: 0, pixels: [rgba] }]));
    this.cuts.push(...Object.values(sprites));
    this.outfits.set(key, sprites);
    return sprites;
  }

  /** The masks a body is cut along, or undefined while the land hasn't sent them. */
  masksOf(key) { return (key && this.maskSets[key]) || this.masks || undefined; }

  /** The pieces of a look seen from one side, as pictures: {part: pixels}. */
  dress([look, bare, hem], { facing, masks: maskKey, size, fill }) {
    const activeMasks = this.masksOf(maskKey);
    const pixels = (sprite, dir) => sprite.pixels[pictureAt(sprite, dir, sprite.since)], mask = part => pixels(activeMasks[part], facing);
    const all = this.tree(look, facing);
    // What goes with the head lies under the body in the look the land sends (/datum/limb_outfit).
    const head = all.filter(d => d.under), worn = all.filter(d => !d.under);
    const made = cut(flat(worn, pixels, size), bare ? flat(this.tree(bare, facing).filter(d => !d.under), pixels, size) : null, hem, facing, mask, size, fill);
    if (head.length) made.gear = flat(head, pixels, size);
    return made;
  }

  /** One picture of a thing for a button of the page, `size` pixels wide and high: {rgba, tone} with its middle colour. Null while it isn't known. */
  picture(app, size = TILE) {
    const own = this.appearances[app - 1];
    if (!own) return null;
    const rgba = flat(this.tree(app).filter(d => d.plane === own.plane), (sprite, dir) => sprite.pixels?.[pictureAt(sprite, dir, sprite.since)], size), sum = [0, 0, 0, 0];
    for (let i = 0; i < rgba.length; i += 4) if (rgba[i + 3] > 127) { for (let k = 0; k < 3; k++) sum[k] += rgba[i + k]; sum[3]++; }
    return { rgba, tone: sum[3] ? `rgb(${sum.slice(0, 3).map(v => Math.round(v / sum[3])).join()})` : '' };
  }

  /** The middle colour of a tile with what stands on it, as 16 bits: what covers more of the tile counts for more. skip: the numbers of those that walk about. */
  tone(x, y, skip = []) {
    const row = this.cells.get(`${x},${y}`)?.row, sum = [0, 0, 0];
    if (!row) return 0;
    const over = app => {
      const a = this.appearances[app - 1];
      if (!a || (a.invisibility ?? 0) > this.see) return;
      if (!this.tones.has(app)) {
        const { rgba } = this.picture(app), all = [0, 0, 0, 0];
        for (let i = 0; i < rgba.length; i += 4) { for (let k = 0; k < 3; k++) all[k] += rgba[i + k] * rgba[i + 3]; all[3] += rgba[i + 3]; }
        this.tones.set(app, all[3] ? [all[0] / all[3], all[1] / all[3], all[2] / all[3], all[3] / 255 / (rgba.length / 4)] : null);
      }
      const tone = this.tones.get(app);
      if (tone) for (let k = 0; k < 3; k++) sum[k] += (tone[k] - sum[k]) * tone[3];
    };
    over(row[3]);
    for (let i = 4; i < row.length; i += 5) if (row[i + 3] && row[i + 3] !== this.me && !skip.includes(row[i + 3]) && this.appearances[row[i] - 1]?.mouse_opacity !== 0) over(row[i]);
    return (sum[0] >> 3) << 11 | (sum[1] >> 2) << 5 | sum[2] >> 3;
  }

  /** Leaves out of the HUD what the page has buttons for now. */
  sift() {
    this.hud = this.knows && this.spare ? this.overlay.filter(([, , , name]) => !this.spare(name)) : this.overlay;
    this.draws = null;
  }

  /** Adds the pieces of somebody whose limbs move, in place of their own see-through picture. */
  #limbs(limbs, id, add) {
    const activeMasks = (limbs.masks && this.maskSets[limbs.masks]) || this.masks;
    if (!activeMasks) return;
    const size = limbs.size = activeMasks.torso?.width ?? TILE; // a large creature is cut from a large picture
    const a = this.appearances[id - 1], base = { plane: a.plane, layer: limbs.layer, dir: 2, blend: 1, group: null, width: size, height: size };
    // How the body itself lies or leans, about the middle of its picture.
    const t = a.transform ?? [1, 0, 0, 0, 1, 0], m = size / 2, ox = (a.pixel_x || 0) + (a.pixel_w || 0), oy = (a.pixel_y || 0) + (a.pixel_z || 0);
    const own = [t[0], t[1], m + ox + t[2] - (t[0] + t[1]) * m, t[3], t[4], m + oy + t[5] - (t[3] + t[4]) * m];
    if (limbs.high && activeMasks.shadow) add({ ...base, sprite: activeMasks.shadow, matrix: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 90 / 255, 0, 0, 0, 0], affine: own });
    const cut = limbs.look ? this.#outfit(limbs.look, limbs) : {};
    for (const [part, , color, app, dir] of limbs.pieces) {
      const tint = colorMatrix(color) || null, at = inner => now => chain(inner ? chain(inner, limbs.affine(part, now)) : limbs.affine(part, now), own);
      if (app) for (const draw of this.tree(app, dir)) add({ ...base, ...draw, plane: base.plane, layer: base.layer, group: null, matrix: composeMatrix(draw.matrix, tint), at: at(draw.affine) });
      else if (cut[part]) add({ ...base, sprite: cut[part], matrix: tint, at: at(null) });
    }
  }

  /** A white picture, for faces of one colour. */
  #blank(size = TILE) {
    const sprite = { width: size, height: size, dirs: { 2: [0] }, delays: [100], loop: 0, since: 0, pixels: [new Uint8Array(size * size * 4).fill(255)] };
    this.cuts.push(sprite);
    return sprite;
  }

  /** Stands the pictures of one thing up on a tilted screen. */
  #stand(items, kind, item, wall) {
    const how = way(kind);
    if (!how && !item.lift) return;
    const { y } = item.thing, foot = item.place ? Math.min(item.place.y, item.place.fromY) + 16 : y * TILE + 16;
    for (const one of items) {
      if (one.draw.plane === LIGHT) continue; // light stays on the ground
      one.up = how === 'up' ? FOOT + item.lift : how === 'top' ? TOP : item.lift;
      one.flat = how !== 'up';
      if (wall) Object.assign(one, { up: item.lift, deep: y * TILE - 1, tall: wall[5] ? DOOR / TILE : 1 }); // a door or window in the face of its wall
      else one.deep = foot;
      if (one.draw.plane <= 2 || (one.draw.plane >= 5 && one.draw.plane <= 10)) one.plane = RAISED;
    }
  }

  /** The state a thing plays once now: {app, sprite, since}, or undefined when it plays none, or no more. */
  #flick(id, now) {
    const flick = this.flicks.get(id);
    if (!flick) return undefined;
    const a = this.appearances[flick.app - 1], sprite = a?.icon && this.sprites.get(`${a.icon}\n${a.icon_state}`);
    const end = sprite ? flick.since + sprite.delays.reduce((sum, ms) => sum + ms, 0) : 0;
    if (now >= end) { this.flicks.delete(id); return undefined; }
    this.until = Math.min(this.until, end);
    return { app: flick.app, sprite, since: flick.since };
  }

  /** What an item with a `cloud` shows now: every puff of what a thing gives off, each an item of its own. */
  puffs(item, now) {
    return item.cloud.seen(now).flatMap(({ icon, state, born, color, alpha, affine }) => {
      const sprite = icon ? this.sprites.get(`${icon}\n${state}`) : this.dot ??= this.#blank(1);
      return sprite ? [{ ...item, since: born, draw: { ...item.draw, sprite, width: sprite.width, height: sprite.height, matrix: tint({ color, alpha: alpha * 255 }), affine: affine(sprite.width, sprite.height) } }] : [];
    });
  }

  /** Every picture to draw, back to front: {draw, place, x, y, thing, wet}, with `cloud` for what a thing gives off (see puffs). On a tilted screen `up` says that it stands, and how high its foot is. Rows under `wet` don't show. x, y are pixels from the place, or on the screen for the HUD. */
  list(now) {
    if (this.draws && now < this.until) return this.draws;
    this.until = Infinity;
    const out = [];
    let atom = 0, laid = false; // whether a table stands on the tile
    const add = (looks, x, y, row, place, thing, since = undefined) => {
      const once = thing?.id && !thing.hud ? this.#flick(thing.id, now) : undefined, id = once?.app ?? looks;
      const a = this.appearances[id - 1];
      if (!a || (a.invisibility ?? 0) > this.see) return;
      const mine = { ...thing, atom: atom++, opacity: a.mouse_opacity ?? 1 }, wet = thing?.id && !thing.hud ? this.wet.get(thing.id) : 0;
      const group = new Map(), first = out.length;
      for (const draw of this.tree(id)) {
        let own = null;
        if (draw.group) { if (!group.has(draw.group)) group.set(draw.group, { blend: draw.group.blend }); own = group.get(draw.group); }
        const played = once && draw.sprite === once.sprite;
        out.push({ draw, place, x, y, row, thing: mine, group: own, wet, since: played ? once.since : since, ...(played && { once: true }), seq: out.length });
      }
      const limbs = thing && !thing.hud && (this.masks || Object.keys(this.maskSets).length) && this.limbs.get(thing.id);
      // Seen, never pointed at: the still picture under them is what a click finds.
      if (limbs) this.#limbs(limbs, id, draw => out.push({ draw, place, x, y, row, thing: { ...mine, opacity: 0 }, group: null, wet, seq: out.length }));
      if (this.bricks && thing?.id && !thing.hud) {
        const wall = this.walls.get(`${thing.x},${thing.y}`), inWall = wall?.[4] === thing.id, kind = this.kinds.get(thing.id);
        this.#stand(out.slice(first), inWall ? 100 : kind, { place, thing, lift: inWall ? (wall[5] ? 0 : WINDOW) : laid && way(kind) !== 'top' ? TOP : 0 }, inWall ? wall : null);
      }
      const cloud = thing?.id && !thing.hud && this.clouds.get(thing.id);
      if (cloud) {
        // From the middle of the thing's own picture, over it; on a tilted screen it rises from there.
        const sprite = this.sprites.get(`${a.icon}\n${a.icon_state}`), ox = (a.pixel_x || 0) + (a.pixel_w || 0) + (sprite?.width ?? TILE) / 2, oy = (a.pixel_y || 0) + (a.pixel_z || 0) + (sprite?.height ?? TILE) / 2;
        const item = { cloud, draw: { plane: a.plane, layer: a.layer, dir: 2, blend: 1 }, place, x: x + ox, y: y + oy, row, thing: { ...mine, opacity: 0 }, group: null, wet: 0, seq: out.length };
        if (this.bricks) Object.assign(item, { y, up: (out[first]?.up ?? 0) + oy, plane: RAISED, deep: out[first]?.deep ?? thing.y * TILE + 16 });
        out.push(item);
      }
    };
    // Tiles in reading order, so that things of one layer lie over each other as the game's do.
    for (const [key, { row, left }] of this.cells) {
      if (left !== undefined && now - left > LEAVE_MS) { this.cells.delete(key); continue; }
      const [x, y, area, turf] = row, tile = { x, y };
      add(area, x * TILE, y * TILE, y, null, null);
      add(turf, x * TILE, y * TILE, y, null, { id: 0, ...tile });
      const wall = this.bricks && this.walls.get(key);
      if (wall) {
        const thing = { id: 0, ...tile, atom: atom++, opacity: 2 }, floor = (i, j) => this.cells.get(`${i},${j}`)?.left === undefined && this.cells.has(`${i},${j}`);
        for (const f of faces(this.walls, floor, this.center[1], this.bricks, this.bricks[''], wall)) {
          const draw = { sprite: f.sprite, width: f.width, height: f.height, matrix: f.matrix, affine: [1, 0, f.x, 0, 1, f.y], plane: RAISED, layer: 0, dir: 2, blend: 1 };
          out.push({ draw, place: null, x: x * TILE, y: y * TILE, row: y, thing, group: null, seq: out.length, up: 0, deep: y * TILE, lit: f.lit });
        }
      }
      laid = false;
      if (this.bricks) for (let i = 7; i < row.length; i += 5) if (way(this.kinds.get(row[i])) === 'top') laid = true;
      for (let i = 4; i < row.length; i += 5) {
        const place = this.places.get(row[i + 3]);
        add(row[i], place ? 0 : x * TILE + row[i + 1], place ? 0 : y * TILE + row[i + 2], y, place ?? null, { id: row[i + 3], ...tile }, this.appSince.get(row[i + 3])?.since);
      }
    }
    if (this.fov && this.fovSprite) {
      const sprite = this.fovSprite;
      const ox = (this.width - sprite.width) / 2, oy = (VIEW - sprite.height) / 2;
      out.push({
        draw: { sprite, width: sprite.width, height: sprite.height, affine: [1, 0, ox, 0, 1, oy], plane: this.fov.plane ?? 15, layer: this.fov.layer ?? 18, dir: 2, blend: 1 },
        place: 'screen', x: 0, y: 0, row: 0, thing: null, group: null, wet: 0, seq: out.length,
      });
    }
    for (const [id, loc, thing, name] of this.hud) {
      for (const t of parseScreenLoc(loc, viewSize(`${this.cols}x${TILES}`), TILE) ?? []) {
        add(id, (t.tx - 1) * TILE + t.px, (t.ty - 1) * TILE + t.py, t.ty, 'screen', { id: thing, name, hud: true });
      }
    }
    out.sort((p, q) => (p.plane ?? p.draw.plane) - (q.plane ?? q.draw.plane) || (p.deep !== undefined && q.deep !== undefined ? q.deep - p.deep : 0) || p.draw.layer - q.draw.layer || q.row - p.row || p.thing?.atom - q.thing?.atom || (p.draw.inner ?? 0) - (q.draw.inner ?? 0) || p.seq - q.seq);
    return this.draws = out;
  }

  /** Where the bottom left corner of the view is now, in world pixels. */
  corner(now) {
    const [x, y] = this.camera?.at(now) ?? [0, 0], half = (TILES - 1) / 2 * TILE;
    return [x - (this.cols - 1) / 2 * TILE, this.bricks ? (y + TILE / 2) * SQUASH - VIEW / 2 + MIDDLE : y - half]; // tilted: on the screen, where a row is less deep
  }

  /** Where a picture is now: the bottom left of its tile, from the bottom left of the view. */
  spot(item, corner, now) {
    if (item.place === 'screen') return [item.x, item.y];
    const [x, y] = item.place ? item.place.at(now) : [0, 0];
    if (!this.bricks) return [x + item.x - corner[0], y + item.y - corner[1]];
    return [x + item.x - corner[0], (y + item.y) * SQUASH + (item.up ?? 0) - corner[1]];
  }

  /** How a picture lies from its spot, as an affine map: flat ones are less deep on a tilted screen. */
  shape(item, now) {
    const at = item.draw.at?.(now) ?? item.draw.affine;
    const tall = !this.bricks || item.place === 'screen' ? 1 : item.up === undefined || item.flat ? SQUASH : item.tall ?? 1;
    return tall === 1 ? at : [at[0], at[1], at[2], at[3] * tall, at[4] * tall, at[5] * tall];
  }

  /** Whether anything will look different a moment later without a new frame. */
  moving(now) {
    for (const [id, cloud] of this.clouds) {
      cloud.step(now);
      if (!cloud.alive) { this.clouds.delete(id); this.draws = null; }
    }
    if (this.clouds.size) return true;
    if (this.camera?.moving(now)) return true;
    for (const place of this.places.values()) if (place.moving(now)) return true;
    for (const limbs of this.limbs.values()) if (limbs.moving(now)) return true;
    return this.list(now).some(({ draw, once }) => once || draw.sprite?.delays.length > 1);
  }

  /**
   * What lies under a point of the view (pixels from its bottom left):
   * {id, x, y, name, hud, ix, iy} with id 0 for a tile, or null over nothing.
   */
  under(px, py, now) {
    const list = this.list(now), corner = this.corner(now);
    for (let i = list.length - 1; i >= 0; i--) {
      const item = list[i], { draw, thing } = item;
      if (!thing || !thing.opacity || !draw.sprite || thing.id === undefined) continue;
      const [ox, oy] = this.spot(item, corner, now), [a, b, c, d, e, f] = this.bricks ? this.shape(item, now) : draw.affine, det = a * e - b * d;
      if (!det) continue;
      const x = px - ox - c, y = py - oy - f, ix = Math.floor((e * x - b * y) / det), iy = Math.floor((a * y - d * x) / det);
      if (ix < 0 || iy < 0 || ix >= draw.width || iy >= draw.height) continue;
      if (thing.opacity !== 2) {
        const pixels = draw.sprite.pixels[pictureAt(draw.sprite, draw.dir, now, item.since)];
        if (!pixels?.[((draw.height - 1 - iy) * draw.width + ix) * 4 + 3]) continue;
      }
      const row = Math.floor(py - oy) + 1;
      const name = thing.name ?? (thing.id ? this.names.get(thing.id) : this.turfNames.get(`${thing.x},${thing.y}`));
      return { ...thing, ...(name !== undefined && name !== '' ? { name } : {}), ix: Math.floor(px - ox) + 1, iy: this.bricks && !thing.hud ? Math.min(TILE, row) : row };
    }
    return null;
  }

  /** The thing nearest to a point of the view on the tile under it, at most `far` pixels and half a tile away, or null. Not the character. */
  beside(px, py, far, now) {
    const tile = this.under(px, py, now), ours = thing => thing?.id && !thing.hud && thing.id !== this.me && thing.x === tile.x && thing.y === tile.y;
    if (!tile || tile.hud || !this.list(now).some(item => ours(item.thing))) return null;
    const near = Math.min(far, TILE / 2), spots = [];
    for (let dy = -near; dy <= near; dy++) for (let dx = -near; dx <= near; dx++) if (dx * dx + dy * dy <= near * near) spots.push([dx, dy]);
    for (const [dx, dy] of spots.sort((p, q) => p[0] ** 2 + p[1] ** 2 - q[0] ** 2 - q[1] ** 2)) {
      const hit = this.under(px + dx, py + dy, now);
      if (ours(hit)) return hit;
    }
    return null;
  }

  /** What the character sees around them by name, the nearest first, and after it one tile of each kind of ground: [{id, name, x, y}]. */
  around() {
    const [cx, cy] = this.center ?? [0, 0], far = row => Math.max(Math.abs(row.x - cx), Math.abs(row.y - cy)), things = [], ground = new Map();
    for (const [key, { row, left }] of this.cells) {
      if (left !== undefined) continue;
      const [x, y] = row, floor = this.turfNames.get(key);
      for (let i = 4; i < row.length; i += 5) {
        const id = row[i + 3], name = this.names.get(id);
        if (id && id !== this.me && name?.trim() && this.appearances[row[i] - 1]?.mouse_opacity !== 0) things.push({ id, name, x, y });
      }
      if (floor && (!ground.has(floor) || far({ x, y }) < far(ground.get(floor)))) ground.set(floor, { id: 0, name: floor, x, y });
    }
    const nearest = (a, b) => far(a) - far(b);
    return [...things.sort(nearest), ...[...ground.values()].sort(nearest)];
  }

  /** The tile under a point of the view. */
  tileAt(px, py, now) {
    const [x, y] = this.corner(now);
    return [Math.floor((px + x) / TILE), Math.floor((py + y) / (this.bricks ? SQUASH : 1) / TILE)];
  }
}

/** Which picture of a sprite shows for a direction at a time. */
export function pictureAt(sprite, dir, now, since = undefined) {
  const steps = sprite.dirs[dir] ?? sprite.dirs[2] ?? Object.values(sprite.dirs)[0];
  if (!steps || steps.length < 2) return steps?.[0];
  sprite.length ??= sprite.delays.reduce((sum, ms) => sum + ms, 0);
  let t = Math.max(0, now - (since ?? sprite.since));
  if (sprite.loop && t >= sprite.length * sprite.loop) return steps.at(-1);
  t %= sprite.length;
  for (let i = 0; i < steps.length; i++) if ((t -= sprite.delays[i]) < 0) return steps[i];
  return steps.at(-1);
}

/** The run of pictures a thing shows now, and since when: its movement state while it is on its way, as in the game. */
export function shown({ draw, place, since, once }, now) {
  return !once && draw.sprite.walk && place?.moving?.(now) ? [draw.sprite.walk, place.walking] : [draw.sprite, since];
}

/** The scene as the dump byond-devtools' renderer reads, for a device that can't use paint.js. */
export function asDump(scene, now) {
  const cells = [], still = [];
  for (const { row, left } of scene.cells.values()) {
    if (left !== undefined) continue;
    const things = [];
    for (let i = 4; i < row.length; i += 5) if (scene.limbs.has(row[i + 3])) still.push(row[i]);
    for (let i = 4; i < row.length; i += 5) things.push([row[i], row[i + 1], row[i + 2], null]);
    cells.push([row[0], row[1], row[2], row[3], things, null]);
  }
  const at = scene.camera?.at(now) ?? [0, 0];
  // Whoever moves their limbs is see-through but for those: here they are drawn standing.
  const fov = scene.fov && scene.fovSprite ? { plane: scene.fov.plane ?? 15, layer: scene.fov.layer ?? 18, width: scene.fovSprite.width, height: scene.fovSprite.height, pixels: scene.fovSprite.pixels?.[0] ?? null } : null;
  return { cells, still, center: [Math.round(at[0] / TILE), Math.round(at[1] / TILE)], region: scene.region, plane_masters: scene.plane_masters, icon_size: TILE, see_invisible: scene.see, screen: scene.hud.map(([id, loc]) => [id, loc]), view: `${scene.cols}x${TILES}`, ...(fov && { fov }) };
}
export { maptextLines };
