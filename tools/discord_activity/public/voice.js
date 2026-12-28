// Standalone browser proximity/radio voice client using Web Audio API + RMAD v1 over WebSocket.
// Uses canonical Rigmesh AudioSampleFormat codec IDs: 0 = s16le, 2 = ima_adpcm.
// IMA-ADPCM mono block layout matches rigmesh-audio ImaAdpcmCodec.php bit-for-bit:
//   [0..1] int16 LE predictor, [2] uint8 step_index (0..88), [3] reserved (0),
//   [4..]  2 samples per byte, low nibble first.

export const RMAD_VERSION = 1;
export const RMAD_HEADER_BYTES = 32;
export const CODEC_S16LE = 0;
export const CODEC_IMA_ADPCM = 2;
export const DEFAULT_SAMPLE_RATE = 48000;
export const FRAME_SAMPLES_10MS = 480;
export const IMA_HEADER_BYTES = 4;

export const IMA_STEP_TABLE = Object.freeze([
  7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
  19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
  50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
  130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
  337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
  876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
  2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
  5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
  15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
]);

export const IMA_INDEX_TABLE = Object.freeze([
  -1, -1, -1, -1, 2, 4, 6, 8,
  -1, -1, -1, -1, 2, 4, 6, 8,
]);

const clampI16 = v => v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
const clampIdx = v => v < 0 ? 0 : (v > 88 ? 88 : v);

/** Stateful mono IMA-ADPCM encoder matching rigmesh-audio ImaAdpcmCodec::encodeMonoBlock(). */
export class ImaAdpcmEncoder {
  constructor() {
    this.predictor = 0;
    this.stepIndex = 0;
  }

  reset() {
    this.predictor = 0;
    this.stepIndex = 0;
  }

  encode(samples) {
    const count = samples.length;
    const out = new Uint8Array(IMA_HEADER_BYTES + ((count + 1) >> 1));
    const pred0 = clampI16(this.predictor);
    out[0] = pred0 & 0xff;
    out[1] = (pred0 >> 8) & 0xff;
    out[2] = clampIdx(this.stepIndex);
    out[3] = 0;
    for (let i = 0; i < count; i++) {
      const nib = this.#encodeSample(samples[i]);
      const byteIdx = IMA_HEADER_BYTES + (i >> 1);
      if ((i & 1) === 0) out[byteIdx] = nib;
      else out[byteIdx] |= (nib << 4);
    }
    return out;
  }

  #encodeSample(sample) {
    let diff = sample - this.predictor;
    let nibble = 0;
    if (diff < 0) {
      nibble = 8;
      diff = -diff;
    }
    const step = IMA_STEP_TABLE[this.stepIndex];
    let vpdiff = step >> 3;
    if (diff >= step) {
      nibble |= 4;
      diff -= step;
      vpdiff += step;
    }
    const halfStep = step >> 1;
    if (diff >= halfStep) {
      nibble |= 2;
      diff -= halfStep;
      vpdiff += halfStep;
    }
    const quarterStep = step >> 2;
    if (diff >= quarterStep) {
      nibble |= 1;
      vpdiff += quarterStep;
    }
    this.predictor = clampI16((nibble & 8) !== 0 ? this.predictor - vpdiff : this.predictor + vpdiff);
    this.stepIndex = clampIdx(this.stepIndex + IMA_INDEX_TABLE[nibble]);
    return nibble;
  }
}

/** Stateless mono IMA-ADPCM decoder matching rigmesh-audio ImaAdpcmCodec::decodeMonoBlock(). */
export function decodeImaAdpcmMono(block, expectedSamples = 0) {
  if (!block || block.length < IMA_HEADER_BYTES) return null;
  const rawPred = block[0] | (block[1] << 8);
  let predictor = rawPred >= 0x8000 ? rawPred - 0x10000 : rawPred;
  let stepIndex = block[2];
  if (stepIndex > 88) return null;
  const payloadBytes = block.length - IMA_HEADER_BYTES;
  const available = payloadBytes * 2;
  const count = expectedSamples > 0 ? Math.min(expectedSamples, available) : available;
  const out = new Int16Array(count);
  for (let i = 0; i < count; i++) {
    const byte = block[IMA_HEADER_BYTES + (i >> 1)];
    const nib = (i & 1) === 0 ? (byte & 0x0f) : ((byte >> 4) & 0x0f);
    const step = IMA_STEP_TABLE[stepIndex];
    let vpdiff = step >> 3;
    if ((nib & 4) !== 0) vpdiff += step;
    if ((nib & 2) !== 0) vpdiff += step >> 1;
    if ((nib & 1) !== 0) vpdiff += step >> 2;
    predictor = clampI16((nib & 8) !== 0 ? predictor - vpdiff : predictor + vpdiff);
    stepIndex = clampIdx(stepIndex + IMA_INDEX_TABLE[nib]);
    out[i] = predictor;
  }
  return out;
}

/** Encodes a float32 [-1, 1] buffer into Int16Array PCM. */
export function floatToInt16(floats) {
  const out = new Int16Array(floats.length);
  for (let i = 0; i < floats.length; i++) {
    const s = Math.max(-1, Math.min(1, floats[i]));
    out[i] = s < 0 ? Math.round(s * 32768) : Math.round(s * 32767);
  }
  return out;
}

/** Linear resampler for Web Audio contexts running at non-48kHz hardware rates. */
export function resampleLinear(input, fromRate, toRate) {
  if (!input.length || fromRate === toRate) return input;
  const outLen = Math.max(1, Math.round(input.length * toRate / fromRate));
  const out = new Float32Array(outLen);
  const ratio = (input.length - 1) / Math.max(1, outLen - 1);
  for (let i = 0; i < outLen; i++) {
    const pos = i * ratio;
    const lo = Math.floor(pos);
    const hi = Math.min(input.length - 1, lo + 1);
    const frac = pos - lo;
    out[i] = input[lo] * (1 - frac) + input[hi] * frac;
  }
  return out;
}

/** Packs [1B channel][32B RMAD v1 header][payload] for WebSocket transmission. */
export function packVoiceFrame({
  channel = 'p',
  codec = CODEC_IMA_ADPCM,
  streamId = 0,
  seq = 0,
  sampleRate = DEFAULT_SAMPLE_RATE,
  frameCount = FRAME_SAMPLES_10MS,
  ptsUs = 0,
  payload,
}) {
  const out = new Uint8Array(1 + RMAD_HEADER_BYTES + payload.length);
  const view = new DataView(out.buffer, out.byteOffset, out.byteLength);
  out[0] = channel.charCodeAt(0);
  out[1] = 0x52; out[2] = 0x4d; out[3] = 0x41; out[4] = 0x44; // 'RMAD'
  out[5] = RMAD_VERSION;
  out[6] = codec & 0xff;
  out[7] = 1; // mono
  out[8] = 0; // flags
  view.setUint32(9, streamId >>> 0, false);
  view.setUint32(13, seq >>> 0, false);
  view.setUint32(17, sampleRate >>> 0, false);
  view.setUint16(21, frameCount & 0xffff, false);
  view.setBigUint64(23, BigInt(Math.max(0, Math.floor(ptsUs))), false);
  view.setUint16(31, payload.length & 0xffff, false);
  out.set(payload, 1 + RMAD_HEADER_BYTES);
  return out;
}

/** Unpacks [1B channel][32B RMAD v1 header][payload] from a binary WebSocket message, or returns null. */
export function unpackVoiceFrame(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  if (u8.length < 1 + RMAD_HEADER_BYTES) return null;
  if (u8[1] !== 0x52 || u8[2] !== 0x4d || u8[3] !== 0x41 || u8[4] !== 0x44) return null;
  if (u8[5] !== RMAD_VERSION) return null;
  const view = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
  const channel = String.fromCharCode(u8[0]);
  if (channel !== 'p' && channel !== 'r' && channel !== 't') return null;
  const codec = u8[6];
  const channels = u8[7];
  if (channels !== 1) return null;
  const streamId = view.getUint32(9, false);
  const seq = view.getUint32(13, false);
  const sampleRate = view.getUint32(17, false);
  const frameCount = view.getUint16(21, false);
  const payloadLen = view.getUint16(31, false);
  if (u8.length !== 1 + RMAD_HEADER_BYTES + payloadLen) return null;
  return {
    channel,
    codec,
    streamId,
    seq,
    sampleRate,
    frameCount,
    payload: u8.subarray(1 + RMAD_HEADER_BYTES),
  };
}

/** Decodes an unpacked RMAD frame's mono payload (IMA-ADPCM or S16LE) to Int16Array. */
export function decodeFramePcm(frame) {
  if (!frame || !frame.payload) return null;
  if (frame.codec === CODEC_IMA_ADPCM) {
    return decodeImaAdpcmMono(frame.payload, frame.frameCount);
  }
  if (frame.codec === CODEC_S16LE) {
    if ((frame.payload.length & 1) !== 0) return null;
    const count = frame.payload.length >> 1;
    const view = new DataView(frame.payload.buffer, frame.payload.byteOffset, frame.payload.byteLength);
    const out = new Int16Array(count);
    for (let i = 0; i < count; i++) out[i] = view.getInt16(i * 2, true);
    return out;
  }
  return null;
}

/**
 * Per-speaker bounded jitter buffer (40ms target delay, 80ms cap) and additive PCM mixer.
 * Prevents simultaneous speakers from concatenating end-to-end or drifting out of sync.
 */
export class SpeakerJitterMixer {
  constructor({
    targetDelaySamples = FRAME_SAMPLES_10MS * 4, // 40ms @ 48 kHz
    maxQueuedSamples = FRAME_SAMPLES_10MS * 8,   // 80ms @ 48 kHz
    maxSpeakers = 64,
  } = {}) {
    this.targetDelaySamples = targetDelaySamples;
    this.maxQueuedSamples = maxQueuedSamples;
    this.maxSpeakers = maxSpeakers;
    this.streams = new Map(); // streamId -> { queue: Float32Array, read: number, write: number, count: number, started: boolean }
  }

  push(streamId, int16Samples) {
    if (!int16Samples || !int16Samples.length) return;
    let s = this.streams.get(streamId);
    if (!s) {
      if (this.streams.size >= this.maxSpeakers) return;
      s = {
        ring: new Float32Array(this.maxQueuedSamples),
        read: 0,
        write: 0,
        count: 0,
        started: false,
      };
      this.streams.set(streamId, s);
    }
    const cap = this.maxQueuedSamples;
    for (let i = 0; i < int16Samples.length; i++) {
      s.ring[s.write] = int16Samples[i] / 32768;
      s.write = (s.write + 1) % cap;
      if (s.count < cap) {
        s.count++;
      } else {
        s.read = (s.read + 1) % cap; // drop oldest sample to bound latency
      }
    }
    if (!s.started && s.count >= this.targetDelaySamples) {
      s.started = true;
    }
  }

  mix(maxSamples = FRAME_SAMPLES_10MS, volumePercent = 100) {
    const out = new Float32Array(maxSamples);
    const scale = Math.max(0, Math.min(200, Number(volumePercent) || 0)) / 100;
    let produced = 0;
    for (const [id, s] of this.streams) {
      if (!s.started) continue;
      if (s.count === 0) {
        this.streams.delete(id);
        continue;
      }
      const n = Math.min(maxSamples, s.count);
      if (n > produced) produced = n;
      const cap = this.maxQueuedSamples;
      for (let i = 0; i < n; i++) {
        out[i] += s.ring[s.read];
        s.read = (s.read + 1) % cap;
        s.count--;
      }
      if (s.count === 0) this.streams.delete(id);
    }
    if (!produced) return new Float32Array(0);
    const trimmed = produced < maxSamples ? out.subarray(0, produced) : out;
    for (let i = 0; i < trimmed.length; i++) {
      const v = trimmed[i] * scale;
      trimmed[i] = v < -1 ? -1 : (v > 1 ? 1 : v);
    }
    return trimmed;
  }

  clear() {
    this.streams.clear();
  }

  get activeSpeakers() {
    return this.streams.size;
  }
}

const VOLUME_STORAGE_KEY = 'civ13-voice-volume';

/** Web Audio + WebSocket client for standalone browser proximity/radio voice. */
export class BrowserVoiceClient {
  #ws = null;
  #ctx = null;
  #micStream = null;
  #captureNode = null;
  #playbackNode = null;
  #gainNode = null;
  #encoder = new ImaAdpcmEncoder();
  #mixer = new SpeakerJitterMixer();
  #captureBuf = [];
  #seq = 0;
  #streamId = 0;
  #codecId = CODEC_IMA_ADPCM;
  #sampleRate = DEFAULT_SAMPLE_RATE;
  #connected = false;
  #state = 'idle';
  #message = '';
  #muted = false;
  #deafened = false;
  #volume = 100;
  #activeChannel = null;
  #mixTimer = null;
  #connectGen = 0;
  #onChange = null;
  #visibilityHandler = null;
  #pagehideHandler = null;

  constructor({ onChange = null } = {}) {
    this.#onChange = onChange;
    try {
      const saved = localStorage.getItem(VOLUME_STORAGE_KEY);
      if (saved !== null) this.#volume = Math.max(0, Math.min(200, Number(saved) || 0));
    } catch { /* storage unavailable */ }
  }

  get state() { return this.#state; }
  get message() { return this.#message; }
  get connected() { return this.#connected; }
  get muted() { return this.#muted; }
  get deafened() { return this.#deafened; }
  get volume() { return this.#volume; }
  get activeChannel() { return this.#activeChannel; }

  #emit() {
    this.#onChange?.({
      state: this.#state,
      message: this.#message,
      connected: this.#connected,
      muted: this.#muted,
      deafened: this.#deafened,
      volume: this.#volume,
      channel: this.#activeChannel,
    });
  }

  #setState(state, message = '') {
    this.#state = state;
    this.#message = message;
    this.#emit();
  }

  setVolume(percent) {
    this.#volume = Math.max(0, Math.min(200, Number(percent) || 0));
    try { localStorage.setItem(VOLUME_STORAGE_KEY, String(this.#volume)); } catch { /* ignore */ }
    if (this.#gainNode) this.#gainNode.gain.value = this.#deafened ? 0 : (this.#volume / 100);
    this.#emit();
  }

  setMuted(on) {
    this.#muted = Boolean(on);
    if (this.#muted) this.setPtt(null);
    this.#sendControl({ type: 'mute', muted: this.#muted });
    this.#emit();
  }

  setDeafened(on) {
    this.#deafened = Boolean(on);
    if (this.#deafened) {
      this.setPtt(null);
      this.#mixer.clear();
      this.#playbackNode?.port?.postMessage?.({ type: 'clear' });
    }
    if (this.#gainNode) this.#gainNode.gain.value = this.#deafened ? 0 : (this.#volume / 100);
    this.#sendControl({ type: 'deafen', deafened: this.#deafened });
    this.#emit();
  }

  setPtt(channel) {
    const next = !this.#connected || this.#muted || this.#deafened ? null
      : (channel === 'p' || channel === 'r' || channel === 't' ? channel : null);
    if (this.#activeChannel === next) return;
    this.#activeChannel = next;
    if (next) this.#encoder.reset();
    this.#captureBuf = [];
    this.#sendControl({ type: 'ptt', channel: next });
    this.#emit();
  }

  #sendControl(obj) {
    if (this.#ws && this.#ws.readyState === WebSocket.OPEN) {
      this.#ws.send(JSON.stringify(obj));
    }
  }

  async connect({ view, wsPath = '/api/voice', age = 1 } = {}) {
    if (this.#ws) this.disconnect();
    if (!view || age !== 1) {
      this.#setState('error', 'Voice requires an active play session and age confirmation.');
      return false;
    }
    if (!navigator.mediaDevices?.getUserMedia) {
      this.#setState('error', 'This browser does not support microphone capture.');
      return false;
    }
    const Context = window.AudioContext ?? window.webkitAudioContext;
    if (!Context) {
      this.#setState('error', 'This browser does not support Web Audio.');
      return false;
    }

    const gen = ++this.#connectGen;
    this.#setState('connecting', 'Requesting microphone...');
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 },
      });
    } catch {
      if (gen === this.#connectGen) this.#setState('error', 'Microphone permission was denied.');
      return false;
    }
    if (gen !== this.#connectGen) {
      for (const track of stream.getTracks()) track.stop();
      return false;
    }
    this.#micStream = stream;

    let ctx;
    try {
      ctx = new Context({ sampleRate: DEFAULT_SAMPLE_RATE });
    } catch {
      ctx = new Context();
    }
    this.#ctx = ctx;
    if (ctx.state === 'suspended') {
      await ctx.resume().catch(() => {});
      if (gen !== this.#connectGen) return false;
    }

    const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    const wsUrl = `${proto}//${location.host}${wsPath}?view=${encodeURIComponent(view)}`;
    this.#setState('connecting', 'Connecting to voice...');
    const ws = new WebSocket(wsUrl);
    ws.binaryType = 'arraybuffer';
    this.#ws = ws;

    this.#visibilityHandler = () => {
      if (document.hidden) this.setPtt(null);
    };
    this.#pagehideHandler = () => this.disconnect();
    document.addEventListener('visibilitychange', this.#visibilityHandler);
    addEventListener('pagehide', this.#pagehideHandler);

    ws.onopen = () => {
      if (this.#ws !== ws || gen !== this.#connectGen) return;
      this.#sendControl({ type: 'start', view, age: 1 });
    };
    ws.onmessage = event => {
      if (this.#ws !== ws || gen !== this.#connectGen) return;
      if (typeof event.data === 'string') {
        let msg;
        try { msg = JSON.parse(event.data); } catch { return; }
        if (msg.type === 'ready') {
          this.#streamId = msg.stream_id >>> 0;
          this.#codecId = msg.codec_id === CODEC_S16LE ? CODEC_S16LE : CODEC_IMA_ADPCM;
          this.#sampleRate = Number(msg.sample_rate) || DEFAULT_SAMPLE_RATE;
          this.#connected = true;
          this.#startAudioGraph(gen).catch(() => {
            if (gen !== this.#connectGen) return;
            this.#setState('error', 'Could not initialize audio processing.');
            this.disconnect();
          });
          this.#emit();
        } else if (msg.type === 'status') {
          this.#setState(msg.state || 'idle', msg.message || '');
        }
        return;
      }
      if (this.#deafened || !this.#connected) return;
      const frame = unpackVoiceFrame(new Uint8Array(event.data));
      if (!frame) return;
      const pcm = decodeFramePcm(frame);
      if (!pcm || !pcm.length) return;
      this.#mixer.push(frame.streamId, pcm);
    };
    ws.onclose = () => {
      if (this.#ws === ws) this.#cleanup(false);
    };
    ws.onerror = () => {
      if (this.#ws === ws) this.#setState('error', 'Voice connection failed.');
    };
    return true;
  }

  async #startAudioGraph(gen) {
    if (gen !== this.#connectGen || !this.#ctx || !this.#micStream) return;
    const ctx = this.#ctx;
    const gainNode = ctx.createGain();
    gainNode.gain.value = this.#deafened ? 0 : (this.#volume / 100);
    gainNode.connect(ctx.destination);
    this.#gainNode = gainNode;

    const source = ctx.createMediaStreamSource(this.#micStream);
    const onCapture = floats => this.#handleCapturedSamples(floats);

    let usedWorklet = false;
    if (ctx.audioWorklet && typeof AudioWorkletNode === 'function') {
      try {
        await ctx.audioWorklet.addModule('/voice-worklet.js');
        if (gen !== this.#connectGen || this.#ctx !== ctx) return;
        const cap = new AudioWorkletNode(ctx, 'civ13-voice-capture');
        cap.port.onmessage = event => {
          if (event.data instanceof Float32Array) onCapture(event.data);
        };
        source.connect(cap);
        this.#captureNode = cap;

        const play = new AudioWorkletNode(ctx, 'civ13-voice-playback', { numberOfInputs: 0, outputChannelCount: [1] });
        play.connect(gainNode);
        this.#playbackNode = play;
        usedWorklet = true;
      } catch {
        if (gen !== this.#connectGen || this.#ctx !== ctx) return;
        usedWorklet = false;
      }
    }

    if (gen !== this.#connectGen || this.#ctx !== ctx) return;
    if (!usedWorklet && typeof ctx.createScriptProcessor === 'function') {
      const cap = ctx.createScriptProcessor(512, 1, 1);
      const silent = ctx.createGain();
      silent.gain.value = 0;
      cap.onaudioprocess = event => {
        onCapture(event.inputBuffer.getChannelData(0));
      };
      source.connect(cap);
      cap.connect(silent);
      silent.connect(ctx.destination);
      this.#captureNode = cap;

      const play = ctx.createScriptProcessor(512, 0, 1);
      play.onaudioprocess = event => {
        const out = event.outputBuffer.getChannelData(0);
        out.fill(0);
        if (this.#deafened || this.#ctx !== ctx) return;
        const need = ctx.sampleRate === this.#sampleRate ? out.length : Math.max(1, Math.round(out.length * this.#sampleRate / ctx.sampleRate));
        const mixed = this.#mixer.mix(need, 100);
        if (!mixed.length) return;
        const finalPcm = ctx.sampleRate === this.#sampleRate ? mixed : resampleLinear(mixed, this.#sampleRate, ctx.sampleRate);
        out.set(finalPcm.subarray(0, out.length));
      };
      play.connect(gainNode);
      this.#playbackNode = play;
    }

    if (usedWorklet && gen === this.#connectGen) {
      this.#mixTimer = setInterval(() => {
        if (gen !== this.#connectGen || !this.#connected || this.#deafened || !this.#playbackNode || this.#ctx !== ctx) return;
        const mixed = this.#mixer.mix(FRAME_SAMPLES_10MS, 100);
        if (!mixed.length) return;
        const out = ctx.sampleRate === this.#sampleRate ? mixed : resampleLinear(mixed, this.#sampleRate, ctx.sampleRate);
        const copy = new Float32Array(out.length);
        copy.set(out);
        this.#playbackNode.port.postMessage(copy, [copy.buffer]);
      }, 10);
    }
  }

  #handleCapturedSamples(rawFloats) {
    if (!this.#connected || !this.#activeChannel || this.#muted || this.#deafened) return;
    if (!this.#ws || this.#ws.readyState !== WebSocket.OPEN) return;
    const pcmF32 = this.#ctx && this.#ctx.sampleRate !== this.#sampleRate
      ? resampleLinear(rawFloats, this.#ctx.sampleRate, this.#sampleRate)
      : rawFloats;
    for (let i = 0; i < pcmF32.length; i++) this.#captureBuf.push(pcmF32[i]);
    while (this.#captureBuf.length >= FRAME_SAMPLES_10MS) {
      const slice = this.#captureBuf.splice(0, FRAME_SAMPLES_10MS);
      const s16 = floatToInt16(slice);
      let payload;
      if (this.#codecId === CODEC_IMA_ADPCM) {
        payload = this.#encoder.encode(s16);
      } else {
        payload = new Uint8Array(s16.buffer.slice(s16.byteOffset, s16.byteOffset + s16.byteLength));
      }
      const packet = packVoiceFrame({
        channel: this.#activeChannel,
        codec: this.#codecId,
        streamId: this.#streamId,
        seq: this.#seq++,
        sampleRate: this.#sampleRate,
        frameCount: FRAME_SAMPLES_10MS,
        ptsUs: this.#seq * 10000,
        payload,
      });
      this.#ws.send(packet);
    }
  }

  disconnect() {
    this.#sendControl({ type: 'stop' });
    this.#cleanup(true);
  }

  #cleanup(resetState) {
    this.#connectGen++;
    if (this.#visibilityHandler) {
      document.removeEventListener('visibilitychange', this.#visibilityHandler);
      this.#visibilityHandler = null;
    }
    if (this.#pagehideHandler) {
      removeEventListener('pagehide', this.#pagehideHandler);
      this.#pagehideHandler = null;
    }
    if (this.#mixTimer) {
      clearInterval(this.#mixTimer);
      this.#mixTimer = null;
    }
    this.#activeChannel = null;
    this.#connected = false;
    this.#captureBuf = [];
    this.#encoder.reset();
    this.#mixer.clear();
    if (this.#captureNode) {
      try { this.#captureNode.port?.postMessage?.({ type: 'stop' }); } catch { /* ignore */ }
      try { this.#captureNode.disconnect(); } catch { /* ignore */ }
      this.#captureNode = null;
    }
    if (this.#playbackNode) {
      try { this.#playbackNode.port?.postMessage?.({ type: 'stop' }); } catch { /* ignore */ }
      try { this.#playbackNode.disconnect(); } catch { /* ignore */ }
      this.#playbackNode = null;
    }
    if (this.#gainNode) {
      try { this.#gainNode.disconnect(); } catch { /* ignore */ }
      this.#gainNode = null;
    }
    if (this.#micStream) {
      for (const track of this.#micStream.getTracks()) track.stop();
      this.#micStream = null;
    }
    if (this.#ctx) {
      this.#ctx.close().catch(() => {});
      this.#ctx = null;
    }
    if (this.#ws) {
      const ws = this.#ws;
      this.#ws = null;
      try { ws.close(); } catch { /* ignore */ }
    }
    if (resetState || this.#state !== 'error') {
      this.#state = 'idle';
      this.#message = '';
    }
    this.#emit();
  }
}
