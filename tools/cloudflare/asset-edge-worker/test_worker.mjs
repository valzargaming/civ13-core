/**
 * Zero-dependency unit tests for `tools/cloudflare/asset-edge-worker/worker.mjs`.
 *
 * Run with:
 *   node --test tools/cloudflare/asset-edge-worker/test_worker.mjs
 */
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import worker, {
  extractSafeRawPath,
  handleFetch,
  IMMUTABLE_CACHE_CONTROL,
  MANIFEST_CACHE_CONTROL,
  matchRoute,
  MAX_STATUS_BYTES,
  parseByteRange,
  verifyStatusToken,
} from './worker.mjs';

const encoder = new TextEncoder();

function createMockBucket(initial = {}) {
  const store = new Map();
  const stats = { gets: 0, heads: 0, puts: 0, deletes: 0 };

  function putSync(key, value, httpMetadata = {}) {
    const bytes = typeof value === 'string' ? encoder.encode(value) : new Uint8Array(value);
    const md5 = createHash('md5').update(bytes).digest('hex');
    store.set(key, {
      bytes,
      etag: md5,
      httpEtag: `"${md5}"`,
      httpMetadata,
    });
  }

  for (const [k, v] of Object.entries(initial)) {
    putSync(k, v);
  }

  return {
    store,
    stats,
    putSync,
    async head(key) {
      stats.heads += 1;
      const entry = store.get(key);
      if (!entry) return null;
      return {
        key,
        size: entry.bytes.byteLength,
        etag: entry.etag,
        httpEtag: entry.httpEtag,
        httpMetadata: entry.httpMetadata,
      };
    },
    async get(key, options = undefined) {
      stats.gets += 1;
      const entry = store.get(key);
      if (!entry) return null;
      let slice = entry.bytes;
      if (options?.range) {
        const start = options.range.offset ?? 0;
        const end = start + (options.range.length ?? (entry.bytes.byteLength - start));
        slice = entry.bytes.subarray(start, end);
      }
      return {
        key,
        size: entry.bytes.byteLength,
        etag: entry.etag,
        httpEtag: entry.httpEtag,
        httpMetadata: entry.httpMetadata,
        body: slice,
        async arrayBuffer() {
          return slice.buffer.slice(slice.byteOffset, slice.byteOffset + slice.byteLength);
        },
        async text() {
          return new TextDecoder().decode(slice);
        },
      };
    },
    async put(key, value, options = undefined) {
      stats.puts += 1;
      let bytes;
      if (typeof value === 'string') {
        bytes = encoder.encode(value);
      } else if (value instanceof Uint8Array) {
        bytes = new Uint8Array(value);
      } else if (value instanceof ArrayBuffer) {
        bytes = new Uint8Array(value);
      } else {
        bytes = new Uint8Array(await new Response(value).arrayBuffer());
      }
      putSync(key, bytes, options?.httpMetadata ?? {});
    },
    async delete(key) {
      stats.deletes += 1;
      store.delete(key);
    },
  };
}

function createMockEdgeCache() {
  const entries = new Map();
  const keyOf = req => (typeof req === 'string' ? req : req.url);
  return {
    entries,
    async match(req) {
      const saved = entries.get(keyOf(req));
      if (!saved) return undefined;
      return new Response(saved.body, {
        status: saved.status,
        headers: new Headers(saved.headers),
      });
    },
    async put(req, res) {
      const clone = res.clone();
      const body = new Uint8Array(await clone.arrayBuffer());
      entries.set(keyOf(req), {
        status: clone.status,
        headers: [...clone.headers.entries()],
        body,
      });
    },
    async delete(req) {
      return entries.delete(keyOf(req));
    },
  };
}

function createMockCtx() {
  const pending = [];
  return {
    waitUntil(promise) {
      pending.push(Promise.resolve(promise));
    },
    async flush() {
      while (pending.length > 0) {
        const batch = pending.splice(0, pending.length);
        await Promise.all(batch);
      }
    },
  };
}

test('extractSafeRawPath and matchRoute block traversal, encoding tricks, and internal R2 prefixes', () => {
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/base_1234abcd.zip'), '/civ13/packs/base_1234abcd.zip');
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/../manifest.json'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/%2e%2e/manifest.json'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/a%2fb.zip'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/a%5cb.zip'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/packs/null%00.zip'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com//civ13/manifest.json'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/ui/./app.js'), null);
  assert.equal(extractSafeRawPath('https://assets.example.com/civ13/manifest.json/'), null);

  assert.equal(matchRoute('/CIV13/manifest.json'), null);
  assert.equal(matchRoute('/civ13/_history/generations.json'), null);
  assert.equal(matchRoute('/civ13/packs/not-a-zip.txt'), null);
  assert.deepEqual(matchRoute('/kepler-station/packs/starter_deadbeef.zip'), {
    kind: 'pack',
    game: 'kepler-station',
    relPath: 'packs/starter_deadbeef.zip',
    r2Key: 'kepler-station/packs/starter_deadbeef.zip',
  });
  assert.equal(matchRoute('/kepler-station/manifest.json', new Set(['civ13'])), null);
});

test('immutable packs and UI assets populate caches.default and serve repeat GET/HEAD/304/Range with 0 R2 reads', async () => {
  const zipPayload = encoder.encode('PK\x03\x04deterministic-pack-payload-0123456789');
  const jsPayload = 'console.log("tgui ready");\n';
  const bucket = createMockBucket({
    'civ13/packs/base_a1b2c3d4.zip': zipPayload,
    'kepler-station/ui/tgui/sub/app.0123456789ab.js': jsPayload,
  });
  const cache = createMockEdgeCache();
  const ctx = createMockCtx();
  const env = { ASSETS_BUCKET: bucket };

  // First GET fetches from R2 once and populates edge cache.
  const url = 'https://assets.example.com/civ13/packs/base_a1b2c3d4.zip';
  const res1 = await handleFetch(new Request(url), env, ctx, { cache });
  await ctx.flush();

  assert.equal(res1.status, 200);
  assert.equal(res1.headers.get('Cache-Control'), IMMUTABLE_CACHE_CONTROL);
  assert.equal(res1.headers.get('Content-Type'), 'application/zip');
  assert.equal(res1.headers.get('Accept-Ranges'), 'bytes');
  assert.equal(res1.headers.get('Access-Control-Allow-Origin'), '*');
  const etag = res1.headers.get('ETag');
  assert.ok(etag && etag.startsWith('"'));
  assert.deepEqual(new Uint8Array(await res1.arrayBuffer()), zipPayload);
  assert.equal(bucket.stats.gets, 1);
  assert.equal(bucket.stats.heads, 0);

  // Repeat GET (even with cache-busting query string) hits edge cache -> 0 new R2 reads.
  const res2 = await handleFetch(new Request(`${url}?bust=999`), env, ctx, { cache });
  assert.equal(res2.status, 200);
  assert.deepEqual(new Uint8Array(await res2.arrayBuffer()), zipPayload);
  assert.equal(bucket.stats.gets, 1);

  // HEAD hits edge cache -> 0 R2 heads/gets.
  const headRes = await handleFetch(new Request(url, { method: 'HEAD' }), env, ctx, { cache });
  assert.equal(headRes.status, 200);
  assert.equal(headRes.headers.get('Content-Length'), String(zipPayload.byteLength));
  assert.equal((await headRes.arrayBuffer()).byteLength, 0);
  assert.equal(bucket.stats.gets, 1);
  assert.equal(bucket.stats.heads, 0);

  // Conditional GET with If-None-Match hits edge cache -> 304 with 0 R2 reads.
  const notMod = await handleFetch(new Request(url, { headers: { 'If-None-Match': etag } }), env, ctx, { cache });
  assert.equal(notMod.status, 304);
  assert.equal(bucket.stats.gets, 1);

  // Byte Range GET against cached asset -> 206 Partial Content with 0 R2 reads.
  const rangeCached = await handleFetch(
    new Request(url, { headers: { Range: 'bytes=4-16' } }),
    env,
    ctx,
    { cache },
  );
  assert.equal(rangeCached.status, 206);
  assert.equal(rangeCached.headers.get('Content-Range'), `bytes 4-16/${zipPayload.byteLength}`);
  assert.deepEqual(new Uint8Array(await rangeCached.arrayBuffer()), zipPayload.subarray(4, 17));
  assert.equal(bucket.stats.gets, 1);
  assert.equal(bucket.stats.heads, 0);

  // Out-of-bounds Range against cached asset -> 416 with 0 R2 reads.
  const badRange = await handleFetch(
    new Request(url, { headers: { Range: 'bytes=999-1005' } }),
    env,
    ctx,
    { cache },
  );
  assert.equal(badRange.status, 416);
  assert.equal(badRange.headers.get('Content-Range'), `bytes */${zipPayload.byteLength}`);
  assert.equal(bucket.stats.gets, 1);

  // Nested UI asset on a second game slug serves JS MIME + immutable headers.
  const uiUrl = 'https://assets.example.com/kepler-station/ui/tgui/sub/app.0123456789ab.js';
  const uiRes = await handleFetch(new Request(uiUrl), env, ctx, { cache });
  await ctx.flush();
  assert.equal(uiRes.status, 200);
  assert.equal(uiRes.headers.get('Content-Type'), 'text/javascript; charset=utf-8');
  assert.equal(uiRes.headers.get('Cache-Control'), IMMUTABLE_CACHE_CONTROL);
  assert.equal(await uiRes.text(), jsPayload);
});

test('uncached Range requests stream byte slices via R2 range API and reject invalid ranges', async () => {
  const payload = encoder.encode('0123456789abcdefghijklmnopqrstuvwxyz');
  const bucket = createMockBucket({
    'pocket-stronghold/packs/dwarfs_deadbeef.zip': payload,
  });
  const env = { ASSETS_BUCKET: bucket };
  const url = 'https://assets.example.com/pocket-stronghold/packs/dwarfs_deadbeef.zip';

  const resSlice = await handleFetch(
    new Request(url, { headers: { Range: 'bytes=10-15' } }),
    env,
    null,
    { cache: null },
  );
  assert.equal(resSlice.status, 206);
  assert.equal(resSlice.headers.get('Content-Range'), `bytes 10-15/${payload.byteLength}`);
  assert.equal(resSlice.headers.get('Content-Length'), '6');
  assert.equal(await resSlice.text(), 'abcdef');

  const resSuffix = await handleFetch(
    new Request(url, { headers: { Range: 'bytes=-4' } }),
    env,
    null,
    { cache: null },
  );
  assert.equal(resSuffix.status, 206);
  assert.equal(await resSuffix.text(), 'wxyz');

  const resMulti = await handleFetch(
    new Request(url, { headers: { Range: 'bytes=0-1, 4-5' } }),
    env,
    null,
    { cache: null },
  );
  assert.equal(resMulti.status, 416);

  assert.deepEqual(parseByteRange('items=0-5', 20), { kind: 'none' });
  assert.deepEqual(parseByteRange('bytes=10-5', 20), { kind: 'unsatisfiable' });
});

test('manifest.json uses no-cache, must-revalidate and reflects atomic cutover immediately', async () => {
  const bucket = createMockBucket({
    'civ13/manifest.json': JSON.stringify({ schema: 1, starter_pack: 'base', packs: { base: { file: 'packs/base_11111111.zip' } } }),
  });
  const cache = createMockEdgeCache();
  const ctx = createMockCtx();
  const env = { ASSETS_BUCKET: bucket };
  const url = 'https://assets.example.com/civ13/manifest.json';

  const first = await handleFetch(new Request(url), env, ctx, { cache });
  await ctx.flush();
  assert.equal(first.status, 200);
  assert.equal(first.headers.get('Cache-Control'), MANIFEST_CACHE_CONTROL);
  const firstJson = await first.json();
  assert.equal(firstJson.packs.base.file, 'packs/base_11111111.zip');

  // Simulate publish_r2.py atomic manifest flip.
  bucket.putSync(
    'civ13/manifest.json',
    JSON.stringify({ schema: 1, starter_pack: 'base', packs: { base: { file: 'packs/base_22222222.zip' } } }),
  );

  const second = await handleFetch(new Request(url), env, ctx, { cache });
  assert.equal(second.status, 200);
  const secondJson = await second.json();
  assert.equal(secondJson.packs.base.file, 'packs/base_22222222.zip');
});

test('edge status endpoint enforces X-Status-Token, <=64 KiB JSON validation, edge caching, and per-game slice fallback', async () => {
  const bucket = createMockBucket();
  const cache = createMockEdgeCache();
  const ctx = createMockCtx();
  const secret = 's'.repeat(48);
  const env = {
    ASSETS_BUCKET: bucket,
    STATUS_PUSH_TOKEN: secret,
    STATUS_CACHE_TTL_SECONDS: '45',
  };

  assert.equal(await verifyStatusToken(secret, secret), true);
  assert.equal(await verifyStatusToken('wrong', secret), false);
  assert.equal(await verifyStatusToken('', secret), false);
  assert.equal(await verifyStatusToken(secret, ''), false);

  // Unauthenticated PUT refused with 401.
  const unauth = await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'PUT',
      body: JSON.stringify({ ok: true }),
    }),
    env,
    ctx,
    { cache },
  );
  assert.equal(unauth.status, 401);

  // Wrong token refused with 401.
  const wrongTok = await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'PUT',
      headers: { 'X-Status-Token': 'wrong-token' },
      body: JSON.stringify({ ok: true }),
    }),
    env,
    ctx,
    { cache },
  );
  assert.equal(wrongTok.status, 401);

  // Non-object JSON refused with 400.
  const arrayBody = await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'POST',
      headers: { 'X-Status-Token': secret },
      body: JSON.stringify([1, 2, 3]),
    }),
    env,
    ctx,
    { cache },
  );
  assert.equal(arrayBody.status, 400);

  // > 64 KiB payload refused with 413.
  const hugePayload = JSON.stringify({ pad: 'x'.repeat(MAX_STATUS_BYTES + 16) });
  const tooBig = await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'PUT',
      headers: { 'X-Status-Token': secret },
      body: hugePayload,
    }),
    env,
    ctx,
    { cache },
  );
  assert.equal(tooBig.status, 413);

  // Valid combined status push writes R2 and primes edge cache immediately.
  const statusPayload = {
    schema: 1,
    updated_at: '2026-12-29T15:00:00Z',
    games: [
      { id: 'main-world', state: 'running', players: 18 },
      { id: 'hotel', state: 'asleep', players: 0 },
    ],
  };
  const putOk = await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'PUT',
      headers: { 'X-Status-Token': secret, 'Content-Type': 'application/json' },
      body: JSON.stringify(statusPayload),
    }),
    env,
    ctx,
    { cache },
  );
  await ctx.flush();
  assert.equal(putOk.status, 200);
  assert.equal(bucket.stats.puts, 1);

  // Public GET /status.json serves directly from primed edge cache -> 0 R2 gets!
  const getRoot = await handleFetch(new Request('https://assets.example.com/status.json'), env, ctx, { cache });
  assert.equal(getRoot.status, 200);
  assert.match(getRoot.headers.get('Cache-Control') || '', /s-maxage=45/);
  assert.deepEqual(await getRoot.json(), statusPayload);
  assert.equal(bucket.stats.gets, 0);

  // Per-game GET /hotel/status.json extracts slice from combined root status.json and caches it.
  const getHotel1 = await handleFetch(new Request('https://assets.example.com/hotel/status.json'), env, ctx, { cache });
  await ctx.flush();
  assert.equal(getHotel1.status, 200);
  const hotelJson1 = await getHotel1.json();
  assert.equal(hotelJson1.game, 'hotel');
  assert.equal(hotelJson1.status.state, 'asleep');
  const getsAfterFirstSlice = bucket.stats.gets;

  // Repeat GET /hotel/status.json hits edge cache with 0 additional R2 gets.
  const getHotel2 = await handleFetch(new Request('https://assets.example.com/hotel/status.json'), env, ctx, { cache });
  assert.equal(getHotel2.status, 200);
  assert.equal(bucket.stats.gets, getsAfterFirstSlice);

  // Pushing updated root /status.json evicts derived /hotel/status.json cache entry automatically.
  const updatedStatus = {
    schema: 1,
    updated_at: '2026-12-29T15:01:00Z',
    games: [{ id: 'hotel', state: 'running', players: 5 }],
  };
  await handleFetch(
    new Request('https://assets.example.com/status.json', {
      method: 'POST',
      headers: { 'X-Status-Token': secret },
      body: JSON.stringify(updatedStatus),
    }),
    env,
    ctx,
    { cache },
  );
  await ctx.flush();

  const getHotel3 = await handleFetch(new Request('https://assets.example.com/hotel/status.json'), env, ctx, { cache });
  const hotelJson3 = await getHotel3.json();
  assert.equal(hotelJson3.status.players, 5);
});

test('FORCE_HTTPS_EXCEPT_PACKS allows HTTP BYOND 516 .zip packs while redirecting UI, manifest, and status to HTTPS', async () => {
  const bucket = createMockBucket({
    'civ13/packs/base_a1b2c3d4.zip': 'PK-pack',
    'civ13/ui/tgui/app.0123456789ab.js': 'console.log(1);',
    'civ13/manifest.json': '{"schema":1}',
  });
  const env = {
    ASSETS_BUCKET: bucket,
    FORCE_HTTPS_EXCEPT_PACKS: 'true',
  };

  const httpPack = await worker.fetch(
    new Request('http://assets.example.com/civ13/packs/base_a1b2c3d4.zip'),
    env,
    null,
  );
  assert.equal(httpPack.status, 200);
  assert.equal(await httpPack.text(), 'PK-pack');

  for (const path of ['/civ13/ui/tgui/app.0123456789ab.js', '/civ13/manifest.json', '/status.json', '/healthz']) {
    const res = await handleFetch(new Request(`http://assets.example.com${path}`), env, null, { cache: null });
    assert.equal(res.status, 308);
    assert.equal(res.headers.get('Location'), `https://assets.example.com${path}`);
  }
});
