// Typed commands aimed at a thing, such as "take axe", "chop 2.oak", "north 3" or "take stick; take flint".
// The page finds the thing among what the character sees or carries, walks up to it and does what a click or the
// menu would do, so a typed command can do nothing that a click can't.

import { leg } from './map.js';

/** Lower case without accents, so that "tosid" finds Tosîd. */
const plain = text => String(text ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[-\s]+/g, ' ').trim();
export const MOST = 5; // commands in one line

const WAYS = { north: 1, south: 2, east: 4, west: 8, northeast: 5, northwest: 9, southeast: 6, southwest: 10 };
const SHORT = { n: 'north', s: 'south', e: 'east', w: 'west', ne: 'northeast', nw: 'northwest', se: 'southeast', sw: 'southwest' };
const FAR = 30; // steps of a walk without a number: until something is in the way
const words = text => text.split(',').map(w => w.trim());
/** What a word means: how the command is done, and whether it is for a thing around ("near"), a carried one ("mine") or either. */
const VERBS = new Map(Object.entries({
  go: ['near', 'go to, go, walk to, walk, approach'],
  look: ['any', 'examine, look at, look, inspect, x'],
  take: ['near', 'take, get, pick up'],
  use: ['any', 'use, open, close, chop, cut, mine, dig, pick, gather, fill, light, study, sit on, climb, touch, tap, knock on, fix, repair, build, harvest, plant, water, milk, shear, cook, talk to, talk'],
  swallow: ['any', 'eat, drink from, drink'],
  hit: ['near', 'attack, hit, strike, punch, stab, kill'],
  shoot: ['near', 'shoot at, shoot, fire at'],
  throw: ['mine', 'throw'],
  put: ['mine', 'put, insert'],
  give: ['mine', 'give, offer, hand'],
  hold: ['mine', 'hold, wield, take out, draw'],
  drop: ['mine', 'drop, put down'],
  wear: ['mine', 'wear, put on'],
  strip: ['mine', 'take off, remove'],
  stow: ['mine', 'put away, stow, stash'],
}).flatMap(([way, [where, list]]) => words(list).map(word => [word, { way, where }])));
const LONGEST = [...VERBS.keys()].sort((a, b) => b.length - a.length);
/** Words that stand between the thing in hand and what it is used on. */
const JOINED = { throw: / (?:at|to|into|on) /, give: / to /, use: / (?:on|in|into|onto) /, put: / (?:in|into|on|onto) / };
/** What is done with an empty hand: a click with a shovel in hand hits a crate and doesn't open it. */
const BARE = new Set(['open', 'close', 'pick', 'gather', 'sit on', 'climb', 'touch', 'tap', 'knock on', 'talk to', 'talk']);
/** Places the player names: "remember camp" and "forget camp". */
const KEEPS = /^(remember|forget) (?:this (?:place|spot) as |here as )?(.+)$/;
/** Typed on their own: the place once more, and the ways between storeys. */
const LOOKS = new Set(['look', 'l', 'where am i']), CLIMBS = { up: 'up', u: 'up', down: 'down', d: 'down' };
/** What some words do with nothing named. */
const ALONE = { drop: 'drop', use: 'use', swap: 'swap', 'swap hands': 'swap', wear: 'equip', 'put on': 'equip', 'put away': 'bag', stow: 'bag', resist: 'resist' };

const noun = text => plain(text).replace(/^(?:the|a|an|my) /, '');

/** One typed command as the page understands it, or null: {way, verb, noun, on, tool}, {way: 'step', dir, steps}, {way: 'press', key}, {way: 'place'} or {way: 'stop'}. */
export function parse(text) {
  const line = plain(text);
  if (!line) return null;
  if (line === 'stop') return { way: 'stop' };
  if (LOOKS.has(line)) return { way: 'place' };
  const kept = KEEPS.exec(line);
  if (kept) return { way: kept[1], name: String(text).trim().slice(-kept[2].length) };
  const climb = line.replace(/^(?:go|walk|climb) /, '');
  if (Object.hasOwn(CLIMBS, climb)) return { way: 'go', where: 'near', verb: 'go', noun: CLIMBS[climb], climb: true };
  if (Object.hasOwn(ALONE, line)) return { way: 'press', key: ALONE[line] };
  const step = /^(?:(?:go|walk) )?([a-z]+)(?: (\d+))?$/.exec(line), way = step && (Object.hasOwn(SHORT, step[1]) ? SHORT[step[1]] : step[1]);
  if (way && Object.hasOwn(WAYS, way)) return { way: 'step', dir: WAYS[way], steps: Math.min(FAR, Math.max(1, Number(step[2] ?? FAR))) };
  const verb = LONGEST.find(word => line.startsWith(`${word} `));
  if (!verb) return null;
  const { way: does, where } = VERBS.get(verb);
  let [rest, tool] = [line.slice(verb.length + 1), ''];
  const joined = JOINED[verb === 'offer' || verb === 'hand' ? 'give' : verb];
  if (joined?.test(rest)) {
    const [what, ...at] = rest.split(joined);
    return { way: does, where: 'mine', verb, noun: noun(what), on: noun(at.join(' ')) };
  }
  if (where !== 'mine' && does !== 'look' && / with /.test(rest)) [rest, tool] = rest.split(/ with (?!.* with )/);
  return { way: does, where, verb, noun: noun(rest), ...(tool && { tool: noun(tool) }) };
}

/** The commands of a line, in order. */
export const parts = text => text.split(';').map(part => part.trim()).filter(Boolean);

/** The things a noun fits, best first: [{name, far}] keep their order among equals. "2.oak" is the second of them. */
export function matching(things, wanted) {
  const [, nth, name] = /^(?:(\d+)\.\s*)?(.*)$/.exec(noun(wanted));
  if (!name) return { all: things, nth: nth ? Number(nth) : 1 };
  const score = thing => {
    const has = noun(thing.name), at = ` ${has}`.indexOf(` ${name}`);
    return has === name ? 0 : at >= 0 ? 1 : 9;
  };
  const fits = things.map(thing => ({ thing, rank: score(thing) })).filter(row => row.rank < 9);
  // "axe" means the axe and not the axe head, when there is one.
  const whole = fits.filter(row => row.rank === 0);
  return { all: (whole.length ? whole : fits).map(row => row.thing), nth: nth ? Number(nth) : 1 };
}
export const pick = (things, wanted) => { const { all, nth } = matching(things, wanted); return all[nth - 1] ?? null; };

/** The tiles between two places, sideways steps counted as one. */
export const apart = (a, b) => Math.max(Math.abs(a.x - b.x), Math.abs(a.y - b.y));
/** "3 east", "2 north, 1 west" or "here". */
export function side(from, to) {
  const dx = to.x - from.x, dy = to.y - from.y, out = [];
  if (dy) out.push(`${Math.abs(dy)} ${dy > 0 ? 'north' : 'south'}`);
  if (dx) out.push(`${Math.abs(dx)} ${dx > 0 ? 'east' : 'west'}`);
  return out.join(', ') || 'here';
}

/** How many letters must change, or change places, to make one word another, at most 3. */
function off(a, b) {
  if (Math.abs(a.length - b.length) > 2) return 3;
  let last = [], row = [...Array(b.length + 1).keys()];
  for (let i = 1; i <= a.length; i++) {
    const next = [i];
    for (let j = 1; j <= b.length; j++) {
      next[j] = Math.min(next[j - 1] + 1, row[j] + 1, row[j - 1] + (a[i - 1] !== b[j - 1]));
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) next[j] = Math.min(next[j], last[j - 2] + 1);
    }
    [last, row] = [row, next];
  }
  return Math.min(3, row[b.length]);
}
/** The known word that is nearest to a mistyped one, or ''. */
export function nearest(word, known = [...VERBS.keys(), ...Object.keys(WAYS)]) {
  let best = '', least = word.length > 4 ? 3 : 2;
  for (const other of known) { const d = off(word, other); if (d < least) { least = d; best = other; } }
  return best;
}

/** What could end the command being typed: [{text, name, tab}] with the whole command, and where the thing is. */
export function endings(text, { around, carried, me, ways = [], places = [] }, most = 7) {
  const order = /\s/.test(text.trimStart()) ? parse(/\s$/.test(text) ? `${text}*` : text) : null;
  if (!order || order.noun === undefined) return [];
  const last = noun(order.tool ?? order.on ?? order.noun).replace(/\*$/, ''), mine = order.tool || (order.on === undefined ? order.where !== 'near' || order.way === 'take' : last && (order.way === 'put' || order.way === 'use')) ? carried : [];
  const near = order.tool || order.on === undefined && order.where === 'mine' ? [] : order.way === 'go' ? [...ways, ...around, ...places] : around, counts = new Map(), told = new Set(), out = [];
  const head = order.tool ? `${text.trimStart().replace(/ with (?!.* with ).*$/i, '')} with ` : order.on === undefined ? `${order.verb} ` : text.slice(0, text.length - text.toLowerCase().split(JOINED[order.way]).at(-1).length).trimStart();
  const tiles = near.filter(thing => last || thing.id || thing.way || thing.place);
  const [held, seen] = [mine, tiles].map(things => matching(things, last.replace(/^\d+\./, '')).all), work = order.way === 'use' && !order.tool && order.on === undefined;
  for (const thing of work ? [...seen, ...held] : [...held, ...seen]) { // to open or chop is mostly for what stands about
    const name = noun(thing.name), own = thing.at !== undefined, key = `${own}${name}`, n = (counts.get(key) ?? 0) + 1;
    counts.set(key, n);
    const spot = `${key} ${own ? '' : `${thing.x},${thing.y}`}`;
    if (told.has(spot)) continue; // a heap of the same is said once
    told.add(spot);
    if (n > 9) continue; // nine of a kind are enough to choose from
    out.push({ text: `${head}${n > 1 ? `${n}.` : ''}${name}`, tab: own ? { hand: 'In your hand', worn: 'Worn', bag: 'Carried' }[thing.at] : thing.way ? 'Way on' : `${thing.place ? 'Known, ' : ''}${side(me, thing)}` });
    if (out.length === most) break;
  }
  return out;
}

/**
 * Carries typed commands out, one after the other.
 * kit: around() -> [{id, name, x, y}] the nearest first, me() -> {x, y, id}, carried() -> {hands, things}, menu(thing) -> {id: name},
 * act(...inputs) -> true once all of it is done, lit() -> presses that are on, own(text) runs a command of the character's own or answers false,
 * tell(text), echo(text), look() tells the place, ways() -> [{way, name}] and details() -> [name] of it,
 * here() -> {x, y, storey}, places() -> [{name, x, y, storey, id, place: true}] the character knows, route(goal, avoid) -> tiles to walk or null,
 * remember(name) and forget(place).
 */
export function createOrders(kit) {
  let turn = 0;
  const press = key => ({ do: 'press', key }), at = thing => thing.id ? { id: thing.id } : { x: thing.x, y: thing.y };
  const click = thing => ({ do: 'click', ...at(thing), button: 'left', ix: 16, iy: 16, stay: 1 });
  const shown = thing => `the ${noun(thing.name)}`;
  const no = text => { kit.tell(text); return false; };

  /** Walks up to a thing. */
  async function reach(thing, mine) {
    for (let tries = 0; tries < 3; tries++) {
      const now = kit.around().find(t => thing.id ? t.id === thing.id : t.x === thing.x && t.y === thing.y) ?? thing;
      if (apart(kit.me(), now) <= 1) return true;
      const before = kit.me();
      if (!await kit.act({ do: 'walkto', ...at(now) }) || mine !== turn) return false;
      if (apart(kit.me(), before) === 0) break; // the game said why
    }
    const now = kit.around().find(t => t.id && t.id === thing.id) ?? thing;
    return apart(kit.me(), now) <= 1 || no(`You can't get to ${shown(thing)}.`);
  }
  /** Walks to a place that is known but may be far off, a stretch at a time over ground the character has seen. */
  async function travel(goal, mine) {
    const avoid = new Set();
    for (let misses = 0; ;) {
      const from = kit.here?.(), way = from && kit.route(goal, avoid);
      if (!way) return no(misses ? `You can't get to ${goal.name} the way you know.` : `You don't know a way to ${goal.name} from here.`);
      const to = leg(from, way);
      if (!to) return true;
      if (!await kit.act({ do: 'walkto', x: to.x, y: to.y, storey: to.storey }) || mine !== turn) return false;
      for (let i = 0; i < 4 && to.storey !== from.storey && kit.here().storey === from.storey; i++) await new Promise(go => setTimeout(go, 400)); // the map hears of a new storey a moment later
      if (mine !== turn) return false;
      const now = kit.here();
      if (apart(now, to) === 0 && now.storey === to.storey) { if (to === way.at(-1)) return true; continue; }
      if (apart(now, from) || now.storey !== from.storey) return to === way.at(-1) && apart(now, to) === 1 && now.storey === to.storey; // the game says why somebody stops
      if (++misses > 2) return false;
      avoid.add(`${to.x},${to.y},${to.storey}`);
    }
  }
  /** Makes the active hand empty, if one is. */
  async function free() {
    const { hands } = await kit.carried();
    if (!hands[0]) return true;
    if (!hands[1]) return kit.act(press('swap'));
    return no('Your hands are full.');
  }
  /** Takes a carried thing into the active hand. */
  async function hold(thing) {
    const { hands } = await kit.carried();
    if (hands[0] === thing.id) return true;
    if (hands[1] === thing.id) return kit.act(press('swap'));
    return await free() && kit.act(click(thing));
  }
  const mineBy = async wanted => pick((await kit.carried()).things, wanted) ?? (no(`You don't carry "${wanted}".`), null);
  /** What a command is aimed at: somebody or something around, the character, or a bag they carry. */
  async function goalBy(wanted) {
    if (/^(?:me|myself|self)$/.test(wanted)) return kit.me();
    return pick(kit.around(), wanted) ?? pick((await kit.carried()).things, wanted) ?? nearBy(wanted);
  }
  const ways = () => kit.ways?.() ?? [];
  const nearBy = wanted => pick(kit.around(), wanted) ?? (no(`You don't see "${wanted}" here.`), null);

  /** The command of the thing's own menu that a word names, or ''. */
  async function listed(thing, verb, exact) {
    const menu = Object.entries(await kit.menu(thing)), want = plain(verb);
    return (menu.find(([, name]) => plain(name) === want) ?? (exact ? null : menu.find(([, name]) => plain(name).startsWith(`${want} `))))?.[0] ?? '';
  }

  async function carry(order, my) {
    const { way, verb } = order;
    if (way === 'stop') return kit.act({ do: 'walk', dir: 0 });
    if (way === 'press') return kit.act(press(order.key));
    if (way === 'place') { kit.look(); return true; }
    if (way === 'remember') return kit.remember(order.name);
    if (way === 'forget') { const known = pick(kit.places(), order.name); return known ? kit.forget(known) : no(`You know no place called "${order.name}".`); }
    if (way === 'go') {
      const on = pick([...ways(), ...order.climb ? [] : [...kit.around(), ...kit.places?.() ?? []]], order.noun);
      if (on?.place) return travel(on, my);
      if (on?.way) return kit.act({ do: 'set', part: 'way', value: on.way });
      if (order.climb) return no(`You see no way ${order.noun} here.`);
    }
    if (way === 'step') return kit.act({ do: 'walk', dir: order.dir, steps: order.steps });
    if (order.where === 'mine') {
      const thing = await mineBy(order.noun);
      if (!thing) return false;
      const goal = order.on === undefined ? null : await goalBy(order.on);
      if (order.on !== undefined && !goal) return false;
      if (way === 'strip') return thing.at === 'worn' ? await free() && kit.act(click(thing)) : no(`You aren't wearing ${shown(thing)}.`);
      if (way === 'wear' && thing.at === 'worn') return no(`You are already wearing ${shown(thing)}.`);
      if (way === 'give' && !goal) return no('Give it to whom?');
      if (way === 'put' && !goal) return no('Put it in what?');
      if (way === 'throw' && !goal) return no('Throw it at what?');
      if (!await hold(thing) || my !== turn) return false;
      if (way === 'hold') return true;
      if (way === 'drop') return kit.act(press('drop'));
      if (way === 'wear') return kit.act(press('equip'));
      if (way === 'stow') return kit.act(press('bag'));
      if (way === 'throw') return kit.act(...(kit.lit().has('throw') ? [] : [press('throw')]), click(goal));
      if (goal.at === undefined && !await reach(goal, my) || my !== turn) return false;
      if (way !== 'give') return kit.act(click(goal));
      const id = await listed(goal, 'give', true);
      return id ? kit.act({ do: 'verb', verb: id, ...at(goal) }) : no(`You can't give that to ${shown(goal)}.`);
    }
    if (order.where === 'any') {
      const own = pick((await kit.carried()).things, order.noun);
      if (own && (way !== 'use' || !pick(kit.around(), order.noun))) {
        if (way === 'look') return kit.act({ do: 'verb', verb: 'examinate', id: own.id });
        const id = way === 'use' && await listed(own, verb);
        if (id) return kit.act({ do: 'verb', verb: id, id: own.id });
        if (!await hold(own) || my !== turn) return false;
        return kit.act(way === 'swallow' ? click(kit.me()) : press('use'));
      }
    }
    if (order.tool) {
      const tool = await mineBy(order.tool);
      if (!tool || !await hold(tool)) return false;
    }
    if (way === 'take' && !pick(kit.around(), order.noun)) { // out of a bag, then
      const own = pick((await kit.carried()).things, order.noun);
      if (own) return hold(own);
    }
    const detail = way === 'look' && !pick(kit.around(), order.noun) && pick((kit.details?.() ?? []).map(name => ({ name })), order.noun);
    if (detail) return kit.act({ do: 'set', part: 'detail', value: detail.name });
    const thing = nearBy(order.noun);
    if (!thing) return false;
    if (way === 'look') return kit.act({ do: 'verb', verb: 'examinate', ...at(thing) });
    if (way === 'shoot') return kit.act(click(thing));
    if (way === 'go') return kit.act({ do: 'walkto', ...at(thing) });
    if (way === 'take' && !await free()) return false;
    if (!await reach(thing, my) || my !== turn) return false;
    const target = kit.around().find(t => t.id && t.id === thing.id) ?? thing;
    if (way === 'hit') {
      const mood = ['help', 'disarm', 'grab'].find(key => kit.lit().has(key));
      return kit.act(press('harm'), click(target), ...(mood ? [press(mood)] : []));
    }
    const id = way === 'use' && verb !== 'use' ? await listed(target, verb) : '';
    if (!id && !order.tool && BARE.has(verb) && !await free()) return false;
    return kit.act(id ? { do: 'verb', verb: id, ...at(target) } : click(target));
  }

  /** A word the page doesn't know may stand in the thing's own menu: "rotate left chair". */
  async function named(text) {
    const said = plain(text).split(' ');
    for (let i = 1; i < said.length; i++) {
      const wanted = said.slice(i).join(' '), own = pick((await kit.carried()).things, wanted), thing = own ?? pick(kit.around(), wanted);
      if (!thing) continue;
      const verb = said.slice(0, i).join(' ');
      let id = await listed(thing, verb);
      if (id) return { thing, id };
      if (i < said.length - 1) continue;
      const close = nearest(verb), menu = Object.values(await kit.menu(thing));
      return { why: close ? `There is no command "${verb}". Did you mean "${close} ${wanted}"?` : `You can't "${verb}" ${shown(thing)}.${menu.length ? ` You can: ${menu.slice(0, 8).join(', ')}.` : ''}` };
    }
    return null;
  }

  return {
    /** Ends what still waits: the player did something else. */
    cancel() { turn++; },
    /** Walks to a place or to a tile of the map. */
    go(goal) { return travel(goal, ++turn); },
    /** Runs a typed line. */
    async run(text) {
      const my = ++turn, all = parts(text);
      if (all.length > MOST) return no(`One line can hold ${MOST} commands.`);
      for (const part of all) {
        if (my !== turn) return false;
        kit.echo(part);
        const order = parse(part);
        let done;
        if (order?.way !== 'stop' && await kit.own(part, true)) done = true;
        else if (order) done = await carry(order, my);
        else if (VERBS.has(plain(part))) done = no(`${plain(part).replace(/^./, c => c.toUpperCase())} what?`);
        else {
          const found = await named(part);
          if (found?.id) done = (found.thing.at !== undefined || await reach(found.thing, my)) && my === turn && await kit.act({ do: 'verb', verb: found.id, ...at(found.thing) });
          else if (found) done = no(found.why);
          else done = await kit.own(part, false) || no(nearest(plain(part).split(' ')[0]) ? `There is no command "${part}". Did you mean "${nearest(plain(part).split(' ')[0])}"?` : `Your character has no command called "${part}".`);
        }
        if (!done) return false;
      }
      return true;
    },
  };
}
