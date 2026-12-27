// What a thing gives off, as smoke over a fire: a particle set of the game (/particles), run here the way a game client
// runs it. The land sends each value as it is, or some of the values its generator gives. No drawing here.

const TICK = 100; // a particle set's tick, whatever the world's
const MOST = 200; // of one thing at a time

const flat = value => Array.isArray(value) ? value : [value ?? 0, value ?? 0];

/** One thing's particles. */
export class Cloud {
  /** old: it was there before the page saw it, so its smoke already hangs in the air. */
  constructor(set, now, old = false, random = Math.random) {
    Object.assign(this, { set, random, bits: [], due: 0, time: now, on: true });
    if (!old) return;
    this.time -= Math.min(MOST, this.#longest()) * TICK;
    this.step(now);
  }

  #longest() { const life = this.set.lifespan ?? 10; return Math.max(...(life.of ?? [life])); }
  /** A value as it is, or one of those a generator gave. */
  #one(value) { return value?.of ? value.of[Math.floor(this.random() * value.of.length)] : value; }
  #choose(list) {
    let at = this.random() * list.reduce((sum, [, weight]) => sum + weight, 0);
    return (list.find(([, weight]) => (at -= weight) < 0) ?? list.at(-1))[0];
  }

  /** What it gives off from now on; null for nothing more: what is in the air fades as it would. */
  turn(set) { this.on = Boolean(set); if (set) this.set = set; }

  /** Whether there is anything to draw, now or soon. */
  get alive() { return this.on || this.bits.length > 0; }

  #bit(born) {
    const { set } = this, [x, y] = flat(this.#one(set.position)), [vx, vy] = flat(this.#one(set.velocity));
    return {
      born, age: 0, life: this.#one(set.lifespan) ?? 10, x, y, fromX: x, fromY: y, vx, vy,
      scale: flat(this.#one(set.scale) ?? 1), grow: flat(this.#one(set.grow)), turned: this.#one(set.rotation) ?? 0, spin: this.#one(set.spin) ?? 0,
      fade: this.#one(set.fade) ?? 0, fadein: this.#one(set.fadein) ?? 0,
      icon: set.icons?.length ? this.#choose(set.icons) : 0, state: set.states?.length ? this.#choose(set.states) : '', color: this.#one(set.color) ?? null,
    };
  }

  /** Lets time pass, tick by tick. */
  step(now) {
    if (now - this.time > 2 * MOST * TICK) this.time = now - MOST * TICK; // the page slept
    while (this.time + TICK <= now) {
      this.time += TICK;
      const { set } = this, [gx, gy] = flat(set.gravity), keep = 1 - (this.#one(set.friction) ?? 0), low = flat(set.bound1 ?? -1000), high = flat(set.bound2 ?? 1000);
      for (const bit of this.bits) {
        const [dx, dy] = flat(this.#one(set.drift));
        bit.age++;
        bit.vx = (bit.vx + gx + dx) * keep;
        bit.vy = (bit.vy + gy + dy) * keep;
        Object.assign(bit, { fromX: bit.x, fromY: bit.y, x: bit.x + bit.vx, y: bit.y + bit.vy, turned: bit.turned + bit.spin });
        bit.scale = [bit.scale[0] + bit.grow[0], bit.scale[1] + bit.grow[1]];
      }
      this.bits = this.bits.filter(b => b.age < b.life && b.x >= low[0] && b.y >= low[1] && b.x <= high[0] && b.y <= high[1]);
      if (!this.on) continue;
      this.due += set.spawning ?? 0;
      for (; this.due >= 1; this.due--) if (this.bits.length < Math.min(MOST, set.count ?? MOST)) this.bits.push(this.#bit(this.time));
    }
  }

  /** The particles as they are at `now`: [{icon, state, born, color, alpha, affine: (width, height) => map}], from the middle of the thing's picture. */
  seen(now) {
    this.step(now);
    const part = Math.min(1, (now - this.time) / TICK);
    return this.bits.map(bit => {
      const age = bit.age + part, alpha = Math.max(0, Math.min(1, bit.fadein ? age / bit.fadein : 1, bit.fade ? (bit.life - age) / bit.fade : 1));
      const x = bit.fromX + (bit.x - bit.fromX) * part, y = bit.fromY + (bit.y - bit.fromY) * part;
      const r = bit.turned * Math.PI / 180, [w, h] = bit.scale, a = Math.cos(r) * w, b = Math.sin(r) * h, d = -Math.sin(r) * w, e = Math.cos(r) * h;
      return {
        icon: bit.icon, state: bit.state, born: bit.born, color: bit.color, alpha,
        affine: (width, height) => [a, b, x - (a * width + b * height) / 2, d, e, y - (d * width + e * height) / 2],
      };
    });
  }
}
