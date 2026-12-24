// Speech to text on this computer: Whisper large v3 turbo, run by whisper.cpp's own small server.
// Sound stays in memory and only ever goes to 127.0.0.1. Nothing here downloads by itself.
const { EventEmitter } = require('events');
const { spawn } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');

// Size and SHA-256 are from the model's own page (its Git LFS entry), read on 23 December 2026.
const MODEL = {
  file: 'ggml-large-v3-turbo.bin',
  url: 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin',
  size: 1624555275,
  sha256: '1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69',
};
const SIZE = '1.6 GB';
const RATE = 16000;
const LONGEST = RATE * 120;
const NOT_ALLOWED = ['EACCES', 'EPERM', 'EROFS'];

const wait = (ms) => new Promise((done) => setTimeout(done, ms));
/** An error whose words may be shown to the person. */
const plain = (message) => Object.assign(new Error(message), { plain: true });

// MARK: Sound

/** The sound as a WAV file in memory. Very short sound gets silence behind it, or Whisper skips it. */
function wav(pcm) {
  const length = Math.max(pcm.length, RATE + RATE / 10);
  const out = Buffer.alloc(44 + length * 2);
  out.write('RIFF', 0); out.writeUInt32LE(36 + length * 2, 4); out.write('WAVEfmt ', 8);
  out.writeUInt32LE(16, 16); out.writeUInt16LE(1, 20); out.writeUInt16LE(1, 22);
  out.writeUInt32LE(RATE, 24); out.writeUInt32LE(RATE * 2, 28); out.writeUInt16LE(2, 32); out.writeUInt16LE(16, 34);
  out.write('data', 36); out.writeUInt32LE(length * 2, 40);
  for (let i = 0; i < pcm.length; i++) out.writeInt16LE(pcm[i], 44 + i * 2);
  return out;
}

/** True when there is hardly any sound in it, or only a click: less than a tenth of a second above a whisper. */
function nearSilent(pcm) {
  const step = RATE / 50;
  let loud = 0;
  for (let at = 0; at < pcm.length; at += step) {
    const end = Math.min(pcm.length, at + step);
    let sum = 0;
    for (let i = at; i < end; i++) sum += pcm[i] * pcm[i];
    if (Math.sqrt(sum / (end - at)) / 32768 >= 0.01 && ++loud >= 5) return false;
  }
  return true;
}

// What Whisper makes up when it hears nothing.
const JUNK = new Set(['you', 'thank you', 'thank you very much', 'thank you so much', 'thanks', 'thanks for watching', 'thank you for watching',
  'thank you for watching this video', 'please subscribe', 'subscribe', 'bye', 'bye bye', 'okay', 'so', 'the end', 'see you next time',
  'see you in the next video', 'subtitles by the amara org community', 'untertitel der amara org community', 'untertitelung des zdf 2020',
  'vielen dank', 'vielen dank fürs zuschauen', 'sous titres réalisés par la communauté d amara org', 'gracias']);

function isJunk(text) {
  const bare = text.trim();
  if (/^(?:\[[^\]]*\]|\([^)]*\)|\*[^*]*\*|[♪♫.\s-])+$/u.test(bare)) return true;
  return JUNK.has(bare.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim());
}

/** The text on one line. Whisper's known inventions go, but only when there was nothing to hear. */
function tidy(text, pcm) {
  const line = String(text || '').replace(/\s+/g, ' ').trim();
  return line && isJunk(line) && nearSilent(pcm) ? '' : line;
}

// MARK: Language

const LANGUAGES = new Set(('en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml cy sk te fa lv bn '
  + 'sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw '
  + 'ln ha ba jw su yue').split(' '));

/** Like on the Mac: the computer's own language, unless another was chosen. */
function languageCode(wanted) {
  if (wanted === 'auto') return 'auto';
  const locale = wanted || Intl.DateTimeFormat().resolvedOptions().locale || 'en';
  const code = String(locale).toLowerCase().split(/[-_]/)[0];
  const known = { nb: 'no', iw: 'he', fil: 'tl', jv: 'jw' }[code] || code;
  return LANGUAGES.has(known) ? known : 'auto';
}

// MARK: Small helpers

function freePort() {
  return new Promise((done, fail) => {
    const probe = net.createServer();
    probe.once('error', fail);
    probe.listen(0, '127.0.0.1', () => { const { port } = probe.address(); probe.close(() => done(port)); });
  });
}

/** One question to the engine. Always 127.0.0.1, never through a proxy. */
function ask(port, method, where, { body, type, timeout, signal }) {
  return new Promise((done, fail) => {
    const headers = body ? { 'Content-Type': type, 'Content-Length': body.length } : {};
    const request = http.request({ host: '127.0.0.1', port, method, path: where, headers, agent: false, signal }, (response) => {
      const parts = [];
      response.on('data', (part) => parts.push(part));
      response.on('error', fail);
      response.on('end', () => done({ status: response.statusCode, text: Buffer.concat(parts).toString('utf8') }));
    });
    request.setTimeout(timeout, () => request.destroy(new Error('timeout')));
    request.on('error', fail);
    request.end(body);
  });
}

function form(fields, sound) {
  const edge = `bubble-${crypto.randomBytes(12).toString('hex')}`;
  const parts = Object.entries(fields).map(([name, value]) =>
    Buffer.from(`--${edge}\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`));
  parts.push(Buffer.from(`--${edge}\r\nContent-Disposition: form-data; name="file"; filename="speech.wav"\r\nContent-Type: audio/wav\r\n\r\n`),
    sound, Buffer.from(`\r\n--${edge}--\r\n`));
  return { body: Buffer.concat(parts), type: `multipart/form-data; boundary=${edge}` };
}

async function sha256(file, signal) {
  const hash = crypto.createHash('sha256');
  for await (const part of fs.createReadStream(file, { highWaterMark: 1 << 20, signal })) hash.update(part);
  return hash.digest('hex');
}

const sizeOf = (file) => { try { const s = fs.statSync(file); return s.isFile() ? s.size : -1; } catch { return -1; } };

// MARK: Voice

class Voice extends EventEmitter {
  /** `folder`: where the model is kept. `helpers`: where the engine is. The rest is for tests. */
  constructor({ folder, helpers, language, model, program, idle = 10 * 60_000, patience = 120_000, stall = 60_000, retry = 1500 }) {
    super();
    this.folder = folder;
    this.model = { ...MODEL, ...model };
    const name = process.platform === 'win32' ? 'whisper-server.exe' : 'whisper-server';
    this.program = program || { file: path.join(helpers, 'whisper', name), args: [] };
    this.language = languageCode(language);
    Object.assign(this, { idle, patience, stall, retry });
    this.modelFile = path.join(folder, this.model.file);
    this.partFile = `${this.modelFile}.part`;
    this.problem = '';
    this.progress = Math.max(0, Math.min(1, sizeOf(this.partFile) / this.model.size)) || 0;
    this.fetching = null; // { promise, abort }
    this.engine = null;   // { child, port, secret, ready, gone, stopped }
    this.line = Promise.resolve();
    this.life = new AbortController();
    process.once('exit', () => this.endEngine());
  }

  status() {
    const model = sizeOf(this.modelFile) === this.model.size;
    const engine = sizeOf(this.program.file) > 0;
    const downloading = !!this.fetching;
    let why = '';
    if (this.problem) why = this.problem;
    else if (!engine) why = 'This copy of Bubble came without its speech engine, so it can’t listen yet.';
    else if (downloading) why = 'The speech model is still downloading.';
    else if (!model) why = `Bubble needs its speech model first. Download it in Settings (${SIZE}).`;
    return { ready: model && engine, model, engine, downloading, progress: model ? 1 : this.progress, size: SIZE, why };
  }

  tell() { this.emit('status', this.status()); }

  // MARK: The model

  /** Only ever called by the person's press. Never throws: `why` in the answer says what went wrong. */
  async download() {
    if (this.fetching) return this.fetching.promise;
    this.problem = '';
    if (this.status().model) return this.status();
    if (!/^[0-9a-f]{64}$/.test(this.model.sha256 || '') || !(this.model.size > 0)) {
      this.problem = 'Bubble can’t check that the speech model is the real one, so it won’t download it.';
      this.tell();
      return this.status();
    }
    const abort = new AbortController();
    const job = { abort };
    this.fetching = job;
    job.promise = this.fetchModel(abort.signal)
      .catch((error) => {
        if (abort.signal.aborted) return;
        if (error.plain) this.problem = error.message;
        else if (error.code === 'ENOSPC') this.problem = 'The disk is full, so the speech model doesn’t fit.';
        else if (NOT_ALLOWED.includes(error.code)) this.problem = 'Bubble isn’t allowed to save the speech model in its folder.';
        else this.problem = 'The download stopped. Check the internet connection and press Download again. It goes on where it stopped.';
      })
      .then(() => { this.fetching = null; this.tell(); return this.status(); });
    this.tell();
    return job.promise;
  }

  /** What has arrived stays, so the next download goes on from there. */
  cancelDownload() { this.fetching?.abort.abort(); }

  async fetchModel(signal) {
    const { size, sha256: expected } = this.model;
    await fs.promises.mkdir(this.folder, { recursive: true });
    if (sizeOf(this.partFile) > size) await fs.promises.rm(this.partFile, { force: true });
    const missing = size - Math.max(0, sizeOf(this.partFile));
    const disk = await fs.promises.statfs(this.folder).catch(() => null);
    if (disk && disk.bavail * disk.bsize < missing + 50e6) throw plain(`There isn’t enough free space on the disk. The speech model needs ${SIZE}.`);
    for (let failed = 0; sizeOf(this.partFile) < size;) {
      const before = Math.max(0, sizeOf(this.partFile));
      try { await this.fetchRest(before, signal); } catch (error) {
        if (signal.aborted || error.plain || error.code === 'ENOSPC' || NOT_ALLOWED.includes(error.code)) throw error;
        // As long as it gets further, it goes on.
        failed = sizeOf(this.partFile) > before ? 1 : failed + 1;
        if (failed >= 3) throw error;
        await wait(this.retry);
        if (signal.aborted) throw error;
      }
    }
    if ((await sha256(this.partFile, signal)) !== expected) {
      await fs.promises.rm(this.partFile, { force: true });
      this.progress = 0;
      throw plain('The downloaded speech model was damaged, so Bubble deleted it. Please download it again.');
    }
    if (signal.aborted) throw new Error('cancelled');
    await fs.promises.rename(this.partFile, this.modelFile);
    this.progress = 1;
  }

  async fetchRest(from, signal) {
    const { url, size } = this.model;
    const quiet = new AbortController();
    let timer, file;
    const alive = () => { clearTimeout(timer); timer = setTimeout(() => quiet.abort(), this.stall); };
    alive();
    try {
      const response = await fetch(url, {
        headers: { 'Accept-Encoding': 'identity', ...(from ? { Range: `bytes=${from}-` } : {}) },
        signal: AbortSignal.any([signal, quiet.signal]),
      });
      if (response.status === 416) {
        await fs.promises.rm(this.partFile, { force: true });
        throw new Error('range');
      }
      if (response.status >= 500) throw new Error('busy');
      if (!response.ok || !response.body) throw plain(`The download page answered with an error (${response.status}). Please try again later.`);
      // A server that can't go on from the middle sends everything again.
      let at = 0;
      if (response.status === 206) {
        at = Number(/^bytes (\d+)-/.exec(response.headers.get('content-range') || '')?.[1] ?? -1);
        if (at !== from) throw new Error('range');
      }
      file = await fs.promises.open(this.partFile, at ? 'a' : 'w');
      let told = 0;
      for await (const part of response.body) {
        alive();
        if (at + part.length > size) {
          await fs.promises.rm(this.partFile, { force: true });
          throw plain('The file on the download page isn’t the one Bubble knows, so Bubble didn’t keep it.');
        }
        await file.writeFile(part);
        at += part.length;
        this.progress = at / size;
        if (Date.now() - told > 250) { told = Date.now(); this.tell(); }
      }
      if (at < size) throw new Error('ended early');
    } finally {
      clearTimeout(timer);
      quiet.abort();
      await file?.close();
    }
  }

  // MARK: The engine

  /** Starts it if needed. Everyone who asks meanwhile waits for the same start. */
  warm() {
    if (this.engine) return this.engine.ready;
    const engine = { child: null, port: 0, secret: `/${crypto.randomBytes(16).toString('hex')}`, gone: false, stopped: false };
    this.engine = engine;
    engine.ready = this.startEngine(engine).catch((error) => { this.endEngine(engine); throw error; });
    return engine.ready;
  }

  async startEngine(engine) {
    engine.port = await freePort();
    if (engine.stopped) throw plain('Listening was stopped.');
    // Never "--convert": with it the server would write the sound to disk.
    // The secret path keeps web pages and other programs from using the server.
    // An option the server doesn't know makes it quit, so there is nothing here that isn't needed.
    const threads = Math.min(8, Math.max(2, Math.floor(os.cpus().length / 2)));
    const args = [...this.program.args, '-m', this.modelFile, '--host', '127.0.0.1', '--port', String(engine.port),
      '--request-path', engine.secret, '-t', String(threads), '-l', this.language, '-sns'];
    const child = spawn(this.program.file, args, { cwd: path.dirname(this.program.file), stdio: 'ignore', windowsHide: true });
    engine.child = child;
    let broke = null;
    const over = () => { engine.gone = true; if (this.engine === engine) this.engine = null; };
    child.once('error', (error) => { broke = error; over(); });
    child.once('exit', over);
    // It answers only once the model is in memory.
    const until = Date.now() + this.patience;
    while (!engine.gone && Date.now() < until) {
      const answer = await ask(engine.port, 'GET', `${engine.secret}/health`, { timeout: 2000 }).catch(() => null);
      if (answer?.status === 200 && !engine.gone) return engine;
      await wait(100);
    }
    if (engine.stopped) throw plain('Listening was stopped.');
    if (broke && NOT_ALLOWED.includes(broke.code)) throw plain('This computer doesn’t let Bubble start its speech engine.');
    throw plain(engine.gone ? 'The speech engine couldn’t start on this computer.' : 'The speech engine took too long to start.');
  }

  endEngine(engine = this.engine) {
    if (!engine) return;
    engine.gone = engine.stopped = true;
    if (this.engine === engine) this.engine = null;
    // Only ever this one process, by its own handle.
    if (engine.child?.pid && engine.child.exitCode === null && engine.child.signalCode === null) engine.child.kill('SIGKILL');
  }

  // MARK: Words

  /** Sound (16 kHz, one channel) in, words out. One at a time. Pure silence only makes the engine ready. */
  async transcribe(pcm) {
    if (pcm instanceof ArrayBuffer && pcm.byteLength % 2 === 0) pcm = new Int16Array(pcm);
    if (!(pcm instanceof Int16Array)) throw plain('That wasn’t sound Bubble can use.');
    if (pcm.length > LONGEST) throw plain('That was too long to write down in one go.');
    const { ready, why } = this.status();
    if (!ready) throw plain(why || 'Bubble can’t listen yet.');
    const { signal } = this.life;
    const mine = this.line.then(() => this.write(pcm, signal));
    this.line = mine.catch(() => {});
    return mine;
  }

  async write(pcm, signal) {
    if (signal.aborted) throw plain('Listening was stopped.');
    clearTimeout(this.resting);
    try {
      // The engine may have died since the last time, so there is a second try with a fresh one.
      for (let second = false; ; second = true) {
        const engine = await this.warm();
        if (!pcm.some((s) => s !== 0)) return '';
        try {
          const { body, type } = form({ response_format: 'json', temperature: '0.0', temperature_inc: '0.2', language: this.language }, wav(pcm));
          const answer = await ask(engine.port, 'POST', `${engine.secret}/inference`, { body, type, timeout: this.patience, signal });
          if (answer.status !== 200) throw new Error(`status ${answer.status}`);
          const { text } = JSON.parse(answer.text);
          if (typeof text !== 'string') throw new Error('no text');
          return tidy(text, pcm);
        } catch (error) {
          if (signal.aborted) throw plain('Listening was stopped.');
          this.endEngine(engine);
          if (second || error.message === 'timeout') throw plain('The speech engine had a problem. Please say it again.');
        }
      }
    } finally {
      // It needs about two gigabytes of memory, so it doesn't stay for ever while nobody talks.
      if (this.engine) {
        clearTimeout(this.resting);
        this.resting = setTimeout(() => this.endEngine(), this.idle);
        this.resting.unref();
      }
    }
  }

  /** Everything off: for when Bubble closes. A later call starts afresh. */
  stop() {
    clearTimeout(this.resting);
    this.cancelDownload();
    this.life.abort();
    this.life = new AbortController();
    this.endEngine();
  }
}

module.exports = { Voice, MODEL, wav, nearSilent, isJunk, tidy, languageCode };
