// The Linux "read words from the picture" step, with a made-up backend and reader.
const assert = require('assert');
const { withWords } = require('../src/hands/index.js');
const png = Buffer.alloc(24); png.writeUInt32BE(800, 16);
const linux = (els) => ({ pressed: [], async snapshot() { return { app: 'X', pid: 1, window: 'w', frame: { x: 100, y: 50, w: 400, h: 300 }, elements: els }; }, async capture() { return png; }, async press(n) { this.pressed.push(n); return true; } });
(async () => {
  let b = linux([{ n: 1, role: 'button', label: 'OK', x: 0, y: 0, w: 1, h: 1 }]);
  let w = withWords(b, () => ({ words: async () => [{ text: 'Storage', x: 200, y: 100, w: 80, h: 20, confidence: 90 }, { text: '~', x: 1, y: 1, w: 2, h: 2, confidence: 10 }] }));
  let s = await w.snapshot();
  assert.equal(s.ocr, true); assert.equal(s.elements.length, 2);
  assert.deepEqual([s.elements[1].x, s.elements[1].y, s.elements[1].w], [200, 100, 40]);
  assert.equal(await w.press(2), false); assert.equal(await w.press(1), true);
  b = linux([1, 2, 3, 4, 5].map((n) => ({ n, role: 'button', label: 'b' + n })));
  w = withWords(b, () => { throw new Error('reader must not be used'); });
  s = await w.snapshot(); assert.equal(s.ocr, undefined); assert.equal(s.elements.length, 5);
  // A word inside a password field is dropped; without the field's place no picture is read at all.
  const shown = () => ({ words: async () => [{ text: 'hunter2', x: 200, y: 100, w: 80, h: 20, confidence: 90 }, { text: 'Login', x: 200, y: 400, w: 80, h: 20, confidence: 90 }] });
  s = await withWords(linux([{ n: 1, role: 'edit', label: 'Password', secret: true, x: 190, y: 95, w: 200, h: 20 }]), shown).snapshot();
  assert.deepEqual(s.elements.map((e) => e.label), ['Password', 'Login']);
  s = await withWords(linux([{ n: 1, role: 'edit', label: 'Password', secret: true }]), shown).snapshot();
  assert.equal(s.elements.length, 1);
  // A password manager is never looked at.
  b = linux([]); const plain = b.snapshot; b.snapshot = async () => ({ ...(await plain()), app: 'KeePassXC' });
  s = await withWords(b, () => { throw new Error('reader must not be used'); }).snapshot(); assert.equal(s.ocr, undefined);
  w = withWords(linux([]), () => ({ words: async () => { throw new Error('broken'); } }));
  s = await w.snapshot(); assert.equal(s.elements.length, 0);
  await browserPage();
  if (process.platform !== 'win32') { await windowsHelper(); await linuxHelper(); }
  console.log('words: all passed');
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });


// ---------- a browser on Linux that doesn't show its page ----------
async function browserPage() {
  const { createHands, scene } = require('../src/hands/index.js');
  const risk = require('../src/hands/risk.js');
  const bar = ['Back', 'Forward', 'Reload', 'Bookmark this tab', 'New tab', 'Chrome'].map((label, i) => ({ n: i + 1, role: 'push button', label, value: '', x: 100 + i * 30, y: 50, w: 28, h: 28, enabled: true }));
  const word = (text, line, x, y, w = 60, confidence = 90) => ({ text, line, x, y, w, h: 20, confidence });
  // A picture twice as large as the window. Three buttons stand on one line, as the reader sees it.
  const row = 'Add to cart Buy now Proceed';
  const shop = [word('Back', 'Back', 4, 10, 40), word('Lamp', 'Lamp 24.99 EUR', 20, 200), word('24.99', 'Lamp 24.99 EUR', 86, 200), word('EUR', 'Lamp 24.99 EUR', 152, 200),
    word('Add', row, 20, 300, 40), word('to', row, 66, 300, 20), word('cart', row, 92, 300, 40), word('Buy', row, 200, 300, 40), word('now', row, 246, 300, 40), word('Proceed', row, 400, 300, 80)];
  const browser = (more, reader, capture) => {
    const b = linux([]);
    b.snapshot = async () => ({ app: 'Google Chrome', exe: 'chrome', pid: 5, window: 'Lamps - Google Chrome', frame: { x: 100, y: 50, w: 400, h: 300 }, elements: bar.map((e) => ({ ...e })), page: 0, ...more });
    if (capture) b.capture = capture;
    return withWords(b, () => ({ words: async () => reader }));
  };
  const read = (backend) => createHands(() => ({ ...linux([]), ...backend })).run({ name: 'read_screen', arguments: {} });
  const said = async (backend) => { const r = await read(backend); return r.text || r; };

  // Six named buttons of the browser are not the page.
  let snap = await browser({}, shop).snapshot();
  assert.equal(snap.ocr, true);
  assert.equal(snap.elements.filter((e) => e.label === 'Back').length, 1); // not once more from the picture
  assert.equal(snap.elements.find((e) => e.label === 'now').hint, 'Buy now');
  let words = await said(browser({}, shop));
  assert.match(words, /doesn’t let Bubble read the page itself/); assert.match(words, /Open my Settings, then Permissions/); assert.doesNotMatch(words, /--|=1/);
  // No picture either: it says so, and why.
  words = await said(browser({}, [], async () => { throw new Error('Something lies over that window.'); }));
  assert.match(words, /can’t read the page in this browser/); assert.match(words, /don’t guess/); assert.match(words, /Something lies over/);
  assert.match(words, /I can’t see this page/); assert.doesNotMatch(words, /--|=1/);
  // A page that is there, another app, or a small window of the browser: nothing changes and no picture is read.
  for (const more of [{ page: 3 }, { page: undefined }, { app: 'Files', exe: 'nautilus' }]) {
    snap = await browser(more, shop).snapshot();
    assert.equal(snap.ocr, undefined);
    assert.doesNotMatch(await said(browser(more, shop)), /read the page/);
  }

  // Paying, from words of a picture only.
  const click = (s, label, args = {}) => risk.judge({ name: 'click', arguments: args }, scene(s, label ? s.elements.find((e) => e.label === label && e.role === 'ocr') : null));
  snap = await browser({}, shop).snapshot();
  for (const label of ['Proceed', 'Buy', 'now']) { const rule = click(snap, label); assert.ok(risk.pays(rule), `${label}: ${JSON.stringify(rule)}`); assert.match(rule.why, /This may cost money/); }
  for (const label of ['Add', 'to', 'cart']) assert.ok(!risk.pays(click(snap, label)), label);
  // The price was not readable: still asked.
  assert.ok(risk.pays(click(await browser({}, shop.map((w) => ({ ...w, confidence: /\d/.test(w.text) ? 20 : 90 }))).snapshot(), 'Proceed')));
  // The whole row read as one line without gaps, as on Windows.
  for (const label of ['Proceed', 'now']) assert.ok(risk.pays(risk.judge({ name: 'click', arguments: {} }, { app: { name: 'Edge', exe: 'msedge' }, shop: true, ocr: true, element: risk.element({ role: 'ocr', label, hint: `Details ${row} Shipping and returns` }, { name: 'Edge', exe: 'msedge' }) })), label);
  // A spot that can't be seen, and Enter or space on whatever is active there.
  const enter = (s, keys) => risk.judge({ name: 'press_keys', arguments: { keys } }, scene(s, null));
  assert.ok(risk.pays(click(snap, null)));
  for (const keys of ['enter', 'space']) assert.ok(risk.pays(enter(snap, keys)), keys);
  // Words, but no price and no shop: the button may be a picture, so an unseen spot is still asked about as paying.
  snap = await browser({}, [word('Gallery', 'Gallery', 20, 200), word('Two', 'Two photos', 20, 300), word('photos', 'Two photos', 90, 300)]).snapshot();
  assert.ok(risk.pays(click(snap, null))); assert.ok(risk.pays(enter(snap, 'enter')));
  // The page as a whole has the keyboard, and a line break or a space typed there presses the active button.
  const whole = { n: 7, role: 'document web', label: 'Gallery', value: '', x: 100, y: 90, w: 400, h: 260, enabled: true, focused: true };
  const typed = (s, text) => risk.judge({ name: 'type_text', arguments: { text } }, scene(s, null));
  for (const elements of [[whole], [{ ...whole, focused: false }]]) {
    snap = { ...snap, elements };
    for (const keys of ['enter', 'space', 'tab enter']) assert.ok(risk.pays(enter(snap, keys)), keys);
    for (const text of ['\n', ' ', 'a b']) assert.ok(risk.pays(typed(snap, text)), JSON.stringify(text));
    assert.ok(risk.pays(click(snap, elements[0])));
  }
  // A page that was read: a shop's nameless spots ask as for paying, those of any other page (a game) as before.
  const nameless = (role) => ({ n: 8, role, label: '', value: '', x: 120, y: 200, w: 40, h: 40, enabled: true });
  const seenPage = (label) => ({ ...snap, page: 9, ocr: false, elements: [{ ...whole, focused: false }, { n: 1, role: 'label', label, value: '', x: 120, y: 100, w: 90, h: 20, enabled: true }, { n: 2, role: 'push button', label: 'Add to cart', value: '', x: 120, y: 130, w: 90, h: 20, enabled: true }] });
  for (const raw of [null, whole, nameless('push button'), nameless('image')]) {
    assert.ok(risk.pays(click(seenPage('Lamp 24.99 EUR'), raw)), raw && raw.role);
    assert.ok(!risk.pays(click({ ...seenPage('Score 12'), elements: seenPage('Score 12').elements.slice(0, 2) }, raw)));
  }
  assert.ok(risk.pays(enter(seenPage('Lamp 24.99 EUR'), 'tab enter')));
  // Windows: nothing to set there, so no way to Settings is named.
  words = await said({ snapshot: async () => ({ ...snap, ocr: false, system: 'windows' }) });
  assert.match(words, /can’t read the page in this browser/); assert.doesNotMatch(words, /Permissions/);
  snap = await browser({}, [], async () => { throw new Error('no'); }).snapshot();
  assert.ok(risk.pays(click(snap, null))); assert.ok(risk.pays(enter(snap, 'enter')));
}

// ---------- the helpers' line protocol, with small fake helpers ----------
const fs = require('fs'), os = require('os'), path = require('path');
const folder = () => fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-test-'));
const script = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text, { mode: 0o755 }); };

async function windowsHelper() {
  const dir = folder();
  const shell = path.join(dir, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  // Half lines, split letters, noise, crash and silence, all as asked by the text that is sent.
  script(shell, `#!${process.execPath}
const fs = require('fs'), rl = require('readline').createInterface({ input: process.stdin });
const starts = Number(fs.existsSync('${dir}/starts') && fs.readFileSync('${dir}/starts', 'utf8')) + 1;
fs.writeFileSync('${dir}/starts', String(starts));
if (fs.existsSync('${dir}/blocked')) { console.error('FullyQualifiedErrorId : UnauthorizedAccess, PSSecurityException'); process.exit(1); }
console.log('some noise');
const early = [];
let answer = (line) => early.push(line);
rl.on('line', (line) => answer(line));
setTimeout(() => { console.log('{"ready":true}'); answer = reply; early.forEach(reply); }, 300);
const reply = ((line) => {
  const m = JSON.parse(line), out = (o) => Buffer.from(JSON.stringify({ id: m.id, ...o }) + '\\r\\n');
  if (m.cmd === 'snapshot') { const b = out({ ok: true, result: { app: 'Café 😀', elements: [], windowId: '7' } }), at = b.indexOf(0xc3) + 1; process.stdout.write(b.subarray(0, at)); setTimeout(() => process.stdout.write(b.subarray(at)), 50); }
  else if (m.cmd === 'keys' && m.combo === 'crash') { process.stdout.write('{"id":' + m.id + ',"ok":tr'); process.exit(3); }
  else if (m.cmd === 'keys' && m.combo === 'silent') return;
  else if (m.cmd === 'press') process.stdout.write(out({ ok: false, error: 'gone', code: 'gone' }));
  else if (m.cmd === 'reveal') process.stdout.write(out({ ok: true, result: { done: m.n === 1 } }));
  else process.stdout.write(Buffer.concat([Buffer.from('null\\n[1]\\n'), out({ ok: true, result: { png: 'aGk=', touched: false } })]));
});`);
  const old = process.env.SystemRoot;
  process.env.SystemRoot = dir;
  const win = require('../src/hands/win.js');
  const starts = () => Number(fs.readFileSync(path.join(dir, 'starts'), 'utf8'));
  assert.equal((await win.snapshot()).app, 'Café 😀');
  await assert.rejects(win.press(3), (e) => e.code === 'gone');
  assert.equal(await win.reveal(1), true); assert.equal(await win.reveal(2), false);
  assert.equal(String(await win.capture()), 'hi'); assert.equal(await win.touched(), false);
  assert.equal(starts(), 1);
  const both = [win.keys('crash'), win.touched()];
  for (const r of await Promise.allSettled(both)) assert.match(r.reason.message, /helper stopped/);
  assert.equal((await win.snapshot()).windowId, '7'); assert.equal(starts(), 2);
  await assert.rejects(win.keys('silent'), /too long to answer/);
  assert.equal(await win.touched(), false); assert.equal(starts(), 3);
  const cut = assert.rejects(win.keys('silent'), /Stopped/); win.stop(); await cut;
  fs.writeFileSync(path.join(dir, 'blocked'), '');
  await assert.rejects(win.snapshot(), /rules do not let/);
  win.stop();
  if (old === undefined) delete process.env.SystemRoot; else process.env.SystemRoot = old;
  fs.rmSync(dir, { recursive: true, force: true });
}

async function linuxHelper() {
  if (!fs.existsSync('/usr/bin/python3')) return;
  const dir = folder(), log = path.join(dir, 'log');
  script(path.join(dir, 'helpers', 'atspi.py'), `
import json, sys, time
if sys.argv[1:] == ["--clipboard"]:
    print(json.dumps(["TARGETS", "x-kde-passwordManagerHint"])); sys.exit()
for line in sys.stdin:
    m = json.loads(line); cmd, r = m["cmd"], {"done": True}
    if cmd == "snapshot":
        assert m["hint"] == {"pid": 77, "title": "Files"}
        r = {"app": "Files", "pid": 77, "window": "Files", "frame": {"x": 0, "y": 0, "w": 400, "h": 300}, "elements": [{"n": 1, "role": "button", "label": "OK", "x": 10, "y": 20, "w": 40, "h": 10}]}
    if cmd == "press" and m["n"] == 9: sys.exit(1)
    if cmd == "press" and m["n"] == 2:
        print(json.dumps({"id": m["id"], "ok": False, "error": "x", "code": "no-action"}), flush=True); continue
    if cmd == "same" and len(open("${log}").read()) > 0 and "moved" in open("${log}").read():
        print(json.dumps({"id": m["id"], "ok": False, "error": "That element moved.", "code": "changed"}), flush=True); continue
    text = json.dumps({"id": m["id"], "ok": True, "result": r}) + "\\n"
    sys.stdout.write(text[:9]); sys.stdout.flush(); time.sleep(0.03); sys.stdout.write(text[9:]); sys.stdout.flush()
`);
  fs.writeFileSync(log, '');
  script(path.join(dir, 'bin', 'xdotool'), `#!/bin/sh
case "$1" in
  getactivewindow) echo 5;; getwindowpid) echo 77;; getwindowname) echo Files;;
  getwindowgeometry) printf 'WINDOW=5\\nX=100\\nY=200\\nWIDTH=800\\nHEIGHT=600\\nSCREEN=0\\n';;
  *) echo "$LC_ALL $*" >> "${log}";;
esac
`);
  const env = { ...process.env }, oldPath = Object.getOwnPropertyDescriptor(process, 'resourcesPath');
  Object.defineProperty(process, 'resourcesPath', { value: dir, configurable: true });
  for (const k of ['WAYLAND_DISPLAY', 'XDG_SESSION_TYPE', 'LC_ALL', 'LC_CTYPE', 'LANG']) delete process.env[k];
  Object.assign(process.env, { PATH: path.join(dir, 'bin'), DISPLAY: ':9' });
  const hands = require('../src/hands/linux.js');
  const snap = await hands.snapshot();
  assert.deepEqual([snap.windowId, snap.clipboardSecret], ['x11:5', true]);
  // A screen at 200 %: the app says 400 wide from its own corner, the window system 800 at 100,200.
  assert.deepEqual(snap.frame, { x: 100, y: 200, w: 800, h: 600 });
  assert.deepEqual([snap.elements[0].x, snap.elements[0].y, snap.elements[0].w], [120, 240, 80]);
  assert.equal(await hands.press(1), true); assert.equal(await hands.press(2), false); assert.equal(await hands.reveal(1), true);
  await assert.rejects(hands.press(9), /reader stopped/);
  assert.equal(await hands.press(1), true); // a new helper
  await hands.typeText('é'); await hands.clickAt(160, 250);
  assert.match(fs.readFileSync(log, 'utf8'), /C\.UTF-8 type --clearmodifiers --delay 40 -- é\n.*mousemove 160 250\n.*click 1\n/);
  fs.writeFileSync(log, 'moved\n');
  await assert.rejects(hands.clickAt(160, 250), /moved/);
  assert.equal(fs.readFileSync(log, 'utf8'), 'moved\n'); // nothing was clicked
  hands.stop();
  process.env = env;
  if (oldPath) Object.defineProperty(process, 'resourcesPath', oldPath); else delete process.resourcesPath;
  fs.rmSync(dir, { recursive: true, force: true });
}
