'use strict';
const test = require('node:test');
const assert = require('node:assert');
const Motion = require('../src/renderer/motion');
const { Turn } = require('../src/turn');

const full = { x: 0, y: 0, w: 880, h: 600 }, pill = { x: 400, y: 69, w: 80, h: 26 };
const read = (t) => { const [x, y, sx, sy] = t.match(/-?[\d.]+/g).map(Number); return { x, y, sx, sy }; };

test('the curve is the Mac’s: a quick start, a soft landing, no bounce', () => {
  assert.equal(Motion.curve(0), 0);
  assert.equal(Motion.curve(1), 1);
  assert.ok(Motion.curve(0.25) > 0.6);
  for (let i = 1, last = 0; i <= 100; i++) { const k = Motion.curve(i / 100); assert.ok(k >= last && k <= 1); last = k; }
});
test('the glass starts as the pill and ends as the window', () => {
  const { glass } = Motion.frames(pill, full, full);
  const first = read(glass[0].transform), last = read(glass.at(-1).transform);
  assert.ok(Math.abs(first.sx * 880 - 80) < 0.1 && Math.abs(first.sy * 600 - 26) < 0.1);
  assert.deepEqual([first.x, first.y], [400, 69]);
  assert.deepEqual(last, { x: 0, y: 0, sx: 1, sy: 1 });
});
test('what is in it is never stretched and hangs from the top middle', () => {
  const { glass, inside } = Motion.frames(pill, full, full);
  glass.forEach((g, i) => {
    const out = read(g.transform), into = read(inside[i].transform);
    assert.ok(Math.abs(out.sx * into.sx - 1) < 0.001 && Math.abs(out.sy * into.sy - 1) < 0.001);
    const middle = out.x + out.sx * (into.x + into.sx * 440);
    assert.ok(Math.abs(middle - (out.x + out.sx * 440)) < 0.1, `${i}: ${middle}`);
  });
});
test('the logo flies from middle to middle', () => assert.equal(Motion.flight({ x: 410, y: 8, w: 60, h: 60 }, { x: 34, y: 33, w: 0, h: 0 }, 0.55), 'translate(-406.00px, -5.00px) scale(0.55)'));

function turns() {
  const jobs = new Map(), did = [];
  let id = 0;
  return { did, late: () => [...jobs.values()].forEach((f) => f()), turn: new Turn({ later: (f) => { jobs.set(++id, f); return id; }, clear: (i) => jobs.delete(i) }) };
}
test('the window jumps when the page is ready, once', async () => {
  const { turn, did, late } = turns();
  const { round, done } = turn.start(250, () => did.push('jump'));
  assert.ok(turn.waiting);
  turn.ready(round); turn.ready(round); late();
  await done;
  assert.deepEqual(did, ['jump']);
  assert.ok(!turn.waiting);
});
test('a page that is stuck doesn’t hold it up', async () => { const { turn, did, late } = turns(); const { done } = turn.start(250, () => did.push('jump')); late(); await done; assert.deepEqual(did, ['jump']); });
test('opened again while closing: the shrinking is dropped and nobody waits for ever', async () => {
  const { turn, did } = turns();
  const old = turn.start(1000, () => did.push('shrink'));
  const next = turn.start(250, () => did.push('grow'));
  await old.done;
  turn.ready(old.round);
  assert.deepEqual(did, []);
  turn.ready(next.round);
  assert.deepEqual(did, ['grow']);
});
