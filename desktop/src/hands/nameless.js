'use strict';
// Finds out what something without a name in a web page is, right before it is pressed: its names in the page's code, the
// address behind it and the words drawn on it. The picture stays on this computer. What is found is judged in risk.js.
//
// A backend may give: about(n) -> {code, link}
//   and drawnOn({x,y,w,h}, info) -> the words in the picture of that place, one line each. It may write into `info`:
//   waited (ms in line), seen and sure (how many words). An error with noTool: this computer can't do it.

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

/** What a look brought: 'words' (it found some), 'nothing' (read, nothing there), or it was NOT READ: 'time', 'error', 'no tool',
    or skipped: 'secret' (a password field is close by), 'size'. '' before any look. */
const NOT_READ = ['time', 'error', 'no tool'];
const failed = (error) => (error?.noTool ? 'no tool' : /took too long|timed? ?out|did not answer/i.test(error?.message || '') ? 'time' : 'error');

/** `log` gets one entry for each look, or for why there was none: {part, how, when, ms, …}. Never any words.
    `over` says whether Bubble's own window lies over a place. */
function createClues({ now = Date.now, limit = LIMIT, log = null, over = () => false } = {}) {
  const known = new Map(); // key -> {code, link, drawn, how: {code, drawn}, asked, looked, at}

  function entry(key) {
    let c = known.get(key);
    if (!c) {
      c = { code: '', link: '', drawn: '', how: { code: '', drawn: '' }, asked: -Infinity, looked: -Infinity, at: now() };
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
  async function study(b, snap, e, { same = null, done = new Set(), when = '' } = {}) {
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
    const place = { x: e.x, y: e.y, w: e.w, h: e.h };
    const tell = (part, how, more) => { try { log?.({ part, how, when, ...more }); } catch { /* the look goes on */ } };
    if (b.about && now() - c.asked <= FRESH) tell('code', c.how.code, { ago: now() - c.asked });
    else if (b.about) {
      took = true;
      const from = now();
      let why = '';
      const said = await Promise.resolve().then(() => b.about(e.n)).catch((error) => { why = failed(error); return null; });
      c.asked = now();
      const some = !!(said?.code || said?.link);
      c.how.code = why || (some ? 'words' : said?.whole === false ? 'time' : 'nothing');
      tell('code', c.how.code, { ms: c.asked - from, part_only: said?.whole === false });
      learn(c, snap, 'code', said?.code);
      learn(c, snap, 'link', said?.link);
    }
    const skip = !b.drawnOn ? 'no tool' : !buttonSized(e, appOf(snap)) ? 'size' : secretNear(snap, e) ? 'secret' : '';
    if (skip) tell('picture', c.how.drawn = skip, {});
    else if (now() - c.looked <= FRESH) tell('picture', c.how.drawn, { ago: now() - c.looked });
    else {
      took = true;
      const from = now(), info = {}, own = !!over(place);
      let late = false, how = 'time';
      // What comes too late for this press still counts for the next one.
      const job = Promise.resolve().then(() => b.drawnOn(place, info)).then((drawn) => {
        learn(c, snap, 'drawn', drawn);
        how = String(drawn || '').trim() ? 'words' : 'nothing';
      }, (error) => { how = failed(error); }).then(() => {
        if (!late) return;
        c.how.drawn = how;
        tell('picture', how, { ms: now() - from, late: true, own, ...info });
      });
      let timer;
      await Promise.race([job, new Promise((r) => { timer = setTimeout(r, limit); })]);
      clearTimeout(timer);
      late = how === 'time';
      c.looked = now();
      c.how.drawn = how;
      tell('picture', how, { ms: c.looked - from, own, ...info });
    }
    return took;
  }

  /** What the last look at it brought: {code, drawn}, see NOT_READ. */
  const how = (snap, e) => ({ ...known.get(keyOf(snap, e))?.how });

  return { mark, study, stale, how };
}

module.exports = { NOT_READ, applies, buttonSized, secretNear, joined, createClues };
