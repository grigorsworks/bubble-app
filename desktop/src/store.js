'use strict';
// Chats, in userData/chats.json. Settings belong to main.js; setSetting only adds what the brain must remember.
const path = require('path');
const { randomUUID } = require('crypto');
const files = require('./brain/files');

const title = (t) => (t.length > 80 ? t.slice(0, 80) + '…' : t);
const copy = (v) => JSON.parse(JSON.stringify(v));

class Store {
  constructor(dir) { this.dir = dir || null; this.chats = null; }

  _file(name) {
    if (!this.dir) this.dir = require('electron').app.getPath('userData');
    return path.join(this.dir, name);
  }

  _read(name, ok) {
    return files.readJSON(this._file(name), ok);
  }

  _write(name, value) { files.saveJSON(this._file(name), value); }

  _load() {
    if (!this.chats) {
      // One odd chat must not take the others with it.
      this.chats = (this._read('chats.json', Array.isArray) || []).filter((c) => c && typeof c.id === 'string' && Array.isArray(c.messages))
        .map((c) => ({ ...c, title: String(c.title || 'New chat'), updated: Number(c.updated) || 0, messages: c.messages.filter((m) => m && typeof m === 'object') }));
    }
    return this.chats;
  }

  _save() { this._write('chats.json', this.chats); }
  _find(id) { return this._load().find((c) => c.id === id); }

  /** Newest first, with their messages (for search). */
  list() { return copy([...this._load()].sort((a, b) => b.updated - a.updated)); }

  get(id) { const c = this._find(id); return c ? copy(c) : null; }

  create() {
    const chats = this._load();
    // Reuse an empty chat rather than piling them up.
    let chat = chats.find((c) => !c.messages.length && !c.named && !c.pinned);
    if (chat) chat.updated = Date.now();
    else {
      chat = { id: randomUUID(), title: 'New chat', messages: [], updated: Date.now(), pinned: false };
      chats.push(chat);
    }
    this._save();
    return copy(chat);
  }

  remove(id) { this.chats = this._load().filter((c) => c.id !== id); this._save(); }

  rename(id, name) {
    const c = this._find(id);
    name = String(name || '').replace(/\s+/g, ' ').trim();
    if (!c || !name) return;
    c.title = title(name);
    c.named = true;
    this._save();
  }

  pin(id, on) { const c = this._find(id); if (c) { c.pinned = !!on; this._save(); } }

  /** Adds a message, or replaces the one with the same id. Returns it, or null when the chat is gone. */
  append(id, message) {
    const c = this._find(id);
    if (!c) return null;
    const m = { id: randomUUID(), sent: Date.now(), ...message };
    const i = c.messages.findIndex((x) => x.id === m.id);
    if (i >= 0) c.messages[i] = m;
    else {
      if (!c.messages.length && !c.named && m.fromUser) c.title = title(String(m.text || 'New chat'));
      c.messages.push(m);
    }
    c.updated = Date.now();
    this._save();
    return copy(m);
  }

  /** Puts one value into settings.json, keeping the others as they are on disk now. */
  setSetting(key, value) {
    const settings = this._read('settings.json', (v) => v && typeof v === 'object') || {};
    settings[key] = value;
    this._write('settings.json', settings);
  }
}

module.exports = new Store();
module.exports.Store = Store;
