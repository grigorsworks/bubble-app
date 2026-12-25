'use strict';
// The Windows helper itself, on Windows only: real text boxes in a small window. It needs a screen, as on GitHub's computers.
const test = require('node:test');
const assert = require('node:assert');
const { spawn, spawnSync } = require('node:child_process');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');

test('text areas are read when a person can type in them, passwords never', { skip: process.platform !== 'win32', timeout: 120000 }, async () => {
  const shell = path.join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'bubble-uia-')), 'form.ps1');
  fs.writeFileSync(file, `Add-Type -AssemblyName System.Windows.Forms
$f = New-Object System.Windows.Forms.Form; $f.Text = 'Bubble boxes'; $f.Width = 500; $f.Height = 600; $f.TopMost = $true
function Box($c, $name, $text, $y) { $c.AccessibleName = $name; $c.Text = $text; $c.Top = $y; $c.Width = 400; $f.Controls.Add($c) }
$a = New-Object System.Windows.Forms.TextBox; $a.Multiline = $true; $a.Height = 90; Box $a 'Many lines' 'plain 4711' 10
$b = New-Object System.Windows.Forms.RichTextBox; $b.Height = 90; Box $b 'Rich' 'rich 4712' 110
$c = New-Object System.Windows.Forms.TextBox; Box $c 'One line' 'single 4713' 210
$d = New-Object System.Windows.Forms.TextBox; $d.UseSystemPasswordChar = $true; Box $d 'Password' 'made-up 4714' 250
$f.Add_Shown({ $f.Activate() })
[void]$f.ShowDialog()`);
  const form = spawn(shell, ['-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', file], { stdio: 'ignore' }); // windowsHide would hide the form too
  try {
    const helper = path.join(__dirname, '..', 'helpers', 'uia.ps1');
    let read = null, last = '';
    for (let i = 0; i < 6 && !read; i++) {
      await new Promise((r) => setTimeout(r, 3000));
      last = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', helper], { input: '{"id":1,"cmd":"snapshot"}\n', encoding: 'utf8', timeout: 60000, windowsHide: true }).stdout;
      const answer = last.split('\n').filter((l) => l.includes('"id":1')).map((l) => JSON.parse(l))[0];
      if (answer?.ok && answer.result.window === 'Bubble boxes') read = answer.result.elements;
    }
    assert.ok(read, `the test window was not the one read: ${last.slice(0, 300)}`);
    const all = JSON.stringify(read);
    for (const text of ['plain 4711', 'rich 4712', 'single 4713']) assert.ok(read.some((e) => e.value.includes(text) && e.editable === true), `${text} is missing: ${all.slice(0, 2000)}`);
    assert.ok(read.some((e) => e.secret), 'the password field was not seen as one');
    assert.ok(!all.includes('4714'), 'the password was read');
  } finally { form.kill(); }
});
