// A trade with somebody: what each side gives, and what else the character has. Nothing changes hands until both agree to
// the same two offers. The land keeps the trade (core/modules/trade/trade_table.dm); this only draws it and reads what is typed.

const LOOK = 2000; // after a change nobody can agree at once, as the land has it too
export const words = things => things.length ? things.map(([, , name, count]) => count > 1 ? `${name} (${count})` : name).join(', ') : 'nothing';

/** The thing a player means by a name: the whole name first, then one that has all the words. */
export function named(things, text) {
  const want = text.trim().toLowerCase().replace(/^(?:the|a|an|my) /, ''), parts = want.split(/\s+/);
  return !want ? null : things.find(([, , name]) => name.toLowerCase() === want) ?? things.find(([, , name]) => parts.every(part => name.toLowerCase().includes(part))) ?? null;
}

/** kit: send(input), tell(text), changed() to draw again, el, button, itemButton. */
export function createTrade(kit) {
  let trade = null, since = 0, wait = 0;
  const send = (act, more = {}) => kit.send({ do: 'trade', act, ...more });
  const ready = () => Date.now() - since >= LOOK;
  const agree = () => send('agree', { rev: trade.rev });
  function things(key, list, act, does) {
    return kit.el('div', { className: 'grid' }, ...list.map(item => {
      const b = kit.itemButton(`${key}:${item[0]}`, item);
      const offer = act ? () => send(act, { id: item[0] }) : null, look = b.onclick;
      b.onclick = event => event?.shiftKey ? look?.(event) : offer?.(); // Shift+click examines, as everywhere
      b.onpointerdown = b.onauxclick = null;
      if (act) { b.title = `${does} ${item[2]}`; b.ariaLabel = b.title; }
      return b;
    }));
  }
  const side = (title, key, list, act, does) => { const text = words(list); return kit.el('div', {}, kit.el('h3', { textContent: title }), things(key, list, act, does), kit.el('p', { textContent: text[0].toUpperCase() + text.slice(1) })); };
  return {
    get on() { return Boolean(trade); },
    /** Takes what the land says of the trade: a view, or nothing when it is over. Returns 1 when one began, -1 when it ended. */
    hear(view) {
      const was = trade;
      trade = view?.mine ? view : null;
      if (trade && (!was || trade.rev !== was.rev)) {
        since = Date.now();
        clearTimeout(wait);
        wait = setTimeout(() => { if (trade) kit.changed(); }, LOOK + 50);
        if (was && words(was.theirs) !== words(trade.theirs)) kit.tell(`${trade.with} offers ${words(trade.theirs)}.`);
      }
      if (trade?.they && !was?.they) kit.tell(`${trade.with} agrees: you give ${words(trade.mine)} and get ${words(trade.theirs)}.`);
      return trade && !was ? 1 : !trade && was ? -1 : 0;
    },
    quiet() { trade = null; clearTimeout(wait); },
    content() {
      if (!trade) return [];
      const { el, button } = kit, any = trade.mine.length || trade.theirs.length;
      return [
        el('div', { className: 'sides' }, side('You give', 'mine', trade.mine, 'back', 'Take back'), side(`${trade.with} gives`, 'theirs', trade.theirs)),
        trade.they && el('p', { className: 'note', textContent: `${trade.with} agreed.` }),
        trade.agreed ? button('trade:agree', 'Agreed. Change your mind', () => send('wait'), { className: 'go' })
          : button('trade:agree', ready() || !any ? 'Agree' : 'Look at both offers', agree, { className: 'go', disabled: !any || !ready() }),
        button('trade:leave', 'End the trade', () => send('leave'), { className: 'plain' }),
        el('h3', { textContent: 'What you have' }), trade.goods.length ? things('goods', trade.goods, 'offer', 'Offer') : el('p', { className: 'note', textContent: 'Nothing else.' }),
        el('p', { className: 'note', textContent: 'Click a thing to offer it, or one of yours to take it back.' }),
      ].filter(Boolean);
    },
    /** Does what was typed when it is about the trade: offer <thing>, take back <thing>, agree, end trade. */
    typed(text) {
      if (!trade) return false;
      const line = text.trim().replace(/\s+/g, ' '), low = line.toLowerCase(), move = /^(offer|take back) (.+)$/i.exec(line);
      if (move) {
        const back = move[1].toLowerCase() !== 'offer', found = named(back ? trade.mine : trade.goods, move[2]);
        if (found) send(back ? 'back' : 'offer', { id: found[0] }); else kit.tell(back ? `You don't offer any ${move[2]}.` : `You have no ${move[2]} to offer.`);
      } else if (low === 'agree') {
        if (!trade.mine.length && !trade.theirs.length) kit.tell('Nobody has offered anything yet.'); else if (ready()) agree(); else kit.tell(`The offers just changed: you give ${words(trade.mine)} and get ${words(trade.theirs)}. Agree again if that is right.`);
      } else if (/^(?:end|leave|stop|cancel)(?: the)? trade$/.test(low)) send('leave');
      else return false;
      return true;
    },
  };
}
