/**
 * Authenticated WebSocket-to-RMAD v1 TCP bridge for standalone browser proximity/radio voice.
 *
 * Pure Node 22+ standard library (zero npm dependencies). Implements RFC 6455 WebSocket
 * framing, strict CSWSH Origin + auth checks, Civilizationbot AES-256-GCM sealed voice
 * token unsealing, and bidirectional RMAD v1 binary forwarding to Rigmesh ProximityVoiceServer.
 *
 * Canonical Rigmesh AudioSampleFormat codec IDs:
 *   0 = s16le, 1 = f32le, 2 = ima_adpcm, 3 = opus
 */
import { createDecipheriv, createHash, hkdfSync, randomBytes } from 'node:crypto';
import net from 'node:net';

export const RMAD_MAGIC = 'RMAD';
export const RMAD_VERSION = 1;
export const RMAD_HEADER_BYTES = 32;
export const CODEC_S16LE = 0;
export const CODEC_F32LE = 1;
export const CODEC_IMA_ADPCM = 2;
export const CODEC_OPUS = 3;
export const DEFAULT_SAMPLE_RATE = 48000;
export const FRAME_SAMPLES_10MS = 480;
export const IMA_ADPCM_MONO_HEADER_BYTES = 4;

export const VOICE_CHANNELS = new Set(['p', 'r', 't']);
const CHANNEL_OP = { p: 'voice_talk', r: 'voice_radio', t: 'voice_team' };
const WORLD_RE = /^[A-Za-z0-9._/-]{1,80}$/;
const HOST_RE = /^(?:\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]{1,253})$/;
const WS_KEY_RE = /^[A-Za-z0-9+/]{22}==$/;
const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
const TOKEN_LABEL = 'civ13-voice-token:';
const SEAL_INFO = 'civ13-voice-seal';
const POLL_LABEL = 'civ13-voice-state:';
const SAFE_TOKEN_RE = /^[^\s\x00-\x1f\x7f]{16,256}$/;
const SAFE_USER_RE = /^[A-Za-z0-9:_-]{1,64}$/;

export const MAX_WS_FRAME_BYTES = 4096;
export const MAX_WS_FRAGMENTS = 16;
export const MAX_TCP_FRAME_BYTES = 65600;
export const MAX_VOICE_SESSIONS = 32;
export const MAX_FRAMES_PER_SEC = 150;
export const MAX_CONTROL_PER_SEC = 30;
export const MAX_TCP_BACKLOG_BYTES = 65536;
export const MAX_WS_BACKLOG_BYTES = 131072;
export const HANDSHAKE_TIMEOUT_MS = 5000;
export const TOKEN_POLL_TIMEOUT_MS = 12000;
export const TOKEN_POLL_INTERVAL_MS = 400;
export const TOKEN_POLL_BACKOFF_MS = Object.freeze([400, 1000, 1500, 2000]);
export const PING_INTERVAL_MS = 20000;
export const PONG_TIMEOUT_MS = 45000;

/** Returns the SHA-256 token lookup ID matching Civilizationbot VoiceLobbies::tokenId(). */
export const voiceTokenId = key => createHash('sha256').update(TOKEN_LABEL + key, 'utf8').digest('hex');

/** Returns the SHA-1 poll lookup ID matching discord_voice.dm poll_id(). */
export const voicePollId = key => createHash('sha1').update(POLL_LABEL + key, 'utf8').digest('hex');

/**
 * Unseals a Civilizationbot `/voice/token` AES-256-GCM payload:
 * base64(12B nonce | ciphertext | 16B tag) with HKDF-SHA256(key, "", "civ13-voice-seal", 32)
 * and AAD = tokenId.
 */
export function openSealedVoiceToken(key, tokenId, sealedBase64) {
  if (typeof key !== 'string' || !key || typeof tokenId !== 'string' || !/^[0-9a-f]{64}$/i.test(tokenId)) {
    return null;
  }
  if (typeof sealedBase64 !== 'string' || sealedBase64.length < 40 || sealedBase64.length > 16384) {
    return null;
  }
  try {
    const raw = Buffer.from(sealedBase64, 'base64');
    if (raw.length < 28) return null;
    const derived = Buffer.from(hkdfSync('sha256', Buffer.from(key, 'utf8'), Buffer.alloc(0), Buffer.from(SEAL_INFO, 'utf8'), 32));
    const nonce = raw.subarray(0, 12);
    const tag = raw.subarray(raw.length - 16);
    const ciphertext = raw.subarray(12, raw.length - 16);
    const decipher = createDecipheriv('aes-256-gcm', derived, nonce);
    decipher.setAAD(Buffer.from(tokenId, 'utf8'));
    decipher.setAuthTag(tag);
    const plain = Buffer.concat([decipher.update(ciphertext), decipher.final()]).toString('utf8');
    const parsed = JSON.parse(plain);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

function checkHttpOrigin(value, label) {
  if (typeof value !== 'string' || !value) throw new Error(`${label} must be an http(s) origin`);
  let url;
  try { url = new URL(value); } catch { throw new Error(`${label} must be an http(s) origin`); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash || (url.pathname !== '/' && url.pathname !== '')) {
    throw new Error(`${label} must be an http(s) origin`);
  }
  return url.origin;
}

function checkTokenUrl(value, label) {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string' || value.length > 512) throw new Error(`${label} must be an http(s) URL up to 512 chars`);
  let url;
  try { url = new URL(value); } catch { throw new Error(`${label} must be an http(s) URL`); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.hash) {
    throw new Error(`${label} must be an http(s) URL without credentials`);
  }
  return url.href;
}

/** Validates and normalizes `config.voice_gateway`. Returns null when disabled. */
export function checkVoiceGatewayConfig(raw) {
  if (raw === undefined || raw === null || raw === false) return null;
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('voice_gateway must be an object or null');
  }
  const routerHost = raw.router_host === undefined ? '127.0.0.1' : String(raw.router_host).trim();
  if (!routerHost || !HOST_RE.test(routerHost)) {
    throw new Error('voice_gateway.router_host must be a valid hostname or IP address');
  }
  const routerPort = Number(raw.router_port);
  if (!Number.isInteger(routerPort) || routerPort < 1 || routerPort > 65535) {
    throw new Error('voice_gateway.router_port must be a port number (1-65535)');
  }
  const tokenUrl = checkTokenUrl(raw.token_url ?? null, 'voice_gateway.token_url');
  const world = raw.world === undefined || raw.world === null || raw.world === '' ? null : String(raw.world).trim();
  if (world !== null && !WORLD_RE.test(world)) {
    throw new Error('voice_gateway.world must match /^[A-Za-z0-9._/-]{1,80}$/');
  }
  const codec = raw.codec === undefined ? 'ima_adpcm' : String(raw.codec).toLowerCase();
  if (codec !== 'ima_adpcm' && codec !== 's16le') {
    throw new Error('voice_gateway.codec must be "ima_adpcm" or "s16le"');
  }
  const sampleRate = raw.sample_rate === undefined ? DEFAULT_SAMPLE_RATE : Number(raw.sample_rate);
  if (!Number.isInteger(sampleRate) || sampleRate < 8000 || sampleRate > 48000) {
    throw new Error('voice_gateway.sample_rate must be an integer between 8000 and 48000');
  }
  const rawOrigins = raw.allowed_origins ?? [];
  if (!Array.isArray(rawOrigins) || rawOrigins.length > 32) {
    throw new Error('voice_gateway.allowed_origins must be a list of up to 32 origins');
  }
  const allowedOrigins = rawOrigins.map(o => checkHttpOrigin(o, 'voice_gateway.allowed_origins'));
  return {
    router_host: routerHost.startsWith('[') && routerHost.endsWith(']') ? routerHost.slice(1, -1) : routerHost,
    router_port: routerPort,
    token_url: tokenUrl,
    world,
    codec,
    codec_id: codec === 'ima_adpcm' ? CODEC_IMA_ADPCM : CODEC_S16LE,
    sample_rate: sampleRate,
    allowed_origins: allowedOrigins,
  };
}

/** Parses `host:port` (supporting `[::1]:port`) from `--voice-router`. */
export function parseHostPort(spec) {
  if (typeof spec !== 'string' || !spec.trim()) throw new Error('--voice-router must be host:port');
  const trimmed = spec.trim();
  let host, portText;
  if (trimmed.startsWith('[')) {
    const end = trimmed.indexOf(']:');
    if (end < 0) throw new Error('--voice-router must be [ipv6]:port');
    host = trimmed.slice(1, end);
    portText = trimmed.slice(end + 2);
  } else {
    const idx = trimmed.lastIndexOf(':');
    if (idx <= 0) throw new Error('--voice-router must be host:port');
    host = trimmed.slice(0, idx);
    portText = trimmed.slice(idx + 1);
  }
  const port = Number(portText);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('--voice-router port must be 1-65535');
  return { router_host: host, router_port: port };
}

/** Encodes one 32-byte RMAD v1 packet (header + payload). */
export function encodeRmadPacket({
  codec = CODEC_IMA_ADPCM,
  channels = 1,
  flags = 0,
  streamId = 0,
  seq = 0,
  sampleRate = DEFAULT_SAMPLE_RATE,
  frameCount = FRAME_SAMPLES_10MS,
  ptsUs = 0n,
  payload = Buffer.alloc(0),
}) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(payload);
  if (data.length > 65535) throw new RangeError('RMAD payload exceeds 65535 bytes');
  if (channels < 1 || channels > 16) throw new RangeError('RMAD channels must be 1..16');
  const out = Buffer.allocUnsafe(RMAD_HEADER_BYTES + data.length);
  out.write(RMAD_MAGIC, 0, 4, 'ascii');
  out[4] = RMAD_VERSION;
  out[5] = codec & 0xff;
  out[6] = channels & 0xff;
  out[7] = flags & 0xff;
  out.writeUInt32BE(streamId >>> 0, 8);
  out.writeUInt32BE(seq >>> 0, 12);
  out.writeUInt32BE(sampleRate >>> 0, 16);
  out.writeUInt16BE(frameCount & 0xffff, 20);
  out.writeBigUInt64BE(BigInt(ptsUs), 22);
  out.writeUInt16BE(data.length & 0xffff, 30);
  if (data.length) data.copy(out, RMAD_HEADER_BYTES);
  return out;
}

/** Decodes and validates a 32-byte RMAD v1 packet, or returns null. */
export function decodeRmadPacket(bytes) {
  const buf = Buffer.isBuffer(bytes) ? bytes : Buffer.from(bytes);
  if (buf.length < RMAD_HEADER_BYTES) return null;
  if (buf.toString('ascii', 0, 4) !== RMAD_MAGIC) return null;
  const version = buf[4];
  if (version !== RMAD_VERSION) return null;
  const codec = buf[5];
  const channels = buf[6];
  const flags = buf[7];
  if (channels < 1 || channels > 16) return null;
  const streamId = buf.readUInt32BE(8);
  const seq = buf.readUInt32BE(12);
  const sampleRate = buf.readUInt32BE(16);
  const frameCount = buf.readUInt16BE(20);
  const ptsUs = buf.readBigUInt64BE(22);
  const payloadLen = buf.readUInt16BE(30);
  if (buf.length !== RMAD_HEADER_BYTES + payloadLen) return null;
  return {
    header: { version, codec, channels, flags, streamId, seq, sampleRate, frameCount, ptsUs, payloadLen },
    payload: buf.subarray(RMAD_HEADER_BYTES),
  };
}

/** Validates an inbound browser WebSocket audio frame: [1B ch][RMAD v1]. */
export function unwrapWsVoiceFrame(buf, { expectedSampleRate = DEFAULT_SAMPLE_RATE } = {}) {
  if (!Buffer.isBuffer(buf) || buf.length < 1 + RMAD_HEADER_BYTES || buf.length > MAX_WS_FRAME_BYTES) return null;
  const channel = String.fromCharCode(buf[0]);
  if (!VOICE_CHANNELS.has(channel)) return null;
  const rmad = buf.subarray(1);
  const decoded = decodeRmadPacket(rmad);
  if (!decoded) return null;
  const { header, payload } = decoded;
  if (header.channels !== 1) return null;
  if (header.codec !== CODEC_S16LE && header.codec !== CODEC_IMA_ADPCM) return null;
  if (header.sampleRate !== expectedSampleRate) return null;
  if (header.frameCount < 1 || header.frameCount > 960) return null;
  if (header.codec === CODEC_IMA_ADPCM) {
    const expectedLen = IMA_ADPCM_MONO_HEADER_BYTES + Math.ceil(header.frameCount / 2);
    if (payload.length !== expectedLen) return null;
    if (payload[2] > 88) return null;
  } else if (payload.length !== header.frameCount * 2) {
    return null;
  }
  return { channel, header, payload, rmad };
}

/** Wraps [1B ch][RMAD v1] with a 4-byte BE length prefix for ProximityVoiceServer TCP transport. */
export function wrapTcpVoiceFrame(channel, rmadPacket) {
  const chByte = typeof channel === 'string' ? channel.charCodeAt(0) : channel;
  const totalPayload = 1 + rmadPacket.length;
  const out = Buffer.allocUnsafe(4 + totalPayload);
  out.writeUInt32BE(totalPayload, 0);
  out[4] = chByte & 0xff;
  rmadPacket.copy(out, 5);
  return out;
}

/** Incremental parser for ProximityVoiceServer TCP frames: [4B BE len][1B ch][RMAD v1]. */
export function takeTcpVoiceFrames(state, chunk) {
  state.buffer = state.buffer.length ? Buffer.concat([state.buffer, chunk]) : Buffer.from(chunk);
  const frames = [];
  while (state.buffer.length >= 4) {
    const len = state.buffer.readUInt32BE(0);
    if (len < 1 + RMAD_HEADER_BYTES || len > MAX_TCP_FRAME_BYTES) {
      return { frames, error: 'invalid_frame_length' };
    }
    if (state.buffer.length < 4 + len) break;
    const channel = String.fromCharCode(state.buffer[4]);
    const rmad = state.buffer.subarray(5, 4 + len);
    state.buffer = state.buffer.subarray(4 + len);
    if (!VOICE_CHANNELS.has(channel) || !decodeRmadPacket(rmad)) continue;
    frames.push({ channel, rmad });
  }
  return { frames, error: null };
}

/** Computes RFC 6455 Sec-WebSocket-Accept header value. */
export function wsAcceptKey(clientKey) {
  return createHash('sha1').update(clientKey + WS_GUID, 'ascii').digest('base64');
}

/** Encodes a single unmasked server-to-client RFC 6455 frame. */
export function encodeWsFrame(opcode, payload = Buffer.alloc(0)) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(payload);
  const len = data.length;
  let header;
  if (len < 126) {
    header = Buffer.allocUnsafe(2);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.allocUnsafe(4);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.allocUnsafe(10);
    header[0] = 0x80 | (opcode & 0x0f);
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  return len ? Buffer.concat([header, data]) : header;
}

/** Encodes an RFC 6455 close frame with status code and optional short UTF-8 reason. */
export function encodeWsClose(code = 1000, reason = '') {
  const r = Buffer.from(String(reason).slice(0, 120), 'utf8');
  const payload = Buffer.allocUnsafe(2 + r.length);
  payload.writeUInt16BE(code & 0xffff, 0);
  if (r.length) r.copy(payload, 2);
  return encodeWsFrame(0x8, payload);
}

/**
 * Stateful RFC 6455 client-to-server frame decoder.
 * Strictly requires MASK=1, RSV=0, valid opcodes, and bounds payloads to maxBytes.
 */
export class WsFrameDecoder {
  constructor({ maxBytes = MAX_WS_FRAME_BYTES } = {}) {
    this.maxBytes = maxBytes;
    this.buffer = Buffer.alloc(0);
    this.fragOpcode = null;
    this.fragParts = [];
    this.fragLength = 0;
  }

  push(chunk) {
    if (!chunk?.length) return { messages: [], closeCode: null };
    this.buffer = this.buffer.length ? Buffer.concat([this.buffer, chunk]) : Buffer.from(chunk);
    const messages = [];
    while (this.buffer.length >= 2) {
      const b0 = this.buffer[0];
      const b1 = this.buffer[1];
      const fin = (b0 & 0x80) !== 0;
      const rsv = b0 & 0x70;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;

      if (rsv !== 0 || !masked) return { messages, closeCode: 1002 };
      const isControl = (opcode & 0x08) !== 0;
      if (isControl && (!fin || len > 125)) return { messages, closeCode: 1002 };
      if (![0x0, 0x1, 0x2, 0x8, 0x9, 0xa].includes(opcode)) return { messages, closeCode: 1002 };

      let offset = 2;
      if (len === 126) {
        if (this.buffer.length < 4) break;
        len = this.buffer.readUInt16BE(2);
        offset = 4;
      } else if (len === 127) {
        if (this.buffer.length < 10) break;
        const bigLen = this.buffer.readBigUInt64BE(2);
        if (bigLen > BigInt(this.maxBytes)) return { messages, closeCode: 1009 };
        len = Number(bigLen);
        offset = 10;
      }
      if (len > this.maxBytes) return { messages, closeCode: 1009 };
      if (this.buffer.length < offset + 4 + len) break;

      const mask = this.buffer.subarray(offset, offset + 4);
      const raw = this.buffer.subarray(offset + 4, offset + 4 + len);
      const payload = Buffer.allocUnsafe(len);
      for (let i = 0; i < len; i++) payload[i] = raw[i] ^ mask[i & 3];
      this.buffer = this.buffer.subarray(offset + 4 + len);

      if (isControl) {
        messages.push({ opcode, payload });
        continue;
      }
      if (opcode === 0x0) {
        if (this.fragOpcode === null) return { messages, closeCode: 1002 };
        if (this.fragParts.length >= MAX_WS_FRAGMENTS) return { messages, closeCode: 1009 };
        this.fragLength += len;
        if (this.fragLength > this.maxBytes) return { messages, closeCode: 1009 };
        this.fragParts.push(payload);
        if (fin) {
          messages.push({ opcode: this.fragOpcode, payload: Buffer.concat(this.fragParts, this.fragLength) });
          this.fragOpcode = null;
          this.fragParts = [];
          this.fragLength = 0;
        }
      } else {
        if (this.fragOpcode !== null) return { messages, closeCode: 1002 };
        if (fin) {
          messages.push({ opcode, payload });
        } else {
          this.fragOpcode = opcode;
          this.fragParts = [payload];
          this.fragLength = len;
        }
      }
    }
    return { messages, closeCode: null };
  }
}

/** Rejects WebSocket upgrade requests with a clean HTTP response and closes the socket. */
function rejectUpgrade(socket, status, text) {
  if (socket.destroyed) return;
  try {
    socket.end(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\nX-Content-Type-Options: nosniff\r\n\r\n`);
  } catch {
    socket.destroy();
  }
}

/** Strictly checks the WebSocket Origin header against publicUrl, allowedOrigins, or same-origin Host. */
export function isAllowedVoiceOrigin(req, { publicUrl = null, allowedOrigins = [] } = {}) {
  const originHeader = req.headers.origin;
  if (typeof originHeader !== 'string' || !originHeader) return false;
  let origin;
  try {
    const u = new URL(originHeader);
    if (!['http:', 'https:'].includes(u.protocol) || u.username || u.password || u.search || u.hash || (u.pathname !== '/' && u.pathname !== '')) {
      return false;
    }
    origin = u.origin;
  } catch {
    return false;
  }
  if (allowedOrigins.includes(origin)) return true;
  if (publicUrl) return origin === publicUrl;
  const first = v => String(Array.isArray(v) ? v[0] : v ?? '').split(',')[0].trim();
  const host = first(req.headers['x-forwarded-host']) || first(req.headers.host);
  if (!host || !/^(?:\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)(?::\d{1,5})?$/.test(host)) return false;
  const local = /^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::\d+)?$/i.test(host);
  const proto = first(req.headers['x-forwarded-proto']).toLowerCase() || (req.socket?.encrypted || !local ? 'https' : 'http');
  if (proto !== 'http' && proto !== 'https') return false;
  try {
    const expected = new URL(`${proto}://${host}`).origin;
    return origin === expected;
  } catch {
    return false;
  }
}

async function fetchSealedToken(tokenUrl, key, { fetchImpl = globalThis.fetch, signal = null } = {}) {
  const tokenId = voiceTokenId(key);
  const deadline = Date.now() + TOKEN_POLL_TIMEOUT_MS;
  let attempt = 0;
  while (Date.now() < deadline && !signal?.aborted) {
    const res = await fetchImpl(tokenUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ id: tokenId }),
      signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(5000)]) : AbortSignal.timeout(5000),
    });
    if (res.status === 202) {
      await res.body?.cancel?.().catch(() => {});
      const delay = TOKEN_POLL_BACKOFF_MS[Math.min(attempt, TOKEN_POLL_BACKOFF_MS.length - 1)];
      attempt++;
      if (Date.now() + delay >= deadline) break;
      await new Promise(r => setTimeout(r, delay));
      continue;
    }
    if (!res.ok) {
      await res.body?.cancel?.().catch(() => {});
      return { error: `Voice token service refused (${res.status}).` };
    }
    const text = await res.text();
    if (text.length > 32768) return { error: 'Voice token response too large.' };
    let body;
    try { body = JSON.parse(text); } catch { return { error: 'Invalid voice token response.' }; }
    const opened = body?.v === 1 ? openSealedVoiceToken(key, tokenId, body.sealed) : null;
    if (!opened) return { error: 'Could not unseal voice session token.' };
    return { token: opened };
  }
  return { error: 'Timed out waiting for voice session token.' };
}

/**
 * Authenticated Browser Voice Gateway bridging `/api/voice` WebSocket clients to
 * a configured Rigmesh `ProximityVoiceServer` TCP endpoint.
 */
export class BrowserVoiceGateway {
  constructor(config, {
    publicUrl = null,
    authResolver,
    viewerResolver,
    tokenResolver = null,
    fetchImpl = globalThis.fetch,
  } = {}) {
    this.config = config;
    this.publicUrl = publicUrl;
    this.authResolver = authResolver;
    this.viewerResolver = viewerResolver;
    this.tokenResolver = tokenResolver;
    this.fetchImpl = fetchImpl;
    this.sessions = new Map(); // viewId -> session
  }

  /** Public non-secret capability info for GET /api/voice/config. */
  publicConfig() {
    return {
      voice_enabled: true,
      codec: this.config.codec,
      codec_id: this.config.codec_id,
      sample_rate: this.config.sample_rate,
      frame_samples: FRAME_SAMPLES_10MS,
      channels: 1,
      ws_path: '/api/voice',
    };
  }

  /** Immediately disconnects any active voice session tied to viewId. */
  closeForView(viewId) {
    const session = this.sessions.get(viewId);
    if (session) session.close(1000, 'view_closed');
  }

  /** Immediately disconnects all active voice sessions owned by user. */
  closeForUser(user) {
    for (const session of [...this.sessions.values()]) {
      if (session.user === user) session.close(1000, 'signed_out');
    }
  }

  /** Closes all active browser voice sessions (for server shutdown). */
  closeAll() {
    for (const session of [...this.sessions.values()]) session.close(1001, 'server_shutdown');
  }

  /** Handles HTTP Upgrade requests for `/api/voice`. */
  async handleUpgrade(req, socket, head) {
    if (!isAllowedVoiceOrigin(req, { publicUrl: this.publicUrl, allowedOrigins: this.config.allowed_origins })) {
      return rejectUpgrade(socket, 403, 'Forbidden');
    }
    const auth = this.authResolver(req);
    if (!auth?.ok) {
      return rejectUpgrade(socket, auth?.status ?? 401, auth?.status === 403 ? 'Forbidden' : 'Unauthorized');
    }
    const upgrade = String(req.headers.upgrade ?? '').toLowerCase();
    const version = String(req.headers['sec-websocket-version'] ?? '');
    const wsKey = String(req.headers['sec-websocket-key'] ?? '');
    if (upgrade !== 'websocket' || version !== '13' || !WS_KEY_RE.test(wsKey)) {
      return rejectUpgrade(socket, 400, 'Bad Request');
    }
    let url;
    try { url = new URL(req.url, 'http://localhost'); } catch { return rejectUpgrade(socket, 400, 'Bad Request'); }
    const viewId = url.searchParams.get('view');
    const viewer = this.viewerResolver(auth.user, viewId);
    if (!viewer) return rejectUpgrade(socket, 410, 'Gone');
    if (!this.sessions.has(viewer.id) && this.sessions.size >= MAX_VOICE_SESSIONS) {
      return rejectUpgrade(socket, 503, 'Service Unavailable');
    }

    // Replace any previous voice socket for the same view.
    this.sessions.get(viewer.id)?.close(1000, 'replaced');

    const accept = wsAcceptKey(wsKey);
    socket.write(
      'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${accept}\r\n` +
      'X-Content-Type-Options: nosniff\r\n\r\n',
    );
    socket.setNoDelay?.(true);

    const session = this.#createSession(viewer, auth.user, socket, head);
    this.sessions.set(viewer.id, session);
  }

  #createSession(viewer, user, wsSocket, head) {
    const gateway = this;
    const decoder = new WsFrameDecoder({ maxBytes: MAX_WS_FRAME_BYTES });
    const abort = new AbortController();
    const tcpState = { buffer: Buffer.alloc(0) };
    let tcp = null;
    let tcpReady = false;
    let closed = false;
    let started = false;
    let voiceKey = null;
    let streamId = 0;
    let muted = false;
    let deafened = false;
    let activeChannel = null; // 'p' | 'r' | 't' | null
    let lastPong = Date.now();
    let frameTokens = MAX_FRAMES_PER_SEC;
    let lastRefill = Date.now();
    let controlTokens = MAX_CONTROL_PER_SEC;
    let lastControlRefill = Date.now();

    const sendWs = (opcode, payload) => {
      if (closed || wsSocket.destroyed) return false;
      if (wsSocket.writableLength > MAX_WS_BACKLOG_BYTES) return false;
      try { wsSocket.write(encodeWsFrame(opcode, payload)); return true; } catch { return false; }
    };
    const sendJson = obj => sendWs(0x1, Buffer.from(JSON.stringify(obj), 'utf8'));
    const sendStatus = (state, message = '') => sendJson({ type: 'status', state, message });

    const allowControl = () => {
      const now = Date.now();
      const elapsed = Math.max(0, now - lastControlRefill);
      if (elapsed > 0) {
        controlTokens = Math.min(MAX_CONTROL_PER_SEC, controlTokens + (elapsed / 1000) * MAX_CONTROL_PER_SEC);
        lastControlRefill = now;
      }
      if (controlTokens < 1) return false;
      controlTokens -= 1;
      return true;
    };

    const setPtt = next => {
      const clean = next && VOICE_CHANNELS.has(next) ? next : null;
      if (activeChannel === clean) return;
      const prev = activeChannel;
      activeChannel = clean;
      const inputs = [];
      if (prev && CHANNEL_OP[prev]) inputs.push({ do: CHANNEL_OP[prev], held: 0 });
      if (clean && CHANNEL_OP[clean]) inputs.push({ do: CHANNEL_OP[clean], held: 1 });
      if (inputs.length && !viewer.closed && viewer.land) {
        viewer.play({ op: 'input', inputs }).catch(() => {});
      }
      sendJson({ type: 'ptt', channel: activeChannel });
    };

    const pingTimer = setInterval(() => {
      if (closed) return;
      if (Date.now() - lastPong > PONG_TIMEOUT_MS) return close(1001, 'ping_timeout');
      sendWs(0x9, Buffer.alloc(0));
    }, PING_INTERVAL_MS);
    pingTimer.unref?.();

    const close = (code = 1000, reason = '') => {
      if (closed) return;
      closed = true;
      abort.abort();
      clearInterval(pingTimer);
      if (gateway.sessions.get(viewer.id) === session) gateway.sessions.delete(viewer.id);
      if (activeChannel && CHANNEL_OP[activeChannel] && !viewer.closed && viewer.land) {
        viewer.play({ op: 'input', inputs: [{ do: CHANNEL_OP[activeChannel], held: 0 }] }).catch(() => {});
      }
      activeChannel = null;
      if (voiceKey && !viewer.closed && viewer.land) {
        viewer.play({ op: 'voice_detach' }).catch(() => {});
      }
      voiceKey = null;
      if (tcp && !tcp.destroyed) tcp.destroy();
      tcp = null;
      tcpReady = false;
      if (!wsSocket.destroyed) {
        try { wsSocket.end(encodeWsClose(code, reason)); } catch { wsSocket.destroy(); }
      }
    };

    const allowAudioFrame = () => {
      const now = Date.now();
      const elapsed = Math.max(0, now - lastRefill);
      if (elapsed > 0) {
        frameTokens = Math.min(MAX_FRAMES_PER_SEC, frameTokens + (elapsed / 1000) * MAX_FRAMES_PER_SEC);
        lastRefill = now;
      }
      if (frameTokens < 1) return false;
      frameTokens -= 1;
      return true;
    };

    const connectRouter = ({ world, userId, token }) => new Promise((resolve, reject) => {
      if (!WORLD_RE.test(world) || !SAFE_USER_RE.test(userId) || !SAFE_TOKEN_RE.test(token)) {
        return reject(new Error('Invalid voice router credentials.'));
      }
      const sock = net.connect({ host: gateway.config.router_host, port: gateway.config.router_port, noDelay: true });
      tcp = sock;
      let handshakeBuf = Buffer.alloc(0);
      let settled = false;
      const timer = setTimeout(() => {
        if (!settled) { settled = true; sock.destroy(); reject(new Error('Voice router handshake timed out.')); }
      }, HANDSHAKE_TIMEOUT_MS);
      const onAbort = () => {
        clearTimeout(timer);
        if (!settled) { settled = true; reject(new Error('cancelled')); }
        sock.destroy();
      };
      abort.signal.addEventListener('abort', onAbort, { once: true });

      sock.on('connect', () => {
        sock.write(`HELLO ${world} ${userId} all ${token}\n`);
      });
      sock.on('data', chunk => {
        if (!tcpReady) {
          handshakeBuf = handshakeBuf.length ? Buffer.concat([handshakeBuf, chunk]) : Buffer.from(chunk);
          const nl = handshakeBuf.indexOf(0x0a);
          if (nl < 0) {
            if (handshakeBuf.length > 512) {
              clearTimeout(timer);
              settled = true;
              sock.destroy();
              reject(new Error('Voice router handshake too large.'));
            }
            return;
          }
          clearTimeout(timer);
          const line = handshakeBuf.subarray(0, nl).toString('utf8').trim();
          const restBuf = handshakeBuf.subarray(nl + 1);
          handshakeBuf = Buffer.alloc(0);
          const match = /^OK (\d+)$/.exec(line);
          if (!match) {
            settled = true;
            sock.destroy();
            reject(new Error('Voice router rejected session.'));
            return;
          }
          streamId = Number(match[1]) >>> 0;
          tcpReady = true;
          settled = true;
          resolve(streamId);
          if (restBuf.length) {
            const { frames, error } = takeTcpVoiceFrames(tcpState, restBuf);
            if (error) return close(1011, 'router_protocol_error');
            for (const f of frames) if (!deafened) sendWs(0x2, Buffer.concat([Buffer.from(f.channel, 'ascii'), f.rmad]));
          }
          return;
        }
        if (closed) return;
        const { frames, error } = takeTcpVoiceFrames(tcpState, chunk);
        if (error) return close(1011, 'router_protocol_error');
        if (deafened) return;
        for (const f of frames) {
          sendWs(0x2, Buffer.concat([Buffer.from(f.channel, 'ascii'), f.rmad]));
        }
      });
      sock.on('error', () => {
        clearTimeout(timer);
        if (!settled) { settled = true; reject(new Error('Voice router unavailable.')); }
        else if (!closed) { sendStatus('error', 'Voice server disconnected.'); close(1011, 'router_disconnected'); }
      });
      sock.on('close', () => {
        clearTimeout(timer);
        abort.signal.removeEventListener('abort', onAbort);
        if (!settled) { settled = true; reject(new Error('Voice router closed connection.')); }
        else if (!closed) { sendStatus('error', 'Voice server disconnected.'); close(1000, 'router_closed'); }
      });
    });

    const startSession = async msg => {
      if (started) return;
      if (msg?.age !== 1) {
        sendStatus('error', 'Confirm the minimum age requirement before joining voice.');
        return close(1008, 'age_unconfirmed');
      }
      if (viewer.closed || !viewer.land || !viewer.playing) {
        sendStatus('error', 'Press Play before joining voice chat.');
        return close(1008, 'not_playing');
      }
      started = true;
      sendStatus('connecting', 'Attaching voice session...');
      const key = randomBytes(32).toString('base64url');
      voiceKey = key;
      try {
        const attached = await viewer.play({ op: 'voice_attach', key, age: 1 });
        if (closed) return;
        if (!attached || attached.error) {
          sendStatus('error', attached?.message || 'Could not attach voice to character.');
          return close(1008, 'attach_failed');
        }
        sendStatus('waiting_token', 'Authorizing voice session...');
        let creds;
        if (gateway.tokenResolver) {
          creds = await gateway.tokenResolver({ viewer, user, key, signal: abort.signal });
        } else if (gateway.config.token_url) {
          const got = await fetchSealedToken(gateway.config.token_url, key, { fetchImpl: gateway.fetchImpl, signal: abort.signal });
          if (closed) return;
          if (got.error || !got.token) {
            sendStatus('error', got.error || 'Voice authorization failed.');
            return close(1011, 'token_failed');
          }
          const t = got.token;
          creds = {
            world: gateway.config.world ?? t.server ?? viewer.land.id,
            userId: t.rigmesh_user ?? t.user_id,
            token: t.rigmesh_token,
          };
        } else {
          sendStatus('error', 'Voice token service is not configured.');
          return close(1011, 'unconfigured');
        }
        if (closed) return;
        if (!creds?.world || !creds?.userId || !creds?.token) {
          sendStatus('error', 'Voice router is not available for this world right now.');
          return close(1011, 'no_rigmesh_token');
        }
        await connectRouter(creds);
        if (closed) return;
        sendJson({
          type: 'ready',
          stream_id: streamId,
          codec: gateway.config.codec,
          codec_id: gateway.config.codec_id,
          sample_rate: gateway.config.sample_rate,
          frame_samples: FRAME_SAMPLES_10MS,
          channels: 1,
        });
        sendStatus('connected', 'Voice connected.');
      } catch (err) {
        if (closed) return;
        sendStatus('error', err?.message || 'Voice connection failed.');
        close(1011, 'connect_failed');
      }
    };

    const handleControl = payload => {
      if (!allowControl()) return;
      let msg;
      try { msg = JSON.parse(payload.toString('utf8')); } catch { return sendStatus('error', 'Malformed control message.'); }
      if (!msg || typeof msg !== 'object' || Array.isArray(msg)) return;
      switch (msg.type) {
        case 'start': startSession(msg); break;
        case 'ptt': setPtt(muted || deafened ? null : msg.channel); break;
        case 'mute':
          muted = Boolean(msg.muted);
          if (muted) setPtt(null);
          break;
        case 'deafen':
          deafened = Boolean(msg.deafened);
          if (deafened) setPtt(null);
          break;
        case 'ping': sendJson({ type: 'pong' }); break;
        case 'stop': close(1000, 'stopped'); break;
        default: break;
      }
    };

    const handleAudio = payload => {
      if (!tcpReady || !tcp || tcp.destroyed || muted || deafened || !activeChannel) return;
      if (!allowAudioFrame()) return;
      const frame = unwrapWsVoiceFrame(payload, { expectedSampleRate: gateway.config.sample_rate });
      if (!frame) return;
      if (frame.channel !== activeChannel) return; // server-side PTT gating
      if (tcp.writableLength > MAX_TCP_BACKLOG_BYTES) return;
      // Copy header+payload so we never mutate shared buffers and overwrite stream_id with server-assigned ID.
      const rmad = Buffer.from(frame.rmad);
      rmad.writeUInt32BE(streamId >>> 0, 8);
      tcp.write(wrapTcpVoiceFrame(frame.channel, rmad));
    };

    const processChunk = chunk => {
      if (closed) return;
      const { messages, closeCode } = decoder.push(chunk);
      if (closeCode !== null) return close(closeCode, 'protocol_error');
      for (const msg of messages) {
        if (closed) return;
        if (msg.opcode === 0x8) return close(1000, 'client_closed');
        if (msg.opcode === 0x9) { sendWs(0xa, msg.payload); continue; }
        if (msg.opcode === 0xa) { lastPong = Date.now(); continue; }
        if (msg.opcode === 0x1) handleControl(msg.payload);
        else if (msg.opcode === 0x2) handleAudio(msg.payload);
      }
    };

    const session = { viewId: viewer.id, user, close };
    wsSocket.on('data', processChunk);
    wsSocket.on('close', () => close(1000, 'closed'));
    wsSocket.on('error', () => close(1011, 'socket_error'));
    if (head?.length) processChunk(head);
    return session;
  }
}
