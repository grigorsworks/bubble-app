// Voice: hearing, joining, reading aloud, the download and the engine, all with stand-ins. No microphone, no internet.
const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const V = require('../src/renderer/voice.js');
const { Resampler, whole } = require('../src/renderer/mic-worklet.js');
const { Voice, MODEL, wav, nearSilent, tidy, languageCode } = require('../src/voice.js');

const RATE = 16000, FRAME = 320;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const tests = [];
const test = (name, run) => tests.push([name, run]);
const temp = fs.mkdtempSync(path.join(process.env.VOICE_SCRATCH || os.tmpdir(), 'voice-test-'));

// A made-up talker. Every word is 0.3 s of sound whose loudness says which word it is, so the stand-in
// for Whisper can read back exactly the words that are really in the sound it was given.
const WORD = 15, GAP = 4;
const frame = (level) => Int16Array.from({ length: FRAME }, (_, i) => (i % 2 ? 1 : -1) * Math.round(level));
const levelOf = (n) => 3000 + n * 100;
function talk(words, names) {
  const out = [];
  for (const w of words) {
    if (typeof w === 'number') { for (let i = 0; i < w * 50; i++) out.push(frame(20)); continue; }
    let n = names.indexOf(w); if (n < 0) n = names.push(w) - 1;
    for (let i = 0; i < WORD; i++) out.push(frame(levelOf(n)));
    for (let i = 0; i < GAP; i++) out.push(frame(20));
  }
  return out;
}
function readBack(pcm, names) {
  const out = []; let run = 0, was = -1;
  for (let i = 0; i + 160 <= pcm.length; i += 160) {
    const n = Math.round((Math.abs(pcm[i + 80]) - 3000) / 100);
    const now = Math.abs(pcm[i + 80]) >= 2950 ? n : -1;
    if (now === was) run++; else { was = now; run = 1; }
    if (now >= 0 && run === 16) out.push(names[now]); // More than half of the word is there.
  }
  return out.join(' ');
}
/** Plays frames into a session. `slow`: how many frames of sound pass while one piece is written down. */
async function play(frames, names, { slow = 5, stop = false, echo, see, fail = 0 } = {}) {
  const got = { final: [], partial: [], most: 0, calls: 0, failed: null };
  let at = 0, now = 0; const due = [];
  const session = new V.Session({
    write: (pcm) => new Promise((done, bad) => {
      got.calls++; got.most = Math.max(got.most, ++now);
      const broken = fail-- > 0;
      due.push([at + slow, () => { now--; broken ? bad(new Error('broken')) : done(readBack(pcm, names)); }]);
    }),
    heard: (text, final) => got[final ? 'final' : 'partial'].push(text), see, failed: (why) => { got.failed = why; },
  });
  const settle = async () => { while (due.length && due[0][0] <= at) { due.shift()[1](); await wait(0); } };
  for (const f of frames) { session.push(f, echo ? echo(at) : false); at++; await settle(); }
  if (stop) { const end = session.finish(); while (due.length) { at = due[0][0]; await settle(); } await end; }
  got.session = session;
  return got;
}

test('gate: speech opens it, a click and a steady hum do not keep it open', () => {
  const g = new V.Gate(); const run = (level, n) => { let c = 0; for (let i = 0; i < n; i++) c += g.take(level, 0.02) ? 1 : 0; return c; };
  assert.equal(run(0.001, 100), 0);
  assert.equal(run(0.2, 1), 0); assert.equal(run(0.001, 10), 0);
  assert.ok(run(0.05, 10) >= 8); g.close();
  run(0.012, 1500); g.close(); assert.equal(run(0.012, 100), 0, 'fan'); assert.ok(run(0.1, 10) >= 8, 'speech over the fan');
});

test('first syllable, one final, no doubles', async () => {
  const names = []; const got = await play(talk([1, 'open', 'my', 'notes', 1.5], names), names);
  assert.deepEqual(got.final, ['open my notes']); assert.equal(got.most, 1); assert.ok(got.partial.length >= 1);
});
test('waits longer after "and"', async () => {
  let names = []; let got = await play(talk([1, 'open', 'notes', 'and', 1.5, 'write', 'hello', 1.5], names), names);
  assert.deepEqual(got.final, ['open notes and write hello']);
  names = []; got = await play(talk([1, 'open', 'notes', 'and', 3], names), names);
  assert.deepEqual(got.final, ['open notes and']);
});
test('two requests, also on a very slow computer', async () => {
  for (const slow of [2, 60, 200]) {
    const names = []; const got = await play(talk([1, 'open', 'notes', 1.2, 'play', 'jazz', 1.5], names), names, { slow, stop: true });
    assert.deepEqual(got.final, ['open notes', 'play jazz'], `slow ${slow}`); assert.equal(got.most, 1);
  }
});
test('ninety seconds without a pause lose no word', async () => {
  for (const slow of [5, 150]) for (const gap of [true, false]) {
    const names = [], said = Array.from({ length: 240 }, (_, i) => `w${i}`);
    let frames = talk([1, ...said, 1.5], names);
    if (!gap) frames = frames.map((f, i) => (i > 50 && i < frames.length - 80 && Math.abs(f[0]) < 100 ? frame(2000) : f)); // Never quiet at all.
    const got = await play(frames, names, { slow, stop: true });
    assert.equal(got.final.join(' '), said.join(' '), `slow ${slow} gap ${gap}`); assert.equal(got.most, 1);
  }
});
test('stop() gives the last words, drop() gives none, silence costs nothing', async () => {
  let names = []; let got = await play(talk([1, 'open', 'notes'], names), names, { stop: true });
  assert.deepEqual(got.final, ['open notes']);
  got = await play(talk([3], []), [], { stop: true }); assert.deepEqual([got.final, got.calls], [[], 0]);
  names = []; got = await play(talk([1, 'open', 'notes'], names), names, { slow: 1000 });
  got.session.drop(); await got.session.finished; assert.deepEqual(got.final, []);
});
test('one failure is tried again, two are told', async () => {
  let names = []; let got = await play(talk([1, 'hello', 'there', 1.5], names), names, { fail: 1, stop: true });
  assert.deepEqual([got.final, got.failed], [['hello there'], null]);
  names = []; got = await play(talk([1, 'hello', 'there', 1.5], names), names, { fail: 9 });
  assert.deepEqual([got.final, got.failed], [[], 'broken']);
});
test('a loud fan after the words does not hold the request back', async () => {
  const names = []; const frames = [...talk([1, 'open', 'notes'], names), ...Array.from({ length: 450 }, () => frame(2500))];
  const got = await play(frames, names); assert.equal(got.final[0], 'open notes');
});

test('stop words', () => {
  for (const yes of ['Stop.', 'stop stop', 'Bubble, stop!', 'Please stop that.', 'Open notes. Stop!', 'Cancel that.']) assert.ok(V.isStop(yes), yes);
  for (const no of ['Stop the music.', 'Open the stop sign', '', 'Don’t stop now, go on']) assert.ok(!V.isStop(no), no);
  assert.equal(V.beforeEnd('Stop listening.'), ''); assert.equal(V.beforeEnd('Open Notes, and then stop listening, please.'), 'Open Notes');
  assert.equal(V.beforeEnd('Tell Anna to end the call'), null); assert.equal(V.beforeEnd('open notes'), null);
  assert.ok(V.goesOn('open the')); assert.ok(V.goesOn('I want to...')); assert.ok(!V.goesOn('Open Notes.'));
  assert.ok(V.saysNothing('Um, and')); assert.equal(V.clean('Um, open Notes.'), 'open Notes.');
});
test('joining', () => {
  assert.equal(V.join('I went to the', 'the shop today.', true), 'I went to the shop today.');
  assert.equal(V.join('we saw a big bro', 'big brown dog.', true), 'we saw a big brown dog.');
  assert.equal(V.join('very', 'very good'), 'very very good'); assert.equal(V.join('', ' a '), 'a');
});
test('its own voice', () => {
  const said = [V.tokens('I opened Notes and wrote the list for you.').map((t) => t.word)];
  assert.equal(V.withoutEcho('I opened notes and wrote the list', said), '');
  assert.equal(V.withoutEcho('opened nodes and wrote the list for you', said), '');
  assert.equal(V.withoutEcho('I opened notes and wrote now play some jazz', said), 'now play some jazz');
  assert.equal(V.withoutEcho('I opened stop notes and wrote', said), 'stop'); assert.equal(V.withoutEcho('Stop.', said), 'Stop.');
  assert.equal(V.withoutEcho('Play some jazz', said), 'Play some jazz');
});
test('reading: no marks, no addresses, whole sentences', () => {
  assert.equal(V.forEars('## **Done**: see [the page](https://a.b/c) or https://x.com/y?z=1.'), 'Done: see the page or the link.');
  assert.equal(V.forEars('- Mail me@site.com, `code` 👍 wayzerr.com/bubble!'), 'Mail the email address, code the link!');
  const s = new V.Spoken();
  assert.deepEqual(s.take('Hello the', false), []); assert.deepEqual(s.take('Hello there. Dr. Who is', false), ['Hello there.']);
  assert.deepEqual(s.take('Hello there. Dr. Who is here.\n```\nx = 1. y\n```\nBye', false), ['Dr. Who is here.']);
  assert.deepEqual(s.take('Hello there. Dr. Who is here.\n```\nx = 1. y\n```\nBye', true), ['Bye']);
  assert.equal(V.languageOf('Das ist nicht schwer', 'en'), 'de'); assert.equal(V.languageOf('Done', 'de'), 'en');
});
function fakeSynth(voices) {
  const synth = { said: [], cancelled: 0, now: null, getVoices: () => voices, speak(u) { this.said.push(u); this.now = u; }, cancel() { this.cancelled++; this.now = null; }, end() { const u = this.now; this.now = null; u.onend(); } };
  return synth;
}
const Utterance = function (text) { this.text = text; };
test('speaking: local voices only, growing text, hush', async () => {
  const cloud = { lang: 'en-US', localService: false, default: true }, local = { lang: 'en-GB', localService: true };
  const none = new V.Speaker({ synth: fakeSynth([cloud]), Utterance }); assert.equal(none.can, false); none.say('Hello.'); assert.equal(none.synth.said.length, 0);
  const synth = fakeSynth([cloud, local]), s = new V.Speaker({ synth, Utterance });
  s.say('One is here. Two'); s.say('One is here. Two is here. Three'); assert.equal(synth.said.length, 1); assert.equal(synth.said[0].voice, local);
  synth.end(); assert.equal(synth.now.text, 'Two is here.'); synth.end(); assert.equal(s.speaking, false);
  await wait(560); assert.equal(synth.now.text, 'Three'); s.hush(); assert.equal(s.speaking, false); assert.equal(synth.cancelled, 1);
  s.say('One is here. Two is here. Three more. And'); await wait(560); assert.equal(synth.said.length, 3, 'a hushed answer stays quiet');
  s.say('Something new.'); await wait(560); assert.equal(synth.now.text, 'Something new.'); s.hush();
});

/** window.Voice with a made-up page. */
function fakePage(transcribe, ready = true) {
  const events = [], track = { stop() { this.stopped = true; } };
  let node;
  const page = {
    events, track, bubble: { voice: { status: async () => ({ ready, why: 'No model.' }), transcribe } },
    navigator: { language: 'en-US', mediaDevices: { getUserMedia: async (c) => { page.asked = c; return { getTracks: () => [track] }; } } },
    AudioContext: class { constructor() { this.audioWorklet = { addModule: async () => {} }; this.destination = {}; } async resume() {} async close() {} createMediaStreamSource() { return { connect() {} }; } },
    AudioWorkletNode: class { constructor() { node = this; this.port = {}; } connect() {} },
    speechSynthesis: fakeSynth([{ lang: 'en', localService: true }]), SpeechSynthesisUtterance: Utterance,
    async play(frames) { for (const f of frames) { node.port.onmessage?.({ data: f }); await new Promise(setImmediate); } },
  };
  page.voice = V.create(page);
  for (const name of ['text', 'state', 'problem', 'speaking', 'level']) page.voice.on(name, (v) => { if (name !== 'level') events.push([name, v]); });
  return page;
}
const finals = (page) => page.events.filter(([n, v]) => n === 'text' && v.final).map(([, v]) => v.text);
test('window.Voice: start, words, stop waits for the last words', async () => {
  const names = []; const page = fakePage(async (sound) => { await wait(20); return { ok: true, text: readBack(new Int16Array(sound), names) }; });
  assert.deepEqual(await page.voice.start(), { ok: true, why: '' }); assert.equal(page.voice.listening, true); assert.equal(page.asked.audio.echoCancellation, true);
  await page.play(talk([0.5, 'open', 'notes'], names));
  const end = page.voice.stop(); assert.equal(page.voice.listening, false); assert.equal(page.track.stopped, true);
  await end; assert.deepEqual(finals(page), ['open notes']); assert.deepEqual(page.events.at(-1), ['text', { text: 'open notes', final: true }]);
  await page.voice.stop(); await page.voice.start(); await page.voice.stop(); assert.equal(finals(page).length, 1);
});
test('window.Voice: "stop listening", "stop", talk-over, failures', async () => {
  let names = []; let page = fakePage(async (s) => ({ ok: true, text: readBack(new Int16Array(s), names) }));
  await page.voice.start(); page.voice.say('Here is a long story.\nThe end'); assert.equal(page.speechSynthesis.said.length, 1);
  await page.play(talk([0.5, 'bubble', 'stop', 1.2], names)); assert.deepEqual(finals(page), ['stop']); assert.equal(page.speechSynthesis.now, null);
  await page.play(talk(['stop', 'listening', 1.2], names)); assert.deepEqual(finals(page), ['stop']); assert.equal(page.voice.listening, false);
  page = fakePage(async () => ({ ok: true, text: '' }), false); assert.deepEqual(await page.voice.start(), { ok: false, why: 'No model.' });
  names = []; page = fakePage(() => new Promise(() => {})); page.patience = 50; page.voice = V.create(page);
  const problems = []; page.voice.on('problem', (p) => problems.push(p)); await page.voice.start(); await page.play(talk([0.5, 'hello'], names));
  await page.voice.stop(); assert.equal(problems.length, 1, 'stop() never hangs');
});

test('resampler', () => {
  for (const from of [48000, 44100, 96000, 16000, 8000]) {
    const tone = (hz) => { const r = new Resampler(from), out = []; for (let at = 0; at < from; at += 128) out.push(...r.push(Float32Array.from({ length: Math.min(128, from - at) }, (_, i) => 0.5 * Math.sin(2 * Math.PI * hz * (at + i) / from)))); return out; };
    const out = tone(1000); assert.ok(Math.abs(out.length - RATE) < 60, `${from}: ${out.length}`);
    let worst = 0; for (let i = 100; i < out.length; i++) worst = Math.max(worst, Math.abs(out[i] - 0.5 * Math.sin(2 * Math.PI * 1000 * i / RATE)));
    assert.ok(worst < 0.005, `${from}: off by ${worst}`);
    if (from > 24000) assert.ok(Math.max(...tone(11000).slice(100).map(Math.abs)) < 0.005, `${from}: high tone comes back`);
  }
  assert.equal(whole(2), 32767); assert.equal(whole(-2), -32767); assert.equal(whole(NaN), 0);
});

test('junk goes only when it was silent', () => {
  const silent = new Int16Array(RATE), loud = Int16Array.from({ length: RATE }, (_, i) => (i % 2 ? 3000 : -3000));
  const click = new Int16Array(RATE); click.fill(9000, 0, 900);
  for (const junk of ['Thank you.', '[BLANK_AUDIO]', '(music)', ' you\n', '♪']) { assert.equal(tidy(junk, silent), ''); assert.equal(tidy(junk, click), ''); assert.equal(tidy(junk, loud), junk.trim()); }
  assert.equal(tidy(' Open\n Notes.\n', silent), 'Open Notes.'); assert.ok(nearSilent(silent));
  assert.equal(wav(new Int16Array(10)).length, 44 + 17600 * 2);
  assert.equal(languageCode('de-DE'), 'de'); assert.equal(languageCode('nb-NO'), 'no'); assert.equal(languageCode('xx'), 'auto'); assert.equal(MODEL.sha256.length, 64);
});

// MARK: The download, from a made-up server.
const data = crypto.randomBytes(3_000_000), hash = crypto.createHash('sha256').update(data).digest('hex');
let mode = 'good', asked = [];
const site = http.createServer((q, a) => {
  asked.push(q.headers.range || '');
  if (q.url === '/start') { a.writeHead(302, { location: '/file' }); return a.end(); }
  const from = mode === 'norange' ? 0 : Number(/bytes=(\d+)-/.exec(q.headers.range || '')?.[1] || 0);
  a.writeHead(from ? 206 : 200, { 'content-length': data.length - from, ...(from ? { 'content-range': `bytes ${from}-${data.length - 1}/${data.length}` } : {}) });
  if (mode === 'dead') return a.flushHeaders();
  if (mode === 'hang') return a.write(data.subarray(from, from + 1_000_000));
  if (mode === 'break' && !from) return a.write(data.subarray(0, 1_000_000), () => setTimeout(() => a.destroy(), 50));
  a.end(mode === 'wrong' ? Buffer.alloc(data.length - from) : data.subarray(from));
});
let count = 0;
const script = path.join(temp, 'fake-whisper-server.js');
const make = (more = {}) => new Voice({
  folder: path.join(temp, `v${count++}`), helpers: temp, language: 'en', retry: 20, patience: 5000,
  program: { file: process.execPath, args: [script] },
  model: { url: `http://127.0.0.1:${site.address().port}/start`, size: data.length, sha256: hash }, ...more,
});
test('download: good, broken off and resumed, damaged, refused, cancelled', async () => {
  let v = make(); const seen = []; v.on('status', (s) => seen.push(s)); const both = v.download(); v.download();
  let s = await both; assert.deepEqual([s.ready, s.model, s.progress, s.why], [true, true, 1, '']); assert.ok(seen[0].downloading); assert.deepEqual(fs.readdirSync(v.folder), [MODEL.file]);
  assert.ok(fs.readFileSync(v.modelFile).equals(data)); asked = [];
  mode = 'break'; v = make(); s = await v.download(); assert.ok(s.ready); assert.ok(asked.some((r) => /^bytes=[1-9]/.test(r)), 'went on in the middle');
  mode = 'norange'; v = make(); fs.mkdirSync(v.folder); fs.writeFileSync(v.partFile, data.subarray(0, 5000)); assert.ok((await v.download()).ready, 'server that cannot resume');
  mode = 'wrong'; v = make(); s = await v.download(); assert.ok(!s.model && /damaged/.test(s.why)); assert.deepEqual(fs.readdirSync(v.folder), []);
  mode = 'good'; v = make({ model: { url: 'http://127.0.0.1:1/', size: 5, sha256: null } }); s = await v.download(); assert.match(s.why, /can’t check/); assert.ok(!fs.existsSync(v.folder));
  v = make({ model: { url: `http://127.0.0.1:${site.address().port}/file`, size: 1000, sha256: hash } }); s = await v.download(); assert.match(s.why, /isn’t the one/); assert.deepEqual(fs.readdirSync(v.folder), []);
  mode = 'hang'; v = make(); const job = v.download(); while (v.progress < 0.3) await wait(10); v.cancelDownload(); s = await job;
  assert.ok(!s.downloading && !s.model); assert.equal(fs.statSync(v.partFile).size, 1_000_000); mode = 'good'; asked = []; assert.ok((await v.download()).ready); assert.equal(asked[0], 'bytes=1000000-');
  mode = 'dead'; v = make({ stall: 80 }); s = await v.download(); assert.match(s.why, /goes on where it stopped/); mode = 'good';
});

// MARK: The engine, a script that behaves like whisper-server.
fs.writeFileSync(script, `
const http = require('http'), fs = require('fs'), path = require('path'), a = process.argv.slice(2), get = (n) => a[a.indexOf(n) + 1];
const known = ['-m','--host','--port','--request-path','-t','-l']; for (let i = 0; i < a.length; i++) { if (known.includes(a[i])) i++; else if (a[i] !== '-sns') process.exit(0); }
const dir = path.dirname(get('-m')), flag = (n) => fs.existsSync(path.join(dir, n)); fs.appendFileSync(path.join(dir, 'starts'), process.pid + ' ' + get('--host') + '\\n');
if (flag('wont-start')) process.exit(3); let now = 0;
setTimeout(() => http.createServer((q, r) => {
  if (!q.url.startsWith(get('--request-path') + '/')) { r.writeHead(404); return r.end(); }
  if (q.url.endsWith('/health')) return r.end('{"status":"ok"}');
  if (flag('die-once')) { fs.unlinkSync(path.join(dir, 'die-once')); process.exit(1); }
  if (++now > 1) fs.writeFileSync(path.join(dir, 'two-at-once'), '');
  const parts = []; q.on('data', (p) => parts.push(p)); q.on('end', () => { if (flag('hang')) return; setTimeout(() => { now--; const b = Buffer.concat(parts), w = b.indexOf('RIFF');
    r.end(JSON.stringify({ text: ' rate ' + b.readUInt32LE(w + 24) + '\\n bytes ' + b.readUInt32LE(w + 40) + '\\n' })); }, 30); });
}).listen(+get('--port'), get('--host')), 200);`);
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
test('engine: starts once, one at a time, comes back after a crash, ends', async () => {
  const v = make(); assert.equal(v.status().ready, false); await assert.rejects(v.transcribe(new Int16Array(9)), /speech model/);
  fs.mkdirSync(v.folder); fs.writeFileSync(v.modelFile, data); const at = (n) => path.join(v.folder, n), starts = () => fs.readFileSync(at('starts'), 'utf8').trim().split('\n');
  const sound = new Int16Array(RATE * 2).fill(3000);
  assert.equal(await v.transcribe(new Int16Array(100)), ''); assert.equal(starts().length, 1);
  assert.deepEqual(await Promise.all([v.transcribe(sound), v.transcribe(sound.buffer)]), ['rate 16000 bytes 64000', 'rate 16000 bytes 64000']);
  assert.equal(starts().length, 1); assert.ok(!fs.existsSync(at('two-at-once'))); assert.match(starts()[0], /127\.0\.0\.1$/);
  assert.deepEqual(fs.readdirSync(v.folder).sort(), [MODEL.file, 'starts'], 'no sound on disk');
  fs.writeFileSync(at('die-once'), ''); assert.equal(await v.transcribe(sound), 'rate 16000 bytes 64000'); assert.equal(starts().length, 2);
  fs.writeFileSync(at('hang'), ''); const stuck = v.transcribe(sound); await wait(150); v.stop(); await assert.rejects(stuck, /stopped/); fs.unlinkSync(at('hang'));
  await wait(100); assert.ok(starts().every((l) => !alive(parseInt(l, 10))), 'all ended');
  assert.equal(await v.transcribe(sound), 'rate 16000 bytes 64000', 'works again after stop'); v.stop();
  v.idle = 50; await v.transcribe(sound); await wait(200); assert.equal(v.engine, null, 'rests after a while');
  fs.writeFileSync(at('wont-start'), ''); await assert.rejects(v.transcribe(sound), /couldn’t start/); v.stop();
  await assert.rejects(v.transcribe('x'), /wasn’t sound/);
  const none = new Voice({ folder: v.folder, helpers: temp, model: v.model }); assert.deepEqual([none.status().engine, none.status().ready], [false, false]); assert.match(none.status().why, /engine/);
});

(async () => {
  await new Promise((done) => site.listen(0, '127.0.0.1', done));
  let bad = 0;
  for (const [name, run] of tests) {
    try { await run(); console.log(`ok   ${name}`); } catch (error) { bad++; console.log(`FAIL ${name}\n${error.stack}`); }
  }
  site.closeAllConnections(); site.close();
  fs.rmSync(temp, { recursive: true, force: true });
  console.log(bad ? `voice: ${bad} of ${tests.length} failed` : `voice: all ${tests.length} passed`);
  process.exit(bad ? 1 : 0);
})();
