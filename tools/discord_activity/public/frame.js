// The page with side tabs: the picture, a story under it to read and type in, and tabs for what the character carries,
// wears and can do. It names no game: a game says which tabs there are and what stands in them (page_frame() and
// page_panel() of /datum/discord_activity), as blocks that BLOCKS below draws. Pointing, keys, chat and the game's windows
// stay in play.js, and the plain page stays as it was for whoever doesn't turn this one on.
import { ACTIONS, PHONE_NAMES, shown } from './keys.js';
import { formatStatusSnapshot } from './inspector.js';
import { topics } from './commands.js';
import { SOUTH } from './limbs.js';
import { ORDER, paintDance, poseAt } from './moves.js';
import { createPlace } from './place.js';
import { createMap } from './map.js';
import { createTrade } from './trade.js';

const KEPT = 'civ13-page'; // {on, view, cols, book, story} on this device
const small = matchMedia('(max-width: 760px), (max-height: 520px)'); // the tabs and the story take turns
const still = matchMedia('(prefers-reduced-motion: reduce)');
const SVG = 'http://www.w3.org/2000/svg';
const WIDE = 21, SQUARE = 15, SURE_FOR = 10000, SLOP = 10, LIFT_MS = 200;
const el = (tag, props = {}, ...inside) => { const e = Object.assign(document.createElement(tag), props); e.append(...inside.filter(Boolean)); return e; };
const svg = (tag, attrs = {}, ...inside) => { const e = document.createElementNS(SVG, tag); for (const [k, v] of Object.entries(attrs)) if (v !== null && v !== undefined && v !== false) e.setAttribute(k, v); e.append(...inside.filter(Boolean)); return e; };
const cap = text => { const s = String(text ?? ''); return s ? s[0].toUpperCase() + s.slice(1) : ''; };

/** The parts of the body figure, on a sheet 300 wide and 290 high. "right" is the character's own right, on the left of the picture. */
const BODY = {
  head: 'M150 44c17 0 27 11 27 27s-9 31-27 31-27-15-27-31 10-27 27-27z', chest: 'M128 105q22-8 44 0 6 4 6 12l-5 42q-23 7-46 0l-5-42q0-8 6-12z', groin: 'M127 163q23 7 46 0l4 26q-13 13-27 13t-27-13z',
  'right arm': 'M120 106q-9-2-20 1l-50 9q-4 1-4 6l1 9q1 4 5 4l66-3 3-15z', 'left arm': 'M180 106q9-2 20 1l50 9q4 1 4 6l-1 9q-1 4-5 4l-66-3-3-15z',
  'right hand': 'M42 116q-8-4-15-1l-6-8q-5-1-5 4l3 9q-6 4-6 10 1 11 14 11 10 0 15-6z', 'left hand': 'M258 116q8-4 15-1l6-8q5-1 5 4l-3 9q6 4 6 10-1 11-14 11-10 0-15-6z',
  'right leg': 'M122 194q12 10 25 11l-3 56q-10 4-20 0l-5-44q0-14 3-23z', 'left leg': 'M178 194q-12 10-25 11l3 56q10 4 20 0l5-44q0-14-3-23z',
  'right foot': 'M123 266q10 4 21 0l1 11q0 7-9 7h-16q-7 0-6-6z', 'left foot': 'M177 266q-10 4-21 0l-1 11q0 7 9 7h16q7 0 6-6z',
  eyes: 'M132 69q8-10 16 0-8 10-16 0zM152 69q8-10 16 0-8 10-16 0z', mouth: 'M138 87q12-9 24 0-12 9-24 0z',
};
const FACE = new Set(['eyes', 'mouth']);
const PARTS = Object.keys(BODY).filter(part => !FACE.has(part));
/** Pictures of the page's own tabs, and of tabs most games have; a game can name one from its own icons instead. */
const ICONS = {
  bag: 'M9 3h6v4h3l2 13H4L6 7h3zm2 2v2h2V5zm-3 6v2h8v-2z', worn: 'M8 3l4 2 4-2 6 4-2 5-3-1v10H7V11l-3 1-2-5z', fight: 'M3 3l4 .5L17 13l2-2 1.5 1.5-3 3L21 19l-2 2-3.5-3.5-3 3L11 19l2-2L3.5 7z',
  body: 'M12 21C5 15.5 2 12 2 8.5A5 5 0 0 1 12 6a5 5 0 0 1 10 2.5C22 12 19 15.5 12 21zM11 9v2H9v2h2v2h2v-2h2v-2h-2V9z', moves: 'M14 2a2.2 2.2 0 1 1 0 4.4A2.2 2.2 0 0 1 14 2zM4 5l2-1 3.5 4H14l5-3 1 1.7L15 11v3l3 3-1 5h-2l.7-4L11 15l-2 3H4v-2h4l2-4v-2H8z',
  work: 'M13 2l8 8-3 3-2.5-2.5L7 19a2 2 0 0 1-3-3l8.5-8.5L10 5z', fortress: 'M3 4h4v3h3V4h4v3h3V4h4v17h-6v-5a3 3 0 0 0-6 0v5H3z', people: 'M8 4a3.5 3.5 0 1 1 0 7 3.5 3.5 0 0 1 0-7zM16.5 5a3 3 0 1 1 0 6 3 3 0 0 1 0-6zM1 20c0-4 3-7 7-7s7 3 7 7zM16.5 20c0-2.6-.8-4.8-2.3-6.4 4-1.6 8.8.7 8.8 6.4z',
  you: 'M12 3a4 4 0 1 1 0 8 4 4 0 0 1 0-8zM4 21c0-5 3-8 8-8s8 3 8 8z', near: 'M12 2a10 10 0 1 1 0 20 10 10 0 0 1 0-20zm0 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14zm0 4a3 3 0 1 1 0 6 3 3 0 0 1 0-6z',
  trade: 'M7 3l-5 5 5 5V9.500h9v-3H7zm10 8v3.500H8v3h9V21l5-5z',
  rest: 'M2 5h2v8h7V8h7a4 4 0 0 1 4 4v7h-2v-3H4v3H2zM7.5 8a2 2 0 1 1 0 4 2 2 0 0 1 0-4z',
  map: 'M3 5l6-2 6 2 6-2v16l-6 2-6-2-6 2zm6 .5v11l6 2v-11z', all: 'M3 5h18v3H3zm0 5.5h18v3H3zM3 16h18v3H3z', settings: 'M4 6h9v2H4zm13 0h3v2h-3zM14 4h2v6h-2zM4 11h3v2H4zm7 0h9v2h-9zM8 9h2v6H8zm-4 7h9v2H4zm13 0h3v2h-3zm-3-2h2v6h-2z',
};
/** What of the page is seen: the picture with the story under it, or one of the two. */
const VIEWS = [['both', 'Both', 'The picture and the story'], ['picture', 'Picture', 'The picture alone, with the line to type in'], ['story', 'Story', 'The story alone, for a slow device or a screen reader']];
const LEAVES = /^(?:leave|leave (?:the )?game|quit|log ?(?:out|off))$/, REST = 'rest'; // the tab about leaving, where a game has one
const OWN_TABS = [{ id: 'map', name: 'Map' }, { id: 'near', name: 'Nearby' }, { id: 'all', name: 'Commands' }, { id: 'settings', name: 'Settings' }];
const GAUGES = { health: '#a3322b', hunger: '#a8762a', thirst: '#2f6f9c', blood: '#7c2036', stamina: '#5a7d3a' };

/** What a player typed that the page does by itself: {dance} or {tab}, else null. */
export function typedHere(text, tabs) {
  const line = text.trim().toLowerCase().replace(/\s+/g, ' '), dance = /^dance (.+)$/.exec(line);
  if (dance) return { dance: dance[1] };
  const tab = tabs.find(t => t.name.toLowerCase() === line) ?? (LEAVES.test(line) ? tabs.find(t => t.id === REST) : null);
  return tab ? { tab: tab.id } : null;
}

/** Whether a line of the chat belongs to a channel: it, or something in it, has one of the channel's classes. */
export const inChannel = (line, classes) => !classes || classes.some(name => line.querySelector(`.g-${name}`));

/**
 * kit: send(...inputs), click(id, event, button) and drag(id, {id} or {x, y}, event) with the keys held, under(event) of the picture, post(body), scene(), playing(), offered(id), lit() (presses that are on), commands(force), run(row), openMenu(aimed),
 * go(goal) walks to {name, x, y, storey}, leave() stops playing, row(e) puts a block in the story, around() and me() as typed commands take them, openKeys(), openTop(), inspect() for the character's own tile, focus(), tell(text), refit() after the picture changed its size, and scope() for the address of the game's pictures.
 */
export function createFrame(kit) {
  const $ = id => document.getElementById(id), body = document.body, book = $('book'), orbs = $('book-orbs'), panel = $('book-panel'), rows = [$('book-tabs'), $('book-tabs-2')];
  let kept = {};
  try { kept = JSON.parse(localStorage.getItem(KEPT)) ?? {}; } catch { /* storage is off */ }
  const keep = change => { Object.assign(kept, change); try { localStorage.setItem(KEPT, JSON.stringify(kept)); } catch { /* only for this visit then */ } };
  let game = { tabs: [] }, tab = '', told = null, status = null, sub = null, open = false, asked = '';
  let verbs = null, seek = '';
  let risk = '', sure = 0; // why this is a bad place to leave the character, and until when a second press leaves anyway
  const unfolded = new Set();

  const tabs = () => [...(game.tabs?.length ? game.tabs : [{ id: 'you', name: 'You' }]), ...(trade.on ? [{ id: 'trade', name: 'Trade' }] : []), ...OWN_TABS];
  const cols = () => kept.cols === WIDE || kept.cols === SQUARE ? kept.cols : small.matches ? SQUARE : WIDE;
  const mine = () => !game.tabs?.some(t => t.id === tab); // the page's own tab: the land has nothing to say about it
  const set = (part, value) => kit.send({ do: 'set', part, value });

  const place = createPlace({
    act: set, row: kit.row, around: kit.around, me: kit.me,
    menu(thing, from) { const box = from.getBoundingClientRect(); kit.openMenu({ hit: { id: thing.id, x: thing.x, y: thing.y }, at: [box.left, box.bottom] }); },
  });
  const map = createMap({
    scene: kit.scene, around: kit.around, me: kit.me, go: kit.go, tell: kit.tell,
    /** Asks for all the ground in sight once more. */
    again: () => sync(true),
    changed() { if (kept.on && tab === 'map' && !sub) render(); },
  });
  const view = () => VIEWS.some(([id]) => id === kept.view) ? kept.view : 'both';

  // --- What the land is told ------------------------------------------------------------

  /** Tells the land which tab is open and how wide the picture is, when it doesn't know. */
  function sync(again = false) {
    if (!kit.playing()) { asked = ''; return; }
    const now = kept.on ? `${mine() ? '' : tab}|${cols()}` : '';
    if (again ? !now : now === asked) return;
    asked = now;
    if (kept.on) kit.send({ do: 'panel', panel: mine() ? '' : tab }, { do: 'wide', on: cols() === WIDE ? 1 : 0 });
    else kit.send({ do: 'panel', panel: null }, { do: 'wide', on: 0 });
  }

  // --- Pictures ---------------------------------------------------------------------------

  const pictures = new Map(); // appearance -> {url, tone}, until the land starts over
  const paper = document.createElement('canvas');
  function picture(app) {
    if (pictures.has(app)) return pictures.get(app);
    const made = kit.scene()?.picture(app);
    if (!made) return { url: '', tone: '' };
    const size = Math.sqrt(made.rgba.length / 4);
    paper.width = paper.height = size;
    paper.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(made.rgba), size, size), 0, 0);
    const row = { url: paper.toDataURL(), tone: made.tone };
    pictures.set(app, row);
    return row;
  }
  const thing = app => { const { url } = picture(app); return url ? el('img', { src: url, alt: '', className: 'thing', draggable: false }) : null; };
  function tabIcon({ id, icon, name }) {
    if (ICONS[id] && !Array.isArray(icon)) return svg('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true' }, svg('path', { d: ICONS[id] }));
    if (!Array.isArray(icon)) return el('span', { textContent: name.slice(0, 2) });
    return el('img', { src: `/sprite/${kit.scope()}?source=${encodeURIComponent(icon[0])}&state=${encodeURIComponent(icon[1])}&dir=2`, alt: '', className: 'thing', draggable: false });
  }

  // --- Blocks a game builds its tabs from ----------------------------------------------------

  const button = (key, name, onclick, props = {}) => { const b = el('button', { type: 'button', textContent: name, onclick, ...props }); b.dataset.key = key; return b; };
  /** Buttons of which one can be on. options: [[value, name, what it does]]. */
  const choice = (part, options, on) => el('div', { className: 'set' }, ...options.map(([value, name, does]) => button(`${part}:${value}`, name ?? cap(value), () => set(part, value), { title: does ?? '', ariaPressed: String(value === on) })));
  const holding = (id, e) => { if (id) e.dataset.holds = id; return e; };
  const heading = text => text && el('h3', { textContent: cap(text) });
  const meter = (pct, low) => { const fill = el('i'); fill.style.width = `${Math.max(0, Math.min(100, pct))}%`; return el('div', { className: low ? 'meter low' : 'meter' }, fill); };
  /** A thing in a box: clicks, held keys and drags do to it what they do in the game, the other button opens its menu. rows: what that menu offers besides. */
  function itemButton(key, [id, app, name, count, held], more = {}, rows = null) {
    const hit = { id, hud: true }, label = count > 1 ? `${name} (${count})` : name;
    const b = button(key, '', event => kit.click(id, event), { title: label, ariaLabel: label, ...more });
    b.dataset.thing = id;
    b.append(thing(app) ?? el('span', { textContent: name }));
    if (count > 1) b.append(el('b', { textContent: count }));
    b.classList.toggle('held', Boolean(held));
    b.oncontextmenu = event => {
      event.preventDefault();
      if (lifted?.look) return; // a finger that is dragging it
      letGo();
      kit.openMenu({ hit, at: [event.clientX, event.clientY], more: rows });
    };
    b.onmousedown = event => { if (event.button === 1) event.preventDefault(); }; // or the page scrolls
    b.onauxclick = event => { if (event.button === 1) kit.click(id, event, 'middle'); };
    b.onpointerdown = event => lift(event, id, app);
    b.addEventListener('touchmove', event => { if (lifted?.free) event.preventDefault(); }, { passive: false }); // or the tab scrolls
    return b;
  }

  // --- Dragging a thing out of a box, onto another, a slot, a bag or the picture ------------------

  let lifted = null; // {id, app, at: where it was taken, pointer, touch, free: whether a move drags it, look: what follows the pointer once it moves}
  /** Takes a thing up. A mouse drags it at once. So does a finger, except in a tab that scrolls: there it rests on the thing for a moment first. */
  function lift(event, id, app) {
    if (event.button || !event.isPrimary) return;
    letGo();
    const touch = event.pointerType !== 'mouse';
    if (touch && event.target.hasPointerCapture?.(event.pointerId)) event.target.releasePointerCapture(event.pointerId); // so that it is seen over the picture
    const mine = lifted = { id, app, at: [event.clientX, event.clientY], pointer: event.pointerId, touch, free: !touch || panel.scrollHeight <= panel.clientHeight + 1 };
    if (!mine.free) setTimeout(() => { mine.free = true; }, LIFT_MS);
  }
  /** The number of what a box, a slot or a bag's part of a tab under an event stands for, or 0. */
  function boxAt(event) {
    const at = document.elementFromPoint(event.clientX, event.clientY);
    return Number(at?.closest('[data-holds]')?.dataset.holds ?? at?.closest('[data-thing]')?.dataset.thing) || 0;
  }
  const letGo = () => { const was = lifted; lifted = null; was?.look?.remove(); return was; };
  addEventListener('pointermove', event => {
    if (!lifted || event.pointerId !== lifted.pointer) return;
    if (!event.buttons) return letGo();
    if (!lifted.look) {
      if (Math.hypot(event.clientX - lifted.at[0], event.clientY - lifted.at[1]) <= SLOP) return;
      if (!lifted.free) return letGo();
      lifted.look = el('div', { className: lifted.touch ? 'lifted touch' : 'lifted' }, thing(lifted.app));
      body.append(lifted.look);
    }
    Object.assign(lifted.look.style, { left: `${event.clientX}px`, top: `${event.clientY}px` });
  });
  addEventListener('pointercancel', letGo);
  addEventListener('pointerup', event => {
    if (event.pointerId !== lifted?.pointer) return;
    const was = letGo();
    if (!was?.look) return;
    const box = boxAt(event), over = box ? { id: box } : kit.under(event);
    if (over && over.id !== was.id) kit.drag(was.id, over, event);
  });

  /** One part of the body figure, or several that go together. */
  function zone(key, drawn, label, { look = '', fill, pick, on } = {}) {
    const g = svg('g', { class: `${look}${drawn.every(part => FACE.has(part)) ? ' face' : ''}`, 'data-key': key, 'aria-label': label, ...(pick && { role: 'button', tabindex: 0, 'aria-pressed': on === undefined ? null : String(on) }) },
      svg('title', {}, label), ...drawn.map(part => svg('path', { d: BODY[part], class: 'part', style: fill ? `fill:${fill}` : null })));
    if (pick) {
      g.onclick = pick;
      g.onkeydown = event => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); event.stopPropagation(); pick(); } };
    }
    return g;
  }
  const figure = (box, zones, ...extra) => el('div', { className: 'doll' }, svg('svg', { viewBox: box, role: 'group', 'aria-label': 'Body' }, ...zones), ...extra);
  const drawnOf = parts => (parts ?? []).filter(part => BODY[part]);

  const DOLLS = {
    /** zones: [[zone, name, [parts of the figure]]]; on: where the character aims; any: the zone that means anywhere. */
    aim: ({ zones, on, any }) => figure('6 36 288 254', zones.map(([id, name, parts]) => zone(`aim:${id}`, drawnOf(parts), `Aim for the ${name}`, { look: id === on ? 'on' : '', on: id === on, pick: () => set('aim', id) })),
      any && button('aim:any', 'Anywhere', () => set('aim', any), { className: 'any', ariaPressed: String(on === any) })),
    /**
     * slots: [[slot, name, [x, y], [parts it covers], item or null, whether what is in hand goes there, hand, number]]. hand: 0, 1 for a hand and 2 for the one in use.
     * number: the slot's own, for what is dropped on it. A click on a thing uses what is in hand on it, as in the game; its menu takes it off.
     */
    worn: ({ slots }) => {
      const over = Object.fromEntries(PARTS.map(part => [part, slots.filter(([, , , parts, item]) => item && parts?.includes(part)).at(-1)]));
      return figure('0 0 300 290', PARTS.map(part => {
        const top = over[part];
        return zone(`body:${part}`, [part], top ? `Take off ${top[4][2]}` : `${cap(part)}, bare`, top ? { fill: picture(top[4][1]).tone, pick: () => set('wear', top[0]) } : {});
      }), ...slots.map(([slot, name, [x, y], , item, fits, hand, number]) => {
        const place = { left: `${x / 3}%`, top: `${y / 2.9}%` };
        let e;
        if (item) {
          const rows = hand === undefined || hand === 2 ? null : [{ id: '__slot__', text: hand ? 'Use this hand' : 'Take off', custom: () => set('wear', slot) }];
          e = itemButton(`slot:${slot}`, item, { className: 'slot full', ariaLabel: `${name}: ${item[2]}`, title: `${name}: ${item[2]}` }, rows);
        } else if (hand === 1) e = button(`slot:${slot}`, name, () => set('wear', slot), { className: 'slot', ariaLabel: `${name}: use this hand`, title: 'Use this hand' });
        else if (fits) e = button(`slot:${slot}`, 'Here', () => set('wear', slot), { className: 'slot here', ariaLabel: `${name}: put on here` });
        else e = el('div', { className: hand === 2 ? 'slot held' : 'slot', textContent: name });
        if (!item && number) e.dataset.thing = number;
        Object.assign(e.style, place);
        return e;
      }));
    },
    /** zones: [[zone, name, [parts], hurt from 0 to 100, what is wrong or '', whether it is bandaged]]; on: the one looked at. */
    body: ({ zones, on }) => figure('6 36 288 254', zones.map(([id, name, parts, hurt, wrong, bound]) => zone(`check:${id}`, drawnOf(parts), wrong ? `${cap(name)}: ${wrong}` : `${cap(name)}, unhurt`,
      { look: `${id === on ? 'sel' : ''}${bound ? ' bound' : ''}`, on: id === on, fill: hurt > 0 ? `color-mix(in srgb, #b3261a ${Math.round(25 + Math.min(100, hurt) * 0.7)}%, #1b1611)` : null, pick: () => set('check', id) }))),
  };

  const BLOCKS = {
    title: ({ text }) => heading(text),
    text: ({ text }) => el('p', { textContent: text }),
    note: ({ text }) => el('p', { className: 'note', textContent: text }),
    set: ({ title, part, options, on }) => el('section', {}, heading(title), choice(part, options, on)),
    /** A thing to do: `part` and `value` as page_act() takes them. */
    act: ({ text, part, value }) => button(`${part}:${value}`, text, () => set(part, value), { className: 'go' }),
    /** Walks to a place the character knows, over ground they have seen. to: {name, x, y, storey}. */
    go: ({ text, to }) => button(`go:${to.name}`, text, () => kit.go(to), { className: 'go' }),
    /** Lets go of the character. In danger it asks once more. */
    leave: ({ text }) => button('leave', risk && Date.now() < sure ? 'Leave anyway' : text, () => kit.leave(), { className: 'go' }),
    /** rows: [[name, value]]. */
    facts: ({ title, rows }) => el('section', {}, heading(title), el('dl', { className: 'facts' }, ...rows.map(([name, value]) => el('div', {}, el('dt', { textContent: name }), el('dd', { textContent: value }))))),
    meter: ({ title, value, text, low }) => el('section', { className: 'cond' }, heading(title), meter(value, low), text && el('p', { textContent: text })),
    /** items: [[number, appearance, name, count, held]]; places: how many there are; id: the bag's own number, for what is dropped there; free: the numbers of the empty places, where each is a slot of its own. */
    bag: ({ title, items, places = 0, note, id, free = [] }) => holding(id, el('section', {}, heading(title), el('div', { className: 'grid' }, ...items.map(item => itemButton(`item:${item[0]}`, item)), ...Array.from({ length: Math.max(0, Math.min(40, places) - items.length) }, (_, i) => holding(free[i], el('div', { className: 'space' })))), note && el('p', { className: 'note', textContent: note }))),
    doll: block => DOLLS[block.use]?.(block),
    /** Blocks beside each other where there is room. */
    beside: ({ blocks }) => el('div', { className: 'beside' }, ...blocks.map(list => el('div', {}, ...list.map(draw)))),
    status: () => statusBlock(),
    /** The buttons for the page's keys, by group. */
    presses: ({ title, groups, ids }) => {
      const found = ACTIONS.filter(a => (ids ? ids.includes(a.id) : groups.includes(a.group)) && kit.offered(a.id)), lit = kit.lit();
      return found.length ? el('section', {}, heading(title), el('div', { className: 'set' }, ...found.map(a => {
        const b = button(`press:${a.id}`, a.name || PHONE_NAMES[a.id] || cap(a.id), () => kit.send({ do: 'press', key: a.id }), { title: a.does });
        b.dataset.lit = a.id;
        if (lit.has(a.id)) b.ariaPressed = 'true';
        const key = kit.keyOf(a.id);
        if (key) b.append(el('kbd', { textContent: shown(key) }));
        return b;
      }))) : null;
    },
    /** The character's commands of these topics, folded when there are several. */
    commands: ({ topics: wanted }) => {
      const found = groups().filter(([name]) => wanted.includes(name));
      return found.length === 1 ? el('section', {}, heading(found[0][0]), list(found[0][1])) : el('section', { className: 'folds' }, ...found.map(([name, rows]) => fold(name, rows)));
    },
    /** Opens the menu of dances; on: the one that is danced now. */
    dances: ({ on }) => el('section', {}, heading('Dances'), el('div', { className: 'set' }, button('dances', on ? `Dancing: ${cap(on)}` : 'Choose a dance', () => showDances()), on && button('dance:', 'Stop dancing', () => set('dance', '')))),
  };
  const draw = block => { try { return BLOCKS[block.kind]?.(block) ?? null; } catch (error) { console.error('A block of a tab could not be drawn:', block.kind, error); return null; } };

  // --- Commands -----------------------------------------------------------------------------

  const groups = () => {
    if (!verbs) { ask(); return []; }
    return topics(verbs.tabs, verbs.items);
  };
  let asking = false;
  async function ask() {
    if (asking || !kit.playing()) return;
    asking = true;
    verbs = await kit.commands() ?? { tabs: {}, items: [] };
    asking = false;
    render();
  }
  const list = found => el('div', { className: 'commands' }, ...found.map(row => button(`verb:${row.itemId ?? ''}:${row.id}`, row.name, () => kit.run(row))));
  function fold(name, found) {
    const e = el('details', { open: unfolded.has(name) }, el('summary', { textContent: `${name} (${found.length})` }), list(found));
    e.ontoggle = () => { if (e.open) unfolded.add(name); else unfolded.delete(name); };
    return e;
  }
  function allCommands() {
    const find = el('input', { type: 'search', placeholder: 'Find a command', ariaLabel: 'Find a command', value: seek }), found = el('div', { className: 'folds' });
    find.dataset.key = 'find';
    const show = () => {
      const want = seek.trim().toLowerCase(), all = groups();
      if (!want) return found.replaceChildren(...all.map(([name, rows]) => fold(name, rows)));
      const seen = new Set(), hits = all.flatMap(([, rows]) => rows).filter(row => row.name.toLowerCase().includes(want) && !seen.has(`${row.itemId ?? ''}${row.id}`) && seen.add(`${row.itemId ?? ''}${row.id}`));
      found.replaceChildren(hits.length ? list(hits) : el('p', { textContent: verbs ? 'No command has that in its name.' : 'Looking up your commands.' }));
    };
    find.oninput = () => { seek = find.value; show(); };
    show();
    return [find, found];
  }

  /** A trade has a tab of its own while it goes on. */
  const trade = createTrade({ send: input => kit.send(input), tell: kit.tell, changed() { if (kept.on && tab === 'trade' && !sub) render(); }, el, button, itemButton });
  let before = ''; // the tab that was open when the trade began

  // --- The page's own tabs ----------------------------------------------------------------------

  function statusBlock() {
    const view = formatStatusSnapshot(status);
    if (!view) return null;
    return el('section', {}, heading(view.name), el('p', { textContent: [view.condition, ...view.flags].join(', ') }), BLOCKS.facts({ rows: view.rows.map(row => [row.label, row.value]) }));
  }
  /** Brings a part of the plain page into the panel. It keeps working as it did. */
  function borrowed(id) { return el('div', { className: 'borrowed' }, $(id)); }
  /** Puts the borrowed parts back, before they would be thrown away with the panel. */
  function giveBack() { const tile = $('inspector-tile'); if (tile && !$('inspector-panel').contains(tile)) $('inspector-panel').append(tile); }
  function settings() {
    const slider = (id, name) => {
      const from = $(id), e = el('input', { type: 'range', min: from.min, max: from.max, step: from.step, value: from.value });
      e.oninput = () => { from.value = e.value; from.oninput?.(new Event('input')); };
      return el('label', {}, el('span', { textContent: name }), e);
    };
    const toggle = (id, name) => { const from = $(id); return from && !from.hidden && button(`toggle:${id}`, name, () => { from.click(); render(); }, { ariaPressed: from.getAttribute('aria-pressed') }); };
    return [
      heading('Show'), el('div', { className: 'set' }, ...viewButtons()),
      heading('Picture'),
      el('div', { className: 'set' }, ...[[0, 'Fit the window'], [WIDE, '21 x 15 tiles'], [SQUARE, '15 x 15 tiles']].map(([value, name]) => button(`cols:${value}`, name, () => { keep({ cols: value }); sync(); render(); }, { ariaPressed: String((kept.cols || 0) === value) })), toggle('tilt', 'Tilted view')),
      small.matches ? null : el('p', { className: 'note', textContent: 'Drag the bars beside and under the picture to change its size. A double click puts them back.' }),
      heading('Walking'), el('div', { className: 'set' }, toggle('click-walk', 'Click to walk'), toggle('touch-toggle', 'Walking buttons')),
      heading('Sound'), slider('volume', 'Sound'), slider('music-volume', 'Music'),
      heading('This page'), el('div', { className: 'set' }, button('keys', 'Keys', () => kit.openKeys()), button('top', 'Characters and voice', () => kit.openTop()), button('old', 'Old page', () => turn(false))),
    ];
  }

  // --- Dances --------------------------------------------------------------------------------------

  const dances = { all: null, group: '', shown: '', since: 0, steps: new Map(), pieces: new Map(), loop: 0, wait: 0 };
  async function showDances() {
    sub = 'dances';
    if (!dances.all) {
      const answer = await kit.post({ op: 'dances' });
      if (answer.error) { sub = null; return kit.tell(answer.message); }
      if (!answer.groups?.length) { sub = null; return kit.tell('There are no dances here.'); }
      dances.all = answer;
      dances.group = answer.groups[0][0];
      look(answer.groups[0][2][0]);
    }
    dances.pieces.clear(); // they may have changed clothes
    render();
  }
  /** Shows a dance in the preview. */
  async function look(name) {
    if (dances.shown !== name) dances.since = performance.now();
    dances.shown = name;
    const title = panel.querySelector('.show h3');
    if (title) title.textContent = cap(name);
    for (const b of panel.querySelectorAll('[data-dance]')) b.toggleAttribute('data-shown', b.dataset.dance === name);
    if (!dances.steps.has(name)) {
      const answer = await kit.post({ op: 'dances', name });
      if (Array.isArray(answer.steps) && answer.steps.length) dances.steps.set(name, answer.steps);
      if (dances.shown === name) dances.since = performance.now();
    }
    play();
  }
  /** The character's own picture from one side, cut into limbs. */
  function pieces(facing) {
    if (dances.pieces.has(facing)) return dances.pieces.get(facing);
    const scene = kit.scene(), { masks, joints } = dances.all, size = joints?.size ?? 32, fill = joints?.fill ?? 4;
    if (!scene?.me || !scene.masksOf(masks)) return null;
    const limbs = scene.limbs.get(scene.me), app = scene.appSince.get(scene.me)?.app;
    const made = scene.dress(limbs?.look ?? [app, 0, 0], { facing, masks: limbs?.masks ?? masks, size, fill }), out = {};
    for (const [part, rgba] of Object.entries(made)) {
      const c = out[part] = el('canvas', { width: size, height: size });
      c.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(rgba), size, size), 0, 0);
    }
    dances.pieces.set(facing, out);
    return out;
  }
  function play() { if (!dances.loop) dances.loop = requestAnimationFrame(moment); }
  function moment(now) {
    dances.loop = 0;
    const canvas = panel.querySelector('.show canvas'), steps = dances.steps.get(dances.shown);
    if (!canvas || !steps || !kept.on) return;
    const size = dances.all.joints?.size ?? 32, wide = size * 1.9, w = Math.round(canvas.clientWidth * devicePixelRatio), h = Math.round(w * 58 / 60);
    if (w && canvas.width !== w) Object.assign(canvas, { width: w, height: h });
    const at = poseAt(steps, still.matches ? steps[0][0] : (now - dances.since) / (dances.all.beat || 400)), cutUp = w && pieces(ORDER[at.facing] ? at.facing : SOUTH);
    if (cutUp) paintDance(canvas, cutUp, at, wide, dances.all.joints);
    if (!still.matches || !cutUp) play();
  }
  function danceMenu() {
    const group = dances.all.groups.find(([name]) => name === dances.group) ?? dances.all.groups[0], hover = matchMedia('(hover: hover)').matches;
    const pick = name => { dances.group = name; look(dances.all.groups.find(g => g[0] === name)[2][0]); render(); };
    const kinds = dances.all.groups.length > 1 && (small.matches
      ? el('select', { ariaLabel: 'Kind of dance', onchange: event => pick(event.target.value) }, ...dances.all.groups.map(([name]) => el('option', { textContent: name, selected: name === group[0] })))
      : el('div', { className: 'set kinds', role: 'group', ariaLabel: 'Kind of dance' }, ...dances.all.groups.map(([name]) => button(`kind:${name}`, name, () => pick(name), { ariaPressed: String(name === group[0]) }))));
    const canvas = el('canvas', { role: 'img', ariaLabel: 'Preview of the dance' });
    return [
      el('div', { className: 'show' }, canvas, el('div', {}, el('h3', { textContent: cap(dances.shown) }), button('dance!', 'Dance this', () => set('dance', dances.shown), { className: 'go' }), button('dance:', 'Stop dancing', () => set('dance', '')), el('p', { className: 'note', textContent: hover ? 'Point at a name to see it, click it to dance.' : 'Tap a name to see it.' }))),
      kinds, group[1] && el('p', { className: 'note', textContent: group[1] }),
      el('div', { className: 'set' }, ...group[2].map(name => {
        const b = button(`dance:${name}`, cap(name), event => { if (event.pointerType === 'touch') look(name); else set('dance', name); });
        b.dataset.dance = name;
        b.toggleAttribute('data-shown', name === dances.shown);
        // Only where the pointer rests: crossing the list asks for nothing.
        b.onpointerenter = event => { if (event.pointerType !== 'touch') { clearTimeout(dances.wait); dances.wait = setTimeout(() => look(name), 90); } };
        b.onpointerleave = () => clearTimeout(dances.wait);
        b.onfocus = () => { if (b.matches(':focus-visible')) look(name); };
        return b;
      })),
    ];
  }

  // --- Drawing it all -----------------------------------------------------------------------------------

  function renderTabs() {
    const all = tabs(), half = Math.ceil(all.length / 2), lay = all.length > 6 ? [all.slice(0, half), all.slice(half)] : [all, []];
    rows.forEach((row, i) => {
      row.hidden = !lay[i].length;
      row.style.setProperty('--n', lay[0].length);
      row.replaceChildren(...lay[i].map(t => {
        const n = all.indexOf(t) + 1, b = el('button', { type: 'button', role: 'tab', title: n < 10 ? `${t.name} (Alt+${n})` : t.name, ariaLabel: t.name, ariaSelected: String(t.id === tab && (open || !small.matches)), onclick: () => show(t.id, true) }, tabIcon(t));
        b.dataset.tab = t.id;
        return b;
      }));
    });
  }
  function content() {
    if (sub === 'dances' && dances.all) return danceMenu();
    if (tab === 'near') return [el('div', { className: 'set' }, button('inspect', 'Inspect', () => kit.inspect(), { title: 'What lies on your own tile' })), borrowed('inspector-tile')];
    if (tab === 'map') return map.content(button);
    if (tab === 'trade') return trade.content();
    if (tab === 'all') return allCommands();
    if (tab === 'settings') return settings();
    if (tab === 'you') return [statusBlock(), BLOCKS.presses({ title: 'Hands', groups: ['Hands', 'Bags'] }), BLOCKS.presses({ title: 'Moving', groups: ['Moving'] }), BLOCKS.presses({ title: 'Fighting', groups: ['Fighting'] })];
    return told?.id === tab ? told.blocks.map(draw) : [];
  }
  let drawn = '';
  function render() {
    if (!kept.on) return;
    const focus = document.activeElement, key = panel.contains(focus) ? focus.dataset?.key : null, at = `${tab}/${sub ?? ''}`, scroll = drawn === at ? panel.scrollTop : 0, from = focus?.selectionStart;
    giveBack();
    const name = tabs().find(t => t.id === tab)?.name ?? '';
    const head = el('h2', {}, sub && button('back', 'Back', () => { sub = null; render(); }), sub ? 'Dances' : name);
    panel.replaceChildren(head, ...content().filter(Boolean));
    panel.scrollTop = scroll;
    drawn = at;
    if (key) {
      const again = panel.querySelector(`[data-key="${CSS.escape(key)}"]`);
      again?.focus({ preventScroll: true });
      if (again?.tagName === 'INPUT' && from !== null && again.type === 'search') again.setSelectionRange(from, from);
    }
    if (sub) play();
  }
  function renderOrbs() {
    const bars = formatStatusSnapshot(status)?.bars ?? [];
    orbs.replaceChildren(...bars.map(({ key, label, value, pct, tone }) => {
      const orb = el('i', { textContent: pct });
      orb.style.background = `linear-gradient(to top, ${GAUGES[key] ?? '#6a5f3a'} ${pct}%, #1b1611 ${pct}%)`;
      return el('div', { className: `orb ${tone}`, title: `${label}: ${value}` }, orb, el('span', { textContent: label }));
    }));
    orbs.hidden = !bars.length;
  }
  /** Goes to a tab. toggle: on a small screen, pressing the open tab again shows the story. */
  function show(id, toggle = false) {
    if (!tabs().some(t => t.id === id)) return;
    if (toggle && small.matches && open && tab === id && !sub) open = false; else open = true;
    if (tab !== id) told = null;
    tab = id;
    sub = null;
    body.classList.toggle('book-open', open);
    renderTabs();
    render();
    sync();
  }

  // --- The story --------------------------------------------------------------------------------------------

  const log = $('log'), channels = $('channels');
  let filter = '';
  const classesOf = () => (game.channels ?? DEFAULT_CHANNELS).find(([name]) => name === filter)?.[1];
  /** Shows the picture, the story or both. */
  function lookAt(id) {
    keep({ view: id });
    views();
    render();
    size();
    log.scrollTop = log.scrollHeight;
    kit.focus();
  }
  const viewButtons = () => VIEWS.map(([id, name, does]) => button(`view:${id}`, name, () => lookAt(id), { title: does, ariaPressed: String(id === view()) }));
  function views() {
    for (const [id] of VIEWS) body.classList.toggle(`only-${id}`, Boolean(kept.on) && id === view());
    $('views').replaceChildren(...viewButtons());
    $('place').hidden = !kept.on || view() !== 'story';
    place.render(true);
  }
  const sift = line => { line.hidden = Boolean(kept.on) && !inChannel(line, classesOf()); };
  function renderChannels() {
    const all = [['All'], ...(game.channels ?? DEFAULT_CHANNELS)];
    if (!all.some(([name]) => name === filter)) filter = '';
    channels.replaceChildren(...all.map(([name]) => {
      const value = name === 'All' ? '' : name;
      return el('button', { type: 'button', textContent: name, ariaPressed: String(value === filter), onclick: () => { filter = value; renderChannels(); [...log.children].forEach(sift); log.scrollTop = log.scrollHeight; } });
    }));
  }

  // --- Its size --------------------------------------------------------------------------------------------------

  const main = $('live');
  function size() {
    main.style.setProperty('--book', `${Math.max(270, Math.min(kept.book || 320, innerWidth - 340))}px`);
    main.style.setProperty('--story', `${Math.max(120, Math.min(kept.story || Math.max(170, innerHeight * 0.27), innerHeight - 260))}px`);
    kit.refit();
    map.paint();
  }
  function bar(id, name, measure) {
    const e = $(id);
    e.onpointerdown = event => { e.setPointerCapture(event.pointerId); event.preventDefault(); e.onpointermove = move => { keep({ [name]: Math.round(measure(move)) }); size(); }; };
    e.onpointerup = e.onpointercancel = () => { e.onpointermove = null; };
    e.ondblclick = () => { keep({ [name]: 0 }); size(); };
    e.onkeydown = event => {
      const step = { ArrowLeft: 24, ArrowUp: 24, ArrowRight: -24, ArrowDown: -24 }[event.key];
      if (!step) return;
      event.preventDefault();
      event.stopPropagation();
      keep({ [name]: parseFloat(getComputedStyle(main).getPropertyValue(`--${name}`)) + step });
      size();
    };
  }
  bar('split-side', 'book', event => innerWidth - event.clientX - 5);
  bar('split-story', 'story', event => innerHeight - event.clientY - 5);
  addEventListener('resize', () => { if (kept.on) size(); });
  small.addEventListener('change', () => { if (kept.on) { renderTabs(); render(); sync(); size(); } });

  // --- Turning it on and off ------------------------------------------------------------------------------------------

  const turnButton = $('new-page');
  function turn(on) {
    keep({ on });
    body.classList.toggle('framed', on);
    body.classList.toggle('book-open', on && open);
    book.hidden = $('story-bar').hidden = !on;
    views();
    turnButton.setAttribute('aria-pressed', String(on));
    if (on) {
      if (!tabs().some(t => t.id === tab)) tab = tabs()[0].id;
      renderTabs();
      renderOrbs();
      renderChannels();
      render();
      size();
    } else {
      giveBack();
      panel.replaceChildren();
      main.style.removeProperty('--book');
      kit.refit();
    }
    [...log.children].forEach(sift);
    kit.scene()?.sift();
    kit.turned(on);
    sync();
  }
  // A mouse goes back to the game, so that the keys walk again.
  book.addEventListener('click', event => { if (event.detail && matchMedia('(pointer: fine)').matches && event.target.closest('button, [role="button"]') && !document.querySelector('dialog[open]')) kit.focus(); });
  turnButton.onclick = () => { turn(!kept.on); kit.focus(); };
  addEventListener('keydown', event => {
    if (!kept.on || !kit.playing() || !event.altKey || event.ctrlKey || event.metaKey || !/^Digit[1-9]$/.test(event.code) || document.querySelector('dialog[open]')) return;
    const t = tabs()[Number(event.code.slice(5)) - 1];
    if (t) { event.preventDefault(); show(t.id, true); }
  });

  return {
    get on() { return Boolean(kept.on); },
    /** Whether the character may be left now. In danger only the second time within some seconds; the first tells why. */
    mayLeave() {
      if (!kept.on || !risk || Date.now() < sure) { sure = 0; return true; }
      sure = Date.now() + SURE_FOR;
      setTimeout(() => { if (tab === REST) render(); }, SURE_FOR + 50);
      kit.tell(`${risk} Leave once more to go anyway.`);
      show(REST);
      render();
      return false;
    },
    /** Once the rest of the page stands. */
    start() { turn(Boolean(kept.on)); },
    /** Takes the play part of a frame. news may be missing. */
    hear(frame, news) {
      if (frame.reset) { pictures.clear(); dances.pieces.clear(); }
      if (news?.status) { status = news.status; if (kept.on) { renderOrbs(); if (tab === 'you') render(); } }
      if (news?.frame) {
        game = { ...news.frame, tabs: news.frame.tabs ?? [] };
        for (const [name, colour] of Object.entries(game.theme ?? {})) if (/^--[a-z]+$/.test(name)) main.style.setProperty(`--pg${name.slice(1)}`, colour);
        if (!tabs().some(t => t.id === tab) || tab === 'you') tab = tabs()[0].id;
        if (kept.on) { renderTabs(); renderChannels(); render(); }
      }
      if (news?.panel) {
        told = news.panel;
        const danced = told.blocks.flatMap(b => b.blocks?.flat() ?? [b]).find(b => b.kind === 'dances');
        if (danced) dances.on = danced.on;
        if (told.id === tab && !sub) render();
      }
      if (news && 'risk' in news) risk = news.risk;
      if (news && 'trade' in news) {
        const turned = trade.hear(news.trade);
        if (turned > 0) before = tab;
        if (!kept.on) { if (turned < 0 && tab === 'trade') tab = before; } else if (turned) { if (turned > 0) show('trade'); else if (tab === 'trade') show(tabs().some(t => t.id === before) ? before : tabs()[0].id); else renderTabs(); } else if (tab === 'trade' && !sub) render();
      }
      if (kept.on && news?.on) { const lit = kit.lit(); for (const b of panel.querySelectorAll('[data-lit]')) if (b.ariaPressed !== null || lit.has(b.dataset.lit)) b.ariaPressed = String(lit.has(b.dataset.lit)); }
      if (kept.on) { place.hear(news, view() === 'story'); map.hear(news); }
      sync(Boolean(frame.reset));
    },
    /** What of a tab a drag from the picture was let go over. */
    boxAt: event => kept.on ? boxAt(event) : 0,
    /** The ground the character has seen, for typed commands. */
    get map() { return kept.on ? map : null; },
    /** The place in words, and what typed commands may name of it. */
    look: () => place.look(),
    get ways() { return kept.on ? place.ways : []; },
    get details() { return kept.on ? place.details : []; },
    /** A line came into the chat. */
    line(row) { if (kept.on) sift(row); },
    /** Does what was typed when that is the page's own business. */
    typed(text) {
      if (kept.on && trade.typed(text)) return true;
      const what = kept.on && typedHere(text, tabs());
      if (!what) return false;
      if (what.dance) set('dance', what.dance === 'stop' ? '' : what.dance); else show(what.tab);
      return true;
    },
    /** Whether a tab has a button for this part of the HUD. With only the page's own tabs the stance has none. */
    covers: name => Boolean(kept.on) && (Boolean(game.tabs?.length) || !name.startsWith('combat stance')),
    /** Opens the tab of what lies on a tile. */
    nearby() { if (kept.on && !(tab === 'near' && open)) show('near'); },
    /** Puts away what belonged to a character. */
    quiet() { trade.quiet(); risk = ''; sure = 0; place.quiet(); map.quiet(); verbs = null; told = null; status = null; sub = null; asked = ''; dances.all = null; dances.steps.clear(); dances.pieces.clear(); pictures.clear(); game = { tabs: [] }; if (kept.on) { tab = tabs()[0].id; renderOrbs(); renderTabs(); render(); } },
    /** The commands may be others now. */
    forget() { verbs = null; },
  };
}
const DEFAULT_CHANNELS = [['Speech', ['say', 'emote', 'name']], ['Radio', ['radio', 'blueradio', 'redradio']], ['OOC', ['ooc', 'looc', 'everyone', 'deadsay']]];
