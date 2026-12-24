'use strict';
// Small files that are never left half-written: a new copy is written first, then takes the old one's place.
const fs = require('fs');
const path = require('path');

const nap = (ms) => { try { Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms); } catch { /* not allowed here: try again at once */ } };

let count = 0;
function save(file, data, options = {}) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const part = `${file}.${process.pid}-${++count}.tmp`;
  try {
    const f = fs.openSync(part, 'w', options.mode || 0o600);
    try { fs.writeFileSync(f, data); fs.fsyncSync(f); } finally { fs.closeSync(f); }
    // On Windows a virus scanner may hold the old file for a moment.
    for (let i = 0; ; i++) {
      try { fs.renameSync(part, file); return; } catch (e) {
        if (i >= 5 || !['EPERM', 'EBUSY', 'EACCES'].includes(e.code)) throw e;
        nap(20 * (i + 1));
      }
    }
  } catch (e) {
    try { fs.unlinkSync(part); } catch { /* never made */ }
    throw e;
  }
}

const saveJSON = (file, value) => save(file, JSON.stringify(value));

/** The value, or null when there is no file or it is damaged. A damaged file is kept under another name.
    A file that exists but can't be opened throws, so nobody writes over it. */
function readJSON(file, ok = () => true) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return null; throw e; }
  try {
    const value = JSON.parse(text);
    if (ok(value)) return value;
  } catch { /* damaged */ }
  try { fs.renameSync(file, file.replace(/\.json$/, `-unreadable-${Date.now()}.json`)); } catch { /* left there */ }
  return null;
}

module.exports = { save, saveJSON, readJSON };
