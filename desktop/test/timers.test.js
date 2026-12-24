'use strict';
// Plain `node test/timers.test.js`. Timers with a made-up clock, notes with made-up windows.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { EventEmitter } = require('events');
const { Timers, time, shown } = require('../src/timers');
const { Notes, colour, size, place } = require('../src/notes');

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-timers-'));
const file = path.join(dir, 'timers.json');
const test = (name, work) => { work(); console.log('ok -', name); };
let now = new Date(2026, 11, 23, 14, 0, 0).getTime();
const make = () => { const t = new Timers({ file, now: () => now }); t.told = []; t.on('done', (d) => t.told.push(d)); return t; };

test('times of day', () => {
  const at = (text, hour = 14) => { const d = time(text, new Date(2026, 11, 23, hour, 0)); return d && `${d.getDate()} ${d.getHours()}:${String(d.getMinutes()).padStart(2, '0')}`; };
  assert.deepStrictEqual(['17:00', '5pm', '5:30 pm', '5 p.m.', '5', '9', '13:00', '12am', '12pm', '17.30'].map((t) => at(t)),
    ['23 17:00', '23 17:00', '23 17:30', '23 17:00', '23 17:00', '23 21:00', '24 13:00', '24 0:00', '24 12:00', '23 17:30']);
  assert.strictEqual(at('9', 8), '23 9:00');
  for (const bad of ['', 'soon', '25:00', '13pm', '0am', '5:75', '5m', '1:2:3', null]) assert.strictEqual(at(bad), null, String(bad));
  assert.deepStrictEqual([shown(299000), shown(3723000), shown(-5)], ['4:59', '1:02:03', '0:00']);
});

test('set, list, stop by words, at most six', () => {
  const t = make();
  assert.strictEqual(t.run({}).text, 'No timer is running.');
  assert(/^Set\. It ends at .* Running: tea, 10:00 left\.$/.test(t.run({ minutes: '10', label: ' tea\n' }).text));
  assert(t.run({ at: '5pm', label: 'call Leah' }).text.includes('call Leah, at '));
  for (const bad of [{ minutes: 0 }, { minutes: -1 }, { minutes: 'nan' }, { minutes: 1441 }, { at: 'soon' }]) assert.strictEqual(t.run(bad).isError, true, JSON.stringify(bad));
  assert.strictEqual(t.run({ cancel: 'TEA' }).text.slice(0, 11), 'Stopped 1. ');
  assert(t.run({ cancel: 'eggs' }).text.startsWith('There was no such timer.'));
  for (let i = 0; i < 5; i++) t.run({ minutes: 5 });
  assert(t.run({ minutes: 5 }).isError);
  assert.strictEqual(t.cancel(t.list()[0].id), 1);
  assert.strictEqual(t.run({ cancel: 'all' }).text, 'Stopped 5. No timer is running.');
  t.stop();
});

test('kept over a restart; one that ended meanwhile is told once', () => {
  const a = make();
  a.run({ minutes: 1, label: 'tea' });
  a.run({ minutes: 60 });
  a.stop();
  now += 11 * 60000;
  const b = make();
  b.start();
  assert.deepStrictEqual(b.told.map((d) => d.text), ['tea: time is up (10 min ago)']);
  assert.strictEqual(b.list().length, 1);
  b.stop();
  const c = make();
  c.start();
  assert.deepStrictEqual([c.told.length, c.list().length], [0, 1]);
  now += 50 * 60000;
  c._refresh();
  assert.deepStrictEqual(c.told.map((d) => d.text), ['Your timer is done']);
  assert.strictEqual(c.tick, null);
});

test('a damaged file or odd rows do no harm', () => {
  fs.writeFileSync(file, '[{"id":');
  const a = make(); a.start();
  assert.deepStrictEqual(a.list(), []);
  fs.writeFileSync(file, JSON.stringify([null, { id: 1 }, { id: 'x', label: 'ok', ends: now + 1000 }, { id: 'y', label: 'z', ends: 'NaN' }]));
  const b = make(); b.start();
  assert.deepStrictEqual(b.list().map((t) => t.id), ['x']);
  b.stop();
});

test('notes: colours, sizes, places', () => {
  assert.deepStrictEqual([colour('Red'), colour('#ABCDEF'), colour('url(x)'), colour('constructor')], ['#e5484d', '#abcdef', null, null]);
  assert.deepStrictEqual([size('huge'), size('9'), size('nan'), size(undefined), size('toString')], [2.6, 4, 1, 1, 1]);
  assert.deepStrictEqual([place('10, 2000'), place('x'), place(undefined)], [{ x: 10, y: 1000 }, { x: 500, y: 200 }, { x: 500, y: 200 }]);
});

test('notes: click-through, never focused, on top, on the screen, at most eight', () => {
  const windows = [];
  class BrowserWindow extends EventEmitter {
    constructor(options) {
      super();
      this.options = options; this.calls = []; this.gone = false;
      this.webContents = Object.assign(new EventEmitter(), { sent: [], send: (_n, d) => this.webContents.sent.push(d), setWindowOpenHandler() {} });
      for (const f of ['setIgnoreMouseEvents', 'setAlwaysOnTop', 'setVisibleOnAllWorkspaces', 'setMenu', 'setResizable', 'setBounds', 'showInactive', 'show', 'focus']) this[f] = (...a) => this.calls.push([f, ...a]);
      windows.push(this);
    }
    loadFile() { return Promise.resolve(); }
    isDestroyed() { return this.gone; }
    destroy() { this.gone = true; this.emit('closed'); }
  }
  const display = { workArea: { x: 0, y: 0, width: 1000, height: 800 } };
  const electron = { BrowserWindow, ipcMain: new EventEmitter(), screen: { getPrimaryDisplay: () => display, getDisplayNearestPoint: () => display, getCursorScreenPoint: () => ({ x: 0, y: 0 }) } };
  const notes = new Notes({ electron });
  const alive = () => windows.filter((w) => !w.gone);

  assert.strictEqual(notes.run({ text: ' \n' }).isError, true);
  assert(!notes.run({ text: '<img src=x onerror=alert(1)>', place: '1000,1000', color: 'red' }).isError);
  const [w] = windows;
  assert.deepStrictEqual([w.options.focusable, w.options.alwaysOnTop, w.options.webPreferences.sandbox, w.options.webPreferences.nodeIntegration], [false, true, true, false]);
  assert(w.calls.some((c) => c[0] === 'setIgnoreMouseEvents' && c[1] === true));
  w.webContents.emit('did-finish-load');
  assert.strictEqual(w.webContents.sent[0].text, '<img src=x onerror=alert(1)>');
  electron.ipcMain.emit('note:size', { sender: w.webContents }, 200, 60);
  assert.deepStrictEqual(w.calls.find((c) => c[0] === 'setBounds')[1], { x: 800, y: 740, width: 200, height: 60 });
  assert(w.calls.some((c) => c[0] === 'showInactive') && !w.calls.some((c) => c[0] === 'show' || c[0] === 'focus'));
  electron.ipcMain.emit('note:size', { sender: {} }, 5, 5); // Someone else's window.

  for (let i = 0; i < 9; i++) notes.run({ text: `n${i}` });
  assert.strictEqual(alive().length, 8);
  notes.clock([{ id: 'a', label: 'tea', ends: 5, reminder: false }]);
  assert.strictEqual(alive().length, 9);
  notes.run({ clear: true });
  assert.strictEqual(alive().length, 1, 'the countdown stays');
  notes.clock([]);
  assert.strictEqual(alive().length, 0);
  assert.strictEqual(notes.alert('tea: time is up'), true);
  notes.stop();
  assert.deepStrictEqual([alive().length, electron.ipcMain.listenerCount('note:size')], [0, 0]);
});

fs.rmSync(dir, { recursive: true, force: true });
console.log('All passed.');
