'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { refusal, refuse } = require('../src/sandbox');

const ask = (platform, switches = [], env = {}) => refusal({ platform, hasSwitch: (s) => switches.includes(s), env });

test('with the sandbox on Bubble may start', () => { for (const p of ['linux', 'win32']) assert.equal(ask(p), null); });
test('off by the AppImage, by hand or by the environment: refused, with what to do', () => {
  for (const no of [ask('linux', ['no-sandbox']), ask('linux', ['disable-seccomp-filter-sandbox']), ask('linux', [], { ELECTRON_DISABLE_SANDBOX: '1' })]) {
    assert.equal(no.title, 'Bubble can’t start safely here.');
    assert.equal(no.detail, 'This Linux blocks the protection Bubble needs. On Ubuntu or Debian, install Bubble-Linux.deb instead.');
  }
  assert.doesNotMatch(ask('win32', ['no-sandbox']).detail, /Linux/);
});
test('one window that Return closes, and then it ends, also when the window can’t be shown', async () => {
  const no = ask('linux', ['no-sandbox']), error = console.error;
  console.error = () => {};
  try {
    for (const fails of [false, true]) {
      const did = [];
      const app = { whenReady: async () => did.push('ready'), exit: (code) => did.push(`exit ${code}`) };
      const dialog = { showMessageBox: async (box) => { did.push('box'); assert.equal(box.defaultId, 0); assert.equal(box.buttons.length, 1); if (fails) throw new Error('no screen'); } };
      await refuse(no, { app, dialog }).catch(() => {});
      assert.deepEqual(did, ['ready', 'box', 'exit 1']);
    }
  } finally { console.error = error; }
});
