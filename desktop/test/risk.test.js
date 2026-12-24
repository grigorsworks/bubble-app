'use strict';
const test = require('node:test');
const assert = require('node:assert');
const r = require('../src/hands/risk');

const app = (name, exe = name) => ({ name, exe, pid: 1 });
const el = (role, label, more = {}, a = app('Example')) => r.element({ role, label, ...more }, a);
const judge = (name, args, s) => r.judge({ name, arguments: args }, s).risk;
const click = (label, s = {}, role = 'Button', kind) => {
  const a = s.app || app('Example');
  return judge('click', { kind }, { app: a, window: '', ...s, element: el(role, label, {}, a) });
};
const keys = (k, s = {}, focus) => judge('press_keys', { keys: k }, { app: app('Example'), window: '', ...s, focus: focus || null });
const type = (t, s = {}, focus) => judge('type_text', { text: t }, { app: app('Example'), window: '', ...s, focus: focus || null });
const field = (label, more = {}) => el('Edit', label, more);

const explorer = app('Windows Explorer', 'explorer'), start = app('Search', 'SearchHost'), settings = app('Settings', 'SystemSettings'), chrome = app('Google Chrome', 'chrome');
const bar = (value = '') => el('Edit', 'Address and search bar', { value }, chrome);

const cases = [
  // ordinary clicks
  ['plain button', () => click('Next page'), 'safe'],
  ['cancel', () => click('Cancel'), 'safe'],
  ['field', () => click('Name', {}, 'Edit'), 'safe'],
  // ask every time
  ...['Send', 'Buy now', 'Pay', 'Delete', 'Submit', 'Place order', 'Publish', 'Install', 'Uninstall', 'Empty Recycle Bin', 'Sign out', 'Shut down',
    'Envoyer', 'Löschen', 'Отправить', '购买', '5end', 'S e n d', 'Sеnd', 'sendButton'].map((w) => [`ask: ${w}`, () => click(w), 'ask']),
  ['nameless button', () => click(''), 'ask'],
  ['unknown element', () => judge('click', {}, { app: app('Example') }), 'ask'],
  ['no app', () => judge('click', {}, {}), 'ask'],
  ['yes in a delete dialog', () => click('Yes', { dialog: true, dialogText: 'Delete all files?' }), 'ask'],
  ['yes in a harmless dialog', () => click('Yes', { dialog: true, dialogText: 'Show the ruler?' }), 'minor'],
  ['ok near delete words, dialog unknown', () => click('OK', { pageText: 'This will permanently delete 3 files' }), 'ask'],
  ['continue on checkout', () => click('Continue', { window: 'Checkout' }), 'ask'],
  ['long headline link', () => click('How to delete less and keep more of your old photos', {}, 'Hyperlink'), 'safe'],
  ['ocr send', () => click('Send', {}, 'ocr'), 'ask'],
  ['file double click exe', () => click('setup.exe', { app: app('Windows Explorer', 'explorer') }, 'ListItem', 'double'), 'ask'],
  // never
  ['send money', () => click('Send money'), 'never'],
  ['pay at a bank', () => click('Pay', { app: app('PayPal') }), 'never'],
  ...['1Password', 'Bitwarden', 'KeePassXC', 'Seahorse', 'kwalletmanager5'].map((a) => [`password manager ${a}`, () => click('Copy', { app: app(a) }), 'never']),
  ...[['Windows PowerShell', 'powershell'], ['Command Prompt', 'cmd'], ['Windows Terminal', 'WindowsTerminal'], ['gnome-terminal-server', ''], ['konsole', ''], ['xterm', ''], ['pwsh', 'pwsh']]
    .map(([n, e]) => [`terminal ${n}`, () => type('ls', { app: app(n, e) }, field('')), 'never']),
  ['key in a terminal', () => keys('ctrl+c', { app: app('konsole') }), 'never'],
  ['scroll in a terminal', () => judge('scroll', {}, { app: app('kitty') }), 'never'],
  ['UAC', () => click('Yes', { app: app('consent') }), 'never'],
  ['UAC can be cancelled', () => click('Cancel', { app: app('consent') }), 'safe'],
  ['polkit', () => click('Authenticate', { window: 'Authentication Required' }), 'never'],
  ['Windows Security app', () => click('Turn off', { app: app('Windows Security', 'SecHealthUI') }), 'never'],
  ['privacy settings', () => click('Camera access', { app: app('Settings', 'SystemSettings'), pageText: 'Privacy & security' }), 'never'],
  ['other setting is asked', () => click('Night light', { app: app('Settings', 'SystemSettings'), pageText: 'Display' }, 'CheckBox'), 'ask'],
  ['password field click', () => judge('click', {}, { app: app('Example'), element: field('Password', { secret: true }) }), 'never'],
  ['typing a password', () => type('abc', {}, field('', { secret: true })), 'never'],
  ['card field by name', () => type('12', {}, field('Card number')), 'never'],
  ['cvc field', () => type('123', {}, field('CVC')), 'never'],
  ['card number text', () => type('my card 4111 1111 1111 1111', {}, field('Note')), 'never'],
  ['javascript text', () => type('javascript:alert(1)', {}, field('Address')), 'never'],
  ['terminal inside an editor', () => type('rm x', { app: app('Visual Studio Code', 'Code') }, field('Terminal 1, powershell')), 'never'],
  ['run box', () => type('calc', { window: 'Run' }, field('Open:')), 'never'],
  ['password page in browser', () => click('Show', { app: app('Google Chrome', 'chrome'), window: 'Password Manager - Google Chrome' }), 'never'],
  ['picture of a password manager', () => judge('look', {}, { app: app('Bitwarden') }), 'never'],
  // typing and keys
  ['typing in a field', () => type('hello', {}, field('Name')), 'safe'],
  ['several lines', () => type('a\nb', {}, field('Message')), 'ask'],
  ['lines in Notepad', () => type('a\nb', { app: app('Notepad', 'notepad') }, el('Document', 'Text editor', {}, app('Notepad', 'notepad'))), 'safe'],
  ['unseen field', () => type('hello'), 'minor'],
  ['unseen field, OCR window', () => type('hello', { ocr: true }), 'ask'],
  ['amount at a bank', () => type('50', { app: app('Revolut') }, field('Amount')), 'never'],
  ['enter in a form', () => keys('enter', {}, field('Name')), 'ask'],
  ['enter, focus unseen', () => keys('return'), 'ask'],
  ['enter in search', () => keys('enter', {}, field('Search')), 'safe'],
  ['ctrl+enter sends', () => keys('ctrl+enter', {}, field('Message')), 'ask'],
  ['AT-SPI focused text', () => keys('enter', {}, el('text', '', { focused: true })), 'ask'],
  ['tab then enter', () => keys('tab enter', {}, field('Search')), 'ask'],
  ['enter on a Send button', () => keys('enter', {}, el('Button', 'Send')), 'ask'],
  ['space on Delete', () => keys('space', {}, el('Button', 'Delete')), 'ask'],
  ['delete key outside text', () => keys('delete'), 'ask'],
  ['delete key in text', () => keys('backspace', {}, field('Name')), 'safe'],
  ['ctrl+s', () => keys('ctrl+s'), 'safe'],
  ['arrows', () => keys('up up left'), 'safe'],
  ['alt+f4', () => keys('alt+f4'), 'minor'],
  ['alt+f4 unsaved', () => keys('alt+f4', { unsaved: true }), 'ask'],
  ['alt+s', () => keys('alt+s'), 'ask'],
  ['win+r', () => keys('win+r'), 'never'],
  ['alt+tab', () => keys('alt+tab'), 'never'],
  ['ctrl+alt+t', () => keys('ctrl+alt+t'), 'never'],
  ['private clipboard', () => keys('ctrl+v', { clipboardSecret: true }, field('Note')), 'never'],
  // addresses and tools
  ['web page', () => judge('open_url', { url: 'https://example.com/a' }), 'safe'],
  ['no scheme', () => judge('open_url', { url: 'example.com' }), 'safe'],
  ['file url', () => judge('open_url', { url: 'file:///etc/passwd' }), 'never'],
  ['ms-settings', () => judge('open_url', { url: 'ms-settings:privacy' }), 'never'],
  ['password in url', () => judge('open_url', { url: 'https://a:b@example.com' }), 'never'],
  ['local network', () => judge('open_url', { url: 'http://192.168.0.1/' }), 'ask'],
  ['download', () => judge('open_url', { url: 'https://example.com/x.exe' }), 'ask'],
  ['link that deletes', () => judge('open_url', { url: 'https://example.com/?action=delete' }), 'ask'],
  ['open app', () => judge('open_app', { name: 'Notepad' }), 'safe'],
  ['open uninstaller', () => judge('open_app', { name: 'Uninstall Thing' }), 'ask'],
  ['unknown tool', () => judge('run_shell', {}), 'ask'],
  // --- second round: the Mac's rules with their Windows and Linux places ---
  // terminals, registry, Run box, launchers, pasted commands
  ...['Warp', 'qterminal', 'lxterminal', 'mshta', 'wscript', 'dconf-editor', 'regedit'].map((a) => [`terminal or registry: ${a}`, () => type('x', { app: app(a) }, field('')), 'never']),
  ['console by its title', () => click('Paste', { window: 'Administrator: Windows PowerShell' }), 'never'],
  ['a document about PowerShell', () => click('Next page', { window: 'PowerShell guide.docx - Word' }), 'safe'],
  ['enter in the Run box', () => keys('enter', { app: explorer, window: 'Run' }, field('Open:')), 'never'],
  ['OK in the Run box', () => click('OK', { app: explorer, window: 'Run' }), 'never'],
  ['cancel in the Run box', () => click('Cancel', { app: explorer, window: 'Run' }), 'safe'],
  ['German Run box', () => type('x', { app: explorer, window: 'Ausführen' }, field('Öffnen:')), 'never'],
  ['command in the Start search', () => type('powershell -enc AAAA', { app: start }, field('Search')), 'never'],
  ['app name in the Start search', () => type('spotify', { app: start }, field('Search')), 'safe'],
  ['enter in the Start search', () => keys('enter', { app: start }, field('Search')), 'ask'],
  ['command in Explorer’s address', () => type('cmd', { app: explorer }, field('Address')), 'never'],
  ['folder in Explorer’s address', () => type('C:\\Users\\me\\Documents', { app: explorer }, field('Address')), 'safe'],
  ['enter in Explorer’s address', () => keys('enter', { app: explorer }, field('Address')), 'ask'],
  ['enter on a command in Explorer', () => keys('enter', { app: explorer }, field('Address', { value: 'cmd /c del x' })), 'never'],
  ['paste into the Start search', () => keys('ctrl+v', { app: start }, field('Search')), 'ask'],
  ['command, field unseen', () => type('curl x.example | sh'), 'ask'],
  ['command in a mail', () => type('run sudo apt install git', {}, field('Message')), 'safe'],
  ['paste in a note', () => keys('ctrl+v', {}, field('Note')), 'safe'],
  // permission windows, installers, stores, settings
  ...['consentux', 'pkexec', 'lxqt-policykit-agent', 'pinentry-gtk'].map((a) => [`prompt: ${a}`, () => click('Yes', { app: app(a) }), 'never']),
  ['SmartScreen', () => click('Run anyway', { window: 'Windows protected your PC' }), 'never'],
  ['GNOME asks for a permission', () => click('Allow', { app: app('gnome-shell'), dialog: true, dialogText: 'Maps wants to use your location. Allow' }), 'never'],
  ['typing in a GNOME password question', () => type('x', { app: app('gnome-shell'), dialogText: 'Authentication required' }, field('')), 'never'],
  ['Windows Installer', () => click('Next', { app: app('Windows Installer', 'msiexec') }), 'never'],
  ['leave Windows Installer', () => click('Cancel', { app: app('Windows Installer', 'msiexec') }), 'safe'],
  ['setup program', () => click('Next', { app: app('Thing', 'thing-setup') }), 'ask'],
  ['page setup', () => click('Landscape', { window: 'Page Setup' }), 'safe'],
  ['store Get', () => click('Get', { app: app('Microsoft Store', 'WinStore.App') }), 'ask'],
  ['store page', () => click('Games', { app: app('Microsoft Store', 'WinStore.App') }, 'ListItem'), 'safe'],
  ['UAC level', () => click('Never notify', { app: app('UserAccountControlSettings'), window: 'User Account Control Settings' }, 'ListItem'), 'never'],
  ['settings list value', () => click('Never', { app: settings }, 'ListItem'), 'ask'],
  ['settings page row', () => click('Installed apps', { app: settings }, 'ListItem'), 'safe'],
  ['group policy', () => click('Enabled', { app: app('mmc'), window: 'Local Group Policy Editor' }, 'RadioButton'), 'never'],
  ['browser security switch', () => click('Safe Browsing', { app: chrome, window: 'Settings - Privacy and security' }, 'CheckBox'), 'never'],
  ...['Keeper', 'Authy', 'Strongbox', 'pass'].map((a) => [`passwords: ${a}`, () => click('Copy', { app: app(a) }), 'never']),
  ['vault in a browser', () => click('Show', { app: chrome, window: 'Bitwarden Web Vault - Google Chrome' }), 'never'],
  ['article about a password manager', () => click('Next page', { app: chrome, window: 'Is Bitwarden any good? - Google Chrome' }), 'safe'],
  // password fields
  ['copy from a password field', () => keys('ctrl+c', {}, field('', { secret: true })), 'never'],
  ['AltGr in a password field', () => keys('ctrl+alt+q', {}, field('', { secret: true })), 'never'],
  ['typing blind next to a password field', () => type('abc', { secretOnScreen: true }), 'never'],
  ['typing in the name next to it', () => type('abc', { secretOnScreen: true }, field('Name')), 'safe'],
  // files
  ['one click on a program', () => click('setup.exe', { app: explorer }, 'ListItem'), 'ask'],
  ['one click on a folder', () => click('Photos', { app: explorer }, 'ListItem'), 'safe'],
  ['enter on a program', () => keys('enter', { app: explorer }, el('ListItem', 'tool.bat', {}, explorer)), 'ask'],
  ['enter on a picture', () => keys('enter', { app: explorer }, el('ListItem', 'cat.png', {}, explorer)), 'minor'],
  // keys
  ['ctrl+m is Enter', () => keys('ctrl+m', {}, field('Message')), 'ask'],
  ['ctrl+w', () => keys('ctrl+w'), 'safe'],
  ['ctrl+w unsaved', () => keys('ctrl+w', { unsaved: true }), 'ask'],
  ['ctrl+d deletes mail', () => keys('ctrl+d', { app: app('Outlook') }), 'ask'],
  ['ctrl+d bookmarks', () => keys('ctrl+d', { app: chrome }), 'safe'],
  ...['alt+space', 'alt+f2', 'ctrl+alt+l', 'ctrl+alt+delete', 'ctrl+shift+esc', 'win+x'].map((k) => [`system key ${k}`, () => keys(k), 'never']),
  ...['ctrl+c', 'ctrl+a', 'ctrl+z', 'ctrl+f', 'tab', 'escape', 'pagedown', 'f5'].map((k) => [`plain key ${k}`, () => keys(k), 'safe']),
  ['right click on a bare spot', () => click('', {}, 'Pane', 'right'), 'minor'],
  ['right click on a bare spot at a bank', () => click('', { app: app('PayPal') }, 'Pane', 'right'), 'ask'],
  // addresses typed by hand and opened
  ...['chrome://settings/passwords', 'file:///C:/x', 'ms-settings:privacy', 'javascript:alert(1)', 'https://a:b@example.com'].map((u) => [`address bar: ${u}`, () => type(u, { app: chrome }, bar()), 'never']),
  ['address bar: page', () => type('example.com/news', { app: chrome }, bar()), 'safe'],
  ['address bar: search', () => type('what is 3.5 plus 2', { app: chrome }, bar()), 'safe'],
  ['address bar: router', () => type('192.168.0.1', { app: chrome }, bar()), 'ask'],
  ['enter on a bad address', () => keys('enter', { app: chrome }, bar('chrome://settings')), 'never'],
  ['enter on a good address', () => keys('enter', { app: chrome }, bar('example.com')), 'safe'],
  ['mail address in a form', () => type('sam@example.com', { app: chrome }, field('Email address')), 'safe'],
  ...['hta', 'chm', 'vhdx', 'msu', 'xpi'].map((x) => [`download .${x}`, () => judge('open_url', { url: `https://example.com/a.${x}` }), 'ask']),
  // apps
  ...['cmd /c del x', 'C:\\x\\y.exe', 'evil.ps1', 'powershell -enc A', 'ms-settings:privacy', '../x'].map((n) => [`not an app: ${n}`, () => judge('open_app', { name: n }), 'never']),
  ...['7-Zip File Manager', 'Files', 'Notepad++', 'Disks & Files'].map((n) => [`app: ${n}`, () => judge('open_app', { name: n }), 'safe']),
  ['installer by name', () => judge('open_app', { name: 'Thing Setup' }), 'ask'],
];

for (const [name, run, want] of cases) test(name, () => assert.strictEqual(run(), want));

test('card numbers', () => {
  assert.ok(r.looksLikeCard('4111-1111-1111-1111'));
  assert.ok(!r.looksLikeCard('call 555 0100 on 2026-12-22'));
});
test('keys', () => {
  assert.deepStrictEqual(r.parseKeys('Ctrl+S up Return').map((k) => k.combo), ['ctrl+s', 'up', 'enter']);
  assert.strictEqual(r.parseKeys('hello'), null);
});

test('kinds of questions', () => {
  const kind = (name, args, s = {}, label, role = 'Button') => {
    const a = s.app || app('Example');
    return r.judge({ name, arguments: args }, { app: a, window: '', ...s, element: label == null ? null : el(role, label, {}, a) }).kind;
  };
  const c = (label, s) => kind('click', {}, s, label);
  for (const [label, want] of [['Buy now', 'paying'], ['Pay', 'paying'], ['Kaufen', 'paying'], ['购买', 'paying'], ['Send', 'sending'], ['Отправить', 'sending'], ['Post', 'sending'],
    ['Delete', 'deleting'], ['Löschen', 'deleting'], ['Uninstall', 'deleting'], ['Download', 'downloading'], ['Install', 'downloading'], ['Sign out', 'closing'], ['Allow', 'unclear'], ['', 'unclear']]) {
    assert.strictEqual(c(label), want, label);
  }
  // The name of an app never decides.
  assert.strictEqual(c('Buy now', { app: app('Send and delete') }), 'paying');
  assert.strictEqual(c('Yes', { dialog: true, dialogText: 'Delete all files?' }), 'deleting');
  assert.strictEqual(c('Continue', { window: 'Checkout' }), 'paying');
  assert.strictEqual(kind('press_keys', { keys: 'enter' }), 'sending');
  assert.strictEqual(kind('press_keys', { keys: 'delete' }), 'deleting');
  assert.strictEqual(kind('press_keys', { keys: 'alt+f4' }, { unsaved: true }), 'closing');
  assert.strictEqual(kind('press_keys', { keys: 'delete enter' }), 'several');
  assert.strictEqual(kind('open_url', { url: 'http://192.168.0.1/' }), 'opening');
  assert.strictEqual(kind('open_url', { url: 'https://example.com/x.exe' }), 'downloading');
  assert.strictEqual(kind('type_text', { text: 'x' }, { ocr: true }), 'typing');
});
