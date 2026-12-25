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
$g = New-Object System.Windows.Forms.Button; $g.Name = 'buyNowButton'; $g.Top = 300; $g.Width = 240; $g.Height = 100
$i = New-Object System.Drawing.Bitmap(200, 80); $p = [System.Drawing.Graphics]::FromImage($i); $p.Clear([System.Drawing.Color]::White)
$p.DrawString('Buy now', (New-Object System.Drawing.Font('Arial', 26)), [System.Drawing.Brushes]::Black, 8, 14); $p.Dispose(); $g.Image = $i; $f.Controls.Add($g)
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
    // A button without a name, looked at more closely.
    const win = require('../src/hands/win.js');
    try {
      const snap = await win.snapshot(), bare = snap.elements.find((e) => e.role === 'Button' && !e.label && e.w > 200);
      assert.ok(bare, `the button without a name is missing: ${JSON.stringify(snap.elements).slice(0, 1500)}`);
      const about = await win.about(bare.n);
      assert.ok(about.code.split(' | ').includes('buyNowButton') && about.whole, JSON.stringify(about));
      assert.match(await win.drawnOn(bare), /buy\s*now/i);
    } finally { win.stop(); }
  } finally { form.kill(); }
});
