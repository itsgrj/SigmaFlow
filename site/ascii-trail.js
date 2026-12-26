// ASCII cursor trail behind the page: a fading trail of glyphs over a faint dot grid.
// Gokul's tuned code, used as it is; only the options passed in demo.js change.

function asciiTrail(canvas, options = {}) {
  const o = {
    glyphs: ["·", ":", "+", "/", "=", "#"], // edge of the trail to its core
    cell: 7,          // grid size, CSS px
    radius: 110,      // reach of the cursor, CSS px
    decay: 0.12,      // share of the trail left after one second
    maxAlpha: 0.42,   // darkest a glyph can get
    dotAlpha: 0.09,   // resting dot grid
    idle: true,       // two slow ghost cursors when nobody moves the pointer
    idleAfter: 2500,  // ms without movement before the ghosts start
    twinkle: 0.004,   // share of cells that light up on their own each second (idle only)
    clear: "[data-ascii-clear]", // glyphs stay off these elements
    ...options,
  };
  const ctx = canvas.getContext("2d"), dots = document.createElement("canvas");
  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  const dark = matchMedia("(prefers-color-scheme: dark)");
  const stop = new AbortController(), on = { signal: stop.signal, passive: true };
  const pointer = { x: 0, y: 0, px: null, py: null, last: -1e9, inside: false };
  const ghosts = [{ px: null, py: null }, { px: null, py: null }];
  let W, H, DPR, cols, rows, heat, seed, blocked, ink, raf = 0, lastT = 0, maskDirty = true;

  function resize() {
    W = innerWidth; H = innerHeight; DPR = Math.min(devicePixelRatio || 1, 2);
    canvas.width = dots.width = Math.round(W * DPR);
    canvas.height = dots.height = Math.round(H * DPR);
    cols = Math.ceil(W / o.cell); rows = Math.ceil(H / o.cell);
    heat = new Float32Array(cols * rows);
    seed = new Float32Array(cols * rows).map(Math.random);
    blocked = new Uint8Array(cols * rows);
    maskDirty = true;
    recolour();
  }

  // the canvas inherits the page's text colour, so it follows light and dark themes
  function recolour() {
    ink = getComputedStyle(canvas).color;
    const d = dots.getContext("2d");
    d.setTransform(DPR, 0, 0, DPR, 0, 0);
    d.clearRect(0, 0, W, H);
    d.fillStyle = ink; d.globalAlpha = o.dotAlpha;
    for (let r = 0; r < rows; r++) for (let c = 0; c < cols; c++)
      d.fillRect((c + 0.5) * o.cell - 0.6, (r + 0.5) * o.cell - 0.6, 1.2, 1.2);
    paintDots();
    wake();
  }

  function paintDots() {
    ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.globalAlpha = 1;
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(dots, 0, 0);
  }

  function buildMask() {
    maskDirty = false; blocked.fill(0);
    const pad = 10;
    document.querySelectorAll(o.clear).forEach(el => {
      const b = el.getBoundingClientRect(); if (!b.width) return;
      const c0 = Math.max(0, Math.floor((b.left - pad) / o.cell)), c1 = Math.min(cols, Math.ceil((b.right + pad) / o.cell));
      const r0 = Math.max(0, Math.floor((b.top - pad) / o.cell)), r1 = Math.min(rows, Math.ceil((b.bottom + pad) / o.cell));
      for (let r = r0; r < r1; r++) for (let c = c0; c < c1; c++) blocked[r * cols + c] = 1;
    });
  }

  function stamp(x, y, strength) {
    const n = Math.ceil(o.radius / o.cell), cx = Math.floor(x / o.cell), cy = Math.floor(y / o.cell);
    for (let j = -n; j <= n; j++) for (let i = -n; i <= n; i++) {
      const c = cx + i, r = cy + j; if (c < 0 || r < 0 || c >= cols || r >= rows) continue;
      const d = Math.hypot(i, j) * o.cell / o.radius, k = r * cols + c;
      if (d > 1 || seed[k] < 0.05) continue; // a few cells never light, which gives the trail grain
      heat[k] = Math.max(heat[k], Math.pow(1 - d, 1.4) * strength * (0.75 + seed[k] * 0.25));
    }
  }

  // stamp along the path, so a fast flick leaves a line and not separate blobs
  function trail(p, x, y, strength) {
    if (p.px == null) { p.px = x; p.py = y; }
    const steps = Math.max(1, Math.ceil(Math.hypot(x - p.px, y - p.py) / (o.cell * 1.5)));
    for (let s = 1; s <= steps; s++) stamp(p.px + (x - p.px) * s / steps, p.py + (y - p.py) * s / steps, strength);
    p.px = x; p.py = y;
  }

  function draw(now) {
    raf = 0;
    const t = now / 1000, dt = Math.min(0.05, Math.max(0, now - lastT) / 1000); lastT = now;
    if (maskDirty) buildMask();
    const resting = !pointer.inside || now - pointer.last > o.idleAfter;
    if (!resting) { ghosts.forEach(g => g.px = null); trail(pointer, pointer.x, pointer.y, 1); }
    else if (o.idle) {
      trail(ghosts[0], W * (0.5 + 0.4 * Math.sin(t * 0.21)), H * (0.5 + 0.38 * Math.sin(t * 0.42)), 0.7);
      trail(ghosts[1], W * (0.5 + 0.34 * Math.cos(t * 0.16 + 2)), H * (0.5 + 0.4 * Math.sin(t * 0.25 + 1)), 0.55);
      for (let n = Math.floor(cols * rows * o.twinkle * dt + Math.random()); n > 0; n--) {
        const k = Math.floor(Math.random() * heat.length);
        heat[k] = Math.max(heat[k], 0.2 + Math.random() * 0.35);
      }
    }
    paintDots();
    ctx.setTransform(DPR, 0, 0, DPR, 0, 0);
    ctx.font = `${o.cell + 1}px ui-monospace, Menlo, Consolas, monospace`;
    ctx.textAlign = "center"; ctx.textBaseline = "middle"; ctx.fillStyle = ink;
    const keep = Math.pow(o.decay, dt), top = o.glyphs.length - 1;
    let alive = false;
    for (let k = 0; k < heat.length; k++) {
      const h = heat[k]; if (h < 0.03) { heat[k] = 0; continue; }
      alive = true; heat[k] = h * keep;
      if (blocked[k]) continue;
      ctx.globalAlpha = Math.min(o.maxAlpha, h * 0.6);
      ctx.fillText(o.glyphs[Math.min(top, Math.floor(h * 1.1 * (top + 1)))], (k % cols + 0.5) * o.cell, (Math.floor(k / cols) + 0.5) * o.cell);
    }
    if (alive || o.idle || !resting) raf = requestAnimationFrame(draw);
  }

  function wake() {
    if (calm.matches) { cancelAnimationFrame(raf); raf = 0; heat.fill(0); paintDots(); return; }
    if (!raf) { lastT = performance.now(); raf = requestAnimationFrame(draw); }
  }

  const lift = () => { pointer.inside = false; pointer.px = pointer.py = null; };
  addEventListener("pointermove", e => {
    pointer.x = e.clientX; pointer.y = e.clientY; pointer.inside = true; pointer.last = performance.now();
    wake();
  }, on);
  addEventListener("pointerup", e => { if (e.pointerType !== "mouse") lift(); }, on);
  addEventListener("pointercancel", lift, on);
  document.documentElement.addEventListener("mouseleave", lift, on);
  addEventListener("scroll", () => { maskDirty = true; }, { ...on, capture: true });
  addEventListener("resize", resize, on);
  calm.addEventListener("change", wake, on);
  dark.addEventListener("change", recolour, on);
  const theme = new MutationObserver(recolour);
  [document.documentElement, document.body].forEach(el => theme.observe(el, { attributes: true, attributeFilter: ["class", "data-theme", "style"] }));
  document.fonts?.ready.then(() => { maskDirty = true; });
  resize();

  return () => { stop.abort(); theme.disconnect(); cancelAnimationFrame(raf); };
}

window.asciiTrail = asciiTrail;
