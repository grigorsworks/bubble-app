'use strict';
// Chromium's sandbox keeps a page that was taken over away from the rest of the computer. Bubble never runs without it.
// On Linux the AppImage's own start script switches it off without a word where the system blocks it, so this looks.

const OFF = ['no-sandbox', 'disable-seccomp-filter-sandbox'];
const WORDS = {
  linux: 'This Linux blocks the protection Bubble needs. On Ubuntu or Debian, install Bubble-Linux.deb instead.',
  win32: 'The protection Bubble needs was switched off. Start Bubble again without that switch.',
};
const TITLE = 'Bubble can’t start safely here.';

/** What to tell the person when the sandbox is off, or null when Bubble may start. */
function refusal({ platform = process.platform, hasSwitch, env = process.env }) {
  if (!Object.hasOwn(WORDS, platform)) return null; // the Mac is for development only
  const off = OFF.some((name) => hasSwitch(name)) || Object.hasOwn(env, 'ELECTRON_DISABLE_SANDBOX');
  return off ? { title: TITLE, detail: WORDS[platform] } : null;
}

/** Shows it in a plain system window, loads no page, and ends. */
async function refuse({ title, detail }, { app, dialog }) {
  console.error(`${title} ${detail}`);
  try {
    await app.whenReady();
    await dialog.showMessageBox({ type: 'error', title: 'Bubble', message: title, detail, buttons: ['Close'], defaultId: 0, cancelId: 0, noLink: true });
  } finally { app.exit(1); }
}

module.exports = { refusal, refuse };
