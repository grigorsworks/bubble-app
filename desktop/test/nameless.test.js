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

test('a picture that is read too slowly is asked about, in a shop and elsewhere', async () => {
  const slow = async (texts) => {
    const t = shop({ scroll: async () => {} }, { code: 'next-picture' }, 'Next');
    t.s.elements.push(...texts.map((label, i) => el(5 + i, label, { role: 'Text' })));
    assert.strictEqual((await go(t, call('click', { element: 2 }))).v.pays, false); // “Next picture” in a shop is no question
    assert.ok(!(await t.h.run(call('scroll', { direction: 'down' }, 's'))).isError); // Bubble did something, so the page may be another one
    t.s.about = {}; t.s.drawn = () => new Promise((r) => setTimeout(() => r('Buy now'), 4500));
    return (await go(t, call('click', { element: 2 }, 'd'))).v.pays;
  };
  assert.deepStrictEqual(await Promise.all([slow(['$24.99', 'Add to cart']), slow(['Hills'])]), [true, true]);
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
  const give = [];
  const clues = createClues({ limit: 30 }), snap = { app: 'Google Chrome', exe: 'chrome', pid: 1, elements: [el(2, '')] };
  const b = { about: async () => { throw new Error('gone'); }, drawnOn: () => new Promise((r) => { give.push(r); }) };
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), true);
  assert.strictEqual(await clues.study(b, snap, snap.elements[0]), false);
  assert.ok(!clues.mark(snap).elements[0].drawn);
  give.forEach((g) => g('Buy now')); await new Promise((r) => setImmediate(r));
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

test('a screen that is slow to read doesn’t block a harmless button', async () => {
  const t = shop({}, {}, 'Hills');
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
    assert.deepStrictEqual(log.map((l) => [l.part, l.how, l.when]), [['code', 'nothing', 'now'], ...Array(['time', 'error'].includes(how) ? 2 : 1).fill(['picture', how, 'now'])], how);
    if (how !== 'time') continue;
    await new Promise((r) => setTimeout(r, 100)); // late, but still told
    assert.deepStrictEqual([log.at(-1).how, log.at(-1).late, clues.how(snap, snap.elements[0]).drawn], ['words', true, 'words']);
  }
  for (const [how, about] of Object.entries({ words: async () => ({ code: 'icon7' }), nothing: async () => ({ code: '', link: '', whole: true }), part: async () => ({ code: 'icon7', whole: false }), error: fails('gone') })) {
    const snap = { ...CHROME, elements: [el(2, '')] }, clues = createClues();
    await clues.study({ about, drawnOn: async () => '' }, snap, snap.elements[0]);
    assert.strictEqual(clues.how(snap, snap.elements[0]).code, how, how);
  }
});
test('the log names no word of the page, and says when nothing was looked at', async () => {
  let time = 0;
  const log = [], snap = { ...CHROME, elements: [el(2, '')] }, clues = createClues({ now: () => time, log: (l) => log.push(l) });
  const b = { about: async () => ({ code: 'secret-club' }), drawnOn: async (_, info) => { Object.assign(info, { waited: 7, seen: 2, sure: 1 }); time += 30; return 'Members only'; } };
  await clues.study(b, snap, snap.elements[0]);
  time += 500;
  await clues.study(b, snap, snap.elements[0]);
  assert.doesNotMatch(JSON.stringify(log), /secret-club|Members/);
  assert.deepStrictEqual(log[1], { part: 'picture', how: 'words', when: '', ms: 30, own: false, waited: 7, seen: 2, sure: 1 });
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

// Not read is not the same as nothing there.
const press = call('click', { element: 2 });
const QUESTION = 'Click a button without a name on “Albums”? Bubble couldn’t read what this button is. This may cost money.';
const slowly = (ms, words) => () => new Promise((r) => setTimeout(() => r(words), ms));
test('not read, twice: asked about as paying, on every way that presses it, and a yes stays a yes', async () => {
  const ways = { number: press, place: call('click', { at: '160,220' }), enter: call('press_keys', { keys: 'enter' }), space: call('press_keys', { keys: 'space' }), line: call('type_text', { text: 'a\nb' }) };
  const holes = { slow: [{}, slowly(4300, 'Hills')], failing: [{}, fails('no picture')], 'a window over it': [{}, fails('over it', { covered: true })], 'half the code': [{ code: 'icon7', whole: false }, 'Hills'], 'code failing': [fails('no answer'), ''] };
  await Promise.all(Object.entries(holes).flatMap(([hole, [about, drawn]]) => Object.entries(ways).map(async ([way, c]) => {
    const t = shop({}, about, drawn);
    if (!['number', 'place'].includes(way)) t.s.elements[1].focused = true;
    const { v, run } = await go(t, c);
    assert.deepStrictEqual([v.risk, v.pays, v.always], ['ask', true, false], `${hole}, ${way}: ${v.why}`);
    if (way === 'number') assert.strictEqual(v.why, QUESTION);
    assert.strictEqual(t.log.filter((l) => l === 'drawn').length + t.log.filter((l) => /^about/.test(l)).length, 3, `${hole}, ${way}: ${t.log}`);
    assert.deepStrictEqual(acts(t.log), []);
    const again = t.h.judge(c);
    assert.deepStrictEqual([again.risk, again.why], [v.risk, v.why], 'judged the same after the yes');
    const out = await run();
    assert.ok(!out.isError, `${hole}, ${way}: ${out.text}`);
    assert.strictEqual(acts(t.log).length, 1, `${hole}, ${way}`);
  })));
});
test('a look that fails once and then works is judged by its words', async () => {
  for (const [words, pays] of [['Hills', false], ['', false], ['Buy now', true]]) {
    let n = 0;
    const t = shop({}, {}, () => { if (!n++) throw new Error('no picture'); return words; });
    assert.strictEqual((await go(t, press)).v.pays, pays, words);
    assert.strictEqual(n, 2, 'looked twice');
  }
  let n = 0;
  const t = shop({ about: async (_, ms) => (n++ ? (assert.ok(ms >= 1000), { code: 'icon7', whole: true }) : { code: '', whole: false }) }, {}, 'Hills');
  assert.strictEqual((await go(t, press)).v.pays, false); assert.strictEqual(n, 2);
});
test('found unread only at the press: nothing is pressed, and the next call asks', async () => {
  const t = shop({}, {}, fails('no picture'));
  await t.h.screenText(); t.h.judge(press);
  assert.match((await t.h.run(press)).text, /^Not done.*Call it again and Bubble will ask/); assert.deepStrictEqual(acts(t.log), []);
  assert.strictEqual((await go(t, { ...press, id: 'd' })).v.pays, true);
  // After Tab the same keys again would move on, so it says to press that key alone.
  const u = shop({}, {}, fails('no picture'));
  u.b.keys = async (k) => { u.log.push(`keys ${k}`); u.s.elements[1].focused = true; };
  assert.match((await (await go(u, call('press_keys', { keys: 'tab enter' }))).run()).text, /Press that key on its own/);
  assert.deepStrictEqual(acts(u.log), ['keys tab']);
});
test('of several places the first one that wasn’t read is asked about, also the sixth', async () => {
  const t = shop({}, {}, 'Hills');
  t.s.elements = [el(1, 'Photos', { role: 'Text' }), ...[2, 3, 4, 5, 6, 7, 8].map((n) => el(n, '', { x: 100 + n }))];
  let looks = 0;
  t.s.drawn = () => { if (++looks >= 6) throw new Error('no picture'); return 'Hills'; };
  const { v } = await go(t, call('click', { at: [2, 3, 4, 5, 6, 7, 8].map((n) => `160,${n * 100 + 20}`).join(' ') }));
  assert.strictEqual(v.pays, true, v.why); assert.strictEqual(looks, 7, 'two tries at the sixth, none at the seventh');
});
test('it is kept while nobody answers, and only a look that succeeds clears it', async () => {
  let time = 1000, drawn = fails('no picture');
  const clues = createClues({ now: () => time }), snap = { ...CHROME, elements: [el(2, '')] }, b = { about: async () => ({ code: 'icon7', whole: true }), drawnOn: () => drawn() };
  const study = () => clues.study(b, snap, snap.elements[0]);
  await study(); assert.ok(clues.mark(snap).elements[0].unread);
  time = 60000; assert.ok(clues.mark(snap).elements[0].unread, 'after a minute');
  await study(); assert.ok(clues.mark(snap).elements[0].unread, 'failed again');
  time = 100000; snap.elements.push(el(3, 'Password', { role: 'Edit', secret: true, y: 260 }));
  await study(); assert.ok(clues.mark(snap).elements[0].unread, 'no picture may be taken now');
  snap.elements.pop(); time = 110000; drawn = async () => '';
  await study(); assert.ok(!clues.mark(snap).elements[0].unread, 'read, nothing there');
  // Cut off in the middle: not read.
  const cut = createClues(); cut.study({ drawnOn: () => new Promise(() => {}) }, snap, snap.elements[0]);
  await new Promise((r) => setImmediate(r)); assert.ok(cut.mark(snap).elements[0].unread);
});
test('what can’t be looked at isn’t asked about: no tool, a password field beside it, the size', async () => {
  for (const [what, [drawn, more, others]] of Object.entries({ 'no tool': [fails('Install it', { noTool: true })], size: [fails('x'), { w: 900 }], secret: [fails('x'), {}, [el(3, 'Password', { role: 'Edit', secret: true, y: 260 })]] })) {
    const t = shop({}, {}, drawn);
    t.s.elements = [el(1, 'Photos', { role: 'Text' }), el(2, '', more), ...(others || [])];
    assert.strictEqual((await go(t, press)).v.pays, false, what);
  }
});
test('something that is gone is no paying question', async () => {
  const t = shop({}, fails('gone', { code: 'gone' }));
  assert.strictEqual((await go(t, press)).v.pays, false);
  assert.match((await t.h.run(press)).text, /keeps changing/); assert.deepStrictEqual(acts(t.log), []);
});
test('Bubble’s own window in the picture: before the question it says nothing, at the press it is not read', async () => {
  const mine = fails('my own', { covered: true, own: true });
  // The big window is there before the question and gone at the press: looked at anew, and that finds it.
  const t = shop({}, {}, mine), { v, run } = await go(t, press);
  assert.strictEqual(v.pays, false); assert.deepStrictEqual(t.log, ['about 2', 'drawn'], 'one try is enough then');
  t.s.drawn = 'Buy now';
  assert.ok((await run()).isError); assert.deepStrictEqual(acts(t.log), []);
  assert.strictEqual((await go(t, { ...press, id: 'd' })).v.pays, true);
  // It stays, such as the small window or a note.
  const u = shop({}, {}, mine), first = await go(u, press);
  assert.ok((await first.run()).isError); assert.deepStrictEqual(acts(u.log), []);
  const next = await go(u, { ...press, id: 'd' });
  assert.strictEqual(next.v.why, QUESTION); assert.ok(!(await next.run()).isError); assert.strictEqual(acts(u.log).length, 1);
});
/** The button lies somewhere else each time the screen is read. */
const pulsing = (t, still = 99) => { let n = 0; const read = t.b.snapshot; t.b.snapshot = async () => { const s = await read(); const by = Math.min(n++, still) % 2; s.elements[1] = { ...s.elements[1], x: 100 - 5 * by, w: 120 + 10 * by }; return s; }; };
test('a button that pulses all the time: looked at, then asked about, and the yes counts wherever it is', async () => {
  for (const [what, drawn, why] of [['nothing on it', '', QUESTION], ['Buy now', 'Buy now', /It looks like it is for buying/]]) {
    const t = shop({ clickAt: async (x, y) => { t.log.push(`click ${x},${y}`); } }, {}, drawn);
    pulsing(t);
    let v = await go(t, press), out = await v.run();
    if (out.isError) { assert.deepStrictEqual(acts(t.log), [], what); v = await go(t, { ...press, id: 'd' }); out = await v.run(); }
    assert.match(v.v.why, why instanceof RegExp ? why : new RegExp(why.replace(/[?.“”]/g, '\\$&')), what);
    assert.ok(!out.isError, `${what}: ${out.text}`); assert.strictEqual(acts(t.log).length, 1, what);
  }
  // It moves once and then stands still, with nothing on it: one more look, no question.
  const t = shop({}, {}, 'Hills');
  await t.h.screenText(); t.h.judge(press);
  let moved = false; const about = t.b.about; t.b.about = async (n) => { if (!moved) { moved = true; t.s.elements[1].x += 6; } return about(n); };
  assert.ok(!(await t.h.run(press)).isError); assert.strictEqual(t.log.filter((l) => l === 'drawn').length, 2);
  // It moves once and is “Buy now” there.
  const u = shop({}, {}, () => (u.s.elements[1].x > 100 ? 'Buy now' : ''));
  await u.h.screenText(); u.h.judge(press);
  const first = u.b.about; u.b.about = async (n) => { u.s.elements[1].x = 106; return first(n); };
  assert.ok((await u.h.run(press)).isError); assert.deepStrictEqual(acts(u.log), []);
});
test('one yes, one press that may cost money: places', async () => {
  const two = (drawn) => { const t = shop({}, {}, 'Hills'); t.s.elements = [el(1, 'Photos', { role: 'Text' }), el(2, ''), el(3, '')]; t.b.drawnOn = async (p) => { t.log.push('drawn'); const w = drawn[p.y / 100]; if (!w) throw new Error('no picture'); return w; }; return t; };
  const both = call('click', { at: '160,220 160,320' });
  // The first can't be read, the second says “Buy now”: the yes is for the first, and the second is left alone.
  for (const [what, drawn] of Object.entries({ 'unread, then Buy now': { 3: 'Buy now' }, 'both unread': {}, 'both say Buy now': { 2: 'Buy now', 3: 'Buy now' } })) {
    const t = two(drawn), { v, run } = await go(t, both);
    assert.deepStrictEqual([v.risk, v.pays], ['ask', true], what); assert.strictEqual(v.why.split('This may cost money.').length, 2, `${what}: it names one`);
    const out = await run();
    assert.ok(out.isError, what); assert.strictEqual(acts(t.log).length, 1, `${what}: ${t.log}`);
    assert.match(out.text, /The first 1 of 2 places were clicked: leave them out next time/, what); assert.match(out.text, /only the places that are left/);
    // The one that is left gets its own question.
    const rest = await go(t, call('click', { at: '160,320' }, 'd'));
    assert.strictEqual(rest.v.pays, true, what); assert.ok(!(await rest.run()).isError); assert.strictEqual(acts(t.log).length, 2, what);
  }
  // Three places, two of them unreadable, found out only at the press: nothing is clicked before all are looked at.
  const t = two({ 2: 'Hills' }); t.s.elements.push(el(4, ''));
  const three = call('click', { at: '160,220 160,320 160,420' });
  await t.h.screenText(); t.h.judge(three);
  const out = await t.h.run(three);
  assert.ok(out.isError); assert.match(out.text, /Nothing was clicked/); assert.deepStrictEqual(acts(t.log), []);
  // The first turns out harmless after the yes: the yes doesn't move on to the second.
  const u = two({}), asked = await go(u, both);
  u.b.drawnOn = async (p) => (p.y === 200 ? 'Hills' : 'Buy now');
  await new Promise((done) => setTimeout(done, 2100));
  assert.ok((await asked.run()).isError); assert.strictEqual(acts(u.log).length, 1);
  // The same place twice counts as two, and so does a double click.
  const w = two({ 2: 'Buy now' });
  assert.ok((await (await go(w, call('click', { at: '160,220 160,220' }))).run()).isError); assert.strictEqual(acts(w.log).length, 1);
  const d = two({ 2: 'Buy now' });
  assert.match((await (await go(d, call('click', { element: 2, kind: 'double' }))).run()).text, /press.*twice/); assert.deepStrictEqual(acts(d.log), []);
});
/** Asks, lets something happen while the question is up, then takes the yes. The assistant judges once more after it. */
async function meanwhile(t, c, change) {
  const { v, run } = await go(t, c);
  await new Promise((done) => setTimeout(done, 2));
  change(t.s, t);
  t.h.judge(c);
  return { v, out: await run() };
}
const twice = { 'by place': call('click', { at: '160,220' }), 'by number': call('click', { element: 2 }), 'by key': call('press_keys', { keys: 'enter' }), 'by typing': call('type_text', { text: 'a\n' }) };
/** Ten other things that keep their identity, so that it can be relied on. */
const ids = (t, on = true) => { t.s.elements[1].id = 'a1'; for (let i = 0; i < 10; i++) t.s.elements.push(el(10 + i, `Photo ${i}`, { x: 600, y: 500 + i * 40, h: 20, id: on ? `p${i}` : `p${i}-0` })); };
test('of several keys only the first may pay, and the keyboard has to be where it was', async () => {
  /** Tab moves on to the next one. */
  const row = (labels, shopping = true) => {
    const t = shop({}, {}, '');
    t.s.elements = [el(1, shopping ? 'Checkout. Order total 49 EUR' : 'Three photos', { role: 'Text' }), ...labels.map((l, i) => el(i + 2, l, { focused: !i }))];
    t.b.keys = async (k) => { t.log.push(`keys ${k}`); if (k === 'tab') { const at = t.s.elements.findIndex((e) => e.focused); t.s.elements[at].focused = false; t.s.elements[at + 1].focused = true; } };
    return t;
  };
  const keys = (k) => call('press_keys', { keys: k }), swap = (label) => (s) => { s.elements[1].label = label; };
  for (const [what, t, k, change, pressed, asks] of [
    ['Enter alone still pays after its yes', row(['Buy now']), 'enter', () => {}, ['keys enter'], true],
    ['Tab, Enter in a shop: nobody is asked about paying in vain', row(['Read more', 'Buy now']), 'tab enter', () => {}, ['keys tab'], false],
    ['the same without a sign of a shop', row(['Read more', 'Buy now'], false), 'tab enter', () => {}, ['keys tab'], false],
    ['from one “Buy now” to another', row(['Buy now', 'Buy now']), 'tab enter', () => {}, ['keys tab'], false],
    ['Enter, Tab, Enter pays once', row(['Buy now', 'Buy now']), 'enter tab enter', () => {}, ['keys enter', 'keys tab'], true],
    ['a question about a later key, and the keyboard is elsewhere by then', row(['Read more', 'Next'], false), 'tab enter', swap('Delete'), [], false],
  ]) {
    const { v, out } = await meanwhile(t, keys(k), change);
    assert.strictEqual(!!v.pays, asks, `${what}: ${v.why}`); assert.deepStrictEqual(acts(t.log), pressed, `${what}: ${out.text}`);
  }
});
test('a yes counts for what was there when the question was asked: another button there is refused', async () => {
  const cases = {
    'another one that couldn’t be read either': [{ how: () => { throw new Error('no picture'); } }, (s) => { s.elements[1].id = 'a2'; }],
    'its words went from Buy phone to Buy car': [{ how: 'Buy phone' }, (s) => { s.drawn = 'Buy car'; }],
    'its price went up': [{ how: 'Buy for 5 €' }, (s) => { s.drawn = 'Buy for 500 €'; }],
    'its name in the page': [{ how: '', about: { code: 'p | buy-phone' } }, (s) => { s.about = { code: 'p | buy-car', whole: true }; }],
    'its link': [{ how: '', about: { link: 'https://shop.example/checkout?item=1' } }, (s) => { s.about = { link: 'https://shop.example/checkout?item=2', whole: true }; }],
    'a named one of another product': [{ how: '', name: 'Buy now', beside: 'Lamp 24.99 EUR' }, (s) => { s.elements[0].label = 'Phone 499 EUR'; }],
    'the same product for another price': [{ how: '', name: 'Buy now', beside: 'Lamp € 24.99' }, (s) => { s.elements[0].label = 'Lamp € 249.99'; }],
  };
  Object.assign(cases, {
    'Phone became Phone case': [{ how: '', name: 'Buy now', beside: 'Phone' }, (s) => { s.elements[0].label = 'Phone case'; }],
    'Phone case became Phone': [{ how: '', name: 'Buy now', beside: 'Phone case' }, (s) => { s.elements[0].label = 'Phone'; }],
    'more gems on the button': [{ how: 'Buy 100 gems' }, (s) => { s.drawn = 'Buy 1000 gems'; }],
    'the lower price is gone': [{ how: '', name: 'Buy now', beside: 'Lamp $10 $5' }, (s) => { s.elements[0].label = 'Lamp $10'; }],
    'a higher price is new': [{ how: '', name: 'Buy now', beside: 'Lamp $5' }, (s) => { s.elements[0].label = 'Lamp $5 then $99'; }],
    'the first price at all': [{ how: '', name: 'Buy now', beside: 'Lamp' }, (s) => { s.elements[0].label = 'Lamp $5'; }],
    'was and now': [{ how: '', name: 'Buy now', beside: 'Lamp, was $10 now $5' }, (s) => { s.elements[0].label = 'Lamp, was $5 now $10'; }],
    'another currency': [{ how: '', name: 'Buy now', beside: 'Lamp $5' }, (s) => { s.elements[0].label = 'Lamp €5'; }],
  });
  const card = (title, price) => (s) => { s.elements.push(el(40, title, { role: 'Text', y: 130, h: 20 }), el(41, price, { role: 'Text', y: 160, h: 20 })); };
  cases['a named one, with another product above it'] = [{ how: '', name: 'Buy now', card: card('Table lamp', '24.99 EUR') }, (s) => { s.elements.splice(-2); card('Phone', '499 EUR')(s); }];
  cases['a named one, with another price above it'] = [{ how: '', name: 'Buy now', card: card('Table lamp', '24.99 EUR') }, (s) => { s.elements.splice(-2); card('Table lamp', '249.99 EUR')(s); }];
  for (const [what, [{ how, about = {}, name = '', beside, card: put }, change]] of Object.entries(cases)) for (const [way, c] of Object.entries(twice)) {
    const make = () => { const t = shop({}, about, how); ids(t); Object.assign(t.s.elements[1], { label: name, focused: way.includes('key') || way.includes('typing') }); if (beside) Object.assign(t.s.elements[0], { label: beside, y: 210, x: 300 }); put?.(t.s); return t; };
    const t = make(), { v, out } = await meanwhile(t, c, change);
    assert.strictEqual(v.pays, true, `${what}, ${way}: ${v.why}`);
    assert.ok(out.isError, `${what}, ${way}: pressed`); assert.deepStrictEqual(acts(t.log), [], `${what}, ${way}`);
    // Nothing changed: the same yes counts.
    const same = make(), fine = await meanwhile(same, c, () => {});
    assert.ok(!fine.out.isError, `${what}, ${way}: ${fine.out.text}`); assert.strictEqual(acts(same.log).length, 1);
    // Asked anew, it is pressed.
    const next = await go(t, { ...c, id: 'd' });
    assert.ok(!(await next.run()).isError, `${what}, ${way}: again`); assert.strictEqual(acts(t.log).length, 1);
  }
});
test('what changes all the time costs no yes', async () => {
  const beside = (label) => (s) => { s.elements[0].label = label; };
  const cases = {
    'a countdown beside it': ['Offer ends in 00:12', beside('Offer ends in 00:07')], 'people looking': ['3 people are looking at this', beside('17 people are looking at this')],
    'something new beside it': ['Lamp 24.99 EUR', (s) => { s.elements.push(el(30, 'In stock', { role: 'Text', x: 500, y: 210 })); }],
    'something new above it, which pushes the rest up': ['Lamp', (s) => { for (const e of s.elements) if (e.n >= 50) e.y -= 14; s.elements.push(el(60, 'Only today', { role: 'Text', y: 186, h: 12 })); }],
    'names the page makes up anew': ['Lamp', (s) => { s.about = { code: 'p | buy-phone | css-1x9f-42 | :r9: | button-18', whole: true }; }],
    'a clock on the button': ['Lamp', (s) => { s.drawn = 'Buy phone 00:07'; }],
    'the price can’t be read any more': ['Lamp 24.99 EUR', (s) => { s.elements[0].label = 'Lamp'; for (const e of s.elements) if (/EUR/.test(e.label)) e.label = 'Sale'; }],
    'a countdown above it': ['Lamp', (s) => { s.elements.at(-1).label = 'Ends in 00:01'; }],
    'it moved a little': ['Lamp 24.99 EUR', (s) => { for (const e of s.elements) e.y += 6; }],
    'it couldn’t be looked at any more': ['Lamp', (s) => { s.drawn = () => { throw new Error('no picture'); }; s.about = () => { throw new Error('took too long'); }; }],
    'one letter was read wrong': ['Lamp', (s) => { s.drawn = 'Buy phome'; }], 'it glows': ['Lamp', (s) => { s.about = { code: 'p | buy-phone | is-pulsing', whole: true }; }],
  };
  for (const [what, [label, change]] of Object.entries(cases)) for (const name of ['', 'Buy now']) for (const [way, c] of Object.entries(twice)) {
    const t = shop({}, { code: 'p | buy-phone | css-1x9f-41 | :r5: | button-17' }, what.includes('clock') ? 'Buy phone 00:12' : 'Buy phone'); ids(t);
    Object.assign(t.s.elements[0], { label, y: 210, x: 300 }); Object.assign(t.s.elements[1], { label: name, focused: way.includes('key') || way.includes('typing') });
    for (const [i, l] of ['Table lamp', '24.99 EUR', 'With a warm light', 'Free delivery', 'Ends in 00:09'].entries()) t.s.elements.push(el(50 + i, l, { role: 'Text', y: 115 + i * 14, h: 12 }));
    const { v, out } = await meanwhile(t, c, change);
    assert.strictEqual(v.pays, true, `${what}, ${way}`); assert.ok(!out.isError, `${what}, “${name}”, ${way}: ${out.text}`); assert.strictEqual(acts(t.log).length, 1, `${what}, ${way}`);
  }
});
test('a line of news beside or above the button costs no yes, but a price in it does', async () => {
  const news = ['Anna just bought this', 'Peter looked at it', 'Free shipping', '30-day returns'];
  for (const name of ['', 'Buy now']) for (const y of [210, 150]) for (const [last, ok] of [['Maria likes it', true], ['Maria paid $99', false]]) for (const [way, c] of Object.entries(twice)) {
    const t = shop({}, {}, 'Buy lamp'); ids(t);
    Object.assign(t.s.elements[0], { label: news[0], y, h: 20, x: y > 200 ? 300 : 100 }); Object.assign(t.s.elements[1], { label: name, focused: way.includes('key') || way.includes('typing') });
    t.s.elements.push(el(30, 'Table lamp', { role: 'Text', y: 110, h: 20 }));
    await t.h.screenText();
    t.s.elements[0].label = news[1]; // it changes while the AI thinks
    await t.h.prepare(c);
    assert.strictEqual(t.h.judge(c).pays, true);
    t.s.elements[0].label = ok ? news[2] : last; t.h.judge(c);
    const out = await t.h.run(c);
    assert.strictEqual(!out.isError, ok, `“${name}”, ${y}, ${way}: ${out.text}`); assert.strictEqual(acts(t.log).length, ok ? 1 : 0);
  }
});
test('an identity that changes at every reading loses no yes', async () => {
  const t = shop({}, {}, () => { throw new Error('no picture'); }); ids(t);
  let n = 0; const read = t.b.snapshot; t.b.snapshot = async () => { const s = await read(); n++; for (const e of s.elements) if (e.id) e.id += `-${n}`; return s; };
  assert.ok(!(await (await go(t, press)).run()).isError); assert.strictEqual(acts(t.log).length, 1);
});
test('a button that the page draws anew keeps its yes only when everything around it is exactly the same', async () => {
  const cases = {
    'the same product': ['iPhone 15', () => {}, true], 'a clock beside it': ['iPhone 15, ends in 00:12', (s) => { s.elements[0].label = 'iPhone 15, ends in 00:07'; }, true],
    'the page shifted': ['iPhone 15', (s) => { for (const e of s.elements) e.y += 9; }, true], 'the next model for the same price': ['iPhone 15', (s) => { s.elements[0].label = 'iPhone 16'; }, false],
    'its label stands elsewhere': ['iPhone 15', (s) => { s.elements[0].x += 120; }, false], 'nothing around it to compare': ['', () => {}, false],
  };
  for (const [what, [label, change, ok]] of Object.entries(cases)) for (const y of [210, 150]) for (const [way, c] of Object.entries(twice)) for (const all of [false, true]) {
    const t = shop({}, {}, ''); ids(t); let n = 0;
    Object.assign(t.s.elements[0], { label, x: y > 200 ? 300 : 110, y, h: 20 }); Object.assign(t.s.elements[1], { label: 'Buy now', focused: way.includes('key') || way.includes('typing') });
    // Once while the question is up, or at every single reading.
    if (all) { const read = t.b.snapshot; t.b.snapshot = async () => { const s = await read(); s.elements[1].id = `a${n++}`; return s; }; }
    const { out } = await meanwhile(t, c, (s) => { s.elements[1].id = 'a2'; change(s); });
    assert.strictEqual(!out.isError, ok, `${what}, ${y}, ${way}, ${all ? 'always' : 'once'}: ${out.text}`); assert.strictEqual(acts(t.log).length, ok ? 1 : 0);
    if (!ok) assert.match(out.text, /another one than the user agreed to.*Read the screen, call it again and Bubble will ask/);
  }
  // The browser's own bars say nothing about the page.
  const b = shop({}, {}, ''); ids(b);
  b.s.elements = [el(1, 'Address and search bar', { role: 'Edit', x: 100, y: 60, h: 30 }), { ...b.s.elements[1], label: 'Buy now' }, el(3, 'Shop', { role: 'Document', x: 0, y: 100, w: 1000, h: 900 }), ...b.s.elements.slice(2)];
  assert.ok((await meanwhile(b, press, (s) => { s.elements[1].id = 'a2'; })).out.isError);
  // Without a name, but with the same address: the same one, drawn anew.
  const l = shop({}, { link: 'https://shop.example/checkout?item=1' }, ''); ids(l);
  assert.ok(!(await meanwhile(l, press, (s) => { s.elements[1].id = 'a2'; })).out.isError); assert.strictEqual(acts(l.log).length, 1);
});
test('the log says why a yes was lost, how often in a row, and no word of the page', async () => {
  const log = [], t = shop({}, {}, 'Buy phone'), h = createHands(() => t.b, { log: (l) => log.push(l) }), hands = { ...t, h };
  for (const [i, words] of ['Buy car', 'Buy lamp'].entries()) await meanwhile(hands, { ...press, id: `l${i}` }, (s) => { s.drawn = words; });
  const yes = log.filter((l) => l.part === 'yes');
  assert.strictEqual(yes.length, 2); assert.match(yes[0].how, /another text on it/); assert.doesNotMatch(yes[0].when, /in a row/); assert.match(yes[1].when, /lost 2 times in a row/);
  assert.ok(log.some((l) => l.part === 'identity')); assert.ok(log.some((l) => l.part === 'reading' && /^\d+ ms$/.test(l.how))); assert.doesNotMatch(JSON.stringify(log), /phone|car|lamp/i);
});
test('Linux: Bubble’s big window moves away before the question, once, and only when it lies there', async () => {
  const mine = Object.assign(new Error('my own'), { covered: true, own: true });
  for (const [what, small] of [['only the big one', false], ['the small one lies there too', true]]) {
    let open = true, moved = 0;
    const t = shop({}, {}, () => { if (open || small) throw mine; return 'Buy now'; });
    t.h = createHands(() => t.b, { aside: async () => { moved++; open = false; } });
    const { v, run } = await go(t, press);
    assert.deepStrictEqual([v.pays, moved], [true, 1].map((x, i) => (i ? x : !small)), what); assert.deepStrictEqual(acts(t.log), []);
    if (small) assert.ok((await run()).isError); else assert.ok(!(await run()).isError);
    assert.strictEqual(acts(t.log).length, small ? 0 : 1, what);
  }
  let moved = 0; const t = shop({}, {}, 'Hills'); t.h = createHands(() => t.b, { aside: async () => { moved++; } });
  await go(t, press); assert.strictEqual(moved, 0);
  // Found out only at the press, with nobody asked: it doesn't speak of a yes.
  const u = shop({}, {}, 'Hills'), late = await go(u, press);
  u.s.drawn = 'Buy now'; await new Promise((done) => setTimeout(done, 2050));
  const out = await late.run();
  assert.ok(out.isError); assert.match(out.text, /needs the user’s OK, because it may cost money\. Call it again/); assert.doesNotMatch(out.text, /agreed/);
});
test('the picture or the words inside a button count as the button', async () => {
  const inner = (role, label = '') => el(3, label, { role, x: 110, y: 210, w: 20, h: 20 });
  const ways = { place: call('click', { at: '120,220' }), number: call('click', { element: 3 }) };
  for (const [way, c] of Object.entries(ways)) for (const outer of ['push button', 'Button', 'link']) for (const part of [inner('image'), inner('icon'), inner('label', 'Now')]) for (const name of ['Buy now', 'Pay 49 EUR']) {
    const t = shop({}, { code: 'icon7' }, ''); t.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, name, { role: outer }), part];
    const { v, run } = await go(t, c), what = `${way}, ${part.role} in ${outer} “${name}”`;
    assert.deepStrictEqual([v.risk, v.pays], ['ask', true], what); assert.deepStrictEqual(acts(t.log), []);
    assert.ok(!(await run()).isError, what); assert.strictEqual(acts(t.log).length, 1, what);
    // Another button came around it.
    const u = shop({}, { code: 'icon7' }, ''); u.s.elements = t.s.elements.map((e) => ({ ...e }));
    assert.ok((await meanwhile(u, c, (s) => { s.elements[1].label = 'Pay 499 EUR'; })).out.isError, what); assert.deepStrictEqual(acts(u.log), [], what);
  }
  // Neither has a name: the whole button is looked at, once.
  const t = shop({}, {}, ''), seen = []; t.s.elements.push(inner('image'));
  t.b.drawnOn = async (p) => { seen.push(p.w); return 'Buy now'; };
  assert.strictEqual((await go(t, ways.place)).v.pays, true); assert.deepStrictEqual(seen, [120]);
  // By its number the thing itself is pressed, though it is judged as the button around it.
  for (const [role, name, drawn] of [['image', 'Buy now', ''], ['Button', 'Buy now', ''], ['image', '', 'Buy now']]) {
    const d = shop({ clickAt: async (x, y) => { d.log.push(`click ${x},${y}`); }, press: async (n) => { d.log.push(`press ${n}`); return role === 'Button'; } }, {}, drawn);
    d.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, name), inner(role)];
    const { v, run } = await go(d, ways.number); assert.strictEqual(v.pays, true, role);
    assert.ok(!(await run()).isError); assert.deepStrictEqual(acts(d.log), role === 'Button' ? ['press 3'] : ['press 3', 'click 120,220'], role);
  }
  // Whatever the size of the picture, and in whatever order they are listed. `at`: a place on both of them.
  const boxes = { inside: [110, 210, 20, 20], 'the same size': [100, 200, 120, 40], 'a pixel larger': [99, 199, 122, 42], 'over one edge': [99, 205, 60, 30], 'sticking out below': [110, 210, 40, 45] };
  for (const [size, [x, y, w, h]] of Object.entries(boxes)) for (const first of [false, true]) for (const label of ['', 'Cart']) for (const [way, c] of Object.entries({ place: call('click', { at: '120,220' }), number: call('click', { element: 3 }) })) {
    const t = shop({}, {}, ''), what = `${size}, ${first ? 'listed first' : 'listed after'}, “${label}”, ${way}`, both = [el(2, 'Buy now'), el(3, label, { role: 'image', x, y, w, h })];
    t.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), ...(first ? both.reverse() : both)];
    const { v } = await go(t, c); assert.strictEqual(v.pays, true, what);
    if (way === 'number') assert.match(v.why, label ? /Buy now.*The click goes to “Cart” on it/ : /Buy now.*The click goes to a picture on it/);
  }
  // A picture beside the button that the page still counts as a part of it.
  const part = shop({}, {}, ''); part.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, 'Buy now'), el(3, '', { role: 'image', x: 100, y: 250, in: 2 })];
  assert.strictEqual((await go(part, ways.number)).v.pays, true); delete part.s.elements[2].in; assert.ok(!(await go(part, { ...ways.number, id: 'd' })).v.pays);
  // A heart on a card that is a paying button itself: No presses nothing, Yes presses the heart and never the card.
  const card = shop({ press: async (n) => { card.log.push(`press ${n}`); } }, { code: 'icon-heart' }, '');
  card.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, 'Buy now, table lamp', { w: 400, h: 300 }), el(3, '', { x: 450, y: 210, w: 30, h: 30 })];
  const heart = await go(card, ways.number); assert.strictEqual(heart.v.pays, true); assert.match(heart.v.why, /The click goes to something without a name on it/); assert.deepStrictEqual(acts(card.log), []);
  assert.ok(!(await heart.run()).isError); assert.deepStrictEqual(acts(card.log), ['press 3']);
  // A button that doesn't pay leaves what lies on it as it was, and a button with its own name inside a link stays itself.
  const n = shop({}, {}, () => { throw new Error('no picture'); }); n.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, 'Next'), inner('image')];
  assert.strictEqual((await go(n, ways.place)).v.pays, true);
  const m = shop({}, {}, ''); m.s.elements = [el(1, 'Three photos', { role: 'Text', x: 600, y: 50 }), el(2, 'Buy now', { role: 'link' }), inner('Button', 'Details')];
  assert.ok(!(await go(m, ways.place)).v.pays);
});
test('a price written in pieces is a price, beside the button and above it', async () => {
  const pieces = (labels, y) => labels.map((l, i) => el(60 + i, l, { role: 'Text', x: (y > 200 ? 300 : 110) + i * 13, y: y + (i > 1 ? -2 : 0), w: 12, h: i > 1 ? 10 : 20 }));
  for (const y of [210, 150]) for (const [then, now, ok] of [
    [['$', '5'], ['$', '50'], false], [['$', '5', '99'], ['$', '5', '49'], false], [['5', '€'], ['50', '€'], false], [['$', '5'], ['€', '5'], false], [['EUR', '5'], ['EUR', '6'], false],
    [['$5', '99'], ['$5', '10'], false], [['$', '5'], ['$', '5'], true], [['3', '5'], ['4', '7'], true],
  ]) for (const [way, c] of Object.entries(twice)) {
    const t = shop({}, {}, ''); ids(t); Object.assign(t.s.elements[1], { label: 'Buy now', focused: way.includes('key') || way.includes('typing') });
    t.s.elements.push(...pieces(then, y));
    const { out } = await meanwhile(t, c, (s) => { s.elements.splice(-then.length, then.length, ...pieces(now, y)); });
    assert.strictEqual(!out.isError, ok, `${then.join(' ')} → ${now.join(' ')}, ${y}, ${way}: ${out.text}`); assert.strictEqual(acts(t.log).length, ok ? 1 : 0);
  }
  // Far apart, or on another line, they don't belong together: people looking, and a price elsewhere.
  const far = shop({}, {}, ''); ids(far); far.s.elements[1].label = 'Buy now';
  far.s.elements.push(el(60, '3', { role: 'Text', x: 300, y: 210, w: 10, h: 20 }), el(61, '$ 5', { role: 'Text', x: 500, y: 210, w: 20, h: 20 }));
  assert.ok(!(await meanwhile(far, press, (s) => { s.elements.at(-2).label = '4'; })).out.isError);
});
test('one yes, one press that may cost money: keys and typing', async () => {
  // Enter on one button, Tab, Enter on another.
  const t = shop({}, {}, 'Buy now');
  t.s.elements = [el(1, 'Photos', { role: 'Text' }), el(2, '', { focused: true }), el(3, '')];
  t.b.keys = async (k) => { t.log.push(`keys ${k}`); if (k === 'tab') { t.s.elements[1].focused = false; t.s.elements[2].focused = true; } };
  const { v, run } = await go(t, call('press_keys', { keys: 'enter tab enter' }));
  assert.strictEqual(v.pays, true);
  assert.match((await run()).text, /Press that key on its own/); assert.deepStrictEqual(acts(t.log), ['keys enter', 'keys tab']);
  const next = await go(t, call('press_keys', { keys: 'enter' }, 'd'));
  assert.strictEqual(next.v.pays, true); assert.ok(!(await next.run()).isError);
  const twice = shop({}, {}, 'Buy now'); twice.s.elements[1].focused = true;
  assert.ok((await (await go(twice, call('press_keys', { keys: 'enter enter' }))).run()).isError); assert.deepStrictEqual(acts(twice.log), ['keys enter']);
  const lines = shop({}, {}, 'Buy now'); lines.s.elements[1].focused = true;
  assert.match((await (await go(lines, call('type_text', { text: 'a\nb\n' }))).run()).text, /more than once/); assert.deepStrictEqual(acts(lines.log), []);
});
test('Linux: faint words count only when they point to paying', async () => {
  const png = Buffer.alloc(24); png.writeUInt32BE(400, 16);
  const said = (...words) => withWords({ snapshot: async () => ({ app: 'Google Chrome', exe: 'chrome', page: 9, frame: { x: 0, y: 0, w: 400, h: 300 }, elements: [1, 2, 3, 4, 5].map((n) => el(n, 'x')) }), capture: async () => ({ png, whole: false }), press: async () => true },
    () => ({ words: async () => words.map(([text, confidence]) => ({ text, line: text, confidence })) }));
  for (const [words, kept] of [[[['Buy now', 20]], 'Buy now'], [[['~l', 10]], ''], [[['Hills', 90], ['iz', 12]], 'Hills'], [[], '']]) {
    const b = said(...words); await b.snapshot();
    assert.strictEqual(await b.drawnOn({ x: 10, y: 10, w: 40, h: 20 }), kept);
  }
});
test('a look that reads nothing there is no question', async () => {
  const { v, run } = await go(shop({}, {}, ''), press);
  assert.strictEqual(v.pays, false);
  assert.ok(!(await run()).isError);
});
