'use strict';
// Bubble's own timers and reminders. Kept in a file, so they survive a restart; one that ended while Bubble was
// closed is told once, late. Works like Timers.swift on the Mac.
const { EventEmitter } = require('events');
const { randomUUID } = require('crypto');
const files = require('./brain/files');

const MOST = 6;
const DAY = 24 * 60;
const LATE = 90000;

/** Words that fit on one line, with nothing invisible in them. */
const tidy = (text, max) => String(text == null ? '' : text).replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\s]+/gu, ' ').trim().slice(0, max).trim();

/** "4:59", "1:02:03". */
function shown(ms) {
  const s = Math.max(0, Math.ceil(ms / 1000)), two = (n) => String(n).padStart(2, '0');
  return s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
}

/** A time of day such as 17:00, 5pm, 5:30 pm or 9, as the next moment the clock shows it. A bare hour that has
    passed today means the afternoon if that is still to come. null for nonsense. */
function time(text, now = new Date()) {
  const m = /^(\d{1,2})(?:[:.](\d{2}))?([ap])?$/.exec(String(text == null ? '' : text).toLowerCase().replace(/\s/g, '').replace(/([ap])\.?m\.?$/, '$1'));
  if (!m) return null;
  let hour = Number(m[1]);
  const minute = Number(m[2] || 0);
  if (minute > 59) return null;
  if (m[3]) {
    if (hour < 1 || hour > 12) return null;
    hour = (hour % 12) + (m[3] === 'p' ? 12 : 0);
  }
  if (hour > 23) return null;
  const next = (h) => {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate(), h, minute);
    return d > now ? d : new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, h, minute);
  };
  const first = next(hour);
  if (!m[3] && hour >= 1 && hour <= 11) { const later = next(hour + 12); if (later < first) return later; }
  return first;
}

const clock = (ms, seconds) => new Date(ms).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', ...(seconds ? { second: '2-digit' } : {}) });
const good = (t) => t && typeof t === 'object' && typeof t.id === 'string' && typeof t.label === 'string' && Number.isFinite(t.ends);

/** Events: `change` (the list) and `done` ({label, text, reminder, late}). */
class Timers extends EventEmitter {
  constructor({ file, now = Date.now }) {
    super();
    Object.assign(this, { file, now, running: [], tick: null });
    this.tool = {
      name: 'timer',
      description: 'Bubble\'s own timer and reminders. It counts down on the screen and Bubble tells the user when it ends. Use it for “timer 10 minutes” and “remind me at 5 to call Leah”; never open a clock app for these. With no arguments it lists what is running.',
      parameters: {
        type: 'object', required: [], additionalProperties: false,
        properties: {
          minutes: { type: ['number', 'string'], description: 'How long from now; may be a fraction, such as 0.5. At most a day' },
          at: { type: 'string', description: 'Instead of minutes: a time of day, such as 17:00 or 5pm' },
          label: { type: 'string', description: 'A few words for what it is for, such as tea or call Leah' },
          cancel: { type: 'string', description: 'all, or words from the label of the one to stop' },
        },
      },
    };
  }

  /** Picks up what was running before. Call it when there is someone to tell. */
  start() {
    let saved = null;
    try { saved = files.readJSON(this.file, Array.isArray); } catch { /* can't be opened now */ }
    const known = new Set(this.running.map((t) => t.id));
    for (const t of saved || []) {
      if (good(t) && !known.has(t.id)) { known.add(t.id); this.running.push({ id: t.id.slice(0, 60), label: tidy(t.label, 40), ends: t.ends, reminder: t.reminder === true }); }
    }
    this.running.sort((a, b) => a.ends - b.ends);
    this._refresh();
    if (this.running.length) this._changed();
  }

  stop() { clearInterval(this.tick); this.tick = null; }

  list() { return this.running.map(({ id, label, ends, reminder }) => ({ id, label, ends, reminder })); }

  /** null when there are too many already. */
  add(label, ends, reminder = false) {
    if (this.running.length >= MOST) return null;
    const one = { id: randomUUID(), label: tidy(label, 40), ends, reminder: !!reminder };
    const all = [...this.running, one].sort((a, b) => a.ends - b.ends);
    files.saveJSON(this.file, all); // Not set when it can't be kept.
    this.running = all;
    this._changed();
    this._refresh();
    return one;
  }

  cancel(id) { return this._drop((t) => t.id === id); }

  /** Removes the ones whose label contains the words, or all of them for ''. Returns how many went. */
  cancelWords(words) { return this._drop((t) => !words || t.label.toLowerCase().includes(words.toLowerCase())); }

  _drop(which) {
    const left = this.running.filter((t) => !which(t)), gone = this.running.length - left.length;
    if (gone) { this.running = left; this._save(); this._changed(); this._refresh(); }
    return gone;
  }

  _save() { try { files.saveJSON(this.file, this.running); } catch (e) { console.error(`Could not save the timers: ${e.code || 'error'}`); } }
  _changed() { this.emit('change', this.list()); }

  _refresh() {
    const now = this.now(), done = this.running.filter((t) => t.ends <= now);
    if (done.length) {
      this.running = this.running.filter((t) => t.ends > now);
      this._save(); // First, so that none is told twice.
      this._changed();
      for (const t of done) this.emit('done', this._told(t, now - t.ends));
    }
    if (!this.running.length) return this.stop();
    // Once a second rather than one long wait: the computer may sleep, or its clock may be set.
    if (!this.tick) { this.tick = setInterval(() => this._refresh(), 1000); if (this.tick.unref) this.tick.unref(); }
  }

  _told(t, late) {
    let text = t.reminder ? (t.label ? `Reminder: ${t.label}` : 'Your reminder is due') : (t.label ? `${t.label}: time is up` : 'Your timer is done');
    const minutes = Math.floor(late / 60000);
    if (late > LATE) text += minutes < 120 ? ` (${minutes} min ago)` : minutes < 2 * DAY ? ` (${Math.floor(minutes / 60)} hours ago)` : ` (${Math.floor(minutes / DAY)} days ago)`;
    return { label: t.label, text, reminder: t.reminder, late };
  }

  // The tool

  describe(args) { return args.cancel != null && tidy(args.cancel, 40) ? 'Stopping a timer' : 'Setting a timer'; }

  _running() {
    const now = this.now();
    return this.running.length ? 'Running: ' + this.running.map((t) => `${t.label || 'timer'}, ${t.reminder ? 'at ' + clock(t.ends) : shown(t.ends - now) + ' left'}`).join('; ') + '.' : 'No timer is running.';
  }

  run(args) {
    const no = (text) => ({ text, isError: true });
    const which = tidy(args.cancel, 40);
    if (which) {
      const n = this.cancelWords(which.toLowerCase() === 'all' ? '' : which);
      return { text: (n ? `Stopped ${n}. ` : 'There was no such timer. ') + this._running() };
    }
    const minutes = args.minutes == null || args.minutes === '' ? null : Number(args.minutes);
    let ends, reminder = false;
    if (tidy(args.at, 40)) {
      const when = time(args.at, new Date(this.now()));
      if (!when) return no('That time makes no sense. Use 17:00 or 5pm.');
      ends = when.getTime();
      reminder = true;
    } else if (minutes !== null) {
      if (!(minutes * 60 >= 1 && minutes <= DAY)) return no('Say how long: minutes, at least a second and at most a day.');
      ends = this.now() + minutes * 60000;
    } else return { text: this._running() };
    if (this.running.length >= MOST) return no(`${MOST} timers are running already. Stop one first.`);
    try { this.add(args.label, ends, reminder); } catch { return no('Not set: Bubble could not save the timer on this computer.'); }
    return { text: `Set. It ends at ${clock(ends, true)}. ${this._running()}` };
  }
}

module.exports = { Timers, time, shown, tidy, MOST };
