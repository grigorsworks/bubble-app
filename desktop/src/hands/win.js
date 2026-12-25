'use strict';
// Windows backend: one long-running PowerShell helper (helpers/uia.ps1), JSON lines both ways.
// Every request is a fixed command name with data fields; nothing sent is ever run as code.

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const TIMEOUTS = { snapshot: 20000, press: 8000, reveal: 10000, type: 60000, open_app: 20000, capture: 10000, about: 5000, drawn: 8000, reader: 8000 };
// The helper builds a part of itself when it starts, which a slow computer or virus scanner can stretch.
const START_TIME = Number(process.env.BUBBLE_HELPER_START_MS) || 45000;

function helperPath() {
  const packed = process.resourcesPath && path.join(process.resourcesPath, 'helpers', 'uia.ps1');
  return packed && fs.existsSync(packed) ? packed : path.join(__dirname, '..', '..', 'helpers', 'uia.ps1');
}

let child = null;
let buffer = '';
let ready = false;
let startTimer = null;
let trouble = ''; // the last lines of the helper's error output, only to say why it did not start
let nextId = 1;
const waiting = new Map();

function fail(proc, message) {
  if (child !== proc) return;
  child = null;
  buffer = '';
  ready = false;
  clearTimeout(startTimer);
  for (const w of waiting.values()) { clearTimeout(w.timer); w.reject(new Error(message)); }
  waiting.clear();
}

// Why a helper that never got going stopped, in plain words. The error ids are the same in every language.
function whyNot() {
  if (/PSSecurityException|UnauthorizedAccess/i.test(trouble)) return 'This computer’s rules do not let Bubble’s Windows helper run. Whoever manages the computer can allow it.';
  if (/ConstrainedLanguage|CannotDefineNewType|MethodInvocationNotSupported/i.test(trouble)) return 'This computer only lets approved programs use the mouse and keyboard, so Bubble cannot work here. Whoever manages the computer can allow it.';
  return 'Bubble’s Windows helper could not start. A virus scanner may have stopped it.';
}

function startClock(id, w) {
  // A stuck helper can't be trusted to still be doing what was meant.
  w.timer = setTimeout(() => {
    waiting.delete(id);
    w.reject(new Error('Windows took too long to answer.'));
    stop();
  }, w.time);
}

function helperEnv() {
  const env = { ...process.env, BUBBLE_PID: String(process.pid) }; // Bubble's own windows are never read or clicked.
  // Started from PowerShell 7, this names modules that Windows' own PowerShell can't load.
  for (const key of Object.keys(env)) if (key.toUpperCase() === 'PSMODULEPATH') delete env[key];
  return env;
}

function start() {
  if (child) return child;
  const shell = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  const proc = spawn(shell, ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', helperPath()], {
    windowsHide: true,
    stdio: ['pipe', 'pipe', 'pipe'],
    env: helperEnv(),
  });
  child = proc;
  trouble = '';
  startTimer = setTimeout(() => { fail(proc, 'Bubble’s Windows helper took too long to start. Try again.'); proc.kill(); }, START_TIME);
  proc.stderr.setEncoding('utf8');
  proc.stderr.on('data', (data) => { if (child === proc) trouble = (trouble + data).slice(-4000); });
  proc.stdout.setEncoding('utf8');
  proc.stdout.on('data', (data) => {
    if (child !== proc) return;
    buffer += data;
    let cut;
    while ((cut = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, cut).trim();
      buffer = buffer.slice(cut + 1);
      let m;
      try { m = JSON.parse(line); } catch { continue; }
      if (!m || typeof m !== 'object') continue;
      if (m.ready === true && !ready) {
        ready = true;
        clearTimeout(startTimer);
        for (const [id, w] of waiting) startClock(id, w);
        continue;
      }
      const w = waiting.get(m.id);
      if (!w) continue;
      waiting.delete(m.id);
      clearTimeout(w.timer);
      if (m.ok) w.resolve(m.result);
      else w.reject(Object.assign(new Error(m.error || 'Windows did not do it.'), { code: m.code }));
    }
  });
  proc.stdin.on('error', () => {});
  proc.on('error', () => fail(proc, 'Bubble could not start Windows PowerShell.'));
  proc.on('exit', () => setImmediate(() => fail(proc, ready ? 'Bubble’s Windows helper stopped. Try again.' : whyNot())));
  return proc;
}

function send(cmd, data = {}, extra = 0) {
  const proc = start();
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const w = { resolve, reject, timer: null, time: (TIMEOUTS[cmd] || 5000) + extra };
    waiting.set(id, w);
    if (ready) startClock(id, w);
    proc.stdin.write(`${JSON.stringify({ ...data, id, cmd })}\n`);
  });
}

function stop() {
  const proc = child;
  if (!proc) return;
  fail(proc, 'Stopped.');
  proc.kill();
}

module.exports = {
  snapshot: () => send('snapshot'),
  // Scrolls element n into view; false when that did not work.
  reveal: async (n) => (await send('reveal', { n })).done,
  press: async (n) => (await send('press', { n })).done,
  clickAt: (x, y, { right = false, double = false } = {}) => send('click', { x, y, right, double }),
  // Typing goes letter by letter, so a long text gets more time.
  typeText: (text) => send('type', { text }, text.length * 40),
  keys: (combo) => send('keys', { combo }),
  scroll: (direction, amount) => send('scroll', { direction, amount }),
  openApp: (name) => send('open_app', { name }),
  openUrl: (url) => send('open_url', { url }),
  // About something without a name: its names in the page's code, the address behind it, and the words drawn on it.
  about: (n, ms = 0) => send('about', { n, ms }),
  drawnOn: async ({ x, y, w, h }, info = {}) => {
    const got = await send('drawn', { x, y, w, h });
    if (got.reader === false) throw Object.assign(new Error('Windows has no text reading for these languages.'), { noTool: true });
    info.seen = info.sure = got.words.split(/\s+/).filter(Boolean).length;
    return got.words;
  },
  capture: async () => Buffer.from((await send('capture')).png, 'base64'),
  /** What Windows lacks. Only text reading can be missing. */
  missing: async () => ((await send('reader')).reader ? [] : ['Windows has no text reading for your languages. Without it, Bubble can’t read buttons that are only pictures.']),
  mark: async () => (await send('mark')).idle,
  touched: async () => (await send('touched')).touched,
  stop,
};
