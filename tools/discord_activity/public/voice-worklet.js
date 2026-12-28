// CSP-safe AudioWorklet processor for standalone browser proximity/radio voice.
// Captures mono 48 kHz frames for encoding and plays mixed mono PCM from the main thread.

class Civ13VoiceCaptureProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.active = true;
    this.port.onmessage = event => {
      if (event.data && event.data.type === 'stop') this.active = false;
    };
  }

  process(inputs) {
    if (!this.active) return false;
    const ch = inputs[0] && inputs[0][0];
    if (ch && ch.length) {
      const copy = new Float32Array(ch.length);
      copy.set(ch);
      this.port.postMessage(copy, [copy.buffer]);
    }
    return true;
  }
}

class Civ13VoicePlaybackProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.active = true;
    this.ring = new Float32Array(9600); // 200ms @ 48 kHz hard cap
    this.readIdx = 0;
    this.writeIdx = 0;
    this.queued = 0;
    this.port.onmessage = event => {
      const data = event.data;
      if (!data) return;
      if (data.type === 'stop') { this.active = false; return; }
      if (data.type === 'clear') { this.readIdx = this.writeIdx = this.queued = 0; return; }
      if (data instanceof Float32Array) {
        const cap = this.ring.length;
        for (let i = 0; i < data.length; i++) {
          this.ring[this.writeIdx] = data[i];
          this.writeIdx = (this.writeIdx + 1) % cap;
          if (this.queued < cap) this.queued++;
          else this.readIdx = (this.readIdx + 1) % cap;
        }
      }
    };
  }

  process(_inputs, outputs) {
    if (!this.active) return false;
    const out = outputs[0] && outputs[0][0];
    if (!out) return true;
    const cap = this.ring.length;
    for (let i = 0; i < out.length; i++) {
      if (this.queued > 0) {
        out[i] = this.ring[this.readIdx];
        this.readIdx = (this.readIdx + 1) % cap;
        this.queued--;
      } else {
        out[i] = 0;
      }
    }
    return true;
  }
}

registerProcessor('civ13-voice-capture', Civ13VoiceCaptureProcessor);
registerProcessor('civ13-voice-playback', Civ13VoicePlaybackProcessor);
