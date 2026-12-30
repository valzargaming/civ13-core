/**
 * Standalone tests for tools/discord_activity/ (server.mjs, topic.mjs, sprites.mjs, public/*).
 * Mocks byond-devtools (`decodeDmi`), Topic TCP, Discord OAuth, and optional plugins so tests
 * run with `node --test` in civ13-core with zero external checkouts or npm installs.
 */
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import http from 'node:http';
import { registerHooks } from 'node:module';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { after, before, beforeEach, test } from 'node:test';
import { pathToFileURL } from 'node:url';
import vm from 'node:vm';
import {
  checkConfig,
  createApp,
  DEFAULT_GAME_ID,
  DEFAULT_TGUI_DIR,
  DEFAULT_TGUI_REGEX,
  deviceOf,
  pageForFrame,
  parseCliArgs,
  playRequest,
  PROFILE_ORIGIN,
  SESSION_COOKIE,
  signedUser,
  spacing,
} from './server.mjs';
import { iconPath, pngOf, spriteOf } from './sprites.mjs';
import { decodeTopic, encodeTopic, Game } from './topic.mjs';

const APP = '1111111111111111111';
const SERVER = '3333333333333333333';
const ADA = '2222222222222222222';
const TOM = '2222222222222222223';
const TOKEN = 'a'.repeat(48);
const keys = generateKeyPairSync('ed25519');
const otherKeys = generateKeyPairSync('ed25519');
const PUBLIC = keys.publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('hex');

const mockDecodeDmi = () => ({
  width: 2,
  height: 2,
  sheet: { width: 2, height: 2 },
  findState: name => (name === '' || name === 'idle' ? { name, frames: 1, dirs: 1 } : null),
  frameIndex: (_state, dir) => (dir === 2 ? 0 : -1),
  frame: () => new Uint8Array([
    255, 0, 0, 255, 0, 255, 0, 255,
    0, 0, 255, 255, 255, 255, 255, 255,
  ]),
});

function signedHeaders(change = {}, key = keys.privateKey) {
  const now = Math.floor(Date.now() / 1000);
  const who = { application_id: APP, user_id: ADA, guild_id: SERVER, created_at: now, expires_at: now + 3600, ...change };
  const bytes = Buffer.from(JSON.stringify(who));
  return {
    'X-Signature-Ed25519': sign(null, bytes, key).toString('base64'),
    'X-Signature-Timestamp': String(who.created_at),
    'X-Discord-Proxy-Payload': bytes.toString('base64'),
  };
}

function encodeReply(body) {
  const text = Buffer.from(JSON.stringify(body));
  const out = Buffer.alloc(text.length + 6);
  out.writeUInt16BE(0x83, 0);
  out.writeUInt16BE(text.length + 2, 2);
  out[4] = 6;
  text.copy(out, 5);
  return out;
}

const cookiesOf = res => res.headers.getSetCookie();
const cookieValue = (cookies, name) => cookies.map(c => c.split(';')[0]).find(c => c.startsWith(name + '=')) ?? null;

function pretendDiscord({ code = 'good', token = 'access-token', user = ADA, guilds = [SERVER] } = {}) {
  const calls = [];
  return {
    calls,
    authorizeUrl({ redirectUri, state, challenge, guilds: withGuilds }) {
      calls.push({ op: 'authorize', redirectUri, state, challenge, guilds: withGuilds });
      const query = new URLSearchParams({
        response_type: 'code',
        client_id: APP,
        scope: withGuilds ? 'identify guilds' : 'identify',
        redirect_uri: redirectUri,
        state,
        code_challenge: challenge,
        code_challenge_method: 'S256',
      });
      return `https://discord.test/oauth2/authorize?${query}`;
    },
    async exchange(params) { calls.push({ op: 'exchange', ...params }); return params.code === code ? token : null; },
    async user(access) { calls.push({ op: 'user', access }); return access === token ? user : null; },
    async guilds(access) { calls.push({ op: 'guilds', access }); return access === token ? guilds : null; },
  };
}

let tempRoot;
const sockets = new Set();
let topicServer, topicHandler, topicAsked;

before(async () => {
  tempRoot = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-da-'));
  await mkdir(path.join(tempRoot, 'gaia', 'icons'), { recursive: true });
  await mkdir(path.join(tempRoot, 'gaia', 'UI', 'tgui'), { recursive: true });
  await writeFile(path.join(tempRoot, 'gaia', 'icons', 'a.dmi'), 'x');
  await writeFile(path.join(tempRoot, 'gaia', 'UI', 'tgui', 'civ13-tgui-bootstrap.js'), 'console.log(1);');
  await writeFile(path.join(tempRoot, 'secret.dmi'), 'x');
  await symlink(path.join(tempRoot, 'secret.dmi'), path.join(tempRoot, 'gaia', 'icons', 'link.dmi'));
  await writeFile(path.join(tempRoot, 'discordplay-token.txt'), `${TOKEN}\n`);
  topicAsked = [];
  topicHandler = () => ({ ok: 1, result: { watch: 1, frame: 1, part: 1, parts: 1, text: '{}' } });
  topicServer = net.createServer(socket => {
    sockets.add(socket);
    let buffer = Buffer.alloc(0);
    socket.on('close', () => sockets.delete(socket));
    socket.on('data', chunk => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length >= 4) {
        const len = buffer.readUInt16BE(2);
        if (buffer.length < 4 + len) break;
        const query = buffer.toString('latin1', 9, 4 + len - 1);
        buffer = buffer.subarray(4 + len);
        const params = new URLSearchParams(query);
        const action = params.get('action');
        const args = JSON.parse(params.get('args'));
        topicAsked.push({ token: params.get('token'), agent: params.get('agent'), action, args });
        socket.write(encodeReply(topicHandler(args, action)));
      }
    });
  });
  await new Promise(resolve => topicServer.listen(0, '127.0.0.1', resolve));
});

beforeEach(async () => {
  topicAsked = [];
  topicHandler = () => ({ ok: 1, result: { watch: 1, frame: 1, part: 1, parts: 1, text: '{}' } });
  await writeFile(
    path.join(tempRoot, 'launcher-host-status.json'),
    JSON.stringify({
      schema: 1,
      sampled_at: Date.now() / 1000,
      status: { regions: { gaia: { state: 'awake', port: topicServer.address().port } } },
    }),
  );
});

after(async () => {
  for (const s of sockets) s.destroy();
  topicServer?.close();
  await rm(tempRoot, { recursive: true, force: true });
});

async function listenApp(app) {
  await new Promise(resolve => app.server.listen(0, '127.0.0.1', resolve));
  return `http://127.0.0.1:${app.server.address().port}`;
}

async function closeApp(app) {
  app.server.closeAllConnections();
  await new Promise(resolve => app.server.close(resolve));
}

test('starts cleanly without planners.mjs, hotel.mjs, hotel/, or external byond-devtools', async () => {
  const app = await createApp(
    {
      port: 0,
      application_id: APP,
      public_key: PUBLIC,
      group_root: tempRoot,
      servers: [SERVER],
      hotel: 'delphine',
    },
    {
      decodeDmi: mockDecodeDmi,
      ingameRender: 'export const viewSize = () => [15, 15];',
      profileOrigin: null,
    },
  );
  const base = await listenApp(app);
  try {
    assert.equal(app.hotel, false);
    const home = await fetch(`${base}/`);
    assert.equal(home.status, 200);
    const html = await home.text();
    assert.match(html, /data-application="1111111111111111111"/);
    assert.match(html, /<button id="tab-plan"[^>]*hidden/);
    assert.doesNotMatch(html, /href="hotel\/"/);
    assert.match(home.headers.get('set-cookie') ?? '', /^civ13_device=[0-9a-f]{32};/);

    const renderRes = await fetch(`${base}/ingame-render.js`);
    assert.equal(renderRes.status, 200);
    assert.match(await renderRes.text(), /viewSize/);

    const gamesRes = await fetch(`${base}/api/games`, { headers: signedHeaders() });
    assert.equal(gamesRes.status, 200);
    assert.deepEqual(await gamesRes.json(), {
      games: [{ id: 'civ13', name: 'Civ13', slots: [1, 2, 3, 4], planners: false }],
    });

    assert.equal((await fetch(`${base}/hotel/`)).status, 404);
    assert.equal((await fetch(`${base}/api/hotel/start`, { headers: signedHeaders() })).status, 404);
    assert.equal((await fetch(`${base}/plan/CAR/wheel.png`)).status, 404);
    const planRes = await fetch(`${base}/api/plan`, {
      method: 'POST',
      headers: signedHeaders(),
      body: JSON.stringify({ op: 'page', kind: 'CAR' }),
    });
    assert.equal(planRes.status, 403);
    assert.equal((await planRes.json()).error, 'forbidden');

    const appJs = await readFile(new URL('./public/app.js', import.meta.url), 'utf8');
    assert.doesNotMatch(appJs, /^\s*import\s+[^;]*planners\.js/m);
    assert.match(appJs, /import\('\.\/planners\.js'\)/);
  } finally {
    await closeApp(app);
  }
});

test('supports optional planners, hotel, and public_dirs plugins via dynamic import', async () => {
  const pluginDir = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-plugins-'));
  try {
    await mkdir(path.join(pluginDir, 'hotel'), { recursive: true });
    await mkdir(path.join(pluginDir, 'extra_public'), { recursive: true });
    await writeFile(path.join(pluginDir, 'hotel', 'index.html'), '<title>Hotel</title><script data-application="APPLICATION_ID"></script><a href="../">Back</a><!-- signin -->');
    await writeFile(path.join(pluginDir, 'hotel', 'app.js'), '// hotel js');
    await writeFile(path.join(pluginDir, 'extra_public', 'planners.js'), 'export function showPlanners() {} export function hidePlanners() {}');
    await writeFile(
      path.join(pluginDir, 'planners.mjs'),
      `export function planRequest(body) { return body?.op === 'page' && body?.kind === 'CAR' ? { op: 'page', kind: 'CAR' } : null; }
export class Planners {
  constructor(game, root) { this.game = game; this.root = root; }
  async answer(ask) { return { kind: ask.kind, html: '<p>ok</p>', calls: [] }; }
  async picture(pathname) { return pathname === '/plan/CAR/wheel.png' ? Buffer.from([137, 80, 78, 71]) : null; }
}`,
    );
    await writeFile(
      path.join(pluginDir, 'hotel.mjs'),
      `export class Hotel {
  constructor(game, files, land, root) { Object.assign(this, { game, files, land, root }); }
  async answer(user, method, url) {
    if (method === 'GET' && url.pathname === '/api/hotel/start') return [200, { rooms: ['bar'], user, land: this.land }];
    return [404, { error: 'not_found' }];
  }
}`,
    );

    const app = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        group_root: tempRoot,
        servers: [SERVER],
        hotel: 'delphine',
        plugin_dir: pluginDir,
        public_dirs: [path.join(pluginDir, 'extra_public')],
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
    );
    const base = await listenApp(app);
    try {
      assert.equal(app.hotel, true);
      const home = await (await fetch(`${base}/`)).text();
      assert.doesNotMatch(home, /<a href="hotel\/">Hotel<\/a>/);
      assert.equal((await fetch(`${base}/hotel/`)).status, 200);
      assert.equal((await fetch(`${base}/hotel/app.js`)).status, 200);
      assert.equal((await fetch(`${base}/planners.js`)).status, 200);

      const gamesRes = await (await fetch(`${base}/api/games`, { headers: signedHeaders() })).json();
      assert.equal(gamesRes.games[0].planners, true);

      const modesRes = await (await fetch(`${base}/api/modes`, { headers: signedHeaders() })).json();
      const hotelMode = modesRes.modes.find(m => m.id === 'hotel');
      assert.ok(hotelMode);
      assert.equal(hotelMode.kind, 'page');
      assert.equal(hotelMode.href, '/hotel/');
      assert.equal(hotelMode.name, 'Social Lounge');
      assert.equal(hotelMode.category, 'Social');

      const planRes = await fetch(`${base}/api/plan`, {
        method: 'POST',
        headers: signedHeaders(),
        body: JSON.stringify({ op: 'page', kind: 'CAR' }),
      });
      assert.equal(planRes.status, 200);
      assert.deepEqual(await planRes.json(), { kind: 'CAR', html: '<p>ok</p>', calls: [] });
      assert.equal((await fetch(`${base}/plan/CAR/wheel.png`)).status, 200);

      const hotelRes = await fetch(`${base}/api/hotel/start`, { headers: signedHeaders() });
      assert.equal(hotelRes.status, 200);
      assert.deepEqual(await hotelRes.json(), { rooms: ['bar'], user: ADA, land: 'delphine' });
    } finally {
      await closeApp(app);
    }
  } finally {
    await rm(pluginDir, { recursive: true, force: true });
  }
});

test('parameterizes game id, tgui settings, cookies, title, and profile origin', async () => {
  assert.equal(DEFAULT_GAME_ID, 'civ13');
  assert.equal(DEFAULT_TGUI_DIR, 'UI/tgui');
  assert.match('civ13-tgui-bootstrap.0123ab.js', new RegExp(DEFAULT_TGUI_REGEX));
  assert.equal(PROFILE_ORIGIN, 'https://civ13.com');
  assert.equal(SESSION_COOKIE, 'civ13_session');

  const keplerRoot = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-kepler-'));
  try {
    await mkdir(path.join(keplerRoot, 'station', 'tgui', 'public'), { recursive: true });
    await writeFile(path.join(keplerRoot, 'station', 'tgui', 'public', 'tgui.bundle.js'), '// kepler bundle');
    await writeFile(path.join(keplerRoot, 'discordplay-token.txt'), `${TOKEN}\n`);

    const discord = pretendDiscord();
    const app = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        group_root: keplerRoot,
        everyone: true,
        default_game_id: 'kepler',
        default_game_name: 'Kepler Station',
        default_tgui_dir: 'tgui/public',
        default_tgui_regex: '^(tgui\\.bundle)\\.(js|css)$',
        profile_origin: null,
        session_cookie: 'kepler_session',
        state_cookie: 'kepler_state',
        device_cookie: 'kepler_device',
        planners: false,
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', discord },
    );
    const base = await listenApp(app);
    try {
      const home = await fetch(`${base}/`);
      assert.match(await home.text(), /<title>Kepler Station<\/title>/);
      const devCookie = home.headers.get('set-cookie') ?? '';
      assert.match(devCookie, /^kepler_device=[0-9a-f]{32};/);
      const devId = devCookie.slice('kepler_device='.length, 'kepler_device='.length + 32);
      assert.equal(deviceOf({ cookie: `kepler_device=${devId}` }, 'kepler_device'), devId);
      assert.equal(deviceOf({ cookie: `kepler_device=${devId}` }), null);

      assert.equal((await fetch(`${base}/profile/ada`)).status, 404);
      const bundle = await fetch(`${base}/window/station/tgui.bundle.js`);
      assert.equal(bundle.status, 200);
      assert.equal(bundle.headers.get('access-control-allow-origin'), '*');
      assert.equal((await fetch(`${base}/window/station/other.js`)).status, 404);

      const login = await fetch(`${base}/auth/login`, { redirect: 'manual' });
      const stateCookie = cookieValue(cookiesOf(login), 'kepler_state');
      assert.ok(stateCookie);
      const state = stateCookie.slice('kepler_state='.length);
      const cb = await fetch(`${base}/auth/callback?code=good&state=${encodeURIComponent(state)}&iss=https://discord.com`, {
        redirect: 'manual',
        headers: { Cookie: stateCookie },
      });
      assert.equal(cb.status, 302);
      const sessCookie = cookieValue(cookiesOf(cb), 'kepler_session');
      assert.ok(sessCookie);

      const me = await (await fetch(`${base}/api/auth/me`, { headers: { Cookie: sessCookie } })).json();
      assert.equal(me.signed_in, true);
      assert.equal(me.user, ADA);
    } finally {
      await closeApp(app);
    }
  } finally {
    await rm(keplerRoot, { recursive: true, force: true });
  }

  const parsed = parseCliArgs([
    '--config', 'c.json',
    '--port', '48000',
    '--game-id', 'ps13',
    '--tgui-dir', 'tgui/public',
    '--tgui-regex', '^(ps13)\\.(js)$',
    '--no-profile',
    '--no-planners',
    '--session-cookie', 'ps13_sess',
    '--public-dir', 'a',
    '--public-dir', 'b',
  ]);
  assert.equal(parsed.configPath, 'c.json');
  assert.deepEqual(parsed.overrides, {
    port: 48000,
    default_game_id: 'ps13',
    default_tgui_dir: 'tgui/public',
    default_tgui_regex: '^(ps13)\\.(js)$',
    profile_origin: null,
    planners_module: false,
    session_cookie: 'ps13_sess',
    public_dirs: ['a', 'b'],
  });
});

test('streams multi-part frames, serves window assets, and forwards play inputs over Topic', async () => {
  const framePayload = JSON.stringify({
    region: [1, 1, 1, 1, 1],
    center: [1, 1],
    cells: [[1, 1, 1, null, []]],
    name: 'Ada',
    reset: 1,
    playing: 1,
    icons: [{ source: 'icons/a.dmi' }],
    appearances: [{ icon: 1, icon_state: 'idle' }],
    play: {
      open: ['w'],
      pictures: { 'craft_1.png': ['icons/a.dmi', 'idle'] },
      pages: { w: { title: 'W', html: "<body><script>window.location='byond://?a=1'</script></body>" } },
    },
  });
  topicHandler = (args, action) => {
    if (action === 'discord_play') return { ok: 1, result: { done: 1 } };
    if (args.part === 2) return { ok: 1, result: { watch: 7, frame: 1, part: 2, parts: 2, text: framePayload.slice(25) } };
    return { ok: 1, result: { watch: 7, frame: 1, part: 1, parts: 2, text: framePayload.slice(0, 25) } };
  };

  const app = await createApp(
    { port: 0, application_id: APP, public_key: PUBLIC, group_root: tempRoot, servers: [SERVER] },
    { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
  );
  const base = await listenApp(app);
  try {
    const watchRes = await (await fetch(`${base}/api/watch`, {
      method: 'POST',
      headers: signedHeaders(),
      body: JSON.stringify({ slot: 1 }),
    })).json();
    assert.ok(watchRes.view);

    const frame = await (await fetch(`${base}/api/frame?view=${watchRes.view}&got=0`, { headers: signedHeaders() })).json();
    assert.equal(frame.name, 'Ada');
    assert.equal(frame.sprites.length, 1);
    assert.equal(frame.play.pictures, undefined);
    assert.match(frame.play.pages.w.html, /^<head><base href="\/window\/gaia\/"><script src="\/page-shim\.js"><\/script><script src="\/game-page\.js"><\/script><\/head>/);
    assert.match(frame.play.pages.w.html, /<script type="text\/game">civ13\.go='byond:/);

    const pngRes = await fetch(`${base}/window/gaia/craft_1.png`);
    assert.equal(pngRes.status, 200);
    assert.equal(Buffer.from(await pngRes.arrayBuffer()).subarray(1, 4).toString(), 'PNG');

    const bundleRes = await fetch(`${base}/window/gaia/civ13-tgui-bootstrap.0123ab.js`);
    assert.equal(bundleRes.status, 200);
    assert.match(bundleRes.headers.get('content-type') ?? '', /javascript/);

    const playRes = await fetch(`${base}/api/play`, {
      method: 'POST',
      headers: signedHeaders(),
      body: JSON.stringify({ view: watchRes.view, op: 'input', inputs: [{ do: 'walk', dir: 4, extra: 'ignored' }, { do: 'walkto', x: 12, y: 9, dir: 4 }, { do: 'click', x: 12, y: 9, button: 'left', stay: 1 }] }),
    });
    assert.equal(playRes.status, 200);
    assert.deepEqual(await playRes.json(), { done: 1 });
    assert.deepEqual(topicAsked.find(a => a.action === 'discord_play').args, {
      discord: ADA,
      watch: 7,
      op: 'input',
      inputs: [{ do: 'walk', dir: 4 }, { do: 'walkto', x: 12, y: 9 }, { do: 'click', x: 12, y: 9, button: 'left', stay: 1 }],
    });

    const otherPlay = await fetch(`${base}/api/play`, {
      method: 'POST',
      headers: signedHeaders({ user_id: TOM }),
      body: JSON.stringify({ view: watchRes.view, op: 'start' }),
    });
    assert.equal(otherPlay.status, 410);
  } finally {
    await closeApp(app);
  }
});

test('validates Topic codec, refusal cooldown, config guards, signatures, and icon safety', async () => {
  assert.equal(encodeTopic('a=1').toString('hex'), '0083000a00000000003f613d3100');
  assert.equal(decodeTopic(encodeReply({ a: 'é' }).subarray(0, 8)), undefined);
  assert.equal(decodeTopic(encodeReply({ a: 'é' })), '{"a":"é"}');
  assert.equal(decodeTopic(Buffer.from([0, 0x83, 0, 0])), null);

  topicHandler = () => ({ ok: 0, error: 'unauthorized' });
  const g = new Game(tempRoot);
  const res = await Promise.allSettled([1, 2, 3].map(() => g.ask(topicServer.address().port, 'discord_watch', { discord: ADA })));
  assert.ok(res.every(r => r.reason?.code === 'unauthorized'));
  assert.equal(topicAsked.length, 1);

  const lowerHeaders = h => Object.fromEntries(Object.entries(h).map(([k, v]) => [k.toLowerCase(), v]));
  assert.equal(signedUser(lowerHeaders(signedHeaders()), APP, keys.publicKey)?.user, ADA);
  assert.equal(signedUser(lowerHeaders(signedHeaders({}, otherKeys.privateKey)), APP, keys.publicKey), null);

  const land = path.join(tempRoot, 'gaia');
  assert.ok(await iconPath(land, 'icons/a.dmi'));
  for (const bad of ['../secret.dmi', 'icons/../../secret.dmi', 'icons/link.dmi', 'icons/a.txt', null]) {
    assert.equal(await iconPath(land, bad), null);
  }
  const icon = mockDecodeDmi();
  assert.equal(spriteOf(icon, 1, 'missing').state, 'missing');
  assert.equal(pngOf(icon, 'idle').readUInt32BE(16), 2);

  assert.equal(spacing(1, 200), 50);
  assert.equal(playRequest({ op: 'input', inputs: [{ do: 'bad' }] }), null);
  assert.match(pageForFrame('<head></head><script>location.href="byond://?x=1";</script>', '/window/gaia/', '/game-page.js'), /civ13\.go="byond:/);

  const good = { application_id: APP, public_key: PUBLIC, group_root: 'a', devtools: 'b' };
  assert.equal(checkConfig(good).everyone, false);
  for (const bad of [{ public_key: 'x' }, { session_cookie: 'bad cookie' }, { profile_origin: 'ftp://x' }, { default_game_id: 'BAD!' }]) {
    assert.throws(() => checkConfig({ ...good, ...bad }));
  }
});

test('sends the pictures of a walk, and cuts moving limbs from pictures of any size', async () => {
  const states = [{ name: 'goat', movement: false, frames: 1, dirs: 4 }, { name: 'goat', movement: true, frames: 2, dirs: 4, delay: [1, 2] }];
  const icon = {
    width: 32, height: 32, states,
    findState: (name, { movement = false } = {}) => states.find(s => s.name === name && s.movement === movement) ?? null,
    frameIndex: (state, dir, f) => [2, 1, 4, 8].indexOf(dir) < 0 ? -1 : (state.movement ? 4 : 0) + (f - 1) * 4 + [2, 1, 4, 8].indexOf(dir),
    frame: (state, dir, f) => new Uint8Array(4).fill(icon.frameIndex(state, dir, f)),
  };
  const goat = spriteOf(icon, 1, 'goat');
  assert.deepEqual(goat.delays, [100]);
  assert.deepEqual(goat.walk.delays, [100, 200]);
  assert.equal(goat.walk.pictures.length, 8);
  assert.equal(goat.walk.dirs[4].length, 2);
  assert.equal(spriteOf({ ...icon, findState: (name, how) => how?.movement ? null : states[0] }, 1, 'goat').walk, undefined);
  const snake = spriteOf({ ...icon, findState: (name, how) => name && how?.movement ? states[1] : null }, 1, 'snake');
  assert.deepEqual([snake.pictures.length, snake.walk.pictures.length], [4, 8]); // one with only a walk stands on its first picture

  const { cut, flat, Limbs } = await import('./public/limbs.js');
  for (const size of [32, 64]) {
    const full = new Uint8Array(size * size * 4).fill(255), whole = flat([{ sprite: full, dir: 4, affine: [1, 0, 0, 0, 1, 0], width: size, height: size, layer: 1 }], pixels => pixels, size);
    assert.deepEqual(whole, full);
    const middle = new Uint8Array(size * size * 4), at = (size / 2 * size + size / 2) * 4; // a mask of one pixel
    middle[at + 3] = 255;
    whole[at + 7 * 4] = 10; // what lies seven pixels ahead of it is moved in behind the arm
    const out = cut(whole, null, 0, 4, part => part === 'fill' ? middle : new Uint8Array(size * size * 4), size, 7);
    assert.equal(out.fill.length, size * size * 4);
    assert.deepEqual([out.fill[at], out.fill[at + 3], out.fill[at + 4 + 3]], [10, 255, 0]);
    const limbs = new Limbs();
    limbs.size = size;
    limbs.apply({ layer: 4, moves: [['head', 0, 1, 0, 'line']], pieces: [['head', 1, null]], facing: 4, look: [1, 0, 0, 0], fill: 7 }, [[[0, -1, 0, 1, 0, 0]]], 0);
    assert.equal(limbs.fill, 7);
    const [a, b, c, d, e, f] = limbs.affine('head', 0), m = size / 2;
    assert.deepEqual([a * m + b * m + c, d * m + e * m + f], [m, m]); // a turn leaves the middle of the picture where it is
  }
});

/** public/scene.js. The page gets ingame-render.js from byond-devtools; what the scene needs of it here is little. */
async function sceneModule() {
  const stub = `export const colorMatrix = c => c ? [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, parseInt(c.slice(7, 9) || 'ff', 16) / 255, 0, 0, 0, 0] : null;
    export const composeMatrix = (a, b) => !a ? b : !b ? a : a.map((v, i) => i === 15 ? v * b[15] : v);
    export const maptextLines = null, parseScreenLoc = null, viewSize = null;`;
  registerHooks({ resolve: (name, context, next) => name === './ingame-render.js' ? { url: `data:text/javascript,${encodeURIComponent(stub)}`, shortCircuit: true } : next(name, context) });
  return import('./public/scene.js');
}

test('plays a state once over what a thing looks like, and gives off its particles', async () => {
  const { Scene, shown } = await sceneModule();
  const sprite = (icon, state, steps, extra = {}) => ({ icon, state, width: 32, height: 32, dirs: { 2: [...Array(steps).keys()] }, delays: Array(steps).fill(100), loop: 0, pixels: Array(steps).fill(new Uint8Array(32 * 32 * 4)), ...extra });
  const look = state => ({ icon: 1, icon_state: state, dir: 2, layer: 3, plane: 0, overlays: [], underlays: [], alpha: 255 });
  const frame = more => ({ region: [1, 1, 15, 15, 1], center: [8, 8], me: 0, see_invisible: 0, delta: 1, flat: 1, sprites: [], appearances: [], cells: [], gone: [], plane_masters: [], ...more });
  const scene = new Scene(), row = app => [8, 8, 0, 0, app, 0, 0, 7, 0], states = now => scene.list(now).filter(item => !item.cloud).map(item => [shown(item, now)[0].state, shown(item, now)[1]]);
  scene.apply(frame({ reset: 1, sprites: [sprite(1, 'shut', 1, { walk: sprite(1, 'shut', 2) }), sprite(1, 'open', 1)], appearances: [look('shut'), look('open')], cells: [row(1)] }), 1000);
  assert.deepEqual(states(1000), [['shut', 1000]]);
  assert.equal(scene.moving(1000), false);
  // The gate is open at once, and its opening is seen over that for as long as it lasts.
  scene.apply(frame({ sprites: [sprite(1, 'opening', 3)], appearances: [look('opening')], cells: [row(2)], flicks: [[7, 3, 1]] }), 2000);
  assert.deepEqual(states(2050), [['opening', 1900]]);
  assert.equal(scene.moving(2150), true);
  assert.deepEqual(states(2200), [['open', 2000]]);
  assert.equal(scene.moving(2200), false);
  scene.apply(frame({ flicks: [[7, 9, 0]] }), 2300); // a look the page never got
  assert.deepEqual(states(2300), [['open', 2000]]);

  // A tunic put on before the body was drawn anew still goes over it, and the hat over both.
  const dressed = new Scene(), worn = (state, layer) => ({ ...look(state), layer });
  dressed.apply(frame({ reset: 1, sprites: ['tunic', 'hat', 'body'].map(state => sprite(1, state, 1)), appearances: [worn('tunic', -24), worn('hat', -8), worn('body', -28), { ...look(''), icon: 0, overlays: [1, 2, 3] }], cells: [row(4)] }), 1000);
  assert.deepEqual(dressed.list(1000).map(item => item.draw.sprite.state), ['body', 'tunic', 'hat']);

  // Playing what it looks like anyway ends what it was playing.
  scene.apply(frame({ flicks: [[7, 3, 0]] }), 2400);
  scene.apply(frame({ flicks: [[7, 2, 0]] }), 2500);
  assert.deepEqual(states(2550), [['open', 2500]]);

  // Smoke: starts empty over a thing that was there, rises, and fades when the fire is out.
  const smoke = { count: 20, spawning: 1, lifespan: 5, fade: 2, bound1: -1000, bound2: [1000, 1000, 1000], gravity: [0, 1], position: [0, 4], velocity: { of: [[0, 1], [0, 1]] }, icons: [[2, 1]], states: [['puff', 1]], color: '#80808080' };
  scene.apply(frame({ sprites: [sprite(2, 'puff', 1)], particles: [smoke], giving_off: { 7: 1 } }), 3000);
  const puffs = now => scene.list(now).filter(item => item.cloud).flatMap(item => scene.puffs(item, now));
  assert.equal(puffs(3000).length, 0);
  assert.equal(scene.moving(3300), true);
  const three = puffs(3300);
  assert.equal(three.length, 3);
  assert.equal(three[0].draw.sprite.state, 'puff');
  assert.deepEqual([three[0].x, three[0].y], [8 * 32 - 8 * 32 + 16, 16]); // from the middle of the thing's picture
  assert.deepEqual(three.map(item => item.draw.affine[5] + 16), [6, 4, 4]); // on a tick, where the one before it ended
  assert.deepEqual(puffs(3399).map(item => Math.round(item.draw.affine[5] + 16)), [9, 6, 4]);
  assert.equal(three[0].draw.matrix[15], 128 / 255);
  assert.equal(puffs(4000).length, 5); // five ticks each
  assert.equal(scene.under(7 * 32 + 16, 7 * 32 + 30, 4000), null); // nobody points at smoke
  scene.apply(frame({ giving_off: {} }), 4000);
  assert.ok(puffs(4200).length < 5 && puffs(4200).length > 0);
  assert.equal(scene.moving(4900), false);
  assert.equal(scene.clouds.size, 0);
  // Coming into view of a fire that burns, its smoke already hangs in the air.
  scene.apply(frame({ cells: [[9, 8, 0, 0, 2, 0, 0, 8, 0]], giving_off: { 8: 1 } }), 5000);
  assert.equal(puffs(5000).length, 5);
  // On a tilted screen what stands lifts its smoke with it, and the smoke rises straight up.
  scene.apply(frame({ kinds: { 8: 3 } }), 5000);
  const [stood, puff] = [scene.list(5000).find(item => !item.cloud && item.thing?.id === 8), puffs(5000)[0]];
  assert.deepEqual([puff.up, puff.plane, puff.deep, puff.y], [stood.up + 16, stood.plane, stood.deep, stood.y]);
  assert.deepEqual(scene.shape(puff, 5000), puff.draw.affine);
});

test('forwards profile proxy safely when profile_origin is configured', async () => {
  const upstreamAsked = [];
  const profileServer = http.createServer((req, res) => {
    upstreamAsked.push({ method: req.method, url: req.url, cookie: req.headers.cookie });
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(`<p>${req.url}</p>`);
  });
  await new Promise(resolve => profileServer.listen(0, '127.0.0.1', resolve));
  const app = await createApp(
    { port: 0, application_id: APP, public_key: PUBLIC, group_root: tempRoot, servers: [SERVER] },
    { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: `http://127.0.0.1:${profileServer.address().port}` },
  );
  const base = await listenApp(app);
  try {
    const ok = await fetch(`${base}/profile/ada`, { headers: { Cookie: 'civ13_session=secret' } });
    assert.equal(ok.status, 200);
    assert.equal(await ok.text(), '<p>/profile/ada</p>');
    assert.equal(upstreamAsked[0].cookie, undefined);
    assert.equal((await fetch(`${base}/profile/../secret`)).status, 404);
  } finally {
    await closeApp(app);
    profileServer.close();
  }
});

test('supports hotel_root config, validation, and --hotel-root CLI override', async () => {
  const good = { application_id: APP, public_key: PUBLIC, group_root: 'a', devtools: 'b' };
  assert.equal(checkConfig(good).hotel_root, null);
  assert.throws(() => checkConfig({ ...good, hotel_root: '' }), /hotel_root must be a folder/);
  assert.throws(() => checkConfig({ ...good, hotel_root: 123 }), /hotel_root must be a folder/);
  assert.deepEqual(parseCliArgs(['--config', 'c.json', '--hotel', 'delphine', '--hotel-root', 'D:/Hotel']).overrides, {
    hotel: 'delphine',
    hotel_root: 'D:/Hotel',
  });

  const pluginDir = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-hotel-root-'));
  const separateRoot = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-hotel-data-'));
  try {
    await mkdir(path.join(pluginDir, 'hotel'), { recursive: true });
    await writeFile(path.join(pluginDir, 'hotel', 'index.html'), '<html>hotel</html>');
    await writeFile(
      path.join(pluginDir, 'hotel.mjs'),
      `export class Hotel {
  constructor(game, files, land, root) { Object.assign(this, { game, files, land, root }); }
  async answer() { return [200, { root: this.root, land: this.land, gameRoot: this.game.root }]; }
}`,
    );
    const app = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        group_root: tempRoot,
        hotel: 'delphine',
        hotel_root: separateRoot,
        servers: [SERVER],
        plugin_dir: pluginDir,
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
    );
    const base = await listenApp(app);
    try {
      const res = await fetch(`${base}/api/hotel/start`, { headers: signedHeaders() });
      assert.equal(res.status, 200);
      assert.deepEqual(await res.json(), {
        root: path.join(separateRoot, 'delphine'),
        land: 'delphine',
        gameRoot: separateRoot,
      });
    } finally {
      await closeApp(app);
    }
  } finally {
    await rm(pluginDir, { recursive: true, force: true });
    await rm(separateRoot, { recursive: true, force: true });
  }
});

test('exposes /api/modes with summaries, modes_file precedence, join job validation, and hub UI', async () => {
  assert.deepEqual(parseCliArgs(['--config', 'c.json', '--modes-file', 'modes.json']).overrides, {
    modes_file: 'modes.json',
  });
  assert.deepEqual(playRequest({ op: 'join' }), { op: 'join' });
  assert.deepEqual(playRequest({ op: 'join', job: 'Engineer' }), { op: 'join', job: 'Engineer' });
  assert.deepEqual(playRequest({ op: 'join', job: '  Scout  ' }), { op: 'join', job: 'Scout' });
  for (const bad of ['', '   ', 'x'.repeat(65), 123, null]) {
    assert.equal(playRequest({ op: 'join', job: bad }), null);
  }

  const rootA = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-mode-a-'));
  const rootB = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-mode-b-'));
  const rootC = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-mode-c-'));
  const rootMissing = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-mode-missing-'));
  const modesFile = path.join(rootA, 'modes.json');
  try {
    const now = Date.now() / 1000;
    await writeFile(path.join(rootA, 'launcher-host-status.json'), JSON.stringify({
      schema: 1,
      sampled_at: now,
      status: {
        regions: {
          alpha: { state: 'awake', port: 1234, region_view: { players: 5 } },
          beta: { state: 'asleep', port: 1235, region_view: { players: 2 } },
          down: { state: 'offline', keep_down: true, region_view: { players: 99 } },
        },
      },
    }));
    await writeFile(path.join(rootB, 'launcher-host-status.json'), JSON.stringify({
      schema: 1,
      sampled_at: now,
      status: { regions: { main: { state: 'asleep', port: 2345 } } },
    }));
    await writeFile(path.join(rootC, 'launcher-host-status.json'), JSON.stringify({
      schema: 1,
      sampled_at: now,
      status: { regions: { main: { state: 'offline', port: 3456 } } },
    }));
    assert.deepEqual(await new Game(rootA).summary(now), { status: 'awake', worlds: 2, awake_worlds: 1, players: 7 });
    assert.deepEqual(await new Game(rootB).summary(now), { status: 'asleep', worlds: 1, awake_worlds: 0, players: null });
    assert.deepEqual(await new Game(rootC).summary(now), { status: 'offline', worlds: 1, awake_worlds: 0, players: null });
    assert.deepEqual(await new Game(rootMissing).summary(now), { status: 'unknown', worlds: 0, awake_worlds: 0, players: null });

    await writeFile(modesFile, JSON.stringify({
      modes: {
        alpha: {
          name: 'Should Lose To Config Games',
          kind: 'live',
          group_root: rootC,
        },
        shared: {
          name: 'From File',
          kind: 'external',
          join_url: 'byond://example.test:1981',
        },
        arena: {
          name: 'Arena',
          description: 'Short match arena.',
          category: 'Matches',
          kind: 'live',
          group_root: rootB,
          slots: [],
          planners: false,
          join_url: 'byond://example.test:1961',
        },
      },
    }));

    const app = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        servers: [SERVER],
        default_game_id: 'alpha',
        games: {
          alpha: {
            name: 'Alpha World',
            description: 'Main persistent world.',
            category: 'Persistent',
            group_root: rootA,
            slots: [1, 2],
            planners: false,
          },
        },
        modes: {
          shared: {
            name: 'From Config Modes',
            description: 'External desktop mode.',
            category: 'External',
            kind: 'external',
            group_root: rootC,
            join_url: 'byond://example.test:1999',
          },
        },
        modes_file: modesFile,
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
    );
    const base = await listenApp(app);
    try {
      const html = await (await fetch(`${base}/`)).text();
      assert.match(html, /id="hub"/);
      assert.match(html, /id="tab-hub"/);
      assert.match(html, /id="hub-byond-download"/);
      assert.match(html, /id="birth-job"/);
      assert.doesNotMatch(html, /<a href="hotel\/">/);

      const appJs = await (await fetch(`${base}/app.js`)).text();
      assert.match(appJs, /textContent: 'Play \(BYOND\)'/);
      assert.match(appJs, /Download BYOND/);
      assert.doesNotMatch(appJs, /textContent: `Open \$\{mode\.name\}`/);
      assert.doesNotMatch(appJs, /textContent: 'Join in BYOND'/);

      const unauth = await fetch(`${base}/api/modes`);
      assert.equal(unauth.status, 401);

      const modesBody = await (await fetch(`${base}/api/modes`, { headers: signedHeaders() })).json();
      assert.equal(modesBody.default_mode, 'alpha');
      assert.ok(modesBody.byond_client && typeof modesBody.byond_client === 'object');
      assert.match(modesBody.byond_client.version, /^\d+\.\d+$/);
      assert.match(modesBody.byond_client.url, /^https:\/\/www\.byond\.com\/download\/build\//);
      assert.equal(modesBody.byond_client.download_page, 'https://www.byond.com/download/');
      const byId = Object.fromEntries(modesBody.modes.map(m => [m.id, m]));
      assert.equal(byId.alpha.name, 'Alpha World');
      assert.equal(byId.alpha.primary, true);
      assert.equal(byId.alpha.status, 'awake');
      assert.equal(byId.alpha.players, 7);
      assert.equal(byId.alpha.awake_worlds, 1);
      assert.equal(byId.alpha.worlds, 2);
      assert.equal(byId.shared.name, 'From Config Modes');
      assert.equal(byId.shared.kind, 'external');
      assert.equal(byId.shared.status, 'offline');
      assert.equal(byId.shared.join_url, 'byond://example.test:1999');
      assert.equal(byId.arena.name, 'Arena');
      assert.equal(byId.arena.kind, 'live');
      assert.equal(byId.arena.status, 'asleep');
      assert.equal(byId.arena.join_url, 'byond://example.test:1961');
    } finally {
      await closeApp(app);
    }
  } finally {
    await rm(rootA, { recursive: true, force: true });
    await rm(rootB, { recursive: true, force: true });
    await rm(rootC, { recursive: true, force: true });
    await rm(rootMissing, { recursive: true, force: true });
  }
});

test('serves safe /sprite/ PNGs with direction fallback, music volume UI, and fov/aim_cross client hooks', async () => {
  const dirCalls = [];
  const dirAwareDecode = () => ({
    width: 2,
    height: 2,
    sheet: { width: 2, height: 2 },
    findState: name => (name === 'combat' || name === 'cross3' ? { name, frames: 1, dirs: 4 } : null),
    frameIndex: (_state, dir) => ([1, 2, 4, 8].includes(dir) ? 0 : -1),
    frame: (_state, dir) => {
      dirCalls.push(dir);
      return new Uint8Array([
        dir * 20, 0, 0, 255, 0, 255, 0, 255,
        0, 0, 255, 255, 255, 255, 255, 255,
      ]);
    },
  });
  const app = await createApp(
    { port: 0, application_id: APP, public_key: PUBLIC, group_root: tempRoot, servers: [SERVER] },
    { decodeDmi: dirAwareDecode, ingameRender: 'export {};', profileOrigin: null },
  );
  const base = await listenApp(app);
  try {
    const ok = await fetch(`${base}/sprite/civ13/gaia?source=${encodeURIComponent('icons/a.dmi')}&state=combat&dir=4`);
    assert.equal(ok.status, 200);
    assert.equal(ok.headers.get('content-type'), 'image/png');
    assert.equal(Buffer.from(await ok.arrayBuffer()).subarray(1, 4).toString(), 'PNG');
    assert.equal(dirCalls.at(-1), 4);

    // Invalid dir falls back to south (2)
    const fallback = await fetch(`${base}/sprite/gaia?source=${encodeURIComponent('icons/a.dmi')}&state=combat&dir=99`);
    assert.equal(fallback.status, 200);
    assert.equal(dirCalls.at(-1), 2);

    // Traversal, symlink, non-icons prefix, and non-image extensions are rejected
    for (const bad of [
      '/sprite/gaia?source=../secret.dmi&state=combat',
      '/sprite/gaia?source=icons/../../secret.dmi&state=combat',
      '/sprite/gaia?source=icons/link.dmi&state=combat',
      '/sprite/gaia?source=sound/a.ogg&state=combat',
      '/sprite/gaia?source=icons/a.txt&state=combat',
    ]) {
      assert.equal((await fetch(`${base}${bad}`)).status, 404, bad);
    }

    const html = await (await fetch(`${base}/`)).text();
    assert.match(html, /id="music-volume"/);
    assert.match(html, /id="aim-cross"/);
  } finally {
    await closeApp(app);
  }

  const coreDm = await readFile(new URL('../../core/modules/discord/discord_activity.dm', import.meta.url), 'utf8');
  assert.match(coreDm, /proc\/hear_loop\(channel, file, volume, repeat = TRUE, offset = 0, music = FALSE\)/);
  const soundJs = await readFile(new URL('./public/sound.js', import.meta.url), 'utf8');
  assert.match(soundJs, /MUSIC_VOLUME/);
  assert.match(soundJs, /#musicOut/);
  assert.match(soundJs, /loop\.finished/);
  const playJs = await readFile(new URL('./public/play.js', import.meta.url), 'utf8');
  assert.match(playJs, /aim_cross/);
  assert.match(playJs, /music-volume/);
});

test('supports launcher voice_attach, voice_detach, push-to-talk inputs, and launcher WebView2 bridge', async () => {
  const validKey = 'abcdefghijklmnopqrstuvwxyz0123456789ABCD';
  assert.deepEqual(playRequest({ op: 'voice_attach', key: validKey, age: 1 }), { op: 'voice_attach', key: validKey, age: 1 });
  assert.deepEqual(playRequest({ op: 'voice_detach' }), { op: 'voice_detach' });
  assert.equal(playRequest({ op: 'voice_attach', key: 'short', age: 1 }), null);
  assert.equal(playRequest({ op: 'voice_attach', key: validKey, age: 0 }), null);
  assert.equal(playRequest({ op: 'voice_attach', key: `${validKey}!`, age: 1 }), null);
  assert.deepEqual(
    playRequest({ op: 'input', inputs: [{ do: 'voice_talk', held: 1 }, { do: 'voice_team', held: 0 }, { do: 'voice_radio', held: 1 }] }),
    { op: 'input', inputs: [{ do: 'voice_talk', held: 1 }, { do: 'voice_team', held: 0 }, { do: 'voice_radio', held: 1 }] },
  );
  assert.equal(
    parseCliArgs(['--config', 'c.json', '--game-join-url', 'byond://play.valzargaming.com:1714']).overrides.default_game_join_url,
    'byond://play.valzargaming.com:1714',
  );

  const plays = [];
  const fakeGame = {
    async lands() { return [{ id: 'asia', port: 1716 }]; },
    async frame() {
      return {
        watch: 9,
        frame: { reset: true, icons: [], appearances: [], name: 'Tester', playing: true, lobby: false, screen: [], overlay: [] },
      };
    },
    async play(port, args) {
      plays.push({ port, args });
      return { ok: true, voice: args.op === 'voice_attach' ? 1 : 0 };
    },
  };
  const voiceRoot = await mkdtemp(path.join(os.tmpdir(), 'da-voice-'));
  const app = await createApp({
    port: 0,
    application_id: APP,
    public_key: PUBLIC,
    everyone: true,
    group_root: voiceRoot,
    default_game_join_url: 'byond://play.valzargaming.com:1714',
  }, { game: fakeGame, decodeDmi: mockDecodeDmi, ingameRender: '// stub', planners: false, hotel: false });
  try {
    const base = await listenApp(app);
    const headers = signedHeaders();
    const modesRes = await fetch(`${base}/api/modes`, { headers });
    assert.equal(modesRes.status, 200);
    const modesBody = await modesRes.json();
    assert.equal(modesBody.modes[0].join_url, 'byond://play.valzargaming.com:1714');

    const watchRes = await fetch(`${base}/api/watch`, { method: 'POST', headers: { ...headers, 'Content-Type': 'application/json' }, body: '{}' });
    const { view } = await watchRes.json();
    const frameRes = await fetch(`${base}/api/frame?view=${view}&got=0`, { headers });
    assert.equal(frameRes.status, 200);

    const attachRes = await fetch(`${base}/api/play`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({ view, op: 'voice_attach', key: validKey, age: 1 }),
    });
    assert.equal(attachRes.status, 200);
    const attached = await attachRes.json();
    assert.equal(attached.voice, 1);
    // Uses public host from join_url combined with the active land's actual port (1716, not 1714).
    assert.equal(attached.voice_url, 'byond://play.valzargaming.com:1716');
    assert.equal(plays.at(-1).port, 1716);
    assert.equal(plays.at(-1).args.op, 'voice_attach');
    assert.equal(plays.at(-1).args.key, validKey);
    assert.equal(plays.at(-1).args.age, 1);

    const badAttach = await fetch(`${base}/api/play`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({ view, op: 'voice_attach', key: validKey, age: 0 }),
    });
    assert.equal(badAttach.status, 400);

    const detachRes = await fetch(`${base}/api/play`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({ view, op: 'voice_detach' }),
    });
    assert.equal(detachRes.status, 200);
    assert.equal((await detachRes.json()).voice, 0);

    const html = await (await fetch(`${base}/`)).text();
    assert.match(html, /id="voice-talk"/);
    assert.match(html, /id="voice-team"/);
  } finally {
    await closeApp(app);
    await rm(voiceRoot, { recursive: true, force: true });
  }

  const appJs = await readFile(new URL('./public/app.js', import.meta.url), 'utf8');
  assert.match(appJs, /launcher_hello/);
  assert.match(appJs, /voice_state/);
  const playJs2 = await readFile(new URL('./public/play.js', import.meta.url), 'utf8');
  assert.match(playJs2, /setLauncherVoice/);
  assert.match(playJs2, /voice_talk/);
});

test('supports multi-dir icon_dirs/sound_dirs, custom limb_masks/mask_sets, TGUI 5 iframe bootstrap, and lobby<->slot elsewhere handoff', async () => {
  const { formatStatusSnapshot } = await import('./public/inspector.js');
  const statusView = formatStatusSnapshot({
    name: 'Urist',
    stat: 0,
    world: 'Copperdelve',
    storey: -1,
    storey_name: 'Caverns (-1)',
    area: 'Great Hall',
    profession: 'Miner',
    mood: 'Content',
    active_side: 'Right',
    active_hand: 'Iron Pickaxe',
  });
  assert.deepEqual(
    statusView.rows.slice(0, 5),
    [
      { label: 'World', value: 'Copperdelve' },
      { label: 'Storey', value: 'Caverns (-1)' },
      { label: 'Area', value: 'Great Hall' },
      { label: 'Role', value: 'Miner' },
      { label: 'Mood', value: 'Content' },
    ],
  );

  // pageForFrame patches TGUI 5 tgui.html hostname guard for opaque-origin iframes
  const tguiHtml = "<head><script type='text/javascript'>var isByond = window.cef_to_byond && location.hostname === '127.0.0.1';</script></head><body></body>";
  const framed = pageForFrame(tguiHtml, '/window/fortress/lobby/', '/game-page.js');
  assert.match(framed, /\(location\.hostname === '127\.0\.0\.1' \|\| Boolean\(window\.cef_to_byond\)\)/);
  assert.match(framed, /<script type="text\/game">/);

  // Game-page bridge resolves Byond.winget callbacks so TGUI 5 awaits never hang
  const gamePageJs = await readFile(new URL('./public/game-page.js', import.meta.url), 'utf8');
  assert.match(gamePageJs, /byond:\\\/\\\/winget\\\?/);

  const fortRoot = await mkdtemp(path.join(os.tmpdir(), 'civ13-core-fortress-'));
  const fortSockets = new Set();
  const makeTopicServer = handler => {
    const asked = [];
    const srv = net.createServer(socket => {
      fortSockets.add(socket);
      let buffer = Buffer.alloc(0);
      socket.on('close', () => fortSockets.delete(socket));
      socket.on('data', chunk => {
        buffer = Buffer.concat([buffer, chunk]);
        while (buffer.length >= 4) {
          const len = buffer.readUInt16BE(2);
          if (buffer.length < 4 + len) break;
          const query = buffer.toString('latin1', 9, 4 + len - 1);
          buffer = buffer.subarray(4 + len);
          const params = new URLSearchParams(query);
          const action = params.get('action');
          const args = JSON.parse(params.get('args'));
          asked.push({ action, args });
          socket.write(encodeReply(handler(args, action)));
        }
      });
    });
    return { srv, asked };
  };

  let lobbyMode = 'lobby';
  let fort1Mode = 'absent';
  let fort1Server, lobbyServer;
  const lobbyRpc = makeTopicServer((args, action) => {
    if (action !== 'discord_watch') return { ok: 1, result: { ok: 1 } };
    if (lobbyMode === 'redirect_fort1') {
      lobbyMode = 'lobby';
      return { ok: 0, error: 'elsewhere', detail: String(fort1Server.address().port) };
    }
    if (lobbyMode === 'redirect_dead') {
      return { ok: 0, error: 'elsewhere', detail: '65432' };
    }
    return {
      ok: 1,
      result: {
        watch: 11,
        frame: 1,
        part: 1,
        parts: 1,
        text: JSON.stringify({
          region: [1, 1, 1, 1, 1],
          center: [1, 1],
          cells: [[1, 1, 0, 1]],
          name: 'Lobby Urist',
          reset: 1,
          playing: 1,
          icons: [{ source: 'dwarfs/icons/dwarf.dmi' }],
          appearances: [{ icon: 1, icon_state: 'idle' }],
          limb_masks: 'dwarfs/icons/effects/limb_masks_dwarf.dmi',
          mask_sets: { goblin: 'dwarfs/icons/effects/limb_masks_goblin.dmi' },
          limbs: { 1: { layer: 4, spot: [0, 0, 0], moves: [] } },
        }),
      },
    };
  });
  const fort1Rpc = makeTopicServer((args, action) => {
    if (action !== 'discord_watch') return { ok: 1, result: { ok: 1 } };
    if (fort1Mode === 'absent' && !args.transfer) return { ok: 0, error: 'absent' };
    if (fort1Mode === 'return_lobby') {
      fort1Mode = 'absent';
      return { ok: 0, error: 'elsewhere', detail: String(lobbyServer.address().port) };
    }
    return {
      ok: 1,
      result: {
        watch: 22,
        frame: 1,
        part: 1,
        parts: 1,
        text: JSON.stringify({
          region: [1, 1, 1, 1, 1],
          center: [1, 1],
          cells: [[1, 1, 0, 1]],
          name: 'Fortress Urist',
          reset: 1,
          playing: 1,
          icons: [{ source: 'dwarfs/icons/dwarf.dmi' }],
          appearances: [{ icon: 1, icon_state: 'idle' }],
        }),
      },
    };
  });
  lobbyServer = lobbyRpc.srv;
  fort1Server = fort1Rpc.srv;

  try {
    await new Promise(resolve => lobbyServer.listen(0, '127.0.0.1', resolve));
    await new Promise(resolve => fort1Server.listen(0, '127.0.0.1', resolve));
    const lobbyPort = lobbyServer.address().port;
    const fort1Port = fort1Server.address().port;

    await mkdir(path.join(fortRoot, 'lobby', 'icons'), { recursive: true });
    await mkdir(path.join(fortRoot, 'lobby', 'dwarfs', 'icons', 'effects'), { recursive: true });
    await mkdir(path.join(fortRoot, 'lobby', 'sound', 'effects'), { recursive: true });
    await mkdir(path.join(fortRoot, 'lobby', 'dwarfs', 'sounds', 'tools'), { recursive: true });
    await mkdir(path.join(fortRoot, 'lobby', 'tgui', 'public'), { recursive: true });
    await mkdir(path.join(fortRoot, 'fort1', 'dwarfs', 'icons'), { recursive: true });
    await writeFile(path.join(fortRoot, 'lobby', 'icons', 'base.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'lobby', 'dwarfs', 'icons', 'dwarf.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'lobby', 'dwarfs', 'icons', 'effects', 'limb_masks_dwarf.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'lobby', 'dwarfs', 'icons', 'effects', 'limb_masks_goblin.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'fort1', 'dwarfs', 'icons', 'dwarf.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'lobby', 'sound', 'effects', 'hit.ogg'), 'OggS-hit');
    await writeFile(path.join(fortRoot, 'lobby', 'dwarfs', 'sounds', 'tools', 'axe.ogg'), 'OggS-axe');
    await writeFile(path.join(fortRoot, 'lobby', 'tgui', 'public', 'tgui.bundle.js'), '// tgui5');
    await writeFile(path.join(fortRoot, 'lobby', 'tgui', 'public', 'tgui-say.bundle.css'), 'body{}');
    await writeFile(path.join(fortRoot, 'lobby', 'tgui', 'public', 'tgui-polyfill.min.js'), '// poly');
    await mkdir(path.join(fortRoot, 'lobby', 'html', 'font-awesome', 'webfonts'), { recursive: true });
    await writeFile(path.join(fortRoot, 'lobby', 'html', 'font-awesome', 'webfonts', 'fa-solid-900.woff'), 'font');
    await writeFile(path.join(fortRoot, 'outside.dmi'), 'x');
    await writeFile(path.join(fortRoot, 'outside.ogg'), 'x');
    await symlink(path.join(fortRoot, 'outside.dmi'), path.join(fortRoot, 'lobby', 'dwarfs', 'icons', 'escape.dmi'));
    await symlink(path.join(fortRoot, 'outside.ogg'), path.join(fortRoot, 'lobby', 'dwarfs', 'sounds', 'escape.ogg'));
    await writeFile(path.join(fortRoot, 'discordplay-token.txt'), `${TOKEN}\n`);

    const now = Date.now() / 1000;
    const statusJson = {
      schema: 1,
      sampled_at: now,
      status: {
        regions: {
          lobby: { state: 'awake', port: lobbyPort, kind: 'PS13_LOBBY', world: { ready: 1, clients: 2 } },
          fort1: { state: 'stopped', port: fort1Port, kind: 'PS13_FORT' },
          fort2: { state: 'stopped', port: 65432, kind: 'PS13_FORT' },
        },
      },
    };
    await writeFile(path.join(fortRoot, 'launcher-host-status.json'), JSON.stringify(statusJson));

    // Verify topic.mjs summary() falls back to world.clients, lands() returns kind, and allLands() includes stopped slots
    const g = new Game(fortRoot);
    assert.deepEqual(await g.summary(now), { status: 'awake', worlds: 3, awake_worlds: 1, players: 2 });
    assert.deepEqual(await g.lands(now), [{ id: 'lobby', port: lobbyPort, kind: 'PS13_LOBBY' }]);
    assert.equal((await g.allLands(now)).length, 3);

    // Verify iconPath() multi-dir + symlink safety
    const lobbyDir = path.join(fortRoot, 'lobby');
    assert.equal(await iconPath(lobbyDir, 'dwarfs/icons/dwarf.dmi'), null);
    assert.ok(await iconPath(lobbyDir, 'dwarfs/icons/dwarf.dmi', ['icons', 'dwarfs/icons']));
    assert.ok(await iconPath(lobbyDir, 'icons/base.dmi', ['icons', 'dwarfs/icons']));
    assert.equal(await iconPath(lobbyDir, 'dwarfs/icons/escape.dmi', ['icons', 'dwarfs/icons']), null);
    assert.equal(await iconPath(lobbyDir, 'dwarfs/icons/../../outside.dmi', ['icons', 'dwarfs/icons']), null);

    const maskDecode = () => ({
      width: 2,
      height: 2,
      sheet: { width: 2, height: 2 },
      findState: name => ({ name, frames: 1, dirs: 1 }),
      frameIndex: (_state, dir) => (dir === 2 ? 0 : -1),
      frame: () => new Uint8Array([255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255]),
    });

    const app = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        servers: [SERVER],
        games: {
          fortress: {
            name: 'Fortress Mode',
            group_root: fortRoot,
            tgui_dir: 'tgui/public',
            tgui_regex: '^(tgui(?:-common|-panel|-say)?\\.bundle|tgui-polyfill\\.min)\\.(js|css)$',
            icon_dirs: ['icons', 'dwarfs/icons'],
            sound_dirs: ['sound', 'dwarfs/sounds'],
            lobby_land: 'lobby',
            slots: [],
            planners: false,
          },
        },
      },
      { decodeDmi: maskDecode, ingameRender: 'export {};', profileOrigin: null },
    );
    const base = await listenApp(app);
    try {
      // Multi-dir /sprite/ & /sound/ & TGUI /window/ checks
      assert.equal((await fetch(`${base}/sprite/fortress/lobby?source=${encodeURIComponent('dwarfs/icons/dwarf.dmi')}&state=idle`)).status, 200);
      assert.equal((await fetch(`${base}/sprite/fortress/lobby?source=${encodeURIComponent('icons/base.dmi')}&state=idle`)).status, 200);
      assert.equal((await fetch(`${base}/sprite/fortress/lobby?source=${encodeURIComponent('dwarfs/icons/escape.dmi')}&state=idle`)).status, 404);
      assert.equal((await fetch(`${base}/sound/fortress/lobby/effects/hit.ogg`)).status, 200);
      assert.equal((await fetch(`${base}/sound/fortress/lobby/dwarfs/sounds/tools/axe.ogg`)).status, 200);
      assert.equal((await fetch(`${base}/sound/fortress/lobby/dwarfs/sounds/escape.ogg`)).status, 404);
      assert.equal((await fetch(`${base}/sound/fortress/lobby/dwarfs/sounds/../../outside.ogg`)).status, 404);
      assert.equal((await fetch(`${base}/window/fortress/lobby/tgui.bundle.js`)).status, 200);
      assert.equal((await fetch(`${base}/window/fortress/lobby/tgui-say.bundle.css`)).status, 200);
      assert.equal((await fetch(`${base}/window/fortress/lobby/tgui-polyfill.min.js`)).status, 200);
      assert.equal((await fetch(`${base}/window/fortress/lobby/evil.js`)).status, 404);
      // The icon fonts of a window come too, and a refusal still says who may read it.
      const font = await fetch(`${base}/window/fortress/lobby/fa-solid-900.woff`);
      assert.deepEqual([font.status, font.headers.get('content-type'), font.headers.get('access-control-allow-origin')], [200, 'font/woff', '*']);
      const noFont = await fetch(`${base}/window/fortress/lobby/tgfont.woff2`);
      assert.deepEqual([noFont.status, noFont.headers.get('access-control-allow-origin')], [404, '*']);

      // 1. Fresh connect lands on lobby, receives dwarfs/icons sprite + custom limb_masks + mask_sets
      const w = await (await fetch(`${base}/api/watch`, {
        method: 'POST',
        headers: signedHeaders(),
        body: JSON.stringify({ game: 'fortress' }),
      })).json();
      const f1 = await (await fetch(`${base}/api/frame?view=${w.view}&got=0`, { headers: signedHeaders() })).json();
      assert.equal(f1.land, 'lobby');
      assert.equal(f1.name, 'Lobby Urist');
      assert.equal(f1.sprites.length, 1);
      assert.ok(Array.isArray(f1.masks) && f1.masks.length > 0);
      assert.ok(Array.isArray(f1.mask_sets?.goblin) && f1.mask_sets.goblin.length > 0);

      // 2. Lobby redirects via elsewhere -> fort1 port EVEN BEFORE status file flips fort1 from 'stopped' to 'awake'
      lobbyMode = 'redirect_fort1';
      const f2 = await (await fetch(`${base}/api/frame?view=${w.view}&got=${f1.number}`, { headers: signedHeaders() })).json();
      assert.equal(f2.land, 'fort1');
      assert.equal(f2.name, 'Fortress Urist');
      assert.equal(fort1Rpc.asked.at(-1).args.transfer, 1);

      // 3. Fort1 redirects back via elsewhere -> lobby port
      fort1Mode = 'return_lobby';
      const f3 = await (await fetch(`${base}/api/frame?view=${w.view}&got=${f2.number}`, { headers: signedHeaders() })).json();
      assert.equal(f3.land, 'lobby');
      assert.equal(f3.name, 'Lobby Urist');
      assert.equal(lobbyRpc.asked.at(-1).args.transfer, 1);

      // 4. When both lobby and fort1 are awake and player has active dwarf in fort1, non-lobby fort1 is probed first
      fort1Mode = 'active';
      statusJson.status.regions.fort1.state = 'awake';
      statusJson.sampled_at = Date.now() / 1000;
      await writeFile(path.join(fortRoot, 'launcher-host-status.json'), JSON.stringify(statusJson));
      const w2 = await (await fetch(`${base}/api/watch`, {
        method: 'POST',
        headers: signedHeaders(),
        body: JSON.stringify({ game: 'fortress' }),
      })).json();
      const f4 = await (await fetch(`${base}/api/frame?view=${w2.view}&got=0`, { headers: signedHeaders() })).json();
      assert.equal(f4.land, 'fort1');
      assert.equal(f4.name, 'Fortress Urist');

      // 5. Redirecting to a declared slot whose port is not listening yet yields waiting='waking'
      fort1Mode = 'absent';
      lobbyMode = 'redirect_dead';
      const w3 = await (await fetch(`${base}/api/watch`, {
        method: 'POST',
        headers: signedHeaders(),
        body: JSON.stringify({ game: 'fortress' }),
      })).json();
      const f5 = await (await fetch(`${base}/api/frame?view=${w3.view}&got=0`, { headers: signedHeaders() })).json();
      assert.equal(f5.waiting, 'waking');
      assert.match(f5.message, /starting up/i);

      // 6. Fresh-character #enter() receiving elsewhere to an asleep/stopped world reports 'asleep' without probing its port
      const w4 = await (await fetch(`${base}/api/watch`, {
        method: 'POST',
        headers: signedHeaders(),
        body: JSON.stringify({ game: 'fortress', fresh: true }),
      })).json();
      const f6 = await (await fetch(`${base}/api/frame?view=${w4.view}&got=0`, { headers: signedHeaders() })).json();
      assert.equal(f6.waiting, 'asleep');
      assert.match(f6.message, /asleep now/i);

      // Config validation rejects unsafe icon_dirs, sound_dirs, and lobby_land
      const baseCfg = { application_id: APP, public_key: PUBLIC, devtools: 'b' };
      assert.throws(() => checkConfig({ ...baseCfg, games: { g: { group_root: fortRoot, icon_dirs: ['../evil'] } } }));
      assert.throws(() => checkConfig({ ...baseCfg, games: { g: { group_root: fortRoot, sound_dirs: [] } } }));
      assert.throws(() => checkConfig({ ...baseCfg, games: { g: { group_root: fortRoot, lobby_land: 'BAD!' } } }));
    } finally {
      await closeApp(app);
    }
  } finally {
    for (const s of fortSockets) s.destroy();
    lobbyServer?.close();
    fort1Server?.close();
    await rm(fortRoot, { recursive: true, force: true });
  }
});

test('proxies authenticated POST /api/translate to loopback translator_url with bounds checks', async () => {
  const goodCfg = { application_id: APP, public_key: PUBLIC, group_root: 'a', devtools: 'b' };
  assert.equal(checkConfig(goodCfg).translator_url, null);
  assert.equal(checkConfig({ ...goodCfg, translator_url: 'http://127.0.0.1:45305/' }).translator_url, 'http://127.0.0.1:45305');
  assert.equal(checkConfig({ ...goodCfg, translator_url: 'http://localhost:45306' }).translator_url, 'http://localhost:45306');
  for (const bad of ['https://127.0.0.1:45305', 'http://example.com:45305', 'http://127.0.0.1', 'http://127.0.0.1:45305/translate', 'ftp://127.0.0.1:45305']) {
    assert.throws(() => checkConfig({ ...goodCfg, translator_url: bad }), bad);
  }
  assert.deepEqual(parseCliArgs(['--config', 'c.json', '--translator-url', 'http://127.0.0.1:45305']).overrides, {
    translator_url: 'http://127.0.0.1:45305',
  });

  // Unconfigured server returns 503 for authenticated callers and 401 for unauthenticated callers.
  const offApp = await createApp(
    { port: 0, application_id: APP, public_key: PUBLIC, group_root: tempRoot, servers: [SERVER] },
    { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
  );
  const offBase = await listenApp(offApp);
  try {
    assert.equal((await fetch(`${offBase}/api/translate`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hola', target: 'en' }),
    })).status, 401);
    const unconf = await fetch(`${offBase}/api/translate`, {
      method: 'POST',
      headers: { ...signedHeaders(), 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hola', target: 'en' }),
    });
    assert.equal(unconf.status, 503);
    assert.equal((await unconf.json()).error, 'unconfigured');
  } finally {
    await closeApp(offApp);
  }

  // Configured server proxies valid requests and enforces auth and size limits.
  const seen = [];
  const translatorSrv = http.createServer((req, res) => {
    let body = '';
    req.on('data', chunk => { body += chunk; });
    req.on('end', () => {
      seen.push({ method: req.method, url: req.url, body: JSON.parse(body || '{}') });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ source: 'es', translation: 'hello friends' }));
    });
  });
  await new Promise(resolve => translatorSrv.listen(0, '127.0.0.1', resolve));
  const onApp = await createApp(
    {
      port: 0,
      application_id: APP,
      public_key: PUBLIC,
      group_root: tempRoot,
      servers: [SERVER],
      translator_url: `http://127.0.0.1:${translatorSrv.address().port}`,
    },
    { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
  );
  const onBase = await listenApp(onApp);
  try {
    const ok = await fetch(`${onBase}/api/translate`, {
      method: 'POST',
      headers: { ...signedHeaders(), 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hola amigos', source: 'es', target: 'en' }),
    });
    assert.equal(ok.status, 200);
    assert.deepEqual(await ok.json(), { source: 'es', translation: 'hello friends' });
    assert.deepEqual(seen[0], { method: 'POST', url: '/translate', body: { text: 'hola amigos', target: 'en', source: 'es' } });

    const tooLong = await fetch(`${onBase}/api/translate`, {
      method: 'POST',
      headers: { ...signedHeaders(), 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'a'.repeat(501), target: 'en' }),
    });
    assert.equal(tooLong.status, 413);

    const tooBig = await fetch(`${onBase}/api/translate`, {
      method: 'POST',
      headers: { ...signedHeaders(), 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'a'.repeat(3000), target: 'en' }),
    });
    assert.equal(tooBig.status, 413);

    const badLang = await fetch(`${onBase}/api/translate`, {
      method: 'POST',
      headers: { ...signedHeaders(), 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hola', target: 'english' }),
    });
    assert.equal(badLang.status, 400);
  } finally {
    await closeApp(onApp);
    translatorSrv.close();
  }

  const playJs = await readFile(new URL('./public/play.js', import.meta.url), 'utf8');
  assert.match(playJs, /\/api\/translate/);
  assert.match(playJs, /export async function translateText/);
});

test('proxies allowlisted /radio-music/<file>.mp3, rejects traversal, and validates sound.js/windowCall contracts', async () => {
  const seen = [];
  const upstream = http.createServer((req, res) => {
    seen.push({ method: req.method, url: req.url, range: req.headers.range ?? null });
    if (req.url === '/civ13-radio/track_01-mix.mp3') {
      res.writeHead(200, { 'Content-Type': 'audio/mpeg', 'Accept-Ranges': 'bytes', 'Location': 'https://evil.example/x' });
      res.end(Buffer.from('ID3FAKE'));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise(resolve => upstream.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${upstream.address().port}`;
  const app = await createApp(
    {
      port: 0,
      application_id: APP,
      public_key: PUBLIC,
      group_root: tempRoot,
      servers: [SERVER],
      radio_music_origin: origin,
    },
    { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
  );
  const base = await listenApp(app);
  try {
    const okRes = await fetch(`${base}/radio-music/track_01-mix.mp3`, { headers: { Range: 'bytes=0-6' } });
    assert.equal(okRes.status, 200);
    assert.equal(okRes.headers.get('content-type'), 'audio/mpeg');
    assert.equal(okRes.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(okRes.headers.get('location'), null);
    assert.equal(await okRes.text(), 'ID3FAKE');
    assert.deepEqual(seen.at(-1), { method: 'GET', url: '/civ13-radio/track_01-mix.mp3', range: 'bytes=0-6' });

    for (const bad of [
      '/radio-music/../secret.mp3',
      '/radio-music/%2e%2e/secret.mp3',
      '/radio-music/.hidden.mp3',
      '/radio-music/a..b.mp3',
      '/radio-music/sub/track.mp3',
      '/radio-music/track.ogg',
    ]) {
      assert.equal((await fetch(`${base}${bad}`)).status, 404, `expected 404 for ${bad}`);
    }
    assert.equal((await fetch(`${base}/radio-music/track_01-mix.mp3`, { method: 'POST' })).status, 405);

    const parsedCli = parseCliArgs(['--config', 'c.json', '--radio-music-origin', 'https://music.example.test']);
    assert.equal(parsedCli.overrides.radio_music_origin, 'https://music.example.test');
    const parsedOff = parseCliArgs(['--config', 'c.json', '--no-radio-music']);
    assert.equal(parsedOff.overrides.radio_music_origin, null);

    const { radioMusicUrl } = await import('./public/sound.js');
    assert.equal(radioMusicUrl('march.mp3'), '/radio-music/march.mp3');
    assert.equal(radioMusicUrl({ file: 'march_2.mp3' }), '/radio-music/march_2.mp3');
    assert.equal(radioMusicUrl({ url: 'https://civ13.github.io/civ13-radio/song-1.mp3' }), '/radio-music/song-1.mp3');
    assert.equal(radioMusicUrl('../evil.mp3'), null);
    assert.equal(radioMusicUrl('https://evil.example/civ13-radio/../../x.mp3'), null);
    assert.equal(radioMusicUrl('track.wav'), null);

    const playJs = await readFile(new URL('./public/play.js', import.meta.url), 'utf8');
    const gamePageJs = await readFile(new URL('./public/game-page.js', import.meta.url), 'utf8');
    const appJs = await readFile(new URL('./public/app.js', import.meta.url), 'utf8');
    const keysJs = await readFile(new URL('./public/keys.js', import.meta.url), 'utf8');
    assert.match(playJs, /sounds\.radioMusic\(/);
    assert.match(playJs, /function windowCalls\(/);
    assert.match(playJs, /PTT_KEY/);
    assert.match(gamePageJs, /BLOCKED_CALLS/);
    assert.match(gamePageJs, /event\.data\?\.calls/);
    assert.match(appJs, /SET_USER_VOICE_SETTINGS/);
    assert.match(appJs, /body\.play\?\.voice_mix/);
    assert.match(keysJs, /export const PTT_KEY = 'v'/);
  } finally {
    await closeApp(app);
    upstream.closeAllConnections?.();
    await new Promise(resolve => upstream.close(resolve));
  }
});

test('a game that names its presses gets only those buttons', async () => {
  const { ACTIONS, offers, PHONE, phonePages, spare } = await import('./public/keys.js');
  assert.deepEqual(phonePages(null), PHONE);
  const offered = new Set(['help', 'swap', 'drop', 'prone', 'face']);
  assert.deepEqual(phonePages(offered), [['help', 'swap', 'drop', 'prone', 'commands', 'face']]);
  assert.deepEqual(ACTIONS.filter(a => offers(offered, a.id)).map(a => a.id).sort(), [...offered].sort());
  assert.ok(offers(offered, 'zone8') && !offers(offered, 'craft'));
  // The game's own overlay keeps a part whose button the page left out.
  assert.ok(spare('craft') && spare('drop', offered) && !spare('craft', offered));
});

test("a game window learns its place and gets the size it asks for", async () => {
  const told = [], answers = [];
  const window = { devicePixelRatio: 2, screenX: 10, screenY: 20, Byond: { __callbacks__: [answer => answers.push(answer)] } };
  const context = vm.createContext({
    window, civ13: { tell: message => told.push(message) }, innerWidth: 300, innerHeight: 200, URLSearchParams, queueMicrotask, Map, Set,
    document: { getElementById: () => null }, navigator: { userAgent: 'Chrome/1' }, addEventListener() {},
  });
  vm.runInContext(await readFile(new URL('./public/game-page.js', import.meta.url), 'utf8'), context);
  window.cef_to_byond('byond://winget?id=w&property=pos&callback=Byond.__callbacks__[0]');
  await new Promise(done => setImmediate(done));
  assert.deepEqual(JSON.parse(JSON.stringify(answers)), [{ pos: { x: 20, y: 40 }, size: { x: 600, y: 400 } }]);
  window.cef_to_byond('byond://winset?id=w&size=1960x1400');
  window.cef_to_byond('byond://winset?id=w&pos=5,5');
  assert.deepEqual(JSON.parse(JSON.stringify(told)), [{ op: 'size', width: 980, height: 700 }]);
});

test('browser voice gateway codec, sealed token, CSWSH, and RFC 6455 framing', async () => {
  const { createCipheriv, hkdfSync, randomBytes } = await import('node:crypto');
  const {
    checkVoiceGatewayConfig,
    CODEC_IMA_ADPCM,
    decodeRmadPacket,
    encodeRmadPacket,
    isAllowedVoiceOrigin,
    openSealedVoiceToken,
    parseHostPort,
    takeTcpVoiceFrames,
    unwrapWsVoiceFrame,
    voiceTokenId,
    wrapTcpVoiceFrame,
    WsFrameDecoder,
  } = await import('./voice_gateway.mjs');

  // Default disabled & validation
  assert.equal(checkVoiceGatewayConfig(null), null);
  assert.equal(checkVoiceGatewayConfig(false), null);
  assert.equal(checkVoiceGatewayConfig(undefined), null);
  const cfg = checkVoiceGatewayConfig({ router_port: 47400, allowed_origins: ['https://play.example.com'] });
  assert.equal(cfg.router_host, '127.0.0.1');
  assert.equal(cfg.codec, 'ima_adpcm');
  assert.equal(cfg.codec_id, 2);
  assert.throws(() => checkVoiceGatewayConfig({ router_port: 0 }));
  assert.throws(() => checkVoiceGatewayConfig({ router_port: 47400, codec: 'opus' }));
  assert.throws(() => checkVoiceGatewayConfig({ router_port: 47400, token_url: 'ftp://example.com/tok' }));
  assert.deepEqual(parseHostPort('127.0.0.1:47400'), { router_host: '127.0.0.1', router_port: 47400 });
  assert.deepEqual(parseHostPort('[::1]:47401'), { router_host: '::1', router_port: 47401 });
  const cli = parseCliArgs(['--config', 'c.json', '--voice-router', '127.0.0.1:47400', '--voice-token-url', 'http://127.0.0.1:47401/voice/token', '--voice-world', 'gaia', '--voice-codec', 's16le']);
  assert.deepEqual(cli.overrides.voice_gateway, { router_host: '127.0.0.1', router_port: 47400, token_url: 'http://127.0.0.1:47401/voice/token', world: 'gaia', codec: 's16le' });

  // AES-256-GCM sealed token round-trip matching Civilizationbot VoiceLobbies::seal()
  const key = 'V'.repeat(43);
  const tokenId = voiceTokenId(key);
  const sealKey = Buffer.from(hkdfSync('sha256', Buffer.from(key, 'utf8'), Buffer.alloc(0), Buffer.from('civ13-voice-seal', 'utf8'), 32));
  const nonce = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', sealKey, nonce);
  cipher.setAAD(Buffer.from(tokenId, 'utf8'));
  const plain = JSON.stringify({ server: 'gaia', user_id: ADA, rigmesh_user: ADA, rigmesh_token: 't'.repeat(48) });
  const ct = Buffer.concat([cipher.update(plain, 'utf8'), cipher.final()]);
  const sealed = Buffer.concat([nonce, ct, cipher.getAuthTag()]).toString('base64');
  assert.deepEqual(openSealedVoiceToken(key, tokenId, sealed), JSON.parse(plain));
  assert.equal(openSealedVoiceToken('wrong-' + key, tokenId, sealed), null);
  assert.equal(openSealedVoiceToken(key, '0'.repeat(64), sealed), null);

  // Origin check (CSWSH prevention)
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234', origin: 'http://127.0.0.1:1234' } }), true);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234', origin: 'https://play.example.com' } }, { publicUrl: 'https://play.example.com' }), true);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: 'evil.example', 'x-forwarded-host': 'evil.example', origin: 'https://evil.example' } }, { publicUrl: 'https://play.example.com' }), false);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234', origin: 'http://127.0.0.1:1234' } }, { publicUrl: 'https://play.example.com' }), false);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234', origin: 'https://alt.example.com' } }, { allowedOrigins: ['https://alt.example.com'] }), true);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234' } }), false);
  assert.equal(isAllowedVoiceOrigin({ headers: { host: '127.0.0.1:1234', origin: 'https://evil.example' } }), false);

  // WS frame decoder rules
  const maskFrame = (opcode, data, { fin = true, rsv = 0, masked = true } = {}) => {
    const payload = Buffer.from(data);
    const lenByte = payload.length < 126 ? payload.length : 126;
    const hdr = Buffer.alloc(lenByte === 126 ? 4 : 2);
    hdr[0] = (fin ? 0x80 : 0) | rsv | opcode;
    hdr[1] = (masked ? 0x80 : 0) | lenByte;
    if (lenByte === 126) hdr.writeUInt16BE(payload.length, 2);
    if (!masked) return Buffer.concat([hdr, payload]);
    const mask = Buffer.from([1, 2, 3, 4]);
    const out = Buffer.from(payload);
    for (let i = 0; i < out.length; i++) out[i] ^= mask[i & 3];
    return Buffer.concat([hdr, mask, out]);
  };
  assert.equal(new WsFrameDecoder({ maxBytes: 4096 }).push(maskFrame(0x1, 'hi', { masked: false })).closeCode, 1002);
  assert.equal(new WsFrameDecoder({ maxBytes: 4096 }).push(maskFrame(0x1, 'hi', { rsv: 0x40 })).closeCode, 1002);
  const dec = new WsFrameDecoder({ maxBytes: 4096 });
  const ok1 = dec.push(maskFrame(0x1, 'hel', { fin: false }));
  assert.equal(ok1.messages.length, 0);
  const ok2 = dec.push(maskFrame(0x0, 'lo', { fin: true }));
  assert.equal(ok2.messages[0].payload.toString('utf8'), 'hello');
  assert.equal(new WsFrameDecoder({ maxBytes: 10 }).push(maskFrame(0x2, Buffer.alloc(20))).closeCode, 1009);
  const fragFlood = new WsFrameDecoder({ maxBytes: 4096 });
  assert.equal(fragFlood.push(maskFrame(0x1, '', { fin: false })).closeCode, null);
  let floodCode = null;
  for (let i = 0; i < 20; i++) {
    const r = fragFlood.push(maskFrame(0x0, '', { fin: false }));
    if (r.closeCode !== null) { floodCode = r.closeCode; break; }
  }
  assert.equal(floodCode, 1009);

  // RMAD v1 + TCP framing
  const rmad = encodeRmadPacket({ codec: CODEC_IMA_ADPCM, channels: 1, streamId: 7, seq: 3, sampleRate: 48000, frameCount: 480, ptsUs: 30000n, payload: Buffer.alloc(244, 0) });
  assert.equal(rmad.length, 276);
  assert.equal(rmad[5], 2);
  const tcpBytes = wrapTcpVoiceFrame('p', rmad);
  const tcpState = { buffer: Buffer.alloc(0) };
  const parsedTcp = takeTcpVoiceFrames(tcpState, tcpBytes);
  assert.equal(parsedTcp.error, null);
  assert.equal(parsedTcp.frames.length, 1);
  assert.equal(parsedTcp.frames[0].channel, 'p');
  assert.equal(decodeRmadPacket(parsedTcp.frames[0].rmad).header.streamId, 7);
  assert.ok(unwrapWsVoiceFrame(Buffer.concat([Buffer.from('p'), rmad])));
  assert.equal(unwrapWsVoiceFrame(Buffer.concat([Buffer.from('x'), rmad])), null);
});

test('public/voice.js IMA-ADPCM codec SNR and bounded additive multi-speaker mixer', async () => {
  const {
    CODEC_IMA_ADPCM,
    decodeFramePcm,
    decodeImaAdpcmMono,
    FRAME_SAMPLES_10MS,
    ImaAdpcmEncoder,
    packVoiceFrame,
    resampleLinear,
    SpeakerJitterMixer,
    unpackVoiceFrame,
  } = await import('./public/voice.js');

  const enc = new ImaAdpcmEncoder();
  const input = new Int16Array(FRAME_SAMPLES_10MS * 4);
  for (let i = 0; i < input.length; i++) {
    input[i] = Math.round(16000 * Math.sin(2 * Math.PI * 1000 * i / 48000));
  }
  const reconstructed = new Int16Array(input.length);
  for (let f = 0; f < 4; f++) {
    const chunk = input.subarray(f * FRAME_SAMPLES_10MS, (f + 1) * FRAME_SAMPLES_10MS);
    const adpcm = enc.encode(chunk);
    assert.equal(adpcm.length, 244); // 4B header + 240B (480 nibbles)
    assert.equal(adpcm[3], 0);
    const wire = packVoiceFrame({ channel: 'p', codec: CODEC_IMA_ADPCM, streamId: 12, seq: f, frameCount: FRAME_SAMPLES_10MS, payload: adpcm });
    assert.equal(wire[6], 2); // canonical Rigmesh ima_adpcm codec code
    const unpacked = unpackVoiceFrame(wire);
    assert.ok(unpacked);
    assert.equal(unpacked.streamId, 12);
    const dec = decodeFramePcm(unpacked);
    assert.equal(dec.length, FRAME_SAMPLES_10MS);
    reconstructed.set(dec, f * FRAME_SAMPLES_10MS);
  }
  // Measure steady-state SNR across frames 2..4
  let sig = 0, err = 0;
  for (let i = FRAME_SAMPLES_10MS; i < input.length; i++) {
    sig += input[i] * input[i];
    const d = input[i] - reconstructed[i];
    err += d * d;
  }
  const snrDb = 10 * Math.log10(sig / Math.max(1, err));
  assert.ok(snrDb > 35, `Expected IMA-ADPCM SNR > 35 dB, got ${snrDb.toFixed(2)} dB`);

  // Verify bad step index rejected
  const bad = new Uint8Array([0, 0, 89, 0, 0]);
  assert.equal(decodeImaAdpcmMono(bad, 2), null);

  // Additive multi-speaker jitter mixer (40ms pre-buffer, 80ms cap)
  const mixer = new SpeakerJitterMixer({ targetDelaySamples: 1920, maxQueuedSamples: 3840 });
  const sp1 = new Int16Array(480).fill(8192);   // +0.25
  const sp2 = new Int16Array(480).fill(16384);  // +0.50
  for (let i = 0; i < 3; i++) { mixer.push(1, sp1); mixer.push(2, sp2); }
  assert.equal(mixer.mix(480).length, 0); // still pre-buffering (< 40ms)
  mixer.push(1, sp1); mixer.push(2, sp2); // now at 40ms
  const mixed = mixer.mix(480, 100);
  assert.equal(mixed.length, 480);
  assert.ok(Math.abs(mixed[0] - 0.75) < 0.01, `Expected additive mix ~0.75, got ${mixed[0]}`);
  // Overflow cap check
  for (let i = 0; i < 12; i++) mixer.push(3, new Int16Array(480).fill(10000));
  assert.equal(mixer.mix(9600, 100).length, 3840);

  // Resampler check
  const r = resampleLinear(new Float32Array([0, 0.5, 1]), 44100, 48000);
  assert.ok(r.length >= 3);

  // Async cancellation race: disconnect() while getUserMedia() is pending stops the leaked mic track
  const { BrowserVoiceClient } = await import('./public/voice.js');
  const prevNav = globalThis.navigator;
  const prevWin = globalThis.window;
  let resolveMic, stopped = false;
  Object.defineProperty(globalThis, 'navigator', {
    configurable: true,
    value: { mediaDevices: { getUserMedia: () => new Promise(res => { resolveMic = res; }) } },
  });
  Object.defineProperty(globalThis, 'window', {
    configurable: true,
    value: { AudioContext: class {} },
  });
  try {
    const client = new BrowserVoiceClient();
    const pending = client.connect({ view: 'abc', age: 1 });
    client.disconnect();
    resolveMic({ getTracks: () => [{ stop() { stopped = true; } }] });
    assert.equal(await pending, false);
    assert.equal(stopped, true);
    assert.equal(client.state, 'idle');
    assert.equal(client.connected, false);
  } finally {
    if (prevNav === undefined) delete globalThis.navigator;
    else Object.defineProperty(globalThis, 'navigator', { configurable: true, value: prevNav });
    if (prevWin === undefined) delete globalThis.window;
    else Object.defineProperty(globalThis, 'window', { configurable: true, value: prevWin });
  }
});

test('browser voice WebSocket endpoint enforces auth/CSWSH and bridges IMA-ADPCM to RMAD TCP router', async () => {
  const { createCipheriv, hkdfSync, randomBytes } = await import('node:crypto');
  const { CODEC_IMA_ADPCM, encodeRmadPacket, takeTcpVoiceFrames, voiceTokenId, wrapTcpVoiceFrame } = await import('./voice_gateway.mjs');
  const { ImaAdpcmEncoder } = await import('./public/voice.js');

  const receivedHello = [];
  const receivedTcpFrames = [];
  const routerSockets = new Set();
  const mockRouter = net.createServer(sock => {
    routerSockets.add(sock);
    sock.on('close', () => routerSockets.delete(sock));
    let authed = false;
    let buf = '';
    const state = { buffer: Buffer.alloc(0) };
    sock.on('data', chunk => {
      if (!authed) {
        buf += chunk.toString('utf8');
        const nl = buf.indexOf('\n');
        if (nl < 0) return;
        receivedHello.push(buf.slice(0, nl).trim());
        authed = true;
        sock.write('OK 42\n');
        const rest = buf.slice(nl + 1);
        if (rest.length) {
          for (const f of takeTcpVoiceFrames(state, Buffer.from(rest, 'latin1')).frames) receivedTcpFrames.push(f);
        }
        return;
      }
      for (const f of takeTcpVoiceFrames(state, chunk).frames) receivedTcpFrames.push(f);
    });
  });
  await new Promise(r => mockRouter.listen(0, '127.0.0.1', r));
  const routerPort = mockRouter.address().port;

  let attachedKey = null;
  let tokenPolls = 0;
  const tokenServer = http.createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    const { id } = JSON.parse(body || '{}');
    tokenPolls++;
    if (tokenPolls === 1) {
      res.writeHead(202, { 'Content-Type': 'application/json' });
      res.end('{}');
      return;
    }
    assert.equal(id, voiceTokenId(attachedKey));
    const sealKey = Buffer.from(hkdfSync('sha256', Buffer.from(attachedKey, 'utf8'), Buffer.alloc(0), Buffer.from('civ13-voice-seal', 'utf8'), 32));
    const nonce = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', sealKey, nonce);
    cipher.setAAD(Buffer.from(id, 'utf8'));
    const plain = JSON.stringify({ server: 'gaia', user_id: ADA, rigmesh_user: ADA, rigmesh_token: 'R'.repeat(48) });
    const ct = Buffer.concat([cipher.update(plain, 'utf8'), cipher.final()]);
    const sealed = Buffer.concat([nonce, ct, cipher.getAuthTag()]).toString('base64');
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ v: 1, sealed }));
  });
  await new Promise(r => tokenServer.listen(0, '127.0.0.1', r));
  const tokenUrl = `http://127.0.0.1:${tokenServer.address().port}/voice/token`;

  const ops = [];
  const prevHandler = topicHandler;
  topicHandler = (args, action) => {
    if (action === 'discord_watch') {
      return { ok: 1, result: { watch: 1, frame: 1, part: 1, parts: 1, text: JSON.stringify({ reset: true, playing: true, name: 'Ada', icons: [], appearances: [] }) } };
    }
    if (action === 'discord_play') {
      ops.push(args);
      if (args.op === 'voice_attach') { attachedKey = args.key; return { ok: 1, result: { ok: 1, voice: 1 } }; }
      if (args.op === 'voice_detach') return { ok: 1, result: { ok: 1, voice: 0 } };
      return { ok: 1, result: { ok: 1 } };
    }
    return prevHandler(args, action);
  };

  const app = await createApp({
    port: 0,
    application_id: APP,
    public_key: PUBLIC,
    group_root: tempRoot,
    servers: [SERVER],
    voice_gateway: { router_host: '127.0.0.1', router_port: routerPort, token_url: tokenUrl, codec: 'ima_adpcm' },
  }, { decodeDmi: mockDecodeDmi, ingameRender: '' });
  const base = await listenApp(app);
  const { port } = app.server.address();

  const rawUpgrade = (reqPath, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request({
      host: '127.0.0.1',
      port,
      path: reqPath,
      headers: {
        Connection: 'Upgrade',
        Upgrade: 'websocket',
        'Sec-WebSocket-Version': '13',
        'Sec-WebSocket-Key': randomBytes(16).toString('base64'),
        ...headers,
      },
    });
    req.on('upgrade', (res, socket, head) => resolve({ status: 101, res, socket, head }));
    req.on('response', res => { res.resume(); resolve({ status: res.statusCode, res }); });
    req.on('error', reject);
    req.end();
  });

  const encodeClientWs = (opcode, data) => {
    const payload = Buffer.from(data);
    const mask = randomBytes(4);
    const hdr = payload.length < 126
      ? Buffer.from([0x80 | opcode, 0x80 | payload.length])
      : (() => { const h = Buffer.alloc(4); h[0] = 0x80 | opcode; h[1] = 0x80 | 126; h.writeUInt16BE(payload.length, 2); return h; })();
    const masked = Buffer.from(payload);
    for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i & 3];
    return Buffer.concat([hdr, mask, masked]);
  };

  try {
    // Capability endpoints leak zero secrets/host/port
    const cfgRes = await fetch(`${base}/api/voice/config`, { headers: signedHeaders() });
    assert.equal(cfgRes.status, 200);
    const cfgJson = await cfgRes.json();
    assert.deepEqual(cfgJson, {
      voice_enabled: true, codec: 'ima_adpcm', codec_id: 2, sample_rate: 48000, frame_samples: 480, channels: 1, ws_path: '/api/voice',
    });
    const modesJson = await (await fetch(`${base}/api/modes`, { headers: signedHeaders() })).json();
    assert.equal(modesJson.voice_enabled, true);

    // Create active playing view for ADA
    const watchRes = await fetch(`${base}/api/watch`, { method: 'POST', headers: { ...signedHeaders(), 'Content-Type': 'application/json' }, body: '{}' });
    const { view } = await watchRes.json();
    const frameRes = await fetch(`${base}/api/frame?view=${view}&got=0`, { headers: signedHeaders() });
    assert.equal(frameRes.status, 200);

    // Security rejections
    assert.equal((await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders() })).status, 403); // missing Origin
    assert.equal((await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders(), Origin: 'https://evil.example' })).status, 403); // CSWSH
    assert.equal((await rawUpgrade(`/api/voice?view=${view}`, { Origin: base })).status, 401); // unauthenticated
    assert.equal((await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders({ guild_id: '9999999999999999999', user_id: TOM }), Origin: base })).status, 403); // not invited
    assert.equal((await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders({ user_id: TOM }), Origin: base })).status, 410); // wrong owner

    // Age unconfirmed must be refused
    const badAge = await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders(), Origin: base });
    assert.equal(badAge.status, 101);
    badAge.socket.write(encodeClientWs(0x1, JSON.stringify({ type: 'start', view })));
    let badAgeClosed = false;
    badAge.socket.on('close', () => { badAgeClosed = true; });
    await new Promise(r => setTimeout(r, 80));
    badAge.socket.destroy();
    assert.ok(badAgeClosed || !ops.some(o => o.op === 'voice_attach'), 'age-unconfirmed session must not attach');

    // Valid authenticated WebSocket session
    const up = await rawUpgrade(`/api/voice?view=${view}`, { ...signedHeaders(), Origin: base });
    assert.equal(up.status, 101);
    const ws = up.socket;
    const msgs = [];
    let rxBuf = up.head?.length ? Buffer.from(up.head) : Buffer.alloc(0);
    const parseServerFrames = () => {
      while (rxBuf.length >= 2) {
        const opcode = rxBuf[0] & 0x0f;
        let len = rxBuf[1] & 0x7f;
        let off = 2;
        if (len === 126) { if (rxBuf.length < 4) return; len = rxBuf.readUInt16BE(2); off = 4; }
        if (rxBuf.length < off + len) return;
        const payload = rxBuf.subarray(off, off + len);
        rxBuf = rxBuf.subarray(off + len);
        msgs.push({ opcode, payload });
      }
    };
    ws.on('data', c => { rxBuf = Buffer.concat([rxBuf, c]); parseServerFrames(); });
    if (rxBuf.length) parseServerFrames();

    const waitFor = async (pred, ms = 4000) => {
      const end = Date.now() + ms;
      while (Date.now() < end) {
        if (pred()) return true;
        await new Promise(r => setTimeout(r, 20));
      }
      return false;
    };

    ws.write(encodeClientWs(0x1, JSON.stringify({ type: 'start', view, age: 1 })));
    assert.ok(await waitFor(() => msgs.some(m => m.opcode === 0x1 && m.payload.toString().includes('"ready"'))), 'expected ready frame');
    const ready = JSON.parse(msgs.find(m => m.opcode === 0x1 && m.payload.toString().includes('"ready"')).payload.toString());
    assert.equal(ready.stream_id, 42);
    assert.equal(ready.codec_id, 2);
    assert.equal(receivedHello[0], `HELLO gaia ${ADA} all ${'R'.repeat(48)}`);
    assert.ok(tokenPolls >= 2);

    // Frame sent without PTT must be dropped
    const enc = new ImaAdpcmEncoder();
    const adpcm = enc.encode(new Int16Array(480).fill(5000));
    const spoofedRmad = encodeRmadPacket({ codec: CODEC_IMA_ADPCM, channels: 1, streamId: 9999, seq: 1, sampleRate: 48000, frameCount: 480, ptsUs: 10000n, payload: Buffer.from(adpcm) });
    ws.write(encodeClientWs(0x2, Buffer.concat([Buffer.from('p'), spoofedRmad])));
    await new Promise(r => setTimeout(r, 80));
    assert.equal(receivedTcpFrames.length, 0);

    // Enable PTT -> frame forwarded with server-assigned stream_id = 42
    ws.write(encodeClientWs(0x1, JSON.stringify({ type: 'ptt', channel: 'p' })));
    assert.ok(await waitFor(() => ops.some(o => o.op === 'input' && o.inputs?.[0]?.do === 'voice_talk' && o.inputs[0].held === 1)));
    ws.write(encodeClientWs(0x2, Buffer.concat([Buffer.from('p'), spoofedRmad])));
    assert.ok(await waitFor(() => receivedTcpFrames.length === 1));
    assert.equal(receivedTcpFrames[0].channel, 'p');
    assert.equal(receivedTcpFrames[0].rmad[5], 2); // canonical ima_adpcm
    assert.equal(receivedTcpFrames[0].rmad.readUInt32BE(8), 42); // spoofed 9999 overwritten!
    assert.deepEqual(receivedTcpFrames[0].rmad.subarray(32), Buffer.from(adpcm));

    // Remote speaker packet forwarded from mock TCP router -> browser WS
    const remoteRmad = encodeRmadPacket({ codec: CODEC_IMA_ADPCM, channels: 1, streamId: 77, seq: 9, sampleRate: 48000, frameCount: 480, ptsUs: 90000n, payload: Buffer.from(adpcm) });
    const routerSock = [...routerSockets][0];
    routerSock.write(wrapTcpVoiceFrame('r', remoteRmad));
    assert.ok(await waitFor(() => msgs.some(m => m.opcode === 0x2)));
    const bin = msgs.find(m => m.opcode === 0x2).payload;
    assert.equal(String.fromCharCode(bin[0]), 'r');
    assert.equal(bin.subarray(1).readUInt32BE(8), 77);

    // Deafen drops incoming remote frames
    const beforeDeaf = msgs.filter(m => m.opcode === 0x2).length;
    ws.write(encodeClientWs(0x1, JSON.stringify({ type: 'deafen', deafened: true })));
    await new Promise(r => setTimeout(r, 40));
    routerSock.write(wrapTcpVoiceFrame('r', remoteRmad));
    await new Promise(r => setTimeout(r, 80));
    assert.equal(msgs.filter(m => m.opcode === 0x2).length, beforeDeaf);

    // Malformed upgrade URL must not crash the server
    const badUrl = await new Promise((resolve, reject) => {
      const sock = net.connect({ host: '127.0.0.1', port });
      sock.on('connect', () => sock.write('GET http://[invalid HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n'));
      let out = '';
      sock.on('data', d => { out += d.toString(); });
      sock.on('close', () => resolve(out));
      sock.on('error', reject);
    });
    assert.ok(typeof badUrl === 'string');

    // Clean stop -> voice_detach sent
    ws.write(encodeClientWs(0x1, JSON.stringify({ type: 'stop' })));
    assert.ok(await waitFor(() => ops.some(o => o.op === 'voice_detach')));
    ws.destroy();
  } finally {
    topicHandler = prevHandler;
    app.voiceGateway?.closeAll();
    await closeApp(app);
    for (const s of routerSockets) s.destroy();
    await new Promise(r => mockRouter.close(r));
    tokenServer.closeAllConnections?.();
    await new Promise(r => tokenServer.close(r));
  }
});

test('loads pinned BYOND client metadata with override and validation', async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'civ13-byond-pin-'));
  try {
    const customPin = path.join(root, 'version.json');
    await writeFile(customPin, JSON.stringify({
      version: '516.9999',
      url: 'https://www.byond.com/download/build/516/516.9999_byond.exe',
      downloadPage: 'https://www.byond.com/download/',
    }));
    const appFromPin = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        group_root: root,
        everyone: true,
        byond_pin_file: customPin,
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
    );
    const pinBase = await listenApp(appFromPin);
    try {
      const body = await (await fetch(`${pinBase}/api/modes`, { headers: signedHeaders() })).json();
      assert.deepEqual(body.byond_client, {
        version: '516.9999',
        url: 'https://www.byond.com/download/build/516/516.9999_byond.exe',
        download_page: 'https://www.byond.com/download/',
      });
    } finally {
      await closeApp(appFromPin);
    }

    const appOverride = await createApp(
      {
        port: 0,
        application_id: APP,
        public_key: PUBLIC,
        group_root: root,
        everyone: true,
        byond_download_url: 'https://www.byond.com/download/build/516/516.1700_byond.exe',
        byond_version: '516.1700',
      },
      { decodeDmi: mockDecodeDmi, ingameRender: 'export {};', profileOrigin: null },
    );
    const overrideBase = await listenApp(appOverride);
    try {
      const body = await (await fetch(`${overrideBase}/api/modes`, { headers: signedHeaders() })).json();
      assert.deepEqual(body.byond_client, {
        version: '516.1700',
        url: 'https://www.byond.com/download/build/516/516.1700_byond.exe',
        download_page: 'https://www.byond.com/download/',
      });
    } finally {
      await closeApp(appOverride);
    }

    assert.throws(
      () => checkConfig({
        application_id: APP,
        public_key: PUBLIC,
        devtools: 'devtools',
        group_root: root,
        byond_download_url: 'http://example.test/byond.exe',
      }),
      /byond_download_url must be an https:\/\/ address/,
    );
    assert.throws(
      () => checkConfig({
        application_id: APP,
        public_key: PUBLIC,
        devtools: 'devtools',
        group_root: root,
        byond_download_url: 'javascript:alert(1)',
      }),
      /byond_download_url must be an https:\/\/ address/,
    );
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('side tabs: what a player typed, the channels of the story, and what the page may ask of a tab', async () => {
  globalThis.matchMedia ??= () => ({ matches: false });
  const { typedHere, inChannel } = await import('./public/frame.js');
  const tabs = [{ id: 'bag', name: 'Bag' }, { id: 'fight', name: 'Fight' }];
  assert.deepEqual(typedHere('  Dance  squat kick ', tabs), { dance: 'squat kick' });
  assert.deepEqual(typedHere('FIGHT', tabs), { tab: 'fight' });
  assert.equal(typedHere('bag of nails', tabs), null);
  assert.equal(typedHere('leave', tabs), null);
  assert.deepEqual(typedHere('Leave game', [...tabs, { id: 'rest', name: 'Rest' }]), { tab: 'rest' });
  const line = { querySelector: q => q === '.g-say' };
  assert.ok(inChannel(line, null));
  assert.ok(inChannel(line, ['emote', 'say']));
  assert.ok(!inChannel(line, ['ooc']));
  assert.deepEqual(playRequest({ op: 'dances' }), { op: 'dances' });
  assert.deepEqual(playRequest({ op: 'dances', name: 'jig' }), { op: 'dances', name: 'jig' });
  assert.deepEqual(playRequest({ op: 'dances', name: 'x'.repeat(65) }), { op: 'dances' });
  assert.deepEqual(playRequest({ op: 'input', inputs: [{ do: 'panel', panel: 'bag' }, { do: 'wide', on: 1 }, { do: 'set', part: 'aim', value: 'chest', extra: 1 }] }).inputs,
    [{ do: 'panel', panel: 'bag' }, { do: 'wide', on: 1 }, { do: 'set', part: 'aim', value: 'chest' }]);
});

/** A made-up land for typed commands: what was sent, and what the page said. */
function land({ things = [], carried = { hands: [0, 0], things: [] }, menus = {}, own = {}, lit = [] } = {}) {
  const sent = [], said = [], me = { id: 1, name: 'you', x: 10, y: 10 };
  return { sent, said, me, kit: {
    around: () => things, me: () => ({ ...me }), carried: async () => carried, menu: async thing => menus[thing.id] ?? { examinate: 'Examine' }, lit: () => new Set(lit),
    async act(...inputs) {
      for (const i of inputs) {
        sent.push(i.do === 'press' ? i.key : i.do === 'walk' ? `walk ${i.dir} ${i.steps ?? ''}` : `${i.do}${i.verb ? ` ${i.verb}` : ''} ${i.id ?? `${i.x},${i.y}`}`);
        if (i.do === 'walkto') { const t = things.find(other => other.id === i.id); if (t && !t.cut) { me.x = t.x - 1; me.y = t.y; } }
      }
      return true;
    },
    own: async (text, exact) => { const hit = Object.keys(own).find(name => exact ? name === text : name.startsWith(text)); if (!hit) return false; sent.push(`own ${hit}`); return true; },
    tell: text => said.push(text), echo() {},
  } };
}

test('a typed command names a thing, walks to it and does what a click or its menu does', async () => {
  const { parse, pick, endings, nearest, createOrders } = await import('./public/orders.js');
  assert.deepEqual(parse('North 3'), { way: 'step', dir: 1, steps: 3 });
  assert.deepEqual(parse('sw'), { way: 'step', dir: 10, steps: 30 });
  assert.equal(parse('go north').way, 'step');
  assert.deepEqual(parse('take the stone axe'), { way: 'take', where: 'near', verb: 'take', noun: 'stone axe' });
  assert.equal(parse('take off boots').way, 'strip');
  assert.deepEqual(parse('chop oak with flint axe'), { way: 'use', where: 'any', verb: 'chop', noun: 'oak', tool: 'flint axe' });
  assert.deepEqual(parse('give bread to the old man'), { way: 'give', where: 'mine', verb: 'give', noun: 'bread', on: 'old man' });
  assert.equal(parse('rest'), null);
  assert.equal(parse('constructor'), null);

  const things = [{ id: 5, name: 'oak', x: 12, y: 10 }, { id: 6, name: 'oak', x: 10, y: 15 }, { id: 7, name: 'flint axe head', x: 9, y: 10 }, { id: 8, name: 'axe', x: 14, y: 10 }, { id: 9, name: 'man', x: 11, y: 10 }, { id: 10, name: 'stool', x: 11, y: 11 }];
  assert.equal(pick(things, 'axe').id, 8, 'the axe, not the nearer axe head');
  assert.equal(pick(things, '2.oak').id, 6);
  assert.equal(pick(things, 'flint').id, 7);
  assert.equal(pick([{ id: 3, name: 'Tosîd Esästitêg' }], 'esastiteg').id, 3);
  assert.equal(pick(things, 'ak'), null, 'only from the start of a word');
  assert.equal(nearest('chpo'), 'chop');
  assert.equal(nearest('teleport'), '');
  assert.deepEqual(endings('chop o', { around: things, carried: [], me: { x: 10, y: 10 } }), [{ text: 'chop oak', tab: '2 east' }, { text: 'chop 2.oak', tab: '5 north' }]);
  assert.deepEqual(endings('use rope on m', { around: things, carried: [], me: { x: 10, y: 10 } }).map(e => e.text), ['use rope on man']);
  assert.deepEqual(endings('chop oak with a', { around: things, carried: [{ id: 40, name: 'stone axe', at: 'bag' }], me: { x: 10, y: 10 } }), [{ text: 'chop oak with stone axe', tab: 'Carried' }]);
  const heap = [{ id: 50, name: 'seeds', x: 11, y: 10 }, { id: 51, name: 'seeds', x: 11, y: 10 }, { id: 52, name: 'seeds', x: 13, y: 10 }];
  assert.deepEqual(endings('take s', { around: heap, carried: [], me: { x: 10, y: 10 } }).map(e => e.text), ['take seeds', 'take 3.seeds'], 'a heap is said once');
  assert.deepEqual(endings('rest', { around: things, carried: [], me: { x: 10, y: 10 } }), []);

  const run = async (line, world = {}) => { const w = land({ things, ...world }); const done = await createOrders(w.kit).run(line); return { ...w, done }; };
  assert.deepEqual((await run('chop 2.oak')).sent, ['walkto 6', 'click 6']);
  assert.deepEqual((await run('chop oak; take axe; north 2')).sent, ['walkto 5', 'click 5', 'walkto 8', 'click 8', 'walk 1 2']);
  assert.deepEqual((await run('look oak')).sent, ['verb examinate 5'], 'looking needs no walk');
  assert.deepEqual((await run('rotate stool', { menus: { 10: { turn_seat: 'Rotate Seat' } } })).sent, ['verb turn_seat 10']);
  assert.deepEqual((await run('attack man', { lit: ['help'] })).sent, ['harm', 'click 9', 'help'], 'the choice of what a click does is put back');
  const pack = { hands: [20, 21], things: [{ id: 20, name: 'bread', at: 'hand' }, { id: 21, name: 'rope', at: 'hand' }, { id: 22, name: 'boots', at: 'worn' }] };
  assert.deepEqual((await run('give rope to man', { carried: pack, menus: { 9: { give: 'Give' } } })).sent, ['swap', 'verb give 9']);
  assert.deepEqual((await run('open stool', { carried: { ...pack, hands: [20, 0] } })).sent, ['swap', 'click 10'], 'with the empty hand');
  assert.deepEqual((await run('eat bread', { carried: pack })).sent, ['click 1']);
  const full = await run('take axe; north', { carried: pack });
  assert.deepEqual([full.done, full.sent, full.said], [false, [], ['Your hands are full.']], 'a command that fails ends the line');
  assert.deepEqual((await run('take off boots', { carried: { ...pack, hands: [20, 0] } })).sent, ['swap', 'click 22']);
  assert.deepEqual((await run('take flask', { carried: { hands: [0, 0], things: [{ id: 30, name: 'flask', at: 'bag' }] } })).sent, ['click 30'], 'out of a bag');
  assert.deepEqual((await run('take ghost')).said, ['You don\'t see "ghost" here.']);
  assert.deepEqual((await run('chpo oak')).said, ['There is no command "chpo". Did you mean "chop oak"?']);
  assert.deepEqual((await run('sit on the ground', { own: { 'sit on the ground': 1 } })).sent, ['own sit on the ground'], 'a command of just that name comes first');
  assert.deepEqual((await run('n;n;n;n;n;n')).sent, []);
  assert.deepEqual((await run('take', { own: { 'take a break': 1 } })).said, ['Take what?']);

  assert.deepEqual(playRequest({ op: 'carried' }), { op: 'carried' });
  assert.deepEqual(playRequest({ op: 'input', wait: 1, inputs: [{ do: 'walk', dir: 1, steps: 3 }] }), { op: 'input', inputs: [{ do: 'walk', dir: 1, steps: 3 }], wait: 1 });
  assert.deepEqual(playRequest({ op: 'input', wait: { a: 1 }, inputs: [{ do: 'walk', dir: 1 }] }), { op: 'input', inputs: [{ do: 'walk', dir: 1 }] });
});

test('a place in words: who and what is about, who comes, and the ways on by name', async () => {
  const { about, stirrings } = await import('./public/place.js');
  const { parse, endings, createOrders } = await import('./public/orders.js');
  const things = [{ id: 9, name: 'Orm', x: 11, y: 10 }, { id: 5, name: 'oak', x: 12, y: 10 }, { id: 6, name: 'Oak ', x: 10, y: 15 }, { id: 0, name: 'grass', x: 10, y: 10 }];
  const told = about(things, [9]);
  assert.deepEqual(told.people.map(row => [row.id, row.count]), [[9, 1]]);
  assert.deepEqual(told.things.map(row => [row.id, row.name, row.count]), [[5, 'oak', 2]], 'things of one name together, the nearest first, and no bare ground');

  const at = rows => new Map(rows.map(([id, name, x, y]) => [id, { name, x, y }])), me = { x: 10, y: 10 };
  assert.deepEqual(stirrings(at([]), at([[9, 'a wolf', 10, 16]]), me, me), ['A wolf comes into sight, 6 north.']);
  assert.deepEqual(stirrings(at([[9, 'a wolf', 10, 14]]), at([[9, 'a wolf', 10, 11]]), me, me), ['A wolf comes up to you.']);
  assert.deepEqual(stirrings(at([[9, 'Orm', 10, 14]]), at([[9, 'Orm', 10, 14]]), me, { x: 10, y: 13 }), [], 'whoever stands still was walked up to');
  const herd = stirrings(at([]), at([1, 2, 3, 4, 5].map(n => [n, 'cow', 10, 11 + n])), me, me);
  assert.equal(herd.length, 3);
  assert.equal(herd[2], '3 more come into sight.');

  assert.deepEqual(parse('look'), { way: 'place' });
  assert.equal(parse('look oak').way, 'look');
  assert.deepEqual(parse('climb up'), { way: 'go', where: 'near', verb: 'go', noun: 'up', climb: true });
  const ways = [{ way: 'door', name: 'north wood door' }, { way: 'stairs', name: 'stairs up' }];
  assert.deepEqual(endings('go wood', { around: things, carried: [], me, ways }), [{ text: 'go north wood door', tab: 'Way on' }]);
  const run = async line => { const w = land({ things }); let looked = 0; Object.assign(w.kit, { look: () => { looked++; }, ways: () => ways, details: () => ['millstone'] }); const said = []; const act = w.kit.act; w.kit.act = async (...inputs) => { const set = inputs.find(row => row.do === 'set'); if (set) { said.push(`${set.part} ${set.value}`); return true; } return act(...inputs); }; await createOrders(w.kit).run(line); return { ...w, looked, set: said }; };
  assert.equal((await run('look')).looked, 1);
  assert.deepEqual((await run('go to wood door; up')).set, ['way door', 'way stairs']);
  assert.deepEqual((await run('down')).said, ['You see no way down here.']);
  assert.deepEqual((await run('look at millstone')).set, ['detail millstone']);
  assert.deepEqual((await run('look oak')).sent, ['verb examinate 5']);
});

test('a dance shown before it is danced goes round and round, and moves every piece it draws', async () => {
  const { ORDER, place, poseAt } = await import('./public/moves.js');
  const steps = [[2, 'line', 2, { r_arm: 20 }], [2, 'line', 0, { r_arm: 60, hop: 4 }]];
  assert.equal(poseAt(steps, 2).pose.r_arm, 20);
  assert.equal(poseAt(steps, 3).pose.r_arm, 40);
  assert.equal(poseAt(steps, 3).pose.hop, 2);
  assert.equal(poseAt(steps, 3).facing, 2, 'a step without a way to face keeps the last');
  assert.deepEqual(poseAt(steps, 7), poseAt(steps, 3));
  for (const facing of [1, 2, 4, 8]) {
    const at = place({ r_arm: 40, l_leg: 20, hop: 3 }, facing);
    for (const part of ORDER[facing].filter(p => p !== 'gear' && p !== 'r_skirt')) assert.ok(at[part].every(Number.isFinite), `${part} facing ${facing}`);
  }
});

test('a trade: both sides are shown, and an agreement is only to what was seen for a moment', async t => {
  const { createTrade, named, words } = await import('./public/trade.js');
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: 1000 });
  const sent = [], told = [], el = (tag, props = {}, ...kids) => ({ tag, ...props, kids }), button = (key, textContent, onclick, props) => ({ key, textContent, onclick, ...props });
  const trade = createTrade({ send: i => sent.push(i), tell: text => told.push(text), changed() {}, el, button, itemButton: (key, item) => ({ key, item }) });
  const axe = [4, 0, 'iron axe', 1, 0], logs = [5, 0, 'wood', 12, 0], view = { with: 'Ada', rev: 3, agreed: 0, they: 0, mine: [axe], theirs: [], goods: [logs] };
  assert.equal(words([axe, logs]), 'iron axe, wood (12)');
  assert.equal(named([axe, logs], 'the axe'), axe);
  assert.equal(named([axe, logs], 'bread'), null);
  assert.ok(!trade.typed('agree') && !trade.content().length, 'no trade, no words for it');
  assert.equal(trade.hear(view), 1);
  const agree = () => trade.content().find(n => n.key === 'trade:agree');
  assert.ok(agree().disabled);
  assert.ok(trade.typed('agree') && !sent.length, 'too soon');
  t.mock.timers.tick(2100);
  assert.ok(!agree().disabled);
  trade.typed('agree'); trade.typed('offer wood'); trade.typed('take back axe'); trade.typed('offer bread');
  assert.deepEqual(sent, [{ do: 'trade', act: 'agree', rev: 3 }, { do: 'trade', act: 'offer', id: 5 }, { do: 'trade', act: 'back', id: 4 }]);
  assert.equal(told.at(-1), 'You have no bread to offer.');
  assert.equal(trade.hear({ ...view, rev: 4, theirs: [logs], goods: [] }), 0);
  assert.equal(told.at(-1), 'Ada offers wood (12).');
  assert.ok(agree().disabled, 'a change has to be looked at');
  assert.ok(!trade.typed('north'));
  assert.equal(trade.hear([]), -1);
  assert.ok(!trade.on);
});

test('a drag that just misses a cable finds it, on its own tile only', async () => {
  const { Scene } = await sceneModule();
  const painted = keep => { const pixels = new Uint8Array(32 * 32 * 4); for (let y = 0; y < 32; y++) for (let x = 0; x < 32; x++) if (keep(x, y)) pixels[(y * 32 + x) * 4 + 3] = 255; return pixels; };
  const sprite = (state, keep) => ({ icon: 1, icon_state: state, state, width: 32, height: 32, dirs: { 2: [0] }, delays: [100], loop: 0, pixels: [painted(keep)] });
  const look = (state, layer) => ({ icon: 1, icon_state: state, dir: 2, layer, plane: 0, overlays: [], underlays: [], alpha: 255 });
  const scene = new Scene(), dirt = 1, cable = 2, person = 3; // the cable lies over the middle of its tile, the person stands left on it
  scene.apply({ region: [1, 1, 15, 15, 1], center: [8, 8], me: 9, see_invisible: 0, delta: 1, flat: 1, reset: 1, gone: [], plane_masters: [],
    sprites: [sprite('dirt', () => true), sprite('cable', (x, y) => y === 15 || y === 16), sprite('person', x => x < 4)], appearances: [look('dirt', 1), look('cable', 2), look('person', 3)],
    cells: [[8, 8, 0, dirt, cable, 0, 0, 7, 0, person, 0, 0, 9, 0], [8, 9, 0, dirt]] }, 1000);
  const x = 7 * 32 + 16, y = 7 * 32 + 16;
  assert.equal(scene.under(x, y, 1000).id, 7);
  assert.equal(scene.under(x, y + 5, 1000).id, 0, 'just over it lies only the ground');
  assert.equal(scene.beside(x, y + 5, 6, 1000).id, 7);
  assert.equal(scene.beside(x, y + 12, 6, 1000), null, 'too far off');
  assert.equal(scene.beside(x, y + 17, 24, 1000), null, 'the next tile');
  assert.equal(scene.beside(7 * 32 + 5, y + 7, 8, 1000).id, 7, 'never oneself, though nearer');
});

test('Interact is offered for what is carried or beside the character', async () => {
  const { inReach } = await import('./public/inspector.js');
  assert.ok(inReach({ id: 4, x: 0, y: 0 }, [8, 8]), 'worn, held or in a bag');
  assert.ok(inReach({ id: 4, x: 9, y: 7 }, [8, 8]));
  assert.ok(inReach({ id: 0, x: 8, y: 8 }, [8, 8]), 'the tile underfoot');
  assert.ok(!inReach({ id: 4, x: 10, y: 8 }, [8, 8]));
  assert.ok(!inReach({ id: 4, x: 9, y: 8 }, null), 'no picture yet');
});

test('the map: what was seen is remembered, a way is found over it, and a far walk goes stretch by stretch', async () => {
  const { Ground, leg } = await import('./public/map.js');
  const { parse, endings, createOrders } = await import('./public/orders.js');
  const learn = (ground, rows, storey = 0) => { const told = []; rows.forEach((row, i) => [...row].forEach((kind, x) => { if (kind !== ' ') told.push(`${x + 1},${rows.length - i}${kind}`); })); ground.learn(told.join(''), storey, () => 0xffff); };
  const at = (x, y, storey = 0) => ({ x, y, storey });

  const ground = new Ground();
  learn(ground, ['.....', '.###.', '...#.', '.....']);
  assert.deepEqual(ground.at(2, 3, 0), { kind: '#', walked: false });
  assert.equal(ground.at(9, 9, 0), null);
  assert.equal(ground.at(2, 3, 1), null);
  const way = ground.route(at(1, 2), at(5, 2));
  assert.deepEqual(way.at(-1), at(5, 2));
  assert.ok(way.every(t => ground.at(t.x, t.y, 0).kind !== '#'));
  assert.ok(way.some(t => t.y === 1), 'round the wall by the south, the shorter side');
  assert.equal(ground.route(at(1, 2), at(5, 2), new Set(['4,1,0', '1,4,0', '2,4,0'])), null, 'no way where neither side can be passed');
  assert.equal(ground.route(at(1, 1), at(9, 9)), null, 'never to ground that was not seen');

  const early = new Ground();
  early.learn('3,3.4,3.', 0, x => x === 3 ? 7 : 0);
  assert.ok(!early.colour(() => 0) && early.colour(() => 9) && !early.pale.size, 'ground told before the picture showed it gets its colour later');

  const upstairs = new Ground();
  learn(upstairs, ['...']);
  learn(upstairs, ['...'], 1);
  assert.equal(upstairs.route(at(1, 1), at(1, 1, 1)), null);
  upstairs.stand(at(3, 1, 1), at(2, 1));
  upstairs.stand(at(2, 1), at(3, 1, 1));
  assert.equal(upstairs.links.length, 1, 'the same stairs up and down are one');
  assert.deepEqual(upstairs.route(at(1, 1), at(1, 1, 1)), [at(2, 1), at(3, 1, 1), at(2, 1, 1), at(1, 1, 1)]);
  assert.deepEqual(leg(at(1, 1), upstairs.route(at(1, 1), at(1, 1, 1))), at(3, 1, 1), 'one go ends on the next floor');
  assert.equal(leg(at(1, 1), Array.from({ length: 30 }, (_, i) => at(i + 2, 1))).x, 8);

  ground.remember({ name: 'Camp', ...at(1, 1) });
  ground.remember({ name: 'the camp', ...at(5, 1) });
  ground.remember({ id: 'room 1', name: 'Old Mill', ...at(5, 4) });
  ground.remember({ id: 'room 1', name: 'New Mill', ...at(1, 4) });
  assert.deepEqual(ground.places.map(p => [p.name, p.x, p.y]), [['the camp', 5, 1], ['New Mill', 5, 4]], 'naming a place again moves it; a place of the land keeps its spot');
  assert.ok(ground.forget('room 1') && !ground.forget('room 1'));

  assert.deepEqual(parse('remember this place as North Camp'), { way: 'remember', name: 'North Camp' });
  assert.deepEqual(parse('forget camp'), { way: 'forget', name: 'camp' });
  const road = new Ground();
  learn(road, ['.'.repeat(40)]);
  const places = [{ name: 'Old Mill', place: true, id: 0, ...at(30, 1) }], me = at(10, 1);
  assert.deepEqual(endings('go to old', { around: [], carried: [], me, places }), [{ text: 'go to old mill', tab: 'Known, 20 east' }]);
  const walk = async (line, stuck) => {
    const w = land(), here = { ...me }, act = w.kit.act;
    Object.assign(w.kit, { here: () => ({ ...here }), places: () => places, route: (goal, avoid) => road.route(here, goal, avoid),
      act: async input => { await act(input); if (!stuck?.(input)) Object.assign(here, { x: input.x, y: input.y, storey: input.storey }); return true; } });
    return { done: await createOrders(w.kit).run(line), ...w, here };
  };
  const walked = await walk('go to old mill');
  assert.ok(walked.done);
  assert.deepEqual(walked.sent, ['walkto 17,1', 'walkto 24,1', 'walkto 30,1']);
  const stopped = await walk('go to old mill', input => input.x > 17);
  assert.ok(!stopped.done);
  assert.deepEqual(stopped.said, ["You can't get to Old Mill the way you know."]);
  assert.deepEqual((await walk('go to old well')).said, ['You don\'t see "old well" here.']);
  assert.deepEqual(playRequest({ op: 'input', inputs: [{ do: 'trade', act: 'offer', id: 7, who: 'me' }] }).inputs, [{ do: 'trade', act: 'offer', id: 7 }]);
  assert.deepEqual(playRequest({ op: 'input', inputs: [{ do: 'walkto', x: 4, y: 5, storey: -1, far: 1 }] }).inputs, [{ do: 'walkto', x: 4, y: 5, storey: -1 }]);
});
