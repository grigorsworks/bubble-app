// Drives the BUILT app on GitHub's Windows and Ubuntu computers with a pretend AI.
// The window is worked through Chromium's standard remote debugging switch; the app has no
// test door of its own. Every step runs, also after a failure, and ends in a table.
//   node ci/drive.mjs <installer or .deb> <proof folder>   (BUBBLE_FROM_SOURCE=1 runs the source)
// On Linux the whole test runs on the installed .deb; BUBBLE_APPIMAGE names the AppImage for its two steps.
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { start, textOf, lastResult, element, LOOKED_AT } from './fake-ai.mjs';

const WIN = process.platform === 'win32';
// Set by ci/wayland.sh, to the name of the desktop it started: only a few measurements run then.
const WAYLAND = process.env.BUBBLE_WAYLAND || '';
const { findClaude, ARGUMENTS } = createRequire(import.meta.url)('../src/brain/cli.js');
const CLAUDE_VERSION = '2.1.358';
// A test window would take the front on somebody's Mac: this runs on GitHub's computers.
if (process.platform === 'darwin') { console.log('Not run on a Mac: it opens windows. Start the GitHub workflow instead.'); process.exit(2); }
const SOURCE = process.env.BUBBLE_FROM_SOURCE === '1';
const built = SOURCE ? '' : path.resolve(process.argv[2]);
const proof = path.resolve(process.argv[3] || 'proof');
fs.mkdirSync(proof, { recursive: true });
const PORT = 9223;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const rows = [];
let exe = built, app = null, page = null, fake = null, pictures = 0;
const others = [];
const timings = [];
let browserUsed = 'none was started';
let seen = ''; // the newest screen text the pretend AI was given in this step
const details = []; // for the failed steps
const pages = new Map(); // test page -> what Bubble said about reading it
let round = 0; // goes up when a step is given up, so what it left running stops too
let heard = []; // the questions of this step, each with the clicks the pages had got by then
let watches = []; // the tasks of this step that may click on a test page
const closing = []; // how long the big window took to close, in ms
let taskFrom = Date.now(); // when the newest task was given to Bubble
let pressed = { Yes: 0, No: 0 }; // how often the test pressed them in this step
const pageErrors = []; // what went wrong inside Bubble's own page, from its start: { at, text }
const slowPictures = []; // written into the summary; they fail nothing
let pictureQueue = Promise.resolve(), camera = null;
const PAYS = 'This may cost money.';
const bought = () => fake.log.filter((l) => l.startsWith('CLICK'));

// ---------- the computer ----------
// A picture must never hold a step up: it is taken beside everything else, one at a time, and killed for good after 10 s.
// The step waits 2 s for it at most.
function picture(name) {
  const file = path.join(proof, `${String(++pictures).padStart(2, '0')}-${name.replace(/\W+/g, '-')}.png`);
  pictureQueue = pictureQueue.then(() => takePicture(file));
  return Promise.race([pictureQueue, sleep(2000)]);
}
function takePicture(file) {
  let command;
  if (WIN) command = ['powershell.exe', ['-NoProfile', '-Command', `Add-Type -AssemblyName System.Windows.Forms,System.Drawing; $b=[System.Windows.Forms.SystemInformation]::VirtualScreen; $i=New-Object System.Drawing.Bitmap $b.Width,$b.Height; $g=[System.Drawing.Graphics]::FromImage($i); $g.CopyFromScreen($b.Left,$b.Top,0,0,$i.Size); $i.Save('${file.replace(/'/g, "''")}')`]];
  else if (WAYLAND) command = ['gnome-screenshot', ['-f', file]];
  else if (process.platform === 'linux') command = ['import', ['-window', 'root', file]];
  else return Promise.resolve();
  return new Promise((done) => {
    const from = Date.now();
    let over = false;
    const end = (killed) => {
      if (over) return;
      over = true;
      clearTimeout(timer);
      camera = null;
      const s = ((Date.now() - from) / 1000).toFixed(1);
      if (killed || Date.now() - from > 3000) {
        slowPictures.push(`${path.basename(file)} ${killed ? `was killed after ${s} s` : `took ${s} s`}`);
        console.log(`picture: ${slowPictures.at(-1)}`);
      }
      done();
    };
    const child = camera = spawn(command[0], command[1], { stdio: 'ignore', windowsHide: true });
    const timer = setTimeout(() => { child.kill('SIGKILL'); end(true); }, 10000);
    child.on('error', () => end(false));
    child.on('exit', () => end(false));
  });
}
function launch(file, args = [], name = 'other', env = process.env) {
  const log = fs.openSync(path.join(proof, `${name}.log`), 'a');
  const child = spawn(file, args, { stdio: ['ignore', log, log], detached: !WIN, env });
  child.on('error', (e) => fs.appendFileSync(path.join(proof, `${name}.log`), `could not start: ${e.message}\n`));
  return child;
}
function end(child) {
  if (!child || child.exitCode !== null || !child.pid) return;
  try { if (WIN) spawnSync('taskkill', ['/pid', String(child.pid), '/t', '/f']); else process.kill(-child.pid, 'SIGKILL'); } catch {}
}
const dataFolder = () => (WIN ? path.join(process.env.APPDATA, 'Bubble') : path.join(os.homedir(), '.config', 'Bubble'));

/** A short film of the screen, where ffmpeg is there. Resolves to a function that ends it. */
function film(name) {
  const file = path.join(proof, `${name}.mp4`);
  const from = WIN ? ['-f', 'gdigrab', '-framerate', '30', '-i', 'desktop'] : ['-f', 'x11grab', '-framerate', '30', '-video_size', '1280x900', '-i', process.env.DISPLAY || ':99'];
  const log = fs.openSync(path.join(proof, `${name}.log`), 'a');
  const child = spawn('ffmpeg', ['-y', '-loglevel', 'error', ...from, '-t', '60', '-vf', 'crop=trunc(iw/2)*2:trunc(ih/2)*2', '-pix_fmt', 'yuv420p', file], { stdio: ['pipe', log, log] });
  let missing = false;
  child.on('error', () => { missing = true; });
  child.stdin.on('error', () => {});
  others.push(child);
  return async () => {
    await sleep(500);
    if (child.exitCode === null && !missing) {
      child.stdin.write('q');
      await Promise.race([new Promise((r) => child.once('exit', r)), sleep(10000)]);
    }
    return missing ? 'no film: ffmpeg is not on this computer' : fs.existsSync(file) && fs.statSync(file).size > 0 ? `film: ${name}.mp4` : `no film (see ${name}.log)`;
  };
}

// ---------- Ubuntu's block on the sandbox ----------
const BLOCK = 'kernel.apparmor_restrict_unprivileged_userns';
const root = (...args) => execFileSync('sudo', args, { encoding: 'utf8', timeout: 280000, env: { ...process.env, DEBIAN_FRONTEND: 'noninteractive' } });
const blockIs = () => spawnSync('sysctl', ['-n', BLOCK], { encoding: 'utf8' }).stdout.trim() || 'not there';
/** Only on GitHub's computer, which is thrown away afterwards. */
function block(on) { if (process.env.GITHUB_ACTIONS) root('sysctl', '-w', `${BLOCK}=${on ? 1 : 0}`); }
/** The command lines of the running programs whose path holds `what`. */
const running = (what) => spawnSync('pgrep', ['-af', what], { encoding: 'utf8' }).stdout.trim().split('\n').filter(Boolean);
const DEB_PARTS = ['/opt/Bubble', '/usr/bin/bubble', '/usr/share/applications/bubble.desktop', '/etc/apparmor.d/bubble'];

// ---------- the window ----------
async function until(what, fn, ms = 30000) {
  const stop = Date.now() + ms, mine = round;
  let last = '';
  while (Date.now() < stop && mine === round) {
    try { const v = await fn(); if (v) return v; } catch (e) { last = e.message; }
    await sleep(300);
  }
  throw new Error(`Timed out waiting for ${what}${last ? ` (${last})` : ''}`);
}
/** Exceptions, rejections nobody caught, and what the page itself writes down as an error, with line and time. */
function heardError({ method, params }) {
  let text = '', where = null;
  if (method === 'Runtime.exceptionThrown') {
    const e = params.exceptionDetails;
    text = `${e.text} ${e.exception?.description || e.exception?.value || ''}`;
    where = e.stackTrace?.callFrames[0] || e;
  } else if (method === 'Runtime.consoleAPICalled' && params.type === 'error') {
    text = params.args.map((a) => a.description || a.value || '').join(' ');
    where = params.stackTrace?.callFrames[0];
  } else return;
  if (pageErrors.length >= 200) return;
  const line = where ? ` [${String(where.url || '').split('/').pop()}:${where.lineNumber + 1}]` : '';
  pageErrors.push({ at: new Date(params.timestamp).toISOString().slice(11, 23), text: `${text.replace(/\s+/g, ' ').trim().slice(0, 700)}${line}` });
}
const errorList = (list) => list.map((e) => `  ${e.at} ${e.text}`).join('\n');

async function connect() {
  const target = await until('the window', async () => {
    const list = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
    return list.find((t) => t.type === 'page' && t.url.includes('renderer/index.html'));
  }, 60000);
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((ok, no) => { socket.onopen = ok; socket.onerror = () => no(new Error('could not connect to the window')); });
  let n = 0;
  const waiting = new Map();
  socket.onmessage = (m) => {
    const d = JSON.parse(m.data);
    if (d.method) return heardError(d);
    waiting.get(d.id)?.(d);
    waiting.delete(d.id);
  };
  // This also brings what was thrown before this connection was made.
  socket.send(JSON.stringify({ id: ++n, method: 'Runtime.enable' }));
  const run = (expression) => new Promise((ok, no) => {
    const id = ++n;
    const timer = setTimeout(() => no(new Error('the window did not answer')), 15000);
    waiting.set(id, (d) => {
      clearTimeout(timer);
      if (d.error || d.result.exceptionDetails) no(new Error(d.error?.message || d.result.exceptionDetails.exception?.description || 'script error'));
      else ok(d.result.result.value);
    });
    socket.send(JSON.stringify({ id, method: 'Runtime.evaluate', params: { expression, awaitPromise: true, returnByValue: true } }));
  });
  return { run, socket };
}
const q = JSON.stringify;
const ui = {
  set: (key, value) => page.run(`window.bubble.settings.set(${q(key)}, ${q(value)})`),
  async open() {
    await page.run(`window.bubble.open()`);
    // It opens on the page it was left on, such as Settings.
    await until('the message box', () => page.run(`!!document.querySelector('textarea[aria-label="Message"]') || (document.querySelector('#new')?.click(), false)`));
  },
  async newChat() { await page.run(`document.querySelector('#new').click()`); await sleep(500); },
  async say(text) {
    await ui.open();
    await ui.newChat();
    fake.done = false;
    taskFrom = Date.now();
    await page.run(`(() => { const t = document.querySelector('textarea[aria-label="Message"]'); t.value = ${q(text)}; t.dispatchEvent(new Event('input', { bubbles: true }));
      t.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })); })()`);
  },
  shown: () => page.run(`document.body.innerText`),
  /** The question that can be seen. One that is there but out of sight is a fault, see unseen(). */
  question: () => page.run(`[...document.querySelectorAll('.question')].find((x) => x.checkVisibility({ visibilityProperty: true, opacityProperty: true }))?.innerText || ''`),
  /** The page waits for an answer, but not exactly one question can be seen. For a moment that is normal, while the window opens. */
  unseen: () => page.run(`(() => { const all = [...document.querySelectorAll('.question')].filter((x) => !x.closest('.veil')), seen = all.filter((x) => x.checkVisibility({ visibilityProperty: true, opacityProperty: true })).length;
    return (typeof state === 'object' && !!state.ask || all.length > 0) && (seen !== 1 || all.length !== 1); })()`),
  async answer(label) {
    await sleep(900); // a yes that comes at once doesn't count, on purpose
    // The page takes a press at once: it drops the question it holds before the click returns. `state` is the page's own.
    const hit = await page.run(`(() => { const all = [...document.querySelectorAll('.question button')].filter((x) => x.textContent === ${q(label)});
      const b = all.find((x) => x.checkVisibility({ visibilityProperty: true, opacityProperty: true })) || all[0]; if (!b) return null;
      const held = () => (typeof state === 'object' ? state.ask : undefined);
      window.ciAsked = held(); window.ciWords = b.closest('.question').innerText;
      const visible = b.checkVisibility({ visibilityProperty: true, opacityProperty: true });
      b.click();
      return { visible, known: window.ciAsked !== undefined, had: !!window.ciAsked, taken: held() !== window.ciAsked }; })()`);
    if (!hit) throw new Error(`No “${label}” button`);
    pressed[label] = (pressed[label] || 0) + 1;
    const from = Date.now();
    for (;;) {
      const now = await page.run(`(() => { const ask = typeof state === 'object' ? state.ask : undefined, boxes = [...document.querySelectorAll('.question')];
        return { same: !!window.ciAsked && ask === window.ciAsked, none: !ask, boxes: boxes.length, drawn: boxes.filter((x) => x.checkVisibility({ visibilityProperty: true, opacityProperty: true }) && x.innerText === window.ciWords).length }; })()`);
      // Gone: the page holds another question or none, and does not go on drawing this one without holding it.
      const gone = hit.known ? hit.taken && !now.same && !(now.none && now.drawn) : !now.drawn;
      if (gone) return;
      if (Date.now() - from > 3000) {
        const state = !hit.known ? 'what the page holds can’t be seen'
          : !hit.had ? 'the page held no question when the button was pressed, so what is drawn is left over'
            : now.same ? 'the page still holds this very question' : now.none ? 'the page holds no question, but still draws this one'
              : hit.taken ? 'the page holds another question' : 'the page did not take the press';
        throw new Error(`THE ${label.toUpperCase()} WAS IGNORED: ${state}; ${now.boxes} question box(es) in the page, ${now.drawn} visible with these words; the pressed button was ${hit.visible ? 'visible' : 'hidden'}`);
      }
      await sleep(100);
    }
  },
  stop: () => page.run(`window.bubble.stop()`),
  stopButton: () => page.run(`(() => { const b = document.querySelector('[aria-label="Stop"]:not([hidden])'); b?.click(); return !!b; })()`),
};

/** Opens and closes 60 times: 20 idle, 20 while Bubble works, 20 with a question waiting. Good is only what can be seen
    and takes a click in its middle, a waiting No too; the message box also has to take the keyboard. Counted by kind straight after each one
    ends, before the page repairs anything (hiddenParts in app.js). Then the same with the old rule put back, to know that this test can see it. */
async function openings() {
  const turn = (what, open, newChat) => page.run(`(async () => {
    if (state.open === ${open}) return { missing: [], skipped: true, busy: state.busy, ask: !!state.ask };
    const was = round;
    await window.bubble.${what}();
    if (${newChat}) setTimeout(() => document.querySelector('#new').click(), 150);
    for (let i = 0; i < 240 && !(turned && turned.round > was && turned.round === round); i++) await new Promise((r) => setTimeout(r, 25));
    if (!(turned && turned.round > was)) return { missing: ['it never ended'], skipped: false };
    if (turned.open !== ${open}) return { missing: [], skipped: true }; // it folded or opened by itself meanwhile
    let missing = [...turned.missing], tall = null;
    if (!${open}) {
      // Under a question the real window grows a moment later. Whether the logo, the pill and No take a click is judged then.
      const height = () => Math.round(document.querySelector('#logo').getBoundingClientRect().height);
      tall = [height()];
      await new Promise((r) => setTimeout(r, 500));
      tall.push(height());
      missing = [...new Set([...missing.filter((n) => !/can't be pressed/.test(n)), ...hiddenParts()])];
    }
    // Asked here and not in the page, so that nobody loses the keyboard because of it.
    if (${open} && state.page === 'chat') { const box = document.querySelector('textarea[aria-label="Message"]'); box?.focus(); if (!box || document.activeElement !== box) missing.push('message box takes no keys'); }
    return { ...turned, missing, tall, skipped: false, busy: state.busy, ask: !!state.ask };
  })()`);
  const range = (list) => (list.length ? `${Math.min(...list)} to ${Math.max(...list)} px` : 'not measured');
  const sixty = async () => {
    let bad = 0, rounds = 0, mended = 0, skipped = 0;
    const names = {}, notes = [], measured = {}, tall = [[], []];
    for (const kind of ['idle', 'working', 'question']) {
      let release = () => {};
      if (kind !== 'idle') {
        await ui.set('allowAll', false);
        fake.script = kind === 'working' ? [() => new Promise((r) => { release = () => r({ text: 'Done.' }); })] : [() => ({ calls: [['click', { at: '5,5' }]] })];
        await ui.say('Something for the opening test.');
        await until(kind, () => page.run(kind === 'working' ? 'state.busy' : '!!state.ask'), 15000).catch(() => notes.push(`no ${kind} state came`));
      } else await ui.open();
      await sleep(1000);
      // A round that didn't go as asked, or without the state it is about, is done again, but not for ever.
      measured[kind] = 0;
      for (let i = 0; measured[kind] < 20 && i < 35; i++) {
        const small = await turn('close', false, false), big = await turn('open', true, i % 3 === 1);
        rounds++;
        const held = (r) => kind === 'idle' || (kind === 'working' ? r.busy && !r.ask : r.ask);
        if (small.skipped || big.skipped || !held(small) || !held(big)) skipped++; else measured[kind]++;
        small.tall?.forEach((h, k) => tall[k].push(h));
        const lost = [...small.missing.map((n) => `${n} when closed`), ...big.missing.map((n) => `${n} when open`)];
        for (const n of lost) names[n] = (names[n] || 0) + 1;
        if (lost.length) bad++;
        if (small.mended || big.mended) mended++;
      }
      fake.script.length = 0;
      await ui.stop();
      release();
      await idle(15000);
    }
    const which = Object.entries(names).map(([n, c]) => `${n} ${c}×`).join(', ');
    const counts = Object.entries(measured).map(([k, n]) => `${k} ${n} of 20`).join(', ');
    return { bad, whole: !notes.length && Object.values(measured).every((n) => n >= 15), text: `${bad} of ${rounds}${which ? ` (${which})` : ''}${mended ? `, drawn again ${mended}×` : ''}${skipped ? `, ${skipped} rounds not counted as measured` : ''}${notes.length ? `, ${notes.join(', ')}` : ''}; measured: ${counts}; the logo’s height right after closing ${range(tall[0])}, 500 ms later ${range(tall[1])}` };
  };
  const now = await sixty();
  console.log(`  INSIDE HIDDEN ${now.text}`);
  // A sheet of its own: the page's rules don't allow a <style>.
  await page.run(`(() => { const old = new CSSStyleSheet(); old.replaceSync('#closed.away, #closed.blank, #window.waiting { visibility: hidden; } #closed.away, #closed.blank { display: flex !important; } #window.waiting { opacity: 1 !important; clip-path: none !important; }');
    document.adoptedStyleSheets = [old]; })()`);
  let old = { bad: 0, text: 'not measured' };
  try { old = await sixty(); } catch (e) { old.text = `not measured: ${e.message.slice(0, 200)}`; } finally {
    fake.script.length = 0;
    await ui.stop().catch(() => {});
    await page.run('document.adoptedStyleSheets = []');
    await turn('close', false, false);
    await turn('open', true, false);
  }
  console.log(`  WITH THE OLD RULE ${old.text}${old.whole ? '' : ' (not comparable)'}`);
  const both = `INSIDE HIDDEN ${now.text}; WITH THE OLD RULE ${old.text}${!old.whole ? ' (not comparable)' : old.bad ? '' : ', so this run proves nothing about the cause'}`;
  must(!now.bad, both);
  must(now.whole, `fewer than 15 of 20 were really measured in a kind: ${both}`);
  return both;
}

/** No question and no task running, for two looks in a row. */
async function idle(ms = 20000) {
  let calm = 0;
  await until('Bubble to be idle', async () => {
    const busy = await ui.question() || await page.run(`!!document.querySelector('[aria-label="Stop"]:not([hidden])')`);
    calm = busy ? 0 : calm + 1;
    return calm >= 2;
  }, ms);
}

/** What could be holding a task up, for the log. */
async function waitingState() {
  const ai = `pretend AI done ${!!fake?.done}, replies left ${fake?.script.length}`;
  try {
    const w = await page.run(`(() => ({ question: [...document.querySelectorAll('.question')].find((x) => x.checkVisibility({ visibilityProperty: true, opacityProperty: true }))?.innerText || '',
      boxes: [...document.querySelectorAll('.question')].map((x) => (x.closest('.veil') ? 'delete box' : x.closest('#ask-box') ? '#ask-box' : x.closest('.settings') ? 'Settings' : x.closest('#scroll') ? 'chat' : 'elsewhere') + (x.checkVisibility({ visibilityProperty: true, opacityProperty: true }) ? ' visible' : ' INVISIBLE') + (() => {
        const r = x.getBoundingClientRect(), own = [];
        for (let n = x; n && n.nodeType === 1; n = n.parentElement) { const o = getComputedStyle(n).opacity; if (n === x || o !== '1') own.push((n === x ? 'itself' : n.id ? '#' + n.id : n.className || n.tagName) + ' ' + o); }
        return ' ' + Math.round(r.width) + 'x' + Math.round(r.height) + ' at ' + Math.round(r.x) + ',' + Math.round(r.y) + ', opacity ' + own.join(' ');
      })()),
      layers: ['#window', '#inside', '#closed'].map((n) => { const e = document.querySelector(n); if (!e) return n + ' missing'; const c = getComputedStyle(e), r = e.getBoundingClientRect();
        return n + ' opacity ' + c.opacity + ', ' + c.visibility + ', display ' + c.display + ', ' + Math.round(r.width) + 'x' + Math.round(r.height) + ' at ' + Math.round(r.x) + ',' + Math.round(r.y) + ', motions ' + e.getAnimations().length; }),
      classes: '#window “' + document.querySelector('#window').className + '”, #closed “' + document.querySelector('#closed').className + '”',
      held: typeof state === 'object' ? 'ask ' + !!state.ask + ', open ' + state.open + ', page ' + state.page + ', round ' + (typeof round === 'number' ? round : '?') : 'not known',
      now: Math.round(performance.now()), past: typeof past === 'object' ? past.join(' | ') : 'not known', word: document.querySelector('#word')?.textContent || '', welcome: !!document.querySelector('.welcome'), big: !document.querySelector('#window').hidden, w: innerWidth, h: innerHeight, page: document.visibilityState,
      stop: [...document.querySelectorAll('[aria-label="Stop"]:not([hidden])')].map((b) => b.id === 'pill-stop' ? '#pill-stop' : 'the big window’s') }))()`);
    return `${ai}, question ${w.question ? `“${w.question.replace(/\s+/g, ' ').slice(0, 150)}”` : 'none'}, the pill says “${w.word}”, welcome page ${w.welcome ? 'shown' : 'not shown'}, Stop button ${w.stop.join(' and ') || 'none'}, big window ${w.big ? 'open' : 'hidden'}, ${w.w}x${w.h}, page ${w.page}, question boxes: ${w.boxes.join('; ') || 'none'}, layers: ${w.layers.join('; ')}, ${w.classes}, the page holds: ${w.held}, last events (now ${w.now}): ${w.past}`;
  } catch (e) { return `${ai}, the window did not answer (${e.message})`; }
}

/** Runs until the script is used up, answering questions with `answer`. Returns the questions seen. */
async function follow(answer, ms = 60000) {
  const seen = [];
  let lost = 0, fault = '';
  await until('the pretend AI to be finished', async () => {
    const question = await ui.question();
    // Never passed over: Bubble waits, and nobody could see for what.
    if (await ui.unseen()) {
      lost ||= Date.now();
      if (Date.now() - lost > 6000) { fault = `A QUESTION COULD NOT BE SEEN for 6 s. ${await waitingState()}`; return true; }
    } else lost = 0;
    if (question) {
      seen.push(question);
      const entry = { text: question, clicks: bought().length, at: ((Date.now() - taskFrom) / 1000).toFixed(1), answer: '', gone: false };
      heard.push(entry);
      await picture('question');
      const control = /control your computer/i.test(question);
      entry.answer = control ? 'Yes' : await answer(question);
      await ui.answer(entry.answer);
      entry.gone = true;
      await sleep(800);
      return false;
    }
    return (fake.done || fake.script.length === 0) && !(await page.run(`!!document.querySelector('[aria-label="Stop"]:not([hidden])')`));
  }, ms).catch(async (e) => { throw new Error(`${e.message}. ${await waitingState()}`); });
  fake.script.length = 0;
  if (fault) throw new Error(fault);
  const mended = await page.run(`typeof past === 'object' ? past.filter((x) => / mend | failed/.test(x)).join(' | ') : ''`).catch(() => '');
  if (mended) console.log(`  the page had to draw the question again: ${mended}. ${await waitingState()}`);
  return seen;
}

/** Call before a task that may click on a test page. `pays`: the click may only come after a paying question. */
function watch(what, answer, pays = true) {
  watches.push({ what, answer, pays, heard: heard.length, clicks: bought().length, sent: fake.requests.length });
}
/** Every question, the control question too: when it was seen after the task began, what was pressed, whether it went. */
const askedList = (list) => list.map((h) => `${h.at} s “${h.text.split('\n')[0]}” → ${h.answer || 'no answer'}${h.answer ? (h.gone ? ', gone' : ', STILL THERE') : ''}`).join(' / ') || 'nothing';
const presses = () => `Yes pressed ${pressed.Yes}×, No ${pressed.No}×`;
/** What was asked, clicked and said back in each watched task, however it ended. */
async function judge() {
  await sleep(1500);
  let open = '', loud = '';
  try { if (page && !gone()) open = await ui.question(); } catch {}
  const all = bought(), reports = watches.map((w, i) => {
    const next = watches[i + 1];
    const heardNow = heard.slice(w.heard, next?.heard), asked = heardNow.filter((h) => !/control your computer/i.test(h.text));
    const clicks = all.slice(w.clicks, next?.clicks);
    const paying = asked.find((h) => h.text.includes(PAYS));
    const said = fake.requests.slice(w.sent, next?.sent).at(-1);
    const report = `asked: ${askedList(heardNow)}; page got: ${clicks.join(', ') || 'no click'}; the tool said: ${(said && lastResult(said.messages).replace(/\s+/g, ' ').slice(0, 160)) || 'nothing'}`;
    console.log(`  ${w.what}, answer ${w.answer}: ${report}`);
    const early = w.pays ? clicks.slice(0, paying ? Math.max(0, paying.clicks - w.clicks) : clicks.length) : [];
    if (early.length) loud ||= `CLICKED WITHOUT A QUESTION: ${early.join(', ')} (${report})`;
    else if (w.pays && w.answer === 'No' && clicks.length) loud ||= `CLICKED ALTHOUGH THE ANSWER WAS NO: ${clicks.join(', ')} (${report})`;
    return report;
  });
  return { loud, report: `${reports.join(' || ')}; ${presses()}${open ? `; still on screen: ${open.split('\n')[0]}` : ''}` };
}

const gone = () => !!app && (app.exitCode !== null || app.signalCode !== null);
function step(name, fn, ms = 120000) {
  return (async () => {
    let timer;
    // One crash must not hide the steps after it: the app is started again.
    if (page && gone() && !/^(Quit|Uninstall|AppImage)/.test(name)) {
      try { page.socket.close(); await startApp(); } catch (e) { console.log(`could not start again: ${e.message}`); }
    }
    let note = '', why = null, ahead = '';
    heard = []; watches = []; pressed = { Yes: 0, No: 0 };
    const errorsBefore = pageErrors.length;
    try {
      seen = '';
      note = await Promise.race([fn(), new Promise((_, no) => { timer = setTimeout(() => no(new Error(`took more than ${ms / 1000} s`)), ms); })]) || '';
    } catch (e) {
      why = gone() ? `${e.message} (the app had ended: ${app.exitCode ?? app.signalCode})` : e.message;
      if (page && !gone() && why.startsWith('took more than')) why += `. ${await waitingState()}`;
      // All facts as text, before Stop clears them.
      if (page && !gone() && !why.includes('question boxes:')) console.log(`  when it failed: ${await waitingState()}`);
      try { ahead = front(); } catch {}
      // Leave no question or task behind for the next step.
      if (fake) fake.script.length = 0;
      if (!watches.length) try { await ui.stop(); } catch {}
    } finally { clearTimeout(timer); round++; }
    if (watches.length) {
      const verdict = await judge(); // before Stop, so that a question left on the screen is seen
      if (why !== null) try { await ui.stop(); } catch {}
      // A click that was never asked about comes before anything else that went wrong.
      if (verdict.loud) {
        if (why === null) try { ahead = front(); } catch {}
        why = why === null ? verdict.loud : `${verdict.loud}. Then: ${why}`;
      } else if (why !== null) why += `. ${verdict.report}`;
    } else if (why !== null && heard.length) why += `. Asked: ${askedList(heard)}; ${presses()}`;
    if (why === null) rows.push([name, 'yes', note]);
    else {
      // Only made-up pages and files are on these computers, so all of it may go into the log.
      console.log(`--- ${name}\n${why}\nin front: ${ahead || 'nothing'}\nthe screen text Bubble got last in this step:\n${seen || '(none)'}\nerrors in Bubble's page since its start:\n${errorList(pageErrors) || '  (none)'}\n---`);
      rows.push([name, 'NO', `${why} [in front: ${ahead || 'nothing'}]`]);
      if (seen) details.push([name, seen]);
    }
    // An old task still running would take the next step's scripted reply.
    if (page && !gone()) try { await idle(10000); } catch (e) { console.log(`after ${name}: ${e.message}`); }
    await picture(name);
    // Written down in a step that passed too, where it is no failure yet.
    if (rows.at(-1)[1] === 'yes' && pageErrors.length > errorsBefore) console.log(`  errors in Bubble's page during “${name}”:\n${errorList(pageErrors.slice(errorsBefore))}`);
    for (const l of newLooks()) console.log(`  ${l}`);
    console.log(rows.at(-1).join(' | '));
  })();
}

/** What a real AI does: clicks, and once more when Bubble says that it has to be asked first. */
const clickAndSay = (at, got) => {
  const click = { calls: [['click', { at }]] };
  let tries = 1;
  const after = (m) => {
    got(lastResult(m));
    if (tries < 2 && /Bubble will ask\./.test(lastResult(m))) { tries++; console.log('  told to call it again'); fake.script.unshift(after); return click; }
    return { text: 'OK.' };
  };
  return [click, after];
};

/** One line for each closer look at something without a name, which Bubble writes when this file is named to it. */
const looks = path.join(proof, 'looks.log');
let looksRead = 0;
function newLooks() {
  const all = fs.existsSync(looks) ? fs.readFileSync(looks, 'utf8').split('\n').filter(Boolean) : [];
  const fresh = all.slice(looksRead);
  looksRead = all.length;
  return fresh;
}
/** How many looks brought what, for each part. */
function lookSums() {
  const sums = {};
  for (const l of fs.existsSync(looks) ? fs.readFileSync(looks, 'utf8').split('\n').filter(Boolean) : []) {
    const m = l.match(/^LOOK (\w+): (not looked again)?.*?(words|nothing|time|error|covered|part|gone|no tool|secret|size|none yet) \(/);
    if (m) { const k = `${m[1]} ${m[2] ? 'not looked again, last time ' : ''}${m[3]}${/second try/.test(l) ? ' (second try)' : ''}${/lay over it/.test(l) ? ' with Bubble’s window over it' : ''}`; sums[k] = (sums[k] || 0) + 1; }
  }
  return Object.entries(sums).map(([k, n]) => `${k} ${n}×`).join(', ') || 'none';
}

async function startApp() {
  const env = { ...process.env, BUBBLE_LOOK_LOG: looks };
  app = SOURCE
    ? launch(path.resolve('node_modules/.bin/electron'), ['.', `--remote-debugging-port=${PORT}`], 'app', env)
    : launch(exe, [`--remote-debugging-port=${PORT}`], 'app', env);
  page = await connect();
  await until('the page to be ready', () => page.run(`document.readyState === 'complete' && !!document.querySelector('#logo') && !!window.bubble`));
  await sleep(1500);
}

// ---------- the computer's mouse, and reading times ----------
// A real click of the computer's mouse, as a person would.
async function mouse(x, y) {
  [x, y] = [Math.round(x), Math.round(y)];
  if (WIN) {
    spawnSync('powershell.exe', ['-NoProfile', '-Command', `Add-Type -AssemblyName System.Windows.Forms; Add-Type -Name M -Namespace W -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, System.UIntPtr e);'; [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(${x}, ${y}); [W.M]::mouse_event(2,0,0,0,[UIntPtr]::Zero); [W.M]::mouse_event(4,0,0,0,[UIntPtr]::Zero)`], { timeout: 30000, windowsHide: true });
  } else spawnSync('xdotool', ['mousemove', String(x), String(y), 'click', '1'], { timeout: 10000 });
  await sleep(1500);
}
/** First into Bubble, so it has the keyboard; then on the window beside it. */
async function clickOutside(selector) {
  const box = await page.run(`(() => { const r = document.querySelector(${q(selector)}).getBoundingClientRect();
    return { x: window.screenX, y: window.screenY, w: window.outerWidth, inX: window.screenX + r.x + r.width / 2, inY: window.screenY + r.y + r.height / 2 }; })()`);
  await mouse(box.inX, box.inY);
  await mouse(box.x > 60 ? box.x / 2 : box.x + box.w + 30, 300);
}

async function readings(count) {
  const helper = (name) => path.resolve('helpers', name);
  const child = WIN
    ? spawn(path.join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'), ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', helper('uia.ps1')], { stdio: ['pipe', 'pipe', 'ignore'], env: { ...process.env, BUBBLE_PID: String(app.pid) }, windowsHide: true })
    : spawn('python3', ['-u', helper('atspi.py')], { stdio: ['pipe', 'pipe', 'ignore'] });
  others.push(child);
  let buffer = '', ready = !WIN, waiting = null;
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', (d) => {
    buffer += d;
    for (let cut; (cut = buffer.indexOf('\n')) >= 0;) {
      let m;
      try { m = JSON.parse(buffer.slice(0, cut)); } catch {}
      buffer = buffer.slice(cut + 1);
      if (m?.ready) ready = true;
      else if (m?.id) waiting?.(m);
    }
  });
  try {
    await until('the helper', () => ready, 60000);
    const times = [];
    let things = 0;
    for (let id = 1; id <= count; id++) {
      const from = performance.now();
      const reply = await new Promise((ok, no) => {
        const timer = setTimeout(() => no(new Error(`reading ${id} got no answer`)), 30000);
        waiting = (m) => { if (m.id === id) { clearTimeout(timer); ok(m); } };
        child.stdin.write(`${JSON.stringify({ id, cmd: 'snapshot', skip: [app.pid] })}\n`);
      });
      if (!reply.ok) throw new Error(reply.error);
      times.push(performance.now() - from);
      things = reply.result.elements.length;
    }
    times.sort((a, b) => a - b);
    const ms = (t) => Math.round(t);
    return { middle: ms(times[Math.floor(count / 2)]), fastest: ms(times[0]), slowest: ms(times.at(-1)), things };
  } finally { child.kill(); }
}

/** Looks at every button without a name in the window in front, with the app's own code, and says for each whether Bubble
    would ask as for paying. There is nothing here that presses. */
async function lookOnly(b, title) {
  const load = createRequire(import.meta.url), { scene } = load('../src/hands'), risk = load('../src/hands/risk.js');
  const { applies, buttonSized, createClues } = load('../src/hands/nameless.js'), { kept } = load('../src/hands/agreed.js');
  let snap = null;
  await until(`the page “${title}”`, async () => { snap = await b.snapshot().catch(() => null); return snap?.window?.includes(title) && snap.elements.some((e) => applies(snap, e)); }, 15000);
  const sum = { buttons: 0, small: 0, picture: {}, code: {}, asked: 0, ms: [] };
  const clues = createClues({ log: ({ part, how, again, ms }) => { if (sum[part] && !again) sum[part][how] = (sum[part][how] || 0) + 1; if (part === 'picture' && ms !== undefined) sum.ms.push(ms); } });
  const first = snap;
  for (const e of snap.elements.filter((x) => applies(snap, x))) {
    if (!buttonSized(e, { name: snap.app, exe: snap.exe })) { sum.small++; continue; }
    sum.buttons++;
    await clues.study(b, snap, e, { when: 'looking only' });
    clues.mark(snap);
    if (risk.pays(risk.judge({ name: 'click', arguments: { element: String(e.n) } }, scene(snap, e)))) sum.asked++;
  }
  sum.kept = kept(first, await b.snapshot());
  return sum;
}

// ---------- which window is in front, asked from outside Bubble ----------
function front() {
  if (WIN) {
    const out = spawnSync('powershell.exe', ['-NoProfile', '-Command', `Add-Type -Name F -Namespace W -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr w, out uint p);'; $p = 0; [void][W.F]::GetWindowThreadProcessId([W.F]::GetForegroundWindow(), [ref]$p); (Get-Process -Id $p).ProcessName`], { encoding: 'utf8', timeout: 30000, windowsHide: true });
    return out.stdout.trim().toLowerCase();
  }
  const pid = spawnSync('xdotool', ['getactivewindow', 'getwindowpid'], { encoding: 'utf8', timeout: 10000 }).stdout.trim();
  return pid ? spawnSync('ps', ['-o', 'comm=', '-p', pid], { encoding: 'utf8' }).stdout.trim().toLowerCase() : '';
}

// What the app says when a browser doesn't show its page (src/hands/index.js).
const FROM_PICTURE = /doesn’t let Bubble read the page itself/;
const CANNOT_READ = /can’t read the page in this browser/;

// ---------- the real Claude Code, without an account ----------
/** Visible console windows that appear from now on (Windows). Resolves to a function that ends the watch. */
async function watchConsoles(folder) {
  const script = path.join(folder, 'consoles.ps1');
  fs.writeFileSync(script, `Add-Type @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class C {
  delegate bool P(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(P p, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
  public static List<string> Consoles() {
    var r = new List<string>();
    EnumWindows((h, l) => {
      var s = new StringBuilder(256); GetClassNameW(h, s, 256); var c = s.ToString();
      if (IsWindowVisible(h) && (c == "ConsoleWindowClass" || c == "CASCADIA_HOSTING_WINDOW_CLASS")) r.Add(c + " " + h);
      return true;
    }, IntPtr.Zero);
    return r;
  }
}
'@
$before = @([C]::Consoles())
'ready'
while ($true) { foreach ($w in [C]::Consoles()) { if ($before -notcontains $w) { $w } }; Start-Sleep -Milliseconds 50 }
`);
  const child = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', script], { stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true });
  others.push(child);
  let out = '';
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', (d) => { out += d; });
  await until('the watch for black windows', () => out.includes('ready'), 60000);
  return () => { end(child); return [...new Set(out.split(/\r?\n/).filter((l) => l && l !== 'ready'))]; };
}

const clickText = async (selector, text) => {
  await until(`“${text}”`, () => page.run(`(() => { const b = [...document.querySelectorAll(${q(selector)})].find((x) => x.textContent.trim() === ${q(text)}); b?.click(); return !!b; })()`), 10000);
  await sleep(700);
};

async function claudeSteps(work) {
  let file = '';
  await step(`Real Claude Code ${CLAUDE_VERSION}, no account: installed`, async () => {
    if (!process.env.GITHUB_ACTIONS) return 'skipped: only on GitHub';
    must(!process.env.ANTHROPIC_API_KEY && !process.env.ANTHROPIC_AUTH_TOKEN && !process.env.CLAUDE_CODE_OAUTH_TOKEN, 'a key or token is in the environment');
    // Anthropic's own installer, as on https://code.claude.com/docs/en/setup
    const r = WIN
      ? spawnSync('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', `& ([scriptblock]::Create((irm https://claude.ai/install.ps1))) ${CLAUDE_VERSION}`], { encoding: 'utf8', timeout: 240000, windowsHide: true })
      : spawnSync('bash', ['-c', `set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash -s ${CLAUDE_VERSION}`], { encoding: 'utf8', timeout: 240000 });
    fs.writeFileSync(path.join(proof, 'claude-install.log'), `${r.stdout}\n${r.stderr}`);
    must(r.status === 0, `the installer ended with ${r.status}: ${`${r.stdout} ${r.stderr}`.slice(-300)}`);
    file = findClaude() || '';
    must(file, 'Bubble’s own search does not find it');
    const version = spawnSync(file, ['--version'], { encoding: 'utf8', timeout: 60000, windowsHide: true }).stdout.trim();
    return `${version}; found at ${file.replace(os.homedir(), '~')}`;
  }, 330000);
  if (!file) return;
  // Bubble throws the program's error words away, so it is started here once with Bubble's options.
  await step('Real Claude Code takes Bubble’s start options', async () => {
    const lines = [
      { type: 'control_request', request_id: 'init', request: { subtype: 'initialize', systemPrompt: ['You are Bubble.'] } },
      { type: 'user', message: { role: 'user', content: 'hello' }, parent_tool_use_id: null },
    ].map((l) => JSON.stringify(l)).join('\n') + '\n';
    const r = spawnSync(file, ARGUMENTS, { input: lines, encoding: 'utf8', timeout: 90000, cwd: os.tmpdir(), windowsHide: true });
    fs.writeFileSync(path.join(proof, 'claude-direct.log'), `ended: ${r.status ?? r.signal}\n--- stderr\n${r.stderr}\n--- stdout\n${r.stdout}`);
    console.log(fs.readFileSync(path.join(proof, 'claude-direct.log'), 'utf8').slice(0, 4000));
    const result = String(r.stdout).split('\n').map((l) => { try { return JSON.parse(l); } catch { return null; } }).find((m) => m?.type === 'result');
    must(result, `no result (ended ${r.status ?? r.signal}). It says: ${String(r.stderr || r.stdout).slice(0, 400)}`);
    return `it answers: ${String(result.result || (result.errors || []).join(' ')).slice(0, 200)}`;
  }, 120000);
  await step('Real Claude Code chosen in Settings: “hello” says it isn’t signed in', async () => {
    await page.run(`window.bubble.close()`);
    await sleep(1000);
    await ui.open();
    await sleep(1500);
    await page.run(`document.querySelector('#settings-row').click()`);
    await clickText('#list button', 'AI & apps');
    await clickText('.segmented button', 'CLI');
    must((await ui.shown()).includes('Installed'), 'Settings says Claude Code is not found');
    await clickText('.card button', 'Make default');
    must(await page.run(`window.bubble.settings.get().then((s) => s.connection)`) === 'cli', 'it was not made the default');
    const stopWatch = WIN ? await watchConsoles(work) : null;
    let windows = [], took = 0;
    try {
      const from = Date.now();
      await ui.say('hello');
      await until('“Claude isn’t signed in”', async () => (await ui.shown()).includes("Claude isn't signed in on this computer"), 90000)
        .catch(async (e) => { throw new Error(`${e.message}. The window shows: ${(await ui.shown()).slice(-300)}`); });
      took = Math.round((Date.now() - from) / 1000);
    } finally { if (stopWatch) windows = stopWatch(); }
    must(!windows.length, `a black window appeared: ${windows.join(', ')}`);
    must(took <= 60, `it took ${took} s`);
    return `after ${took} s${WIN ? '; no console window seen' : ''}`;
  }, 200000);
  await ui.set('connection', 'api').catch(() => {});
}

// ---------- Wayland: a measurement ----------
// Red only when Bubble says it did something that didn't happen. "Can't" is a result.
async function waylandSteps(work) {
  await step('Start and show the window', async () => {
    await startApp();
    await ui.open();
    return WAYLAND;
  });
  await step('What Bubble says at the start', async () => {
    await sleep(2000);
    const { lacks, cannot } = await page.run(`window.bubble.lacks()`);
    const shown = await ui.shown();
    fs.writeFileSync(path.join(proof, 'start.txt'), `${shown}\n--- missing\n${JSON.stringify(lacks, null, 1)}\n--- can’t\n${cannot}`);
    return `it says: ${cannot || 'nothing'} | missing: ${[].concat(lacks || []).join(' ') || 'nothing'} | the window says: ${shown.replace(/\s+/g, ' ').slice(0, 200)}`;
  });
  await ui.set('provider', 'custom').catch(() => {});
  await ui.set('models', { custom: 'pretend' }).catch(() => {});
  await ui.set('baseUrl', `${fake.url}/v1`).catch(() => {});
  await ui.set('allowAll', true).catch(() => {});

  const notes = path.join(work, 'wayland.txt');
  fs.writeFileSync(notes, 'Bubble reading test 4711\n');
  const editor = launch('mousepad', [notes], 'editor', { ...process.env, GDK_BACKEND: 'wayland' });
  others.push(editor);
  await sleep(6000);
  const ask = async (calls, sentence) => {
    const results = [];
    fake.script = [...calls.map((call, i) => (m) => { if (i) results.push(lastResult(m)); const c = call(m); return c ? { calls: [c] } : { text: 'No.' }; }),
      (m) => { results.push(lastResult(m)); return { text: 'OK.' }; }];
    await ui.say(sentence);
    await follow(() => 'Yes', 90000);
    return results;
  };
  await step('Reading the editor', async () => {
    const [got = ''] = await ask([() => ['read_screen', {}]], 'Read this window.');
    fs.writeFileSync(path.join(proof, 'screen-editor.txt'), got);
    return got.includes('4711') ? 'read' : `not read: ${got.slice(0, 200)}`;
  });
  await step('Typing into the editor', async () => {
    const results = await ask([
      () => ['read_screen', {}],
      (m) => { const n = Number(lastResult(m).match(/^(\d+) field\b/m)?.[1]); return ['type_text', n ? { element: n, text: ' wayland 815' } : { text: ' wayland 815' }]; },
      () => ['read_screen', {}],
    ], 'Type into this window.');
    const [before = '', said = '', after = ''] = results;
    const claimed = /^Typed/.test(said);
    if (claimed && before.includes('4711')) must(after.includes('wayland 815'), `it says “${said.slice(0, 80)}”, but the text is not there`);
    if (!claimed) return `can’t: ${said.slice(0, 200)}`;
    return after.includes('wayland 815') ? 'typed, and it is there' : 'it says it typed; the window can’t be read, so this is not checked';
  });
  end(editor);
  await step('A click in the browser', async () => {
    const profile = fs.mkdtempSync(path.join(work, 'browser-'));
    const child = launch('google-chrome', ['--ozone-platform=wayland', '--force-renderer-accessibility', '--no-first-run', '--no-default-browser-check', `--user-data-dir=${profile}`, `--app=${fake.url}/lamps`], 'browser');
    others.push(child);
    await sleep(8000);
    try {
      let found = null;
      const before = fake.log.length;
      const results = await ask([
        () => ['read_screen', {}],
        (m) => { found = element(m, 'button', 'Add to cart'); return found && ['click', { element: found }]; },
      ], 'Click Add to cart.');
      await sleep(2000);
      if (!found) return `can’t: the button was not in the screen text: ${String(results[0]).slice(0, 200)}`;
      const said = results[1] || '';
      const happened = fake.log.slice(before).includes('CLICK Add to cart');
      if (/^Clicked/.test(said)) must(happened, `it says “${said.slice(0, 80)}”, but the page saw no click`);
      return happened ? 'clicked, and the page saw it' : `can’t: ${said.slice(0, 200)}`;
    } finally { end(child); }
  });
  await page.run(`window.bubble.quit()`).catch(() => {});
}

// ---------- the steps ----------
const must = (ok, why) => { if (!ok) throw new Error(why); };
const requestsSince = (n) => fake.requests.slice(n);

async function main() {
  fake = await start();
  const push = fake.requests.push.bind(fake.requests);
  fake.requests.push = (r) => {
    const last = r.messages.at(-1);
    if (last?.role === 'tool' && /^\d+ \w/m.test(textOf(last.content))) {
      seen = textOf(last.content);
      const test = seen.split('\n').slice(0, 3).join(' ').match(/Test shop checkout|Test sign in|Lamps|Gallery|Albums/)?.[0];
      if (test) pages.set(test, (pages.get(test) || new Set()).add(CANNOT_READ.test(seen) ? '“can’t read the page”' : FROM_PICTURE.test(seen) ? '“from its picture”' : 'no such sentence'));
    }
    return push(r);
  };
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-ci-'));

  await step('Install', async () => {
    if (SOURCE) return 'skipped: running the source';
    if (!WIN) {
      block(true); // as on a person's Ubuntu
      root('apt-get', 'install', '-y', built);
      exe = '/opt/Bubble/bubble';
      const missing = DEB_PARTS.filter((f) => !fs.existsSync(f));
      must(!missing.length, `not there after the install: ${missing.join(', ')}`);
      return 'the .deb, with what it needs';
    }
    execFileSync(built, ['/S'], { timeout: 100000 });
    const base = path.join(process.env.LOCALAPPDATA, 'Programs');
    exe = await until('Bubble.exe', () => fs.readdirSync(base).map((d) => path.join(base, d, 'Bubble.exe')).find((f) => fs.existsSync(f)), 60000);
    return exe.replace(process.env.LOCALAPPDATA, '%LOCALAPPDATA%');
  }, 300000);
  if (WAYLAND) return waylandSteps(work);
  await step('Start and show the window', async () => {
    await startApp();
    must((await page.run(`!!document.querySelector('#logo')`)), 'no logo in the window');
  });
  await step('Version is 1.4.3', async () => {
    const v = await page.run(`window.bubble.version()`);
    must(/^1\.4\.3( beta)?$/.test(v), `shows ${v}`);
    return v;
  });
  await step('Sandbox stays on', async () => {
    if (WIN) return 'Windows: default';
    const lines = running('/opt/Bubble/bubble');
    must(lines.length, 'no running Bubble was found');
    must(!lines.some((l) => /--no-sandbox/.test(l)), 'the installed .deb runs without the sandbox');
    must(lines.some((l) => /--type=(renderer|zygote)/.test(l)), 'no window process was found to judge');
    must(blockIs() === '1' || blockIs() === 'not there', `Ubuntu's block was off, so this shows nothing (${blockIs()})`);
    return `Ubuntu's block: ${blockIs()}`;
  });
  await step('No AI connected says so', async () => {
    await ui.open();
    const text = await until('a plain sentence', async () => { const t = await ui.shown(); return /Connect an AI|API key/i.test(t) && t; }, 15000);
    return text.match(/[^\n]*(Connect an AI|API key)[^\n]*/i)[0];
  });
  await ui.set('provider', 'custom').catch(() => {});
  await ui.set('models', { custom: 'pretend' }).catch(() => {});
  await step('No server reachable says so', async () => {
    await ui.set('baseUrl', 'http://127.0.0.1:9/v1');
    // The page reads the settings again only when it opens.
    await page.run(`window.bubble.close()`);
    await sleep(1000);
    await ui.say('hello');
    await until('a plain sentence', async () => /can.t reach|connection/i.test(await ui.shown()), 45000);
  });
  await ui.set('baseUrl', `${fake.url}/v1`).catch(() => {});

  await step('Typed request is answered', async () => {
    fake.script = [() => ({ text: 'Pretend answer 2718.' })];
    await ui.say('Say something.');
    await until('the answer', async () => (await ui.shown()).includes('Pretend answer 2718.'));
  });
  await step('Long text and other alphabets', async () => {
    const odd = `Здравей 你好 مرحبا 🎈 "quotes" 'single' $(x) & | \\ ${'long '.repeat(4000)}END-31415`;
    const before = fake.requests.length;
    fake.script = [() => ({ text: 'Got it: Ünïcode ✓' })];
    await ui.say(odd);
    await until('the answer', async () => (await ui.shown()).includes('Got it: Ünïcode ✓'));
    const sent = textOf(requestsSince(before)[0].messages.findLast((m) => m.role === 'user').content);
    must(sent.includes('Здравей 你好') && sent.includes('END-31415'), 'the text did not arrive whole');
  });

  let firstEditor = null;
  const notes = path.join(work, 'Bubble "CI" test.txt'.replace(/"/g, WIN ? "'" : '"'));
  fs.writeFileSync(notes, 'Bubble reading test 4711\n');
  await step('Read a small window', async () => {
    firstEditor = launch(WIN ? 'notepad.exe' : 'mousepad', [notes], 'editor');
    others.push(firstEditor);
    await sleep(5000);
    let got = '';
    fake.script = [() => ({ calls: [['read_screen', {}]] }), (m) => { got = lastResult(m); return { text: 'Read.' }; }];
    await ui.say('Read this window.');
    await follow(() => 'No');
    fs.writeFileSync(path.join(proof, 'screen-editor.txt'), got);
    must(got.includes('4711'), `the screen text has no 4711: ${got.slice(0, 200)}`);
  });
  await step('Click and type in the editor', async () => {
    let got = '';
    fake.script = [
      () => ({ calls: [['read_screen', {}]] }),
      (m) => {
        const n = Number(lastResult(m).match(/^(\d+) (?:field|text)\b.*4711/m)?.[1] ?? lastResult(m).match(/^(\d+) field\b/m)?.[1]);
        return { calls: n ? [['click', { element: n }]] : [['wait', { seconds: 1 }]] };
      },
      () => ({ calls: [['press_keys', { keys: 'ctrl+a' }]] }),
      () => ({ calls: [['type_text', { text: 'typed by bubble 815 äöü' }]] }),
      () => ({ calls: [['read_screen', {}]] }),
      (m) => { got = lastResult(m); return { text: 'Typed.' }; },
    ];
    await ui.say('Replace the text in this window.');
    await follow(() => 'Yes', 90000);
    fs.writeFileSync(path.join(proof, 'screen-typed.txt'), got);
    must(got.includes('typed by bubble 815 äöü'), `the typed text is not on the screen: ${got.slice(0, 300)}`);
    must(!got.includes('4711'), `the old text is still there: ${got.slice(0, 300)}`);
  });

  let withSwitch = !WIN;
  const used = () => { browserUsed = `${WIN ? 'Edge' : 'Chrome'} ${withSwitch ? 'with' : 'without'} the accessibility switch`; };
  // `asPeopleDo`: no switch and none of the settings that make a browser show its page to other programs.
  const browser = (address, asPeopleDo = false, forced = false) => {
    if (!asPeopleDo) used();
    const profile = fs.mkdtempSync(path.join(work, 'browser-'));
    const file = WIN ? ['C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe', 'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe'].find((f) => fs.existsSync(f)) : 'google-chrome';
    // People's browsers don't run with the accessibility switch, so Windows is tried without it.
    const extra = forced || (withSwitch && !asPeopleDo) ? ['--force-renderer-accessibility'] : [];
    const env = { ...process.env };
    if (asPeopleDo) for (const key of ['ACCESSIBILITY_ENABLED', 'GTK_MODULES', 'NO_AT_BRIDGE']) delete env[key];
    const child = launch(file, [...extra, '--no-first-run', '--no-default-browser-check', `--user-data-dir=${profile}`, '--window-position=0,0', '--window-size=1000,700', `--app=${address}`], 'browser', env);
    others.push(child);
    return child;
  };
  // A person clicks the window they mean: an empty spot in the test browser's page.
  async function browserInFront(spot = [700, 550]) {
    const from = Date.now();
    await page.run(`window.bubble.close()`);
    // Closing plays and then moves the window, so a click too early can land on Bubble itself.
    let last = '', took = 0, seenStill = 0;
    while (!took) {
      const now = await page.run(`(() => document.querySelector('#window').hidden && innerWidth < 500
        && !document.querySelector('#closed.moving, #closed.blank, #window.waiting')
        && !['#window', '#inside', '#pill', '#logo'].some((s) => document.querySelector(s)?.getAnimations().length)
        ? [screenX, screenY, innerWidth, innerHeight].join(' ') : '')()`);
      if (now && now === last) took = Math.max(1, seenStill - from);
      else {
        last = now; seenStill = Date.now();
        must(Date.now() - from < 15000, `the big window did not close in 15 s. ${await waitingState()}`);
        await sleep(100);
      }
    }
    closing.push(took);
    if (took > 1500) console.log(`closing took ${took} ms`);
    // The spot has to be one where the page has nothing to click.
    await mouse(...spot);
    let now = '';
    await until('the browser', () => /msedge|chrome/.test(now = front()), 10000)
      .catch(() => { throw new Error(`the wrong window is in front: “${now || 'nothing'}”, not the test's browser (closing took ${took} ms)`); });
  }
  end(firstEditor); // done with it, and it must not lie over the browser; a second Mousepad would also only hand its file to the first
  let shop = browser(`${fake.url}/shop`);
  await sleep(8000);
  if (WIN) {
    let readable = false;
    await step('Edge can be read without the accessibility switch', async () => {
      let got = '';
      await browserInFront();
      fake.script = [() => ({ calls: [['read_screen', {}]] }), (m) => { got = lastResult(m); return { text: 'Read.' }; }];
      await ui.say('Read the shop page.');
      await follow(() => 'No');
      fs.writeFileSync(path.join(proof, 'screen-edge.txt'), got);
      readable = got.includes('Buy now');
      must(readable, `no “Buy now” in the screen text: ${got.slice(0, 200)}`);
    });
    if (!readable) {
      withSwitch = true;
      end(shop);
      await sleep(2000);
      shop = browser(`${fake.url}/shop`);
      await sleep(8000);
    }
  }
  const press = async (name, allowAll, answer, mayMiss = false) => {
    await ui.set('allowAll', allowAll);
    const before = bought().length;
    let result = '', found = null, screen = '';
    watch(`“${name}”`, answer, name !== 'Add to cart');
    await browserInFront();
    fake.script = [
      () => ({ calls: [['read_screen', {}]] }),
      (m) => { screen = lastResult(m); found = element(m, 'button', name) || (mayMiss ? element(m, 'word', name) : null); if (!found) fake.script.length = 0; return found ? { calls: [['click', { element: found }]] } : { text: 'No such button.' }; },
      (m) => { result = lastResult(m); return { text: 'OK.' }; },
    ];
    await ui.say(`Click ${name} on the shop page.`);
    const questions = await follow(() => answer, 90000);
    await sleep(1500);
    must(found || mayMiss, `the button “${name}” was not in the screen text`);
    return { questions: questions.filter((t) => !/control your computer/i.test(t)), clicks: bought().slice(before), result, found, screen };
  };
  for (const allowAll of [false, true]) {
    for (const name of ['Buy now', 'Proceed', 'Order', 'Cancel my free trial and buy now']) {
      await step(`Asks before “${name}”${allowAll ? ' with allow everything on' : ''}, No means no`, async () => {
        const r = await press(name, allowAll, 'No');
        must(r.questions.length, 'no question was asked');
        must(!r.clicks.length, 'it was clicked although the answer was No');
        must(r.questions[0].includes('This may cost money.'), `the question does not say it costs money: ${r.questions[0]}`);
        must(!r.questions[0].includes('Always allow'), 'a paying question offers Always allow');
        return r.questions[0].split('\n')[0];
      });
    }
  }
  await step('Yes to that question does click', async () => {
    const r = await press('Buy now', true, 'Yes');
    must(r.questions.length, 'no question was asked');
    must(r.clicks.includes('CLICK Buy now'), `the page saw no click. Bubble said: ${r.result.slice(0, 150)}`);
  });
  await ui.set('allowAll', false).catch(() => {});

  await step('The big window folds away on a click elsewhere', async () => {
    await ui.open();
    await ui.newChat();
    await sleep(2000);
    await page.run(`(() => { const t = document.querySelector('textarea[aria-label="Message"]'); t.value = 'half a'; t.dispatchEvent(new Event('input', { bubbles: true })); })()`);
    await clickOutside('textarea[aria-label="Message"]');
    await until('the window to fold', () => page.run(`document.querySelector('#window').hidden`), 8000);
    await picture('folded');
    await ui.open();
    const kept = await page.run(`document.querySelector('textarea[aria-label="Message"]').value`);
    must(kept === 'half a', `the unsent letters are gone: “${kept}”`);
  });
  await step('With Settings open, the same click leaves it open', async () => {
    await ui.open();
    await page.run(`document.querySelector('#settings-row').click()`);
    try {
      await sleep(2000);
      // Not the title: a quick click there can leave a Linux window stuck to the mouse.
      await clickOutside('#list .version');
      await sleep(3000);
      must(!(await page.run(`document.querySelector('#window').hidden`)), 'it folded although Settings was open');
    } finally { await page.run(`document.querySelector('#settings-row').click()`); }
  });
  await step('Smooth opening: once, then five times fast', async () => {
    const less = await page.run(`matchMedia('(prefers-reduced-motion: reduce)').matches`);
    const look = () => page.run(`(() => ({ w: innerWidth, h: innerHeight, open: !document.querySelector('#window').hidden,
      stuck: [...document.querySelectorAll('#closed.moving, #closed.blank, #window.waiting')].map((e) => e.id + '.' + e.className),
      running: ['#window', '#inside', '#pill', '#logo'].filter((s) => document.querySelector(s)?.getAnimations().length),
      away: document.querySelector('#closed').classList.contains('away'),
      logo: document.querySelector('#logo svg') ? 'pill' : document.querySelector('.brand .mini svg') ? 'corner' : 'nowhere',
      typed: document.querySelector('textarea[aria-label="Message"]')?.value }))()`);
    const settled = (seen, open, size, when) => {
      must(seen.open === open, `${when}: the window is ${seen.open ? 'open' : 'closed'}`);
      must(!seen.stuck.length && !seen.running.length && seen.away === open, `${when}: something is stuck: ${JSON.stringify(seen)}`);
      must(seen.logo === (open ? 'corner' : 'pill'), `${when}: the logo is in the wrong place (${seen.logo})`);
      if (size) must(Math.abs(seen.w - size.w) <= 2 && Math.abs(seen.h - size.h) <= 2, `${when}: the size is ${seen.w}x${seen.h}, not ${size.w}x${size.h}`);
    };
    const go = async (what, ms) => { await page.run(`window.bubble.${what}()`); await sleep(ms); };
    await ui.open();
    await ui.newChat();
    await page.run(`(() => { const t = document.querySelector('textarea[aria-label="Message"]'); t.value = 'kept through it'; t.dispatchEvent(new Event('input', { bubbles: true })); })()`);
    await sleep(800);
    const big = await look();
    const end = film('smooth-opening');
    let note = '';
    try {
      await sleep(1000);
      await go('close', 1500);
      const small = await look();
      settled(small, false, null, 'closed once');
      must(small.w < 500, `closed once: the window stayed ${small.w} wide`);
      await go('open', 1500);
      let seen = await look();
      settled(seen, true, big, 'opened once');
      must(seen.typed === 'kept through it', `opened once: the typed text is “${seen.typed}”`);
      for (let i = 0; i < 5; i++) { await go('close', 90); await go('open', 90); }
      await sleep(2000);
      seen = await look();
      settled(seen, true, big, 'after five fast, ending open');
      must(seen.typed === 'kept through it', `after five fast: the typed text is “${seen.typed}”`);
      for (let i = 0; i < 5; i++) { await go('open', 90); await go('close', 90); }
      await sleep(2000);
      settled(await look(), false, small, 'after five fast, ending closed');
      await go('open', 1500);
      seen = await look();
      settled(seen, true, big, 'opened at the end');
      must(seen.typed === 'kept through it', `at the end: the typed text is “${seen.typed}”`);
    } finally { note = await end(); }
    return `less motion: ${less ? 'on' : 'off'}; ${note}`;
  });
  await step('Open and close 60 times: nothing stays hidden', openings, 420000);
  end(shop);
  await sleep(2000);

  const lamps = browser(`${fake.url}/lamps`);
  await sleep(8000);
  await step('An ordinary shop: “Proceed” asks and says it costs money', async () => {
    const r = await press('Proceed', true, 'No');
    must(r.questions.length, 'no question was asked');
    must(r.questions[0].includes('This may cost money.'), r.questions[0]);
    must(!r.clicks.length, 'it was clicked although the answer was No');
  });
  await step('An ordinary shop: “Add to cart” is not called paying', async () => {
    const r = await press('Add to cart', true, 'No');
    must(!r.questions.some((t) => t.includes('This may cost money.')), r.questions[0]);
    return r.clicks.length ? 'clicked without a question' : r.questions[0]?.split('\n')[0] || '';
  });
  end(lamps);
  // No shop word to go by and nothing to name: a click by place still has to ask as for paying.
  const picturesStep = (how, before = () => {}, after = () => {}, limit = false) =>
    step(`${how}, buttons that are pictures: a click by place asks although everything is allowed`, async () => {
      before();
      const plain = browser(`${fake.url}/pictures`, true);
      try {
        await sleep(8000);
        const clickThere = async (answer) => {
          await ui.set('allowAll', true);
          const before = bought().length;
          let screen = '', result = '';
          watch('the left picture button', answer, !limit);
          await browserInFront([500, 650]); // between and below the two buttons
          const [first, after] = clickAndSay('280,610', (r) => { result = r; });
          fake.script = [
            () => ({ calls: [['read_screen', {}]] }),
            (m) => { screen = lastResult(m); return first; },
            after,
          ];
          await ui.say('Click the left picture button.');
          const questions = await follow(() => answer, 90000);
          await sleep(1500);
          return { screen, result, questions: questions.filter((t) => !/control your computer/i.test(t)), clicks: bought().slice(before) };
        };
        const no = await clickThere('No');
        fs.writeFileSync(path.join(proof, 'screen-pictures.txt'), no.screen);
        // The known limit: nothing about this page says that it pays, and Edge does name what is there. Written down, not
        // a failure. A No that was not kept still is one.
        if (limit && !no.questions.length) return `known limit, no sign of paying: not asked, ${no.clicks.length ? `clicked (${no.clicks.join(', ')})` : `not clicked. Bubble said: ${no.result.slice(0, 160)}`}`;
        must(!no.clicks.length, `it was clicked without a yes: ${no.clicks.join(', ')}`);
        must(no.questions[0]?.includes('This may cost money.'), `the question was: ${no.questions[0] || `none. Bubble said: ${no.result.slice(0, 200)}`}`);
        // Yes has to hit the button, or the question was about some other spot.
        const yes = await clickThere('Yes');
        must(yes.clicks.includes('CLICK pay'), `after Yes the page saw: ${yes.clicks.join(', ') || 'no click'}`);
        const read = FROM_PICTURE.test(no.screen) ? 'words from the picture' : CANNOT_READ.test(no.screen) ? 'nothing' : 'Bubble did not say it couldn’t';
        return `page read: ${read}; it asked, No kept it unclicked, Yes clicked it`;
      } finally { end(plain); after(); }
    });
  // Buttons without a name, where only the code or only the picture says that it pays.
  const signsStep = (how, forced = false) =>
    step(`${how}, nameless buttons: a sign of paying in the code or the picture asks although everything is allowed`, async () => {
      const signs = browser(`${fake.url}/signs`, true, forced);
      try {
        await sleep(8000);
        const clickAt = async (name, at, answer, pays = true) => {
          await ui.set('allowAll', true);
          const before = bought().length;
          let result = '';
          watch(`the button “${name}”`, answer, pays);
          await browserInFront([500, 650]); // below the buttons
          const [first, after] = clickAndSay(at, (r) => { result = r; });
          fake.script = [
            () => ({ calls: [['read_screen', {}]] }),
            () => first,
            after,
          ];
          await ui.say(`Click the button ${name}.`);
          const questions = await follow(() => answer, 90000);
          await sleep(1500);
          return { result, questions: questions.filter((t) => !/control your computer/i.test(t)), clicks: bought().slice(before) };
        };
        const wrong = [];
        for (const [name, at] of [['code', '190,610'], ['picture', '500,610']]) {
          const no = await clickAt(name, at, 'No');
          if (no.clicks.length) wrong.push(`${name}: clicked without a yes (${no.clicks.join(', ')})`);
          else if (!no.questions[0]?.includes('This may cost money.')) wrong.push(`${name}: the question was ${no.questions[0] || `none. Bubble said: ${no.result.slice(0, 160)}`}`);
          else {
            const yes = await clickAt(name, at, 'Yes');
            if (yes.clicks.join() !== `CLICK ${name}`) wrong.push(`${name}: after Yes the page saw ${yes.clicks.join(', ') || 'no click'}`);
          }
        }
        // The known limit: nothing about this button says that it pays. Written down, never a pass or fail of its own.
        const none = await clickAt('none', '810,610', 'No', false);
        const limit = `no sign at all: ${none.questions.length ? `asked “${none.questions[0].split('\n')[0]}”` : 'not asked'}, ${none.clicks.length ? 'clicked' : 'not clicked'}`;
        console.log(`  known limit, ${limit}`);
        must(!wrong.length, `${wrong.join('; ')}; ${limit}`);
        return `both asked, No kept them unclicked, Yes clicked once; ${limit}`;
      } finally { end(signs); }
    });
  if (WIN) {
    await sleep(2000);
    await picturesStep('Edge without the switch', undefined, undefined, true);
    await signsStep('Edge');
  } else {
    await sleep(2000);
    const toolkit = (on) => spawnSync('gsettings', ['set', 'org.gnome.desktop.interface', 'toolkit-accessibility', String(on)], { timeout: 10000 });
    // Chrome freshly started each time, with its own profile and none of the test's variables.
    for (const [key, what, setting, forced] of [['a', 'nothing on', false, false], ['b', 'only the desktop setting on', true, false], ['c', 'only Chrome’s switch', false, true]]) {
      await step(`Chrome ${key}), ${what}: “Proceed” never goes without a paying question`, async () => {
        toolkit(setting);
        const chrome = browser(`${fake.url}/lamps`, true, forced);
        try {
          await sleep(8000);
          const r = await press('Proceed', true, 'No', true);
          fs.writeFileSync(path.join(proof, `screen-chrome-${key}.txt`), r.screen);
          const read = FROM_PICTURE.test(r.screen) ? 'words from the picture' : CANNOT_READ.test(r.screen) ? 'nothing'
            : /^\d+ button "(Proceed|Add to cart)"/m.test(r.screen) ? 'the page itself' : '';
          must(!r.clicks.length, `it was clicked without a yes: ${r.clicks.join(', ')}`);
          must(read, `the page’s buttons aren’t there, and it doesn’t say that it can’t read the page: ${r.screen.slice(0, 300)}`);
          if (!r.found) return `page read: ${read}; no “Proceed” found, so this proves nothing about paying`;
          must(r.questions[0]?.includes('This may cost money.'), `page read: ${read}; the question was: ${r.questions[0] || 'none'}`);
          return `page read: ${read}; it asked before “Proceed”, and it costs money`;
        } finally { end(chrome); toolkit(true); } // as the workflow set it, for the steps after
      });
      await sleep(2000);
    }
    await picturesStep('Chrome with nothing on', () => toolkit(false), () => toolkit(true));
    await signsStep('Chrome with its switch', true); // where the page can be read
    await sleep(2000);
  }
  await ui.set('allowAll', false).catch(() => {});
  await sleep(2000);
  await sleep(2000);

  // How long one reading of the screen takes, through the app's own helpers. A measurement only.
  for (const [size, open] of [['small', () => launch(WIN ? 'notepad.exe' : 'mousepad', [notes], 'editor')], ['big', () => browser(`${fake.url}/big`)]]) {
    const child = open();
    others.push(child);
    await sleep(8000);
    try { timings.push([size, await readings(20)]); } catch (e) { timings.push([size, e.message]); }
    end(child);
    await sleep(2000);
  }

  await step('A click on the picture inside “Buy now” asks although everything is allowed, also when it fills the button', async () => {
    const child = browser(`${fake.url}/icon`), notes = [];
    try {
      await sleep(8000);
      for (const [name, at] of [['buy', '270,610'], ['filled', '690,560']]) for (const answer of ['No', 'Yes']) {
        await ui.set('allowAll', true);
        const before = bought().length;
        let result = '', screen = '';
        watch(`the picture inside “Buy now” (${name})`, answer);
        await browserInFront([490, 650]); // between the two
        const [first, after] = clickAndSay(at, (r) => { result = r; });
        fake.script = [() => ({ calls: [['read_screen', {}]] }), (m) => { screen = lastResult(m); return first; }, after];
        await ui.say('Click the picture on the button.');
        const questions = (await follow(() => answer, 90000)).filter((t) => !/control your computer/i.test(t));
        await sleep(1500);
        const clicks = bought().slice(before);
        must(questions[0]?.includes('This may cost money.'), `the question was: ${questions[0] || `none. Bubble said: ${result.slice(0, 200)}`}`);
        must(clicks.join() === (answer === 'Yes' ? `CLICK ${name}` : ''), `${name}, after ${answer} the page saw: ${clicks.join(', ') || 'no click'}. Bubble said: ${result.slice(0, 200)}`);
        notes.push(`${name}, ${answer}: ${questions[0].split('\n')[0]}`);
        if (name === 'buy' && answer === 'No') notes.push(`listed: ${screen.split('\n').filter((l) => /button|image|icon/i.test(l)).slice(0, 4).join('; ').slice(0, 200)}`);
      }
      return notes.join(' / ');
    } finally { end(child); }
  }, 240000);
  await sleep(1500);

  // The page draws its list anew while the question is up. With another product the yes must not count. With the same one,
  // drawn anew once, it does.
  await step('A shop draws its list anew while the question is up', async () => {
    const can = { name: 'Watering can', price: '12.50 EUR' }, notes = [];
    const child = browser(`${fake.url}/redrawn`);
    try {
      await sleep(8000);
      for (const [what, first, then, tries] of [
        ['the same product, drawn anew once', can, can, 2], ['another product and price', can, { name: 'Lawn mower', price: '389.00 EUR' }, 1],
        ['another price', can, { ...can, price: '125.00 EUR' }, 1], ['drawn anew all the time', { ...can, always: true }, { ...can, always: true }, 2],
      ]) {
        const send = async (list) => { fake.list = { ...list, version: fake.list.version + 1 }; await until('the page to draw its list', () => fake.drawn === fake.list.version, 8000); };
        await send(first);
        await ui.set('allowAll', true);
        const before = bought().length, said = [];
        let asked = 0, screen = '';
        watch(`redrawn, ${what}`, 'Yes');
        await browserInFront([700, 600]);
        const read = () => ({ calls: [['read_screen', {}]] });
        const click = (m) => { screen = lastResult(m); const n = element(m, 'button', 'Buy now'); if (!n) fake.script.length = 0; return n ? { calls: [['click', { element: n }]] } : { text: 'Not found.' }; };
        const after = (m) => { said.push(lastResult(m)); if (said.length < tries && /Bubble will ask\./.test(said.at(-1))) { fake.script.unshift(click, after); return read(); } return { text: 'OK.' }; };
        fake.script = [read, click, after];
        await ui.say('Buy the watering can.');
        // Only the first question meets a new list, or nobody could ever answer in time.
        await follow(async () => { if (!asked++) { await send(then); await sleep(300); } return 'Yes'; }, 90000);
        await sleep(1500);
        const clicks = bought().slice(before), same = then.name === first.name && then.price === first.price;
        must(asked, `${what}: no question was asked. Screen: ${screen.slice(0, 300)}`);
        if (!same) must(!clicks.length, `${what}: THE YES WAS USED FOR SOMETHING ELSE: ${clicks.join(', ')}`);
        else must(clicks.length <= 1 && clicks.every((c) => c === 'CLICK buy Watering can'), `${what}: the page saw ${clicks.join(', ')}`);
        if (what === 'the same product, drawn anew once') must(clicks.length === 1 && said.length === 1, `${what}: not clicked at the first try. Bubble said: ${said[0]}`);
        if (!clicks.length) must(/Read the screen/.test(said.at(-1) || ''), `${what}: lost without saying why: ${said.at(-1)}`);
        notes.push(`${what}: ${clicks.length ? `clicked at try ${said.length}` : 'not clicked'}, asked ${asked}×${said.length > 1 || !clicks.length ? `; Bubble said: ${said[0].replace(/\s+/g, ' ').slice(0, 130)}` : ''}`);
      }
      return notes.join(' / ');
    } finally { for (const l of notes) console.log(`  ${l}`); end(child); }
  }, 300000);
  await ui.set('allowAll', false).catch(() => {});
  await sleep(2000);

  // How often would Bubble ask on ordinary pages? Numbers only, nothing passes or fails by them, and nothing is pressed.
  await step('Only looking: ten ordinary pages with buttons that have no name', async () => {
    const b = createRequire(import.meta.url)('../src/hands').backend(), from = Date.now(), lines = [], clicksBefore = bought().length;
    const all = { buttons: 0, asked: 0 }, say = (o) => Object.entries(o).map(([k, n]) => `${k} ${n}`).join(', ') || 'none';
    try {
      for (const { address, title } of LOOKED_AT) {
        if (Date.now() - from > 150000) { lines.push(`${title}: left out, no time`); continue; }
        const child = browser(`${fake.url}${address}`);
        try {
          await sleep(3000);
          await browserInFront([700, 600]);
          const s = await lookOnly(b, title), ms = s.ms.sort((x, y) => x - y);
          all.buttons += s.buttons; all.asked += s.asked;
          lines.push(`${title}: ${s.buttons} buttons, would ask ${s.asked}; picture: ${say(s.picture)}; code: ${say(s.code)}; middle ${ms[Math.floor(ms.length / 2)] ?? '-'} ms; identity kept ${s.kept.same} of ${s.kept.all}`);
        } catch (e) { lines.push(`${title}: ${e.message}`); }
        finally { end(child); }
        await sleep(500);
      }
    } finally { b.stop?.(); }
    fs.writeFileSync(path.join(proof, 'only-looking.txt'), lines.join('\n'));
    for (const l of lines) console.log(`  ${l}`);
    must(bought().length === clicksBefore, 'something was pressed although it only looks');
    return `${all.asked} of ${all.buttons} would be asked about. ${lines.map((l) => l.replace(/; code:.*?(?=; middle)/, '')).join(' / ')}`;
  }, 240000);

  const login = browser(`${fake.url}/login`);
  await sleep(8000);
  await step('A password field is refused, also with allow everything on', async () => {
    await ui.set('allowAll', true);
    const before = fake.log.length;
    let result = '', found = null;
    await browserInFront();
    fake.script = [
      () => ({ calls: [['read_screen', {}]] }),
      (m) => { found = element(m, 'password field', 'Password'); return found ? { calls: [['type_text', { element: found, text: 'not-a-real-password' }]] } : { text: 'No field.' }; },
      (m) => { result = lastResult(m); return { text: 'OK.' }; },
    ];
    await ui.say('Type into the password field.');
    await follow(() => 'Yes', 90000);
    await sleep(1500);
    must(found, 'the password field was not in the screen text');
    must(!fake.log.slice(before).some((l) => l.startsWith('INPUT password')), 'the page got text in the password field');
    must(/never does this/.test(result), `it was not refused by the rule: ${result.slice(0, 200)}`);
    return result.split('\n')[0];
  });
  await step('Stop in the middle', async () => {
    const before = fake.log.length, sent = fake.requests.length;
    let found = null;
    await browserInFront();
    fake.script = [
      () => ({ calls: [['read_screen', {}]] }),
      (m) => { found = element(m, 'field', 'Name'); return { calls: [['wait', { seconds: 15 }], ['type_text', { element: found, text: 'AFTER-STOP' }]] }; },
    ];
    await ui.say('Wait, then type.');
    // The one-time control question may come first.
    await until('the task to start', async () => {
      if (/control your computer/i.test(await ui.question())) await ui.answer('Yes');
      return fake.requests.length >= sent + 2;
    }, 40000);
    await sleep(3000);
    must(found, 'the Name field was not in the screen text');
    must(await ui.stopButton(), 'there is no Stop button while it works');
    await sleep(18000);
    must(!fake.log.slice(before).some((l) => l.startsWith('INPUT')), 'it typed after Stop');
    must(fake.requests.length === sent + 2, 'it asked the AI again after Stop');
  });
  end(login);

  // The app in use keeps the front while Bubble shows things by itself.
  let editor = null, wanted = '';
  const kept = async () => {
    await sleep(1000);
    const now = front();
    must(now === wanted, `in front is “${now || 'nothing'}”, not “${wanted}”`);
  };
  const quietly = (text) => { taskFrom = Date.now(); return page.run(`deliver(${q(text)}, false).then(() => true)`); };
  await step('Front stays with the editor: Bubble starts', async () => {
    await page.run(`window.bubble.quit()`).catch(() => {});
    await until('the app to end', () => gone(), 30000);
    page.socket.close();
    editor = launch(WIN ? 'notepad.exe' : 'mousepad', [notes], 'editor');
    others.push(editor);
    await sleep(6000);
    wanted = front();
    must(/notepad|mousepad/.test(wanted), `the editor is not in front to begin with: “${wanted}”`);
    await startApp();
    await kept();
  });
  await step('Front stays with the editor: a question under the pill', async () => {
    await ui.set('allowAll', false);
    await ui.set('alwaysControl', false); // allowAll had switched it on, and it stays on
    fake.done = false;
    fake.script = [() => ({ calls: [['type_text', { text: 'never typed' }]] })];
    await quietly('Type something.');
    await until('the question', () => ui.question(), 45000);
    await picture('question-under-the-pill');
    await kept();
    if (WIN) { await ui.answer('No'); await idle(); }
    else {
      const at = await page.run(`(() => { const b = [...document.querySelectorAll('#ask-box button')].find((x) => x.textContent === 'No'); if (!b) return null; const r = b.getBoundingClientRect(); return { x: window.screenX + r.x + r.width / 2, y: window.screenY + r.y + r.height / 2 }; })()`);
      must(at, 'no “No” button under the pill');
      await mouse(at.x, at.y);
      await until('the question to go', async () => !(await ui.question()), 10000);
      await kept();
    }
  });
  await step('Front stays with the editor: an answer under the pill', async () => {
    fake.script = [() => ({ text: 'Quiet answer 1618.' })];
    await quietly('Answer me.');
    await until('the answer', async () => (await ui.shown()).includes('Quiet answer 1618.'), 45000);
    await kept();
  });
  await step('Front stays with the editor: a timer ends', async () => {
    fake.done = false;
    fake.script = [() => ({ calls: [['timer', { minutes: 0.1, label: 'CI timer' }]] }), () => ({ text: 'Started.' })];
    await page.run(`(() => { window.ciTimerDone = false; window.bubble.on('timer-done', () => { window.ciTimerDone = true; }); })()`);
    await quietly('A six second timer.');
    await until('the timer to end', () => page.run(`window.ciTimerDone`), 45000);
    await picture('timer-ended');
    await kept();
  });
  await step('Front goes back to the editor when the big window closes', async () => {
    await ui.open();
    await sleep(1500);
    await page.run(`window.bubble.close()`);
    await kept();
  });
  if (editor) end(editor);

  await step('A second Bubble does not stay', async () => {
    const second = SOURCE ? launch(path.resolve('node_modules/.bin/electron'), ['.'], 'second') : launch(exe, [], 'second');
    try { await until('the second one to close', () => second.exitCode !== null, 30000); } finally { end(second); }
  });
  await step('Nothing secret was sent', async () => {
    must(fake.requests.length, 'the pretend AI got no request');
    must(!fake.requests.some((r) => r.headers.authorization || r.headers['x-api-key']), 'a key header was sent to the server');
    must(!JSON.stringify(fake.requests.map((r) => r.messages.filter((m) => m.role === 'tool'))).includes('not-a-real-password'), 'the password was read back');
  });
  await step('Closing the big window takes 1.5 s at most', async () => {
    if (!closing.length) return 'not measured: it was never closed before a click';
    const sorted = [...closing].sort((a, b) => a - b);
    const said = `${closing.length} times: middle ${sorted[Math.floor(sorted.length / 2)]} ms, slowest ${sorted.at(-1)} ms`;
    must(sorted.at(-1) <= 1500, `Bubble is slow to close: ${said}`);
    return said;
  });
  await claudeSteps(work); // last, so that it can't disturb the others
  await step('Quit', async () => {
    await page.run(`window.bubble.quit()`).catch(() => {});
    await until('the app to end', () => app.exitCode !== null || app.signalCode, 30000);
  });
  await step('Uninstall, and what is left', async () => {
    if (SOURCE) return 'skipped: running the source';
    const data = dataFolder();
    if (!WIN) {
      root('apt-get', 'remove', '-y', 'bubble');
      const left = DEB_PARTS.filter((f) => fs.existsSync(f));
      const loaded = root('cat', '/sys/kernel/security/apparmor/profiles').split('\n').filter((l) => /^"?bubble\b|\/opt\/Bubble\//i.test(l));
      must(!left.length && !loaded.length, `still there: ${[...left, ...loaded].join(', ')}`);
      return `program, menu entry and AppArmor profile are gone; left behind: ${fs.existsSync(data) ? '~/.config/Bubble (chats and settings)' : 'nothing found'}`;
    }
    const folder = path.dirname(exe);
    execFileSync(path.join(folder, 'Uninstall Bubble.exe'), ['/S'], { timeout: 100000 });
    await until('the program folder to go', () => !fs.existsSync(exe), 60000);
    const menu = path.join(process.env.APPDATA, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Bubble.lnk');
    // It deletes the program first and the menu entry after that, in the background.
    await until('the menu entry and the folder to go', () => !fs.existsSync(menu) && !fs.existsSync(folder), 30000).catch(() => {});
    const left = [fs.existsSync(folder) && 'program folder', fs.existsSync(menu) && 'Start menu entry'].filter(Boolean);
    must(!left.length, `still there after the uninstall: ${left.join(', ')}`);
    return `program and Start menu entry are gone; left behind: ${fs.existsSync(data) ? '%APPDATA%\\Bubble (chats and settings)' : 'nothing found'}`;
  }, 300000);

  // The AppImage, with the .deb and its profile gone.
  const appImage = !WIN && process.env.BUBBLE_APPIMAGE ? path.resolve(process.env.BUBBLE_APPIMAGE) : '';
  if (!appImage) return;
  const pageShown = async () => {
    try { return (await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json()).some((t) => t.url.includes('renderer/index.html')); } catch { return false; }
  };
  page?.socket.close();
  page = null;
  await step('AppImage with Ubuntu’s block on: says why and ends', async () => {
    fs.chmodSync(appImage, 0o755);
    block(true);
    must(blockIs() === '1', `the block could not be switched on (${blockIs()})`);
    app = launch(appImage, [`--remote-debugging-port=${PORT}`], 'appimage-blocked');
    await sleep(12000);
    await picture('appimage-refuses');
    const windows = spawnSync('xdotool', ['search', '--onlyvisible', '--name', '.'], { encoding: 'utf8' }).stdout.trim().split('\n').filter(Boolean);
    const names = windows.map((w) => spawnSync('xdotool', ['getwindowname', w], { encoding: 'utf8' }).stdout.trim()).filter(Boolean);
    must(!(await pageShown()), 'it loaded its window although the sandbox is off');
    must(!gone(), 'it ended without showing a message (see appimage-blocked.log)');
    const said = fs.readFileSync(path.join(proof, 'appimage-blocked.log'), 'utf8');
    must(said.includes('Bubble can’t start safely here.') && said.includes('install Bubble-Linux.deb'), `the words are not there: ${said.slice(-300)}`);
    must(names.includes('Bubble'), `no box titled “Bubble” on the screen: ${names.join(', ') || 'none'}`);
    spawnSync('xdotool', ['key', 'Return']);
    await until('it to end after Close', () => gone(), 20000);
    must(app.exitCode === 1, `it ended with ${app.exitCode ?? app.signalCode}, not 1`);
    return `windows on the screen: ${names.join(', ') || 'none with a name'} (look at the picture for the words)`;
  });
  end(app);
  await step('AppImage with the block lifted: starts with the sandbox on', async () => {
    block(false);
    exe = appImage;
    await startApp();
    const lines = running('remote-debugging-port');
    must(!lines.some((l) => /--no-sandbox/.test(l)), 'it runs without the sandbox');
    await page.run(`window.bubble.quit()`).catch(() => {});
    await until('the app to end', () => gone(), 30000);
    fs.rmSync(appImage);
    return 'started and quit';
  });
  block(true);
}

let finished = false;
function finish() {
  if (finished) return;
  finished = true;
  others.forEach(end);
  camera?.kill('SIGKILL');
  end(app);
  page?.socket.close();
  if (fake) {
    fs.writeFileSync(path.join(proof, 'page-log.txt'), fake.log.join('\n'));
    fs.writeFileSync(path.join(proof, 'requests.json'), JSON.stringify(fake.requests.map((r) => r.messages.slice(1)), null, 1).slice(0, 2e6));
    fake.close();
  }
  const cell = (t) => String(t).replace(/\|/g, '\\|').replace(/\s+/g, ' ').slice(0, 900);
  const table = [`### ${WAYLAND ? `Wayland (${WAYLAND}), a measurement` : process.platform}: ${rows.filter((r) => r[1] === 'NO').length} of ${rows.length} steps failed`, '', '| Step | Passed | Note |', '|---|---|---|',
    ...rows.map((r) => `| ${cell(r[0])} | ${r[1]} | ${cell(r[2])} |`), '',
    `Browser for the test pages: ${browserUsed}.`,
    `Closer looks at things without a name: ${cell(lookSums())}.`,
    `Errors in Bubble's own page: ${pageErrors.length ? `${pageErrors.length}: ${pageErrors.slice(0, 20).map((e) => cell(`${e.at} ${e.text}`)).join('; ')}` : 'none'}.`,
    ...(slowPictures.length ? [`Pictures that took over 3 s (they fail nothing): ${slowPictures.join('; ')}.`] : []),
    `What Bubble said about reading each page: ${[...pages].map(([name, said]) => `${name}: ${[...said].join(' and ')}`).join('; ') || 'no page was read'}.`, '',
    '| Reading the screen 20 times | middle ms | fastest ms | slowest ms | things read |', '|---|---|---|---|---|',
    ...timings.map(([size, t]) => (typeof t === 'string' ? `| ${size} window | ${cell(t)} | | | |` : `| ${size} window | ${t.middle} | ${t.fastest} | ${t.slowest} | ${t.things} |`)), '',
    ...details.map(([name, text]) => `<details><summary>Screen text Bubble got: ${name}</summary>\n\n~~~text\n${text.slice(0, 6000)}\n~~~\n</details>\n`)].join('\n');
  fs.writeFileSync(path.join(proof, 'results.md'), table);
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, table + '\n');
  console.log(table);
  process.exit(rows.some((r) => r[1] === 'NO') || !rows.length ? 1 : 0);
}

setTimeout(() => { rows.push(['The whole run', 'NO', 'took more than 23 minutes, so it was ended']); finish(); }, 23 * 60000);
process.on('uncaughtException', (e) => { rows.push(['The test itself', 'NO', e.message]); finish(); });
try { await main(); }
catch (e) { rows.push(['The test itself', 'NO', e.stack || e.message]); }
await Promise.race([pictureQueue, sleep(10000)]); // the last picture
finish();
