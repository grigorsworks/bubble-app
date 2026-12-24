// Runs beside the page, on the sound thread: microphone in, 16 kHz whole numbers out, 20 ms at a time.
const WANTED = 16000;
const PIECE = 320;

/** Changes the sample rate as the sound streams by. Tones too high for the new rate are taken out first. */
class Resampler {
  constructor(from, to = WANTED) {
    const divide = (a, b) => (b ? divide(b, a % b) : a);
    const shared = divide(from, to);
    this.up = to / shared;     // How many places between two samples there are.
    this.down = from / shared; // How many of those places each new sample moves on.
    this.same = from === to;
    this.cut = Math.min(1, to / from) * 0.92;
    this.half = Math.ceil(16 / this.cut);
    this.tables = new Array(this.up);
    this.old = new Float32Array(this.half); // Silence before the first sample.
    this.at = this.half;
    this.phase = 0;
  }

  table(phase) {
    if (this.tables[phase]) return this.tables[phase];
    const { half, cut } = this;
    const out = new Float32Array(half * 2);
    let sum = 0;
    for (let i = 0; i < out.length; i++) {
      const x = i - half + 1 - phase / this.up;
      const wave = x === 0 ? cut : Math.sin(Math.PI * x * cut) / (Math.PI * x);
      const edge = Math.abs(x) >= half ? 0 : 0.42 + 0.5 * Math.cos(Math.PI * x / half) + 0.08 * Math.cos(2 * Math.PI * x / half);
      out[i] = wave * edge;
      sum += out[i];
    }
    for (let i = 0; i < out.length; i++) out[i] /= sum;
    this.tables[phase] = out;
    return out;
  }

  push(input) {
    if (this.same) return Float32Array.from(input);
    const { half } = this;
    const all = new Float32Array(this.old.length + input.length);
    all.set(this.old);
    all.set(input, this.old.length);
    const out = [];
    while (this.at + half < all.length) {
      const table = this.table(this.phase);
      const start = this.at - half + 1;
      let sum = 0;
      for (let i = 0; i < table.length; i++) sum += all[start + i] * table[i];
      out.push(sum);
      this.phase += this.down;
      this.at += Math.floor(this.phase / this.up);
      this.phase %= this.up;
    }
    const keep = Math.max(0, Math.min(all.length, this.at - half + 1));
    this.old = all.slice(keep);
    this.at -= keep;
    return Float32Array.from(out);
  }
}

/** -1…1 to whole numbers, without wrapping round when it is too loud. */
const whole = (x) => Math.round(Math.max(-1, Math.min(1, x || 0)) * 32767);

if (typeof registerProcessor === 'function') {
  registerProcessor('bubble-mic', class extends AudioWorkletProcessor {
    constructor() {
      super();
      this.resampler = new Resampler(sampleRate);
      this.piece = new Int16Array(PIECE);
      this.filled = 0;
    }

    process(inputs) {
      const sound = inputs[0] && inputs[0][0];
      if (!sound) return true;
      for (const x of this.resampler.push(sound)) {
        this.piece[this.filled++] = whole(x);
        if (this.filled < PIECE) continue;
        this.port.postMessage(this.piece, [this.piece.buffer]);
        this.piece = new Int16Array(PIECE);
        this.filled = 0;
      }
      return true;
    }
  });
}
if (typeof module === 'object' && module.exports) module.exports = { Resampler, whole };
