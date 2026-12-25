'use strict';
// Streaming tool calling: Anthropic Messages API and OpenAI-compatible chat completions.
// Error words are made here from the status alone: a server's own text is never shown or logged.

const PROVIDERS = {
  anthropic: { name: 'Claude', base: 'https://api.anthropic.com/v1' },
  openai: { name: 'OpenAI', base: 'https://api.openai.com/v1' },
  openrouter: { name: 'OpenRouter', base: 'https://openrouter.ai/api/v1' },
  groq: { name: 'Groq', base: 'https://api.groq.com/openai/v1' },
  mistral: { name: 'Mistral', base: 'https://api.mistral.ai/v1' },
  xai: { name: 'xAI', base: 'https://api.x.ai/v1' },
  deepseek: { name: 'DeepSeek', base: 'https://api.deepseek.com/v1' },
  custom: { name: 'Your server', base: '' },
};

// Tried in turn when no model is chosen; the newest one that fits wins.
const WISHES = {
  anthropic: [/^claude-sonnet-5-5(-\d{8})?$/, /sonnet/],
  openai: [/^gpt-[\d.]+-mini$/, /^gpt-[\d.]+$/, /^gpt-/],
  openrouter: [/^anthropic\/claude-sonnet-5[.-]5$/, /^google\/gemini-[\d.]+-flash$/, /^openai\/gpt-[\d.]+-mini$/, /^openrouter\/auto$/],
  groq: [/gpt-oss-120b/, /llama.*versatile/, /llama/],
  mistral: [/^mistral-medium-latest$/, /^mistral-medium/, /latest$/],
  xai: [/^grok-[\d.-]*(mini|fast)/, /^grok-[\d.]+$/, /^grok/],
  deepseek: [/flash/, /^deepseek-chat$/],
  custom: [/./],
};

class BrainError extends Error {
  constructor(message, kind = 'other', detail = '', wait = 0) { super(message); Object.assign(this, { name: 'BrainError', kind, detail, wait }); }
}

const LOCAL = ['localhost', '127.0.0.1', '[::1]'];

/** https, or http on this computer only. null when it isn't a good address. */
function cleanAddress(text) {
  const t = String(text || '').trim().replace(/\/+$/, '').replace(/\/chat\/completions$/, '');
  let url;
  try { url = new URL(t); } catch { return null; }
  if (!url.hostname || url.username || url.password || url.search || url.hash) return null;
  return url.protocol === 'https:' || (url.protocol === 'http:' && LOCAL.includes(url.hostname)) ? t : null;
}

function connection(provider, baseUrl) {
  const p = PROVIDERS[provider];
  if (!p) throw new BrainError('Pick an AI in Settings.');
  const base = provider === 'custom' ? cleanAddress(baseUrl) : p.base;
  if (!base) throw new BrainError("That address doesn't look right. It should start with https://, or http://localhost for this computer.");
  return { provider, base, name: p.name, origin: new URL(base).origin };
}

function headers(conn, key) {
  // A key only ever travels encrypted.
  if (key && !conn.base.startsWith('https://')) throw new BrainError('A key is only sent to an https:// address. Remove the key, or use https.');
  if (!key && conn.provider !== 'custom') throw new BrainError(`Add your ${conn.name} API key in Settings.`, 'key');
  if (conn.provider === 'anthropic') return { 'x-api-key': key, 'anthropic-version': '2026-10-21' };
  return key ? { authorization: 'Bearer ' + key } : {};
}

/** Seconds or a date, as milliseconds. */
function retryAfter(res) {
  const t = res.headers.get('retry-after');
  if (!t) return 0;
  const ms = /^\s*[\d.]+\s*$/.test(t) ? Number(t) * 1000 : Date.parse(t) - Date.now();
  return ms > 0 ? ms : 0;
}

/** `detail` is the server's own text, only looked at here, and `wait` how long it asks us to stay away. */
function failure(status, conn, detail = '', wait = 0) {
  const n = conn.name;
  if (status === 401 || status === 403) return new BrainError(`${n} didn't accept the API key. Check it in Settings.`, 'key');
  if (status === 402 || (status !== 404 && /insufficient_quota|credit balance is too low/.test(detail))) return new BrainError(`${n} says there is a billing problem with your account.`);
  if (status === 404) return new BrainError(`${n} doesn't have this model. Choose another one in Settings.`, 'model');
  if (status === 413 || (status === 400 && /prompt is too long|context_length_exceeded|maximum context length/.test(detail))) return new BrainError(`This chat has become too long for ${n}. Start a new one.`, 'long');
  if (status === 429) return new BrainError(`${n} says too many requests, or your limit is used up. Try again in a moment.`, 'busy', '', wait);
  if (status === 408 || status === 409 || status >= 500) return new BrainError(`${n} is very busy right now. Try again in a moment.`, 'busy', '', wait);
  return new BrainError(`${n} couldn't answer that. Please try again.`, 'bad', detail);
}

/** For Settings (main.js): the models this key can use. */
async function listModels(provider, { key = '', baseUrl = '', keys = require('../keys') } = {}) {
  const conn = connection(provider, baseUrl);
  // A custom server's key is tied to the address it was first used with.
  if (conn.provider === 'custom') key = await keys.use('custom', conn.origin);
  return fetchModels(conn, key || '');
}

async function fetchModels(conn, key, signal) {
  let res;
  try {
    res = await fetch(conn.base + '/models' + (conn.provider === 'anthropic' ? '?limit=100' : ''),
      { headers: headers(conn, key), redirect: 'error', signal: AbortSignal.any([AbortSignal.timeout(20000), ...(signal ? [signal] : [])]) });
  } catch (e) {
    if (e instanceof BrainError) throw e;
    throw new BrainError(`I can't reach ${conn.name}. Check your internet connection.`, 'net');
  }
  if (!res.ok) throw failure(res.status, conn, '');
  const body = await res.json().catch(() => null);
  const rows = body && (body.data || body.models);
  if (!Array.isArray(rows)) return [];
  return rows.slice().sort((a, b) => (b.created || 0) - (a.created || 0)).map((r) => r.id || r.name).filter((x) => typeof x === 'string');
}

function pickModel(provider, list) {
  for (const wish of WISHES[provider] || []) { const found = list.find((m) => wish.test(m)); if (found) return found; }
  return list[0] || '';
}

/** Server-sent events as parsed JSON. Bytes may be cut anywhere. */
async function* events(body, touch) {
  const decoder = new TextDecoder();
  let buffer = '', data = [];
  // Some servers forget the empty line after the last piece.
  async function* chunks() { for await (const chunk of body) { touch(); yield decoder.decode(chunk, { stream: true }); } yield decoder.decode() + '\n\n'; }
  for await (const chunk of chunks()) {
    buffer += chunk;
    let end;
    while ((end = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, end).replace(/\r$/, '');
      buffer = buffer.slice(end + 1);
      if (line.startsWith('data:')) data.push(line.slice(5).replace(/^ /, ''));
      else if (line === '' && data.length) {
        const text = data.join('\n');
        data = [];
        if (text === '[DONE]') continue;
        // Skipping a broken piece could turn a tool call into a different one.
        try { yield JSON.parse(text); } catch { throw new BrainError('The answer arrived damaged. Try again.', 'net'); }
      }
    }
    if (buffer.length > 32e6) throw new BrainError('The answer arrived damaged. Try again.');
  }
}

function parseArguments(text) {
  if (!String(text || '').trim()) return {};
  try { const v = JSON.parse(text); if (v && typeof v === 'object' && !Array.isArray(v)) return v; } catch { /* below */ }
  throw new BrainError('The AI sent a step I could not read. Try again.');
}

const cut = () => new BrainError('The answer got too long and was cut off.', 'cut');
const GO_ON = '[Bubble: your answer was cut off here because it was long. Go on right where it stopped, without repeating anything or mentioning this.]';

/** The part of a cut-off answer up to its last whole sentence or line, or '' when there is none. */
function whole(text) {
  const ends = [...text.matchAll(/[.!?…]["'”’)\]*_]*(?=\s)|[。！？]|\n(?=\s*\S)/g)];
  const last = ends[ends.length - 1];
  return last ? text.slice(0, last.index + last[0].length).trimEnd() : '';
}
const dropped = (conn) => new BrainError(`The connection to ${conn.name} dropped before the answer was done. Try again.`, 'net');

async function readAnthropic(stream, conn) {
  const blocks = [], inputs = {}, ended = new Set();
  let stop = null, unread = null;
  for await (const e of stream) {
    if (e.type === 'content_block_start') blocks[e.index] = { ...e.content_block };
    else if (e.type === 'content_block_delta') {
      const b = blocks[e.index], d = e.delta || {};
      if (!b) throw dropped(conn);
      if (d.type === 'text_delta') b.text = (b.text || '') + d.text;
      else if (d.type === 'thinking_delta') b.thinking = (b.thinking || '') + d.thinking;
      else if (d.type === 'signature_delta') b.signature = (b.signature || '') + d.signature;
      else if (d.type === 'input_json_delta') inputs[e.index] = (inputs[e.index] || '') + d.partial_json;
    } else if (e.type === 'content_block_stop') {
      if (blocks[e.index]) ended.add(blocks[e.index]);
      if (blocks[e.index] && blocks[e.index].type === 'tool_use' && inputs[e.index]) {
        // A step that was cut off can't be read; what to do about that is decided at the end.
        try { blocks[e.index].input = parseArguments(inputs[e.index]); } catch (error) { unread = error; }
      }
    } else if (e.type === 'message_delta') stop = (e.delta && e.delta.stop_reason) || stop;
    else if (e.type === 'error') throw failure(529, conn, '');
    else if (e.type === 'message_stop') {
      if (stop === 'refusal') throw new BrainError("Claude won't help with that one.", 'refused');
      const short = stop === 'max_tokens' || stop === 'model_context_window_exceeded';
      // Thinking is only good whole, with its signature.
      const raw = blocks.filter((b) => b && !(b.type === 'text' && !(b.text || '').trim()) && !(short && b.type !== 'text' && !ended.has(b)));
      const steps = blocks.some((b) => b && b.type === 'tool_use');
      if (short) {
        // Nothing usable: it was thinking, or in the middle of a step.
        if (steps || !raw.some((b) => b.type === 'text')) throw stop === 'max_tokens' ? cut() : failure(413, conn);
      } else if (unread) throw unread;
      else if (steps && stop !== 'tool_use') throw dropped(conn); // Steps only count when the AI ended its turn with them.
      return {
        cut: short, full: stop === 'model_context_window_exceeded',
        raw: { role: 'assistant', content: raw },
        text: raw.filter((b) => b.type === 'text').map((b) => b.text).join('\n\n'),
        calls: raw.filter((b) => b.type === 'tool_use').map((b) => ({ id: b.id, name: b.name, arguments: b.input || {} })),
      };
    }
  }
  throw dropped(conn);
}

async function readChat(stream, conn) {
  let text = '', thoughts = '';
  const parts = [], places = {};
  for await (const e of stream) {
    if (e.error) throw failure(529, conn, '');
    const choice = e.choices && e.choices[0];
    if (!choice) continue;
    const delta = choice.delta || {};
    thoughts += delta.reasoning_content || '';
    text += (typeof delta.content === 'string' ? delta.content : '') || delta.refusal || '';
    for (const piece of delta.tool_calls || []) {
      const f = piece.function || {}, n = piece.index;
      let part = n !== undefined ? places[n] : parts[parts.length - 1];
      // Some send several whole calls with the same number, or none: a new id means a new call.
      if (!part || (piece.id && part.id && part.id !== piece.id)) {
        part = { id: '', name: '', arguments: '' };
        parts.push(part);
        if (n !== undefined) places[n] = part;
      }
      if (piece.id) part.id = piece.id;
      if (f.name) part.name = f.name;
      if (f.arguments) part.arguments += typeof f.arguments === 'string' ? f.arguments : JSON.stringify(f.arguments);
      if (piece.extra_content) part.extra = piece.extra_content; // Gemini wants it back
    }
    const why = choice.finish_reason;
    if (!why) continue;
    if (why === 'length' || why === 'model_length') {
      if (parts.length || !text.trim()) throw cut();
      return { cut: true, raw: { role: 'assistant', content: text }, text, calls: [] };
    }
    if (why === 'content_filter') throw new BrainError(`${conn.name} won't help with that one.`, 'refused');
    if (why === 'error') throw failure(529, conn, '');
    const calls = parts.map((p, i) => ({ id: p.id || `call_${Date.now()}_${i}`, name: p.name, arguments: parseArguments(p.arguments), raw: p }));
    const raw = { role: 'assistant', content: text };
    if (conn.provider === 'deepseek' && thoughts && calls.length) raw.reasoning_content = thoughts;
    if (calls.length) {
      raw.tool_calls = calls.map((c) => ({ id: c.id, type: 'function', function: { name: c.name, arguments: c.raw.arguments || '{}' },
        ...(c.raw.extra ? { extra_content: c.raw.extra } : {}) }));
    }
    return { raw, text, calls: calls.map(({ raw: _, ...c }) => c) };
  }
  throw dropped(conn);
}

/** A server that wants a longer rest than this gets it: the user hears about it instead of waiting. */
const LONGEST_WAIT = 20000;

const sleep = (ms, signal) => new Promise((resolve, reject) => {
  const abort = () => { clearTimeout(timer); reject(signal.reason); };
  const timer = setTimeout(() => { signal.removeEventListener('abort', abort); resolve(); }, ms);
  signal.addEventListener('abort', abort, { once: true });
  if (signal.aborted) abort();
});

/** One request's conversation: what was said before, then turns with tool results. */
function conversation({ conn, key, model, system, tools, history, silence = 120000, retryWaits = [1000, 3000], moved = () => {} }) {
  const claude = conn.provider === 'anthropic';
  const messages = [];
  let effort = claude, room = 16000;
  const addUser = (content) => {
    const last = messages[messages.length - 1];
    if (claude) {
      const blocks = typeof content === 'string' ? [{ type: 'text', text: content }] : content;
      if (last && last.role === 'user') last.content.push(...blocks);
      else messages.push({ role: 'user', content: blocks });
    } else if (last && last.role === 'user' && typeof last.content === 'string' && typeof content === 'string') last.content += '\n\n' + content;
    else messages.push({ role: 'user', content });
  };
  for (const m of history) {
    if (m.fromUser) addUser(m.text);
    else if (messages.length) messages.push({ role: 'assistant', content: claude ? [{ type: 'text', text: m.text }] : m.text });
  }

  const picture = (png) => (claude
    ? { type: 'image', source: { type: 'base64', media_type: 'image/png', data: png.toString('base64') } }
    : { type: 'image_url', image_url: { url: 'data:image/png;base64,' + png.toString('base64') } });

  function addResults(results) {
    if (claude) {
      addUser(results.map((r) => ({
        type: 'tool_result', tool_use_id: r.id,
        ...(r.isError && !r.image ? { is_error: true } : {}),
        content: [{ type: 'text', text: r.text || (r.isError ? 'It failed.' : 'Done.') }, ...(r.image ? [picture(r.image)] : [])],
      })));
      return;
    }
    for (const r of results) {
      messages.push({ role: 'tool', tool_call_id: r.id, content: (r.isError ? 'This failed: ' : '') + (r.text || (r.isError ? 'no reason given' : 'Done.')) });
    }
    // A tool's answer can only hold words here, so its picture follows as a message.
    const images = results.filter((r) => r.image);
    if (images.length) messages.push({ role: 'user', content: [{ type: 'text', text: '(From Bubble: the picture that step returned.)' }, ...images.map((r) => picture(r.image))] });
  }

  function dropPictures() {
    let dropped = false;
    const strip = (list) => list.forEach((p, i) => {
      if (p.type === 'image' || p.type === 'image_url') { list[i] = { type: 'text', text: '(This AI cannot see pictures.)' }; dropped = true; }
      else if (Array.isArray(p.content)) strip(p.content);
    });
    for (const m of messages) if (Array.isArray(m.content)) strip(m.content);
    return dropped;
  }

  function body() {
    if (claude) {
      return {
        model, max_tokens: room, stream: true, messages,
        system: [{ type: 'text', text: system, cache_control: { type: 'ephemeral' } }],
        tools: tools.map((t) => ({ name: t.name, description: t.description, input_schema: t.parameters })),
        ...(effort ? { output_config: { effort: 'low' } } : {}),
      };
    }
    return {
      model, stream: true,
      messages: [{ role: 'system', content: system }, ...messages],
      ...(tools.length ? { tools: tools.map((t) => ({ type: 'function', function: { name: t.name, description: t.description, parameters: t.parameters } })) } : {}),
    };
  }

  async function once(signal) {
    const quiet = new AbortController();
    let timer;
    const touch = () => { moved(); clearTimeout(timer); timer = setTimeout(() => quiet.abort(), silence); };
    const both = AbortSignal.any([signal, quiet.signal]);
    const head = { 'content-type': 'application/json', accept: 'text/event-stream', ...headers(conn, key) };
    touch();
    try {
      const res = await fetch(conn.base + (claude ? '/messages' : '/chat/completions'),
        { method: 'POST', headers: head, body: JSON.stringify(body()), redirect: 'error', signal: both });
      if (!res.ok) throw failure(res.status, conn, (await res.text().catch(() => '')).slice(0, 4000).toLowerCase(), retryAfter(res));
      return await (claude ? readAnthropic : readChat)(events(res.body, touch), conn);
    } catch (e) {
      if (signal.aborted) throw signal.reason;
      if (quiet.signal.aborted) throw new BrainError('The AI stopped answering. Try again.', 'silent');
      if (e instanceof BrainError) throw e;
      throw new BrainError(`I can't reach ${conn.name}. Check your internet connection and try again.`, 'net');
    } finally { clearTimeout(timer); }
  }

  /** Returns {text, calls}. An answer that is too long for one reply is asked for in parts and joined, so it never
      ends in the middle of a sentence. */
  async function turn(signal) {
    let said = '';
    for (let part = 0; ; part++) {
      let reply;
      try { reply = await ask(signal); } catch (e) {
        // What was said so far is still good.
        if (signal.aborted || !said || !(e instanceof BrainError)) throw e;
        return { text: said + '\n\n(There is more, but it didn’t arrive.)', calls: [] };
      }
      if (!reply.cut) return { text: said + reply.text, calls: reply.calls };
      const kept = whole(reply.text);
      if (part >= 3 || reply.full) return { text: (said + (kept || reply.text + '…')).trimEnd() + '\n\n(There is more. Say “go on” to hear it.)', calls: [] };
      if (kept) {
        // The half sentence goes, and is written again in the next part.
        const text = [...(claude ? reply.raw.content : [])].reverse().find((b) => b.type === 'text');
        const own = text ? whole(text.text) : '';
        if (!claude) reply.raw.content = kept;
        else if (own) text.text = own;
        said += claude && !own ? reply.text : kept + (reply.text[kept.length] === '\n' ? '\n' : ' ');
      } else said += reply.text;
      addUser(GO_ON);
    }
  }

  /** One reply, asked for again when that can help. Nothing is handed out before it is whole. */
  async function ask(signal) {
    for (let retry = 0, repaired = 0, roomy = false; ;) {
      signal.throwIfAborted();
      try {
        const reply = await once(signal);
        messages.push(reply.raw);
        return reply;
      } catch (e) {
        if (signal.aborted) throw signal.reason;
        if ((e.kind === 'busy' || e.kind === 'net') && retry < retryWaits.length && !(e.wait > LONGEST_WAIT)) {
          await sleep(Math.max(retryWaits[retry++], e.wait), signal);
          continue;
        }
        // It thought too long, or was cut off inside a step: once more with more room, if this model has it.
        if (e.kind === 'cut' && claude && !roomy) { roomy = true; room = 64000; continue; }
        if (roomy && e.kind === 'bad' && /max_tokens/.test(e.detail)) { room = 16000; throw cut(); }
        if (e.kind === 'bad' && repaired < 2) {
          repaired++;
          if (effort && /effort|output_config/.test(e.detail)) { effort = false; continue; }
          if (dropPictures()) continue;
        }
        throw e;
      }
    }
  }

  return { addUser, addResults, turn };
}

module.exports = { PROVIDERS, BrainError, cleanAddress, connection, listModels, fetchModels, pickModel, conversation, whole };
