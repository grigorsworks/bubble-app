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
  // On the screen, topmost first: what `over` says, then the editor in its frame 0x50 and the older window in 0x40.
  const over = path.join(dir, 'over');
  const cover = (...lines) => fs.writeFileSync(over, `
  Root window id: 0x1 (the root window) (has no name)
  Parent window id: 0x0 (none)
     ${lines.length + 2} children:
${[...lines, '0x50 (has no name): ()  310x230+5+0  +5+0', '0x40 (has no name): ()  310x230+5+0  +5+0'].map((l) => `     ${l}`).join('\n')}
`);
  script('xwininfo', `case "$*" in
  '-root -children') /bin/cat "${over}";;
  '-id 5 -children') echo '  Parent window id: 0x50 (has no name)';;
  '-id 4 -children') echo '  Parent window id: 0x40 (has no name)';;
  *'112 -children') echo '     0x9 "Bubble": ()  1x1+0+0  +0+0';;
  *'113 -stats') echo '  Map State: IsUnMapped';;
  *-stats) echo '  Map State: IsViewable';;
  *) printf '  Absolute upper-left X:  10\\n  Absolute upper-left Y:  20\\n  Width: 300\\n  Height: 200\\n';; esac`);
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
    // Fine: Bubble's own pill (0x70), a hidden window (0x71), one beside it.
    cover('0x70 (has no name): ()  220x116+50+0  +50+0', '0x71 "Hidden": ()  500x500+0+0  +0+0', '0x72 "Beside": ()  100x100+400+0  +400+0');
    await linux.capture();
    assert.match(said(), /^scrot -a 10,20,300,200 \S+\n$/);
    // Not fine: a chat over a corner of it, or a list that can't be read whole. Nothing is taken then.
    cover('0x73 "Chat with +5 friends": ("a" "A")  100x100+250+150  +250+150');
    await assert.rejects(linux.capture(), /Something lies over/);
    // One button of it: only what lies over the button matters. The whole window is not taken for it, only a cut-out part.
    assert.equal(said(), '');
    await assert.rejects(linux.capture({ x: 245, y: 140, w: 40, h: 20 }), (e) => e.covered === true); // right under the chat
    await assert.rejects(linux.capture({ x: 20, y: 20, w: 40, h: 20 }), (e) => !e.covered);
    assert.equal(said(), ''); // scrot can only take all of it
    script('import', `echo "import $*" >> "${log}"; for f; do :; done; printf '\\211PNG\\r\\n\\032\\n' > "$f"`);
    assert.equal((await linux.capture({ x: 20, y: 20, w: 40, h: 20 })).whole, false);
    assert.match(said(), /^import -window 5 -crop 40x20\+20\+20 .*\n$/);
    // Bubble's own window over the button. Both are in the pixels of the screen, so the scale plays no part: the pill at 100, 150 and
    // 200 %, and one on a second screen that is scaled differently and begins at 3840. Electron would give 50,0 and 220x116 for the first three.
    const place = { x: 45, y: 30, w: 40, h: 20 }; // on the screen: 55,50 to 95,70
    for (const [w, h, x, y, lies] of [[220, 116, 50, 0, true], [330, 174, 75, 0, true], [440, 232, 100, 0, false], [440, 232, 60, 0, true], [330, 174, 3890, 0, false]]) {
      cover(`0x70 (has no name): ()  ${w}x${h}+${x}+${y}  +${x}+${y}`);
      const got = linux.capture(place);
      if (lies) await assert.rejects(got, (e) => e.covered === true && e.own === true, `${w}x${h}+${x}`); else assert.equal((await got).whole, false, `${w}x${h}+${x}`);
    }
    said();
    fs.rmSync(path.join(dir, 'import'));
    cover('0x72 "two\nlines": ()  100x100+400+0  +400+0', '0x74 "odd');
    await assert.rejects(linux.capture(), /Something lies over/);
    assert.equal(said(), '');
    // Another window than the one that was read.
    cover();
    fs.writeFileSync(active, '4\n');
    assert.equal(await linux.handBack(), false);
    await assert.rejects(linux.capture(), /Something lies over/); // the editor lies over the older one
    fs.writeFileSync(active, '5\n');
    await linux.capture();
    assert.match(said(), /^scrot -u \S+\n$/);
  } finally {
    require('../src/hands/linux').stop(); process.env = old; fs.rmSync(dir, { recursive: true, force: true }); }
});
