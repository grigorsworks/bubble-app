'use strict';
// Whether something is still what the user said yes to, when that may cost money. A page can put another button at the same
// place, or make another one out of the same thing, while the question is up.
//
// Only what is known both times and differs speaks against it: a page that answers too late must not lose a yes. Much on a
// page changes all the time, such as a countdown or “3 people are looking”. So around the button digits don't count, and a
// label that is only new or only gone doesn't either. Prices always count.

const CODES = 'usd|eur|gbp|chf|jpy|cad|aud|nzd|sek|nok|dkk|pln|czk|huf|ron|bgn|uah|rub|try|inr|cny|krw|brl|mxn|zł|kč|лв|руб|грн|kr';
const PRICES = new RegExp(`(?:[€$£¥₽₴₹₩₺]|(?<!\\p{L})(?:${CODES})(?!\\p{L})\\.?)\\s?\\d[\\d.,’']*|\\d[\\d.,’']*\\s?(?:[€$£¥₽₴₹₩₺]|(?:${CODES})(?!\\p{L}))`, 'giu');
const SIGNS = { usd: '$', eur: '€', gbp: '£', jpy: '¥', inr: '₹', uah: '₴', rub: '₽', krw: '₩', try: '₺' };
const CLOCK = /\d{1,2}:\d\d(:\d\d)?/g;

/** The words without digits, the prices with their currency, and the other numbers, without clock times. */
function plain(text) {
  const prices = [], t = String(text || '').normalize('NFKC').toLowerCase().replace(/(\d)[ ](?=\d{3}(?!\d))/g, '$1');
  const rest = t.replace(PRICES, (p) => {
    const sum = p.match(/\d[\d.,’']*/)[0], sign = p.replace(sum, '').replace(/[\s.]/g, '');
    prices.push((SIGNS[sign] || sign) + sum.replace(/[^\d]+$/, '').replace(/[.,]00?$/, '').replace(/[^\d]/g, '.'));
    return ' ';
  }).replace(CLOCK, ' ');
  return { words: rest.replace(/\d+/g, ' ').match(/\p{L}+/gu) || [], prices, numbers: rest.match(/\d+/g) || [] };
}
/** One wrong letter in a longer word: read from a picture, it is easily misread. */
function near(a, b) {
  if (a === b) return true;
  if (Math.min(a.length, b.length) < 4 || Math.abs(a.length - b.length) > 1) return false;
  let i = 0, j = 0;
  while (i < a.length && a[i] === b[i]) i++;
  while (j < Math.min(a.length, b.length) - i && a.at(-1 - j) === b.at(-1 - j)) j++;
  return Math.max(a.length, b.length) - i - j <= 1;
}
const list = (a, b, same = (x, y) => x === y) => a.length === b.length && a.every((x, k) => same(x, b[k]));
const rivals = (a, b) => a.some((x) => !b.includes(x)) && b.some((y) => !a.includes(y));

/** The words on the button itself: here every word and number counts. */
function sameText(a, b) {
  a = plain(a); b = plain(b);
  return list(a.words, b.words, near) && ['prices', 'numbers'].every((k) => !b[k].length || list(a[k], b[k]));
}
/** Two labels: the same words, whatever numbers they show. */
const sameWords = (a, b) => list(plain(a).words, plain(b).words, near);

// Names that only say how something looks right now.
const LOOKS = /hover|focus|active|press(ed|ing)|puls|loading|anim|transition|visible|hidden|shown|open|clos|select|check(?!-?out)|disabl|enabl|sticky|scroll/i;
/** Without what a page makes up anew each time: “css-1x9f-41”, “:r5:”, “button-17”. */
const names = (code) => String(code || '').split(' | ').filter((x) => x && !LOOKS.test(x))
  .map((x) => x.split(/[^\p{L}\d]+/u).filter((part) => part && !/\d/.test(part)).join('-')).filter(Boolean);

// Shops often write a price in pieces: “$”, “5” and a small “99” beside each other, each a label of its own.
const PIECE = new RegExp(`^(?=\\S)(?:${CODES}|[€$£¥₽₴₹₩₺\\d.,’'\\s])+$`, 'iu'), SIGN = new RegExp(`[€$£¥₽₴₹₩₺]|${CODES}`, 'iu');
/** Pieces that touch or nearly touch on one line become one label. All their digits count, so any change shows. */
function whole(elements) {
  const runs = [], rest = elements.filter((e) => !PIECE.test(e.label));
  for (const e of elements.filter((x) => PIECE.test(x.label)).sort((a, b) => a.x - b.x)) {
    const run = runs.find((r) => { const last = r.at(-1), gap = e.x - last.x - last.w; return gap >= -3 && gap <= Math.max(e.h, last.h) * 0.4 && e.y < last.y + last.h && e.y + e.h > last.y; });
    if (run) run.push(e); else runs.push([e]);
  }
  return [...rest, ...runs.flatMap((r) => {
    const sign = r.map((e) => e.label.match(SIGN)?.[0]).find(Boolean), sums = r.map((e) => (e.label.match(/\d[\d.,’']*/g) || []).join('.')).filter(Boolean);
    if (r.length < 2 || !sign || !sums.length) return r; // a number without a currency is no price
    const x = r[0].x, y = Math.min(...r.map((e) => e.y));
    return [{ ...r[0], label: `${sign} ${sums.join('.')}`, x, y, w: r.at(-1).x + r.at(-1).w - x, h: Math.max(...r.map((e) => e.y + e.h)) - y }];
  })];
}

const ABOVE = 300; // in pixels
const NEAREST = 4;
const EDGE = 20; // a page that shifts a little moves labels in and out

/** The labels of a part of the page. `wide` also has those just outside of it. */
const part = (inner, wide) => ({ labels: inner.filter((l) => plain(l).words.length), wide, prices: inner.flatMap((l) => plain(l).prices), widePrices: wide.flatMap((l) => plain(l).prices) });
/** Both times something is there that the other time had not. Of many only the nearest few count: something new pushes them away. */
const apart = (a, b, most) => [[a, b], [b, a]].every(([x, y]) => x.labels.slice(0, most).some((l) => !y.wide.some((m) => sameWords(l, m))));
/** Any price that is new, gone or in another order. When there is no price at all any more, that says nothing. */
const pricesDiffer = (a, b) => b.widePrices.length > 0 && (a.prices.some((p) => !b.widePrices.includes(p)) || b.prices.some((p) => !a.widePrices.includes(p))
  || (a.prices.length === b.prices.length && !list(a.prices, b.prices)));

const box = (e) => [e.x, e.y, e.w, e.h].join();
/** What can be known about it, to compare later. */
function facts(snap, e) {
  if (!snap || !e) return null;
  const middle = (x) => x.y + x.h / 2, contains = (x) => x.x <= e.x && x.y <= e.y && x.x + x.w >= e.x + e.w && x.y + x.h >= e.y + e.h;
  const others = whole(snap.elements.filter((x) => x !== e && !x.secret && !x.offscreen && x.label && x.w > 0 && x.h > 0));
  // The browser's own bars stay the same whatever the page shows.
  const page = snap.elements.find((x) => /^document/i.test(x.role) && x.w > 0 && contains(x)), shown = page ? others.filter((x) => x !== page && middle(x) >= page.y) : others;
  const near = (more) => shown.filter((x) => (middle(x) >= e.y - more && middle(x) < e.y + Math.max(e.h, 1) + more)
    || (middle(x) < e.y + more && e.y - (x.y + x.h) <= ABOVE + more && x.x < e.x + e.w && x.x + x.w > e.x && !contains(x))).map((x) => [x.label, x.x - e.x, x.y - e.y]);
  return {
    around: { inner: near(0), wide: near(EDGE) },
    id: e.id || '', label: e.label || '', place: box(e), ...{ link: '', code: '', drawn: '', ...e.newest },
    // The product and the price stand on the same line, or above it as on most shop pages. The nearest first.
    beside: part(...[0, EDGE].map((more) => others.filter((x) => middle(x) >= e.y - more && middle(x) < e.y + Math.max(e.h, 1) + more).sort((x, y) => x.x - y.x).map((x) => x.label))),
    above: part(...[0, EDGE].map((more) => others.filter((x) => middle(x) < e.y + more && e.y - (x.y + x.h) <= ABOVE + more && x.x < e.x + e.w && x.x + x.w > e.x && !contains(x))
      .sort((x, y) => y.y + y.h - x.y - x.h).map((x) => x.label))),
  };
}
/** Leaves out the labels that had already changed between two readings before the question, such as “Anna just bought this”.
    Their prices still count. */
function calm(then, later) {
  if (!then || !later) return then;
  const still = (k) => ({ ...then[k], labels: then[k].labels.filter((l) => later[k].wide.some((m) => sameWords(l, m))) });
  return { ...then, beside: still('beside'), above: still('above') };
}

/** How many things that look the same in two readings also kept their identity. Not every program gives a lasting one. */
function kept(a, b) {
  const key = (e) => `${e.role}|${e.label}|${box(e)}`, then = new Map((a ? a.elements : []).filter((e) => e.id).map((e) => [key(e), e.id]));
  const both = (b ? b.elements : []).filter((e) => e.id && then.has(key(e)));
  return { same: both.filter((e) => then.get(key(e)) === e.id).length, all: both.length };
}
const steady = (k) => k.all >= 3 && k.same >= k.all * 0.8;

const exact = (text) => String(text || '').replace(CLOCK, ':').replace(/\s+/g, ' ').trim();
/** Another identity: a swapped “Buy now” has the same name at the same place, but so has the same one that the page drew anew.
    It is the same for the user only when its name, all labels around it with their digits, and their places seen from it are the same. */
function drawnAnew(then, now) {
  const known = then.label ? exact(then.label) === exact(now.label)
    : (then.drawn && now.drawn && sameText(then.drawn, now.drawn)) || (names(then.code).length > 0 && list(names(then.code), names(now.code)));
  const has = (all, [text, x, y]) => all.some(([t, a, b]) => exact(t) === exact(text) && Math.abs(a - x) <= 6 && Math.abs(b - y) <= 6);
  return !!known && then.around.inner.length > 0 && then.around.inner.every((l) => has(now.around.wide, l)) && now.around.inner.every((l) => has(then.around.wide, l));
}

/** What says that it is another one now, in a word or two. Empty when nothing does. */
function swapped(then, now, ids) {
  if (!then || !now) return '';
  if (then.link && now.link && then.link !== now.link) return 'link';
  if (then.code && now.code && rivals(names(then.code), names(now.code))) return 'name in the page';
  if (then.drawn && now.drawn && !sameText(then.drawn, now.drawn)) return 'text on it';
  for (const [k, where] of [['beside', 'beside'], ['above', 'above']]) {
    if (pricesDiffer(then[k], now[k])) return `price ${where} it`;
    if (apart(then[k], now[k], k === 'above' ? NEAREST : Infinity)) return `text ${where} it`;
  }
  if (then.id && now.id && then.id !== now.id && steady(ids) && !(then.link && then.link === now.link) && !drawnAnew(then, now)) return 'button itself';
  return '';
}

module.exports = { facts, swapped, kept, steady, calm };
