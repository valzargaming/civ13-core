// The place the character is in, in words: its name and text and the ways on come from the game (page_place() of
// /datum/discord_activity), who and what is about from the picture the page has, so the words never tell more than it shows.
import { apart, side } from './orders.js';

const cap = text => { const s = String(text ?? ''); return s ? s[0].toUpperCase() + s.slice(1) : ''; };
/** How many different things are named before the rest is only counted. */
export const MOST_THINGS = 12;
/** How long after coming to a place it is told, in milliseconds, and how long after waking up in one: eyes take a while to get used to the dark. */
const SETTLE = 700, WAKE = 4000;

/**
 * Who and what is about, the nearest first and things of one name together: {people, things}, each [{id, name, count, x, y}].
 * things: as scene.around() gives them; beings: the numbers of those that live.
 */
export function about(things, beings) {
  const living = new Set(beings), people = new Map(), rest = new Map();
  for (const { id, name, x, y } of things) {
    if (!id) continue;
    const list = living.has(id) ? people : rest, key = name.trim().toLowerCase(), had = list.get(key);
    if (had) had.count++; else list.set(key, { id, name: name.trim(), count: 1, x, y });
  }
  return { people: [...people.values()], things: [...rest.values()] };
}

/** What changed about who is near, in words: somebody came into sight or came close. before and now: number -> {name, x, y}; was and me: where the character stood and stands. */
export function stirrings(before, now, was, me, most = 3) {
  const out = [];
  for (const [id, one] of now) {
    const had = before.get(id), far = apart(me, one);
    if (!had) out.push([far, `${cap(one.name)} comes into sight, ${side(me, one)}.`]);
    else if (far <= 1 && apart(was, had) > 1 && apart(had, one)) out.push([far, `${cap(one.name)} comes up to you.`]); // not when the character walked up
  }
  out.sort((a, b) => a[0] - b[0]);
  return out.length > most ? [...out.slice(0, most - 1).map(row => row[1]), `${out.length - most + 1} more come into sight.`] : out.map(row => row[1]);
}

/** kit: act(part, value) for a way or a detail, menu(thing, button) opens what can be done with a thing, around(), me(), row(e) puts a block in the story. */
export function createPlace(kit) {
  const el = (tag, props = {}, ...inside) => { const e = Object.assign(document.createElement(tag), props); e.append(...inside.filter(Boolean)); return e; };
  let place = null, beings = [], shown = '', due = 0, near = null, stood = null, telling = 0, all = false, drawn = '';
  const read = new Set(); // places whose text was read on this visit

  const link = (key, name, onclick) => { const b = el('button', { type: 'button', className: 'link', textContent: name, onclick }); b.dataset.key = key; return b; };
  const thing = (row, where) => el('span', {}, link(`thing:${row.name}`, row.count > 1 ? `${row.name} (${row.count})` : row.name, event => kit.menu(row, event.currentTarget)), where && el('small', { textContent: ` ${side(kit.me(), row)}` }));
  const listed = (title, items) => items.length ? el('p', { className: 'listed' }, el('b', { textContent: `${title}: ` }), ...items.flatMap((item, i) => i ? [', ', item] : [item])) : null;
  /** The parts of a place. brief: only its name, the ways on and who is about; where: with how far everything is. */
  function parts({ brief = false, where = false, rest = false } = {}) {
    const { people, things } = about(place?.unseen ? [] : kit.around(), beings), ways = place?.ways ?? [], details = place?.details ?? [], few = rest ? things : things.slice(0, MOST_THINGS);
    const names = few.map(row => thing(row, where));
    if (things.length > few.length) names.push(where ? link('rest', `${things.length - few.length} more`, () => { all = true; render(true); }) : el('span', { textContent: `${things.length - few.length} more` }));
    return [
      place?.name && el(where ? 'h2' : 'b', { textContent: cap(place.name) }),
      !brief && place?.text && el('p', { textContent: place.text }),
      place?.note && el('p', { className: 'note', textContent: place.note }),
      !brief && listed('Look closer at', details.map(name => link(`detail:${name}`, name, () => kit.act('detail', name)))),
      listed('Ways on', ways.map(([key, name]) => link(`way:${key}`, name, () => kit.act('way', key)))),
      listed('About you', people.map(row => thing(row, where))),
      !brief && listed('You see', names),
    ].filter(Boolean);
  }
  /** Tells the place in the story. */
  function tell(options) {
    const found = parts(options);
    kit.row(el('div', { className: 'g-place' }, ...found.length ? found : [el('p', { textContent: 'You can\'t make anything out.' })]));
  }
  const pane = document.getElementById('place');
  /** Draws the place over the story, when the story is all there is to see. */
  function render(force = false) {
    if (!pane || pane.hidden) return;
    const now = JSON.stringify([place, about(place?.unseen ? [] : kit.around(), beings), kit.me().x, kit.me().y]);
    if (!force && now === drawn) return;
    drawn = now;
    const key = pane.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const log = document.getElementById('log'), last = log && log.scrollHeight - log.scrollTop - log.clientHeight < 40;
    pane.replaceChildren(...parts({ where: true, rest: all }));
    if (last) log.scrollTop = log.scrollHeight; // a longer place takes room from the story
    if (key) pane.querySelector(`[data-key="${CSS.escape(key)}"]`)?.focus({ preventScroll: true });
  }
  return {
    get ways() { return (place?.ways ?? []).map(([key, name]) => ({ way: key, name })); },
    get details() { return place?.details ?? []; },
    /** What the game says is new. only: the story is all there is to see, so it also tells who comes. */
    hear(news, only) {
      if (!only && !news?.beings && !news?.place) { near = null; return; }
      let fresh = false; // a new place was told with everybody in it
      if (news?.beings) beings = news.beings;
      if (news?.place) {
        const next = Array.isArray(news.place) ? null : news.place, woke = !place || place.unseen;
        place = next;
        if (next && next.id !== shown) {
          shown = next.id;
          fresh = true;
          all = false;
          clearTimeout(telling);
          telling = setTimeout(() => { // once the picture and the ways on have caught up
            telling = 0;
            if (place?.id !== next.id) return;
            tell({ brief: read.has(next.id) });
            read.add(next.id);
          }, woke && !next.unseen ? WAKE : SETTLE);
        }
      }
      const seen = new Map(kit.around().filter(row => beings.includes(row.id)).map(row => [row.id, row])), me = kit.me();
      if (only && near && !fresh && !telling) for (const text of stirrings(near, seen, stood, me)) kit.row(el('span', { className: 'g-notice', textContent: text }));
      near = only ? seen : null;
      stood = me;
      if (only) due ||= setTimeout(() => { due = 0; render(); }, 300);
    },
    render,
    /** The whole place once more, for somebody who looks. */
    look() { tell(); },
    quiet() { clearTimeout(telling); telling = 0; place = null; beings = []; shown = ''; near = null; all = false; drawn = ''; read.clear(); pane?.replaceChildren(); },
  };
}
