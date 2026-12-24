'use strict';
// API keys, encrypted by the system (Electron safeStorage) in userData/keys.bin.
// Only the brain calls use(). A key is never logged, shown or sent to the renderer.
const fs = require('fs');
const path = require('path');
const files = require('./brain/files');

// Replaceable in tests.
const env = {
  safeStorage: () => require('electron').safeStorage,
  dir: () => require('electron').app.getPath('userData'),
};

const file = () => path.join(env.dir(), 'keys.bin');

function crypt() {
  const s = env.safeStorage();
  // On Linux without a keyring Electron "encrypts" with a fixed password, which protects nothing.
  const weak = process.platform === 'linux' && s.getSelectedStorageBackend && s.getSelectedStorageBackend() === 'basic_text';
  if (!s.isEncryptionAvailable() || weak) {
    throw new Error(process.platform === 'linux'
      ? "I can't save the key safely: this computer has no password store. Install GNOME Keyring or KWallet, then try again."
      : "I can't save the key safely: the system can't encrypt it on this computer.");
  }
  return s;
}

function read() {
  let data;
  try { data = fs.readFileSync(file()); } catch (e) {
    if (e.code === 'ENOENT') return {};
    // Saving now would lose the other keys.
    throw new Error("I can't open the saved keys right now. Try again in a moment.");
  }
  try { return JSON.parse(crypt().decryptString(data)) || {}; } catch { return {}; }
}

function write(all) {
  const data = crypt().encryptString(JSON.stringify(all));
  files.save(file(), data);
}

const ALIASES = { claude: 'anthropic', google: 'gemini' };
function id(provider) {
  const p = String(provider || '').toLowerCase().replace(/[^a-z]/g, '');
  return ALIASES[p] || p;
}

async function save(provider, key) {
  key = String(key || '').trim();
  if (!key || !/^[\x21-\x7e]+$/.test(key)) throw new Error("That doesn't look like an API key.");
  crypt();
  const all = read();
  all[id(provider)] = { key };
  write(all);
}

async function has(provider) { return Object.prototype.hasOwnProperty.call(read(), id(provider)); }

async function remove(provider) {
  const all = read();
  if (!(id(provider) in all)) return;
  delete all[id(provider)];
  write(all);
}

/** The key, for the brain only. With `origin`, the key stays tied to the first address it was used with. */
async function use(provider, origin) {
  const all = read();
  const entry = all[id(provider)];
  if (!entry) return '';
  if (origin) {
    if (!entry.origin) { entry.origin = origin; write(all); }
    else if (entry.origin !== origin) throw new Error('The server address changed. Add its key again in Settings.');
  }
  return entry.key;
}

module.exports = { save, has, remove, use, id, _env: env };
