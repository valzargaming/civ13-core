// Plays the game's sounds: one after another as the frames name them, and the ones that go on and on
// (rain, the hum of a place) for as long as the frames list them.
const KEPT_BYTES = 48 * 1024 * 1024, AT_ONCE = 24, FADE_S = 0.6, VOLUME = 'civ13-volume', MUSIC_VOLUME = 'civ13-music-volume';

/** How loud a sound is and from which side it comes, `right` and `up` tiles away. It is full up to `near` tiles, then fades with distance. */
export function heard(volume, right, up, near) {
  if (!near) return { gain: volume / 100, pan: 0 };
  const far = Math.hypot(right, up, 1);
  // Twice as loud as in the game, whose sounds a browser plays too quietly beside other pages.
  return { gain: volume / 100 * Math.min(1, 2 * near / far), pan: Math.max(-0.9, Math.min(0.9, right / (far + 2))) };
}

const RADIO_MUSIC_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.mp3$/;

/** Validates a radio_music lease ({file, url}) and returns a safe same-origin /radio-music/<file>.mp3 path or null. */
export function radioMusicUrl(lease) {
  let raw = '';
  if (typeof lease === 'string') raw = lease;
  else if (lease && typeof lease === 'object') raw = typeof lease.file === 'string' && lease.file ? lease.file : (typeof lease.url === 'string' ? lease.url : '');
  if (!raw) return null;
  const trimmed = raw.trim().replaceAll('\\', '/');
  let name = '';
  const localMatch = /^\/radio-music\/([^/?#]+)$/.exec(trimmed);
  const remoteMatch = /^https?:\/\/[^/?#]+\/civ13-radio\/([^/?#]+)$/i.exec(trimmed);
  if (localMatch) name = localMatch[1];
  else if (remoteMatch) name = remoteMatch[1];
  else if (!trimmed.includes('/') && !trimmed.includes('?') && !trimmed.includes('#')) name = trimmed;
  if (!name || name.includes('..') || !RADIO_MUSIC_NAME.test(name)) return null;
  return `/radio-music/${name}`;
}

export class Sounds {
  #context = null; #out = null; #musicOut = null; #files = new Map(); #bytes = 0; #playing = 0; #loops = new Map(); #radio = null; #volume; #musicVolume; #unlocked = false;

  constructor() {
    let kept = null, keptMusic = null;
    try { kept = localStorage.getItem(VOLUME); keptMusic = localStorage.getItem(MUSIC_VOLUME); } catch { /* storage is off */ }
    this.#volume = kept === null ? 70 : Math.max(0, Math.min(100, Number(kept) || 0));
    this.#musicVolume = keptMusic === null ? 100 : Math.max(0, Math.min(100, Number(keptMusic) || 0));
    // Mobile Chrome/Safari/WebViews require a trusted activation gesture (click/touchend/pointerup/keydown).
    for (const type of ['pointerdown', 'pointerup', 'touchend', 'click', 'keydown']) addEventListener(type, () => this.wake(), { capture: true });
    document.addEventListener('visibilitychange', () => { if (document.hidden) this.#context?.suspend(); else this.wake(); });
  }

  get volume() { return this.#volume; }
  set volume(percent) {
    this.#volume = Math.max(0, Math.min(100, Number(percent) || 0));
    try { localStorage.setItem(VOLUME, this.#volume); } catch { /* only for this visit then */ }
    if (this.#volume > 0) this.wake();
    if (this.#out) this.#out.gain.value = this.#volume / 100;
  }

  get musicVolume() { return this.#musicVolume; }
  set musicVolume(percent) {
    this.#musicVolume = Math.max(0, Math.min(100, Number(percent) || 0));
    try { localStorage.setItem(MUSIC_VOLUME, this.#musicVolume); } catch { /* only for this visit then */ }
    if (this.#musicVolume > 0) this.wake();
    if (this.#musicOut) this.#musicOut.gain.setTargetAtTime(this.#musicVolume / 100, this.#context.currentTime, FADE_S / 2);
  }

  wake() {
    if (!this.#context) {
      const Context = window.AudioContext ?? window.webkitAudioContext;
      if (!Context) return;
      this.#context = new Context();
      this.#out = this.#context.createGain();
      this.#out.gain.value = this.#volume / 100;
      this.#musicOut = this.#context.createGain();
      this.#musicOut.gain.value = this.#musicVolume / 100;
      this.#musicOut.connect(this.#out);
      this.#out.connect(this.#context.createDynamicsCompressor()).connect(this.#context.destination); // a battle stays bearable
    }
    if (this.#context.state !== 'running') this.#context.resume().catch(() => {});
    if (!this.#unlocked && this.#context.createBuffer) {
      try {
        const silent = this.#context.createBuffer(1, 1, this.#context.sampleRate || 22050);
        const src = this.#context.createBufferSource();
        src.buffer = silent;
        src.connect(this.#context.destination);
        src.start(0);
        this.#unlocked = true;
      } catch { /* retry on next gesture */ }
    }
  }

  #ready() { return this.#context?.state === 'running' && this.#volume > 0; }

  /** A decoded file, or null when it can't be had. The ones used longest ago are dropped. */
  #file(land, file) {
    const url = `/sound/${land}/${file.replaceAll('\\', '/').replace(/^sound\//i, '').split('/').map(encodeURIComponent).join('/')}`;
    let held = this.#files.get(url);
    if (held) this.#files.delete(url);
    else {
      held = { size: 0 };
      held.buffer = fetch(url).then(r => r.ok ? r.arrayBuffer() : Promise.reject(new Error(url))).then(bytes => this.#context.decodeAudioData(bytes)).then(buffer => {
        held.size = buffer.length * buffer.numberOfChannels * 4;
        this.#bytes += held.size;
        for (const [old, { size }] of this.#files) { if (this.#bytes <= KEPT_BYTES || old === url) break; this.#files.delete(old); this.#bytes -= size; }
        return buffer;
      }).catch(() => {
        if (this.#files.get(url) === held) this.#files.delete(url);
        return null;
      });
    }
    this.#files.set(url, held);
    return held.buffer;
  }

  /** Plays one sound of a frame: [file, volume, right, up, near, pitch]. */
  async play(land, [file, volume, right, up, near, pitch]) {
    if (this.#volume <= 0 || this.#playing >= AT_ONCE) return;
    if (this.#context && this.#context.state === 'suspended') {
      await this.#context.resume().catch(() => {});
    }
    if (!this.#ready()) return;
    const { gain, pan } = heard(volume, right, up, near), asked = performance.now();
    if (gain < 0.01) return;
    this.#playing++;
    const buffer = await this.#file(land, file);
    if (!buffer || performance.now() - asked > 1500 || !this.#ready()) { this.#playing--; return; } // too late to mean anything
    const source = this.#context.createBufferSource(), level = this.#context.createGain();
    source.buffer = buffer;
    source.playbackRate.value = Math.max(0.25, Math.min(4, pitch || 1));
    level.gain.value = gain;
    source.connect(level);
    if (this.#context.createStereoPanner) { const side = this.#context.createStereoPanner(); side.pan.value = pan; level.connect(side).connect(this.#out); } else level.connect(this.#out);
    source.onended = () => { this.#playing--; };
    source.start();
  }

  /** Keeps what goes on and on as the last frame has it: {channel: [file, volume, repeat?, offset?, isMusic?]}. */
  loops(land, wanted) {
    if (this.#volume > 0 && this.#context?.state === 'suspended') this.#context.resume().catch(() => {});
    if (!this.#ready()) { if (this.#volume === 0) this.#end(() => true); return; }
    this.#end((channel, { file, repeat, isMusic }) => {
      const entry = wanted[channel];
      if (!entry || entry[0] !== file) return true;
      const wantRepeat = entry[2] === undefined ? true : Boolean(entry[2]);
      const wantMusic = channel === '1' || Boolean(entry[4]);
      return wantRepeat !== repeat || wantMusic !== isMusic;
    });
    for (const [channel, entry] of Object.entries(wanted)) {
      const [file, volume, rawRepeat, rawOffset, rawMusic] = entry;
      const repeat = rawRepeat === undefined ? true : Boolean(rawRepeat);
      const offset = Number(rawOffset) > 0 ? Number(rawOffset) : 0;
      const isMusic = channel === '1' || Boolean(rawMusic);
      const now = this.#loops.get(channel);
      if (now) {
        if (now.volume !== volume) {
          now.volume = volume;
          now.level.gain.setTargetAtTime(volume / 100, this.#context.currentTime, FADE_S);
        }
        continue;
      }
      const loop = { file, volume, repeat, isMusic, level: this.#context.createGain(), source: null, finished: false };
      loop.level.gain.value = 0;
      loop.level.connect(isMusic && this.#musicOut ? this.#musicOut : this.#out);
      this.#loops.set(channel, loop);
      this.#file(land, file).then(buffer => {
        if (!buffer || this.#loops.get(channel) !== loop) return;
        if (!repeat && offset >= buffer.duration) { loop.finished = true; return; }
        const startAt = offset > 0 ? Math.min(offset, Math.max(0, buffer.duration - 0.05)) : 0;
        loop.source = this.#context.createBufferSource();
        Object.assign(loop.source, { buffer, loop: repeat });
        loop.source.onended = () => { if (!repeat) loop.finished = true; };
        loop.source.connect(loop.level);
        loop.source.start(0, startAt);
        loop.level.gain.setTargetAtTime(loop.volume / 100, this.#context.currentTime, FADE_S);
      });
    }
  }

  #end(which) {
    for (const [channel, loop] of this.#loops) {
      if (!which(channel, loop)) continue;
      this.#loops.delete(channel);
      loop.level.gain.setTargetAtTime(0, this.#context.currentTime, FADE_S / 2);
      if (!loop.finished) {
        try { loop.source?.stop(this.#context.currentTime + FADE_S * 2); } catch { /* already ended */ }
      }
    }
  }

  /** Routes an active body.play.radio_music stream via /radio-music/ into #musicOut. */
  radioMusic(lease) {
    const url = lease ? radioMusicUrl(lease) : null;
    if (!url || this.#volume <= 0 || this.#musicVolume <= 0) {
      this.#stopRadio();
      return null;
    }
    const trackVol = lease && typeof lease === 'object' && Number.isFinite(Number(lease.volume))
      ? Math.max(0, Math.min(100, Number(lease.volume)))
      : 100;
    const offset = lease && typeof lease === 'object' && Number.isFinite(Number(lease.offset)) && Number(lease.offset) > 0
      ? Number(lease.offset)
      : 0;
    if (this.#radio && this.#radio.url === url) {
      this.#radio.volume = trackVol;
      if (this.#radio.gain && this.#context) this.#radio.gain.gain.setTargetAtTime(trackVol / 100, this.#context.currentTime, FADE_S / 2);
      else if (this.#radio.audio) this.#radio.audio.volume = (this.#volume / 100) * (this.#musicVolume / 100) * (trackVol / 100);
      return url;
    }
    this.#stopRadio();
    if (typeof Audio !== 'function') return null;
    const audio = new Audio(url);
    audio.crossOrigin = 'anonymous';
    audio.preload = 'auto';
    audio.loop = true;
    const applyOffset = () => {
      if (offset > 0 && Number.isFinite(audio.duration) && audio.duration > 0) {
        try { audio.currentTime = offset % audio.duration; } catch { /* ignore seek refusal */ }
      }
    };
    audio.addEventListener?.('loadedmetadata', applyOffset, { once: true });
    let node = null, gain = null;
    if (this.#context && this.#musicOut && typeof this.#context.createMediaElementSource === 'function') {
      try {
        node = this.#context.createMediaElementSource(audio);
        gain = this.#context.createGain();
        gain.gain.value = trackVol / 100;
        node.connect(gain).connect(this.#musicOut);
      } catch {
        node = null;
        gain = null;
      }
    }
    if (!gain) audio.volume = (this.#volume / 100) * (this.#musicVolume / 100) * (trackVol / 100);
    this.#radio = { url, audio, node, gain, volume: trackVol };
    audio.play?.().catch?.(() => {});
    return url;
  }

  #stopRadio() {
    if (!this.#radio) return;
    const { audio, node, gain } = this.#radio;
    this.#radio = null;
    try { audio.pause?.(); } catch { /* ignore */ }
    try { audio.removeAttribute?.('src'); audio.load?.(); } catch { /* ignore */ }
    try { node?.disconnect?.(); } catch { /* ignore */ }
    try { gain?.disconnect?.(); } catch { /* ignore */ }
  }

  /** Nothing goes on any more: the character isn't played. */
  quiet() { this.#end(() => true); this.#stopRadio(); }

  /** For the tests: what is playing now. */
  get state() { return { context: this.#context?.state ?? null, playing: this.#playing, loops: [...this.#loops.values()].map(l => [l.file, l.volume, Boolean(l.source)]), radio: this.#radio?.url ?? null, files: this.#files.size, musicVolume: this.#musicVolume }; }
}
