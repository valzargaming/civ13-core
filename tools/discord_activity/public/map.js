// The map of the ground the character has seen, and the way to places they know. It is memory: the land tells which tiles
// the character makes out (page_land(), page_sight() and page_ground() of /datum/discord_activity), their colours come from
// the picture, and all of it stays on this device. Ways are looked for over that ground alone, so a far walk never goes
// where the character hasn't been able to look. No page in the first half, so tests can run it.
import { apart, side } from './orders.js';

const SIZE = 32, TILES = SIZE * SIZE; // tiles along a piece of the map, and in it
const KINDS = ['', '.', '#', '+', '<'], WALL = 2, WALKED = 8; // what a tile is, and whether the character stood on it
const LANDS = 40; // how many lands are remembered
const MOST_NODES = 60000, LEG = 7, LEG_STEPS = 24;
const plain = text => String(text ?? '').toLowerCase().replace(/^(?:the|a|an) /, '').trim();

/** The ground of one land as one character remembers it, storey by storey, with the places they know there. */
export class Ground {
  constructor() { this.pieces = new Map(); this.places = []; this.links = []; this.dirty = new Set(); this.pale = new Map(); this.changed = false; }

  #piece(x, y, storey, make) {
    const key = `${storey}|${Math.floor(x / SIZE)},${Math.floor(y / SIZE)}`;
    let piece = this.pieces.get(key);
    if (!piece && make) this.pieces.set(key, piece = { kinds: new Uint8Array(TILES), tones: new Uint16Array(TILES) });
    return [piece, (y % SIZE) * SIZE + x % SIZE, key];
  }
  /** What is remembered of a tile: {kind, walked}, or null. */
  at(x, y, storey) {
    const [piece, i] = this.#piece(x, y, storey), value = piece?.kinds[i];
    return value ? { kind: KINDS[value & 7], walked: Boolean(value & WALKED) } : null;
  }
  /** Learns what the land told: "12,40.13,40#". tone(x, y) -> the colour of a tile as 16 bits. */
  learn(told, storey, tone) {
    for (const [, tx, ty, kind] of told.matchAll(/(\d+),(\d+)([^\d,])/g)) {
      const n = KINDS.indexOf(kind), x = Number(tx), y = Number(ty);
      if (n < 1) continue;
      const [piece, i, key] = this.#piece(x, y, storey, true);
      piece.kinds[i] = piece.kinds[i] & WALKED | n;
      piece.tones[i] = tone(x, y);
      if (!piece.tones[i]) this.pale.set(`${x},${y},${storey}`, 20);
      piece.image = null;
      this.dirty.add(key);
    }
  }
  /** Colours ground that was told a moment before the picture showed it. Returns whether some was. */
  colour(tone) {
    let any = false;
    for (const [at, tries] of this.pale) {
      const [x, y, storey] = at.split(',').map(Number), [piece, i, key] = this.#piece(x, y, storey), now = tone(x, y, storey);
      if (!now) { if (tries > 1) this.pale.set(at, tries - 1); else this.pale.delete(at); continue; }
      this.pale.delete(at);
      piece.tones[i] = now;
      piece.image = null;
      this.dirty.add(key);
      any = true;
    }
    return any;
  }
  /** Looks once more at the colours close by: from afar a tile may be seen half in the dark. */
  retone(me, tone) {
    for (let x = Math.max(0, me.x - 4); x <= me.x + 4; x++) for (let y = Math.max(0, me.y - 4); y <= me.y + 4; y++) {
      const [piece, i, key] = this.#piece(x, y, me.storey), now = piece?.kinds[i] ? tone(x, y) : 0;
      if (!now || now === piece.tones[i]) continue;
      piece.tones[i] = now;
      piece.image = null;
      this.dirty.add(key);
    }
  }
  /** The character stands here now, and stood on `was` before. Somebody who changes storeys has found a way between them. */
  stand(me, was) {
    const [piece, i, key] = this.#piece(me.x, me.y, me.storey);
    if (piece?.kinds[i] && !(piece.kinds[i] & WALKED)) { piece.kinds[i] |= WALKED; this.dirty.add(key); }
    if (!was || was.storey === me.storey || apart(was, me) > 2) return;
    const link = [was.x, was.y, was.storey, me.x, me.y, me.storey];
    if (this.links.some(l => String(l) === String(link) || String([...l.slice(3), ...l.slice(0, 3)]) === String(link))) return;
    this.links.push(link);
    this.changed = true;
  }
  /** Remembers a place by its name. One of the land's own is known by its number, one of the player's by its name. */
  remember({ id, name, x, y, storey }) {
    const own = id === undefined, had = this.places.find(p => own ? p.own && plain(p.name) === plain(name) : p.id === id);
    if (had && !own) { if (had.name !== name) { had.name = name; this.changed = true; } return; }
    if (had) Object.assign(had, { name, x, y, storey }); else this.places.push({ id: own ? `own ${plain(name)}` : id, name, x, y, storey, ...(own && { own }) });
    this.changed = true;
  }
  forget(id) { const n = this.places.length; this.places = this.places.filter(p => p.id !== id); this.changed ||= n !== this.places.length; return n !== this.places.length; }

  /** The way from one tile to another over remembered ground: [{x, y, storey}] without the first, or null. avoid: tiles as "x,y,storey" that turned out to be no way. */
  route(from, to, avoid = new Set()) {
    const id = t => `${t.x},${t.y},${t.storey}`, goal = id(to), start = id(from), cost = new Map([[start, 0]]), back = new Map(), done = new Set();
    const guess = t => t.storey === to.storey ? apart(t, to) * 0.8 : 0, heap = [[guess(from), from]];
    const push = row => { let i = heap.push(row) - 1; for (let up; i && heap[up = (i - 1) >> 1][0] > row[0]; i = up) heap[i] = heap[up]; heap[i] = row; };
    const pop = () => {
      const top = heap[0], row = heap.pop();
      if (!heap.length) return top;
      let i = 0;
      for (let k; (k = i * 2 + 1) < heap.length; i = k) { if (heap[k + 1]?.[0] < heap[k][0]) k++; if (heap[k][0] >= row[0]) break; heap[i] = heap[k]; }
      heap[i] = row;
      return top;
    };
    const linked = new Map();
    for (const [x, y, storey, x2, y2, storey2] of this.links) for (const [a, b] of [[{ x, y, storey }, { x: x2, y: y2, storey: storey2 }], [{ x: x2, y: y2, storey: storey2 }, { x, y, storey }]]) linked.set(id(a), [...linked.get(id(a)) ?? [], b]);
    const cross = this.links.length > 0; // a way through another storey makes the straight guess too high
    const open = (x, y, storey) => { const tile = this.at(x, y, storey); return tile && tile.kind !== '#' && !avoid.has(`${x},${y},${storey}`) ? tile : null; };
    while (heap.length && done.size < MOST_NODES) {
      const [, at] = pop(), key = id(at);
      if (done.has(key)) continue;
      done.add(key);
      if (key === goal) {
        const way = [];
        for (let t = at, k = key; k !== start; t = back.get(k), k = id(t)) way.unshift(t);
        return way;
      }
      const reach = (next, step) => {
        const k = id(next), sum = cost.get(key) + step;
        if (done.has(k) || cost.get(k) <= sum) return;
        cost.set(k, sum);
        back.set(k, at);
        push([sum + (cross ? 0 : guess(next)), next]);
      };
      for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) {
        if (!dx && !dy) continue;
        const next = { x: at.x + dx, y: at.y + dy, storey: at.storey }, last = id(next) === goal, tile = last ? this.at(next.x, next.y, next.storey) : open(next.x, next.y, next.storey);
        if (!tile || dx && dy && (!open(at.x + dx, at.y, at.storey) || !open(at.x, at.y + dy, at.storey))) continue;
        reach(next, (tile.walked ? 0.8 : 1) * (dx && dy ? 1.4 : 1) + (tile.kind === '+' ? 0.5 : 0));
      }
      for (const next of linked.get(key) ?? []) if (!avoid.has(id(next))) reach(next, 2);
    }
    return null;
  }
}

/** How far of a way is walked in one go: as far as the land takes a click, and no further than the next storey. */
export function leg(from, way) {
  let to = null;
  for (const tile of way.slice(0, LEG_STEPS)) {
    if (apart(from, tile) > LEG) break;
    to = tile;
    if (tile.storey !== from.storey) break;
  }
  return to;
}

// --- What this device keeps ------------------------------------------------------------------

/** Keeps the maps in the browser's own store. Without one they last as long as the page. */
function createStore() {
  const opened = new Promise(done => {
    try {
      const ask = indexedDB.open('civ13-map', 1);
      ask.onupgradeneeded = () => { ask.result.createObjectStore('ground'); ask.result.createObjectStore('lands'); };
      ask.onsuccess = () => done(ask.result);
      ask.onerror = ask.onblocked = () => done(null);
    } catch { done(null); }
  });
  const answer = ask => new Promise(done => { ask.onsuccess = () => done(ask.result); ask.onerror = () => done(null); });
  const under = key => IDBKeyRange.bound(`${key}|`, `${key}|\uffff`);
  return {
    async read(key) {
      const db = await opened, ground = new Ground();
      if (!db) return ground;
      const from = db.transaction(['ground', 'lands']), pieces = from.objectStore('ground');
      const [land, keys, all] = await Promise.all([answer(from.objectStore('lands').get(key)), answer(pieces.getAllKeys(under(key))), answer(pieces.getAll(under(key)))]);
      keys?.forEach((k, i) => ground.pieces.set(k.slice(key.length + 1), all[i]));
      ground.places = land?.places ?? [];
      ground.links = land?.links ?? [];
      return ground;
    },
    async write(key, ground) {
      const db = await opened, pieces = [...ground.dirty];
      ground.dirty.clear();
      ground.changed = false;
      if (!db) return;
      try {
        const to = db.transaction(['ground', 'lands'], 'readwrite');
        for (const k of pieces) { const { kinds, tones } = ground.pieces.get(k); to.objectStore('ground').put({ kinds, tones }, `${key}|${k}`); }
        to.objectStore('lands').put({ places: ground.places, links: ground.links, used: Date.now() }, key);
      } catch { /* the store is full or gone: the map lasts for this visit */ }
    },
    async drop(key) {
      const db = await opened;
      if (!db) return;
      const to = db.transaction(['ground', 'lands'], 'readwrite');
      to.objectStore('ground').delete(under(key));
      to.objectStore('lands').delete(key);
    },
    /** Lets go of the lands nobody has been to for the longest time. */
    async tidy() {
      const db = await opened;
      if (!db) return;
      const lands = db.transaction('lands').objectStore('lands'), [keys, all] = await Promise.all([answer(lands.getAllKeys()), answer(lands.getAll())]);
      const old = (keys ?? []).map((k, i) => [all[i].used, k]).sort((a, b) => b[0] - a[0]).slice(LANDS);
      for (const [, k] of old) await this.drop(k);
    },
  };
}

// --- The map on the page -----------------------------------------------------------------------

const DOOR = [214, 140, 74], STAIRS = [242, 213, 138], ZOOMS = [2, 3, 4, 6, 9, 14], SURE = 'Press again to forget all of it';

/**
 * kit: scene(), around() and me() as typed commands take them, go(goal) walks to {name, x, y, storey}, tell(text), changed() when the
 * land or its places are others now.
 */
export function createMap(kit) {
  const el = (tag, props = {}, ...inside) => { const e = Object.assign(document.createElement(tag), props); e.append(...inside.filter(Boolean)); return e; };
  const store = createStore(), small = document.getElementById('book-map'), round = small.querySelector('canvas');
  let land = null, key = '', ground = null, me = null, beings = [], waiting = [], saving = 0, turn = 0;
  let big = null, name = null, zoom = 3, off = { x: 0, y: 0 }, far = [], sure = 0;

  const save = () => { if (saving || !ground) return; const [k, g] = [key, ground]; saving = setTimeout(() => { saving = 0; if (g.dirty.size || g.changed) store.write(k, g); }, 3000); };
  const flush = () => { if (!saving) return; clearTimeout(saving); saving = 0; if (ground && (ground.dirty.size || ground.changed)) store.write(key, ground); };
  addEventListener('pagehide', flush);
  document.addEventListener('visibilitychange', () => { if (document.hidden) flush(); });

  /** One piece of the map as a picture, north up. */
  function image(piece) {
    if (piece.image) return piece.image;
    const canvas = el('canvas', { width: SIZE, height: SIZE }), paper = canvas.getContext('2d'), data = paper.createImageData(SIZE, SIZE);
    for (let i = 0; i < TILES; i++) {
      const kind = piece.kinds[i] & 7, tone = piece.tones[i], at = ((SIZE - 1 - Math.floor(i / SIZE)) * SIZE + i % SIZE) * 4;
      if (!kind) continue;
      const dim = kind === WALL ? 0.6 : 1.12;
      const [r, g, b] = KINDS[kind] === '+' ? DOOR : KINDS[kind] === '<' ? STAIRS : [(tone >> 11) * 8.2 * dim, (tone >> 5 & 63) * 4 * dim, (tone & 31) * 8.2 * dim];
      data.data.set([r, g, b, 255], at);
    }
    paper.putImageData(data, 0, 0);
    return piece.image = canvas;
  }
  /** Draws the map with the tile at (x, y) in the middle. */
  function draw(canvas, scale, { x, y }, named) {
    const dots = devicePixelRatio || 1, wide = canvas.clientWidth, high = canvas.clientHeight;
    if (!wide || !me || !ground) return;
    if (canvas.width !== Math.round(wide * dots) || canvas.height !== Math.round(high * dots)) Object.assign(canvas, { width: Math.round(wide * dots), height: Math.round(high * dots) });
    const paper = canvas.getContext('2d'), storey = me.storey, spot = t => [wide / 2 + (t.x - x) * scale, high / 2 - (t.y - y) * scale];
    paper.setTransform(dots, 0, 0, dots, 0, 0);
    paper.clearRect(0, 0, wide, high);
    paper.imageSmoothingEnabled = false;
    const px = Math.floor((x - wide / 2 / scale) / SIZE), py = Math.floor((y - high / 2 / scale) / SIZE);
    for (let cx = px; cx <= (x + wide / 2 / scale) / SIZE + 1; cx++) for (let cy = py; cy <= (y + high / 2 / scale) / SIZE + 1; cy++) {
      const piece = ground.pieces.get(`${storey}|${cx},${cy}`);
      if (!piece) continue;
      const [left, foot] = spot({ x: cx * SIZE - 0.5, y: cy * SIZE - 0.5 });
      paper.drawImage(image(piece), Math.round(left), Math.round(foot - SIZE * scale), SIZE * scale, SIZE * scale);
    }
    const mark = (t, size, colour) => { const [a, b] = spot(t); paper.fillStyle = '#1b1611'; paper.fillRect(a - size / 2 - 1, b - size / 2 - 1, size + 2, size + 2); paper.fillStyle = colour; paper.fillRect(a - size / 2, b - size / 2, size, size); };
    for (const place of ground.places) {
      if (place.storey !== storey) continue;
      mark(place, 5, '#f2d58a');
      if (!named) continue;
      const [a, b] = spot(place);
      Object.assign(paper, { font: '600 12px sans-serif', textAlign: a > wide * 0.6 ? 'right' : 'left', textBaseline: 'middle', lineWidth: 3, strokeStyle: '#1b1611', fillStyle: '#f4ead3' });
      const at = a + (a > wide * 0.6 ? -8 : 8);
      paper.strokeText(place.name, at, b);
      paper.fillText(place.name, at, b);
    }
    const seen = new Set(beings);
    for (const row of kit.around()) if (seen.has(row.id)) mark(row, 3, '#f0c419');
    mark(me, 5, '#fff');
  }
  const tileUnder = (canvas, scale, middle, event) => { const box = canvas.getBoundingClientRect(); return { x: Math.round(middle.x + (event.clientX - box.left - box.width / 2) / scale), y: Math.round(middle.y - (event.clientY - box.top - box.height / 2) / scale), storey: me.storey }; };
  function goTo(tile) {
    if (!ground.at(tile.x, tile.y, tile.storey)) return kit.tell('You haven\'t seen that ground.');
    kit.go({ name: 'that spot', ...tile });
  }
  const middle = () => ({ x: me.x + off.x, y: me.y + off.y });
  function paint() {
    small.hidden = !ground;
    if (!ground || !me) return;
    draw(round, 4, me);
    if (big?.isConnected) draw(big, ZOOMS[zoom], middle(), true);
    for (const [place, e] of far) if (e.isConnected) e.textContent = distance(place);
  }
  const distance = place => place.storey === me.storey ? apart(me, place) ? side(me, place) : 'here' : `${apart(me, place) ? side(me, place) : 'here'}, on another floor`;
  small.onclick = event => { if (me && ground && event.detail) goTo(tileUnder(round, 4, me, event)); };

  async function enter(next) {
    const mine = ++turn;
    flush();
    land = next;
    key = next ? `${next.who}|${next.id}` : '';
    ground = null;
    waiting = [];
    off = { x: 0, y: 0 };
    if (next) {
      const read = await store.read(key);
      if (mine !== turn) return;
      ground = read;
      for (const step of waiting.splice(0)) step();
      store.tidy();
    }
    paint();
    kit.changed();
  }
  /** Runs once the map of the land is there. */
  const later = step => { if (ground) step(); else if (land) waiting.push(step); };

  function remember(name) {
    if (!ground || !me) return kit.tell('There is no map of where you are.');
    const called = name.trim().slice(0, 40);
    if (!called) return false;
    ground.remember({ name: called, ...me });
    kit.tell(`You will find your way back to "${called}".`);
    save();
    paint();
    kit.changed();
    return true;
  }
  function forget(place) {
    if (!place || !ground?.forget(place.id)) return false;
    save();
    paint();
    kit.changed();
    return true;
  }

  const closer = by => { zoom = Math.max(0, Math.min(ZOOMS.length - 1, zoom + by)); paint(); };
  /** Makes the big map and the line for a name once, so a tab drawn anew keeps a drag and what was typed. */
  function make() {
    big = el('canvas', { className: 'map', ariaLabel: 'Map of what you have seen', role: 'img' });
    let from = null, dragged = false;
    big.onpointerdown = event => { big.setPointerCapture(event.pointerId); from = { x: event.clientX, y: event.clientY, at: { ...off } }; dragged = false; };
    big.onpointermove = event => {
      if (!from) return;
      const dx = event.clientX - from.x, dy = event.clientY - from.y;
      if (!dragged && Math.hypot(dx, dy) < 6) return;
      dragged = true;
      off = { x: from.at.x - dx / ZOOMS[zoom], y: from.at.y + dy / ZOOMS[zoom] };
      paint();
    };
    big.onpointerup = event => { if (from && !dragged) goTo(tileUnder(big, ZOOMS[zoom], middle(), event)); from = null; };
    big.onpointercancel = () => { from = null; };
    big.onwheel = event => { event.preventDefault(); closer(event.deltaY < 0 ? 1 : -1); };
    name = el('input', { maxLength: 40, placeholder: 'Name this spot', ariaLabel: 'Name this spot', autocomplete: 'off' });
    name.dataset.key = 'map:name';
  }

  return {
    get known() { return Boolean(ground); },
    get here() { return me; },
    /** The places the character knows in this land, the nearest first: [{name, x, y, storey, id}]. */
    get places() { return ground && me ? [...ground.places].sort((a, b) => apart(me, a) - apart(me, b)) : []; },
    route: (goal, avoid) => ground && me ? ground.route(me, goal, avoid) : null,
    remember, forget,
    paint,
    /** Takes the play part of a frame. */
    hear(news) {
      if (news?.beings) beings = news.beings;
      const told = news?.ground && !Array.isArray(news.ground) ? news.ground : null;
      if (news?.ground && (told ? `${told.who}|${told.id}` : '') !== key) { me = null; enter(told); }
      if (!land) return;
      if (told) land.storey = told.storey ?? 0;
      const now = { ...kit.me(), storey: land.storey ?? 0 }, was = me;
      me = { x: now.x, y: now.y, storey: now.storey };
      const moved = !was || was.x !== me.x || was.y !== me.y || was.storey !== me.storey;
      if (told?.seen) {
        const scene = kit.scene(), tones = new Map(); // looked up now, since the picture moves on
        for (const [, x, y] of told.seen.matchAll(/(\d+),(\d+)/g)) tones.set(`${x},${y}`, scene?.tone(Number(x), Number(y), beings) ?? 0);
        later(() => ground.learn(told.seen, told.storey ?? 0, (x, y) => tones.get(`${x},${y}`) ?? 0));
      }
      if (moved) later(() => ground.stand(now, was));
      if (moved && kit.scene()) later(() => ground.retone(now, (x, y) => kit.scene()?.tone(x, y, beings) ?? 0));
      const place = news?.place;
      if (place?.known) later(() => { const n = ground.places.length; ground.remember({ id: place.id, name: place.name, ...now, }); if (ground.places.length !== n) kit.changed(); });
      if (ground && (ground.dirty.size || ground.changed)) save();
      const filled = ground?.pale.size && !told?.seen && ground.colour((x, y, storey) => storey === now.storey ? kit.scene()?.tone(x, y, beings) : 0);
      if (moved || told || filled || news?.beings) paint();
    },
    /** What stands in the Map tab. button: makes one of the page's buttons. */
    content(button) {
      if (!ground || !me) return [el('p', { textContent: land ? 'Unfolding your map.' : 'There is no map of where you are.' })];
      if (!big) make();
      const form = el('form', { className: 'mark', onsubmit: event => { event.preventDefault(); if (name.value.trim() && remember(name.value)) { name.value = ''; name.blur(); } } }, name, el('button', { textContent: 'Remember' }));
      far = this.places.map(place => [place, el('small', { textContent: distance(place) })]);
      requestAnimationFrame(paint);
      return [
        el('div', { className: 'mapped' }, big, el('div', { className: 'set' }, button('map:in', '+', () => closer(1), { title: 'Closer', ariaLabel: 'Closer' }), button('map:out', '\u2212', () => closer(-1), { title: 'Farther', ariaLabel: 'Farther' }), button('map:me', 'Center', () => { off = { x: 0, y: 0 }; paint(); }))),
        form,
        far.length ? el('ul', { className: 'known' }, ...far.map(([place, e]) => el('li', {}, button(`map:go:${place.id}`, place.name, () => kit.go(place), { className: 'link', title: `Go to ${place.name}` }), e, button(`map:drop:${place.id}`, '\u00d7', () => forget(place), { className: 'drop', title: `Forget ${place.name}`, ariaLabel: `Forget ${place.name}` })))) : el('p', { className: 'note', textContent: 'Named places you come to are listed here.' }),
        el('p', { className: 'note', textContent: 'Click ground on the map to walk there. The map is kept on this device.' }),
        el('div', { className: 'set' }, button('map:wipe', Date.now() > sure ? 'Forget this map' : SURE, event => { if (Date.now() > sure) { sure = Date.now() + 8000; event.target.textContent = SURE; return; } sure = 0; const k = key; clearTimeout(saving); saving = 0; ground = new Ground(); store.drop(k).then(() => { store.write(k, ground); }); kit.again(); paint(); kit.changed(); })),
      ];
    },
    quiet() { enter(null); me = null; beings = []; far = []; },
  };
}
