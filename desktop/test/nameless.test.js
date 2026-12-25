'use strict';
// Something without a name in a web page: looked at more closely right before it is pressed.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const { spawnSync } = require('node:child_process');
const { createHands, withWords, scene } = require('../src/hands');
const { applies, buttonSized, secretNear, joined, createClues } = require('../src/hands/nameless');

const el = (n, label, more = {}) => ({ n, role: 'Button', label, value: '', enabled: true, focused: false, secret: false, x: 100, y: n * 100, w: 120, h: 40, ...more });
/** A page with one button without a name, number 2. */
function shop(change = {}, about = {}, drawn = '') {
  const log = [], s = { elements: [el(1, 'Three photos', { role: 'Text' }), el(2, '')], more: {}, about, drawn };
  const b = {
    snapshot: async () => ({ app: 'Google Chrome', exe: 'chrome', pid: 5, window: 'Albums', windowId: '9', page: 2, rect: { x: 0, y: 0, w: 1000, h: 1000 }, elements: s.elements.map((e) => ({ ...e })), ...s.more }),
    about: async (n) => { log.push(`about ${n}`); return typeof s.about === 'function' ? s.about() : { code: '', link: '', whole: true, ...s.about }; },
    drawnOn: async () => { log.push('drawn'); return typeof s.drawn === 'function' ? s.drawn() : s.drawn; },
    press: async (n) => { log.push(`press ${n}`); }, clickAt: async () => { log.push('click'); }, keys: async (k) => { log.push(`keys ${k}`); }, typeText: async () => { log.push('type'); },
    stop() { log.push('stop'); }, ...change,
  };
  return { h: createHands(() => b), log, s, b };
}
const call = (name, args, id = 'c') => ({ id, name, arguments: args });
const acts = (log) => log.filter((l) => /^(press|click|keys|type)/.test(l));
/** As the assistant does it: prepare, judge, then run. */
async function go(t, c) {
  await t.h.screenText();
  await t.h.prepare(c);
  const v = t.h.judge(c);
  return { v, run: () => t.h.run(c) };
}

test('code, link or picture that says buying is asked about at once, by number, place, Return, space and a typed line', async () => {
  const signs = { code: [{ code: 'p | buy-now-button' }], link: [{ link: 'https://shop.example/checkout' }], picture: [{}, 'Buy now'] };
  const ways = { number: call('click', { element: 2 }), place: call('click', { at: '160,220' }), enter: call('press_keys', { keys: 'enter' }), space: call('press_keys', { keys: 'space' }), line: call('type_text', { text: 'a\nb' }) };
  for (const [sign, args] of Object.entries(signs)) for (const [way, c] of Object.entries(ways)) {
    const t = shop({}, ...args);
    if (!['number', 'place'].includes(way)) t.s.elements[1].focused = true;
    const { v, run } = await go(t, c);
    assert.deepStrictEqual([v.risk, v.pays, v.always], ['ask', true, false], `${sign}, ${way}: ${v.why}`);
    assert.strictEqual(acts(t.log).length, 0);
    const out = await run();
    assert.ok(!out.isError, `${sign}, ${way}: ${out.text}`);
    assert.strictEqual(acts(t.log).length, 1);
  }
});

test('nothing that points to buying is pressed as before, and is looked at once', async () => {
  const t = shop({}, { code: 'p | icon7' }, 'Hills');
  const { v, run } = await go(t, call('click', { element: 2 }));
  assert.strictEqual(v.pays, false); // the ordinary question, which “Always allow” may cover
  assert.ok(!(await run()).isError);
  assert.deepStrictEqual(t.log, ['about 2', 'drawn', 'press 2']);
});

test('without a look before the question, the press itself still stops', async () => {
  const t = shop({}, { code: 'buy-now' });
  await t.h.screenText();
  const c = call('click', { element: 2 });
  assert.strictEqual(t.h.judge(c).pays, false);
  const out = await t.h.run(c);
  assert.ok(out.isError); assert.match(out.text, /^Not done/);
  assert.strictEqual(acts(t.log).length, 0);
  // The second try is asked about without another look.
  assert.strictEqual(t.h.judge(call('click', { element: 2 }, 'd')).pays, true);
});

test('after the look the window, the element and its place are read again', async () => {
  for (const [what, change] of Object.entries({
    window: (s) => { s.more = { pid: 6, app: 'Other', windowId: '10' }; }, gone: (s) => { s.elements.pop(); },
    moved: (s) => { s.elements[1].y += 300; }, renamed: (s) => { s.elements[1].label = 'Delete'; },
  })) {
    const t = shop({}, {});
    await t.h.screenText();
    const c = call('click', { element: 2 });
    t.h.judge(c);
    t.s.about = () => { change(t.s); return { code: 'icon7', whole: true }; };
    const out = await t.h.run(c);
    assert.ok(out.isError, what); assert.strictEqual(acts(t.log).length, 0, what);
  }
  // At a place: another nameless button slides in under it, and that one buys.
  const t = shop({}, { code: 'icon7' });
  await t.h.screenText();
  const c = call('click', { at: '160,220' });
  t.h.judge(c);
  let looks = 0;
  t.s.about = () => { looks++; if (looks === 1) t.s.elements[1] = el(2, '', { x: 90, w: 140 }); return { code: looks === 1 ? 'icon7' : 'buy-now', whole: true }; };
  assert.ok((await t.h.run(c)).isError); assert.strictEqual(acts(t.log).length, 0); assert.strictEqual(looks, 2);
});

test('an old look never speaks for a new button at the same place', async () => {
  // Time passes between the look and the press.
  let time = 0;
  const clues = createClues({ now: () => time }), snap = { app: 'Google Chrome', exe: 'chrome', pid: 1, windowId: '9', elements: [el(2, '')] };
  let code = 'next-button', drawn = 'Next', looks = 0;
  const b = { about: async () => { looks++; return { code }; }, drawnOn: async () => drawn };
  await clues.study(b, snap, snap.elements[0]);
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), false);
  [code, drawn] = ['p | x7', 'Buy now'];
  time = 5000;
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), true);
  assert.deepStrictEqual([clues.mark(snap).elements[0].code, snap.elements[0].drawn, looks], ['p | x7', 'Buy now', 2]);
  // What points to paying is kept, without another look: it is asked about anyway.
  time = 60000; [code, drawn] = ['', ''];
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), false);
  assert.strictEqual(clues.mark(snap).elements[0].drawn, 'Buy now');

  // Bubble's own press turns the page: the second one is looked at anew, at once.
  for (const [way, c] of Object.entries({ places: call('click', { at: '160,220 160,220' }), keys: call('press_keys', { keys: 'enter enter' }) })) {
    const t = shop({}, { code: 'next-button' }, 'Next');
    t.s.elements[1].focused = true;
    const turn = (what) => async () => { t.log.push(what); t.s.drawn = 'Buy now'; };
    t.b.clickAt = turn('click'); t.b.keys = turn('keys');
    assert.ok((await (await go(t, c)).run()).isError, way);
    assert.strictEqual(acts(t.log).length, 1, way);
  }
  // And the next call.
  const t = shop({}, { code: 'next-button' }, 'Next');
  t.b.press = async () => { t.log.push('press'); t.s.drawn = 'Buy now'; };
  await (await go(t, call('click', { element: 2 }))).run();
  assert.strictEqual((await go(t, call('click', { element: 2 }, 'd'))).v.pays, true);
});

test('a new look that brings nothing leaves nothing old behind', async () => {
  const chrome = { app: 'Google Chrome', exe: 'chrome', pid: 1, windowId: '9' }, password = el(3, 'Password', { role: 'Edit', secret: true, y: 260 });
  for (const [what, change] of Object.entries({
    'too slow': (b) => { b.about = b.drawnOn = () => new Promise((r) => setTimeout(() => r({}), 200)); }, 'no picture': (b) => { b.drawnOn = async () => { throw new Error('covered'); }; },
    'a password field beside it': (b, snap) => { snap.elements.push(password); },
  })) {
    let time = 0;
    const clues = createClues({ now: () => time, limit: 20 }), snap = { ...chrome, elements: [el(2, '')] }, b = { about: async () => ({ code: 'next-button', link: 'https://a.example/next' }), drawnOn: async () => 'Next' };
    await clues.study(b, snap, snap.elements[0]);
    assert.strictEqual(clues.mark(snap).elements[0].drawn, 'Next');
    time = 5000; b.about = async () => ({}); change(b, snap);
    await clues.study(b, snap, snap.elements[0]);
    const { code, link, drawn } = clues.mark(snap).elements[0];
    assert.deepStrictEqual([code, link, drawn], ['', '', ''], what);
  }
});

test('a picture that is read too slowly: a shop asks; elsewhere it goes through, which is the known limit', async () => {
  const slow = async (texts) => {
    const t = shop({ scroll: async () => {} }, { code: 'next-picture' }, 'Next');
    t.s.elements.push(...texts.map((label, i) => el(5 + i, label, { role: 'Text' })));
    assert.strictEqual((await go(t, call('click', { element: 2 }))).v.pays, false); // “Next picture” in a shop is no question
    assert.ok(!(await t.h.run(call('scroll', { direction: 'down' }, 's'))).isError); // Bubble did something, so the page may be another one
    t.s.about = {}; t.s.drawn = () => new Promise((r) => setTimeout(() => r('Buy now'), 4500));
    return (await go(t, call('click', { element: 2 }, 'd'))).v.pays;
  };
  assert.deepStrictEqual(await Promise.all([slow(['$24.99', 'Add to cart']), slow(['Hills'])]), [true, false]);
});

test('a sign from an icon font that is scrolled into view is looked at too', async () => {
  const t = shop({}, { code: 'buy-now' });
  t.s.elements[1] = el(2, '\ue001', { y: 1500, offscreen: true });
  t.b.reveal = async () => { t.log.push('reveal'); t.s.elements[1] = el(2, '\ue001', { y: 500 }); };
  const out = await (await go(t, call('click', { element: 2 }))).run();
  assert.ok(out.isError, out.text); assert.deepStrictEqual(acts(t.log), []); assert.ok(t.log.includes('about 2'));
  // After the next reading it is asked about.
  assert.strictEqual((await go(t, call('click', { element: 2 }, 'd'))).v.pays, true);
});

test('Tab, then Return: the button that has the keyboard then is looked at', async () => {
  const t = shop({}, { code: 'buy-now' });
  t.b.keys = async (k) => { t.log.push(`keys ${k}`); t.s.elements[1].focused = true; };
  const { run } = await go(t, call('press_keys', { keys: 'tab enter' }));
  assert.ok((await run()).isError);
  assert.deepStrictEqual(acts(t.log), ['keys tab']);
});

test('no picture beside a password field, of something large, or of anything with a name', async () => {
  const cases = {
    beside: [el(2, ''), el(3, 'Password', { role: 'Edit', secret: true, y: 260 })], keyboard: [el(2, ''), el(3, 'Password', { role: 'Edit', secret: true, y: 900, focused: true })],
    'no place': [el(2, ''), el(3, 'Password', { role: 'Edit', secret: true, w: 0, h: 0 })], board: [el(2, '', { role: 'Image', w: 500, h: 500 })], named: [el(2, 'Open')],
  };
  for (const [what, elements] of Object.entries(cases)) {
    const t = shop({}, {}, 'Buy now');
    t.s.elements = elements;
    await (await go(t, call('click', { element: 2 }))).run();
    assert.ok(!t.log.includes('drawn'), what);
  }
  const t = shop({}, {}, 'Buy now');
  t.s.more = { app: 'Paint', exe: 'mspaint' }; // no web page
  await (await go(t, call('click', { element: 2 }))).run();
  assert.deepStrictEqual(t.log, ['press 2']);
  assert.ok(!buttonSized(el(1, '', { role: 'Group', h: 300 })) && buttonSized(el(1, '', { h: 320 })) && !secretNear({ app: 'x', elements: [el(5, 'Password', { role: 'Edit', secret: true })] }, el(2, '')));
  assert.ok(!applies({ app: 'Google Chrome', exe: 'chrome' }, el(1, '', { role: 'Document' })));
});

test('a slow or broken look ends, what comes late still counts, and Stop ends it', async () => {
  let give;
  const clues = createClues({ limit: 30 }), snap = { app: 'Google Chrome', exe: 'chrome', pid: 1, elements: [el(2, '')] };
  const b = { about: async () => { throw new Error('gone'); }, drawnOn: () => new Promise((r) => { give = r; }) };
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), true);
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), false);
  assert.ok(!clues.mark(snap).elements[0].drawn);
  give('Buy now'); await new Promise((r) => setImmediate(r));
  assert.strictEqual(clues.mark(snap).elements[0].drawn, 'Buy now');
  // A clue that points to paying stays, an old harmless name doesn't.
  assert.strictEqual(joined(joined('buy-now | next', '', ' | ', (x) => x === 'buy-now'), 'icon', ' | ', (x) => x === 'buy-now'), 'icon | buy-now');
  const t = shop({}, () => new Promise((r) => setTimeout(() => r({ code: 'icon7', whole: true }), 60)));
  await t.h.screenText();
  const c = call('click', { element: 2 });
  t.h.judge(c);
  const run = t.h.run(c);
  setTimeout(() => t.h.stopEverything(), 20);
  assert.strictEqual((await run).text, 'Stopped.'); assert.strictEqual(acts(t.log).length, 0);
});

test('a shop is still a shop when its price is scrolled away', () => {
  const snap = (off) => ({ app: 'Google Chrome', exe: 'chrome', window: 'Lamps', elements: [el(1, 'Add to cart', { offscreen: off }), el(2, '')] });
  assert.deepStrictEqual([scene(snap(true)).shop, scene(snap(false)).shop, scene({ ...snap(true), elements: [el(2, '')] }).shop], [true, true, false]);
});

test('a screen that is slow to read and a look that fails don’t block a harmless button', async () => {
  const t = shop({}, () => { throw new Error('too slow'); }, 'Hills');
  await t.h.screenText();
  const c = call('click', { element: 2 });
  t.h.judge(c);
  const read = t.b.snapshot;
  t.b.snapshot = async () => { await new Promise((r) => setTimeout(r, 2100)); return read(); };
  const out = await t.h.run(c);
  assert.ok(!out.isError, out.text); assert.strictEqual(t.log.filter((l) => /^about/.test(l)).length, 1);
});

test('Linux: only the button’s part of the picture is read', async () => {
  const png = Buffer.alloc(24); png.writeUInt32BE(800, 16); // twice the window's width
  const asked = [], read = [];
  const make = (secret, whole) => withWords({
    snapshot: async () => ({ app: 'Google Chrome', exe: 'chrome', page: 9, frame: { x: 100, y: 50, w: 400, h: 300 }, elements: [...Array.from({ length: 6 }, (_, i) => el(i + 1, 'x')), ...(secret ? [el(9, 'Password', { role: 'password text', secret })] : [])] }),
    capture: async (part, mayWhole) => { asked.push([part, mayWhole]); return { png, whole }; }, press: async () => true,
  }, () => ({ words: async (p, rectangle) => { read.push(rectangle); return [{ text: 'Buy', line: 'Buy now', confidence: 90 }, { text: 'now', line: 'Buy now', confidence: 90 }, { text: '~', line: '~', confidence: 5 }]; } }));
  for (const [secret, whole] of [[false, true], [true, false]]) {
    const b = make(secret, whole);
    await b.snapshot();
    assert.strictEqual(await b.drawnOn({ x: 120, y: 70, w: 40, h: 20 }), 'Buy now');
  }
  assert.deepStrictEqual(asked, [[{ x: 20, y: 20, w: 40, h: 20 }, true], [{ x: 20, y: 20, w: 40, h: 20 }, false]]);
  assert.deepStrictEqual(read, [{ left: 40, top: 40, width: 80, height: 40 }, undefined]);
});

test('Linux helper: ids, classes and the address, of itself, what is inside and what is close around', { skip: process.platform === 'win32' || !fs.existsSync('/usr/bin/python3') }, () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-about-'));
  fs.writeFileSync(path.join(dir, 'try.py'), `
import json, sys, types
class Any:
    def __getattr__(self, name): return name
A = types.SimpleNamespace(Role=Any(), StateType=Any(), RelationType=Any(), CoordType=Any(), init=lambda: 0, set_timeout=lambda a, b: 0)
A.Component = types.SimpleNamespace(get_extents=lambda acc, _: types.SimpleNamespace(x=0, y=0, width=acc.w, height=acc.h))
gi = types.ModuleType("gi"); gi.require_version = lambda a, b: 0
repo = types.ModuleType("gi.repository"); repo.Atspi = A
sys.modules["gi"], sys.modules["gi.repository"] = gi, repo
sys.path.insert(0, ${JSON.stringify(path.join(__dirname, '..', 'helpers'))}); sys.dont_write_bytecode = True
import atspi
class Set:
    def contains(self, s): return s != "DEFUNCT"
class Acc:
    def __init__(self, role, w, h, id="", cls="", link="", kids=()):
        self.role, self.w, self.h, self.a, self.link, self.kids, self.up = role, w, h, {"id": id, "class": cls}, link, list(kids), None
        for k in self.kids: k.up = self
    def get_role(self): return self.role
    def get_attributes(self): return self.a
    def get_child_count(self): return len(self.kids)
    def get_child_at_index(self, i): return self.kids[i]
    def get_parent(self): return self.up
    def get_state_set(self): return Set()
    def get_name(self): return ""
    def get_description(self): return ""
    def get_relation_set(self): return []
    def get_component_iface(self): return 1
    def clear_cache(self): pass
    def get_hyperlink(self):
        if not self.link: raise RuntimeError()
        return types.SimpleNamespace(get_uri=lambda i: self.link)
button = Acc("PUSH_BUTTON", 100, 40, "go7", "p buy-now", kids=[Acc("IMAGE", 30, 30, cls="bag")])
tight = Acc("SECTION", 110, 44, "tight", kids=[button])
large = Acc("SECTION", 900, 700, "checkout-page", kids=[tight])
page = Acc("DOCUMENT_WEB", 1000, 900, "root", kids=[large])
inner = Acc("IMAGE", 20, 20)
link = Acc("LINK", 300, 200, link="https://shop.example/pay", kids=[inner])
def ask(acc, secret=False):
    atspi.elements = [atspi.Known(acc, acc.role, {"label": "", "secret": secret}, {"x": 0, "y": 0, "w": acc.w, "h": acc.h}, None)]
    return atspi.about({"n": 1})
out = [ask(button), ask(inner)]
try: ask(button, True); out.append("read")
except atspi.Problem as p: out.append(p.code)
atspi.ABOUT_SECONDS = -1
out.append(ask(button))
print(json.dumps(out))
`);
  const r = spawnSync('/usr/bin/python3', [path.join(dir, 'try.py')], { encoding: 'utf8' });
  fs.rmSync(dir, { recursive: true, force: true });
  assert.strictEqual(r.status, 0, r.stderr);
  assert.deepStrictEqual(JSON.parse(r.stdout), [
    { code: 'go7 | p | buy-now | bag | tight', link: '', whole: true }, { code: '', link: 'https://shop.example/pay', whole: true }, 'secret', { code: '', link: '', whole: false }]);
});

const CHROME = { app: 'Google Chrome', exe: 'chrome', pid: 1, windowId: '9' };
const fails = (message, more) => async () => { throw Object.assign(new Error(message), more); };
test('a look says what it brought: words, nothing there, or not read and why', async () => {
  const password = el(3, 'Password', { role: 'Edit', secret: true, y: 260 });
  const cases = {
    words: [{ drawnOn: async () => 'Buy now' }], nothing: [{ drawnOn: async () => ' ' }], error: [{ drawnOn: fails('Something lies over that window') }],
    time: [{ drawnOn: () => new Promise((r) => setTimeout(() => r('Buy now'), 80)) }], 'no tool': [{ drawnOn: fails('Install it', { noTool: true }) }],
    secret: [{ drawnOn: async () => 'x' }, [password]], size: [{ drawnOn: async () => 'x' }, [], { w: 900 }],
  };
  for (const [how, [b, others = [], more = {}]] of Object.entries(cases)) {
    const log = [], snap = { ...CHROME, elements: [el(2, '', more), ...others] }, clues = createClues({ limit: 20, log: (l) => log.push(l) });
    await clues.study({ about: async () => ({ code: '' , whole: true }), ...b }, snap, snap.elements[0], { when: 'now' });
    assert.deepStrictEqual(clues.how(snap, snap.elements[0]), { code: 'nothing', drawn: how }, how);
    assert.deepStrictEqual(log.map((l) => [l.part, l.how, l.when]), [['code', 'nothing', 'now'], ['picture', how, 'now']], how);
    if (how !== 'time') continue;
    await new Promise((r) => setTimeout(r, 100)); // late, but still told
    assert.deepStrictEqual([log.at(-1).how, log.at(-1).late, clues.how(snap, snap.elements[0]).drawn], ['words', true, 'words']);
  }
  for (const [how, about] of Object.entries({ words: async () => ({ code: 'icon7' }), nothing: async () => ({ code: '', link: '', whole: true }), time: async () => ({ code: '', whole: false }), error: fails('gone') })) {
    const snap = { ...CHROME, elements: [el(2, '')] }, clues = createClues();
    await clues.study({ about, drawnOn: async () => '' }, snap, snap.elements[0]);
    assert.strictEqual(clues.how(snap, snap.elements[0]).code, how, how);
  }
});
test('the log names no word of the page, says when nothing was looked at, and whether Bubble’s window lay over it', async () => {
  let time = 0;
  const log = [], snap = { ...CHROME, elements: [el(2, '')] }, clues = createClues({ now: () => time, log: (l) => log.push(l), over: () => true });
  const b = { about: async () => ({ code: 'secret-club' }), drawnOn: async (_, info) => { Object.assign(info, { waited: 7, seen: 2, sure: 1 }); time += 30; return 'Members only'; } };
  await clues.study(b, snap, snap.elements[0]);
  time += 500;
  await clues.study(b, snap, snap.elements[0]);
  assert.doesNotMatch(JSON.stringify(log), /secret-club|Members/);
  assert.deepStrictEqual(log[1], { part: 'picture', how: 'words', when: '', ms: 30, own: true, waited: 7, seen: 2, sure: 1 });
  assert.deepStrictEqual(log[3], { part: 'picture', how: 'words', when: '', ago: 500 });
});
test('the reader says how long a picture stood in line', async () => {
  const Module = require('node:module'), real = Module._load, ocr = path.join(__dirname, '..', 'src', 'hands', 'ocr.js');
  Module._load = function (name, ...rest) {
    return name === 'tesseract.js' ? { createWorker: async () => ({ recognize: () => new Promise((r) => setTimeout(() => r({ data: { blocks: [] } }), 60)), terminate: async () => {} }) } : real.call(this, name, ...rest);
  };
  try {
    delete require.cache[ocr];
    const { words } = require(ocr), first = {}, second = {};
    await Promise.all([words(Buffer.alloc(1), undefined, first), words(Buffer.alloc(1), undefined, second)]);
    assert.ok(first.waited < 40 && second.waited >= 50, `${first.waited}, ${second.waited}`);
  } finally { Module._load = real; delete require.cache[ocr]; }
});

// These show the hole that is still open: they fail until “could not be read” is asked about.
const NOT_YET = { todo: 'waits for the second pair of eyes on when to ask' };
const press = call('click', { element: 2 });
test('a look that is too slow twice is asked about as paying', NOT_YET, async () => {
  const t = shop({}, {}, () => new Promise((r) => setTimeout(() => r('Hills'), 4300)));
  assert.strictEqual((await go(t, press)).v.pays, true);
});
test('a look that fails twice is asked about as paying', NOT_YET, async () => {
  assert.strictEqual((await go(shop({}, {}, fails('covered')), press)).v.pays, true);
});
test('a look that fails once and then works is judged by its words', NOT_YET, async () => {
  for (const [words, pays] of [['Hills', false], ['Buy now', true]]) {
    let n = 0;
    const t = shop({}, {}, () => { if (!n++) throw new Error('covered'); return words; });
    assert.strictEqual((await go(t, press)).v.pays, pays, words);
    assert.strictEqual(n, 2, 'looked twice');
  }
});
test('a first look with Bubble’s own window in the picture doesn’t stand for the look right before the press', NOT_YET, async () => {
  let n = 0;
  const t = shop({}, {}, () => (n++ ? 'Buy now' : ''));
  const { run } = await go(t, press);
  assert.ok((await run()).isError, 'pressed after the first look alone');
});
test('a look that reads nothing there is no question', async () => {
  const { v, run } = await go(shop({}, {}, ''), press);
  assert.strictEqual(v.pays, false);
  assert.ok(!(await run()).isError);
});
