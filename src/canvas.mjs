// The canvas animation loop. The renderer is kept out of Lustre's virtual DOM:
// Gleam computes the full curve of every path once (whenever the code or
// `shape_slider` changes) and pushes it here via `setDrawing`. A single
// requestAnimationFrame loop owns the clock and, each frame, reveals a growing
// prefix of the precomputed points straight to the 2D context. So per frame
// there is no geometry work and no vdom diffing — just canvas strokes — which
// is what lets many paths animate at high frames per second.
//
// Values cross the Gleam/JS boundary directly — no JSON: a Gleam record arrives
// as an object with named fields, and a Gleam list is iterable.


let canvas = null;
let ctx = null;
// { paths: [{ pts: Float64Array [x0,y0,...], thickness, color, start, end }] }
let drawing = null;
// Live stroke preview drawn on top while the user drags in magnetic mode.
let preview = null;
// Optional one-shot callback invoked when the clock reaches drawing.endClock.
let onEnd = null;
// Optional per-frame callback for live interactive modes (e.g. Heat Gun).
let onFrame = null;
// Offscreen buffer that preserves trails across simulation batch rollovers.
let trailCanvas = null;
let trailCtx = null;
let rate = 1; // a multiple of normal speed; negative plays the drawing backward
let clock = 0; // the drawing's time, in tenths of a second, in [0, endClock]
let lastTs = 0;
let running = false;
let framesWithoutCanvas = 0;

const TENTHS_PER_SECOND = 10;
// How many frames (about 10 seconds' worth) to wait for the canvas to appear
// before reporting that it hasn't.
const MAX_FRAMES_WITHOUT_CANVAS = 600;

// Replace the drawing being animated. `pathList` is the List(RenderPath) built
// by render.gleam; each path's points are packed into a flat Float64Array so
// the per-frame draw loop touches only contiguous numbers.
export function setDrawing(pathList) {
  onEnd = null;
  onFrame = null;
  clearTrails();
  const paths = [];
  for (const p of pathList) {
    const flat = [];
    for (const q of p.points) flat.push(q.x, q.y);
    paths.push({
      pts: new Float64Array(flat),
      thickness: p.thickness,
      color: p.color,
      start: p.start,
      end: p.end,
      until: Infinity,
    });
  }
  // Keep the current clock across drawing swaps: dragging the shape slider on an
  // already-finished drawing shows the new shape complete, rather than restarting.
  // `endClock` is the moment the last path finishes drawing, past which the frame
  // loop holds time still (see frame).
  drawing = { paths, endClock: drawingEndClock(paths) };
  if (!running) {
    running = true;
    lastTs = performance.now();
    requestAnimationFrame(frame);
  }
}

// Like setDrawing, but each path may also carry an `until` time (in tenths of a
// second) after which it disappears. A negative `until` means it stays forever.
export function setTimedDrawing(pathList) {
  const paths = [];
  for (const p of pathList) {
    const flat = [];
    for (const q of p.points) flat.push(q.x, q.y);
    paths.push({
      pts: new Float64Array(flat),
      thickness: p.thickness,
      color: p.color,
      start: p.start,
      end: p.end,
      until: p.until < 0 ? Infinity : p.until,
      fill: Boolean(p.fill),
    });
  }
  drawing = { paths, endClock: drawingEndClock(paths) };
  if (!running) {
    running = true;
    lastTs = performance.now();
    requestAnimationFrame(frame);
  }
}

// The clock at which every path has fully drawn — the largest per-path finish
// time (u = 1). A path finishes at its `end` time, or right at `start` when it
// has no positive duration (end ≤ start, an instant path). An empty drawing
// has nothing to finish, so time runs on unbounded (Infinity).
function drawingEndClock(paths) {
  let end = Infinity;
  for (const p of paths) {
    const finish = Math.max(p.start, p.end);
    end = end === Infinity ? finish : Math.max(end, finish);
  }
  return end;
}

export function setSpeed(r) {
  rate = r;
}

// Jump the animation back to the start (empty canvas).
export function resetClock() {
  clock = 0;
}

// Current canvas clock, in tenths of a second.
export function getClock() {
  return clock;
}

// Show a faint live stroke on top of the animation while dragging.
export function setPreview(pointList, color) {
  const flat = [];
  for (const q of pointList) flat.push(q.x, q.y);
  preview = flat.length >= 4 ? { pts: new Float64Array(flat), color } : null;
}

export function clearPreview() {
  preview = null;
}

export function setOnEnd(cb) {
  onEnd = cb;
}

export function clearOnEnd() {
  onEnd = null;
}

export function setOnFrame(cb) {
  onFrame = cb;
  if (!running) {
    running = true;
    lastTs = performance.now();
    requestAnimationFrame(frame);
  }
}

export function clearOnFrame() {
  onFrame = null;
}

// Bake all persistent paths (until === Infinity) from the current drawing onto
// the offscreen trail canvas so they survive across simulation batch rollovers.
export function bakeTrails() {
  if (!drawing || !findCanvas()) return;
  ensureSize();
  const w = canvas.width;
  const h = canvas.height;
  if (!trailCanvas) {
    trailCanvas = document.createElement("canvas");
    trailCtx = trailCanvas.getContext("2d");
  }
  if (trailCanvas.width !== w || trailCanvas.height !== h) {
    trailCanvas.width = w;
    trailCanvas.height = h;
  }
  trailCtx.setTransform(w / 1000, 0, 0, h / 1000, w / 2, h / 2);
  trailCtx.lineCap = "round";
  trailCtx.lineJoin = "round";
  for (const p of drawing.paths) {
    if (p.until === Infinity && clock >= p.start) {
      drawUpToUOn(trailCtx, p, penU(p));
    }
  }
}

export function clearTrails() {
  if (trailCanvas && trailCtx) {
    trailCtx.setTransform(1, 0, 0, 1, 0, 0);
    trailCtx.clearRect(0, 0, trailCanvas.width, trailCanvas.height);
  }
}

function frame(ts) {
  // Cap dt so a backgrounded/paused tab can't jump the clock far ahead.
  const dt = Math.min((ts - lastTs) / 1000, 0.1);
  lastTs = ts;
  if (onFrame) {
    onFrame(dt);
  }
  if (drawing) {
    // The clock runs forward, each path drawing in over its window and then
    // staying; there is no loop back to an empty canvas. It is bounded at both
    // ends: reverse rewinds only as far as the start (0), and forward stops the
    // instant the last path has fully drawn (endClock), so time never runs on past
    // a finished drawing.
    clock += dt * rate * TENTHS_PER_SECOND;
    clock = clamp(clock, 0, drawing.endClock);
    render();
    if (rate > 0 && onEnd && Number.isFinite(drawing.endClock) && clock >= drawing.endClock) {
      const cb = onEnd;
      onEnd = null;
      cb();
    }
  }
  requestAnimationFrame(frame);
}

// Match the backing store to the element's CSS size (× device pixel ratio) so
// the drawing stays crisp; only touched when the size actually changes.
function ensureSize() {
  const dpr = window.devicePixelRatio || 1;
  const w = Math.round(canvas.clientWidth * dpr);
  const h = Math.round(canvas.clientHeight * dpr);
  if (w > 0 && h > 0 && (canvas.width !== w || canvas.height !== h)) {
    canvas.width = w;
    canvas.height = h;
  }
}

// Find the page's canvas, which Lustre can add to the page after the first drawing
// arrives. Returns whether it is there.
function findCanvas() {
  const el = document.getElementById("animation-canvas");
  if (!el) {
    framesWithoutCanvas += 1;
    if (framesWithoutCanvas === MAX_FRAMES_WITHOUT_CANVAS) {
      console.error('The page has no <canvas id="animation-canvas"> element to draw on.');
    }
    return false;
  }
  if (el !== canvas) {
    canvas = el;
    ctx = canvas.getContext("2d");
  }
  return true;
}

function render() {
  if (!findCanvas()) return;
  ensureSize();
  const w = canvas.width;
  const h = canvas.height;
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.clearRect(0, 0, w, h);
  if (trailCanvas && trailCanvas.width === w && trailCanvas.height === h) {
    ctx.drawImage(trailCanvas, 0, 0);
  }
  // Draw functions work in a 0..1000 world centred on the origin: scale it to
  // fill the canvas and translate (0, 0) to the middle, so positive coordinates
  // run toward the bottom-right corner.
  ctx.setTransform(w / 1000, 0, 0, h / 1000, w / 2, h / 2);
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  for (const p of drawing.paths) {
    // Each path is revealed by a parameter u ∈ [0, 1] that advances at a steady
    // rate. A path is complete once u reaches 1.
    const u = penU(p);
    // `u` clamps to 0 both before a path starts and at the very instant it
    // does, so it can't tell "not yet" from "just begun". Gate on the start
    // time instead, so a just-begun path is shown at rest at u = 0
    // rather than staying hidden until the clock advances.
    if (clock >= p.start && clock < p.until) {
      drawUpToU(p, u);
    }
  }
  if (preview) {
    const pts = preview.pts;
    ctx.beginPath();
    ctx.moveTo(pts[0], pts[1]);
    for (let i = 1; i < pts.length / 2; i++) {
      ctx.lineTo(pts[2 * i], pts[2 * i + 1]);
    }
    ctx.lineWidth = 3;
    ctx.strokeStyle = preview.color;
    ctx.stroke();
  }
}

// How much of a path is revealed now: its parameter u ∈ [0, 1], advancing
// linearly from its start time to its end time — 0 before it starts, 1 once
// done. A path with no positive duration (end ≤ start) appears complete the
// moment it starts.
function penU(p) {
  const duration = p.end - p.start;
  if (duration <= 0) return clock >= p.start ? 1 : 0;
  const u = (clock - p.start) / duration;
  return u < 0 ? 0 : u > 1 ? 1 : u;
}

function clamp(x, lo, hi) {
  return x < lo ? lo : x > hi ? hi : x;
}

// Stroke the first `u` fraction of a path's polyline, interpolating the final
// partial segment so the curve reveals smoothly rather than a vertex at a time.
function drawUpToU(p, u) {
  drawUpToUOn(ctx, p, u);
}

function drawUpToUOn(targetCtx, p, u) {
  const pts = p.pts;
  const count = pts.length / 2;
  if (count < 2) return;
  const segs = count - 1;
  const f = u * segs;
  const k = Math.min(segs, Math.floor(f));
  targetCtx.beginPath();
  targetCtx.moveTo(pts[0], pts[1]);
  for (let i = 1; i <= k; i++) targetCtx.lineTo(pts[2 * i], pts[2 * i + 1]);
  const frac = f - k;
  if (k < segs && frac > 0) {
    const ax = pts[2 * k];
    const ay = pts[2 * k + 1];
    const bx = pts[2 * k + 2];
    const by = pts[2 * k + 3];
    targetCtx.lineTo(ax + (bx - ax) * frac, ay + (by - ay) * frac);
  }
  if (p.fill) {
    targetCtx.closePath();
    targetCtx.fillStyle = p.color;
    targetCtx.fill();
  } else {
    targetCtx.lineWidth = p.thickness;
    targetCtx.strokeStyle = p.color;
    targetCtx.stroke();
  }
}

