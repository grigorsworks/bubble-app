// Fills one note. Words go in as text, never as HTML, and the page itself has no scripts.
const { ipcRenderer } = require('electron');

let ticking = null, lastSize = '';

function measure() {
  const box = document.getElementById('note').getBoundingClientRect();
  const width = Math.ceil(box.width) + 24, height = Math.ceil(box.height) + 24; // room for the shadow
  if (`${width},${height}` === lastSize) return;
  lastSize = `${width},${height}`;
  ipcRenderer.send('note:size', width, height);
}

const two = (n) => String(n).padStart(2, '0');
function left(ms) {
  const s = Math.max(0, Math.ceil(ms / 1000));
  return s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
}

/** Two soft bell notes, made here, so no sound file is needed. */
function chime() {
  try {
    const audio = new AudioContext();
    for (const [pitch, at] of [[880, 0], [1318.5, 0.18], [880, 1], [1318.5, 1.18]]) {
      const tone = audio.createOscillator(), loud = audio.createGain(), start = audio.currentTime + 0.05 + at;
      tone.frequency.value = pitch;
      loud.gain.setValueAtTime(0.0001, start);
      loud.gain.exponentialRampToValueAtTime(0.25, start + 0.015);
      loud.gain.exponentialRampToValueAtTime(0.0001, start + 0.9);
      tone.connect(loud).connect(audio.destination);
      tone.start(start);
      tone.stop(start + 1);
    }
  } catch { /* no sound on this computer */ }
}

ipcRenderer.on('note', (_event, data) => {
  const note = document.getElementById('note');
  clearInterval(ticking);
  if (data.timers) {
    note.className = 'clock';
    const draw = () => {
      note.textContent = '⏱ ' + data.timers.map((t) => {
        const ms = t.ends - Date.now();
        // A reminder far off shows its time of day; the last ten minutes count down.
        const time = t.reminder && ms > 600000 ? new Date(t.ends).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : left(ms);
        return t.label ? `${t.label} ${time}` : time;
      }).join('   ·   ');
      measure();
    };
    draw();
    ticking = setInterval(draw, 500);
    return;
  }
  note.textContent = data.text;
  note.style.fontSize = `${13 * data.size}px`;
  if (data.color) {
    const n = parseInt(data.color.slice(1), 16);
    const light = (0.299 * (n >> 16) + 0.587 * (n >> 8 & 255) + 0.114 * (n & 255)) / 255;
    note.style.background = data.color;
    note.style.borderColor = 'transparent';
    note.style.color = light > 0.6 ? '#141414' : '#ffffff';
  }
  // Wrapped lines leave a gap at the right: the note takes the width of its longest line.
  const text = document.createRange();
  text.selectNodeContents(note);
  const box = getComputedStyle(note), sides = ['paddingLeft', 'paddingRight', 'borderLeftWidth', 'borderRightWidth'].reduce((sum, k) => sum + parseFloat(box[k]), 0);
  note.style.width = `${Math.ceil(text.getBoundingClientRect().width + sides) + 1}px`;
  measure();
  if (data.chime) chime();
});
