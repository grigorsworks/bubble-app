'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs'), os = require('os'), path = require('path');
const { shrink } = require('../src/front');

function fake(focused = true) {
  const did = [], jobs = [];
  const win = { did, jobs, isFocused: () => focused, isDestroyed: () => false };
  for (const name of ['hide', 'blur', 'focus', 'show', 'showInactive', 'setFocusable']) win[name] = (...a) => did.push([name, ...a].join(' '));
  return win;
}
const go = (win, platform, more = {}) => { shrink(win, { platform, place: () => win.did.push('place'), later: (f) => win.jobs.push(f), ...more }); win.jobs.forEach((f) => f()); return win.did; };

test('Windows: hidden before anything touches the focus, never blur', () => assert.deepEqual(go(fake(), 'win32'), ['hide', 'setFocusable false', 'place', 'showInactive']));
test('Linux: with the keyboard it goes for a moment, without it nothing moves', () => {
  assert.deepEqual(go(fake(), 'linux'), ['hide', 'place', 'showInactive', 'place']);
  assert.deepEqual(go(fake(false), 'linux'), ['place']);
});
test('opened again in that moment: left alone', () => assert.deepEqual(go(fake(), 'linux', { still: () => false }), ['hide']));

test('Linux helper: hands the front back, and only looking never changes it', { skip: process.platform === 'win32' }, async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-front-')), log = path.join(dir, 'log'), active = path.join(dir, 'active');
  const script = (name, text) => fs.writeFileSync(path.join(dir, name), `#!/bin/sh\n${text}\n`, { mode: 0o755 });
  // Window 9 is Bubble's, 7 a floating video, 5 the editor the person was in, 4 an older one.
  script('xdotool', `case "$1" in
  getactivewindow) /bin/cat "${active}";; getwindowpid) [ "$2" = 9 ] && echo ${process.pid} || echo "7$2";; getwindowname) echo "w$2";;
  *) echo "xdotool $*" >> "${log}";; esac`);
  script('xprop', `case "$2" in _NET*) echo '_NET_CLIENT_LIST_STACKING(WINDOW): window id # 0x4, 0x5, 0x7, 0x9';; 7) echo '_NET_WM_STATE(ATOM) = _NET_WM_STATE_ABOVE';; *) echo 'WM_CLASS(STRING) = "a", "A"';; esac`);
  script('xwininfo', `printf '  Absolute upper-left X:  10\\n  Absolute upper-left Y:  20\\n  Width: 300\\n  Height: 200\\n'`);
  script('scrot', `echo "scrot $*" >> "${log}"; for f; do :; done; printf '\\211PNG\\r\\n\\032\\n' > "$f"`);
  const old = { ...process.env };
  for (const k of ['WAYLAND_DISPLAY', 'XDG_SESSION_TYPE']) delete process.env[k];
  Object.assign(process.env, { PATH: dir, DISPLAY: ':9' });
  try {
    const linux = require('../src/hands/linux');
    const said = () => { const t = fs.existsSync(log) ? fs.readFileSync(log, 'utf8') : ''; fs.writeFileSync(log, ''); return t; };
    fs.writeFileSync(active, '9\n');
    assert.equal(await linux.handBack(), true);
    assert.equal(said(), 'xdotool windowactivate 5\n');
    await linux.capture();
    assert.match(said(), /^scrot -a 10,20,300,200 \S+\n$/);
    fs.writeFileSync(active, '4\n');
    assert.equal(await linux.handBack(), false);
    await linux.capture();
    assert.match(said(), /^scrot -u \S+\n$/);
    linux.stop();
  } finally { process.env = old; fs.rmSync(dir, { recursive: true, force: true }); }
});
