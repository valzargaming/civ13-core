/**
 * Tests optional MTGPocket gateway plugin mounting in civ13-core/tools/discord_activity/server.mjs.
 */
import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { describe, it } from 'node:test';
import { checkConfig, createApp } from './server.mjs';

const APP = '1111111111111111111';
const SERVER = '3333333333333333333';
const ADA = '2222222222222222222';
const keys = generateKeyPairSync('ed25519');
const PUBLIC = keys.publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('hex');

const mockDecodeDmi = () => ({
  width: 2, height: 2, sheet: { width: 2, height: 2 },
  findState: () => null, frameIndex: () => -1, frame: () => new Uint8Array(16),
});

function signedHeaders(change = {}) {
  const now = Math.floor(Date.now() / 1000);
  const who = { application_id: APP, user_id: ADA, guild_id: SERVER, created_at: now, expires_at: now + 3600, ...change };
  const bytes = Buffer.from(JSON.stringify(who));
  return {
    'X-Signature-Ed25519': sign(null, bytes, keys.privateKey).toString('base64'),
    'X-Signature-Timestamp': String(who.created_at),
    'X-Discord-Proxy-Payload': bytes.toString('base64'),
  };
}

class FakeMtgGateway {
  constructor(opts) {
    this.opts = opts;
    this.upgrades = [];
  }

  async handleHttp(req, res, url) {
    if (url.pathname === '/mtg') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end('<html>MTGPocket Arena</html>');
      return true;
    }
    if (url.pathname.startsWith('/mtg/cards/')) {
      res.writeHead(200, { 'Content-Type': 'image/webp' });
      res.end(Buffer.from('WEBP'));
      return true;
    }
    if (url.pathname === '/mtg/client.js') {
      res.writeHead(200, { 'Content-Type': 'text/javascript; charset=utf-8' });
      res.end('// mtg client');
      return true;
    }
    if (url.pathname === '/api/v1/matches' || url.pathname === '/api/v1/sessions/mint' || url.pathname.startsWith('/api/v1/matches/')) {
      const identity = await this.opts.authResolver(req);
      if (!identity) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'signed_out' }));
        return true;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, user: identity.user, provider: identity.provider }));
      return true;
    }
    return false;
  }

  async handleUpgrade(req, socket) {
    this.upgrades.push(req.url);
    const identity = await this.opts.authResolver(req);
    if (!identity) {
      socket.write('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
      socket.destroy();
      return true;
    }
    socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n');
    socket.end();
    return true;
  }
}

describe('discord_activity/server.mjs mtgpocket gateway mounting', () => {
  it('validates mtgpocket sidecar_url loopback constraint', () => {
    assert.throws(
      () => checkConfig({
        application_id: APP, public_key: PUBLIC, group_root: '/tmp/g', devtools: '/tmp/d',
        mtgpocket: { sidecar_url: 'http://evil.example:45304' },
      }),
      /loopback/,
    );
  });

  it('is a graceful no-op when mtgpocket is disabled', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'civ13-mtg-off-'));
    try {
      const app = await createApp(
        { application_id: APP, public_key: PUBLIC, group_root: dir, devtools: dir, servers: [SERVER] },
        { decodeDmi: mockDecodeDmi, ingameRender: '// mock', planners: false, hotel: false },
      );
      assert.equal(app.mtgpocket, false);
      await new Promise(resolve => app.server.listen(0, '127.0.0.1', resolve));
      const port = app.server.address().port;
      try {
        const res = await fetch(`http://127.0.0.1:${port}/mtg`);
        assert.equal(res.status, 404);
      } finally {
        app.server.close();
      }
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it('mounts /mtg, /mtg/cards/*, /api/v1/matches/*, /ws/v1/matches/* with auth propagation and /api/modes entry', async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'civ13-mtg-on-'));
    try {
      const app = await createApp(
        {
          application_id: APP,
          public_key: PUBLIC,
          group_root: dir,
          devtools: dir,
          servers: [SERVER],
          mtgpocket: { enabled: true, sidecar_url: 'http://127.0.0.1:45304', sidecar_token: 'tok-test' },
        },
        { decodeDmi: mockDecodeDmi, ingameRender: '// mock', planners: false, hotel: false, mtgpocket: FakeMtgGateway },
      );
      assert.equal(app.mtgpocket, true);
      await new Promise(resolve => app.server.listen(0, '127.0.0.1', resolve));
      const port = app.server.address().port;
      try {
        const modesRes = await fetch(`http://127.0.0.1:${port}/api/modes`, { headers: signedHeaders() });
        assert.equal(modesRes.status, 200);
        const modesBody = await modesRes.json();
        assert.ok(modesBody.modes.some(m => m.id === 'mtgpocket' && m.href === '/mtg'));

        const pageRes = await fetch(`http://127.0.0.1:${port}/mtg`);
        assert.equal(pageRes.status, 200);
        assert.match(await pageRes.text(), /MTGPocket Arena/);

        const cardRes = await fetch(`http://127.0.0.1:${port}/mtg/cards/small/front/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.webp`);
        assert.equal(cardRes.status, 200);

        const unauthRes = await fetch(`http://127.0.0.1:${port}/api/v1/matches/m1/view`);
        assert.equal(unauthRes.status, 401);

        const clientRes = await fetch(`http://127.0.0.1:${port}/mtg/client.js`);
        assert.equal(clientRes.status, 200);

        const listRes = await fetch(`http://127.0.0.1:${port}/api/v1/matches`, { headers: signedHeaders() });
        assert.equal(listRes.status, 200);

        const mintRes = await fetch(`http://127.0.0.1:${port}/api/v1/sessions/mint`, { method: 'POST', headers: signedHeaders() });
        assert.equal(mintRes.status, 200);

        const authRes = await fetch(`http://127.0.0.1:${port}/api/v1/matches/m1/view`, { headers: signedHeaders() });
        assert.equal(authRes.status, 200);
        assert.deepEqual(await authRes.json(), { ok: true, user: ADA, provider: 'discord' });

        const ws101 = await new Promise(resolve => {
          const hdrs = signedHeaders();
          const sock = net.connect(port, '127.0.0.1', () => {
            sock.write([
              'GET /ws/v1/matches/m1 HTTP/1.1',
              'Host: localhost',
              'Connection: Upgrade',
              'Upgrade: websocket',
              'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==',
              'Sec-WebSocket-Version: 13',
              `X-Signature-Ed25519: ${hdrs['X-Signature-Ed25519']}`,
              `X-Signature-Timestamp: ${hdrs['X-Signature-Timestamp']}`,
              `X-Discord-Proxy-Payload: ${hdrs['X-Discord-Proxy-Payload']}`,
              '', '',
            ].join('\r\n'));
          });
          let out = '';
          sock.on('data', c => { out += c.toString('utf8'); });
          sock.on('end', () => resolve(out));
        });
        assert.match(ws101, /^HTTP\/1\.1 101 Switching Protocols/);
      } finally {
        app.server.close();
      }
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});
