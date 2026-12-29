/**
 * Cloudflare Worker + R2 multi-game asset streaming CDN and edge status cache.
 *
 * Serves content-hashed outputs built by `tools/assets/build_packs.py` and published
 * by `tools/assets/publish_r2.py` from a single free Cloudflare R2 bucket namespaced
 * by game slug (`/<game>/packs/*`, `/<game>/ui/*`, `/<game>/manifest.json`), plus
 * edge-cached public status endpoints (`/status.json` and `/<game>/status.json`).
 *
 * Standard Web Fetch / Cache / WebCrypto APIs only (zero npm dependencies).
 */

export const MAX_STATUS_BYTES = 65536; // 64 KiB cap for pushed status JSON
export const IMMUTABLE_CACHE_CONTROL = 'public, max-age=31536000, immutable';
export const MANIFEST_CACHE_CONTROL = 'no-cache, must-revalidate';
export const DEFAULT_STATUS_TTL_SECONDS = 30;

const GAME_SLUG_RE = /^[a-z0-9][a-z0-9_-]{0,63}$/;
const PATH_SEG_RE = /^[A-Za-z0-9._-]+$/;
const ENCODED_TRAVERSAL_RE = /%(?:2e|2f|5c|00)/i;

const MIME_BY_EXT = Object.freeze({
  '.br': 'application/octet-stream',
  '.css': 'text/css; charset=utf-8',
  '.dmi': 'image/png',
  '.gif': 'image/gif',
  '.html': 'text/html; charset=utf-8',
  '.ico': 'image/x-icon',
  '.jpeg': 'image/jpeg',
  '.jpg': 'image/jpeg',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.map': 'application/json; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.mp3': 'audio/mpeg',
  '.ogg': 'audio/ogg',
  '.opus': 'audio/ogg; codecs=opus',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.txt': 'text/plain; charset=utf-8',
  '.wasm': 'application/wasm',
  '.wav': 'audio/wav',
  '.webm': 'video/webm',
  '.webp': 'image/webp',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.zip': 'application/zip',
});

const encoder = new TextEncoder();
const decoder = new TextDecoder('utf-8', { fatal: true });

/**
 * Extracts and validates the raw URL path before WHATWG URL normalization collapses
 * dot segments, catching `..`, `.`, `//`, `\`, control chars, and encoded traversal.
 */
export function extractSafeRawPath(rawUrl) {
  if (typeof rawUrl !== 'string' || rawUrl.length === 0 || rawUrl.length > 2048) {
    return null;
  }
  const schemeIdx = rawUrl.indexOf('://');
  let pathStart = 0;
  if (schemeIdx !== -1) {
    const slashAfterHost = rawUrl.indexOf('/', schemeIdx + 3);
    pathStart = slashAfterHost === -1 ? rawUrl.length : slashAfterHost;
  }
  let pathEnd = rawUrl.length;
  const qIdx = rawUrl.indexOf('?', pathStart);
  if (qIdx !== -1 && qIdx < pathEnd) pathEnd = qIdx;
  const hIdx = rawUrl.indexOf('#', pathStart);
  if (hIdx !== -1 && hIdx < pathEnd) pathEnd = hIdx;

  const rawPath = pathStart >= pathEnd ? '/' : rawUrl.slice(pathStart, pathEnd);
  if (!rawPath.startsWith('/') || rawPath.length > 512) return null;
  if (rawPath.includes('\\') || rawPath.includes('//')) return null;
  if (ENCODED_TRAVERSAL_RE.test(rawPath)) return null;

  for (let i = 0; i < rawPath.length; i++) {
    const code = rawPath.charCodeAt(i);
    if (code <= 0x20 || code >= 0x7f) return null;
  }

  if (rawPath === '/') return '/';
  if (rawPath.endsWith('/')) return null;

  const parts = rawPath.slice(1).split('/');
  for (const seg of parts) {
    if (!seg || seg === '.' || seg === '..' || !PATH_SEG_RE.test(seg)) {
      return null;
    }
  }
  return rawPath;
}

function parseAllowedGames(raw) {
  if (typeof raw !== 'string' || !raw.trim()) return null;
  const set = new Set();
  for (const item of raw.split(',')) {
    const slug = item.trim();
    if (slug) set.add(slug);
  }
  return set.size > 0 ? set : null;
}

/**
 * Parses a validated raw path into a typed route descriptor, or returns null.
 */
export function matchRoute(rawPath, allowedGames = null) {
  if (rawPath === '/healthz') {
    return { kind: 'health' };
  }
  if (rawPath === '/status.json') {
    return { kind: 'status', game: null, r2Key: 'status.json' };
  }

  const parts = rawPath.slice(1).split('/');
  if (parts.length < 2) return null;

  const game = parts[0];
  if (!GAME_SLUG_RE.test(game)) return null;
  if (allowedGames && !allowedGames.has(game)) return null;

  if (parts.length === 2) {
    if (parts[1] === 'manifest.json') {
      return { kind: 'manifest', game, r2Key: `${game}/manifest.json` };
    }
    if (parts[1] === 'status.json') {
      return { kind: 'status', game, r2Key: `${game}/status.json` };
    }
    return null;
  }

  const section = parts[1];
  if (section !== 'packs' && section !== 'ui') return null;

  const relParts = parts.slice(2);
  if (relParts.length === 0 || relParts.length > 16) return null;
  const relPath = relParts.join('/');
  if (relPath.length > 256) return null;

  if (section === 'packs') {
    const leaf = relParts[relParts.length - 1];
    if (leaf.length <= 4 || !leaf.toLowerCase().endsWith('.zip')) {
      return null;
    }
    return { kind: 'pack', game, relPath: `packs/${relPath}`, r2Key: `${game}/packs/${relPath}` };
  }

  return { kind: 'ui', game, relPath: `ui/${relPath}`, r2Key: `${game}/ui/${relPath}` };
}

export function contentTypeForPath(pathStr, metadataType = null) {
  const dot = pathStr.lastIndexOf('.');
  if (dot !== -1) {
    const ext = pathStr.slice(dot).toLowerCase();
    if (Object.hasOwn(MIME_BY_EXT, ext)) {
      return MIME_BY_EXT[ext];
    }
  }
  if (typeof metadataType === 'string' && metadataType.trim()) {
    return metadataType.trim();
  }
  return 'application/octet-stream';
}

function corsHeaders(env, allowWrite = false) {
  const origin = typeof env?.CORS_ALLOW_ORIGIN === 'string' && env.CORS_ALLOW_ORIGIN.trim()
    ? env.CORS_ALLOW_ORIGIN.trim()
    : '*';
  return {
    'Access-Control-Allow-Origin': origin,
    'Access-Control-Allow-Methods': allowWrite ? 'GET, HEAD, PUT, POST, OPTIONS' : 'GET, HEAD, OPTIONS',
    'Access-Control-Allow-Headers': allowWrite
      ? 'Range, If-None-Match, Content-Type, X-Status-Token'
      : 'Range, If-None-Match, Content-Type',
    'Access-Control-Expose-Headers': 'Accept-Ranges, Content-Length, Content-Range, ETag',
    'Access-Control-Max-Age': '86400',
    'X-Content-Type-Options': 'nosniff',
  };
}

function jsonResponse(status, payload, env, extraHeaders = {}, headOnly = false) {
  const bodyText = JSON.stringify(payload);
  const bodyBytes = encoder.encode(bodyText);
  const headers = {
    ...corsHeaders(env, false),
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': String(bodyBytes.byteLength),
    'Cache-Control': 'no-store',
    ...extraHeaders,
  };
  return new Response(headOnly ? null : bodyBytes, { status, headers });
}

function normalizeEtag(etag) {
  if (typeof etag !== 'string' || !etag) return null;
  const trimmed = etag.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith('W/"') || (trimmed.startsWith('"') && trimmed.endsWith('"'))) {
    return trimmed;
  }
  return `"${trimmed.replace(/"/g, '')}"`;
}

function stripWeakEtag(tag) {
  const trimmed = tag.trim();
  return trimmed.startsWith('W/') ? trimmed.slice(2).trim() : trimmed;
}

export function ifNoneMatchHit(ifNoneMatchHeader, etag) {
  if (typeof ifNoneMatchHeader !== 'string' || !ifNoneMatchHeader.trim() || !etag) {
    return false;
  }
  const cleanTarget = stripWeakEtag(normalizeEtag(etag));
  for (const rawCandidate of ifNoneMatchHeader.split(',')) {
    const candidate = rawCandidate.trim();
    if (candidate === '*') return true;
    if (stripWeakEtag(candidate) === cleanTarget) return true;
  }
  return false;
}

/**
 * Constant-time token verification using SHA-256 fixed-width 32-byte digest comparison
 * so neither token bytes nor expected secret length leak through timing branches.
 */
export async function verifyStatusToken(providedToken, expectedSecret) {
  if (typeof expectedSecret !== 'string' || expectedSecret.length === 0) {
    return false;
  }
  const candidate = typeof providedToken === 'string' ? providedToken : '';
  const [candBuf, expBuf] = await Promise.all([
    crypto.subtle.digest('SHA-256', encoder.encode(candidate)),
    crypto.subtle.digest('SHA-256', encoder.encode(expectedSecret)),
  ]);
  const a = new Uint8Array(candBuf);
  const b = new Uint8Array(expBuf);
  let diff = providedToken === null || providedToken === undefined || candidate.length === 0 ? 1 : 0;
  for (let i = 0; i < 32; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

async function sha256Hex(bytes) {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
  let hex = '';
  for (let i = 0; i < digest.length; i++) {
    hex += digest[i].toString(16).padStart(2, '0');
  }
  return hex;
}

/**
 * Parses an HTTP single byte Range header (`bytes=start-end`, `bytes=start-`, `bytes=-suffix`).
 * Returns:
 * - `{ kind: 'none' }` when absent or non-bytes unit (ignored per RFC 9110)
 * - `{ kind: 'invalid' }` when `bytes=...` syntax is malformed or multi-range
 * - `{ kind: 'unsatisfiable' }` when out of bounds for `totalSize`
 * - `{ kind: 'ok', start, end, length }` when valid
 */
export function parseByteRange(rangeHeader, totalSize) {
  if (typeof rangeHeader !== 'string' || !rangeHeader.trim()) {
    return { kind: 'none' };
  }
  const trimmed = rangeHeader.trim();
  if (!trimmed.toLowerCase().startsWith('bytes=')) {
    return { kind: 'none' };
  }
  const spec = trimmed.slice(6).trim();
  if (!spec || spec.includes(',')) {
    return { kind: 'invalid' };
  }
  const dash = spec.indexOf('-');
  if (dash === -1) {
    return { kind: 'invalid' };
  }
  const startStr = spec.slice(0, dash).trim();
  const endStr = spec.slice(dash + 1).trim();
  if (!startStr && !endStr) {
    return { kind: 'invalid' };
  }
  if ((startStr && !/^\d+$/.test(startStr)) || (endStr && !/^\d+$/.test(endStr))) {
    return { kind: 'invalid' };
  }
  if (totalSize <= 0) {
    return { kind: 'unsatisfiable' };
  }

  let start;
  let end;
  if (!startStr) {
    const suffix = Number(endStr);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) {
      return { kind: 'unsatisfiable' };
    }
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number(startStr);
    end = endStr ? Number(endStr) : totalSize - 1;
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start > end || start >= totalSize) {
      return { kind: 'unsatisfiable' };
    }
    if (end >= totalSize) {
      end = totalSize - 1;
    }
  }
  return { kind: 'ok', start, end, length: end - start + 1 };
}

function getEdgeCache(options) {
  if (options && Object.hasOwn(options, 'cache')) {
    return options.cache;
  }
  return globalThis.caches?.default ?? null;
}

function canonicalCacheRequest(urlObj, pathnameOverride = null) {
  const target = `${urlObj.origin}${pathnameOverride ?? urlObj.pathname}`;
  return new Request(target, { method: 'GET' });
}

function waitUntilSafe(ctx, promise) {
  if (!promise) return;
  const guarded = Promise.resolve(promise).catch(() => {});
  if (ctx && typeof ctx.waitUntil === 'function') {
    ctx.waitUntil(guarded);
  }
}

async function readBoundedBytes(request, maxBytes) {
  const declared = request.headers.get('Content-Length');
  if (declared !== null) {
    const parsedLen = Number(declared);
    if (Number.isFinite(parsedLen) && parsedLen > maxBytes) {
      return { tooLarge: true, bytes: null };
    }
  }
  if (!request.body) {
    return { tooLarge: false, bytes: new Uint8Array(0) };
  }
  const chunks = [];
  let total = 0;
  const reader = request.body.getReader();
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      const chunk = value instanceof Uint8Array ? value : new Uint8Array(value);
      total += chunk.byteLength;
      if (total > maxBytes) {
        try { await reader.cancel(); } catch {}
        return { tooLarge: true, bytes: null };
      }
      chunks.push(chunk);
    }
  } finally {
    try { reader.releaseLock(); } catch {}
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { tooLarge: false, bytes: out };
}

function statusCacheControl(env) {
  const rawTtl = Number(env?.STATUS_CACHE_TTL_SECONDS ?? DEFAULT_STATUS_TTL_SECONDS);
  const ttl = Number.isFinite(rawTtl) && rawTtl >= 1 ? Math.min(3600, Math.floor(rawTtl)) : DEFAULT_STATUS_TTL_SECONDS;
  const browserMaxAge = Math.max(1, Math.min(15, ttl));
  return `public, max-age=${browserMaxAge}, s-maxage=${ttl}, stale-while-revalidate=${ttl * 2}`;
}

function extractGameFromRootStatus(rootObj, gameSlug) {
  if (!rootObj || typeof rootObj !== 'object' || Array.isArray(rootObj)) return null;
  const games = rootObj.games;
  if (Array.isArray(games)) {
    const found = games.find(entry => entry && typeof entry === 'object' && entry.id === gameSlug);
    if (found) {
      return {
        schema: typeof rootObj.schema === 'number' ? rootObj.schema : 1,
        updated_at: rootObj.updated_at ?? null,
        game: gameSlug,
        status: found,
      };
    }
  } else if (games && typeof games === 'object') {
    if (Object.hasOwn(games, gameSlug) && games[gameSlug] && typeof games[gameSlug] === 'object') {
      return {
        schema: typeof rootObj.schema === 'number' ? rootObj.schema : 1,
        updated_at: rootObj.updated_at ?? null,
        game: gameSlug,
        status: games[gameSlug],
      };
    }
  }
  return null;
}

async function serveCachedOrR2Immutable(request, urlObj, route, env, ctx, cache) {
  const method = request.method;
  if (method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders(env, false) });
  }
  if (method !== 'GET' && method !== 'HEAD') {
    return jsonResponse(405, { error: 'method_not_allowed' }, env, { Allow: 'GET, HEAD, OPTIONS' }, method === 'HEAD');
  }

  const bucket = env?.ASSETS_BUCKET;
  if (!bucket) {
    return jsonResponse(503, { error: 'storage_unconfigured' }, env, {}, method === 'HEAD');
  }

  const cacheReq = canonicalCacheRequest(urlObj);
  const rangeHeader = method === 'GET' ? request.headers.get('Range') : null;
  const ifNoneMatch = request.headers.get('If-None-Match');

  if (cache) {
    const cached = await cache.match(cacheReq);
    if (cached && cached.status === 200) {
      const cachedEtag = cached.headers.get('ETag');
      if (ifNoneMatchHit(ifNoneMatch, cachedEtag)) {
        return new Response(null, {
          status: 304,
          headers: {
            ...corsHeaders(env, false),
            'Cache-Control': IMMUTABLE_CACHE_CONTROL,
            ...(cachedEtag ? { ETag: cachedEtag } : {}),
          },
        });
      }
      if (method === 'HEAD') {
        return new Response(null, { status: 200, headers: new Headers(cached.headers) });
      }
      if (rangeHeader) {
        const fullBytes = new Uint8Array(await cached.arrayBuffer());
        const parsedRange = parseByteRange(rangeHeader, fullBytes.byteLength);
        if (parsedRange.kind === 'invalid' || parsedRange.kind === 'unsatisfiable') {
          return new Response(null, {
            status: 416,
            headers: {
              ...corsHeaders(env, false),
              'Content-Range': `bytes */${fullBytes.byteLength}`,
            },
          });
        }
        if (parsedRange.kind === 'ok') {
          const slice = fullBytes.subarray(parsedRange.start, parsedRange.end + 1);
          const headers = new Headers(cached.headers);
          headers.set('Content-Length', String(slice.byteLength));
          headers.set('Content-Range', `bytes ${parsedRange.start}-${parsedRange.end}/${fullBytes.byteLength}`);
          return new Response(slice, { status: 206, headers });
        }
      }
      return cached;
    }
  }

  if (method === 'HEAD') {
    const headObj = await bucket.head(route.r2Key);
    if (!headObj) {
      return jsonResponse(404, { error: 'not_found' }, env, {}, true);
    }
    const etag = normalizeEtag(headObj.httpEtag || headObj.etag);
    const headers = {
      ...corsHeaders(env, false),
      'Cache-Control': IMMUTABLE_CACHE_CONTROL,
      'Content-Type': contentTypeForPath(route.r2Key, headObj.httpMetadata?.contentType),
      'Content-Length': String(headObj.size),
      'Accept-Ranges': 'bytes',
      ...(etag ? { ETag: etag } : {}),
    };
    if (ifNoneMatchHit(ifNoneMatch, etag)) {
      return new Response(null, {
        status: 304,
        headers: {
          ...corsHeaders(env, false),
          'Cache-Control': IMMUTABLE_CACHE_CONTROL,
          ...(etag ? { ETag: etag } : {}),
        },
      });
    }
    return new Response(null, { status: 200, headers });
  }

  // GET with explicit byte Range on cache miss: validate via R2 head() then stream only the slice.
  if (rangeHeader && rangeHeader.trim().toLowerCase().startsWith('bytes=')) {
    const headObj = await bucket.head(route.r2Key);
    if (!headObj) {
      return jsonResponse(404, { error: 'not_found' }, env);
    }
    const etag = normalizeEtag(headObj.httpEtag || headObj.etag);
    if (ifNoneMatchHit(ifNoneMatch, etag)) {
      return new Response(null, {
        status: 304,
        headers: {
          ...corsHeaders(env, false),
          'Cache-Control': IMMUTABLE_CACHE_CONTROL,
          ...(etag ? { ETag: etag } : {}),
        },
      });
    }
    const parsedRange = parseByteRange(rangeHeader, headObj.size);
    if (parsedRange.kind === 'invalid' || parsedRange.kind === 'unsatisfiable') {
      return new Response(null, {
        status: 416,
        headers: {
          ...corsHeaders(env, false),
          'Content-Range': `bytes */${headObj.size}`,
        },
      });
    }
    const rangedObj = await bucket.get(route.r2Key, {
      range: { offset: parsedRange.start, length: parsedRange.length },
    });
    if (!rangedObj) {
      return jsonResponse(404, { error: 'not_found' }, env);
    }
    const headers = {
      ...corsHeaders(env, false),
      'Cache-Control': IMMUTABLE_CACHE_CONTROL,
      'Content-Type': contentTypeForPath(route.r2Key, headObj.httpMetadata?.contentType),
      'Content-Length': String(parsedRange.length),
      'Content-Range': `bytes ${parsedRange.start}-${parsedRange.end}/${headObj.size}`,
      'Accept-Ranges': 'bytes',
      ...(etag ? { ETag: etag } : {}),
    };
    return new Response(rangedObj.body, { status: 206, headers });
  }

  // Full GET: fetch from R2 once, populate caches.default so repeat hits cost 0 Class B reads.
  const obj = await bucket.get(route.r2Key);
  if (!obj) {
    return jsonResponse(404, { error: 'not_found' }, env);
  }
  const etag = normalizeEtag(obj.httpEtag || obj.etag);
  const headers = {
    ...corsHeaders(env, false),
    'Cache-Control': IMMUTABLE_CACHE_CONTROL,
    'Content-Type': contentTypeForPath(route.r2Key, obj.httpMetadata?.contentType),
    'Content-Length': String(obj.size),
    'Accept-Ranges': 'bytes',
    ...(etag ? { ETag: etag } : {}),
  };
  const response = new Response(obj.body, { status: 200, headers });
  if (cache) {
    waitUntilSafe(ctx, cache.put(cacheReq, response.clone()));
  }
  if (ifNoneMatchHit(ifNoneMatch, etag)) {
    return new Response(null, {
      status: 304,
      headers: {
        ...corsHeaders(env, false),
        'Cache-Control': IMMUTABLE_CACHE_CONTROL,
        ...(etag ? { ETag: etag } : {}),
      },
    });
  }
  return response;
}

async function serveManifest(request, route, env) {
  const method = request.method;
  if (method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders(env, false) });
  }
  if (method !== 'GET' && method !== 'HEAD') {
    return jsonResponse(405, { error: 'method_not_allowed' }, env, { Allow: 'GET, HEAD, OPTIONS' }, method === 'HEAD');
  }
  const bucket = env?.ASSETS_BUCKET;
  if (!bucket) {
    return jsonResponse(503, { error: 'storage_unconfigured' }, env, {}, method === 'HEAD');
  }

  const ifNoneMatch = request.headers.get('If-None-Match');
  if (method === 'HEAD') {
    const headObj = await bucket.head(route.r2Key);
    if (!headObj) {
      return jsonResponse(404, { error: 'not_found' }, env, {}, true);
    }
    const etag = normalizeEtag(headObj.httpEtag || headObj.etag);
    if (ifNoneMatchHit(ifNoneMatch, etag)) {
      return new Response(null, {
        status: 304,
        headers: {
          ...corsHeaders(env, false),
          'Cache-Control': MANIFEST_CACHE_CONTROL,
          ...(etag ? { ETag: etag } : {}),
        },
      });
    }
    return new Response(null, {
      status: 200,
      headers: {
        ...corsHeaders(env, false),
        'Cache-Control': MANIFEST_CACHE_CONTROL,
        'Content-Type': 'application/json; charset=utf-8',
        'Content-Length': String(headObj.size),
        ...(etag ? { ETag: etag } : {}),
      },
    });
  }

  const obj = await bucket.get(route.r2Key);
  if (!obj) {
    return jsonResponse(404, { error: 'not_found' }, env);
  }
  const etag = normalizeEtag(obj.httpEtag || obj.etag);
  if (ifNoneMatchHit(ifNoneMatch, etag)) {
    return new Response(null, {
      status: 304,
      headers: {
        ...corsHeaders(env, false),
        'Cache-Control': MANIFEST_CACHE_CONTROL,
        ...(etag ? { ETag: etag } : {}),
      },
    });
  }
  return new Response(obj.body, {
    status: 200,
    headers: {
      ...corsHeaders(env, false),
      'Cache-Control': MANIFEST_CACHE_CONTROL,
      'Content-Type': 'application/json; charset=utf-8',
      'Content-Length': String(obj.size),
      ...(etag ? { ETag: etag } : {}),
    },
  });
}

async function handleStatusEndpoint(request, urlObj, route, env, ctx, cache) {
  const method = request.method;
  if (method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders(env, true) });
  }

  const bucket = env?.ASSETS_BUCKET;
  if (!bucket) {
    return jsonResponse(503, { error: 'storage_unconfigured' }, env, {}, method === 'HEAD');
  }

  const cacheReq = canonicalCacheRequest(urlObj);
  const cacheControl = statusCacheControl(env);

  if (method === 'PUT' || method === 'POST') {
    const expectedSecret = typeof env?.STATUS_PUSH_TOKEN === 'string' ? env.STATUS_PUSH_TOKEN : '';
    if (!expectedSecret) {
      return jsonResponse(503, { error: 'status_push_disabled' }, env);
    }
    const provided = request.headers.get('X-Status-Token');
    const authorized = await verifyStatusToken(provided, expectedSecret);
    if (!authorized) {
      return jsonResponse(401, { error: 'unauthorized' }, env);
    }

    const bodyRead = await readBoundedBytes(request, MAX_STATUS_BYTES);
    if (bodyRead.tooLarge) {
      return jsonResponse(413, { error: 'payload_too_large', max_bytes: MAX_STATUS_BYTES }, env);
    }
    if (!bodyRead.bytes || bodyRead.bytes.byteLength === 0) {
      return jsonResponse(400, { error: 'empty_body' }, env);
    }

    let decodedText;
    try {
      decodedText = decoder.decode(bodyRead.bytes);
    } catch {
      return jsonResponse(400, { error: 'invalid_utf8' }, env);
    }

    let parsed;
    try {
      parsed = JSON.parse(decodedText);
    } catch {
      return jsonResponse(400, { error: 'invalid_json' }, env);
    }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return jsonResponse(400, { error: 'status_must_be_object' }, env);
    }

    const canonicalBytes = encoder.encode(JSON.stringify(parsed));
    if (canonicalBytes.byteLength > MAX_STATUS_BYTES) {
      return jsonResponse(413, { error: 'payload_too_large', max_bytes: MAX_STATUS_BYTES }, env);
    }

    const digestHex = await sha256Hex(canonicalBytes);
    const etag = `"${digestHex.slice(0, 32)}"`;

    await bucket.put(route.r2Key, canonicalBytes, {
      httpMetadata: {
        contentType: 'application/json; charset=utf-8',
        cacheControl,
      },
      customMetadata: {
        sha256: digestHex,
        updated_at: new Date().toISOString(),
      },
    });

    if (cache) {
      const freshCached = new Response(canonicalBytes, {
        status: 200,
        headers: {
          ...corsHeaders(env, false),
          'Cache-Control': cacheControl,
          'Content-Type': 'application/json; charset=utf-8',
          'Content-Length': String(canonicalBytes.byteLength),
          ETag: etag,
        },
      });
      waitUntilSafe(ctx, cache.put(cacheReq, freshCached));

      // If root /status.json was updated with embedded per-game entries, evict stale derived game caches.
      if (!route.game && parsed.games && typeof cache.delete === 'function') {
        const slugs = Array.isArray(parsed.games)
          ? parsed.games.map(g => g?.id).filter(id => typeof id === 'string' && GAME_SLUG_RE.test(id))
          : (typeof parsed.games === 'object' ? Object.keys(parsed.games).filter(id => GAME_SLUG_RE.test(id)) : []);
        for (const slug of slugs) {
          waitUntilSafe(ctx, cache.delete(canonicalCacheRequest(urlObj, `/${slug}/status.json`)));
        }
      }
    }

    return jsonResponse(200, {
      ok: true,
      key: route.r2Key,
      bytes: canonicalBytes.byteLength,
      etag,
    }, env);
  }

  if (method !== 'GET' && method !== 'HEAD') {
    return jsonResponse(
      405,
      { error: 'method_not_allowed' },
      env,
      { Allow: 'GET, HEAD, PUT, POST, OPTIONS' },
      method === 'HEAD',
    );
  }

  const ifNoneMatch = request.headers.get('If-None-Match');
  if (cache) {
    const cached = await cache.match(cacheReq);
    if (cached && cached.status === 200) {
      const cachedEtag = cached.headers.get('ETag');
      if (ifNoneMatchHit(ifNoneMatch, cachedEtag)) {
        return new Response(null, {
          status: 304,
          headers: {
            ...corsHeaders(env, false),
            'Cache-Control': cacheControl,
            ...(cachedEtag ? { ETag: cachedEtag } : {}),
          },
        });
      }
      if (method === 'HEAD') {
        return new Response(null, { status: 200, headers: new Headers(cached.headers) });
      }
      return cached;
    }
  }

  let bodyBytes = null;
  let etag = null;
  const obj = await bucket.get(route.r2Key);
  if (obj) {
    bodyBytes = new Uint8Array(await obj.arrayBuffer());
    etag = normalizeEtag(obj.httpEtag || obj.etag);
  } else if (route.game) {
    // Fallback: extract `<game>` slice from combined root `status.json` if present.
    const rootObj = await bucket.get('status.json');
    if (rootObj) {
      try {
        const rootJson = JSON.parse(await rootObj.text());
        const slice = extractGameFromRootStatus(rootJson, route.game);
        if (slice) {
          bodyBytes = encoder.encode(JSON.stringify(slice));
          const hex = await sha256Hex(bodyBytes);
          etag = `"${hex.slice(0, 32)}"`;
        }
      } catch {
        bodyBytes = null;
      }
    }
  }

  if (!bodyBytes) {
    return jsonResponse(404, { error: 'not_found' }, env, {}, method === 'HEAD');
  }

  const headers = {
    ...corsHeaders(env, false),
    'Cache-Control': cacheControl,
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': String(bodyBytes.byteLength),
    ...(etag ? { ETag: etag } : {}),
  };

  if (cache) {
    waitUntilSafe(ctx, cache.put(cacheReq, new Response(bodyBytes, { status: 200, headers })));
  }

  if (ifNoneMatchHit(ifNoneMatch, etag)) {
    return new Response(null, {
      status: 304,
      headers: {
        ...corsHeaders(env, false),
        'Cache-Control': cacheControl,
        ...(etag ? { ETag: etag } : {}),
      },
    });
  }

  return new Response(method === 'HEAD' ? null : bodyBytes, { status: 200, headers });
}

/**
 * Main Worker fetch handler, accepting an optional `options` object (`{ cache }`) for
 * zero-dependency `node --test` verification.
 */
export async function handleFetch(request, env = {}, ctx = null, options = undefined) {
  const rawPath = extractSafeRawPath(request.url);
  if (!rawPath) {
    return jsonResponse(400, { error: 'bad_path' }, env, {}, request.method === 'HEAD');
  }

  let urlObj;
  try {
    urlObj = new URL(request.url);
  } catch {
    return jsonResponse(400, { error: 'bad_url' }, env, {}, request.method === 'HEAD');
  }

  const allowedGames = parseAllowedGames(env?.ALLOWED_GAMES);
  const route = matchRoute(rawPath, allowedGames);
  if (!route) {
    return jsonResponse(404, { error: 'not_found' }, env, {}, request.method === 'HEAD');
  }

  // Optional HTTP->HTTPS redirect for everything except `/<game>/packs/*.zip`, allowing
  // BYOND 516 Dream Seeker `client.preload_rsc` HTTP fallback while keeping UI/status HTTPS.
  const forceHttpsExceptPacks = String(env?.FORCE_HTTPS_EXCEPT_PACKS || '').toLowerCase() === 'true';
  if (forceHttpsExceptPacks && urlObj.protocol === 'http:' && route.kind !== 'pack') {
    const httpsUrl = new URL(urlObj.toString());
    httpsUrl.protocol = 'https:';
    return new Response(null, {
      status: 308,
      headers: {
        ...corsHeaders(env, false),
        Location: httpsUrl.toString(),
      },
    });
  }

  if (route.kind === 'health') {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: corsHeaders(env, false) });
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return jsonResponse(405, { error: 'method_not_allowed' }, env, { Allow: 'GET, HEAD, OPTIONS' }, request.method === 'HEAD');
    }
    return jsonResponse(200, { ok: true }, env, {}, request.method === 'HEAD');
  }

  const cache = getEdgeCache(options);
  if (route.kind === 'pack' || route.kind === 'ui') {
    return serveCachedOrR2Immutable(request, urlObj, route, env, ctx, cache);
  }
  if (route.kind === 'manifest') {
    return serveManifest(request, route, env);
  }
  if (route.kind === 'status') {
    return handleStatusEndpoint(request, urlObj, route, env, ctx, cache);
  }

  return jsonResponse(404, { error: 'not_found' }, env, {}, request.method === 'HEAD');
}

export default {
  fetch(request, env, ctx) {
    return handleFetch(request, env, ctx);
  },
};
