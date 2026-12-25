'use strict';
const api = window.bubble;
const $ = (id) => document.getElementById(id);
const still = new URLSearchParams(location.search).has('still');
if (still) document.documentElement.classList.add('still');

// Everything on screen is built with text nodes, so nothing an AI or a file says can become markup.
function h(tag, props = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on')) el.addEventListener(key.slice(2), value);
    else if (key === 'class') el.className = value;
    else el.setAttribute(key, value === true ? '' : value);
  }
  el.append(...kids.flat(9).filter((k) => k !== null && k !== undefined && k !== false));
  return el;
}
/** Only for the fixed drawings that ship with Bubble. */
function art(markup, cls) {
  const holder = h('span', { class: cls });
  holder.innerHTML = markup;
  return holder;
}
const PATHS = {
  plus: 'M12 4.5v15M4.5 12h15', close: 'M6 6l12 12M18 6L6 18', send: 'M5.6 4.6L19.6 11q2 1 0 2L5.6 19.4q-2 .8-1.400-1.300L6.800 12 4.200 5.9q-.6-2.100 1.4-1.300zM6.800 12h5.700',
  bin: 'M4 6.500h16M9 6.500v-1q0-1.750 1.750-1.750h2.5Q15 3.750 15 5.500v1M6 6.500L6.900 18q.2 2.250 2.200 2.250h5.800q2.200 0 2.200-2.250L18 6.500',
  dots: 'M5 12h.01M12 12h.01M19 12h.01', pin: 'M8.5 3.750h7M9.750 3.750V9.500Q6 11.250 6 14.750h12q0-3.500-3.750-5.250V3.750M12 14.750v5.750',
  pencil: 'M4.250 19.750l1-4.500L15.750 4.750q1.250-1.250 2.500 0l1 1q1.250 1.250 0 2.500L8.750 18.750zM13.750 6.750l3.500 3.500',
  search: 'M17 10.500a6.500 6.500 0 1 1-13 0 6.500 6.500 0 0 1 13 0zM15.300 15.300L20 20', chevron: 'M9 5l7 7-7 7',
  settings: 'M4 7.5h1.5M12.5 7.5H20M4 16.5h7.5M18.5 16.5H20M12 7.5a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM18 16.5a3 3 0 1 1-6 0 3 3 0 0 1 6 0z',
  gear: 'M14.750 12a2.750 2.750 0 1 1-5.500 0 2.750 2.750 0 0 1 5.500 0zM18.500 12a6.500 6.500 0 1 1-13 0 6.500 6.500 0 0 1 13 0zM12 2.750v2.750M12 18.500v2.750M2.750 12h2.750M18.500 12h2.750M5.500 5.500l1.900 1.900M16.600 16.600l1.900 1.900M18.500 5.500l-1.900 1.900M7.400 16.600l-1.900 1.900',
  sparkle: 'M10.5 4q1 6.5 7 7.500-6 1-7 7.500-1-6.500-7-7.500 6-1 7-7.500zM18.500 3.500V8M16.250 5.750h4.500',
  sun: 'M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0zM12 2.750v2M12 19.250v2M2.750 12h2M19.250 12h2M5.500 5.500l1.400 1.400M17.100 17.100l1.400 1.400M18.500 5.500l-1.400 1.400M6.900 17.100l-1.400 1.400',
  shield: 'M12 3l7.500 3v5.500q0 6.500-7.500 9.500-7.500-3-7.500-9.500V6zM8.750 11.750L11 14l4.500-4.500',
  download: 'M12 4v10.750M7.250 10L12 14.750 16.750 10M4.750 19.750h14.500',
  key: 'M13.250 15.500a4.750 4.750 0 1 1-9.500 0 4.750 4.750 0 0 1 9.500 0zM11.900 12.100l7.850-7.850M16.250 7.750L19 10.500',
  mic: 'M9 6a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0zM5.750 11a6.250 6.250 0 0 0 12.500 0M12 17.250v3M8.750 20.250h6.500',
  cloud: 'M7 18a4.5 4.5 0 0 1-.6-8.96A6 6 0 0 1 18 8.500a4.500 4.500 0 0 1-.5 9.500z',
};
const icon = (name) => art(`<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="${PATHS[name]}"/></svg>`, 'ic').firstChild;

const PROVIDERS = [
  ['anthropic', 'Anthropic', 'Claude models', 'claude-sonnet-5-5'], ['openai', 'OpenAI', 'GPT models'],
  ['openrouter', 'OpenRouter', 'Hundreds of models'], ['groq', 'Groq', 'Very fast open models'],
  ['mistral', 'Mistral', 'Mistral models'], ['xai', 'xAI', 'Grok models'],
  ['deepseek', 'DeepSeek', 'DeepSeek models'], ['custom', 'Your server', 'Any OpenAI-compatible API'],
].map(([id, name, line, fallback]) => ({ id, name, line, fallback }));

// Listening is off in this version, so nothing in the window offers it.
const VOICE = false;

const state = {
  open: false, chats: [], chat: null, search: '', menu: null, renaming: null, deleting: null,
  page: null, settingsPage: 'general', drafts: {}, busy: false, steps: [], ask: null, askShown: 0, askHidden: false, error: '',
  settings: { provider: 'anthropic', connection: 'api', models: {}, theme: 'system' }, saved: new Set(), version: '',
  voice: null, listening: false, writing: false, heard: '', voiceNote: '', spokenChat: null, timers: [], answer: '', address: '',
  tab: 'api', connecting: null, removing: null, picking: null, models: {}, note: {}, working: false, busyChat: null,
};

// Chats and messages, however the store names its fields.
const titleOf = (chat) => String(chat.title || chat.name || '').replace(/\s+/g, ' ').trim() || 'New chat';
const messagesOf = (chat) => chat?.messages || [];
const fromUser = (m) => m.fromUser ?? m.role === 'user';
const textOf = (m) => (typeof m.text === 'string' ? m.text : typeof m.content === 'string' ? m.content : '');
const updatedOf = (chat) => new Date(chat.updated || chat.updatedAt || chat.created || Date.now());
const pinned = (chat) => !!(chat.pinned || chat.pin);

// ---------- The closed bubble ----------

const closed = $('closed');
Saturn.mount($('logo'));

function pillWord() {
  if (state.ask) return 'Needs permission';
  if (state.listening) return 'Listening';
  if (state.writing) return 'Writing';
  if (!state.busy) return 'Ready';
  return state.steps.some((s) => s.state === 'running') ? 'Working' : 'Thinking';
}

function renderPill() {
  $('word').textContent = pillWord();
  $('pill').classList.toggle('asking', !!state.ask);
  $('pill-stop').hidden = !state.busy;
  closed.classList.toggle('busy', state.busy);
}

/** What sits under the pill while the window is closed: a question, what is being heard, running timers. */
function renderAskBox() {
  const box = $('ask-box');
  const parts = [];
  if (!state.open) {
    if (state.ask) parts.push(question());
    safely('under the pill', () => {
      if (state.listening || state.writing || state.voiceNote) parts.push(heardBox());
      if (!state.ask && !state.busy && state.answer) parts.push(answerBox());
      if (!state.ask && state.timers.length) parts.push(timerList());
    });
  }
  box.replaceChildren(...parts);
  if (state.open) return;
  requestAnimationFrame(() => {
    if (closed.classList.contains('blank')) return; // no size to read; closing() asks again at its end
    const height = box.offsetHeight;
    api.size(height ? 320 : 220, height ? 116 + height + 16 : 116);
  });
}

let answerTimer;
/** The answer, or what went wrong, while the big window is closed. It goes away by itself. */
function showAnswer(text) {
  clearTimeout(answerTimer);
  state.answer = String(text || '').trim();
  if (state.answer) answerTimer = setTimeout(() => { state.answer = ''; renderAskBox(); }, 30000);
  renderAskBox();
}
const answerBox = () => h('div', { class: 'answer', role: 'status' }, h('div', { class: 'text' }, markdown(state.answer)),
  h('div', { class: 'row' }, h('button', { class: 'key small', onclick: () => api.open() }, 'Open chat'), h('button', { class: 'key small', onclick: () => showAnswer('') }, 'Close')));

function question() {
  const ask = state.ask;
  const answer = (value) => () => {
    // A Yes that was already on its way when the question appeared doesn't count.
    if (state.ask !== ask || (value !== 'no' && (state.askHidden || performance.now() - state.askShown < 600))) return;
    state.ask = null;
    asks++;
    api.answer(value);
    renderAll();
  };
  const drawn = h('div', { class: 'question', role: 'alertdialog' },
    h('h3', {}, ask.question || 'Is this OK?'),
    ask.detail && h('p', {}, ask.detail),
    h('div', { class: 'row' },
      h('button', { class: 'key', onclick: answer('no') }, 'No'),
      h('button', { class: 'key main', onclick: answer('yes') }, 'Yes'),
      (ask.always ?? ask.kind === 'control') && h('button', { class: 'key', onclick: answer('always') }, 'Always allow')));
  drawn.ask = ask; // its buttons answer this question only
  return drawn;
}

/** One press on the logo or the pill is either a click or a drag, never both. */
function pressable(el, clicked) {
  let start = null, moved = false;
  el.addEventListener('pointerdown', (e) => {
    if (e.button !== 0 || e.target.closest('button')) return;
    start = { x: e.screenX, y: e.screenY };
    moved = false;
    el.setPointerCapture(e.pointerId);
  });
  el.addEventListener('pointermove', (e) => {
    if (!start) return;
    if (!moved && Math.hypot(e.screenX - start.x, e.screenY - start.y) >= 3) { moved = true; api.drag('start'); }
    if (moved) api.drag('move');
  });
  const end = (click) => () => {
    if (!start) return;
    start = null;
    if (moved) api.drag('end');
    else if (click) clicked();
  };
  el.addEventListener('pointerup', end(true));
  el.addEventListener('pointercancel', end(false));
}
// The logo and the dots open the window; the pill's word too, or it starts and stops listening where there is voice.
const pillClick = () => (state.ask || !VOICE ? api.open() : talk());
pressable($('logo'), () => api.open());
pressable($('pill'), pillClick);
for (const [id, act] of [['logo', () => api.open()], ['word', pillClick]]) $(id).addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); act(); } });
$('pill-dots').addEventListener('click', () => api.open());
$('pill-stop').addEventListener('click', () => stopWork());

// ---------- Voice ----------

const Ear = () => window.Voice;
function stopWork() {
  state.spokenChat = null;
  Ear()?.hush?.();
  api.stop();
}

function openPage(page) {
  state.settingsPage = page;
  if (state.open) showPage('settings');
  else { state.page = 'settings'; api.open(); }
}

let noteTimer;
function voiceNote(text) {
  clearTimeout(noteTimer);
  state.voiceNote = String(text || '');
  if (text) noteTimer = setTimeout(() => { state.voiceNote = ''; renderVoice(); }, 5000);
  renderVoice();
}

/** A click on the pill's word or the microphone. */
async function talk() {
  if (state.listening) {
    state.writing = true;
    renderVoice();
    try { await Ear().stop(); } catch { voiceNote('I couldn’t hear that. Try again.'); }
    // The words usually arrive first. This is for when nothing was said.
    setTimeout(() => { if (state.writing) { state.writing = false; renderVoice(); } }, 1500);
    return;
  }
  if (state.writing) return;
  const status = await api.voice?.status().catch(() => null);
  if (status) state.voice = status;
  if (!Ear() || !status?.ready) return openPage('voice');
  state.heard = '';
  voiceNote('');
  try {
    const result = await Ear().start();
    if (result && !result.ok) voiceNote(result.why || 'The microphone couldn’t start.');
  } catch { voiceNote('The microphone couldn’t start.'); }
}

async function heard({ text, final } = {}) {
  const words = String(text || '').trim();
  if (!final) { state.heard = words; return renderHeard(); }
  state.writing = false;
  state.heard = '';
  if (!words) return renderVoice();
  if (/^stop[.!]?$/i.test(words)) { stopWork(); return renderVoice(); }
  // Spoken words never answer a permission question. Only a click does.
  if (state.ask) return voiceNote('Press Yes or No to answer.');
  renderVoice();
  await deliver(words, true);
}

const heardText = () => state.voiceNote || state.heard || (state.writing ? 'Writing down what you said…' : 'Say what you need. Click again to send.');
const heardBox = () => h('div', { class: 'heard', 'aria-live': 'polite' }, heardText());
function renderHeard() { for (const el of document.querySelectorAll('.heard')) el.textContent = heardText(); if (!state.open) renderAskBox(); }

function renderVoice() {
  renderPill();
  renderAskBox();
  renderMic();
}

function renderMic() {
  if (!micButton) return;
  micButton.classList.toggle('on', state.listening);
  micButton.title = state.listening ? 'Stop listening and send' : 'Talk to Bubble';
  micButton.setAttribute('aria-label', micButton.title);
  micButton.setAttribute('aria-pressed', String(state.listening));
  const line = $('heard-line');
  if (line) line.replaceChildren(...(state.listening || state.writing || state.voiceNote ? [heardBox()] : []));
}

function setLevel(value) {
  const level = state.listening ? Math.max(0, Math.min(1, Number(value) || 0)) : 0;
  Saturn.hear(level);
  document.documentElement.style.setProperty('--level', level.toFixed(2));
}

Ear()?.on?.('text', heard);
Ear()?.on?.('state', (on) => { state.listening = !!on; if (on) state.writing = false; else setLevel(0); renderVoice(); });
Ear()?.on?.('level', setLevel);
Ear()?.on?.('problem', (text) => { state.writing = false; voiceNote(text); });

// ---------- Timers ----------

const left = (ends) => {
  const s = Math.max(0, Math.round((new Date(ends).getTime() - Date.now()) / 1000));
  const two = (n) => String(n).padStart(2, '0');
  return s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
};
const timerList = () => h('div', { class: 'timers' }, state.timers.map((t) => h('div', { class: 'timer' },
  h('span', { class: 'what' }, String(t.label || 'Timer')),
  h('time', { 'data-ends': new Date(t.ends).getTime() }, left(t.ends)),
  h('button', { title: 'Cancel this timer', 'aria-label': `Cancel ${t.label || 'timer'}`, onclick: () => api.timers?.cancel(t.id) }, icon('close')))));

let ticking;
function setTimers(list) {
  state.timers = Array.isArray(list) ? list : [];
  clearInterval(ticking);
  if (state.timers.length) ticking = setInterval(() => { for (const el of document.querySelectorAll('time[data-ends]')) el.textContent = left(Number(el.dataset.ends)); }, 1000);
  renderSideTimers();
  renderAskBox();
}
function renderSideTimers() { $('side-timers')?.replaceChildren(...(state.timers.length ? [timerList()] : [])); }

// ---------- The window ----------

const win = $('window');
let side, main, chatsBox, scroller, column, footer, sendButton, micButton, input, head;
let settingsRow, overlay, menuBox;

function build() {
  const search = h('input', { type: 'text', placeholder: 'Search', 'aria-label': 'Search chats', spellcheck: 'false',
    oninput: (e) => { state.search = e.target.value; renderChats(); },
    onkeydown: (e) => { if (e.key === 'Enter') { const first = found()[0]; if (first && state.search.trim()) openChat(first.id); } } });
  chatsBox = h('div', { id: 'chats', onscroll: () => { if (state.menu) { state.menu = null; renderChats(); } } });
  settingsRow = h('button', { id: 'settings-row', onclick: () => showPage(state.page === 'settings' ? 'chat' : 'settings') }, icon('settings'), 'Settings');
  side = h('nav', { id: 'side' },
    h('div', { class: 'brand drag' }, h('span', { class: 'mini' }), 'Bubble'),
    h('div', { class: 'searchrow' },
      h('label', { class: 'field' }, icon('search'), search),
      h('button', { id: 'new', title: 'New chat', 'aria-label': 'New chat', onclick: newChat }, icon('plus'))),
    chatsBox, h('div', { id: 'side-timers' }), h('div', { class: 'sideline' }), settingsRow);
  main = h('main', { id: 'main' });
  overlay = h('div');
  menuBox = h('div');
  win.append(h('div', { id: 'inside' }, side, main, h('button', { id: 'close', title: 'Shrink back to the bubble', 'aria-label': 'Close', onclick: () => api.close() }, icon('close')), menuBox, overlay));
}

const found = () => {
  const q = state.search.trim().toLowerCase();
  if (!q) return state.chats;
  return state.chats.filter((c) => titleOf(c).toLowerCase().includes(q) || messagesOf(c).some((m) => textOf(m).toLowerCase().includes(q)));
};

function renderChats() {
  const today = new Date().setHours(0, 0, 0, 0);
  const day = (c) => pinned(c) ? 'Pinned' : updatedOf(c) >= today ? 'Today' : updatedOf(c) >= today - 86400000 ? 'Yesterday' : 'Earlier';
  const chats = [...found()].sort((a, b) => updatedOf(b) - updatedOf(a));
  const rows = [];
  for (const name of ['Pinned', 'Today', 'Yesterday', 'Earlier']) {
    const group = chats.filter((c) => day(c) === name);
    if (group.length) rows.push(h('div', { class: 'day' }, name), ...group.map(chatRow));
  }
  if (!chats.length) rows.push(h('div', { class: 'none' }, state.search.trim() ? 'No chats found' : 'No chats yet'));
  const at = chatsBox.scrollTop;
  chatsBox.replaceChildren(...rows);
  chatsBox.scrollTop = at;
  settingsRow.classList.toggle('on', state.page === 'settings');
  renderMenu();
}

function chatRow(chat) {
  const title = titleOf(chat);
  if (state.renaming === chat.id) {
    let done = false;
    const finish = async (save, value) => {
      if (done) return;
      done = true;
      state.renaming = null;
      if (save && value.trim() && value.trim() !== title) { await api.chats.rename(chat.id, value.trim()); await loadChats(); }
      renderChats();
      renderHead();
    };
    const field = h('input', { type: 'text', value: title, 'aria-label': 'Chat name',
      onkeydown: (e) => { if (e.key === 'Enter') finish(true, e.target.value); if (e.key === 'Escape') { e.stopPropagation(); finish(false); } },
      onblur: (e) => finish(true, e.target.value) });
    setTimeout(() => { field.focus(); field.select(); });
    return h('div', { class: 'chat' }, field);
  }
  const on = state.page === 'chat' && state.chat?.id === chat.id;
  return h('div', { class: `chat${on ? ' on' : ''}${state.menu?.id === chat.id ? ' menu' : ''}` },
    h('button', { class: 'title', title, onclick: () => openChat(chat.id) }, title),
    h('div', { class: 'tools' },
      h('button', { title: 'More options', 'aria-label': `More options for ${title}`, onclick: (e) => {
        const r = e.currentTarget.getBoundingClientRect();
        state.menu = state.menu?.id === chat.id ? null : { id: chat.id, x: r.left, y: r.bottom + 4 };
        renderChats();
      } }, icon('dots')),
      h('button', { class: 'bin', title: 'Delete chat', 'aria-label': `Delete chat ${title}`, onclick: () => { state.deleting = chat; state.menu = null; renderChats(); renderOverlay(); } }, icon('bin'))));
}

function renderMenu() {
  const chat = state.chats.find((c) => c.id === state.menu?.id);
  if (!chat) return menuBox.replaceChildren();
  const box = h('div', { class: 'popup', role: 'menu' },
    h('button', { onclick: async () => { state.menu = null; await api.chats.pin(chat.id, !pinned(chat)); await loadChats(); renderChats(); } }, icon('pin'), pinned(chat) ? 'Unpin' : 'Pin'),
    h('button', { onclick: () => { state.menu = null; state.renaming = chat.id; renderChats(); } }, icon('pencil'), 'Rename'));
  box.style.left = `${Math.min(state.menu.x, innerWidth - 158)}px`;
  box.style.top = `${Math.min(state.menu.y, innerHeight - 80)}px`;
  menuBox.replaceChildren(box);
}

function renderOverlay() {
  const chat = state.deleting;
  if (!chat) return overlay.replaceChildren();
  const cancel = () => { state.deleting = null; renderOverlay(); input?.focus(); };
  const keep = h('button', { class: 'key main', onclick: cancel }, 'Keep it');
  overlay.replaceChildren(h('div', { class: 'veil', onclick: (e) => { if (e.target === e.currentTarget) cancel(); } },
    h('div', { class: 'question', role: 'dialog', 'aria-modal': 'true' },
      h('h3', {}, 'Delete this chat?'),
      h('p', {}, `“${titleOf(chat)}” will be gone for good.`),
      h('div', { class: 'row' }, keep,
        h('button', { class: 'key danger', onclick: async () => {
          state.deleting = null;
          if (state.busyChat === chat.id) api.stop();
          await api.chats.remove(chat.id);
          delete state.drafts[chat.id];
          await loadChats();
          if (state.chat?.id === chat.id) state.chat = null;
          if (!state.chat && state.chats[0]) state.chat = await api.chats.get(state.chats[0].id);
          renderOverlay();
          showPage(state.page);
        } }, 'Delete')))));
  keep.focus();
}

async function loadChats() { state.chats = (await api.chats.list()) || []; }

// Making or fetching a chat waits for the disk. What is typed meanwhile belongs to the chat that is on its way.
let moving = Promise.resolve();
const openChat = (id) => (moving = toChat(id).catch(() => {}));
const newChat = () => (moving = toNewChat().catch(() => {}));

async function toChat(id) {
  const chat = await api.chats.get(id);
  if (!chat) return;
  state.chat = chat;
  state.menu = null;
  state.error = '';
  showPage('chat');
}

async function toNewChat() {
  // An empty chat is as good as a new one.
  const empty = state.chats.find((c) => !messagesOf(c).length && !(c.title || c.name));
  const chat = empty ? await api.chats.get(empty.id) : await api.chats.create();
  state.chat = chat;
  state.search = '';
  win.querySelector('.field input').value = '';
  state.error = '';
  await loadChats();
  showPage('chat');
}

function showPage(page) {
  state.page = page;
  api.page(page);
  note('page', page);
  state.connecting = state.removing = state.picking = null;
  if (page === 'chat') buildChat(); else buildSettings();
  safely('chat list', renderChats);
}

// ---------- Chat ----------

// What is typed but not sent stays, also before there is any chat.
const draftKey = () => state.chat?.id || 'new';

function buildChat() {
  head = h('div', { class: 'chathead drag' });
  scroller = h('div', { id: 'scroll' });
  input = h('textarea', { rows: '1', placeholder: 'Ask for anything', 'aria-label': 'Message',
    oninput: () => { state.drafts[draftKey()] = input.value; grow(); renderSend(); },
    onkeydown: (e) => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); send(); } } });
  input.value = state.drafts[draftKey()] || '';
  let flipped = 0;
  sendButton = h('button', { onclick: () => {
    // The button has only just changed its meaning, so this click was meant for the old one.
    if (performance.now() - flipped < 400) return;
    flipped = performance.now();
    if (state.busy) stopWork(); else send();
  } });
  micButton = h('button', { class: 'mic', onclick: talk }, icon('mic'));
  main.replaceChildren(head, scroller, h('div', { class: 'composer-wrap' }, h('div', { id: 'heard-line' }), h('div', { class: 'composer' }, [input, VOICE && micButton, sendButton].filter(Boolean))));
  column = null;
  renderTranscript();
  renderSend();
  renderMic();
  setTimeout(() => { grow(); if (!win.classList.contains('waiting')) input?.focus(); }, 40); // opening() gives it when the window shows
}

function grow() {
  if (!input) return;
  input.style.height = 'auto';
  input.style.height = `${Math.min(input.scrollHeight, 132)}px`;
}

function renderSend() {
  if (!sendButton) return;
  sendButton.replaceChildren(state.busy ? h('i') : icon('send'));
  sendButton.disabled = !state.busy && !input.value.trim();
  sendButton.title = state.busy ? 'Stop. Enter still sends what you type.' : 'Send (Enter). Shift Enter adds a line.';
  sendButton.setAttribute('aria-label', state.busy ? 'Stop' : 'Send');
  input.placeholder = state.busy ? 'Add or change something' : 'Ask for anything';
}

async function send() {
  const text = input.value.trim();
  if (!text) return;
  input.value = '';
  await deliver(text, false);
}

/** Typed or spoken, a request goes the same way. Answers to spoken ones are read aloud. */
async function deliver(text, spoken) {
  Ear()?.hush?.();
  if (!spoken) state.drafts[draftKey()] = '';
  await moving;
  if (!state.chat) state.chat = await api.chats.create();
  state.chat.messages ||= [];
  state.chat.messages.push({ fromUser: true, text, sent: Date.now(), local: true });
  state.chat.title ||= text.slice(0, 60);
  state.spokenChat = spoken ? state.chat.id : null;
  state.error = '';
  state.steps = [];
  state.ask = null; // A typed yes or no answers it; anything else replaces the task.
  asks++;
  state.busy = true;
  showAnswer('');
  state.busyChat = state.chat.id;
  grow();
  renderTranscript(true);
  renderSend();
  renderPill();
  await api.send(state.chat.id, text);
  await loadChats();
  renderChats();
}

const connected = () => state.settings.connection === 'cli' ? !!state.settings.cliFound : state.saved.has(state.settings.provider);

function renderHead() {
  if (state.page !== 'chat') return;
  const filled = messagesOf(state.chat).length > 0;
  head.classList.toggle('lined', filled);
  head.replaceChildren(h('span', {}, filled ? titleOf(state.chat) : ''));
}

/** Whatever goes wrong while it is drawn, a waiting question is looked for afterwards. */
function renderTranscript(toBottom = false) {
  if (state.page !== 'chat' || !state.open) return;
  safely('transcript', () => drawTranscript(toBottom));
  checkAsk();
}

function drawTranscript(toBottom) {
  safely('title', renderHead);
  const messages = messagesOf(state.chat);
  const atBottom = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 40;
  const at = scroller.scrollTop;
  const mine = state.busy && state.busyChat === state.chat?.id;
  if (!messages.length && !mine && !state.ask) { // a question is never hidden, whatever chat is open
    scroller.replaceChildren(welcome());
    return;
  }
  const rows = [];
  let last = 0;
  messages.forEach((m, i) => safely('message', () => {
    const sent = m.sent ? new Date(m.sent).getTime() : 0;
    if (sent && sent - last > 20 * 60000) rows.push(h('div', { class: 'when' }, h('span', {}, when(sent))));
    last = sent || last;
    if (fromUser(m)) rows.push(h('div', { class: 'said' }, textOf(m)));
    else rows.push(reply(m, mine && i === messages.length - 1));
  }, () => rows.push(problem('This message can’t be shown.', false, true))));
  // Steps of a reply that has no words yet.
  const lastMessage = messages[messages.length - 1];
  if (mine && (!lastMessage || fromUser(lastMessage))) {
    if (state.steps.length) safely('steps', () => rows.push(steps(state.steps)));
    if (!state.ask && !state.steps.some((s) => s.state === 'running')) rows.push(h('div', { class: 'thinking' }, 'Thinking…'));
  }
  footer = h('div', { class: 'footer' });
  if (state.settings.cannot) footer.append(problem(state.settings.cannot, false, true));
  if (state.ask) footer.append(question());
  if (!connected()) footer.append(problem('Connect an AI first, then I can answer.', true));
  else if (state.error) footer.append(problem(state.error, false));
  scroller.replaceChildren(h('div', { class: 'column' }, rows, footer));
  scroller.scrollTop = toBottom || atBottom ? scroller.scrollHeight : at;
}

const problem = (text, settings, calm = settings) => h('div', { class: `problem${calm ? ' calm' : ''}` }, h('span', {}, text),
  settings && h('button', { class: 'key small', onclick: openAI }, 'Open Settings'));

function openAI() { state.settingsPage = 'ai'; showPage('settings'); }

function when(time) {
  const date = new Date(time), today = new Date().setHours(0, 0, 0, 0);
  const clock = date.toLocaleTimeString('en', { hour: 'numeric', minute: '2-digit' });
  if (time >= today) return `Today ${clock}`;
  if (time >= today - 86400000) return `Yesterday ${clock}`;
  return `${date.toLocaleDateString('en', { day: 'numeric', month: 'short' })} ${clock}`;
}

const steps = (list) => h('div', { class: 'steps' }, list.map((s) => h('div', { class: `step ${s.state || 'done'}` }, h('i'), h('span', {}, s.text))));

function reply(m, live) {
  const text = textOf(m);
  const list = m.steps?.length ? m.steps : live ? state.steps : [];
  const seconds = !live && m.seconds;
  return h('div', { class: 'reply' },
    list.length > 0 && steps(list),
    text && h('div', { class: 'text' }, markdown(text)),
    text && !live && h('div', { class: 'meta' },
      seconds && h('span', {}, seconds < 60 ? `${seconds.toFixed(1)}s` : `${Math.floor(seconds / 60)} min ${Math.round(seconds % 60)} s`),
      h('button', { onclick: (e) => { navigator.clipboard.writeText(text).catch(() => {}); e.target.textContent = 'Copied'; } }, 'Copy')),
    live && !state.ask && !text && h('div', { class: 'thinking' }, 'Thinking…'));
}

function inline(text) {
  return text.split(/(`[^`]+`|\*\*[^*]+\*\*|\[[^\]]+\]\(https?:\/\/[^\s)]+\)|https?:\/\/[^\s<>()]+[^\s<>().,;:!?])/).map((part, i) => {
    if (i % 2 === 0) return part;
    if (part.startsWith('`')) return h('code', {}, part.slice(1, -1));
    if (part.startsWith('**')) return h('strong', {}, part.slice(2, -2));
    const named = part.match(/^\[([^\]]+)\]\((.+)\)$/);
    const url = named ? named[2] : part;
    // A named link shows where it really goes when the mouse is on it.
    return h('a', { title: url, tabindex: '0', onclick: () => api.link(url) }, named ? named[1] : part);
  });
}

function markdown(text) {
  const out = [];
  const lines = text.split('\n');
  let list = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.startsWith('```')) {
      const code = [];
      while (++i < lines.length && !lines[i].startsWith('```')) code.push(lines[i]);
      out.push(h('pre', {}, h('code', {}, code.join('\n'))));
      list = null;
      continue;
    }
    const item = line.match(/^\s*(?:([-*•])|(\d+)[.)])\s+(.*)/);
    if (item) {
      const tag = item[2] ? 'OL' : 'UL';
      if (list?.tagName !== tag) out.push(list = h(tag.toLowerCase(), item[2] ? { start: item[2] } : {}));
      list.append(h('li', {}, inline(item[3])));
      continue;
    }
    list = null;
    const heading = line.match(/^#{1,6}\s+(.*)/);
    if (heading) out.push(h('h4', {}, inline(heading[1])));
    else if (line.trim()) out.push(h('p', {}, inline(line)));
  }
  return out;
}

function welcome() {
  if (!connected()) {
    return h('div', { class: 'welcome' },
      h('h2', {}, 'Bubble needs an AI first'),
      h('p', {}, 'It can’t answer or do anything until one is connected.'),
      h('button', { class: 'key main', onclick: openAI }, 'Connect an AI'));
  }
  const examples = ['Explain what’s on my screen', 'Open YouTube and find calm piano music', 'Write a friendly reply to the open message', ...(state.settings.cannot ? [] : ['Open Settings and show how full my disk is'])];
  return h('div', { class: 'welcome' },
    h('h2', {}, 'What can I do for you?'),
    h('p', {}, 'Type it. Here are a few to try.'),
    h('div', { class: 'examples' }, examples.map((text) => h('button', { onclick: () => {
      input.value = text;
      state.drafts[draftKey()] = text;
      grow();
      renderSend();
      input.focus();
    } }, text))),
    state.settings.cannot && problem(state.settings.cannot, false, true),
    state.error && problem(state.error, false));
}

// ---------- Settings ----------

const PAGES = [['general', 'General', 'gear'], ['ai', 'AI & apps', 'sparkle'], null, ['appearance', 'Appearance', 'sun'], ['voice', 'Voice', 'mic'], ['permissions', 'Permissions', 'shield'], null, ['updates', 'Updates', 'download']];

function buildSettings() {
  const shown = main.querySelector('.pane .body');
  const at = shown?.dataset.page === state.settingsPage ? shown.scrollTop : 0;
  const fresh = !shown || shown.dataset.page !== state.settingsPage;
  const [, name] = PAGES.find((p) => p?.[0] === state.settingsPage);
  const content = { general: generalPage, ai: aiPage, appearance: appearancePage, voice: voicePage, permissions: permissionsPage, updates: updatesPage }[state.settingsPage]();
  const body = h('div', { class: 'body', 'data-page': state.settingsPage }, settingsAsk = h('div', { class: 'footer' }), h('div', { class: fresh ? 'page' : '' }, content));
  main.replaceChildren(h('div', { class: 'settings' },
    h('div', { id: 'list' }, h('h2', { class: 'drag' }, 'Settings'),
      PAGES.map((p) => p ? h('button', { class: state.settingsPage === p[0] ? 'on' : '', onclick: () => {
        state.settingsPage = p[0];
        state.connecting = state.removing = state.picking = null;
        buildSettings();
      } }, icon(p[2]), p[1]) : h('hr')),
      h('div', { class: 'version' }, `Bubble ${state.version}`)),
    h('div', { class: 'pane' }, h('h1', { class: 'drag' }, name), body)));
  body.scrollTop = at;
  input = sendButton = micButton = null;
  renderSettingsAsk();
  checkAsk();
}

async function set(key, value) {
  state.settings = await api.settings.set(key, value);
  if (state.page === 'settings') buildSettings();
}

const hint = (text, red) => h('div', { class: `hint${red ? ' red' : ''}` }, text);
const group = (title, ...kids) => [h('h3', { class: 'head' }, title), h('div', { class: 'card' }, kids)];
const toggle = (title, note, key) => h('div', { class: 'split' }, h('div', {}, h('div', {}, title), hint(note)),
  h('button', { class: 'switch', role: 'switch', 'aria-label': title, 'aria-checked': String(!!state.settings[key]), onclick: () => set(key, !state.settings[key]) }));

function aiSummary() {
  if (state.settings.connection === 'cli') return state.settings.cliFound ? 'Claude Code, through its CLI' : 'Claude Code is not installed';
  const p = PROVIDERS.find((x) => x.id === state.settings.provider);
  if (!state.saved.has(p.id)) return 'Not connected';
  const model = state.settings.models?.[p.id] || p.fallback;
  return model ? `${p.name} · ${model}` : p.name;
}

function generalPage() {
  const row = (page, title, value) => h('button', { class: 'summary', onclick: () => { state.settingsPage = page; buildSettings(); } }, h('b', {}, title), h('span', {}, value));
  const theme = state.settings.theme;
  return [
    h('div', { class: 'card' },
      row('ai', 'AI & apps', aiSummary()),
      row('appearance', 'Appearance', theme === 'system' ? 'Follows your system' : theme === 'dark' ? 'Dark' : 'Light'),
      row('voice', 'Voice', !VOICE ? 'Not in this version yet' : state.settings.speak === false ? 'Answers stay silent' : 'Reads answers aloud'),
      row('permissions', 'Permissions', state.settings.allowAll ? 'Asks only before paying' : state.settings.alwaysControl ? 'Control is always allowed' : 'Asks before it takes control'),
      row('updates', 'Updates', `Version ${state.version}`)),
    h('div', { class: 'card' }, toggle('Use a picture when text isn’t enough', 'Bubble reads the screen as text first, because pictures use much more of your AI allowance.', 'allowPictures')),
    h('div', { class: 'card' }, h('div', { class: 'split' }, h('div', {}, 'Show or hide the window'), h('div', {}, ['Ctrl', 'Alt', 'Space'].map((k) => h('span', { class: 'kbd' }, k))))),
    h('div', { class: 'card' }, h('div', { class: 'split' }, h('div', {}, h('div', {}, 'Quit Bubble'), hint('Open it again from your apps.')), h('button', { class: 'key', onclick: () => api.quit() }, 'Quit'))),
  ];
}

function appearancePage() {
  return group('Theme',
    h('div', { class: 'segmented' }, [['light', 'Light'], ['dark', 'Dark'], ['system', 'System']].map(([value, name]) =>
      h('button', { class: state.settings.theme === value ? 'on' : '', 'aria-pressed': String(state.settings.theme === value), onclick: () => set('theme', value) }, name))),
    hint('System follows the light or dark choice of your computer.'));
}

let askedWindows = false;
function permissionsPage() {
  if (state.settings.platform === 'win32' && !askedWindows) {
    askedWindows = true;
    api.lacks().then((s) => { state.settings = s; if (s.lacks?.length && state.page === 'settings' && state.settingsPage === 'permissions') buildSettings(); }).catch(() => {});
  }
  const lacks = state.settings.lacks || [];
  const text = state.settings.platform === 'linux' ? [
    ...(state.settings.cannot ? [state.settings.cannot] : []),
    ...(lacks.length ? ['Some packages are missing. Install these, then open Bubble again. Their names can differ a little on your system.', ...lacks] : state.settings.cannot ? [] : ['Everything Bubble needs is installed.']),
    'If Bubble can’t read the pages in your browser: close all windows of the browser, open the Terminal app, and start the browser from there with the line for it.',
    'Chrome needs this line first, once. It switches on your desktop’s accessibility setting, so other programs can read windows too. With false at the end it is off again.',
    'gsettings set org.gnome.desktop.interface toolkit-accessibility true',
    'Chrome: google-chrome --force-renderer-accessibility',
    'Firefox: GNOME_ACCESSIBILITY=1 firefox',
  ] : state.settings.platform === 'win32' ? [
    'You don’t need to turn anything on. Windows lets Bubble read the screen, click and type.',
    'Windows does not let it control apps that run as administrator.',
    ...lacks,
  ] : ['This is a development run on a Mac. The screen and the clicks are made up.'];
  return group('What Bubble needs',
    text.map((t) => h('div', {}, t)),
    hint('Bubble only looks while it’s working for you.'),
    h('hr'),
    toggle('Always allow control', 'Bubble clicks and types without asking first. It still asks before it pays, sends or deletes something.', 'alwaysControl'),
    hint('It never types passwords or payment details, and never changes security settings.'),
    h('hr'),
    h('div', { class: 'split' }, h('div', {}, h('div', {}, 'Allow everything without asking')),
      h('button', { class: 'switch', role: 'switch', 'aria-label': 'Allow everything without asking', 'aria-checked': String(!!state.settings.allowAll), onclick: async () => {
        const on = !state.settings.allowAll;
        if (on) await set('alwaysControl', true);
        await set('allowAll', on);
      } })),
    h('div', { class: 'warning' }, 'Bubble also sends, deletes and closes without asking. Only before paying it still asks, every time. A page or message it reads could trick it into doing that, so leave this off unless you watch it work. It still never types passwords or card numbers. Switching this off also makes it ask again for everything you chose “Always allow” for.'));
}

function voiceStatus() {
  const v = state.voice;
  if (!v) return api.voice ? 'Checking' : 'Voice is not part of this copy yet.';
  if (v.downloading) return `Downloading, ${Math.floor((v.progress || 0) * 100)}%`;
  if (v.ready) return 'Ready';
  return v.model ? 'Not ready' : 'Needs the speech model';
}

function voicePage() {
  if (!VOICE) return h('div', { class: 'card' }, h('div', {}, 'Voice isn’t in this version yet.'), hint('Type what you need. Bubble answers in writing.'));
  const v = state.voice;
  const bar = v?.downloading && h('div', { class: 'progress', role: 'progressbar', 'aria-valuemin': '0', 'aria-valuemax': '100', 'aria-valuenow': String(Math.floor((v.progress || 0) * 100)) }, h('i'));
  if (bar) bar.firstChild.style.width = `${Math.max(0, Math.min(1, v.progress || 0)) * 100}%`;
  const action = v?.downloading
    ? h('button', { class: 'key', onclick: () => api.voice.cancel() }, 'Cancel')
    : v && !v.model && h('button', { class: 'key main', onclick: async () => {
      state.voiceNote = '';
      try { await api.voice.download(); } catch { state.voiceNote = 'The download didn’t finish. Try again.'; }
      await loadVoice();
    } }, `Download ${v.size || ''}`.trim());
  return [
    h('div', { class: 'card' },
      h('div', { class: 'split' }, h('div', {}, h('div', {}, 'Speech recognition'), hint(voiceStatus())), action),
      bar,
      v?.why && !v.ready && !v.downloading && hint(v.why),
      state.voiceNote && hint(state.voiceNote, true),
      h('hr'),
      h('div', { class: 'split' }, h('div', {}, h('div', {}, 'Read answers aloud'), hint('When you talk to Bubble, it talks back. Answers to typed messages stay silent.')),
        h('button', { class: 'switch', role: 'switch', 'aria-label': 'Read answers aloud', 'aria-checked': String(state.settings.speak !== false), onclick: () => {
          if (state.settings.speak !== false) Ear()?.hush?.();
          set('speak', state.settings.speak === false);
        } })),
      h('hr'),
      hint('Click the word under Saturn and speak. Click again to send. Say “stop” to stop the work.'),
      hint('Speech is turned into text on this computer. Audio is never uploaded or saved.')),
  ];
}

async function loadVoice() {
  if (!VOICE || !api.voice) return;
  try { state.voice = await api.voice.status(); } catch {}
  if (state.page === 'settings' && state.open) buildSettings();
}

function updatesPage() {
  return h('div', { class: 'card' }, h('div', {}, `Bubble ${state.version}`));
}

const logo = (p) => LOGOS[p.id]
  ? art(`<svg viewBox="0 0 24 24" aria-hidden="true">${LOGOS[p.id]}</svg>`, 'logo')
  : h('span', { class: 'logo' }, p.id === 'custom' ? icon('cloud') : p.name[0]);
function aiPage() {
  const s = state.settings;
  const n = state.saved.size;
  const tab = (id, name, picture) => h('button', { class: state.tab === id ? 'on' : '', onclick: () => { state.tab = id; state.connecting = state.removing = state.picking = null; buildSettings(); } }, icon(picture), name);
  return [
    h('div', { class: 'tags' },
      h('div', { class: 'tag' }, h('b', {}, 'API'), n ? `${n} connected` : 'Not connected'),
      h('div', { class: 'tag' }, h('b', { class: 'cli' }, 'CLI'), s.cliFound ? 'Claude Code found' : 'Not connected')),
    h('div', { class: 'segmented' }, tab('api', 'API', 'key'), tab('cli', 'CLI', 'cloud')),
    h('div', { class: 'tabbody' }, state.tab === 'api' ? apiTab() : cliTab()),
  ];
}

function cliTab() {
  const s = state.settings;
  const on = s.connection === 'cli';
  return [
    h('p', { class: 'hint tabnote' }, 'Use an AI app you are already signed in to on this computer. It uses your plan, with no API key.'),
    h('div', { class: 'grid' }, h('div', { class: 'card prov' },
      h('div', { class: 'top' }, logo(PROVIDERS[0]), h('div', { class: 'names' }, h('b', {}, 'Claude Code'), h('small', {}, s.cliFound ? 'Installed' : 'Not found')), on && h('span', { class: 'badge' }, 'Default')),
      !s.cliFound && hint('Install Claude Code, run claude once and sign in. Then open this page again.'),
      s.cliFound && !on && h('div', { class: 'row' }, h('button', { class: 'key small', onclick: () => set('connection', 'cli') }, 'Make default')))),
  ];
}

function apiTab() {
  const have = PROVIDERS.filter((p) => state.saved.has(p.id));
  const left = PROVIDERS.filter((p) => !state.saved.has(p.id));
  const tiles = [];
  for (let i = 0; i < left.length; i += 2) {
    const pair = left.slice(i, i + 2);
    tiles.push(...pair.map(tile));
    if (pair.length < 2) tiles.push(h('div'));
    const open = pair.find((p) => p.id === state.connecting);
    if (open) tiles.push(keyForm(open, `Connect ${open.id === 'custom' ? 'your own server' : open.name}`, 'Connect', true));
  }
  return [
    h('p', { class: 'hint tabnote' }, 'Connect an AI with an API key. You pay the provider for what you use.'),
    have.length ? h('div', { class: 'grid' }, have.map(providerCard)) : h('div', { class: 'card' }, hint('No API key added yet. Pick a provider below.')),
    left.length > 0 && [h('h3', { class: 'head more' }, 'Add a provider'), h('div', { class: 'grid' }, tiles)],
  ];
}

function tile(p) {
  return h('button', { class: `tile${state.connecting === p.id ? ' on' : ''}`, 'aria-label': `Connect ${p.name}. ${p.line}`, onclick: () => {
    state.connecting = state.connecting === p.id ? null : p.id;
    state.removing = state.picking = null;
    delete state.note[p.id];
    buildSettings();
    main.querySelector('.keyform input')?.focus();
    main.querySelector('.keyform')?.scrollIntoView({ block: 'nearest' });
  } }, logo(p), h('span', { class: 'names' }, h('b', {}, p.name), h('small', {}, p.line)), h('em', {}, 'Connect'));
}

function keyForm(p, title, go, isNew) {
  const address = p.id === 'custom' && h('input', { type: 'text', placeholder: 'https://your-server/v1', 'aria-label': 'Server address', value: state.address || state.settings.baseUrl || '', spellcheck: 'false', autocomplete: 'off' });
  const key = h('input', { type: 'password', placeholder: p.id === 'custom' ? 'API key, if it needs one' : 'Paste your API key', 'aria-label': `${p.name} API key`, autocomplete: 'off', spellcheck: 'false' });
  const submit = async () => {
    if (state.working) return;
    delete state.note[p.id];
    if (address) {
      const url = address.value.trim().replace(/\/+$/, '');
      if (!/^https?:\/\/\S+$/.test(url)) { state.note[p.id] = 'Type the address, starting with https://'; return buildSettings(); }
      state.address = url;
      state.settings = await api.settings.set('baseUrl', url);
    }
    // Straight to the key store, then gone from the page.
    const saving = address && !key.value.trim() ? Promise.resolve({ ok: true }) : api.keys.save(p.id, key.value);
    key.value = '';
    state.working = p.id;
    button.disabled = true;
    button.textContent = 'Checking…';
    let result = await saving;
    if (result.ok) {
      const list = await api.models(p.id);
      if (!list.ok) {
        result = list;
        if (isNew) await api.keys.remove(p.id);
      } else await useModels(p, list.models);
    }
    // An address that doesn't answer isn't a connection.
    if (address && isNew && !result.ok) state.settings = await api.settings.set('baseUrl', '');
    state.working = false;
    if (result.ok) {
      state.connecting = null;
      state.saved.add(p.id);
      if (isNew && !(state.settings.connection === 'api' && state.saved.has(state.settings.provider) && state.settings.provider !== p.id)) await makeDefault(p);
    } else state.note[p.id] = result.error || 'Couldn’t connect. Try again.';
    await loadKeys();
    if (state.page === 'settings') buildSettings();
  };
  const enter = (e) => { if (e.key === 'Enter') submit(); };
  key.addEventListener('keydown', enter);
  const button = h('button', { class: 'key main small', onclick: submit }, go);
  return h('div', { class: 'keyform card' }, h('b', {}, title),
    address && h('label', { class: 'field' }, address),
    h('label', { class: 'field' }, icon('key'), key),
    state.note[p.id] && hint(state.note[p.id], true),
    h('div', { class: 'row' }, button, h('button', { class: 'key small', onclick: () => { state.connecting = null; delete state.note[p.id]; buildSettings(); } }, 'Cancel')),
    hint('The key is stored encrypted on this computer.'));
}

async function useModels(p, models) {
  state.models[p.id] = models;
  const current = state.settings.models?.[p.id];
  if (models.length && !models.includes(current)) {
    const pick = models.includes(p.fallback) ? p.fallback : models.find((m) => /mini|small|flash|fast|instant|haiku/i.test(m)) || models[0];
    state.settings = await api.settings.set('models', { ...state.settings.models, [p.id]: pick });
  }
}

async function makeDefault(p) {
  await api.settings.set('provider', p.id);
  state.settings = await api.settings.set('connection', 'api');
}

function providerCard(p) {
  const s = state.settings;
  const isDefault = s.connection === 'api' && s.provider === p.id;
  const model = s.models?.[p.id] || p.fallback;
  const parts = [];
  if (state.connecting === p.id) parts.push(keyForm(p, `Change key for ${p.name}`, 'Save', false));
  else if (state.removing === p.id) {
    parts.push(hint(`Remove ${p.name}? Its key is deleted from this computer.`),
      h('div', { class: 'row' },
        h('button', { class: 'key small', onclick: () => { state.removing = null; buildSettings(); } }, 'Keep it'),
        h('button', { class: 'key small danger', onclick: async () => {
          const result = await api.keys.remove(p.id);
          if (p.id === 'custom') { state.address = ''; state.settings = await api.settings.set('baseUrl', ''); }
          state.removing = null;
          if (!result.ok) state.note[p.id] = result.error;
          await loadKeys();
          buildSettings();
        } }, 'Remove')));
  } else {
    parts.push(h('button', { class: 'picker', 'aria-label': `${p.name} model`, onclick: async () => {
      state.picking = state.picking === p.id ? null : p.id;
      buildSettings();
      if (state.picking && !state.models[p.id]?.length) {
        const list = await api.models(p.id);
        if (list.ok) state.models[p.id] = list.models; else state.note[p.id] = list.error;
        if (state.page === 'settings') buildSettings();
      }
    } }, h('span', {}, model || 'No model picked'), icon('chevron')));
    if (state.picking === p.id) {
      const pick = async (name) => { state.picking = null; await set('models', { ...state.settings.models, [p.id]: name }); };
      // The name can always be typed, also when the list can't be fetched.
      const typed = h('input', { type: 'text', placeholder: 'Or type a model name', 'aria-label': 'Model name', spellcheck: 'false',
        onkeydown: (e) => { if (e.key === 'Enter' && e.target.value.trim()) pick(e.target.value.trim()); } });
      parts.push(state.models[p.id]?.length > 0 && h('div', { class: 'models' }, state.models[p.id].map((m) => h('button', { class: m === model ? 'on' : '', title: m, onclick: () => pick(m) }, m))),
        h('label', { class: 'field' }, typed));
    }
    parts.push(h('div', { class: 'row' },
      !isDefault && h('button', { class: 'key small', onclick: async () => { await makeDefault(p); buildSettings(); } }, 'Make default'),
      h('button', { class: 'key small', onclick: () => { state.connecting = p.id; state.removing = state.picking = null; buildSettings(); } }, 'Change key'),
      h('button', { class: 'key small danger', onclick: () => { state.removing = p.id; buildSettings(); } }, 'Remove')),
      state.note[p.id] && hint(state.note[p.id], true));
  }
  return h('div', { class: 'card prov' },
    h('div', { class: 'top' }, logo(p), h('div', { class: 'names' }, h('b', {}, p.name),
      isDefault ? h('small', { class: 'default' }, 'Default') : h('small', {}, p.id === 'custom' ? String(s.baseUrl || '').replace(/^https?:\/\//, '') : 'Key saved'))),
    parts);
}

async function loadKeys() {
  const have = await Promise.all(PROVIDERS.map((p) => api.keys.has(p.id)));
  state.saved = new Set(PROVIDERS.filter((_, i) => have[i]).map((p) => p.id));
}

// ---------- Opening, closing and what arrives ----------

function renderAll() {
  safely('pill', renderPill);
  safely('under the pill', renderAskBox);
  if (state.page === 'chat') { renderTranscript(); safely('send button', renderSend); } else safely('question in Settings', renderSettingsAsk);
  checkAsk();
}

/** A waiting question shows in Settings too, without touching what is being typed there. */
let settingsAsk;
function renderSettingsAsk() { if (state.page === 'settings') settingsAsk?.replaceChildren(...(state.ask ? [question()] : [])); }

// ---------- A waiting question can always be seen ----------

// What happened last, with times, for the test's log. Only names, never what a question or a chat says.
const past = [];
function note(what, more = '') { past.push(`${Math.round(performance.now())} ${what}${more === '' ? '' : ` ${more}`}`); if (past.length > 60) past.shift(); }
/** Draws one part. A fault in it is written down and takes nothing else away, least of all a waiting question. */
function safely(where, draw, otherwise) {
  try { return draw(); } catch (error) {
    note('failed', `${where}: ${error?.name || 'error'}`);
    console.error(`Drawing the ${where} failed:`, error);
    return otherwise?.();
  }
}
/** Counts what changes the question, so that a late answer about it is not taken for news. */
let asks = 0;
const TURN = 1500; // opening and closing take less, and the question may be out of sight for that long
let turning = 0, mending = false, askTimer;
const moves = (el) => el.getAnimations().some((a) => a.playState === 'running');
/** The element and everything around it, from the outside in. */
const around = (el) => { const list = []; for (let n = el; n; n = n.parentElement) list.unshift(n); return list; };
/** Clear on purpose or by a fault; not one that is only just fading in. */
const clear = (el) => Number(getComputedStyle(el).opacity) === 0 && !moves(el);
const shows = (el) => el.getClientRects().length > 0 && getComputedStyle(el).visibility === 'visible' && !around(el).some(clear);
/** Drawn, but a click in its middle would not reach it. Outside the real window, or scrolled out of sight, nobody can tell. */
function dead(el) {
  const holders = [el.closest('.question'), el.closest('#scroll, .body, #ask-box')].filter(Boolean).map((n) => n.getBoundingClientRect());
  const r = el.getBoundingClientRect(), x = r.x + r.width / 2, y = r.y + r.height / 2;
  if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return false;
  if (holders.some((h) => x < h.x || y < h.y || x > h.x + h.width || y > h.y + h.height)) return false;
  return !el.contains(document.elementFromPoint(x, y));
}
/** The No of a question, the first of its buttons. A menu or the box about deleting a chat may lie over it, on purpose. */
const deadNo = (box) => !state.deleting && !state.menu && dead(box.querySelector('button'));
/** A question that can be seen and answered. While the window opens or closes nothing takes clicks yet, so then only seeing counts. */
const inSight = (box) => shows(box) && (turning > 0 || !deadNo(box));

/** What has to be seen now that the window is open or closed. Also deeper parts, as each could keep an old value. */
const shownParts = () => (state.open ? [win, $('inside'), side, main, ...(state.page === 'chat' && input ? [input] : [])]
  : [$('logo'), $('pill'), ...($('ask-box').firstChild ? [$('ask-box')] : [])]);
/** What has to take a click in its middle. Menus and boxes of the window lie inside #inside, so they are no miss. */
const pressedParts = () => (state.open ? [$('inside')] : [$('logo'), $('pill')]);
const nameOf = (el) => (el === input ? 'message box' : `#${el.id}`);
function hiddenParts() {
  const names = shownParts().filter((el) => !shows(el)).map((el) => `${nameOf(el)} hidden`);
  for (const el of pressedParts()) if (shows(el) && dead(el)) names.push(`${nameOf(el)} can't be pressed`);
  if (state.open && !main.firstChild) names.push('nothing in the window');
  if (state.ask) {
    const box = askBoxes()[0];
    if (!box) names.push('question missing'); else if (!shows(box)) names.push('question hidden'); else if (deadNo(box)) names.push("No can't be pressed");
  }
  return names;
}
/** What unhide() has set on elements. Taken away when the window next opens or closes. */
let forced = [];
function unhide(el) {
  for (const n of around(el)) {
    const force = (name, value) => { n.style.setProperty(name, value); forced.push([n, name]); note('unhidden', `${n.id || n.className} ${name}`); };
    if (getComputedStyle(n).visibility !== 'visible') force('visibility', 'visible');
    if (clear(n)) force('opacity', '1');
    if (getComputedStyle(n).clipPath !== 'none') force('clip-path', 'none');
    if (n === el && getComputedStyle(n).pointerEvents === 'none') force('pointer-events', 'auto');
  }
}
function unhideAll() { for (const el of [...shownParts(), ...askBoxes().flatMap((box) => [box, box.querySelector('button')])]) unhide(el); }
function unforce() { for (const [el, name] of forced) el.style.removeProperty(name); forced = []; }
/** How the last opening or closing ended, before anything was repaired. The test counts these. */
let turned = null, mends = 0;
function checkTurn(mine, before) {
  const missing = safely('look at the window', hiddenParts) || [];
  turned = { round: mine, open: state.open, missing, mended: mends > before };
  if (!missing.length) return;
  note('HIDDEN', missing.join(', '));
  // First what may have been left on, or it would go on stopping keys and clicks.
  win.classList.remove('waiting');
  closed.classList.remove('blank', 'moving');
  closed.classList.toggle('away', state.open);
  safely('window', unhideAll);
  if (hiddenParts().length) safely('window again', mend);
}
/** The boxes of the waiting question; not the one about deleting a chat. */
const askBoxes = () => [...document.querySelectorAll('.question')].filter((el) => !el.closest('.veil'));

/** While Bubble waits for an answer, exactly one question is in sight. If not, it is drawn again, and a yes counts only
    from when it can be seen. */
function checkAsk() {
  if (mending) return;
  clearTimeout(askTimer);
  // An answered or older one that a fault left standing: its buttons would do nothing.
  for (const el of askBoxes()) if (!state.ask || el.ask !== state.ask) el.remove();
  if (!state.ask) { state.askHidden = false; return; }
  let boxes = askBoxes(), seen = boxes.filter(inSight).length;
  const wait = turning ? turning + TURN - performance.now() : 0;
  if (wait <= 0 && (boxes.length !== 1 || seen !== 1)) {
    note('mend', `${boxes.length} boxes, ${seen} seen, window ${win.hidden ? 'hidden' : win.className || 'shown'}, bubble ${closed.className || 'shown'}`);
    state.askHidden = true;
    mending = true;
    try {
      safely('window again', mend);
      boxes = askBoxes();
      if (boxes.length !== 1) { safely('question alone', askAlone); boxes = askBoxes(); }
      safely('question', unhideAll);
    } finally { mending = false; }
    seen = boxes.filter(inSight).length;
  }
  if (!seen) state.askHidden = true;
  else if (state.askHidden) { state.askHidden = false; state.askShown = performance.now(); note('ask in sight'); }
  if (wait > 0 || seen !== 1) askTimer = setTimeout(checkAsk, wait > 0 ? wait + 20 : 1000);
}

/** Ends an opening or closing that got stuck, and draws the place where the question belongs. */
function mend() {
  mends++;
  halt();
  win.classList.remove('waiting');
  win.hidden = !state.open;
  sizeWindow();
  layClosed();
  closed.classList.remove('moving', 'blank', 'away');
  closed.classList.toggle('away', state.open);
  Saturn.move(state.open ? mini() : $('logo'));
  Saturn.show(true);
  if (state.open) showPage(state.page || 'chat'); else main.replaceChildren();
  renderAll();
  if (state.open && state.page === 'chat') renderTranscript(true);
  unhideAll();
}

/** The question and nothing else, when the place it belongs to can't be drawn. */
function askAlone() {
  note('question alone');
  for (const el of askBoxes()) el.remove();
  if (!state.open) return $('ask-box').replaceChildren(question());
  const place = state.page === 'chat' && scroller?.isConnected ? scroller : main;
  place.replaceChildren(h('div', { class: 'column' }, h('div', { class: 'footer' }, question())));
}

/** Asks the main program which question is open, so that a lost message can't leave Bubble waiting. */
async function askAgain() {
  if (still || !api.asked) return;
  const before = asks, ask = await api.asked().catch(() => undefined);
  if (ask === undefined || before !== asks) return;
  if (ask ? state.ask?.question === ask.question && state.ask.detail === ask.detail : !state.ask) return;
  note('ask found again', ask ? 'open' : 'none');
  showAsk(ask);
}

function showAsk(ask) {
  asks++;
  state.ask = ask || null;
  state.askShown = performance.now();
  if (state.open && state.ask && state.page !== 'chat') safely('chat page', () => showPage('chat'));
  renderAll();
  if (state.page === 'chat') renderTranscript(true);
}

// The bubble turns into the window and back in one motion, as on the Mac. The real window can only jump to a new size,
// so it does that while nothing is drawn for a blink, and the motion plays inside the big one.
const calm = matchMedia('(prefers-reduced-motion: reduce)');
let round = 0, playing = [];
const box = (el) => { const r = el.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; };
const pause = (ms) => new Promise((done) => setTimeout(done, ms));
/** After the next picture is on the screen; not for long where nothing is drawn. */
const drawn = () => Promise.race([new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))), pause(100)]);
const resized = (fits) => new Promise((done) => {
  if (fits()) return done();
  const end = () => { clearTimeout(timer); removeEventListener('resize', check); done(); };
  const check = () => { if (fits()) end(); };
  const timer = setTimeout(end, 400);
  addEventListener('resize', check);
});
/** Several motions at once. Each keeps its last picture until halt(), so nothing jumps back in between. */
function play(list) {
  playing = list.map(([el, frames, options]) => el.animate(frames, { duration: Motion.MORPH, fill: 'both', ...options }));
  return Promise.race([Promise.all(playing.map((a) => a.finished)).catch(() => {}), pause(Motion.MORPH + 400)]);
}
function halt() { for (const a of playing) a.cancel(); playing = []; }
/** Lays the closed bubble over the big window, exactly where it was on the screen; without a spot, back in its own window. */
function layClosed(spot) {
  for (const [name, value] of Object.entries({ left: spot?.x, top: spot?.y, width: spot?.w, height: spot?.h })) closed.style[name] = spot ? `${value}px` : '';
  closed.style.right = closed.style.bottom = spot ? 'auto' : '';
}
function sizeWindow(spot) {
  win.style.width = spot ? `${spot.width}px` : '';
  win.style.height = spot ? `${spot.height}px` : '';
}
const mini = () => side.querySelector('.mini');
/** The logo's place in the window's corner, whether or not the logo is there now. */
const corner = () => { const m = box(mini()); return { x: m.x + 18, y: m.y + 17, w: 0, h: 0 }; };

async function setOpen({ open, round: theirs, spot }) {
  const mine = ++round, before = mends;
  unforce();
  state.open = open;
  turning = performance.now();
  note(open ? 'open' : 'close', mine);
  try {
    await (open ? opening : closing)(spot, () => api.ready(theirs), () => mine === round);
  } catch (error) {
    note('failed', `${open ? 'opening' : 'closing'}: ${error?.name || 'error'}`);
    // Not left half open: the window shows as it should be, only without the motion.
    if (mine === round) { safely('window again', mend); api.ready(theirs); }
    throw error; // so that it is reported as well
  } finally {
    if (mine === round) {
      note(open ? 'opened' : 'closed', mine);
      checkTurn(mine, before);
      turning = 0;
      checkAsk();
      clearTimeout(askTimer);
      if (state.ask) askTimer = setTimeout(checkAsk, 300);
    }
  }
}

async function opening(spot, ready, current) {
  halt();
  // All of the window is made first, unseen, while the bubble is still there.
  $('ask-box').replaceChildren();
  askAgain();
  sizeWindow(spot);
  win.classList.add('waiting');
  win.hidden = false;
  showPage(state.page || 'chat');
  showAnswer('');
  renderSideTimers();
  loadVoice();
  if (state.settings.platform === 'linux') api.lacks().then((s) => { state.settings = s; if (state.page === 'settings' && state.settingsPage === 'permissions') buildSettings(); }).catch(() => {});
  const loaded = Promise.all([loadChats(), loadKeys(), api.settings.get().then((s) => { state.settings = s; })]);

  closed.classList.add('blank');
  await drawn();
  if (!current()) return;
  ready();
  await resized(() => innerWidth >= spot.width - 1 && innerHeight >= spot.height - 1);
  if (!current()) return;
  layClosed(spot);
  Saturn.move($('logo'));
  Saturn.show(true);
  closed.classList.remove('away', 'blank');
  closed.classList.add('moving');
  win.classList.remove('waiting');
  checkAsk();
  if (state.page === 'chat') input?.focus();
  if (!still) await play(calm.matches ? [
    [win, { opacity: [0, 1] }, { duration: 180, easing: 'ease-out' }],
    [closed, { opacity: [1, 0] }, { duration: 80, easing: 'ease-out' }],
  ] : morph(false));
  if (!current()) return;
  closed.classList.add('away');
  closed.classList.remove('moving');
  Saturn.move(mini());
  halt();
  sizeWindow();

  // What was read meanwhile goes in now, so that building it doesn't disturb the motion.
  await loaded.catch(() => {});
  if (!state.chat && state.chats[0]) state.chat = await api.chats.get(state.chats[0].id);
  if (!current()) return;
  renderChats();
  if (state.page === 'chat') renderTranscript(true); else buildSettings();
}

async function closing(spot, ready, current) {
  halt();
  state.menu = state.renaming = state.deleting = state.connecting = null;
  renderMenu();
  renderOverlay();
  const seen = !win.hidden && !win.classList.contains('waiting');
  if (seen) {
    sizeWindow(spot);
    layClosed(spot);
    Saturn.move($('logo'));
    closed.classList.remove('away', 'blank');
    closed.classList.add('moving');
    // Moved by hand, the bubble's place can lie outside the window; then it only fades.
    const outside = spot.x + spot.w / 2 < 0 || spot.x + spot.w / 2 > spot.width || spot.y < -40 || spot.y > spot.height - 60;
    if (!still) await play(calm.matches || outside ? [
      [win, { opacity: [1, 0] }, { duration: 150, easing: 'ease-out' }],
      [closed, { opacity: [0, 1] }, { duration: 150, easing: 'ease-out' }],
    ] : morph(true));
    if (!current()) return;
  }
  win.hidden = true;
  win.classList.remove('waiting');
  main.replaceChildren();
  input = sendButton = micButton = null;
  closed.classList.add('blank');
  halt();
  await drawn();
  if (!current()) return;
  ready();
  await resized(() => innerWidth < 500);
  if (!current()) return;
  layClosed();
  sizeWindow();
  closed.classList.remove('moving', 'blank', 'away');
  Saturn.move($('logo'));
  Saturn.show(true);
  renderAskBox();
}

/** Growing out of the pill, or `back` into it. The pill, the glass, what is in it and the logo, as in BubbleView.swift. */
function morph(back) {
  const logo = $('logo'), pill = box($('pill')), all = box(win), spot = { x: logo.offsetLeft + box(closed).x, y: logo.offsetTop + box(closed).y, w: logo.offsetWidth, h: logo.offsetHeight };
  const { glass, inside } = Motion.frames(back ? all : pill, back ? pill : all, all);
  const way = [{ transform: 'translate(0px, 0px) scale(1)' }, { transform: Motion.flight(spot, corner(), 0.55) }], light = [{ opacity: 1 }, { opacity: 0 }];
  if (back) { way.reverse(); light.reverse(); }
  return [
    [win, glass, {}],
    [$('inside'), inside, {}],
    [$('inside'), { opacity: back ? [1, 0] : [0, 1] }, back ? { duration: 150, easing: 'ease-out' } : { duration: 160, delay: 30, easing: 'ease-out' }],
    [$('pill'), { opacity: back ? [0, 1] : [1, 0] }, back ? { duration: 140, delay: 110, easing: 'ease-out' } : { duration: 80, easing: 'ease-out' }],
    [logo, way, { easing: Motion.ease }],
    [Saturn.glow(), light, { easing: Motion.ease }],
  ];
}

// No key does anything in a window that can't be seen yet, and nothing in it takes the keyboard.
addEventListener('keydown', (e) => { if (win.classList.contains('waiting')) { e.preventDefault(); e.stopImmediatePropagation(); } }, true);
win.addEventListener('focusin', (e) => { if (win.classList.contains('waiting')) e.target.blur(); });
addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || !state.open) return;
  if (state.listening) { Ear()?.drop?.(); state.heard = ''; }
  else if (state.deleting) { state.deleting = null; renderOverlay(); }
  else if (state.menu) { state.menu = null; renderChats(); }
  else if (state.ask) { state.ask = null; asks++; api.answer('no'); renderAll(); }
  else if (state.busy) stopWork();
  else if (state.search) { state.search = ''; win.querySelector('.field input').value = ''; renderChats(); }
  else api.close();
});
addEventListener('pointerdown', (e) => {
  if (state.menu && !e.target.closest('.popup, .tools')) { state.menu = null; renderChats(); }
});

api.on('open', setOpen);
api.on('busy', async (busy) => {
  const was = state.busy;
  state.busy = !!busy;
  note('busy', !!busy);
  if (busy) { if (!was) { state.steps = []; state.busyChat ||= state.chat?.id; } }
  else {
    state.ask = null;
    asks++;
    state.steps = state.steps.map((s) => (s.state === 'running' ? { ...s, state: 'stopped' } : s));
    state.busyChat = null;
    renderPill(); // Stop goes at once, whatever the disk does
    renderSend();
    // What the store kept is the truth.
    try {
      await loadChats();
      const fresh = state.chat && await api.chats.get(state.chat.id);
      // Another chat may have been opened meanwhile.
      if (fresh && fresh.id === state.chat?.id && messagesOf(fresh).length >= messagesOf(state.chat).length) state.chat = fresh;
    } catch { /* what is shown stays */ }
    if (state.open) renderChats();
  }
  if (!busy && was && !state.open) {
    const reply = messagesOf(state.chat).at(-1);
    if (state.error || (reply && !fromUser(reply))) showAnswer(state.error || textOf(reply));
  }
  renderAll();
  if (!busy) readAloud();
});
/** The answer to something that was said out loud, read out when the work is done. */
function readAloud() {
  const id = state.spokenChat;
  state.spokenChat = null;
  if (!id || state.chat?.id !== id || state.settings.speak === false || !Ear()?.canSpeak) return;
  const reply = messagesOf(state.chat).at(-1);
  if (reply && !fromUser(reply) && textOf(reply)) Ear().say(textOf(reply));
}
api.on('voice', (status) => {
  state.voice = status;
  if (state.page === 'settings' && state.open && state.settingsPage === 'voice') buildSettings();
});
api.on('timers', setTimers);
api.on('timer-done', () => api.timers?.list().then(setTimers).catch(() => {}));
api.on('settings', (settings) => { if (settings) { state.settings = settings; if (state.page === 'settings' && state.open) buildSettings(); } });
api.on('message', ({ chatId, message }) => {
  if (state.chat?.id !== chatId || !message) return;
  const list = (state.chat.messages ||= []);
  let i = message.id ? list.findIndex((m) => m.id === message.id) : -1;
  const last = list[list.length - 1];
  if (i < 0 && fromUser(message)) i = list.findIndex((m) => m.local && textOf(m) === textOf(message));
  // The same reply, grown longer.
  if (i < 0 && !message.id && last && !fromUser(message) && !fromUser(last) && textOf(message).startsWith(textOf(last))) i = list.length - 1;
  if (i < 0) list.push({ ...message }); else list[i] = { ...message };
  renderTranscript();
});
api.on('step', ({ chatId, id, text, state: how }) => {
  if (chatId && state.busyChat && chatId !== state.busyChat) return;
  state.busyChat ||= chatId;
  const same = state.steps.find((s) => (id ? s.id === id : s.text === text && s.state === 'running'));
  if (same) same.state = how; else state.steps.push({ id, text, state: how });
  renderPill();
  renderTranscript();
});
api.on('ask', (ask) => { note('ask', ask ? 'open' : 'none'); showAsk(ask); });
api.on('error', (text) => {
  state.error = String(text || '');
  if (!state.open) showAnswer(state.error);
  renderTranscript(true);
});

build();
renderPill();
askAgain();
api.timers?.list().then(setTimers).catch(() => {});
Promise.all([api.version(), api.settings.get()]).then(([version, settings]) => {
  state.version = version;
  state.settings = settings;
  state.tab = settings.connection;
  // Said at the start, not only when something fails.
  if (settings.platform === 'linux') api.lacks().then((s) => { state.settings = s; if (s.cannot && !state.open) showAnswer(s.cannot); }).catch(() => {});
});

// Made-up content for the development pictures. Nothing here is saved.
if (still) {
  window.demo = async (view) => {
    await new Promise((r) => setTimeout(r, 200));
    if (view === 'hover') closed.classList.add('hover');
    if (view.startsWith('closed-')) { await api.close(); await new Promise((r) => setTimeout(r, 350)); }
    if (view === 'closed-listening' || view === 'listening') {
      state.listening = true;
      state.heard = 'Open YouTube and find calm piano music';
      document.documentElement.style.setProperty('--level', '.6');
      if (view === 'listening') { state.saved = new Set(['anthropic']); renderTranscript(); }
      renderVoice();
    }
    if (view === 'closed-timers' || view === 'timers') setTimers([{ id: '1', label: 'Tea', ends: Date.now() + 184000 }, { id: '2', label: 'Call Sam <b>back</b>', ends: Date.now() + 4000000 }]);
    if (view === 'voice' || view === 'voice-download') {
      state.settingsPage = 'voice';
      showPage('settings');
      await new Promise((r) => setTimeout(r, 300));
      state.voice = { ready: false, model: false, downloading: view === 'voice-download', progress: 0.42, size: '1.6 GB', why: 'The speech model is not on this computer yet.' };
      buildSettings();
    }
    if (view === 'ask') {
      state.ask = { question: 'Let Bubble control your computer?', detail: 'Bubble will click and type for you in any app or website. Press Stop to stop it.', kind: 'control', always: true };
      state.busy = true;
      renderAll();
    }
    if (view === 'send') { // The real wires, with no key saved.
      await newChat();
      input.value = 'Hello there';
      await send();
    }
    if (view === 'close') { await api.close(); }
    if (view === 'chat') {
      const now = Date.now();
      state.chats = [
        { id: 'a', title: 'Find calm piano music', updated: now, messages: [] },
        { id: 'b', title: 'Reply to Sam about Friday', updated: now - 90000000, messages: [], pinned: true },
        { id: 'c', title: 'How full is my disk?', updated: now - 300000000, messages: [] },
      ];
      state.chat = { ...state.chats[0], messages: [
        { fromUser: true, text: 'Open YouTube and find calm piano music', sent: now },
        { fromUser: false, text: 'Done. I opened **YouTube** and searched for it.\n\n- The first video is one hour long\n- Say `play` and I will start it', seconds: 6.4, steps: [{ text: 'Opening youtube.com', state: 'done' }, { text: 'Clicking “Search”', state: 'done' }] },
      ] };
      state.saved = new Set(['anthropic']);
      renderChats();
      renderTranscript(true);
    }
    if (view.startsWith('ai') || view === 'general' || view === 'permissions') {
      state.saved = new Set(['anthropic', 'openai']);
      state.settingsPage = view.startsWith('ai') ? 'ai' : view;
      showPage('settings');
      if (view === 'ai-connect') { state.connecting = 'groq'; buildSettings(); }
      main.querySelector('.keyform')?.scrollIntoView({ block: 'center' });
    }
  };
}
