// Bubble for Windows and Linux: the window, and the wires between it and the other parts.
const { app, BrowserWindow, ipcMain, screen, nativeTheme, shell, session, globalShortcut, clipboard, dialog } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { EventEmitter } = require('events');
const { fileURLToPath } = require('url');
const files = require('./brain/files');
const { Fold } = require('./fold');
const { shrink } = require('./front');
const { Turn } = require('./turn');
const sandbox = require('./sandbox');

// Linux: Wayland lets no app place its own window, so Bubble runs through XWayland.
if (process.platform === 'linux') app.commandLine.appendSwitch('ozone-platform', 'x11');
// Chromium on Linux reads aloud through speech-dispatcher only when asked to.
if (process.platform === 'linux') app.commandLine.appendSwitch('enable-speech-dispatcher');

// Development only: --shot=<file.png> draws the window without showing it, saves a picture and quits.
const argument = (name) => (app.isPackaged ? undefined : process.argv.find((a) => a.startsWith(`--${name}=`))?.slice(name.length + 3));
const shot = argument('shot');
const view = argument('view') || 'closed';
// Pictures use an empty folder that is thrown away. On a Mac this app is only for development, and must keep out of
// the folder of the real Mac app, which has the same name.
const scratch = shot ? fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-shot-')) : null;
if (scratch) {
  app.setPath('userData', scratch);
  // The browser part still writes there while it quits, so the folders of earlier pictures are removed instead.
  for (const name of fs.readdirSync(os.tmpdir())) {
    const old = path.join(os.tmpdir(), name);
    try { if (/^bubble-shot-\w{6}$/.test(name) && Date.now() - fs.statSync(old).mtimeMs > 600000) fs.rmSync(old, { recursive: true, force: true }); } catch {}
  }
}
else if (process.platform === 'darwin') app.setPath('userData', path.join(app.getPath('appData'), 'Bubble desktop development'));

const CLOSED = { width: 220, height: 116 };
const OPEN = { width: 880, height: 600 };
const SHORTCUT = 'Control+Alt+Space';
// Listening needs a program and a model that this version doesn't bring, so all of it stays off.
const VOICE = false;

let win = null;
let isOpen = false;
let anchor = null; // { x: middle of the ghost, y: top of the closed window }
let closedSize = { ...CLOSED };
let dragFrom = null;
const turn = new Turn();
let shrinking = Promise.resolve();
let assistant, store, hands, keys, voice, timers, notes;
let settings = { theme: 'system', connection: 'api', provider: 'anthropic', models: {}, baseUrl: '', allowPictures: true, alwaysControl: false, allowed: [], allowAll: false, speak: true };

const fold = new Fold({ isFocused: () => !!win && !win.isDestroyed() && win.isFocused(), fold: closeWindow });

const file = (name) => path.join(app.getPath('userData'), name);
const readJSON = (name) => { try { return files.readJSON(file(name), (v) => v && typeof v === 'object' && !Array.isArray(v)); } catch { return null; } };
function writeJSON(name, value) {
  try {
    files.saveJSON(file(name), value);
  } catch (error) { console.error(`Could not save ${name}: ${error.code || 'error'}`); }
}

// MARK: The other parts, with simple stand-ins while they are missing.

function part(name) {
  try { return require(name); } catch (error) {
    if (error.code !== 'MODULE_NOT_FOUND') console.error(`${name} failed to load: ${error.message}`);
    return null;
  }
}

function standInStore() {
  const chats = [];
  const find = (id) => chats.find((c) => c.id === id);
  return {
    list: () => chats,
    get: find,
    create: () => {
      const chat = { id: `${Date.now()}-${chats.length}`, title: '', messages: [], updated: Date.now() };
      chats.unshift(chat);
      return chat;
    },
    remove: (id) => { const i = chats.findIndex((c) => c.id === id); if (i >= 0) chats.splice(i, 1); },
    rename: (id, name) => { if (find(id)) find(id).title = name; },
    pin: (id, on) => { if (find(id)) find(id).pinned = on; },
    append: (id, message) => {
      const chat = find(id);
      if (!chat) return;
      chat.messages.push(message);
      chat.title ||= String(message.text || '').slice(0, 60);
      chat.updated = Date.now();
    },
  };
}

const standInKeys = {
  save: async () => { throw new Error('Saving keys is not ready yet.'); },
  has: async () => false,
  remove: async () => {},
  use: async () => null,
};

function standInAssistant() {
  const a = new EventEmitter();
  a.send = (chatId, text) => {
    store.append(chatId, { fromUser: true, text, sent: Date.now() });
    const reply = { fromUser: false, text: 'The AI part of Bubble is not here yet.', sent: Date.now() };
    store.append(chatId, reply);
    a.emit('message', { chatId, message: reply });
    a.emit('busy', false);
  };
  a.stop = () => a.emit('busy', false);
  a.answer = () => {};
  return a;
}

function connectParts() {
  store = part('./store') || standInStore();
  keys = part('./keys') || standInKeys;
  hands = part('./hands') || { tools: [], screenText: async () => null, judge: () => ({ risk: 'never', why: '' }), describe: () => '', run: async () => ({ text: 'Not ready', isError: true }), stopEverything: () => {} };
  try { notes = new (part('./notes').Notes)(); } catch (error) { notes = null; console.error(`Notes: ${error.message}`); }
  try {
    timers = new (part('./timers').Timers)({ file: file('timers.json') });
    timers.on('change', (list) => { tell('timers', list); try { notes?.clock(list); } catch {} });
    timers.on('done', ({ label, text }) => {
      let up = false;
      try { up = !!notes?.alert(text); } catch {}
      if (!up) shell.beep(); // The note brings its own sound.
      tell('timer-done', { label, text });
    });
  } catch (error) { timers = null; console.error(`Timers: ${error.message}`); }
  try {
    const Voice = VOICE && part('./voice')?.Voice;
    if (Voice) {
      voice = new Voice({ folder: file('voice'), helpers: app.isPackaged ? path.join(process.resourcesPath, 'helpers') : path.join(__dirname, '..', 'helpers') });
      voice.on('status', (status) => tell('voice', status));
      voice.on('error', () => {}); // Shown through its status.
    }
  } catch (error) { voice = null; console.error(`Voice: ${error.message}`); }

  hands.setMakeWay?.(letThrough);
  hands.setLiesOver?.((place) => {
    // The big window, the small one with a question under it, and the notes.
    return BrowserWindow.getAllWindows().some((one) => {
      if (one.isDestroyed() || !one.isVisible()) return false;
      const own = one.getBounds();
      return place.x < own.x + own.width && place.x + place.w > own.x && place.y < own.y + own.height && place.y + place.h > own.y;
    });
  });
  const run = hands.run;
  hands = { ...hands, run: async (call, signal) => { if (hands.ACTING?.has(call.name)) await stepAside(); return run(call, signal); } };
  const made = part('./assistant');
  if (made?.Assistant) {
    try { assistant = new made.Assistant({ hands, store, settings, keys, own: [timers, notes] }); } catch (error) { console.error(`Assistant: ${error.message}`); }
  }
  assistant ||= standInAssistant();
  assistant.on('settings', () => tell('settings', shownSettings()));
  assistant.on('busy', (busy) => fold.working(!!busy)); // first, so that the page knows the window is closed when the answer comes
  for (const name of ['message', 'step', 'ask', 'busy', 'error']) {
    assistant.on(name, (value) => tell(name, name === 'error' ? String(value?.message || value) : value));
  }
}

const tell = (name, value) => { if (win && !win.isDestroyed()) win.webContents.send(name, value); };

// MARK: The window

const clamp = (value, low, high) => Math.min(Math.max(value, low), Math.max(low, high));
const areaAt = (point) => screen.getDisplayNearestPoint({ x: Math.round(point.x), y: Math.round(point.y) }).workArea;

function keepOnScreen(point) {
  const area = areaAt(point);
  return { x: Math.round(clamp(point.x, area.x + 40, area.x + area.width - 40)), y: Math.round(clamp(point.y, area.y, area.y + area.height - CLOSED.height)) };
}

function closedBounds() {
  const area = areaAt(anchor);
  const { width, height } = closedSize;
  return {
    x: Math.round(clamp(anchor.x - width / 2, area.x, area.x + area.width - width)),
    y: Math.round(clamp(anchor.y, area.y, area.y + area.height - height)),
    width, height,
  };
}

function openBounds() {
  const area = areaAt(anchor);
  const width = Math.min(OPEN.width, area.width - 24);
  const height = Math.min(OPEN.height, area.height - 24);
  return {
    x: Math.round(clamp(anchor.x - width / 2, area.x + 12, area.x + area.width - width - 12)),
    y: Math.round(clamp(anchor.y, area.y + 12, area.y + area.height - height - 12)),
    width, height,
  };
}

// A window that cannot be resized by hand also refuses new sizes on some systems.
function place(bounds) {
  if (!win || win.isDestroyed()) return;
  win.setResizable(true);
  win.setBounds(bounds);
  win.setResizable(false);
}

function openWindow() {
  if (!win) return;
  if (!isOpen) {
    isOpen = true;
    fold.opened();
    if (process.platform !== 'linux') { win.setFocusable(true); win.setSkipTaskbar(true); }
    const from = closedBounds(), to = openBounds();
    closedSize = { ...CLOSED }; // the page says so again when something is under the pill
    const { round } = turn.start(250, () => place(openBounds()));
    tell('open', { open: true, round, spot: spotIn(from, to) });
  }
  if (!shot) { win.show(); win.focus(); }
}

/** Where the closed window lies in the open one, so that the bubble doesn't move when the window jumps. */
const spotIn = (small, big) => ({ x: small.x - big.x, y: small.y - big.y, w: small.width, h: small.height, width: big.width, height: big.height });

/** Resolves when the window is small, or was opened again. */
function closeWindow() {
  if (!win || !isOpen) return shrinking;
  isOpen = false;
  fold.closed();
  // The page plays the way back first, then the window shrinks.
  const { round, done } = turn.start(1000, () => {
    if (win && !win.isDestroyed()) shrink(win, { place: () => place(closedBounds()), still: () => !isOpen, visible: !shot });
  });
  const now = win.getBounds(), big = openBounds(); // it may have been moved by hand, or not have grown yet
  tell('open', { open: false, round, spot: spotIn(closedBounds(), now.width === big.width ? now : big) });
  shrinking = done;
  return done;
}

/** The big window would lie over what Bubble clicks, so it shrinks first. Questions and the answer show under the logo. */
async function stepAside() {
  if (shot || (!isOpen && !turn.waiting)) return;
  await closeWindow();
  await new Promise((done) => setTimeout(done, 180)); // for the system to follow
}

/** Also the small window lies on top. While the mouse is at work, clicks go through it. */
async function letThrough(work) {
  const own = win && !win.isDestroyed() && !shot ? win : null;
  own?.setIgnoreMouseEvents(true);
  try { return await work(); } finally { if (own && !own.isDestroyed()) own.setIgnoreMouseEvents(false); }
}

function createWindow() {
  const saved = readJSON('window.json');
  const main = screen.getPrimaryDisplay().workArea;
  anchor = keepOnScreen(Number.isFinite(saved?.x) && Number.isFinite(saved?.y) ? saved : { x: main.x + main.width / 2, y: main.y + 8 });

  win = new BrowserWindow({
    ...closedBounds(),
    show: false,
    frame: false,
    transparent: true,
    backgroundColor: '#00000000',
    hasShadow: false,
    resizable: false,
    maximizable: false,
    minimizable: false,
    fullscreenable: false,
    skipTaskbar: true,
    alwaysOnTop: true,
    acceptFirstMouse: true,
    // Linux cannot switch this later, so there the window simply isn't given focus until a click.
    focusable: process.platform === 'linux',
    title: 'Bubble',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
      backgroundThrottling: !shot,
      devTools: !app.isPackaged,
    },
  });
  win.on('blur', () => fold.blurred());
  win.on('focus', () => {
    fold.focused();
    // Linux: a click on the pill, or a window manager that gives every new window the keyboard. The app in use gets it back.
    if (process.platform === 'linux' && !shot) setTimeout(() => { if (win && !isOpen && win.isFocused()) hands.handBack?.(); }, 300);
  });
  win.setAlwaysOnTop(true, 'screen-saver');
  win.setMenu(null);
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (event) => event.preventDefault());
  win.once('ready-to-show', () => { if (!shot) win.showInactive(); });
  // The notes have windows of their own, which must not keep Bubble alive.
  win.on('closed', () => { win = null; app.quit(); });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'), shot ? { query: { still: '1' } } : undefined);
  // Only now is there someone to tell about a timer that ended while Bubble was closed.
  if (!shot) win.webContents.once('did-finish-load', () => timers?.start());
  if (shot) win.webContents.once('did-finish-load', () => takeShot().catch((error) => { console.error(error); app.exit(1); }));
}

// MARK: Calls from the window

function handle(channel, work) {
  ipcMain.handle(channel, (event, ...args) => {
    if (!win || event.sender !== win.webContents || event.senderFrame !== win.webContents.mainFrame) throw new Error('Not allowed');
    return work(...args);
  });
}
const listen = (channel, work) => ipcMain.on(channel, (event, ...args) => { if (win && event.sender === win.webContents) work(...args); });

const PROVIDERS = ['anthropic', 'openai', 'openrouter', 'groq', 'mistral', 'xai', 'deepseek', 'custom'];
const provider = (p) => { if (!PROVIDERS.includes(p)) throw new Error('Unknown provider'); return p; };

const cliFound = () => !!part('./brain/cli')?.findClaude();

let lacks = []; // what has to be installed first, on Linux
const findLacks = async () => {
  try { lacks = (await hands.missing?.()) || []; } catch { lacks = []; }
  try { hands.limited = (await hands.limits?.()) || null; } catch { hands.limited = null; } // The same object the assistant holds.
};
const shownSettings = () => ({ ...settings, platform: process.platform, cliFound: cliFound(), lacks, cannot: hands.limited?.note || '' });

const words = (v, most) => { if (typeof v !== 'string' || v.length > most) throw new Error('Not allowed'); return v; };
const known = (id) => words(id, 100);
const NO_VOICE = 'Voice isn’t in this version yet.';
const RATE = 16000, LONGEST = 120; // of speech, in seconds, as in voice.js

/** Sound from the window: 16-bit samples, at most two minutes. null for anything else. */
function samples(data) {
  const bytes = data instanceof ArrayBuffer ? new Uint8Array(data) : ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : null;
  if (!bytes || !bytes.length || bytes.length % 2 || bytes.length > LONGEST * RATE * 2) return null;
  return new Int16Array(bytes.slice().buffer);
}

const { KINDS = [] } = part('./assistant') || {};
const checks = {
  theme: (v) => ['system', 'light', 'dark'].includes(v),
  connection: (v) => ['api', 'cli'].includes(v),
  provider: (v) => PROVIDERS.includes(v),
  models: (v) => !!v && typeof v === 'object' && !Array.isArray(v) && Object.keys(v).length <= 20 && Object.entries(v).every(([k, m]) => k.length < 40 && typeof m === 'string' && m.length < 200),
  baseUrl: (v) => typeof v === 'string' && v.length < 500 && (v === '' || /^https?:\/\/[^\s]+$/.test(v)),
  allowPictures: (v) => typeof v === 'boolean',
  alwaysControl: (v) => typeof v === 'boolean',
  allowed: (v) => Array.isArray(v) && v.length <= KINDS.length && v.every((k) => KINDS.includes(k)),
  allowAll: (v) => typeof v === 'boolean',
  speak: (v) => typeof v === 'boolean',
};

// An error from the key store or a provider must never carry the key back to the screen.
const clean = (error, secret) => {
  let text = String(error?.message || error || 'Something went wrong.');
  if (secret) text = text.split(secret).join('…');
  return text.slice(0, 300);
};

function register() {
  handle('chats:list', () => store.list());
  handle('chats:get', (id) => store.get(known(id)));
  handle('chats:new', () => store.create());
  handle('chats:delete', (id) => {
    // An answer for a chat that is gone has nowhere to go.
    if (assistant.turn?.chatId === known(id)) assistant.stop();
    store.remove(id);
  });
  handle('chats:rename', (id, name) => store.rename(known(id), words(name, 10000).slice(0, 200)));
  handle('chats:pin', (id, on) => store.pin(known(id), on === true));

  handle('send', (chatId, text) => {
    known(chatId);
    words(text, 200000);
    Promise.resolve()
      .then(() => assistant.send(chatId, text))
      .catch((error) => { tell('error', clean(error)); tell('busy', false); });
  });
  handle('stop', () => { assistant.stop(); try { hands.stopEverything(); } catch {} });
  handle('answer', (value) => { if (['yes', 'no', 'always'].includes(value)) assistant.answer(value); });

  handle('asked', () => assistant.verdict?.shown || null); // the page looks again, should a message have been lost
  handle('settings:get', shownSettings);
  handle('settings:set', (key, value) => {
    if (typeof key !== 'string' || !Object.hasOwn(checks, key) || !checks[key](value)) return shownSettings();
    // A kind is only added by “Always allow” on its own question; here it can only be taken back.
    if (key === 'allowed') value = value.filter((k) => settings.allowed.includes(k));
    settings[key] = value; // The same object the assistant holds.
    if (key === 'allowAll') { if (value) settings.alwaysControl = true; else settings.allowed = []; }
    writeJSON('settings.json', settings);
    if (key === 'theme') nativeTheme.themeSource = value;
    return shownSettings();
  });

  handle('keys:save', async (p, key) => {
    const secret = typeof key === 'string' && key.length < 2000 ? key.trim() : '';
    try {
      if (!secret) throw new Error('Paste a key first.');
      await keys.save(provider(p), secret);
      return { ok: true };
    } catch (error) { return { ok: false, error: clean(error, secret) }; }
  });
  handle('keys:has', async (p) => {
    // Your own server may need no key: its address is enough.
    if (provider(p) === 'custom' && settings.baseUrl) return true;
    try { return !!(await keys.has(p)); } catch { return false; }
  });
  handle('keys:remove', async (p) => {
    try { await keys.remove(provider(p)); return { ok: true }; } catch (error) { return { ok: false, error: clean(error) }; }
  });

  handle('models:list', async (p) => {
    let secret = '';
    try {
      provider(p);
      const api = part('./brain/api');
      if (!api) return { ok: true, models: [] };
      // A custom server's key is fetched by the brain itself, tied to its address.
      secret = p === 'custom' ? '' : (await keys.use(p)) || '';
      return { ok: true, models: await api.listModels(p, { key: secret, baseUrl: settings.baseUrl }) };
    } catch (error) { return { ok: false, error: clean(error, secret), models: [] }; }
  });

  handle('voice:status', () => voice?.status() || { ready: false, model: false, engine: false, downloading: false, progress: 0, size: '', why: NO_VOICE });
  handle('voice:download', async () => {
    if (!voice) return { ok: false, error: NO_VOICE };
    try { await voice.download(); return { ok: true }; } catch (error) { return { ok: false, error: clean(error) }; }
  });
  handle('voice:cancel', () => { voice?.cancelDownload(); });
  handle('voice:transcribe', async (data) => {
    if (!voice) return { ok: false, text: '', error: NO_VOICE };
    const pcm = samples(data);
    if (!pcm) return { ok: false, text: '', error: 'That recording was empty or too long.' };
    try { return { ok: true, text: String(await voice.transcribe(pcm) || '').slice(0, 20000), error: '' }; } catch (error) { return { ok: false, text: '', error: clean(error) }; }
  });

  handle('timers:list', () => timers?.list() || []);
  handle('timers:cancel', (id) => (timers?.cancel(known(id)) || 0) > 0);
  // The page itself may not touch the clipboard.
  handle('copy', (text) => { clipboard.writeText(words(text, 1000000)); return true; });

  handle('window:open', openWindow);
  handle('window:close', () => { closeWindow(); });
  handle('app:quit', () => app.quit());
  handle('app:version', () => `${app.getVersion()} beta`);
  handle('lacks', async () => { await findLacks(); return shownSettings(); });

  listen('window:drag', (phase) => {
    if (isOpen || turn.waiting) return;
    const cursor = screen.getCursorScreenPoint();
    if (phase === 'start') dragFrom = { cursor, anchor: { ...anchor } };
    else if (dragFrom && phase === 'move') {
      anchor = keepOnScreen({ x: dragFrom.anchor.x + cursor.x - dragFrom.cursor.x, y: dragFrom.anchor.y + cursor.y - dragFrom.cursor.y });
      place(closedBounds());
    } else if (dragFrom && phase === 'end') {
      dragFrom = null;
      writeJSON('window.json', anchor);
    }
  });

  listen('window:ready', (round) => turn.ready(round));

  listen('window:page', (page) => { fold.page = page === 'settings' ? 'settings' : 'chat'; });

  // The closed window grows for the question box and shrinks again.
  listen('window:size', (width, height) => {
    if (!Number.isFinite(width) || !Number.isFinite(height)) return;
    closedSize = { width: Math.round(clamp(width, CLOSED.width, 420)), height: Math.round(clamp(height, CLOSED.height, 460)) };
    if (!isOpen && !turn.waiting) place(closedBounds());
  });

  listen('link:open', (url) => { if (typeof url === 'string' && /^https?:\/\//i.test(url)) shell.openExternal(url).catch(() => {}); });
}

// MARK: Development pictures (never in a packaged app)

async function takeShot() {
  const run = (code) => win.webContents.executeJavaScript(code);
  const wait = (ms) => new Promise((done) => setTimeout(done, ms));
  await wait(400);
  // New closed views say so by their name, such as closed-listening, or in window.closedViews.
  const more = await run('Array.isArray(window.closedViews) ? window.closedViews : []');
  if (!['hover', 'ask', ...more].includes(view) && !view.startsWith('closed')) openWindow();
  await run(`window.demo(${JSON.stringify(view)})`);
  await wait(900);
  const picture = await win.webContents.capturePage();
  fs.writeFileSync(shot, picture.toPNG());
  app.quit();
}

// MARK: Permissions

const PAGE = path.join(__dirname, 'renderer', 'index.html');
function isOwnPage(address) { try { return fileURLToPath(new URL(address).href.split(/[?#]/)[0]) === PAGE; } catch { return false; } }

/** The microphone, for Bubble's own window only. Never the camera, the screen or anything else. */
function guardPermissions() {
  const own = (contents) => !!win && !win.isDestroyed() && contents === win.webContents && isOwnPage(contents.getURL());
  session.defaultSession.setPermissionRequestHandler((contents, permission, done, details) => {
    const types = details?.mediaTypes || [];
    done(VOICE && permission === 'media' && own(contents) && details.isMainFrame === true && types.length === 1 && types[0] === 'audio');
  });
  session.defaultSession.setPermissionCheckHandler((contents, permission, _origin, details) =>
    VOICE && permission === 'media' && own(contents) && details?.isMainFrame === true && details.mediaType === 'audio');
  session.defaultSession.setDevicePermissionHandler(() => false);
}

// MARK: Start

const unsafe = sandbox.refusal({ hasSwitch: (name) => app.commandLine.hasSwitch(name) });
if (unsafe) sandbox.refuse(unsafe, { app, dialog }).catch(() => {});
else if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on('second-instance', openWindow);
  app.whenReady().then(() => {
    app.dock?.hide();
    guardPermissions();
    const saved = readJSON('settings.json');
    // Paying could be allowed for good in an older version. Never in this one.
    if (Array.isArray(saved?.allowed)) saved.allowed = saved.allowed.filter((k) => KINDS.includes(k));
    for (const [key, value] of Object.entries(saved || {})) if (Object.hasOwn(checks, key) && checks[key](value)) settings[key] = value;
    nativeTheme.themeSource = argument('theme') || settings.theme;
    connectParts();
    if (process.platform === 'linux') findLacks(); // Windows is asked when Permissions opens
    register();
    createWindow();
    if (!shot) globalShortcut.register(SHORTCUT, () => (isOpen ? closeWindow() : openWindow()));
    for (const change of ['display-added', 'display-removed', 'display-metrics-changed']) screen.on(change, () => { try { notes?.screensChanged(); } catch {} });
    screen.on('display-metrics-changed', () => { if (win) place(isOpen ? openBounds() : closedBounds()); });
    screen.on('display-removed', () => { if (win) { anchor = keepOnScreen(anchor); place(isOpen ? openBounds() : closedBounds()); } });
  });
  app.on('will-quit', () => {
    globalShortcut.unregisterAll();
    for (const end of [() => assistant?.stop(), () => hands?.stopEverything(), () => voice?.stop(), () => timers?.stop(), () => notes?.stop()]) try { end(); } catch {}
  });
  app.on('window-all-closed', () => app.quit());
}
