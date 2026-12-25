'use strict';
// When the big window folds away by itself: as on the Mac, when the user goes to another app.
// Not while Bubble works (it opens apps itself, and a question may be waiting), not in Settings (a key is often fetched
// from a browser), and not right after opening.
const SETTLE = 250; // some Linux window managers take the focus away for a blink
const FRESH = 1000;

class Fold {
  /** `isFocused` asks the window; `fold` closes it. */
  constructor({ isFocused, fold, now = Date.now, later = setTimeout }) {
    Object.assign(this, { isFocused, fold, now, later, open: false, busy: false, page: 'chat', away: false, shownAt: 0, round: 0 });
  }

  opened() { this.open = true; this.away = false; this.shownAt = this.now(); this.round++; }
  closed() { this.open = false; this.away = false; this.round++; }
  focused() { this.away = false; this.round++; }

  /** The window lost the keyboard. It counts when that is still so a moment later. */
  blurred() {
    if (!this.open || this.now() - this.shownAt < FRESH) return;
    const round = ++this.round;
    this.later(() => {
      if (round !== this.round || !this.open || this.isFocused()) return;
      this.away = true;
      this.check();
    }, SETTLE);
  }

  /** When the work ends and the user is elsewhere, the window goes too; the answer then shows under the logo. */
  working(busy) { this.busy = busy; if (!busy) this.check(); }

  check() { if (this.open && this.away && !this.busy && this.page !== 'settings') this.fold(); }
}

module.exports = { Fold };
