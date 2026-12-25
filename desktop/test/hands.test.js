'use strict';
const test = require('node:test');
const assert = require('node:assert');
const hands = require('../src/hands');

function make(change = {}) {
  const log = [];
  const backend = { ...hands.fakeBackend((s) => log.push(s)), ...change };
  return { h: hands.createHands(() => backend), log, backend };
}
const call = (name, args = {}, id = 'c1') => ({ id, name, arguments: args });
async function go(h, c) {
  const risk = h.judge(c);
  return { risk, out: await h.run(c) };
}

test('tools and screen text', async () => {
  const { h } = make();
  assert.deepStrictEqual(h.tools.map((t) => t.name), ['read_screen', 'look', 'open_app', 'open_url', 'click', 'type_text', 'press_keys', 'scroll', 'wait']);
  const t = await h.screenText();
  assert.match(t, /^App: Example Mail, window "New message"\n/);
  assert.match(t, /4 button "Send"/);
  assert.match(t, /7 password field "Password"/);
});

test('send is asked every time and runs after judge', async () => {
  const { h, log } = make();
  await h.screenText();
  const { risk, out } = await go(h, call('click', { element: 4 }));
  assert.strictEqual(risk.risk, 'ask');
  assert.ok(!out.isError, out.text);
  assert.deepStrictEqual(log, ['press 4']);
});

test('an ask action without judge is refused', async () => {
  const { h, log } = make();
  await h.screenText();
  assert.ok((await h.run(call('click', { element: 4 }))).isError);
  assert.deepStrictEqual(log, []);
});

test('plain click needs control; press false falls back to the mouse', async () => {
  const { h, log } = make({ press: async () => false });
  await h.screenText();
  const { risk, out } = await go(h, call('click', { element: 5 }));
  assert.strictEqual(risk.risk, 'control');
  assert.ok(!out.isError, out.text);
  assert.match(log[0], /^click 165,494/);
});

test('screen changed after the yes', async () => {
  const { h, log, backend } = make();
  await h.screenText();
  const c = call('click', { element: 4 });
  h.judge(c);
  const real = backend.snapshot;
  backend.snapshot = async () => ({ ...(await real()), window: 'Payment' });
  assert.ok((await h.run(c)).isError);
  assert.deepStrictEqual(log, []);
});

test('button that turned into another one is not clicked', async () => {
  const { h, log, backend } = make();
  await h.screenText();
  const real = backend.snapshot;
  backend.snapshot = async () => { const s = await real(); s.elements[4].label = 'Delete'; return s; };
  assert.ok((await go(h, call('click', { element: 5 }))).out.isError);
  assert.deepStrictEqual(log, []);
});

test('password field is never touched', async () => {
  const { h, log } = make();
  await h.screenText();
  for (const c of [call('click', { element: 7 }), call('type_text', { element: 7, text: 'x' })]) {
    const { risk, out } = await go(h, c);
    assert.strictEqual(risk.risk, 'never');
    assert.ok(out.isError);
  }
  assert.deepStrictEqual(log, []);
});

test('no picture with a password field on screen', async () => {
  const { h } = make();
  assert.ok((await go(h, call('look'))).out.isError);
  const plain = make({ snapshot: async () => ({ app: 'Paint', pid: 1, window: 'x', elements: [] }) });
  assert.ok(Buffer.isBuffer((await go(plain.h, call('look'))).out.image));
});

test('typing, keys, scroll, open', async () => {
  const { h, log } = make();
  await h.screenText();
  for (const c of [call('type_text', { text: 'hi' }), call('press_keys', { keys: 'ctrl+s' }), call('scroll', { direction: 'down' }), call('open_app', { name: 'Notepad' }), call('open_url', { url: 'example.com' })]) {
    const { out } = await go(h, c);
    assert.ok(!out.isError, out.text);
  }
  assert.deepStrictEqual(log, ['type 2 characters', 'keys ctrl+s', 'scroll down 1', 'open app Notepad', 'open https://example.com/']);
});

test('click at a place is judged by what lies there', async () => {
  const { h, log } = make();
  await h.screenText();
  // Send is at 120..210, 440..468 in a window at 100,100 sized 800x600.
  const { risk, out } = await go(h, call('click', { at: '80,590' }));
  assert.strictEqual(risk.risk, 'ask');
  assert.ok(!out.isError, out.text);
  assert.strictEqual(log.length, 1);
});

test('the user taking over stops the action', async () => {
  const { h, log } = make({ touched: async () => true });
  await h.screenText();
  const { out } = await go(h, call('click', { element: 5 }));
  assert.match(out.text, /user moved the mouse or typed/);
  assert.deepStrictEqual(log, []);
});

test('stop and abort', async () => {
  const { h } = make();
  const waiting = h.run(call('wait', { seconds: 5 }));
  setTimeout(() => h.stopEverything(), 50);
  assert.strictEqual((await waiting).text, 'Stopped.');
  const ac = new AbortController();
  ac.abort();
  assert.strictEqual((await h.run(call('wait'), ac.signal)).text, 'Stopped.');
});

test('screen words cannot fake lines', async () => {
  const { h } = make({ snapshot: async () => ({ app: 'X', pid: 1, window: 'a"\nApp: Y', elements: [{ n: 1, role: 'Button', label: 'ok"\n2 button "Send', x: 0, y: 0, w: 1, h: 1 }] }) });
  assert.strictEqual((await h.screenText()).split('\n').length, 3);
});

test('an address is not an app name, and a Linux-like backend works', async () => {
  const log = [];
  const base = hands.fakeBackend((s) => log.push(s));
  let own = false;
  const linux = { ...base, userTouched: async () => own, snapshot: async () => { const s = await base.snapshot(); s.frame = s.rect; delete s.rect; return s; } };
  const h = hands.createHands(() => linux);
  await h.screenText();
  assert.ok((await go(h, call('open_app', { name: 'https://example.com' }))).out.isError);
  own = true; // input before Bubble's first action of a call doesn't count
  assert.ok(!(await go(h, call('press_keys', { keys: 'ctrl+s' }))).out.isError);
  assert.match((await go(h, call('press_keys', { keys: 'up down' }))).out.text, /1 of 2 keys/);
  own = false;
  assert.ok(!(await go(h, call('click', { at: '80,590' }))).out.isError);
});

// ---------- second round ----------

const button = (n, label, x, y, more = {}) => ({ n, role: 'Button', label, value: '', x, y, w: 60, h: 20, enabled: true, focused: false, secret: false, ...more });
const page = (elements, more = {}) => ({ app: 'Example', exe: 'example', pid: 5, window: 'Page', rect: { x: 0, y: 0, w: 1000, h: 1000 }, elements, ...more });
/** Shows each screen in turn, and keeps the last. */
const showing = (...screens) => { let i = 0; return { snapshot: async () => screens[Math.min(i++, screens.length - 1)] }; };

test('more line', async () => {
  const last = async (more) => (await make({ snapshot: async () => page([button(1, 'A', 0, 0)], { more }) }).h.screenText()).split('\n').at(-1);
  assert.strictEqual(await last({ down: true }), 'There is more below. Scroll down to see it.');
  assert.strictEqual(await last({ up: true, down: true, left: false }), 'There is more above and below. Scroll up or down to see it.');
  assert.match(await last(undefined), /button "A"/);
  assert.match(await last({ down: false }), /button "A"/);
  assert.match(await make().h.screenText(), /8 button "Attach a file" \[off screen\]/);
});

test('an off-screen element is revealed, then pressed', async () => {
  const { h, log } = make();
  await h.screenText();
  const { out } = await go(h, call('click', { element: 8 }));
  assert.ok(!out.isError, out.text);
  assert.deepStrictEqual(log, ['reveal 8', 'press 8']);
});

test('an off-screen Delete is asked about before anything moves', async () => {
  const { h, log } = make();
  await h.screenText();
  assert.ok((await h.run(call('click', { element: 9 }))).isError);
  assert.deepStrictEqual(log, []);
  const { risk, out } = await go(h, call('click', { element: 9 }));
  assert.deepStrictEqual([risk.risk, risk.kind, risk.always], ['ask', 'deleting', true]);
  assert.ok(!out.isError, out.text);
  assert.deepStrictEqual(log, ['reveal 9', 'press 9']);
});

test('revealing nothing, or something else, presses nothing', async () => {
  const off = page([button(1, 'More', 0, 2000, { offscreen: true })]);
  for (const change of [
    { ...showing(off), reveal: undefined },
    { ...showing(off), reveal: async () => false },
    { ...showing(off), reveal: async () => {} },
    { ...showing(off, off, page([button(1, 'Delete', 0, 100)])), reveal: async () => {} },
    { ...showing(page([button(1, 'More', 0, 2000, { offscreen: true }), button(2, 'More', 0, 2100, { offscreen: true })])), reveal: async () => {} },
  ]) {
    const { h, log } = make(change);
    await h.screenText();
    assert.ok((await go(h, call('click', { element: 1 }))).out.isError);
    assert.deepStrictEqual(log, []);
  }
});

test('rows that moved up do not lend their button to another row', async () => {
  const rows = (names) => page(names.flatMap((name, i) => [{ ...button(i * 2 + 1, name, 0, i * 25), role: 'Text' }, button(i * 2 + 2, 'Open', 200, i * 25)]));
  const { h, log } = make(showing(rows(['Ann', 'Bob', 'Cy']), rows(['Bob', 'Cy'])));
  await h.screenText();
  assert.ok((await go(h, call('click', { element: 4 }))).out.isError);
  assert.deepStrictEqual(log, []);
  const same = make(showing(rows(['Ann', 'Bob', 'Cy'])));
  await same.h.screenText();
  assert.ok(!(await go(same.h, call('click', { element: 4 }))).out.isError);
});

test('another window or app: nothing is pressed', async () => {
  const a = page([button(1, 'Next page', 0, 0)]);
  for (const now of [{ ...a, window: 'Other' }, { ...a, pid: 6 }, { ...a, dialog: true }, { ...a, app: 'Else' }]) {
    const { h, log } = make(showing(a, now));
    await h.screenText();
    assert.ok((await go(h, call('click', { element: 1 }))).out.isError);
    assert.deepStrictEqual(log, []);
  }
  const ok = make(showing(a, { ...a, window: '*Page' }));
  await ok.h.screenText();
  assert.ok(!(await go(ok.h, call('click', { element: 1 }))).out.isError);
});

test('a yes for one question is not a yes for another', async () => {
  const dialog = (words) => page([{ ...button(1, words, 0, 0), role: 'Text' }, button(2, 'Yes', 0, 50)], { dialog: true });
  const { h, log } = make(showing(dialog('Send it?'), dialog('Delete everything?')));
  await h.screenText();
  assert.ok((await go(h, call('click', { element: 2 }))).out.isError);
  assert.deepStrictEqual(log, []);
});

test('keys: the place after Tab is judged by itself', async () => {
  const on = (label) => page([button(1, 'x', 0, 0), button(2, label, 0, 50, { focused: true })]);
  const sends = make(showing(on('A1'), on('A1'), on('Submit')));
  await sends.h.screenText();
  assert.ok(!(await go(sends.h, call('press_keys', { keys: 'tab enter' }))).out.isError);
  const deletes = make(showing(on('A1'), on('A1'), on('Delete')));
  await deletes.h.screenText();
  assert.ok((await go(deletes.h, call('press_keys', { keys: 'tab enter' }))).out.isError);
  assert.deepStrictEqual(deletes.log, ['keys tab']);
});

test('several places: every question is shown, and mixed ones are never "always"', async () => {
  const { h } = make({ snapshot: async () => page([button(1, 'Send', 0, 0), button(2, 'Delete', 500, 500)]) });
  await h.screenText();
  const v = h.judge(call('click', { at: '10,10 510,510' }));
  assert.match(v.why, /Send.*Delete/);
  assert.deepStrictEqual([v.risk, v.kind, v.always], ['ask', 'several', false]);
});

test('long text stops when the keyboard jumps', async () => {
  const field = (n, label, secret, focused) => ({ ...button(n, label, 0, n * 40), role: 'Edit', secret, focused });
  const before = page([field(1, 'Note', false, true), field(2, 'Password', true, false)]);
  const after = page([field(1, 'Note', false, false), field(2, 'Password', true, true)]);
  const { h, log } = make(showing(before, before, after));
  await h.screenText();
  assert.match((await go(h, call('type_text', { text: 'a'.repeat(900) }))).out.text, /400 of 900/);
  assert.deepStrictEqual(log, ['type 400 characters']);
});

test('one click on a file uses the mouse, never its own “open”', async () => {
  const { h, log } = make({ snapshot: async () => page([{ ...button(1, 'Photos', 0, 0), role: 'ListItem' }], { app: 'Windows Explorer', exe: 'explorer' }) });
  await h.screenText();
  assert.ok(!(await go(h, call('click', { element: 1 }))).out.isError);
  assert.match(log[0], /^click /);
});

test('a shop page is recognised from what is in view, a mail about an order is not', () => {
  const { scene } = require('../src/hands');
  const e = (n, label, more = {}) => ({ n, role: 'Button', label, x: 0, y: n * 30, w: 90, h: 20, ...more });
  const page = [e(1, 'Lamp'), e(2, '$24.99'), e(3, 'Add to cart'), e(4, 'Proceed')];
  assert.deepStrictEqual([scene({ app: 'Google Chrome', exe: 'chrome', window: 'Lamps', elements: page }).shop, scene({ app: 'Outlook', exe: 'outlook', window: 'Inbox', elements: page }).shop], [true, false]);
  assert.strictEqual(scene({ app: 'Google Chrome', exe: 'chrome', window: 'x', elements: [e(1, 'Order total', { offscreen: true })] }).till, false);
  // Words from a picture: the line says what one word can't.
  assert.strictEqual(scene({ app: 'Shop', window: 'x', ocr: true, elements: [e(1, 'Order', { role: 'ocr', hint: 'Order total $5' })] }).till, true);
});
test('a click on Proceed in a shop asks about money and can never be allowed for good', async () => {
  const { createHands } = require('../src/hands');
  const e = (n, label, role = 'Button') => ({ n, role, label, value: '', enabled: true, focused: false, secret: false, x: 10, y: n * 30, w: 90, h: 20 });
  let clicks = 0;
  const hands = createHands(() => ({ snapshot: async () => ({ app: 'Google Chrome', exe: 'chrome', pid: 5, window: 'Lamps', rect: { x: 0, y: 0, w: 500, h: 500 }, elements: [e(1, '$24.99', 'Text'), e(2, 'Add to cart'), e(3, 'Proceed')] }), press: async () => { clicks++; }, stop() {} }));
  await hands.screenText();
  const call = { id: 'a', name: 'click', arguments: { element: 3 } };
  const v = hands.judge(call);
  assert.deepStrictEqual([v.risk, v.pays, v.always, v.kind], ['ask', true, false, 'paying']);
  assert.ok(!(await hands.run(call)).isError);
  // Without a question before it, it isn't pressed.
  assert.ok((await hands.run({ ...call, id: 'b' })).isError);
  assert.strictEqual(clicks, 1);
});
