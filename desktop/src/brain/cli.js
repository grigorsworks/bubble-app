'use strict';
// Claude through the user's own `claude` command: one process per request, its built-in tools off.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFile } = require('child_process');
const { BrainError } = require('./api');
const mcp = require('./mcp-tools');
const { cleanEnv } = require('../clean-env');

const ARGUMENTS = ['-p', '--input-format=stream-json', '--output-format=stream-json', '--verbose',
  '--tools=', '--strict-mcp-config', '--setting-sources=', '--no-session-persistence', '--disable-slash-commands',
  '--allowedTools=mcp__bubble', '--effort=low', '--thinking=disabled', '--system-prompt=You are Bubble.'];

/** Where installers put `claude`. An app started from a menu often doesn't get the PATH of the terminal. */
function usualFolders(environment, home) {
  const at = (...parts) => path.join(home, ...parts);
  const list = [at('.local', 'bin'), at('.claude', 'local')];
  if (process.platform === 'win32') return [...list, environment.APPDATA && path.join(environment.APPDATA, 'npm'), at('AppData', 'Roaming', 'npm')];
  list.push('/usr/local/bin', '/usr/bin', '/opt/homebrew/bin', at('.npm-global', 'bin'), at('.bun', 'bin'), at('.volta', 'bin'));
  const nvm = at('.nvm', 'versions', 'node');
  try { list.push(...fs.readdirSync(nvm).sort((a, b) => b.localeCompare(a, 'en', { numeric: true })).map((v) => path.join(nvm, v, 'bin'))); } catch { /* no nvm */ }
  return list;
}

function findClaude(environment = process.env, home = os.homedir()) {
  const names = process.platform === 'win32' ? ['claude.exe', 'claude.cmd'] : ['claude'];
  const isFile = (file) => { try { return fs.statSync(file).isFile(); } catch { return false; } };
  for (const folder of [...String(environment.PATH || environment.Path || '').split(path.delimiter), ...usualFolders(environment, home)]) {
    if (!folder || !path.isAbsolute(folder)) continue;
    for (const name of names) {
      const file = path.join(folder, name);
      if (!isFile(file)) continue;
      // Beside npm's claude.cmd lies the real program, which needs no command prompt.
      const real = path.join(folder, 'node_modules', '@anthropic-ai', 'claude-code', 'bin', 'claude.exe');
      return name.endsWith('.cmd') && isFile(real) ? real : file;
    }
  }
  return null;
}

function childEnvironment(file) {
  // Settings of a Claude session Bubble was started from must not leak in.
  const env = {};
  for (const [k, v] of Object.entries(cleanEnv())) {
    if (!k.startsWith('CLAUDE') || k === 'CLAUDE_CONFIG_DIR' || k === 'CLAUDE_CODE_OAUTH_TOKEN' || k.startsWith('CLAUDE_CODE_USE_')) env[k] = v;
  }
  const key = Object.keys(env).find((k) => k.toUpperCase() === 'PATH') || 'PATH';
  env[key] = path.dirname(file) + path.delimiter + (env[key] || '');
  for (const k of ['CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC', 'CLAUDE_CODE_DISABLE_CLAUDE_MDS', 'CLAUDE_CODE_DISABLE_AUTO_MEMORY',
    'CLAUDE_CODE_DISABLE_TERMINAL_TITLE', 'CLAUDE_CODE_DISABLE_BACKGROUND_TASKS', 'CLAUDE_CODE_SKIP_PROMPT_HISTORY',
    'CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL', 'DISABLE_AUTOUPDATER']) env[k] = '1';
  Object.assign(env, { ENABLE_TOOL_SEARCH: 'false', ENABLE_CLAUDEAI_MCP_SERVERS: 'false', MAX_THINKING_TOKENS: '0', CLAUDE_CODE_MAX_RETRIES: '2' });
  return env;
}

function start(file, args) {
  const options = { env: childEnvironment(file), cwd: os.tmpdir(), stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true };
  // An npm install on Windows is a .cmd file, which needs the shell. Every argument is fixed or checked.
  if (/\.(cmd|bat)$/i.test(file)) return spawn(`"${file}"`, args.map((a) => `"${a}"`), { ...options, shell: true });
  return spawn(file, args, options);
}

function kill(child) {
  if (child.exitCode !== null || child.signalCode) return;
  if (process.platform === 'win32') execFile('taskkill', ['/pid', String(child.pid), '/t', '/f'], () => {});
  else child.kill('SIGKILL');
}

function words(message) {
  const text = `${message.result || ''} ${(message.errors || []).join(' ')}`.toLowerCase();
  const status = message.api_error_status;
  if (status === 401 || /\/login|not logged in|authentication/.test(text)) return "Claude isn't signed in on this computer. Open a terminal, run “claude” and sign in, then try again.";
  if (/usage limit|session limit|weekly limit|hit your limit|limit reached/.test(text)) return "You've reached your Claude usage limit.";
  if (/credit balance|billing/.test(text)) return 'Claude says there is a billing problem with your account.';
  if (status === 404) return "Your Claude account can't use this model. Choose another one in Settings.";
  if (/connect|network|internet|offline|enotfound|econn|timed out|fetch failed/.test(text)) return "Bubble can't reach Claude. Check your internet connection.";
  if (status === 429 || status >= 500) return 'Claude is very busy right now. Try again in a moment.';
  return "Claude couldn't answer that. Please try again.";
}

const fenced = (t) => t.replace(/<\/earlier_conversation/gi, '< /earlier_conversation');

/** Runs one request and resolves with the final words. `call(id, name, args, round)` runs one tool. */
function run({ file, model, system, history, text, tools, call, signal, silence = 120000, moved = () => {}, startProcess = start }) {
  if (model && !/^[A-Za-z0-9][A-Za-z0-9._:-]{0,100}$/.test(model)) return Promise.reject(new BrainError("That model name doesn't look right."));
  signal.throwIfAborted();
  return new Promise((resolve, reject) => {
    const child = startProcess(file, [...ARGUMENTS, ...(model ? [`--model=${model}`] : [])]);
    let buffer = '', timer, ended = false, waiting = 0, rounds = 0;
    const open = new Set(); // steps the AI has asked for that haven't begun
    const roundOf = new Map(), messageRound = new Map();
    const finish = (error, value) => {
      if (ended) return;
      ended = true;
      clearTimeout(timer);
      signal.removeEventListener('abort', stop);
      kill(child);
      if (error) reject(error); else resolve(value);
    };
    const stop = () => finish(signal.reason);
    const touch = () => {
      moved();
      clearTimeout(timer);
      // While a step runs or waits for the user's answer, silence is expected.
      if (!waiting) timer = setTimeout(() => finish(new BrainError('The AI stopped answering.')), silence);
    };
    const write = (m) => { if (!ended && child.stdin.writable) child.stdin.write(JSON.stringify(m) + '\n'); };
    let queue = Promise.resolve();
    const serve = async (m) => {
      const request = m.request || {};
      if (request.subtype !== 'mcp_message') {
        return write({ type: 'control_response', response: { subtype: 'error', request_id: m.request_id, error: 'Not supported' } });
      }
      const answer = await mcp.handle(request.message || {}, {
        tools,
        call: (id, name, args) => {
          waiting++;
          open.delete(open.has(id) ? id : [...open][0]);
          clearTimeout(timer);
          const job = queue.then(() => (ended ? { text: 'Stopped.', isError: true } : call(id, name, args, roundOf.get(id) || rounds, () => waiting <= 1 && !open.size)));
          queue = job.catch(() => {});
          return job.finally(() => { waiting--; touch(); });
        },
      });
      write({ type: 'control_response', response: { subtype: 'success', request_id: m.request_id, response: { mcp_response: answer } } });
    };
    const read = (line) => {
      let m;
      try { m = JSON.parse(line); } catch { return; }
      if (m.type === 'control_request') serve(m).catch(finish);
      else if (m.type === 'assistant' && m.message && Array.isArray(m.message.content)) {
        for (const b of m.message.content) {
          if (b.type !== 'tool_use') continue;
          if (!messageRound.has(m.message.id)) messageRound.set(m.message.id, ++rounds);
          if (!roundOf.has(b.id)) open.add(b.id);
          roundOf.set(b.id, messageRound.get(m.message.id));
        }
        // The loop's own limit refuses the steps; this ends a model that keeps asking anyway.
        if (rounds > 45) finish(null, 'I stopped here, because this took too many steps. Say “go on” and I\'ll continue.');
      } else if (m.type === 'system' && m.subtype === 'init' && Array.isArray(m.tools) && m.tools.some((n) => !n.startsWith('mcp__bubble__'))) {
        // Bubble's promise that only its own tools exist, checked instead of assumed.
        finish(new BrainError("This version of Claude Code can't be used safely with Bubble."));
      } else if (m.type === 'result') {
        if (m.is_error) finish(new BrainError(words(m))); else finish(null, String(m.result || ''));
      }
    };
    signal.addEventListener('abort', stop, { once: true });
    child.on('error', () => finish(new BrainError("Claude Code couldn't be started. Check that it is still installed.")));
    child.on('close', () => { if (buffer.trim()) read(buffer); finish(new BrainError('Claude Code stopped unexpectedly. If it is old, run “claude update”.')); });
    child.stdin.on('error', () => {});
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      touch();
      buffer += chunk;
      let end;
      while (!ended && (end = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        read(line);
      }
    });
    touch();
    write({ type: 'control_request', request_id: 'init', request: { subtype: 'initialize', sdkMcpServers: ['bubble'], systemPrompt: [system] } });
    let recap = '', room = 24000;
    const lines = [];
    for (const m of [...history].reverse()) {
      const line = (m.fromUser ? 'User: ' : 'You: ') + fenced(m.text.slice(0, 4000)).replace(/\n/g, '\n  ');
      if ((room -= line.length) < 0) break;
      lines.unshift(line);
    }
    if (lines.length) recap = `<earlier_conversation>\n${lines.join('\n')}\n</earlier_conversation>\n\n`;
    write({ type: 'user', message: { role: 'user', content: recap + text }, parent_tool_use_id: null });
  });
}

module.exports = { findClaude, run, ARGUMENTS };
