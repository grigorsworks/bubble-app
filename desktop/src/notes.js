'use strict';
// Bubble's own notes on the screen, and the timers' countdown. Each is a small window that lets clicks through,
// never takes the focus and stays on top. Words only: the page writes them as plain text.
const path = require('path');
const { tidy } = require('./timers');

const MOST = 8;
const ALERT = 20000;
const SIZES = { small: 0.8, medium: 1, large: 1.6, big: 1.6, huge: 2.6 };
const COLOURS = { orange: '#ff8e3a', red: '#e5484d', green: '#30a46c', blue: '#3b82f6', yellow: '#ffd60a', purple: '#8e4ec6', pink: '#e93d82', black: '#1a1a1a', white: '#ffffff', grey: '#8b8d98', gray: '#8b8d98' };

const clamp = (n, low, high) => Math.min(Math.max(n, low), Math.max(low, high));

function colour(text) {
  const t = String(text == null ? '' : text).trim().toLowerCase();
  return Object.hasOwn(COLOURS, t) ? COLOURS[t] : /^#[0-9a-f]{6}$/.test(t) ? t : null;
}
function size(value) {
  const t = String(value == null ? '' : value).trim().toLowerCase();
  if (Object.hasOwn(SIZES, t)) return SIZES[t];
  const n = t ? Number(t) : NaN;
  return Number.isFinite(n) ? clamp(n, 0.6, 4) : 1;
}
/** "x,y" in thousandths of the screen. */
function place(value) {
  const m = /^\s*\(?\s*(-?\d+(?:\.\d+)?)\s*[, ]\s*(-?\d+(?:\.\d+)?)\s*\)?\s*$/.exec(String(value == null ? '' : value));
  return m ? { x: clamp(Number(m[1]), 0, 1000), y: clamp(Number(m[2]), 0, 1000) } : { x: 500, y: 200 };
}

class Notes {
  constructor({ electron = require('electron') } = {}) {
    this.electron = electron;
    this.up = []; // {win, alert}
    this.clockCard = null;
    this.timers = [];
    this.tool = {
      name: 'note',
      description: 'Put a note of your own on the screen, wherever you like. Each call adds one, so several can be up at once; they stay until you clear them.',
      parameters: {
        type: 'object', required: [], additionalProperties: false,
        properties: {
          text: { type: 'string', description: 'The words, short' },
          place: { type: 'string', description: 'Where its middle goes: x,y from 0,0 (top left of the screen) to 1000,1000 (bottom right). Default 500,200' },
          size: { type: ['string', 'number'], description: 'small, medium, large, huge, or a number from 0.6 to 4. Default medium' },
          color: { type: 'string', description: 'orange, red, green, blue, yellow, purple, pink, black, white, grey, or #RRGGBB. Default: the usual card' },
          clear: { type: ['boolean', 'string'], description: 'true to take every note away' },
        },
      },
    };
    this.listener = (event, width, height) => {
      const card = [...this.up, this.clockCard].find((c) => c && !c.win.isDestroyed() && c.win.webContents === event.sender);
      if (card && Number.isFinite(width) && Number.isFinite(height)) this._settle(card, width, height);
    };
    electron.ipcMain.on('note:size', this.listener);
  }

  _card(area, at, data, more = {}) {
    const { BrowserWindow } = this.electron;
    const win = new BrowserWindow({
      x: Math.round(area.x), y: Math.round(area.y), width: 40, height: 30, show: false, frame: false, transparent: true, backgroundColor: '#00000000', hasShadow: false,
      resizable: false, movable: false, minimizable: false, maximizable: false, closable: true, fullscreenable: false, focusable: false, skipTaskbar: true,
      alwaysOnTop: true, title: 'Bubble note',
      webPreferences: {
        preload: path.join(__dirname, 'notes-preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true, spellcheck: false,
        backgroundThrottling: false, devTools: false, autoplayPolicy: 'no-user-gesture-required',
      },
    });
    const card = { win, area, at, shown: false, ...more };
    win.setIgnoreMouseEvents(true);
    win.setAlwaysOnTop(true, 'screen-saver');
    if (process.platform === 'darwin') win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true });
    win.setMenu(null);
    win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    win.webContents.on('will-navigate', (event) => event.preventDefault());
    win.webContents.once('did-finish-load', () => { if (!win.isDestroyed()) win.webContents.send('note', card.data); });
    win.on('closed', () => {
      clearTimeout(card.leaving);
      this.up = this.up.filter((c) => c !== card);
      if (this.clockCard === card) this.clockCard = null;
    });
    card.data = data;
    win.loadFile(path.join(__dirname, 'notes', 'index.html')).catch(() => {});
    return card;
  }

  /** The page has measured its words: the window takes that size, wholly on the screen. */
  _settle(card, width, height) {
    const { area, at, win } = card;
    const w = Math.round(clamp(width, 20, area.width)), h = Math.round(clamp(height, 20, area.height));
    const x = card.corner ? area.x + area.width - w - 6 : clamp(area.x + (at.x / 1000) * area.width - w / 2, area.x, area.x + area.width - w);
    const y = card.corner ? area.y + 6 : clamp(area.y + (at.y / 1000) * area.height - h / 2, area.y, area.y + area.height - h);
    win.setResizable(true); // Some systems refuse a new size otherwise.
    win.setBounds({ x: Math.round(x), y: Math.round(y), width: w, height: h });
    win.setResizable(false);
    if (!card.shown) { card.shown = true; win.showInactive(); }
  }

  /** false when there is nothing to say. */
  show(text, { at = place(), scale = 1, fill = null, alert = false, chime = false } = {}) {
    const words = tidy(text, 240);
    if (!words) return false;
    const { screen } = this.electron;
    const area = (alert ? screen.getPrimaryDisplay() : screen.getDisplayNearestPoint(screen.getCursorScreenPoint())).workArea;
    const card = this._card(area, at, { text: words, size: scale, color: fill, chime }, { alert });
    this.up.push(card);
    if (alert) card.leaving = setTimeout(() => this._close(card), ALERT);
    while (this.up.length > MOST) this._close(this.up[0]);
    return true;
  }

  /** A timer has ended: a large note at the top of the main screen, with a sound, gone after twenty seconds. */
  alert(text) { return this.show('⏰ ' + tidy(text, 200), { at: { x: 500, y: 100 }, scale: 1.7, fill: COLOURS.orange, alert: true, chime: true }); }

  /** The countdown at the top right of the main screen; the page counts by itself. */
  clock(timers) {
    this.timers = timers;
    if (!timers.length) { if (this.clockCard) this._close(this.clockCard); return; }
    const data = { timers: timers.map(({ label, ends, reminder }) => ({ label, ends, reminder: !!reminder })) };
    if (!this.clockCard) this.clockCard = this._card(this.electron.screen.getPrimaryDisplay().workArea, null, data, { corner: true });
    else {
      this.clockCard.data = data; // Also when the page is still loading.
      this.clockCard.win.webContents.send('note', data);
    }
  }

  _close(card) {
    this.up = this.up.filter((c) => c !== card);
    if (this.clockCard === card) this.clockCard = null;
    clearTimeout(card.leaving);
    if (!card.win.isDestroyed()) card.win.destroy();
  }

  /** Takes every note away. The countdown stays. */
  clear() { for (const card of [...this.up]) this._close(card); }

  /** Screens were added, removed or changed. */
  screensChanged() {
    if (this.clockCard) { this._close(this.clockCard); this.clock(this.timers); }
  }

  stop() {
    this.clear();
    if (this.clockCard) this._close(this.clockCard);
    this.electron.ipcMain.removeListener('note:size', this.listener);
  }

  // The tool

  describe(args) { return String(args.clear).trim().toLowerCase() === 'true' ? 'Clearing the notes' : 'Putting up a note'; }

  run(args) {
    if (String(args.clear).trim().toLowerCase() === 'true') { this.clear(); return { text: 'Every note is gone.' }; }
    const words = tidy(args.text, 200);
    if (!words) return { text: 'A note needs text, or clear: true to take the notes away.', isError: true };
    try {
      this.show(words, { at: place(args.place == null ? args.at : args.place), scale: size(args.size), fill: colour(args.color == null ? args.colour : args.color) });
    } catch { return { text: 'The note could not be put up.', isError: true }; }
    return { text: 'The note is up. It stays until you clear it.' };
  }
}

module.exports = { Notes, colour, size, place, MOST };
