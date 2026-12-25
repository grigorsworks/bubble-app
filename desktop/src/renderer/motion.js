'use strict';
// The bubble grows into the window and back, with the curve and the times of the Mac app (Model.swift, BubbleView.swift).
// Only transforms and opacity move: the graphics part of the browser draws those alone, also while the page is busy.
const Motion = (() => {
  const MORPH = 300, CURVE = [0.23, 1, 0.32, 1];
  const ease = `cubic-bezier(${CURVE.join(', ')})`;

  /** How far the curve is at time `t`, both 0 to 1. */
  function curve(t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    const [x1, y1, x2, y2] = CURVE;
    const at = (a, b, s) => 3 * a * s * (1 - s) ** 2 + 3 * b * s * s * (1 - s) + s ** 3;
    let low = 0, high = 1;
    for (let i = 0; i < 30; i++) { const s = (low + high) / 2; if (at(x1, x2, s) < t) low = s; else high = s; }
    return at(y1, y2, (low + high) / 2);
  }

  /** The glass goes from one place to another, both { x, y, w, h } in the window; `full` is its own size. What is in it
      hangs from its top middle and keeps its real size, so the text is never stretched. */
  function frames(from, to, full, count = 48) {
    const glass = [], inside = [], n = (v) => Number(v.toFixed(5));
    for (let i = 0; i <= count; i++) {
      const k = curve(i / count), mix = (name) => from[name] + (to[name] - from[name]) * k;
      const w = mix('w'), h = mix('h'), sx = w / full.w, sy = h / full.h;
      glass.push({ transform: `translate(${n(mix('x'))}px, ${n(mix('y'))}px) scale(${n(sx)}, ${n(sy)})` });
      inside.push({ transform: `translate(${n((w - full.w) / 2 / sx)}px, 0px) scale(${n(1 / sx)}, ${n(1 / sy)})` });
    }
    return { glass, inside };
  }

  /** From the middle of one box to the middle of another, measured where the thing already is. */
  const flight = (at, to, scale) => `translate(${(to.x + to.w / 2 - at.x - at.w / 2).toFixed(2)}px, ${(to.y + to.h / 2 - at.y - at.h / 2).toFixed(2)}px) scale(${scale})`;

  return { MORPH, ease, curve, frames, flight };
})();
if (typeof module !== 'undefined') module.exports = Motion;
