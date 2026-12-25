'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { Fold } = require('../src/fold');

function setup() {
  const s = { time: 0, focus: true, folds: 0, jobs: [] };
  s.fold = new Fold({ isFocused: () => s.focus, now: () => s.time, later: (f, ms) => s.jobs.push([s.time + ms, f]), fold: () => { s.folds++; s.fold.closed(); } });
  s.pass = (ms) => { s.time += ms; const due = s.jobs.filter(([t]) => t <= s.time); s.jobs = s.jobs.filter(([t]) => t > s.time); due.forEach(([, f]) => f()); };
  s.leave = () => { s.focus = false; s.fold.blurred(); };
  s.back = () => { s.focus = true; s.fold.focused(); };
  s.fold.opened();
  s.pass(2000);
  return s;
}

test('clicking on another app folds the window', () => { const s = setup(); s.leave(); assert.equal(s.folds, 0); s.pass(300); assert.equal(s.folds, 1); });
test('a blink without anyone clicking away does not', () => { const s = setup(); s.leave(); s.pass(100); s.back(); s.pass(1000); assert.equal(s.folds, 0); });
test('a blur while the window still has the keyboard does not', () => { const s = setup(); s.fold.blurred(); s.pass(1000); assert.equal(s.folds, 0); });
test('not within a second of opening', () => { const s = setup(); s.fold.closed(); s.fold.opened(); s.pass(500); s.leave(); s.pass(5000); assert.equal(s.folds, 0); });
test('not in Settings', () => { const s = setup(); s.fold.page = 'settings'; s.leave(); s.pass(5000); assert.equal(s.folds, 0); });
test('not while Bubble works or asks, but when the work ends', () => { const s = setup(); s.fold.working(true); s.leave(); s.pass(5000); assert.equal(s.folds, 0); s.fold.working(false); assert.equal(s.folds, 1); });
test('the user came back before the work ended: it stays', () => { const s = setup(); s.fold.working(true); s.leave(); s.pass(500); s.back(); s.fold.working(false); assert.equal(s.folds, 0); });
test('a blur from closing does nothing to the next opening', () => { const s = setup(); s.leave(); s.fold.closed(); s.fold.opened(); s.pass(5000); assert.equal(s.folds, 0); });
