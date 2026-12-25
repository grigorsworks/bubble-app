'use strict';
// What a Linux session with Wayland allows, and that Bubble names no sign-in choice that isn't there.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs'), os = require('os'), path = require('path');
const linux = require('../src/hands/linux');
const { Assistant } = require('../src/assistant');

const folder = () => fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-wayland-'));
const program = (dir, name, text = '') => fs.writeFileSync(path.join(dir, name), `#!/bin/sh\n${text}\n`, { mode: 0o755 });
/** Asks with only these programs and sign-in choices on the computer. */
async function ask({ desktop = 'ubuntu:GNOME', wayland = true, programs = {}, sessions = {}, socket = false }) {
  const old = { ...process.env }, bin = folder(), choices = folder(), run = folder();
  for (const [name, text] of Object.entries(programs)) program(bin, name, text);
  for (const [name, text] of Object.entries(sessions)) fs.writeFileSync(path.join(choices, name), `[Desktop Entry]\n${text}\n`);
  if (socket) fs.writeFileSync(path.join(run, '.ydotool_socket'), '');
  for (const k of ['WAYLAND_DISPLAY', 'XDG_SESSION_TYPE', 'YDOTOOL_SOCKET']) delete process.env[k];
  Object.assign(process.env, { PATH: bin, XDG_CURRENT_DESKTOP: desktop, XDG_RUNTIME_DIR: run, XDG_SESSION_TYPE: wayland ? 'wayland' : 'x11' });
  try { return await linux.limits([choices]); } finally { process.env = old; }
}
const skip = process.platform === 'win32' || fs.existsSync('/tmp/.ydotool_socket');
const all = ['click', 'scroll', 'type_text', 'press_keys'];

test('with Xorg nothing is held back', { skip }, async () => assert.deepEqual(await ask({ wayland: false }), { off: [], note: '' }));
test('Ubuntu 24.04: names the choice as the sign-in screen does', { skip }, async () => {
  const got = await ask({ sessions: { 'ubuntu.desktop': 'Name=Ubuntu', 'ubuntu-xorg.desktop': 'Name=Ubuntu on Xorg\nName[de]=Ubuntu unter Xorg' } });
  assert.deepEqual(got.off, all);
  assert.equal(got.note, 'Bubble can read windows, answer, and open apps and websites here. It can’t click, type or scroll in this kind of session. To let it: sign out, choose your name, click the gear on the sign-in screen, choose “Ubuntu on Xorg”, and sign in.');
});
test('no such choice, a hidden one, one whose program is gone, or another desktop: none is named', { skip }, async () => {
  for (const sessions of [{}, { 'a.desktop': 'Name=Ubuntu on Xorg\nHidden=true' }, { 'a.desktop': 'Name=GNOME on Xorg\nTryExec=not-there' }, { 'xfce.desktop': 'Name=Xfce Session' }]) {
    const got = await ask({ sessions });
    assert.equal(got.note, 'Bubble can read windows, answer, and open apps and websites here. It can’t click, type or scroll on this Linux yet.');
  }
});
test('wtype counts only where the desktop takes it', { skip }, async () => {
  assert.deepEqual((await ask({ programs: { wtype: '' } })).off, all);
  assert.deepEqual((await ask({ desktop: 'KDE', programs: { wtype: '' } })).off, all);
  const sway = await ask({ desktop: 'sway', programs: { wtype: '' } });
  assert.deepEqual(sway.off, ['click', 'scroll']);
  assert.match(sway.note, /and type\. It can’t click or scroll/);
});
test('ydotool counts only when new enough and running', { skip }, async () => {
  assert.deepEqual((await ask({ programs: { ydotool: 'echo click key type' } })).off, all);
  assert.deepEqual((await ask({ programs: { ydotool: 'echo click key type recorder' }, socket: true })).off, all);
  assert.deepEqual((await ask({ programs: { ydotool: 'echo click key type' }, socket: true })).off, []);
});
test('the AI never gets the tools that can’t work, so nothing is asked for them', () => {
  const tool = (name) => ({ name, description: name, parameters: { type: 'object', properties: {} } });
  const hands = { tools: [...all, 'read_screen', 'open_url'].map(tool) };
  const assistant = new Assistant({ hands, store: {}, settings: {} });
  assert.equal(assistant._tools().length, 6);
  hands.limited = { off: all, note: 'x' };
  assert.deepEqual(assistant._tools().map((t) => t.name), ['read_screen', 'open_url']);
});
