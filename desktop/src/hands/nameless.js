'use strict';
// Finds out what something without a name in a web page is, right before it is pressed: its names in the page's code, the
// address behind it and the words drawn on it. The picture stays on this computer. What is found is judged in risk.js.
//
// A backend may give: about(n) -> {code, link}
//   and drawnOn({x,y,w,h}, secrets) -> the words in the picture of that place, one line each.

const risk = require('./risk');

/** Only a look this short ago still counts: the one before the question, when the press follows at once. */
const FRESH = 2000;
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

/** The newest answer, and from older ones only what points to paying. So a slow answer never makes such a clue go away, and
    an old “next” never speaks for a new button at the same place. */
function joined(old, next, sign, pays) {
  const now = next.split(sign).filter(Boolean), then = old.split(sign).filter(Boolean);
  // “Buy” and “now” on two lines say it only together.
  const kept = then.some(pays) ? then.filter(pays) : pays(old) ? then : [];
  return [...now, ...kept.filter((x) => !now.includes(x))].join(sign).slice(0, 2000);
}
const paysIn = (part, snap) => (x) => risk.pointsToPaying({ kind: 'button', role: 'button', label: '', hint: '', code: '', link: '', drawn: '', inWeb: true, [part]: x }, { app: appOf(snap), window: String(snap.window || '') });

const keyOf = (snap, e) => JSON.stringify([snap.windowId || snap.pid, e.role, e.label, e.hint || '', e.x, e.y, e.w, e.h]);

function createClues({ now = Date.now, limit = LIMIT } = {}) {
  const known = new Map(); // key -> {code, link, drawn, asked, looked, at}

  function entry(key) {
    let c = known.get(key);
    if (!c) {
      c = { code: '', link: '', drawn: '', asked: -Infinity, looked: -Infinity, at: now() };
      known.set(key, c);
      if (known.size > 60) known.delete(known.keys().next().value);
    }
    return c;
  }
  function learn(c, snap, part, text) {
    c[part] = joined(c[part], String(text || '').slice(0, part === 'code' ? 1000 : part === 'link' ? 2000 : 400), part === 'code' ? ' | ' : '\n', paysIn(part, snap));
    c.at = now();
  }

  /** Bubble is about to press something: what was seen until now may be another page in a moment. */
  function stale() { for (const c of known.values()) c.asked = c.looked = -Infinity; }

  /** Writes what is known onto the elements of a reading. */
  function mark(snap) {
    for (const [key, c] of known) if (now() - c.at > 120000) known.delete(key);
    if (known.size && snap) {
      for (const e of snap.elements) {
        const c = applies(snap, e) && known.get(keyOf(snap, e));
        if (c) Object.assign(e, { code: c.code, link: c.link, drawn: c.drawn });
      }
    }
    return snap;
  }

  /** Looks closer at one element of the newest reading. True when it took time, so the screen has to be read again.
      `done`: the keys looked at for this very press. Each is looked at once, however slow the screen is to read. */
  async function study(b, snap, e, { same = null, done = new Set() } = {}) {
    if (!applies(snap, e)) return false;
    const key = keyOf(snap, e), c = entry(key);
    if (done.has(key)) return false;
    done.add(key);
    if (same) known.set(keyOf(same.snap, same.e), c); // the same thing in an older reading
    // It is asked about anyway, so there is nothing more to find out.
    if (['code', 'link', 'drawn'].some((part) => c[part] && paysIn(part, snap)(c[part]))) return false;
    // Nothing known points to paying. What isn't fresh is gone now, whatever the new look brings: it may be about another button.
    if (now() - c.asked > FRESH) c.code = c.link = '';
    if (now() - c.looked > FRESH) c.drawn = '';
    let took = false;
    if (b.about && now() - c.asked > FRESH) {
      took = true;
      const said = await b.about(e.n).catch(() => null);
      c.asked = now();
      learn(c, snap, 'code', said?.code);
      learn(c, snap, 'link', said?.link);
    }
    if (b.drawnOn && buttonSized(e, appOf(snap)) && !secretNear(snap, e) && now() - c.looked > FRESH) {
      took = true;
      // What comes too late for this press still counts for the next one.
      const job = Promise.resolve().then(() => b.drawnOn({ x: e.x, y: e.y, w: e.w, h: e.h })).then((drawn) => learn(c, snap, 'drawn', drawn), () => {});
      let timer;
      await Promise.race([job, new Promise((r) => { timer = setTimeout(r, limit); })]);
      clearTimeout(timer);
      c.looked = now();
    }
    return took;
  }

  return { mark, study, stale };
}

module.exports = { applies, buttonSized, secretNear, joined, createClues };
