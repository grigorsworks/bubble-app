'use strict';
// The app the person uses keeps the front. Bubble only takes the keyboard when they open its big window, and this is
// how it gives it back. Electron's own blur() doesn't do that: on Windows it hands the front to whatever window lies
// below, also when Bubble didn't have it, and on Linux the keyboard stays with Bubble. A window that is hidden for a
// moment makes the system itself go back to the app that was in use before.

/** Shrinks `win` with `place`, without the keyboard. `still`: it has not been opened again meanwhile. */
function shrink(win, { platform = process.platform, place, still = () => true, visible = true, later = setTimeout }) {
  if (!visible) return place();
  if (platform === 'win32') {
    win.hide();
    win.setFocusable(false); // while hidden this moves no focus
    place();
    win.showInactive();
  } else if (platform === 'linux') {
    if (!win.isFocused()) return place();
    win.hide();
    // The window manager needs a moment to see it go. It may put a new window where it likes, so the place is set again.
    later(() => { if (win.isDestroyed() || !still()) return; place(); win.showInactive(); place(); }, 60);
  } else {
    win.blur();
    win.setFocusable(false);
    place();
  }
}

module.exports = { shrink };
