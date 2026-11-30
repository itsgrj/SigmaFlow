// The turning orb beside TRANSCRIBING TAMIL, as on the Mac app's live notes card.
//
// Jakub Antalik's thinking orbs (MIT, https://github.com/Jakubantalik/Libraries.dev, commit
// 4eb9191), the Searching state at its 20 px preset: the globe, a lat/long field of dots
// with a scan meridian sweeping it. Transcribed from the SwiftUI port the app ships
// (Sources/ThinkingOrbsKit: Core.swift, Lattice.swift frameGlobe, Presets.swift, OrbSpec.swift),
// with the preset already resolved: latRings 17 and lonDensity 44 scaled by sqrt(0.105),
// rBase and rDepth by 1.75, scanMul 4.335, dimBase 0.45, speed 2.665.

const ORB = {
  size: 20,
  speed: 2.665,
  latRings: 6,      // round(17 * sqrt(0.105))
  lonDensity: 14,   // round(44 * sqrt(0.105))
  rBase: 1.05,      // 0.6 * 1.75
  rDepth: 2.975,    // 1.7 * 1.75
  rBoost: 1,
  inkFar: 0.62,
  inkSpan: 0.54,
  rsPow: 0.6,
  rMin: 0.3,
  scanMul: 4.335,
  dimBase: 0.45,
  reducedT: 0.6,
};

function orbDots(t) {
  const o = ORB;
  const size = o.size;
  const spin = 0.5;
  const cx = size / 2, cy = size / 2;
  const radius = (size / 2) * 0.82;
  const tilt = 0.4 + 0.06 * Math.sin(t * 0.35);
  const yaw = t * spin;
  const st = Math.sin(tilt), ct = Math.cos(tilt), sy = Math.sin(yaw), cyw = Math.cos(yaw);
  const project = (x, y, z) => {
    const x1 = x * cyw + z * sy;
    const z1 = -x * sy + z * cyw;
    const y1 = y * ct - z1 * st;
    const z2 = y * st + z1 * ct;
    return [cx + x1 * radius, cy - y1 * radius, z2];
  };
  const scan = t * (spin + (1.7 - spin) * o.scanMul);
  const rs = Math.pow(size / 300, o.rsPow);
  const dots = [];
  for (let li = 0; li <= o.latRings; li++) {
    const lat = -Math.PI / 2 + (li / o.latRings) * Math.PI;
    const cosLat = Math.cos(lat), sinLat = Math.sin(lat);
    const lonCount = Math.max(1, Math.round(Math.abs(cosLat) * o.lonDensity));
    for (let lj = 0; lj < lonCount; lj++) {
      const lon = (lj / lonCount) * 2 * Math.PI;
      const [px, py, z] = project(cosLat * Math.cos(lon), sinLat, cosLat * Math.sin(lon));
      const depth = (z + 1) / 2;
      const a0 = lon + t * spin - scan;
      const d = Math.atan2(Math.sin(a0), Math.cos(a0));
      const boost = Math.exp(-(d * d) / 0.18) * Math.max(0, z);
      const a = o.dimBase + (1 - o.dimBase) * Math.min(1, boost);
      if (a < 0.02) continue;
      dots.push({
        x: px, y: py, z, i: dots.length, a,
        r: Math.max(o.rMin, (o.rBase + o.rDepth * depth + o.rBoost * boost) * rs),
        white: o.inkFar - o.inkSpan * depth,
      });
    }
  }
  // Far to near, ties in the order made (the port's stable sort).
  dots.sort((p, q) => (p.z !== q.z ? p.z - q.z : p.i - q.i));
  return dots;
}

function drawOrb(canvas, t) {
  const ratio = window.devicePixelRatio || 1;
  const side = ORB.size * ratio;
  if (canvas.width !== side) { canvas.width = side; canvas.height = side; }
  const ctx = canvas.getContext("2d");
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  ctx.clearRect(0, 0, ORB.size, ORB.size);
  for (const dot of orbDots(t)) {
    // The dark theme mirrors the ink, quantised to 8 bits as the port does.
    const g = Math.round((1 - Math.min(1, Math.max(0, dot.white))) * 255);
    ctx.fillStyle = `rgba(${g},${g},${g},${dot.a})`;
    ctx.beginPath();
    ctx.arc(dot.x, dot.y, dot.r, 0, Math.PI * 2);
    ctx.fill();
  }
}

// Every orb on the page turns on one clock, like the app's; Reduce motion gets the still frame.
const orbs = new Set();
let orbLoop = 0;
const stillOrbs = matchMedia("(prefers-reduced-motion: reduce)");

function orbCanvas() {
  const canvas = document.createElement("canvas");
  canvas.className = "orb";
  canvas.setAttribute("aria-hidden", "true");
  drawOrb(canvas, ORB.reducedT * ORB.speed);
  if (!stillOrbs.matches) {
    orbs.add(canvas);
    if (!orbLoop) orbLoop = requestAnimationFrame(turnOrbs);
  }
  return canvas;
}

function turnOrbs() {
  const t = (performance.timeOrigin + performance.now()) / 1000 * ORB.speed;
  for (const canvas of orbs) {
    if (!canvas.isConnected) orbs.delete(canvas);
    else drawOrb(canvas, t);
  }
  orbLoop = orbs.size ? requestAnimationFrame(turnOrbs) : 0;
}
