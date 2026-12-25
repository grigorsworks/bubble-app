// The only door between the window and the rest of Bubble. No Node in the page, only these calls.
const { contextBridge, ipcRenderer } = require('electron');

const invoke = (channel) => (...args) => ipcRenderer.invoke(channel, ...args);
const events = ['message', 'step', 'ask', 'busy', 'error', 'open', 'settings', 'voice', 'timers', 'timer-done'];

contextBridge.exposeInMainWorld('bubble', {
  chats: {
    list: invoke('chats:list'), get: invoke('chats:get'), create: invoke('chats:new'),
    remove: invoke('chats:delete'), rename: invoke('chats:rename'), pin: invoke('chats:pin'),
  },
  send: invoke('send'), stop: invoke('stop'), answer: invoke('answer'), asked: invoke('asked'),
  settings: { get: invoke('settings:get'), set: invoke('settings:set') },
  keys: { save: invoke('keys:save'), has: invoke('keys:has'), remove: invoke('keys:remove') },
  models: invoke('models:list'), lacks: invoke('lacks'),
  voice: { status: invoke('voice:status'), download: invoke('voice:download'), cancel: invoke('voice:cancel'), transcribe: invoke('voice:transcribe') },
  timers: { list: invoke('timers:list'), cancel: invoke('timers:cancel') },
  copy: invoke('copy'),
  open: invoke('window:open'), close: invoke('window:close'), quit: invoke('app:quit'), version: invoke('app:version'),
  drag: (phase) => ipcRenderer.send('window:drag', phase),
  size: (width, height) => ipcRenderer.send('window:size', width, height),
  ready: (round) => ipcRenderer.send('window:ready', round),
  page: (name) => ipcRenderer.send('window:page', name),
  link: (url) => ipcRenderer.send('link:open', url),
  on: (name, handler) => {
    if (events.includes(name)) ipcRenderer.on(name, (_event, value) => handler(value));
  },
});
