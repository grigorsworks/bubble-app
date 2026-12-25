'use strict';
// Finds out what something without a name in a web page is, right before it is pressed: its names in the page's code, the
// address behind it and the words drawn on it. The picture stays on this computer. What is found is judged in risk.js.
//
// A backend may give: about(n) -> {code, link}
//   (about gets a second value on the second try: how many ms it may take; `whole` false: only a part was read)
//   and drawnOn({x,y,w,h}, info) -> the words in the picture of that place, one line each. It may write into `info`:
//   waited (ms in line), seen and sure (how many words). An error with noTool: this computer can't do it; with covered: a window lies over it, with own:
//   it is one of Bubble's.

const risk = require('./risk');

/** Only a look this short ago still counts: the one before the question, when the press follows at once. */
const FRESH = 2000;
const LIMIT = 4000; // for each of the two tries; the first picture on Linux also has to start the reader
const LONGER = 1000; // ms the page's code gets the second time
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

/** What a look brought: 'words' (it found some), 'nothing' (read, nothing there), or it was NOT READ: 'time', 'error', 'covered'
    (a window lay over it), 'part' (only half of the page's names). Skipped, and then nothing is asked: 'no tool', 'secret'
    (a password field is close by), 'size'. 'gone': the element or its window isn't there any more. '' before any look. */
const NOT_READ = ['', 'time', 'error', 'covered', 'part'];
const failed = (error) => (error?.noTool ? 'no tool' : error?.covered ? 'covered' : error?.code === 'secret' ? 'secret'
  : ['gone', 'not_front'].includes(error?.code) ? 'gone' : /took too long|timed? ?out|did not answer/i.test(error?.message || '') ? 'time' : 'error');
/** So long it counts that something couldn't be read. As long as words that point to paying, so that a yes stays a yes. */
const KEPT = 120000;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** `log` gets one entry for each look, or for why there was none: {part, how, when, ms, …}. Never any words.
*/
function createClues({ now = Date.now, limit = LIMIT, log = null } = {}) {
  const known = new Map(); // key -> {code, link, drawn, how: {code, drawn}, asked, looked, at}

  function entry(key) {
    let c = known.get(key);
    if (!c) {
      c = { code: '', link: '', drawn: '', how: { code: '', drawn: '' }, asked: -Infinity, looked: -Infinity, tried: -Infinity, missed: 0, turn: 0, place: '', mine: false, newest: { code: '', link: '', drawn: '' }, at: now() };
      known.set(key, c);
      if (known.size > 60) known.delete(known.keys().next().value);
    }
    return c;
  }
  function learn(c, snap, part, text) {
    c.newest[part] = String(text || '').slice(0, 2000); // by itself, to tell whether it is still the same thing
    c[part] = joined(c[part], String(text || '').slice(0, part === 'code' ? 1000 : part === 'link' ? 2000 : 400), part === 'code' ? ' | ' : '\n', paysIn(part, snap));
    c.at = now();
  }

  /** Bubble is about to press something: what was seen until now may be another page in a moment. */
  function stale() { for (const c of known.values()) c.asked = c.looked = c.tried = -Infinity; }

  /** Writes what is known onto the elements of a reading. */
  function mark(snap) {
    for (const [key, c] of known) if (now() - c.at > KEPT) known.delete(key);
    if (known.size && snap) {
      for (const e of snap.elements) {
        const c = applies(snap, e) && known.get(keyOf(snap, e));
        if (c) Object.assign(e, { code: c.code, link: c.link, drawn: c.drawn, newest: { ...c.newest }, unread: unread(snap, e) });
      }
    }
    return snap;
  }

  /** Looks closer at one element of the newest reading. True when it took time, so the screen has to be read again.
      It counts as not read from the start, and only a real answer changes that: words, or nothing there. Each part gets two tries.
      `done`: the keys looked at for this very press. Each is looked at once, however slow the screen is to read.
      `early`: before the question. Bubble's big window may still lie there then; it is out of the way at the press.
      `since`: when the user was asked whether it may cost money. Then it is looked at again, to see whether it is still the same. */
  async function study(b, snap, e, { same = null, done = new Set(), when = '', early = false, since = 0 } = {}) {
    if (!applies(snap, e)) return false;
    const key = keyOf(snap, e), c = entry(key);
    if (done.has(key)) return false;
    done.add(key);
    if (same) known.set(keyOf(same.snap, same.e), c); // the same thing in an older reading
    const pays = () => ['code', 'link', 'drawn'].some((part) => c[part] && paysIn(part, snap)(c[part]));
    // It is asked about anyway, so there is nothing more to find out.
    const paid = pays();
    if (paid && !since) return false;
    // Tried a moment ago with all the time there is.
    if (c.missed && now() - c.tried <= FRESH) return false;
    // Nothing known points to paying. What isn't fresh is gone now, whatever the new look brings: it may be about another button.
    const recent = (at) => now() - at <= FRESH && (!since || at > since);
    if (!paid && !recent(c.asked)) c.code = c.link = '';
    if (!paid && (!recent(c.looked) || c.place !== key)) c.drawn = '';
    let took = false, gone = false;
    const turn = ++c.turn;
    const place = { x: e.x, y: e.y, w: e.w, h: e.h }, sized = buttonSized(e, appOf(snap));
    const tell = (part, how, more) => { try { log?.({ part, how, when, ...more }); } catch { /* the look goes on */ } };
    const skip = !b.drawnOn ? 'no tool' : !sized ? 'size' : secretNear(snap, e) ? 'secret' : '';
    // A look at one place says nothing about another, also when the same thing has moved there.
    const seen = c.place === key && recent(c.looked), asked = !b.about || recent(c.asked);
    if (!asked) c.newest.code = c.newest.link = '';
    if (!seen) c.newest.drawn = '';
    // Set when Bubble's own window lies there before the question: nothing is known then, and the look right before the press decides.
    let later = c.mine = false;
    // What couldn't be read lately gets one more try, not two: it is asked about anyway.
    const before = unread(snap, e) ? c.missed : 0, tries = before ? 1 : 2;
    if (sized && (!asked || (!skip && !seen))) miss(c);

    if (asked && b.about) tell('code', c.how.code, { ago: now() - c.asked });
    for (let i = 0; !asked && i < tries; i++) {
      took = true;
      const from = now();
      let why = '';
      const said = await Promise.resolve().then(() => b.about(e.n, i ? LONGER : undefined)).catch((error) => { why = failed(error); return null; });
      const some = !!(said?.code || said?.link);
      c.how.code = why || (!said || said.whole === false ? 'part' : some ? 'words' : 'nothing');
      tell('code', c.how.code, { ms: now() - from, ...(i ? { again: true } : {}) });
      learn(c, snap, 'code', said?.code);
      learn(c, snap, 'link', said?.link);
      if (!NOT_READ.includes(c.how.code)) { if (c.how.code !== 'gone') c.asked = now(); break; }
      if (pays()) break;
    }
    gone = c.how.code === 'gone';

    if (skip) tell('picture', c.how.drawn = skip, {});
    else if (seen) tell('picture', c.how.drawn, { ago: now() - c.looked });
    else for (let i = 0; !gone && !later && i < tries && (!i || !pays()); i++) {
      took = true;
      const from = now(), info = {}, more = i ? { again: true } : {};
      let late = false, how = 'time', own = false;
      const job = Promise.resolve().then(() => b.drawnOn(place, info)).then((drawn) => {
        how = String(drawn || '').trim() ? 'words' : 'nothing';
        // What comes too late may be about another button by now. Only a sign of paying still counts.
        if (!late || paysIn('drawn', snap)(String(drawn || ''))) learn(c, snap, 'drawn', drawn);
      }, (error) => { how = failed(error); own = !!error?.own; }).then(() => {
        if (!late) return;
        if (c.turn === turn) c.how.drawn = how;
        tell('picture', how, { ms: now() - from, late: true, own, ...info });
      });
      let timer;
      await Promise.race([job, new Promise((r) => { timer = setTimeout(() => r(late = true), limit); })]);
      clearTimeout(timer);
      if (late) how = 'time';
      c.how.drawn = how;
      tell('picture', how, { ms: now() - from, own, ...more, ...info });
      if (!NOT_READ.includes(how)) { if (how !== 'gone') { c.looked = now(); c.place = key; } break; }
      later = c.mine = early && own;
      if (how === 'covered' && !i && !later) await sleep(150);
    }
    gone ||= c.how.drawn === 'gone';
    if (gone) { c.missed = before; done.delete(key); return true; } // whoever wants to press it finds out by itself
    const blank = (b.about && NOT_READ.includes(c.how.code)) || (!skip && !later && NOT_READ.includes(c.how.drawn));
    if (sized && !pays() && blank) miss(c);
    // Not looked at now says nothing about what couldn't be read before.
    else c.missed = before && !pays() && (later || skip === 'secret') ? before : 0;
    c.tried = later ? -Infinity : now(); // at the press it is looked at anew
    return took;
  }
  const miss = (c) => { c.missed = c.tried = c.at = now(); };
  /** Whether it was looked at and couldn't be read. */
  const unread = (snap, e) => { const c = known.get(keyOf(snap, e)); return !!c?.missed && now() - c.missed <= KEPT; };

  /** The same thing at a new place or with a new size, as in a button that pulses. What points to paying or couldn't be read goes
      with it; everything else counts only for the place where it was seen. True when it moved. */
  function follow(was, old, snap, e) {
    if (!applies(was, old) || !applies(snap, e) || old.role !== e.role || old.label !== e.label || (old.hint || '') !== (e.hint || '')) return false;
    const [a, b] = [keyOf(was, old), keyOf(snap, e)];
    if (a === b || Math.hypot(e.x - old.x, e.y - old.y) > 40) return false;
    const c = known.get(a);
    if (c && known.get(b) !== c) { known.set(b, c); c.asked = c.looked = c.tried = -Infinity; }
    return true;
  }
  /** There was no time to look at it, or it has moved again: not read. */
  function skip(b, snap, e, same = null) {
    if (!b.drawnOn || !applies(snap, e) || !buttonSized(e, appOf(snap)) || secretNear(snap, e)) return;
    const c = entry(keyOf(snap, e));
    if (same) known.set(keyOf(same.snap, same.e), c);
    if (!c.missed && (now() - c.looked > FRESH || c.place !== keyOf(snap, e))) miss(c);
  }

  /** Bubble's own window lay over it at the look before the question. */
  const mine = (snap, e) => !!known.get(keyOf(snap, e))?.mine;

  /** What the last look at it brought: {code, drawn}, see NOT_READ. */
  const how = (snap, e) => ({ ...known.get(keyOf(snap, e))?.how });

  return { mark, study, stale, how, unread, follow, skip, mine };
}

module.exports = { NOT_READ, applies, buttonSized, secretNear, joined, createClues };
