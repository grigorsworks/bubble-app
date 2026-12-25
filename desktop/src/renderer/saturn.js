// Saturn, Bubble's logo: the same shapes, numbers and motion as Saturn.swift on the Mac, in a box of 104 units.
// An orange ball, a cream ring that passes behind it at the top and in front of it at the bottom, and the blue
// being that goes round on the ring. Flat colours, exactly as in the official logo.
const Saturn = (() => {
  const R = 16.5, RX = 30, RY = 11, TILT = -25 * Math.PI / 180, BEING = 6.2, EDGE = 1.48;
  const SPEED = 1.9, HOME = -0.35;
  const still = new URLSearchParams(location.search).has('still');
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  let made = 0;

  const front = (ry) => `M${RX} 0A${RX} ${ry} 0 0 1 ${-RX} 0`;
  function place(a, ry) {
    const x = RX * Math.cos(a), y = ry * Math.sin(a);
    return { x: x * Math.cos(TILT) - y * Math.sin(TILT), y: x * Math.sin(TILT) + y * Math.cos(TILT) };
  }
  /** On the far half and touching the ball, so drawn under it. */
  function hidden(a) {
    const p = place(a, RY);
    return Math.sin(a) < 0 && Math.hypot(p.x, p.y) < R + BEING + 3;
  }

  function svg() {
    const id = `sat${++made}`;
    const p = place(HOME, RY), turn = `rotate(${TILT * 180 / Math.PI})`;
    const eye = (x, w, h) => `<rect x="${(x - w / 2).toFixed(3)}" y="${(-BEING * 0.08 - h / 2).toFixed(3)}" width="${w.toFixed(3)}" height="${h.toFixed(3)}" rx="${(w / 2).toFixed(3)}" fill="#fff"/>`;
    return `<svg class="saturn" viewBox="-52 -52 104 104" width="104" height="104" aria-hidden="true">
<defs>
<radialGradient id="${id}-glow"><stop offset="0" stop-color="#FFB26B" stop-opacity=".2"/><stop offset=".5" stop-color="#FFB26B" stop-opacity=".16"/><stop offset=".7" stop-color="#FFB26B" stop-opacity=".084"/><stop offset=".87" stop-color="#FFB26B" stop-opacity=".024"/><stop offset="1" stop-color="#FFB26B" stop-opacity="0"/></radialGradient>
<linearGradient id="${id}-ball" gradientUnits="userSpaceOnUse" x1="-12.5" y1="12.5" x2="12.5" y2="-12.5"><stop offset="0" stop-color="#E8691E"/><stop offset=".5" stop-color="#FF8E3A"/><stop offset="1" stop-color="#FFBE85"/></linearGradient>
<linearGradient id="${id}-being" gradientUnits="userSpaceOnUse" x1="${BEING}" y1="${-BEING}" x2="${-BEING}" y2="${BEING}"><stop offset="0" stop-color="#A6DCFF"/><stop offset=".45" stop-color="#4FA9FF"/><stop offset="1" stop-color="#1F6BFF"/></linearGradient>
<mask id="${id}-gap" maskUnits="userSpaceOnUse" x="-52" y="-52" width="104" height="104"><rect x="-52" y="-52" width="104" height="104" fill="#fff"/><g transform="${turn}"><path class="arc" d="${front(RY)}" fill="none" stroke="#000" stroke-width="4.7"/></g></mask>
</defs>
<ellipse class="glow" cy="4" rx="37" ry="31" fill="url(#${id}-glow)"/>
<g class="body">
<g class="ringshade"><g transform="${turn}"><ellipse class="ring" rx="${RX}" ry="${RY}" fill="none" stroke="#FAF9F5" stroke-width="2.7"/></g></g>
<g class="far"></g>
<circle r="${R}" fill="url(#${id}-ball)" mask="url(#${id}-gap)"/>
<g transform="${turn}"><path class="arc" d="${front(RY)}" fill="none" stroke="#FAF9F5" stroke-width="2.7"/></g>
<g class="near"><g class="being" transform="translate(${p.x.toFixed(2)} ${p.y.toFixed(2)})"><circle r="${BEING + EDGE}" fill="#fff"/><circle r="${BEING}" fill="url(#${id}-being)"/>${eye(-BEING * 0.3, BEING * 0.3, BEING * 0.68)}${eye(BEING * 0.3, BEING * 0.28, BEING * 0.64)}</g></g>
</g></svg>`;
  }

  // The one live logo. One frame loop, only while it can be seen.
  let live = null, shown = true, paused = false, frame = 0, last = 0, orbit = HOME, speed = SPEED, phase = 0, level = 0, heard = 0;

  function draw(now) {
    frame = 0;
    const elapsed = Math.min(0.05, last ? (now - last) / 1000 : 0);
    last = now;
    speed += ((paused ? 0 : SPEED) - speed) * (1 - Math.exp(-elapsed * 4));
    orbit = (orbit + elapsed * speed) % (2 * Math.PI);
    phase = (phase + elapsed * 2 * Math.PI / 3.7) % (2 * Math.PI);
    heard += (level - heard) * (1 - Math.exp(-elapsed * 12));
    const ry = RY * (1 + heard * 0.18);
    if (Math.abs(ry - live.ry) > 0.02) {
      live.ry = ry;
      live.ring.setAttribute('ry', ry.toFixed(2));
      for (const arc of live.arcs) arc.setAttribute('d', front(ry.toFixed(2)));
    }
    const p = place(orbit, ry), layer = hidden(orbit) ? live.far : live.near;
    if (live.being.parentNode !== layer) layer.append(live.being);
    live.being.setAttribute('transform', `translate(${p.x.toFixed(2)} ${p.y.toFixed(2)})`);
    live.body.setAttribute('transform', `translate(0 ${(-1.2 * Math.sin(phase)).toFixed(2)})`);
    next();
  }
  const moving = () => live && shown && !still && !calm.matches && !document.hidden;
  function next() {
    if (moving()) frame ||= requestAnimationFrame(draw);
    else { cancelAnimationFrame(frame); frame = 0; last = 0; }
  }
  document.addEventListener('visibilitychange', next);
  calm.addEventListener('change', next);

  return {
    svg,
    /** Draws the moving logo into `holder`. */
    mount(holder) {
      holder.insertAdjacentHTML('beforeend', svg()); // Fixed markup that ships with Bubble.
      const root = holder.lastElementChild, one = (name) => root.querySelector(name);
      live = { root, body: one('.body'), ring: one('.ring'), arcs: root.querySelectorAll('.arc'), far: one('.far'), near: one('.near'), being: one('.being'), ry: RY };
      next();
    },
    /** The same logo goes on moving in another holder: the window's corner, or back above the pill. */
    move(holder) { if (live && live.root.parentNode !== holder) holder.append(live.root); },
    glow: () => live.root.querySelector('.glow'),
    show(on) { shown = !!on; next(); },
    pause(on) { paused = !!on; next(); },
    /** How loud the person is, 0 to 1. */
    hear(value) { level = Math.max(0, Math.min(1, Number(value) || 0)); },
  };
})();
