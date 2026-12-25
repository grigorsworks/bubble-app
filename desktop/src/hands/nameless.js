'use strict';
// Finds out what something without a name in a web page is, right before it is pressed: its names in the page's code, the
// address behind it and the words drawn on it. The picture stays on this computer. What is found is judged in risk.js.
//
// A backend may give: about(n) -> {code, link, whole} (whole: false when there was no time for all of it)
//   and drawnOn({x,y,w,h}, secrets) -> the words in the picture of that place, one line each.

const risk = require('./risk');

const LIMIT = 4000; // the first picture on Linux also has to start the reader
const appOf = (snap) => ({ name: snap.app || '', exe: snap.exe || '' });

/** Something of a web page that shows no name and is no field. */
function applies(snap, raw) {
  if (!raw || raw.role === 'ocr' || raw.offscreen || !(raw.w > 0 && raw.h > 0)) return false;
  const e = risk.element(raw, appOf(snap));
  return e.inWeb && !e.secret && !['field', 'titled'].includes(e.kind) && !/^document/.test(e.role) && risk.nameless(e.label);
}

/** As large as a button. A game's board or a photo is not read before every click; what says it is a button may be larger. */
function buttonSized(raw, app = {}) {
  const real = ['button', 'link'].includes(risk.element(raw, app).kind);
  return raw.w >= 14 && raw.h >= 12 && raw.w <= (real ? 600 : 420) && raw.h <= (real ? 450 : 200);
}

/** A password or card field that has the keyboard, has no known place, or is close by: then no picture is taken. */
function secretNear(snap, raw) {
  const app = appOf(snap), room = 40;
  return snap.elements.some((s) => risk.element(s, app).secret && !s.offscreen && (s.focused || !(s.w > 0 && s.h > 0)
    || (s.x < raw.x + raw.w + room && s.x + s.w > raw.x - room && s.y < raw.y + raw.h + room && s.y + s.h > raw.y - room)));
}

/** Puts a new answer beside the old one: a slow answer later never makes a clue go away. */
function joined(old, next, sign) {
  if (!next || old === next || old.split(sign).includes(next) || old.endsWith(sign + next)) return old;
  return old ? (next + sign + old).slice(0, 2000) : next;
}

const keyOf = (snap, e) => JSON.stringify([snap.windowId || snap.pid, e.role, e.label, e.hint || '', e.x, e.y, e.w, e.h]);

function createClues({ now = Date.now, limit = LIMIT } = {}) {
  const known = new Map(); // key -> {code, link, drawn, whole, asked, looked, at}

  function entry(key) {
    let c = known.get(key);
    if (!c) {
      c = { code: '', link: '', drawn: '', whole: false, asked: 0, looked: 0, at: now() };
      known.set(key, c);
      if (known.size > 60) known.delete(known.keys().next().value);
    }
    return c;
  }
  function learn(c, { code = '', link = '', drawn = '' }) {
    c.code = joined(c.code, String(code || '').slice(0, 1000), ' | ');
    c.link = joined(c.link, String(link || '').slice(0, 2000), '\n');
    c.drawn = joined(c.drawn, String(drawn || '').slice(0, 400), '\n');
    c.at = now();
  }

  /** Writes what is known onto the elements of a reading. It never takes anything away. */
  function mark(snap) {
    for (const [key, c] of known) if (now() - c.at > 120000) known.delete(key);
    if (known.size && snap) {
      for (const e of snap.elements) {
        const c = applies(snap, e) && known.get(keyOf(snap, e));
        if (c) for (const part of ['code', 'link', 'drawn']) e[part] = joined(e[part] || '', c[part], part === 'code' ? ' | ' : '\n');
      }
    }
    return snap;
  }

  /** Looks closer at one element of the newest reading. True when it took time, so the screen has to be read again. */
  async function study(b, snap, e, same = null) {
    if (!applies(snap, e)) return false;
    const c = entry(keyOf(snap, e));
    if (same) known.set(keyOf(same.snap, same.e), c); // the same thing in an older reading
    let took = false;
    if (b.about && now() - c.asked > (c.whole ? 10000 : 1000)) {
      took = true;
      const said = await b.about(e.n).catch(() => null);
      c.asked = now();
      if (said) { learn(c, said); c.whole = said.whole !== false; }
    }
    if (b.drawnOn && buttonSized(e, appOf(snap)) && !secretNear(snap, e) && now() - c.looked > (c.drawn ? 120000 : 10000)) {
      took = true;
      // What comes too late for this press still counts for the next one.
      const job = Promise.resolve().then(() => b.drawnOn({ x: e.x, y: e.y, w: e.w, h: e.h })).then((drawn) => learn(c, { drawn }), () => {});
      let timer;
      await Promise.race([job, new Promise((r) => { timer = setTimeout(r, limit); })]);
      clearTimeout(timer);
      c.looked = now();
    }
    return took;
  }

  return { mark, study };
}

module.exports = { applies, buttonSized, secretNear, joined, createClues };
