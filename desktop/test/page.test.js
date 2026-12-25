'use strict';
// The window's own page, run without a window: a small stand-in for the parts of a browser it uses.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs'), path = require('path'), vm = require('vm');

class Node {
  constructor(tag, text) { Object.assign(this, { tagName: String(tag).toUpperCase(), text, kids: [], up: null, attrs: {}, on: {}, className: '', dataset: {}, scrollTop: 0, scrollHeight: 0, clientHeight: 0, value: '', disabled: false, offsetHeight: 0 });
    this.style = { setProperty(k, v) { this[k] = v; }, removeProperty(k) { delete this[k]; } };
    const has = () => this.className.split(' ').filter(Boolean);
    this.classList = { add: (...n) => { this.className = [...new Set([...has(), ...n])].join(' '); }, remove: (...n) => { this.className = has().filter((x) => !n.includes(x)).join(' '); },
      contains: (n) => has().includes(n), toggle: (n, on) => (on ? this.classList.add(n) : this.classList.remove(n)) }; }
  get hidden() { return 'hidden' in this.attrs; }
  set hidden(on) { if (on) this.attrs.hidden = ''; else delete this.attrs.hidden; }
  get id() { return this.attrs.id; }
  get textContent() { return this.text ?? this.kids.map((k) => k.textContent).join(' '); }
  set textContent(t) { this.replaceChildren(String(t)); }
  set innerHTML(_) { this.replaceChildren(new Node('svg')); }
  get firstChild() { return this.kids[0]; }
  setAttribute(k, v) { if (k === 'class') this.className = v; else this.attrs[k] = String(v); }
  append(...list) { for (const k of list) { const n = k instanceof Node ? k : new Node('#text', String(k)); if (n.up) n.up.kids = n.up.kids.filter((x) => x !== n); n.up = this; this.kids.push(n); } }
  replaceChildren(...list) { for (const k of this.kids) k.up = null; this.kids = []; this.append(...list); }
  addEventListener(name, f) { (this.on[name] ||= []).push(f); }
  fire(name, more = {}) { for (const f of this.on[name] || []) f({ target: this, currentTarget: this, preventDefault() {}, stopPropagation() {}, ...more }); }
  click() { this.fire('click'); }
  closest(what) { for (let n = this; n; n = n.up) if (n.tagName !== '#TEXT' && n.fits(what)) return n; return null; }
  // Drawn: in the page and nothing around it hidden, as style.css says it.
  getClientRects() { let n = this; for (; n.up; n = n.up) if (n.hidden || (n.id === 'closed' && (n.classList.contains('away') || n.classList.contains('blank')))) return []; return n.tagName === 'DOCUMENT' ? [{}] : []; }
  get parentElement() { return this.up; }
  getAnimations() { return this.motions || []; }
  /** `dead`: takes no clicks although no rule says so. */
  get clicks() { for (let n = this; n; n = n.up) { if (n.style['pointer-events']) return n.style['pointer-events']; if (n.dead) return 'none'; } return 'auto'; }
  /** `stuck`: hidden although no rule says so, as seen on Linux. */
  get look() {
    let visibility = 'visible';
    for (let n = this; n; n = n.up) { if (n.style.visibility) { visibility = n.style.visibility; break; } if (n.stuck) { visibility = 'hidden'; break; } }
    return { visibility, opacity: this.style.opacity ?? this.opacity ?? (this.classList.contains('waiting') ? '0' : '1'),
      clipPath: this.classList.contains('waiting') ? 'inset(50%)' : 'none', pointerEvents: this.clicks };
  }
  get out() { if (this.look.visibility !== 'visible') return true; for (let n = this; n; n = n.up) if (n.look.opacity === '0') return true; return false; }
  get isConnected() { let n = this; while (n.up) n = n.up; return n.tagName === 'DOCUMENT'; }
  remove() { if (this.up) this.up.kids = this.up.kids.filter((k) => k !== this); this.up = null; }
  contains(n) { for (; n; n = n.up) if (n === this) return true; return false; }
  focus() { let n = this; while (n.up) n = n.up; if (!n.deaf) n.activeElement = this; }
  blur() { let n = this; while (n.up) n = n.up; if (n.activeElement === this) n.activeElement = null; }
  select() {} scrollIntoView() {} setPointerCapture() {}
  // All boxes have the same place here, so a click goes to the one that was measured last.
  getBoundingClientRect() { let n = this; while (n.up) n = n.up; n.measured = this; return { x: 0, y: 0, left: 0, bottom: 0, width: 100, height: 100 }; }
  animate() { return { finished: Promise.resolve(), cancel() {} }; }
  all() { return this.kids.flatMap((k) => [k, ...k.all()]); }
  fits(part) { return part.trim().split(/(?=[.#[])/).every((p) => (p[0] === '.' ? this.classList.contains(p.slice(1)) : p[0] === '#' ? this.id === p.slice(1) : p[0] === '[' ? p.slice(1, -1).split('=')[0] in this.attrs : this.tagName === p.toUpperCase())); }
  querySelectorAll(what) { return this.all().filter((n) => what.split(',').some((one) => { const parts = one.trim().split(/\s+/); if (!n.fits(parts.at(-1))) return false; let up = n.up; for (const p of parts.slice(0, -1).reverse()) { while (up && !up.fits(p)) up = up.up; if (!up) return false; up = up.up; } return true; })); }
  querySelector(what) { return this.querySelectorAll(what)[0] || null; }
}

const tick = (ms = 5) => new Promise((r) => setTimeout(r, ms));

/** The page with a pretend main program. `slow` holds the answers to a call until they are let go. */
async function start(waiting = null) {
  const errors = [];
  let page = { waiting };
  const doc = new Node('document'), root = new Node('html');
  doc.append(root);
  doc.documentElement = root;
  for (const id of ['closed', 'logo', 'pill', 'word', 'pill-stop', 'pill-dots', 'ask-box', 'window']) {
    const n = new Node('div'); n.setAttribute('id', id); doc.querySelector(['logo', 'pill', 'ask-box'].includes(id) ? '#closed' : ['word', 'pill-stop', 'pill-dots'].includes(id) ? '#pill' : 'html').append(n);
  }
  doc.querySelector('#pill-stop').hidden = doc.querySelector('#window').hidden = true;
  doc.createElement = (tag) => new Node(tag);
  doc.getElementById = (id) => doc.querySelector(`#${id}`);
  doc.elementFromPoint = () => (doc.measured.clicks === 'none' || (doc.measured.closest('#window') && doc.querySelector('#window').classList.contains('waiting')) ? root : doc.measured);
  const chats = [{ id: 'old', title: 'Old chat', updated: 1, messages: [{ id: 'm', fromUser: true, text: 'Earlier', sent: 1 }] }];
  const copy = (v) => (v ? JSON.parse(JSON.stringify(v)) : null);
  const events = {}, sent = [], answers = [], held = {};
  const tell = (name, v) => events[name]?.(v);
  const call = (name, work) => async (...a) => { const v = work(...a); if (held[name]) await held[name].wait; if (held[name]?.fails) throw new Error('no'); return v; };
  const hold = (name, fails) => { let go; held[name] = { fails, wait: new Promise((r) => { go = r; }) }; if (fails) go(); return () => { go(); delete held[name]; }; };
  const api = {
    chats: { list: call('list', () => copy(chats)), get: call('get', (id) => copy(chats.find((c) => c.id === id))),
      create: call('create', () => { const c = { id: `new${chats.length}`, title: 'New chat', updated: Date.now(), messages: [] }; chats.unshift(c); return copy(c); }) },
    send: call('send', (id, text) => { sent.push([id, text]); chats.find((c) => c.id === id).messages.push({ id: `m${sent.length}`, fromUser: true, text, sent: Date.now() }); tell('busy', true); }),
    stop: async () => {}, answer: (v) => { answers.push(v); page.waiting = null; }, asked: call('asked', () => page.waiting), settings: { get: async () => ({ provider: 'custom', connection: 'api', models: {}, platform: 'linux' }) },
    keys: { has: async () => true }, lacks: async () => ({ provider: 'custom', connection: 'api', models: {}, platform: 'linux' }), version: async () => '1', voice: null, timers: null,
    size() {}, ready() {}, page() {}, open: () => tell('open', { open: true, round: 1, spot: { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 } }), close: () => tell('open', { open: false, round: 2, spot: { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 } }),
    on: (name, f) => { events[name] = f; },
  };
  const Saturn = { mount() {}, move() {}, show() {}, hear() {}, glow: () => new Node('i'), svg: () => '' };
  const box = vm.createContext({ document: doc, location: { search: '' }, URLSearchParams, setTimeout, clearTimeout, setInterval, clearInterval, performance: { now: () => performance.now() + 1000 }, console: { ...console, error: (...a) => errors.push(a.map(String).join(' ')) },
    matchMedia: () => ({ matches: false }), getComputedStyle: (n) => n.look, requestAnimationFrame: (f) => setTimeout(f, 1), addEventListener() {}, removeEventListener() {}, innerWidth: 100, innerHeight: 100, Saturn, Logos: new Proxy({}, { get: () => '' }),
    Motion: require('../src/renderer/motion'), navigator: {} });
  box.window = box; box.bubble = api;
  vm.runInContext(fs.readFileSync(path.join(__dirname, '..', 'src', 'renderer', 'app.js'), 'utf8'), box);
  await tick();
  page = {
    run: (code) => vm.runInContext(code, box), waiting, get inSight() { return doc.querySelectorAll('.question').filter((n) => n.getClientRects().length && !n.out).length; },
    doc, errors, sent, answers, tell, hold, chats,
    question: () => doc.querySelector('.question')?.textContent || '',
    stops: () => [...doc.querySelectorAll('[aria-label]')].some((n) => n.attrs['aria-label'] === 'Stop' && !n.hidden) || !doc.querySelector('#pill-stop').hidden,
    type(text) { const t = doc.querySelector('textarea'); t.value = text; t.fire('input'); t.fire('keydown', { key: 'Enter' }); },
    ask: () => { page.waiting = { question: 'Press “Proceed”? This may cost money.', detail: '', kind: 'action', always: false }; tell('ask', copy(page.waiting)); },
  };
  api.open();
  await tick(60);
  return page;
}

test('a request typed while “New chat” still waits for the disk goes to the new chat, and its question shows', async () => {
  const page = await start();
  const go = page.hold('create');
  page.doc.querySelector('#new').click();
  page.type('Click Proceed');
  await tick();
  go();
  await tick(30);
  assert.deepEqual(page.sent, [['new1', 'Click Proceed']]);
  page.ask();
  await tick(30);
  assert.match(page.question(), /cost money/);
});
test('“New chat” while a question waits: it stays in sight and can be answered', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.doc.querySelector('#new').click();
  await tick(30);
  assert.match(page.question(), /cost money/);
  page.doc.querySelectorAll('.question button')[0].click();
  assert.deepEqual(page.answers, ['no']);
});
test('Stop goes when the work is over, also when the chats can’t be read again', async () => {
  const page = await start();
  page.type('Hello');
  await tick(20);
  assert.ok(page.stops());
  const go = page.hold('list', true);
  page.tell('busy', false);
  await tick(20);
  go();
  assert.ok(!page.stops());
});
test('a late answer about the old chat doesn’t lead away from the new one', async () => {
  const page = await start();
  page.type('Hello');
  await tick(20);
  const go = page.hold('get');
  page.tell('busy', false);
  await tick();
  page.doc.querySelector('#new').click();
  await tick(20);
  go();
  await tick(20);
  page.type('Next');
  await tick(20);
  assert.equal(page.sent.at(-1)[0], 'new1');
});
test('closing and opening while a question waits: it shows once each time', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  const count = () => page.doc.querySelectorAll('.question').length;
  for (const [how, when] of [['close', 'before'], ['open', 'before'], ['close', 'during'], ['open', 'during']]) {
    if (when === 'before') page.ask();
    page.tell('open', { open: how === 'open', round: 3, spot: { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 } });
    if (when === 'during') page.ask();
    await tick(60);
    // Closed, the stand-in's width never gets small, so the page waits its 400 ms.
    if (how === 'close') await tick(500);
    assert.equal(count(), 1, `${how}, asked ${when}`);
  }
});

const YES = (page) => page.doc.querySelectorAll('.question button')[1];
const ASK = { question: 'Press “Proceed”? This may cost money.', detail: '', kind: 'action', always: false };
test('an opening that got stuck: the question comes into sight by itself, and a yes counts only from then', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.doc.querySelector('#window').classList.add('waiting');
  page.run('turning = performance.now()'); // it began, and never ends
  page.ask();
  assert.equal(page.inSight, 0);
  await tick(700);
  YES(page).click();
  assert.deepEqual(page.answers, [], 'a yes to a question nobody could see');
  await tick(1000);
  assert.equal(page.inSight, 1);
  YES(page).click();
  assert.deepEqual(page.answers, [], 'a yes right after it came into sight');
  await tick(650);
  YES(page).click();
  assert.deepEqual(page.answers, ['yes']);
});
test('a second, invisible question box goes away', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.run("$('ask-box').append(question()); checkAsk()");
  assert.equal(page.doc.querySelectorAll('.question').length, 1);
  assert.equal(page.inSight, 1);
});
test('a waiting question shows in Settings, once, and can be answered there', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.doc.querySelector('#settings-row').click();
  await tick(20);
  assert.equal(page.run('state.page'), 'settings');
  assert.equal(page.inSight, 1);
  page.doc.querySelectorAll('.question button')[0].click();
  assert.deepEqual(page.answers, ['no']);
  assert.equal(page.inSight, 0);
});
test('a lost message: the page finds the open question when it loads and when it opens', async () => {
  const loaded = await start({ ...ASK });
  assert.equal(loaded.inSight, 1);
  const page = await start();
  page.waiting = { ...ASK };
  const spot = { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 };
  page.tell('open', { open: false, round: 3, spot });
  await tick(560);
  assert.equal(page.inSight, 0);
  page.tell('open', { open: true, round: 4, spot });
  await tick(60);
  assert.equal(page.inSight, 1);
});
test('an old answer about the open question never brings back one that was answered', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.waiting = { ...ASK };
  const go = page.hold('asked');
  page.run('askAgain()');
  page.doc.querySelectorAll('.question button')[0].click();
  go();
  await tick(20);
  assert.equal(page.inSight, 0);
});

for (const [what, breakIt] of [
  ['one message', "reply = () => { throw new TypeError('broken') }; state.chat.messages.push({ id: 'x', fromUser: false, text: 'Hm' })"],
  ['the steps', "state.steps = [{ state: 'running', get text() { throw new TypeError('broken'); } }]"],
  ['the whole transcript', "Object.defineProperty(state.chat, 'messages', { get() { throw new TypeError('broken'); } })"],
  ['the chat list', "renderChats = () => { throw new TypeError('broken') }"],
  ['the chat page', "state.page = 'settings'; buildChat = () => { throw new TypeError('broken') }"],
]) {
  test(`${what} can’t be drawn: the question still shows once, can be answered, and the fault is written down`, async () => {
    const page = await start();
    page.type('Click Proceed');
    await tick(20);
    page.run(breakIt.replace(/^(\w+) = /, 'globalThis.$1 = '));
    page.ask();
    if (what === 'the chat list') page.run("showPage('chat')");
    assert.equal(page.inSight, 1);
    assert.equal(page.doc.querySelectorAll('.question').length, 1);
    assert.match(page.errors.join('\n'), /TypeError: broken/);
    assert.match(page.run("past.join(' | ')"), /failed .*TypeError/);
    await tick(300);
    YES(page).click();
    assert.deepEqual(page.answers, [], 'a yes too soon after it came into sight');
    await tick(350);
    YES(page).click();
    assert.deepEqual(page.answers, ['yes']);
    assert.equal(page.inSight, 0);
  });
}
test('an error while the window opens: it shows all the same, with the question', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.run("globalThis.good = morph; globalThis.morph = () => { throw new TypeError('broken') }");
  await assert.rejects(page.tell('open', { open: true, round: 5, spot: { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 } }), /broken/, 'the error is reported');
  assert.match(page.run("past.join(' | ')"), /failed opening: TypeError/);
  assert.equal(page.run('win.className'), '');
  assert.equal(page.inSight, 1);
});
test('the same question asked again while the transcript can’t be drawn: the buttons still answer it', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.run("Object.defineProperty(state.chat, 'messages', { get() { throw new TypeError('broken'); } })");
  page.ask();
  page.ask();
  assert.equal(page.inSight, 1);
  page.doc.querySelectorAll('.question button')[0].click();
  assert.deepEqual(page.answers, ['no']);
  assert.equal(page.inSight, 0);
});
const SPOT = { x: 0, y: 0, w: 10, h: 10, width: 100, height: 100 };
const notes = (page) => page.run("past.join(' | ')");
test('the window and the bubble are never hidden with something that is inherited', () => {
  const css = fs.readFileSync(path.join(__dirname, '..', 'src', 'renderer', 'style.css'), 'utf8');
  for (const [, rule, body] of css.replace(/\/\*[^]*?\*\//g, '').matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    if (/#window\.waiting|#closed\.(away|blank)/.test(rule)) assert.doesNotMatch(body, /visibility|pointer-events/, rule);
  }
});
test('the inside stays hidden after opening, no question: it is counted, shown, and let go at the next closing', async () => {
  const page = await start();
  page.tell('open', { open: false, round: 3, spot: SPOT });
  await tick(560);
  const inside = page.doc.querySelector('#inside');
  inside.stuck = true;
  await page.tell('open', { open: true, round: 4, spot: SPOT });
  assert.equal(page.run("turned.missing.join()"), '#inside hidden,#side hidden,#main hidden,message box hidden');
  assert.match(notes(page), /HIDDEN #inside hidden/);
  assert.ok(!inside.out);
  inside.stuck = false;
  await page.tell('open', { open: false, round: 5, spot: SPOT });
  assert.equal(inside.style.visibility, undefined);
  assert.equal(page.run("turned.missing.join()"), '');
});
test('the same with a question: it comes into sight, and is not drawn again and again', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.doc.querySelector('#inside').stuck = true;
  page.ask();
  assert.equal(page.inSight, 1);
  await tick(1200);
  assert.equal(page.run('mends'), 1);
  YES(page).click();
  assert.deepEqual(page.answers, ['yes']);
});
test('the pill stays hidden after closing: it is counted and shown, also the question under it', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  page.doc.querySelector('#pill').stuck = page.doc.querySelector('#ask-box').stuck = true;
  await page.tell('open', { open: false, round: 3, spot: SPOT });
  assert.match(page.run("turned.missing.join()"), /^#pill hidden,#ask-box hidden,question hidden$/);
  assert.ok(!page.doc.querySelector('#pill').out);
  assert.equal(page.inSight, 1);
});
test('a question that is only just fading in is no fault; one that stays clear is', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  const box = page.doc.querySelector('.question');
  box.opacity = '0';
  box.motions = [{ playState: 'running' }];
  page.run('checkAsk()');
  assert.equal(page.run('mends'), 0);
  box.motions = [{ playState: 'finished' }];
  page.run('checkAsk()');
  assert.equal(page.run('mends'), 1);
  assert.equal(page.inSight, 1);
});
test('a window that shows but takes no clicks is a fault too, with and without a question', async () => {
  const page = await start();
  const inside = page.doc.querySelector('#inside');
  page.tell('open', { open: false, round: 3, spot: SPOT });
  await tick(560);
  inside.dead = true;
  await page.tell('open', { open: true, round: 4, spot: SPOT });
  assert.equal(page.run('turned.missing.join()'), "#inside can't be pressed");
  assert.equal(inside.look.pointerEvents, 'auto');
  page.run('unforce()');
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  assert.equal(page.run('mends'), 1);
  assert.equal(inside.look.pointerEvents, 'auto');
});
test('while the window waits nothing in it gets the keyboard; when it shows, the message box does', async () => {
  const page = await start();
  page.tell('open', { open: false, round: 3, spot: SPOT });
  await tick(560);
  page.doc.activeElement = null;
  page.run('innerWidth = 10'); // the real window hasn't grown yet, so it waits
  const opened = page.tell('open', { open: true, round: 4, spot: SPOT });
  await tick(120);
  assert.ok(page.doc.querySelector('#window').classList.contains('waiting'));
  assert.equal(page.doc.activeElement, null);
  await opened;
  assert.equal(page.doc.activeElement?.tagName, 'TEXTAREA');
  assert.equal(page.run('turned.missing.join()'), '');
});
test('only something deeper stays hidden: it is counted by name and shown', async () => {
  for (const [id, name] of [['#side', '#side hidden'], ['#main', '#main hidden,message box hidden']]) {
    const page = await start();
    page.tell('open', { open: false, round: 3, spot: SPOT });
    await tick(560);
    page.doc.querySelector(id).stuck = true;
    await page.tell('open', { open: true, round: 4, spot: SPOT });
    assert.equal(page.run('turned.missing.join()'), name);
    assert.ok(!page.doc.querySelector(id).out);
  }
});
test('a No that can’t be pressed is counted and repaired, open and closed; the delete box over it is no fault', async () => {
  const page = await start();
  page.type('Click Proceed');
  await tick(20);
  page.ask();
  for (const [open, holder] of [[false, '#ask-box'], [true, '#main']]) {
    page.doc.querySelector(holder).dead = true;
    await page.tell('open', { open, round: 3, spot: SPOT });
    assert.equal(page.run('turned.missing.join()'), "No can't be pressed", holder);
    assert.equal(page.doc.querySelectorAll('.question button')[0].clicks, 'auto');
    page.doc.querySelector(holder).dead = false;
  }
  page.run('unforce()');
  page.doc.querySelector('#main').dead = true;
  assert.equal(page.run('hiddenParts().join()'), "No can't be pressed");
  page.run('state.deleting = state.chat');
  assert.equal(page.run('hiddenParts().join()'), '');
});
test('a window left waiting after it opened: the class goes, or it would go on stopping keys', async () => {
  const page = await start();
  page.doc.querySelector('#window').classList.add('waiting');
  page.run('checkTurn(round, mends)');
  assert.match(page.run('turned.missing.join()'), /#inside hidden/);
  assert.ok(!page.doc.querySelector('#window').classList.contains('waiting'));
  assert.equal(page.run('hiddenParts().join()'), '');
});
test('a question under the pill never squeezes the logo or the pill', () => {
  const css = fs.readFileSync(path.join(__dirname, '..', 'src', 'renderer', 'style.css'), 'utf8');
  assert.match(css, /#logo, #pill \{ flex: none; \}/);
});
