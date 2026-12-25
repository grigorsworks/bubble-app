'use strict';
// Linux hands. Windows are read through helpers/atspi.py (AT-SPI 2). Mouse and
// keys go through xdotool (X11) or ydotool / wtype (Wayland). Programs are
// always started with an argument list, never through a shell.
const { spawn, execFile } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { cleanEnv } = require('../clean-env');

const TIMEOUTS = { snapshot: 9000, press: 6000, focus: 4000, reveal: 6000, same: 4000, about: 3000 };
const running = new Set(); // input and screenshot programs that stop() ends
let helper = null;
let nextId = 1;
let stops = 0; // goes up with every stop(), so long actions know to give up
let lastSnapshot = null;
let target = null; // X11 window Bubble works in: {id, pid, title}
let lastInputAt = 0;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const isWayland = () => process.env.XDG_SESSION_TYPE === 'wayland' || !!process.env.WAYLAND_DISPLAY;

// ---------- the AT-SPI helper ----------

function helperPath() {
  const packaged = path.join(process.resourcesPath || '', 'helpers', 'atspi.py');
  if (process.resourcesPath && fs.existsSync(packaged)) return packaged;
  return path.join(__dirname, '..', '..', 'helpers', 'atspi.py');
}

// The system's own Python has the packages for windows; one from conda or pyenv does not.
const python = () => (fs.existsSync('/usr/bin/python3') ? '/usr/bin/python3' : 'python3');

function endHelper(h, message) {
  if (helper === h) helper = null;
  for (const job of h.pending.values()) {
    clearTimeout(job.timer);
    job.reject(new Error(message));
  }
  h.pending.clear();
  h.child.kill();
}

function startHelper() {
  if (helper) return helper;
  const child = spawn(python(), ['-u', helperPath()], { stdio: ['pipe', 'pipe', 'ignore'], env: cleanEnv() });
  const h = { child, pending: new Map(), answered: false };
  child.on('error', (err) => endHelper(h, err.code === 'ENOENT'
    ? 'Bubble needs Python 3 to read windows. Install the package python3.'
    : 'Could not start the window reader.'));
  child.on('exit', () => setImmediate(() => endHelper(h, h.answered ? 'The window reader stopped. Try again.'
    : 'Bubble cannot reach the system’s accessibility service. Install the package at-spi2-core, then sign out and in.')));
  child.stdin.on('error', () => {});
  readline.createInterface({ input: child.stdout }).on('line', (line) => {
    let reply;
    try { reply = JSON.parse(line); } catch { return; }
    const job = reply && h.pending.get(reply.id);
    if (!job) return;
    h.answered = true;
    h.pending.delete(reply.id);
    clearTimeout(job.timer);
    if (reply.ok) job.resolve(reply.result);
    else job.reject(Object.assign(new Error(reply.error || 'The window reader failed.'), { code: reply.code }));
  });
  helper = h;
  return h;
}

function ask(cmd, data = {}) {
  const h = startHelper();
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => endHelper(h, 'The window took too long to answer.'), TIMEOUTS[cmd]);
    h.pending.set(id, { resolve, reject, timer });
    h.child.stdin.write(`${JSON.stringify({ ...data, id, cmd })}\n`);
  });
}

// ---------- running programs ----------

function run(file, args, { timeout = 8000, encoding = 'utf8', input } = {}) {
  return new Promise((resolve, reject) => {
    const child = execFile(file, args, { timeout, killSignal: 'SIGKILL', encoding, maxBuffer: 4 * 1024 * 1024, env: cleanEnv() }, (err, stdout, stderr) => {
      running.delete(child);
      if (!err) return resolve(stdout);
      return reject(Object.assign(new Error(String(stderr || err.message).trim().slice(0, 300)), { code: err.code, killed: !!(err.killed || err.signal) }));
    });
    child.stdin.on('error', () => {});
    child.stdin.end(input);
    running.add(child);
  });
}

const quiet = (file, args, options) => run(file, args, options).then((s) => String(s).trim(), () => null);

function onPath(name) {
  return (process.env.PATH || '').split(path.delimiter).some((dir) => {
    try {
      fs.accessSync(path.join(dir, name), fs.constants.X_OK);
      return true;
    } catch { return false; }
  });
}

// ---------- which window (X11) ----------

async function windowInfo(id) {
  const pid = Number(await quiet('xdotool', ['getwindowpid', id])) || 0;
  const title = (await quiet('xdotool', ['getwindowname', id])) || '';
  const props = await quiet('xprop', ['-id', id, 'WM_CLASS', '_NET_WM_WINDOW_TYPE', '_NET_WM_STATE']);
  const wmClass = /^WM_CLASS\([^)]*\) = "[^"]*", "([^"]*)"/m.exec(props || '');
  return { id, pid, title, className: wmClass ? wmClass[1] : '', above: /_STATE_ABOVE/.test(props || ''), usable: props === null || !/_TYPE_DOCK|_TYPE_DESKTOP|STATE_HIDDEN/.test(props) };
}

// Where a window is, in real screen pixels, from the window system itself.
async function windowPlace(id) {
  const info = await quiet('xwininfo', ['-id', id]);
  let found = info && [/Absolute upper-left X:\s*(-?\d+)/, /Absolute upper-left Y:\s*(-?\d+)/, /^\s*Width: (\d+)/m, /^\s*Height: (\d+)/m].map((r) => r.exec(info));
  if (!found || !found.every(Boolean)) {
    const shell = (await quiet('xdotool', ['getwindowgeometry', '--shell', id])) || '';
    found = [/^X=(-?\d+)/m, /^Y=(-?\d+)/m, /^WIDTH=(\d+)/m, /^HEIGHT=(\d+)/m].map((r) => r.exec(shell));
  }
  if (!found.every(Boolean)) return null;
  const [x, y, w, h] = found.map((m) => Number(m[1]));
  return w > 0 && h > 0 ? { x, y, w, h } : null;
}

// The window in front that is not Bubble's own.
async function findTarget() {
  if (isWayland() || !onPath('xdotool')) return null;
  const active = await quiet('xdotool', ['getactivewindow']);
  if (active) {
    const info = await windowInfo(active);
    if (info.pid !== process.pid && info.usable) return (target = info);
  }
  // Bubble has the focus: the topmost other window is the one the person was in. One that always floats above the
  // others, such as a small video, says nothing about that.
  const list = await quiet('xprop', ['-root', '_NET_CLIENT_LIST_STACKING']);
  let floating = null;
  for (const id of ((list || '').match(/0x[0-9a-f]+/gi) || []).reverse()) {
    const info = await windowInfo(String(parseInt(id, 16)));
    if (info.pid === process.pid || !info.usable) continue;
    if (!info.above) return (target = info);
    floating = floating || info;
  }
  if (target && await quiet('xdotool', ['getwindowname', target.id]) !== null) return target;
  return (target = floating);
}

/** Gives the keyboard back to the person's app, only when Bubble has it. */
async function handBack() {
  if (isWayland() || !onPath('xdotool')) return false;
  const active = await quiet('xdotool', ['getactivewindow']);
  if (!active || (await windowInfo(active)).pid !== process.pid) return false;
  const win = await findTarget();
  if (!win || win.pid === process.pid) return false;
  await quiet('xdotool', ['windowactivate', win.id], { timeout: 2000 });
  return true;
}

// ---------- input ----------

const NEED_X11 = 'To use the mouse and keyboard, Bubble needs xdotool. Install the package xdotool.';
const NEED_MOUSE = 'To use the mouse on Wayland, Bubble needs ydotool (version 1.0 or newer). '
  + 'Install the package ydotool and start its service, ydotoold.';
const NEED_KEYS = 'To type on Wayland, Bubble needs wtype or ydotool. Install the package wtype or ydotool.';

function needXdotool() {
  if (!process.env.DISPLAY) throw new Error('Bubble cannot find a screen to work on.');
  if (!onPath('xdotool')) throw new Error(NEED_X11);
}

async function ydotool(args, missing, input) {
  if (!onPath('ydotool')) throw new Error(missing);
  // Version 0.x takes other arguments and would do the wrong thing.
  if (/recorder/.test(await run('ydotool', ['help']).catch((e) => e.message))) throw new Error(NEED_MOUSE);
  try {
    return await run('ydotool', args, { timeout: 20000, input });
  } catch (err) {
    throw new Error(`ydotool did not work. Check that its service, ydotoold, is running. (${err.message})`);
  }
}

// Returns null when nothing can tell, else whether someone used the mouse or
// keyboard after Bubble's last click or key press (X11 with xprintidle only).
async function userTouched() {
  if (isWayland() || !lastInputAt || !onPath('xprintidle')) return null;
  const idle = await quiet('xprintidle', []);
  if (idle === null || idle === '') return null;
  return Number(idle) + 250 < Date.now() - lastInputAt;
}

function checkStopped(since) {
  if (stops !== since) throw new Error('Stopped.');
}

async function between(since) {
  checkStopped(since);
  if (await userTouched()) throw new Error('You used the mouse or keyboard, so Bubble stopped.');
  checkStopped(since);
}

// Keys and clicks go to the window that was read last, or nowhere.
async function focusTarget() {
  const other = 'Another window is in front now, so I did nothing. Read the screen again.';
  if (!isWayland()) {
    needXdotool();
    const win = await findTarget();
    if (!win) throw new Error('There is no app window to act in.');
    if (lastSnapshot && lastSnapshot.windowId && lastSnapshot.windowId !== `x11:${win.id}`) throw new Error(other);
    if (await quiet('xdotool', ['getactivewindow']) !== win.id) {
      await quiet('xdotool', ['windowactivate', '--sync', win.id], { timeout: 2000 });
      await sleep(80);
      if (await quiet('xdotool', ['getactivewindow']) !== win.id) throw new Error('Bubble could not bring that window to the front, so it did nothing.');
    }
    return;
  }
  const result = await ask('focus', { skip: [process.pid] });
  if (result.selfActive) {
    throw new Error('Bubble has the keyboard right now. Click the window you want me to work in, then ask again.');
  }
  if (!result.active) throw new Error('I cannot tell that this window is in front, and Wayland does not let me bring it there. Click it, then ask again.');
}

// What was read at this spot must still be there when it is clicked.
async function checkSpot(x, y) {
  if (!lastSnapshot) return;
  const hit = lastSnapshot.elements
    .filter((e) => !e.offscreen && e.w > 0 && e.h > 0 && Math.abs(e.x + e.w / 2 - x) <= 1 && Math.abs(e.y + e.h / 2 - y) <= 1)
    .sort((a, b) => a.w * a.h - b.w * b.h)[0];
  if (hit) {
    await ask('same', { n: hit.n });
    return;
  }
  if (isWayland() || !target || !lastSnapshot.frame) return;
  const now = await windowPlace(target.id), was = lastSnapshot.place;
  if (now && was && (now.x !== was.x || now.y !== was.y || now.w !== was.w || now.h !== was.h)) throw new Error('The window moved. Read the screen again.');
}

async function moveTo(x, y) {
  if (!isWayland()) {
    needXdotool();
    await run('xdotool', ['mousemove', String(x), String(y)]);
  } else {
    await ydotool(['mousemove', '--absolute', '-x', String(x), '-y', String(y)], NEED_MOUSE);
  }
}

async function clickAt(x, y, { right = false, double = false } = {}) {
  x = Math.round(Number(x));
  y = Math.round(Number(y));
  if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0) throw new Error('That spot is not on the screen.');
  const since = stops;
  // Many Wayland apps say they are at 0,0 wherever they are.
  const frame = lastSnapshot && lastSnapshot.frame;
  if (isWayland() && frame && frame.x === 0 && frame.y === 0) {
    throw new Error('This window does not say where it is on the screen, so I cannot click by position. '
      + 'Press the element by its number, or use the keyboard.');
  }
  await focusTarget();
  await checkSpot(x, y);
  checkStopped(since);
  await moveTo(x, y);
  await sleep(40);
  checkStopped(since);
  if (!isWayland()) {
    const repeat = double ? ['--repeat', '2', '--delay', '90'] : [];
    await run('xdotool', ['click', ...repeat, right ? '3' : '1']);
  } else {
    const button = right ? '0xC1' : '0xC0';
    await ydotool(['click', button], NEED_MOUSE);
    if (double) {
      await sleep(90);
      await ydotool(['click', button], NEED_MOUSE);
    }
  }
  lastInputAt = Date.now();
}

// GNOME refuses wtype before a single key is sent. After any other failure the text may be half typed already.
const refused = (err) => !err.killed && /virtual keyboard|protocol|compositor/i.test(err.message);

async function typeChunk(text) {
  if (!isWayland()) {
    // Letters that are not on the keyboard get a key for a moment. Too fast, and apps read the wrong one.
    const delay = /[^\x00-\x7f]/.test(text) ? '40' : '12';
    await run('xdotool', ['type', '--clearmodifiers', '--delay', delay, '--', text], { timeout: 20000 });
    return;
  }
  if (onPath('wtype')) {
    try {
      await run('wtype', ['--', text], { timeout: 20000 });
      return;
    } catch (err) {
      if (!refused(err)) throw err;
      if (!onPath('ydotool')) throw new Error(`wtype does not work on this desktop. Install the package ydotool. (${err.message})`);
    }
  }
  // ydotool types plain ASCII only. From a file or input it takes \ and \n in the text as they are.
  if (/[^\x09\x0a\x20-\x7e]/.test(text)) {
    throw new Error('ydotool can only type plain English letters. Install the package wtype, or type this part yourself.');
  }
  await ydotool(['type', '--file', '-'], NEED_KEYS, text);
}

async function typeText(text) {
  const clean = String(text).replace(/\r\n?/g, '\n').replace(/[\x00-\x08\x0b-\x1f\x7f]/g, '');
  const chars = Array.from(clean);
  const since = stops;
  await focusTarget();
  for (let i = 0; i < chars.length; i += 40) {
    if (i) await between(since);
    checkStopped(since);
    await typeChunk(chars.slice(i, i + 40).join(''));
    lastInputAt = Date.now();
  }
}

// ---------- key presses ----------

const MODIFIERS = {
  ctrl: 'ctrl', control: 'ctrl', cmd: 'ctrl', command: 'ctrl',
  alt: 'alt', option: 'alt', shift: 'shift', super: 'super', win: 'super', meta: 'super',
};
const MOD_CODES = { ctrl: 29, shift: 42, alt: 56, super: 125 };
const WTYPE_MODS = { ctrl: 'ctrl', shift: 'shift', alt: 'alt', super: 'logo' };

// name -> [X keysym, Linux key code for ydotool]
const KEYS = {
  enter: ['Return', 28], return: ['Return', 28], tab: ['Tab', 15], esc: ['Escape', 1], escape: ['Escape', 1],
  space: ['space', 57], backspace: ['BackSpace', 14], delete: ['Delete', 111], forwarddelete: ['Delete', 111],
  up: ['Up', 103], down: ['Down', 108], left: ['Left', 105], right: ['Right', 106],
  home: ['Home', 102], end: ['End', 107], pageup: ['Prior', 104], pagedown: ['Next', 109], insert: ['Insert', 110],
  '-': ['minus', 12], minus: ['minus', 12], '=': ['equal', 13], equal: ['equal', 13], plus: ['plus', 13],
  '[': ['bracketleft', 26], ']': ['bracketright', 27], ';': ['semicolon', 39], "'": ['apostrophe', 40],
  '`': ['grave', 41], '\\': ['backslash', 43], ',': ['comma', 51], '.': ['period', 52], '/': ['slash', 53],
};
'qwertyuiop'.split('').forEach((c, i) => { KEYS[c] = [c, 16 + i]; });
'asdfghjkl'.split('').forEach((c, i) => { KEYS[c] = [c, 30 + i]; });
'zxcvbnm'.split('').forEach((c, i) => { KEYS[c] = [c, 44 + i]; });
'1234567890'.split('').forEach((c, i) => { KEYS[c] = [c, 2 + i]; });
[59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 87, 88].forEach((code, i) => { KEYS[`f${i + 1}`] = [`F${i + 1}`, code]; });

function parseChords(combo) {
  const chords = String(combo).trim().toLowerCase().split(/\s+/).filter(Boolean).map((chord) => {
    const parts = chord.replace(/\+\+$/, '+plus').split('+').filter(Boolean);
    const last = parts.pop();
    const mods = parts.map((p) => MODIFIERS[p]);
    const key = Object.hasOwn(KEYS, last) ? KEYS[last] : null;
    if (!key || mods.includes(undefined)) throw new Error(`I do not know the key “${chord.slice(0, 30)}”.`);
    return { mods: [...new Set(mods)], keysym: key[0], code: key[1] };
  });
  if (!chords.length || chords.length > 50) throw new Error('Give between 1 and 50 key presses.');
  return chords;
}

async function pressChord({ mods, keysym, code }) {
  if (!isWayland()) {
    await run('xdotool', ['key', '--clearmodifiers', [...mods, keysym].join('+')]);
    return;
  }
  if (onPath('wtype')) {
    const args = [
      ...mods.flatMap((m) => ['-M', WTYPE_MODS[m]]),
      '-k', keysym,
      ...mods.flatMap((m) => ['-m', WTYPE_MODS[m]]),
    ];
    try {
      await run('wtype', args);
      return;
    } catch (err) {
      if (!refused(err)) throw err;
      if (!onPath('ydotool')) throw new Error(`wtype does not work on this desktop. Install the package ydotool. (${err.message})`);
    }
  }
  const held = mods.map((m) => MOD_CODES[m]);
  await ydotool(['key',
    ...held.map((c) => `${c}:1`), `${code}:1`, `${code}:0`, ...held.reverse().map((c) => `${c}:0`)], NEED_KEYS);
}

async function keys(combo) {
  const chords = parseChords(combo);
  const since = stops;
  await focusTarget();
  for (let i = 0; i < chords.length; i += 1) {
    if (i) {
      await sleep(60);
      await between(since);
    }
    checkStopped(since);
    await pressChord(chords[i]);
    lastInputAt = Date.now();
  }
}

async function scroll(direction, amount = 3) {
  const buttons = { up: '4', down: '5', left: '6', right: '7' };
  const wheel = { up: [0, 1], down: [0, -1], left: [-1, 0], right: [1, 0] };
  const way = String(direction).toLowerCase();
  if (!Object.hasOwn(buttons, way)) throw new Error('Scroll up, down, left or right.');
  const steps = Math.min(Math.max(Math.round(Number(amount)) || 3, 1), 30);
  const since = stops;
  await focusTarget();
  // The wheel turns whatever is under the pointer, so put it over the window.
  const frame = lastSnapshot && lastSnapshot.frame;
  if (frame && !(isWayland() && frame.x === 0 && frame.y === 0)) {
    await moveTo(Math.max(0, Math.round(frame.x + frame.w / 2)), Math.max(0, Math.round(frame.y + frame.h / 2)));
  }
  checkStopped(since);
  if (!isWayland()) {
    needXdotool();
    await run('xdotool', ['click', '--repeat', String(steps), '--delay', '30', buttons[way]]);
  } else {
    const [x, y] = wheel[way];
    await ydotool(['mousemove', '--wheel', '-x', String(x * steps), '-y', String(y * steps)], NEED_MOUSE);
  }
  lastInputAt = Date.now();
}

// ---------- reading and pressing ----------

// AT-SPI places can be in the app's own units (scaled screens) or count from the window's corner. The window
// system knows the real place, so both are put right with it.
function putInPlace(result, place) {
  const from = result.frame;
  if (!place) return result;
  if (!from || !(from.w > 0 && from.h > 0)) return { ...result, frame: place, place };
  const near = (r) => Math.abs(place.w / from.w - r) < 0.05 * r && Math.abs(place.h / from.h - r) < 0.05 * r;
  const scale = near(1) ? 1 : [1.25, 1.5, 1.75, 2, 2.5, 3].find(near) || 1;
  const cornered = from.x === 0 && from.y === 0 && (place.x > 40 || place.y > 40);
  if (scale === 1 && !cornered) return { ...result, place };
  const fix = (e) => (e.w > 0 ? {
    ...e,
    x: Math.round(place.x + (e.x - from.x) * scale), y: Math.round(place.y + (e.y - from.y) * scale),
    w: Math.round(e.w * scale), h: Math.round(e.h * scale),
  } : e);
  return { ...result, place, frame: fix(from), elements: result.elements.map(fix) };
}

// Does the clipboard hold something a password manager marked as private? null: cannot tell. Its text is never read.
async function clipboardSecret() {
  let kinds = null;
  const wait = { timeout: 1500 };
  if (!isWayland()) {
    if (onPath('xclip')) kinds = await quiet('xclip', ['-selection', 'clipboard', '-o', '-t', 'TARGETS'], wait);
    if (kinds === null) kinds = await quiet(python(), [helperPath(), '--clipboard'], wait);
    if (kinds === 'null' || kinds === '') kinds = null;
  } else if (onPath('wl-paste') && !/gnome/i.test(process.env.XDG_CURRENT_DESKTOP || '')) {
    // On GNOME wl-paste takes the keyboard away from the app for a moment.
    kinds = await quiet('wl-paste', ['--list-types'], wait);
  }
  return kinds === null ? null : /x-kde-passwordManagerHint/i.test(kinds);
}

function programOf(pid) {
  for (const read of [() => path.basename(fs.readlinkSync(`/proc/${pid}/exe`)), () => fs.readFileSync(`/proc/${pid}/comm`, 'utf8').trim()]) {
    try { return read(); } catch { /* the next way */ }
  }
  return '';
}

// Also has `frame` ({x, y, w, h} of the window in screen pixels, or null).
async function snapshot() {
  const win = await findTarget();
  const [read, place, secret] = await Promise.all([
    ask('snapshot', { skip: [process.pid], hint: win && { pid: win.pid, title: win.title } }),
    win ? windowPlace(win.id) : null,
    clipboardSecret(),
  ]);
  const result = putInPlace(read, place);
  if (win) {
    result.windowId = `x11:${win.id}`;
    result.pid = win.pid || result.pid;
    result.window = win.title || result.window;
  }
  const exe = result.pid > 0 ? programOf(result.pid) : '';
  if (exe) result.exe = exe;
  // Rules about terminals and password managers go by the name, so a window without one gets it from the system.
  result.app = result.app || (win && win.className) || exe || '';
  if (secret !== null) result.clipboardSecret = secret;
  lastSnapshot = result;
  return result;
}

// false: the element has no action of its own, so it needs a click at its place.
async function press(n) {
  try {
    await ask('press', { n: Number(n) });
    return true;
  } catch (err) {
    if (err.code === 'no-action') return false;
    throw err;
  }
}

/** About something without a name: its names in the page's code and the address behind it. */
const about = (n, ms = 0) => ask('about', { n: Number(n), ms });

// Scrolls element n into view; false when that did not work.
const reveal = async (n) => (await ask('reveal', { n: Number(n) })).done === true;

// ---------- opening apps ----------

function applicationDirs() {
  const home = process.env.XDG_DATA_HOME || path.join(os.homedir(), '.local', 'share');
  const system = (process.env.XDG_DATA_DIRS || '/usr/local/share:/usr/share').split(':');
  const extra = [path.join(home, 'flatpak', 'exports', 'share'), '/var/lib/flatpak/exports/share', '/var/lib/snapd/desktop'];
  return [...new Set([home, ...system, ...extra].filter(Boolean).map((d) => path.join(d, 'applications')))];
}

function installedApps() {
  const apps = new Map(); // id -> entry; the first folder wins
  const hidden = new Set();
  for (const dir of applicationDirs()) {
    let files;
    try { files = fs.readdirSync(dir); } catch { continue; }
    for (const file of files) {
      if (!file.endsWith('.desktop')) continue;
      const id = file.slice(0, -'.desktop'.length);
      if (apps.has(id) || hidden.has(id) || id.startsWith('-')) continue;
      let text;
      try { text = fs.readFileSync(path.join(dir, file), 'utf8'); } catch { continue; }
      const entry = {};
      let inside = false;
      for (const line of text.split('\n')) {
        if (line.startsWith('[')) inside = line.trim() === '[Desktop Entry]';
        const match = inside && /^(Name|Type|NoDisplay|Hidden)\s*=\s*(.*?)\s*$/.exec(line);
        if (match) entry[match[1]] = match[2];
      }
      if (entry.Type !== 'Application' || entry.NoDisplay === 'true' || entry.Hidden === 'true' || !entry.Name) {
        hidden.add(id);
        continue;
      }
      apps.set(id, { id, name: entry.Name, file: path.join(dir, file) });
    }
  }
  return [...apps.values()];
}

function findApp(wanted) {
  const q = wanted.toLowerCase();
  const apps = installedApps();
  const short = (a) => a.id.toLowerCase().split('.').pop();
  for (const test of [
    (a) => a.name.toLowerCase() === q || a.id.toLowerCase() === q,
    (a) => short(a) === q,
    (a) => a.name.toLowerCase().split(/\s+/).includes(q),
    (a) => q.length > 2 && a.name.toLowerCase().includes(q),
  ]) {
    const found = apps.filter(test).sort((a, b) => a.name.length - b.name.length);
    if (found.length) return found[0];
  }
  return null;
}

// Starts a program that may stay open. Success: it starts and does not fail at once.
function launch(file, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(file, args, { detached: true, stdio: 'ignore', env: cleanEnv() });
    const timer = setTimeout(resolve, 3000);
    child.on('error', (err) => { clearTimeout(timer); reject(err); });
    child.on('exit', (code) => {
      clearTimeout(timer);
      if (code === 0) resolve();
      else reject(new Error('It did not open.'));
    });
    child.unref();
  });
}

async function openUrl(url) {
  if (!onPath('xdg-open')) throw new Error('To open links, Bubble needs xdg-open. Install the package xdg-utils.');
  await launch('xdg-open', [url]);
}

async function openApp(name) {
  const wanted = String(name).trim();
  if (!wanted) throw new Error('Which app?');
  if (/^[a-z][a-z0-9+.-]*:/i.test(wanted)) {
    let url;
    try { url = new URL(wanted); } catch { url = null; }
    if (!url || !['http:', 'https:'].includes(url.protocol)) throw new Error('I can only open web addresses that start with http or https.');
    await openUrl(url.href);
    return;
  }
  const app = findApp(wanted);
  if (!app) throw new Error(`I could not find an app called “${wanted.slice(0, 60)}” on this computer.`);
  if (onPath('gtk-launch')) await launch('gtk-launch', [app.id]);
  else if (onPath('gio')) await launch('gio', ['launch', app.file]);
  else throw new Error('To open apps, Bubble needs gtk-launch. Install the package libgtk-3-bin (or gtk3).');
}

// ---------- picture of the front window ----------

const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

/** Everything directly on the screen, the topmost first, or null when that can't be read for sure. */
async function onScreen() {
  const list = await quiet('xwininfo', ['-root', '-children']);
  const count = /^\s*(\d+) child(?:ren)?[:.]/m.exec(list || ''), root = /Root window id: (0x[0-9a-f]+)/i.exec(list || '');
  if (!count || !root) return null;
  const all = [...list.matchAll(/^\s+(0x[0-9a-f]+) .*\s(\d+)x(\d+)\+-?\d+\+-?\d+\s+\+(-?\d+)\+(-?\d+)\s*$/gim)]
    .map((m) => ({ id: parseInt(m[1], 16), w: Number(m[2]), h: Number(m[3]), x: Number(m[4]), y: Number(m[5]) }));
  return all.length === Number(count[1]) ? { root: parseInt(root[1], 16), all } : null;
}

/** Whether nothing lies over the window: other apps' windows, small videos, messages that pop up. Only then does a picture
    of its place show that window alone. Bubble's own windows and the window's own menus don't count.
    With a `part` of the window: 'part' when something lies over the window, but not over that, and 'own' when Bubble itself
    lies over it. This list is in the pixels of the screen, as the buttons are. Electron's own sizes aren't on a scaled screen. */
async function uncovered(win, part = null) {
  const [seen, place] = [await onScreen(), await windowPlace(win.id)];
  if (!seen || !place) return false;
  // A window manager puts windows into frames; the frame is what lies on the screen.
  let top = Number(win.id), clear = true;
  const spot = part && { x: place.x + part.x, y: place.y + part.y, w: part.w, h: part.h };
  const over = (w, p) => w.x < p.x + p.w && w.x + w.w > p.x && w.y < p.y + p.h && w.y + w.h > p.y;
  for (let i = 0; !seen.all.some((w) => w.id === top); i++) {
    const parent = /Parent window id: (0x[0-9a-f]+)/i.exec((await quiet('xwininfo', ['-id', String(top), '-children'])) || '');
    if (!parent || i > 8 || parseInt(parent[1], 16) === seen.root) return false;
    top = parseInt(parent[1], 16);
  }
  for (const w of seen.all) {
    if (w.id === top) return clear || 'part';
    if (!over(w, place)) continue;
    const id = String(w.id), stats = await quiet('xwininfo', ['-id', id, '-stats']);
    if (stats && (/Map State: IsUn/.test(stats) || /Class: InputOnly/.test(stats))) continue; // not to be seen
    const inside = ((await quiet('xwininfo', ['-id', id, '-children'])) || '').match(/^\s*0x[0-9a-f]+/gim) || [];
    const owners = await Promise.all([id, ...inside.slice(0, 10).map((x) => String(parseInt(x, 16)))].map(async (x) => Number(await quiet('xdotool', ['getwindowpid', x])) || 0));
    if (spot && owners.includes(process.pid) && over(w, spot)) return 'own';
    if (owners.some((pid) => pid && (pid === process.pid || pid === win.pid))) continue;
    if (!spot || over(w, spot)) return false;
    clear = false;
  }
  return false;
}
/** This computer can't do it at all, however often it is tried. */
const noTool = (message) => Object.assign(new Error(message), { noTool: true });
const underMe = () => Object.assign(new Error('Bubble’s own window lies over that.'), { covered: true, own: true });
const COVERED = 'Something lies over that window, so Bubble took no picture. Bring the window to the front with nothing over it, then ask again.';

/** Only looks: no window is brought to the front for it, and no other window may be in the picture.
    `part` ({x, y, w, h} from the window's corner): only that button, enlarged so that small letters can be read. It gives
    {png, whole}; `whole` when the tool can only take the window, which `mayWhole` has to allow. */
async function capture(part = null, mayWhole = true) {
  const since = stops;
  const win = await findTarget();
  if (!lastSnapshot) await snapshot().catch(() => {});
  // The rules were checked for the window that was read, so no other one is looked at.
  if (win && lastSnapshot && lastSnapshot.windowId && lastSnapshot.windowId !== `x11:${win.id}`) throw Object.assign(new Error('Another window is in front now, so Bubble took no picture. Read the screen again.'), { code: 'not_front' });
  const free = win ? await uncovered(win, part) : true;
  if (free === 'part') mayWhole = false; // the whole window would show what lies over it
  if (free === 'own') throw underMe();
  if (!free) throw onPath('xwininfo') ? Object.assign(new Error(COVERED), { covered: true }) : noTool('To look at a window, Bubble needs the package x11-utils.');
  const dir = await fs.promises.mkdtemp(path.join(os.tmpdir(), 'bubble-'));
  const file = path.join(dir, 'window.png');
  // Some take whatever window is in front, so it has to be the right one.
  const inFront = isWayland() ? (await ask('focus', { skip: [process.pid], look: true }).then((r) => r.active === true && !r.selfActive, () => false))
    : !!win && await quiet('xdotool', ['getactivewindow']) === win.id;
  const front = (args) => (inFront ? args : null);
  const place = win && await windowPlace(win.id);
  const larger = part && (part.h <= 60 ? 300 : part.h <= 150 ? 200 : 100);
  const tools = [
    ...(part && win ? [['import', ['-window', win.id, '-crop', `${part.w}x${part.h}+${Math.max(0, part.x)}+${Math.max(0, part.y)}`, '+repage', '-resize', `${larger}%`, file], true]] : []),
    // Exactly the window. Without its id, import would wait for the user to drag a box.
    ['import', win ? ['-window', win.id, file] : null],
    ['scrot', front(['-u', file]) || (place && place.x >= 0 && place.y >= 0 ? ['-a', `${place.x},${place.y},${place.w},${place.h}`, file] : null)],
    ['gnome-screenshot', front(['-w', '-f', file])],
    ['spectacle', front(['-a', '-b', '-n', '-o', file])],
  ];
  try {
    for (const [tool, args, cut] of tools) {
      checkStopped(since);
      if (!args || !onPath(tool) || (part && !cut && !mayWhole)) continue;
      await quiet(tool, args, { timeout: 10000 });
      const data = await fs.promises.readFile(file).catch(() => null);
      if (data && data.subarray(0, 8).equals(PNG)) {
        // Something may have popped up in that moment.
        const still = win ? await uncovered(win, part) : true;
        if (still === 'own') throw underMe();
        if (!still || (still === 'part' && !cut)) throw Object.assign(new Error(COVERED), { covered: true });
        return part ? { png: data, whole: !cut } : data;
      }
      await fs.promises.rm(file, { force: true });
    }
    const any = tools.some(([tool]) => onPath(tool)); // one that is there and failed is another matter
    throw (any ? (m) => new Error(m) : noTool)(isWayland()
      ? 'Bubble cannot take a picture of the window. Install the package gnome-screenshot (GNOME) or spectacle (KDE).'
      : 'Bubble cannot take a picture of the window. Install the package imagemagick or scrot.');
  } finally {
    await fs.promises.rm(dir, { recursive: true, force: true });
  }
}

function stop() {
  stops += 1;
  const typing = [...running].some((child) => /(xdotool|ydotool)$/.test(child.spawnfile));
  for (const child of running) child.kill('SIGKILL');
  running.clear();
  // A key that was down when its program was ended would stay down for the user.
  if (typing && !isWayland()) quiet('xdotool', ['keyup', 'Control_L', 'Shift_L', 'Alt_L', 'Super_L'], { timeout: 2000 });
  else if (typing) quiet('ydotool', ['key', '29:0', '42:0', '56:0', '125:0'], { timeout: 2000 });
  if (helper) endHelper(helper, 'Stopped.');
}

// ---------- what this session allows ----------

/** Desktops without the protocol that wtype needs (virtual-keyboard-unstable-v1). */
const refusesWtype = () => /gnome|ubuntu|unity|pantheon|cinnamon|kde|plasma/i.test(process.env.XDG_CURRENT_DESKTOP || '');

/** ydotool 1.0 or newer with its service running: only somebody who set it up by hand has that. */
async function ydotoolReady() {
  if (!onPath('ydotool')) return false;
  const places = [process.env.YDOTOOL_SOCKET, process.env.XDG_RUNTIME_DIR && path.join(process.env.XDG_RUNTIME_DIR, '.ydotool_socket'), '/tmp/.ydotool_socket'];
  if (!places.some((p) => p && fs.existsSync(p))) return false;
  return !/recorder/.test(await run('ydotool', ['help'], { timeout: 3000 }).catch((e) => e.message));
}

/** The name of a sign-in choice with Xorg that is really on this computer, or ''. Newer Ubuntu has none. */
function xorgChoice(folders = ['/usr/share/xsessions', '/usr/local/share/xsessions']) {
  for (const folder of folders) {
    let files = [];
    try { files = fs.readdirSync(folder).filter((f) => f.endsWith('.desktop')).sort(); } catch { continue; }
    for (const file of files) {
      let text = '';
      try { text = fs.readFileSync(path.join(folder, file), 'utf8'); } catch { continue; }
      const value = (key) => (new RegExp(`^${key}\\s*=\\s*(.+)$`, 'm').exec(text) || [])[1]?.trim() || '';
      const name = value('Name'), needs = value('TryExec');
      // Others there are other desktops, which nobody asked for.
      if (!/xorg|x11/i.test(name) || /^true$/i.test(value('Hidden')) || /^true$/i.test(value('NoDisplay'))) continue;
      if (needs && !(needs.startsWith('/') ? fs.existsSync(needs) : onPath(needs))) continue;
      return name.slice(0, 60);
    }
  }
  return '';
}

/** What can't be done in this session at all: the tools to leave out, and what to tell the person at the start. */
async function limits(folders) {
  if (!isWayland()) return { off: [], note: '' };
  const all = await ydotoolReady(), types = all || (!refusesWtype() && onPath('wtype'));
  if (all) return { off: [], note: '' };
  const choice = xorgChoice(folders);
  const gdm = /gnome|ubuntu|unity/i.test(process.env.XDG_CURRENT_DESKTOP || '');
  const how = !choice ? ''
    : gdm ? ` To let it: sign out, choose your name, click the gear on the sign-in screen, choose “${choice}”, and sign in.`
      : ` To let it: sign out, choose “${choice}” on the sign-in screen, and sign in.`;
  return {
    off: types ? ['click', 'scroll'] : ['click', 'scroll', 'type_text', 'press_keys'],
    note: `Bubble can read windows, answer, and open apps and websites here${types ? ', and type' : ''}. ${types ? 'It can’t click or scroll' : 'It can’t click, type or scroll'} ${choice ? 'in this kind of session' : 'on this Linux yet'}.${how}`,
  };
}

/** What has to be installed before Bubble can work here, one plain sentence each. Nothing is changed or installed. */
async function missing() {
  const out = [];
  const can = await new Promise((resolve) => {
    execFile(python(), ['-c', "import gi; gi.require_version('Atspi', '2.0'); from gi.repository import Atspi"], { timeout: 8000, env: cleanEnv() },
      (err) => resolve(!err ? 'yes' : err.code === 'ENOENT' ? 'no python' : 'no atspi'));
  });
  if (can === 'no python') out.push('To read windows: the package python3.');
  if (can !== 'yes') out.push('To read windows: the packages python3-gi and gir1.2-atspi-2.0.');
  if (!isWayland()) {
    if (!onPath('xdotool')) out.push('To click and type: the package xdotool.');
    if (!onPath('xprop') || !onPath('xwininfo')) out.push('To find windows: the package x11-utils.');
  } else {
    // GNOME and KDE refuse wtype, and ydotool needs a service with rights of its own, so neither is named there.
    if (!refusesWtype() && !onPath('wtype')) out.push('To type: the package wtype.');
  }
  if (!onPath('gtk-launch') && !onPath('gio')) out.push('To open apps: the package libgtk-3-bin.');
  if (!onPath('xdg-open')) out.push('To open links: the package xdg-utils.');
  if (!(isWayland() ? ['gnome-screenshot', 'spectacle'] : ['import', 'scrot', 'gnome-screenshot', 'spectacle']).some(onPath)) out.push(`To look at pictures of a window: the package ${isWayland() ? 'gnome-screenshot' : 'imagemagick'}. Without it, Bubble can’t read buttons that are only pictures.`);
  return out;
}

module.exports = { snapshot, press, about, reveal, clickAt, typeText, keys, scroll, openApp, openUrl, capture, stop, userTouched, missing, limits, xorgChoice, handBack };
