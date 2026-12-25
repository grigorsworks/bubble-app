'use strict';
// The real window changes size in one jump. So the page first shows nothing for a moment, says so, and only then the
// window jumps. This waits for the page, but never for long: a page that is stuck must not keep the window big.
class Turn {
  constructor({ later = setTimeout, clear = clearTimeout } = {}) { Object.assign(this, { later, clear, round: 0, now: null }); }

  get waiting() { return !!this.now; }

  /** Runs `then` when the page is ready for this round, or after `most` ms. An older round is dropped. Resolves when it
      ran or was dropped. */
  start(most, then) {
    this.drop();
    const round = ++this.round;
    const done = new Promise((resolve) => { this.now = { round, then, resolve, timer: this.later(() => this.ready(round), most) }; });
    return { round, done };
  }

  ready(round) {
    if (!this.now || round !== this.now.round) return;
    const { then, resolve, timer } = this.now;
    this.now = null;
    this.clear(timer);
    try { then(); } finally { resolve(); }
  }

  drop() {
    if (!this.now) return;
    this.clear(this.now.timer);
    this.now.resolve();
    this.now = null;
  }
}

module.exports = { Turn };
