'use strict';
// Whether something is still what the user said yes to, when that may cost money. A page can put another button at the same
// place, or make another one out of the same thing, while the question is up.
//
// Only what is known both times and differs speaks against it: a page that answers too late must not lose a yes. Much on a
// page changes all the time, such as a countdown or “3 people are looking”. So digits don't count, except in prices, and
// something new or gone alone doesn't either: each side must have something that the other one lacks.

const CODES = 'usd|eur|gbp|chf|jpy|cad|aud|nzd|sek|nok|dkk|pln|czk|huf|ron|bgn|uah|rub|try|inr|cny|krw|brl|mxn|zł|kč|лв|руб|грн|kr';
const PRICES = new RegExp(`(?:[€$£¥₽₴₹₩₺]|(?<!\\p{L})(?:${CODES})(?!\\p{L})\\.?)\\s?\\d[\\d.,’' ]*|\\d[\\d.,’' ]*(?:[€$£¥₽₴₹₩₺]|(?:${CODES})(?!\\p{L}))`, 'giu');

/** The words without digits, and the prices as bare numbers. */
function plain(text) {
  const t = String(text || '').normalize('NFKC').toLowerCase(), prices = [];
  const rest = t.replace(PRICES, (p) => { prices.push(p.replace(/\D+(?=\d)/g, '.').replace(/[^\d.]/g, '').replace(/^\.|[.](0|00)$/g, '')); return ' '; });
  return { words: rest.replace(/\d+/g, ' ').match(/\p{L}+/gu) || [], prices };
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
const rivals = (a, b, same) => a.some((x) => !b.some((y) => same(x, y))) && b.some((y) => !a.some((x) => same(x, y)));
const equal = (x, y) => x === y;

function sameText(a, b) {
  a = plain(a); b = plain(b);
  if (a.prices.length && b.prices.length && rivals(a.prices, b.prices, equal)) return false;
  if (a.words.length && b.words.length) return !rivals(a.words, b.words, near);
  return a.words.length === b.words.length || (a.prices.length > 0 && b.prices.length > 0);
}

// Names that only say how something looks right now.
const LOOKS = /hover|focus|active|press(ed|ing)|puls|loading|anim|transition|visible|hidden|shown|open|clos|select|check(?!-?out)|disabl|enabl|sticky|scroll/i;
const names = (code) => String(code || '').split(' | ').filter((x) => x && !LOOKS.test(x));

const box = (e) => [e.x, e.y, e.w, e.h].join();
/** What can be known about it, to compare later. */
function facts(snap, e) {
  if (!snap || !e) return null;
  const middle = (x) => x.y + x.h / 2;
  return {
    id: e.id || '', label: e.label || '', place: box(e), ...{ link: '', code: '', drawn: '', ...e.newest },
    // The product and the price often stand on the same line.
    beside: snap.elements.filter((x) => x !== e && !x.secret && !x.offscreen && x.label && x.h > 0 && middle(x) >= e.y && middle(x) < e.y + Math.max(e.h, 1)).map((x) => x.label),
  };
}

/** How many things that look the same in two readings also kept their identity. Not every program gives a lasting one. */
function kept(a, b) {
  const key = (e) => `${e.role}|${e.label}|${box(e)}`, then = new Map((a ? a.elements : []).filter((e) => e.id).map((e) => [key(e), e.id]));
  const both = (b ? b.elements : []).filter((e) => e.id && then.has(key(e)));
  return { same: both.filter((e) => then.get(key(e)) === e.id).length, all: both.length };
}
const steady = (k) => k.all >= 3 && k.same >= k.all * 0.8;

/** What says that it is another one now, in a word or two. Empty when nothing does. */
function swapped(then, now, ids) {
  if (!then || !now) return '';
  if (then.link && now.link && then.link !== now.link) return 'link';
  if (then.code && now.code && rivals(names(then.code), names(now.code), equal)) return 'name in the page';
  if (then.drawn && now.drawn && !sameText(then.drawn, now.drawn)) return 'text on it';
  if (rivals(then.beside, now.beside, sameText)) return 'text beside it';
  // Another identity alone is no reason where everything else says that it is the same: pages draw things anew.
  const known = then.label || (then.link && now.link);
  if (then.id && now.id && then.id !== now.id && steady(ids) && !(known && then.place === now.place)) return 'button itself';
  return '';
}

module.exports = { facts, swapped, kept, steady, sameText };
