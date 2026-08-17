// THE TWO LICENCE MARKS ACTUALLY MOVE (A35 for the rain, A40 for the iris), and they
// carry the app's own discipline with them.
//
// THE FILE IS STILL CALLED rain.js AND NOW DRIVES TWO SHAPES. It is the console's ONE
// animation clock: the streaming rain falling in the Streaming toggle, and the iris
// shutter breathing in the Photographer toggle beside it. They share the clock rather
// than each bringing their own, which is the whole point of it -- a table of forty
// members would otherwise be eighty loops.
//
// StreamMatrixGlyph in ios/MyClick/RingNavShell.swift takes an `active` flag, and the
// ring handle ties it to whether the handle is on screen. When it goes false the
// `TimelineView(.animation)` clock TEARS DOWN and a single still frame is drawn --
// "so the animated nav glyph never burns CPU off-screen" (#F11b, its own words). That
// is not an iOS nicety. A school Organisation is forty members in one table, and forty
// independent animation loops in a browser tab is the same waste on a laptop as it is
// on a phone.
//
// CameraFocusGlyph beside it (RingNavShell.swift) is the iris's own precedent, and it
// is the reason THE SMIL IN THE CANONICAL ASSET IS NOT SHIPPED. The canonical iris is a
// self-contained SVG with native `animateTransform` -- perfect for a design study, and
// wrong for a table: SMIL has no clock anybody else shares, no notion of whether it is
// on screen, and no answer to prefers-reduced-motion. The app did not embed its own
// asset's animation either; it re-clocked the same geometry through
// `TimelineView(.animation)` gated on `active && !reduceMotion`, falling back to
// `canvas(now: 0)`. This file is that gate, on the web, for the same drawing.
//
// So this module is that flag, on the web, in three parts:
//
//   ONE CLOCK FOR THE WHOLE TABLE, AND FOR BOTH MARKS. A single requestAnimationFrame
//   drives every visible glyph of either shape. Eighty glyphs are eighty draws inside
//   one frame callback, not eighty callbacks -- and the loop STOPS ENTIRELY when
//   nothing is visible rather than spinning on an empty list, which is the closest
//   thing the browser has to the TimelineView tearing down.
//
//   AN IntersectionObserver IS `active`. A row scrolled out of the table stops being
//   drawn, exactly as a handle that slid off screen does.
//
//   prefers-reduced-motion: reduce STOPS IT ALTOGETHER, and what is left on screen is
//   the still frame at t = 0 -- which is the same frame the app draws when `active` is
//   false. Nothing is redrawn to achieve that: views.js emits t = 0 as its markup, so
//   honouring the preference is a matter of never starting.
//
// WHY THIS IS NOT A SILENT FALLBACK. main.js's rule is that load-bearing features fail
// loud rather than degrade quietly, and this one deliberately degrades: a page with no
// requestAnimationFrame, no IntersectionObserver or no matchMedia gets the still marks
// and no error. That is allowed because both marks are DECORATION -- the licence a row
// holds is said by aria-pressed, by the fill, by the button's accessible name and by
// the cell's hint, and none of those depend on a single frame being drawn. A frozen
// glyph carries exactly as much information as a moving one.

// StreamMatrixGlyph's own rhythm. Duplicated from views.js on purpose: these are the
// clock's constants and those are the drawing's, and the two files are joined by the
// data-start / data-travel the markup carries rather than by a shared import that
// would make the renderer depend on the animation.
const PERIOD = 2.6;
const DELAYS = [0.2, 0.65, 1.0];

// THE IRIS'S OWN RHYTHM, transcribed from the canonical asset's `animateTransform`
// (docs/design/iris-shutter/iris-shutter-22x38.svg on main) attribute by attribute:
// one 3 s loop over six stops, holding open, closing, holding at the pinpoint, opening,
// holding again. -25.5 degrees of swing is the open pose and -5.5 the pinpoint -- the
// iris is never fully open and never fully shut, which is the design's own rule.
//
// SPLINE EASING, NOT LINEAR, and it is the half that would have been silently wrong.
// `calcMode="spline"` is what gives the close its weight and the reopen its snap; a
// linear ramp between the same numbers plays the same distance in the same time and
// reads as a different mechanism. The two that matter are the moving segments -- the
// close and the open -- and the three holds are between equal stops, so their easing
// cannot be observed and is carried anyway rather than special-cased away.
//
// Verified against the asset rather than trusted: the swing this computes was compared
// with the SMIL's own interpolation, sampled through setCurrentTime in Chromium at
// twenty points across the cycle. Worst disagreement 0.0038 degrees, which is the
// rounding of the transform this writes and not an easing error.
const IRIS_PERIOD = 3;
const IRIS_SWING = [-25.5, -25.5, -5.5, -5.5, -25.5, -25.5];
const IRIS_KEYTIMES = [0, 0.12, 0.38, 0.55, 0.85, 1];
const IRIS_SPLINES = [
  [0, 0, 1, 1],
  [0.55, 0, 0.45, 1],
  [0, 0, 1, 1],
  [0.3, 0, 0.25, 1],
  [0, 0, 1, 1],
];

// THE SEAM REPAINT'S OWN FADE, on its own stops and NOT on the swing's. It is visible
// near the open pose, where the blade overlap it corrects exists, and gone by the
// pinpoint, where the blades have tiled past each other and there is nothing to correct.
//
// LINEAR, AND THAT IS THE ASSET'S CHOICE RATHER THAN AN OMISSION HERE: the canonical's
// `<animate>` for opacity carries no calcMode at all, while the `<animateTransform>`
// beside it asks for spline. Copying the swing's easing onto it would be a fade the
// asset does not have.
const IRIS_SEAM_KEYTIMES = [0, 0.12, 0.3, 0.62, 0.85, 1];
const IRIS_SEAM_OPACITY = [1, 1, 0, 0, 1, 1];

// SMIL's keySplines are a CSS cubic-bezier by another name: P0 (0,0), P3 (1,1) and the
// four numbers are the two handles. Progress is y at the s where x reaches the segment
// time, so the curve has to be INVERTED rather than evaluated -- Newton first because
// it converges in two or three steps over almost all of the range, then bisection for
// the flat shoulders where the derivative goes to nothing and Newton would wander.
function ease([x1, y1, x2, y2], t) {
  if (t <= 0) return 0;
  if (t >= 1) return 1;
  const bezier = (a, b, s) => ((1 - s) * 3 * a + s * 3 * b) * (1 - s) * s + s * s * s;
  const slope = (a, b, s) =>
    3 * (1 - s) * (1 - s) * a + 6 * (1 - s) * s * (b - a) + 3 * s * s * (1 - b);
  let s = t;
  for (let i = 0; i < 8; i += 1) {
    const dx = bezier(x1, x2, s) - t;
    if (Math.abs(dx) < 1e-7) return bezier(y1, y2, s);
    const d = slope(x1, x2, s);
    if (Math.abs(d) < 1e-7) break;
    s -= dx / d;
  }
  let lo = 0;
  let hi = 1;
  s = t;
  for (let i = 0; i < 24 && hi - lo > 1e-7; i += 1) {
    if (bezier(x1, x2, s) < t) lo = s;
    else hi = s;
    s = (lo + hi) / 2;
  }
  return bezier(y1, y2, s);
}

// One stop table, walked once. `splines` is null for a linear track, which is what the
// seam fade is. frac() wraps the loop for the rain's reason exactly: a page left open
// for an hour is on the same stop as one a second in.
function trackAt(now, keyTimes, values, splines) {
  const cycles = now / IRIS_PERIOD;
  const t = cycles - Math.floor(cycles);
  let stop = 0;
  while (stop < keyTimes.length - 2 && t >= keyTimes[stop + 1]) stop += 1;
  const span = keyTimes[stop + 1] - keyTimes[stop];
  const local = span > 0 ? (t - keyTimes[stop]) / span : 0;
  const progress = splines ? ease(splines[stop], local) : local;
  return values[stop] + (values[stop + 1] - values[stop]) * progress;
}

// Where the blades sit at `now`, in degrees about each blade's own pin.
const irisSwing = (now) => trackAt(now, IRIS_KEYTIMES, IRIS_SWING, IRIS_SPLINES);

// How much of the seam repaint shows at `now`.
const irisSeam = (now) => trackAt(now, IRIS_SEAM_KEYTIMES, IRIS_SEAM_OPACITY, null);

// `env` is the window. Injected rather than reached for, so the whole of this can be
// driven under Node with fakes -- including the reduced-motion branch, which is the
// one branch a browser cannot easily be asked to take on demand.
export function createRain(env = globalThis) {
  const raf = typeof env.requestAnimationFrame === "function" ? env.requestAnimationFrame : null;
  const Observer = typeof env.IntersectionObserver === "function" ? env.IntersectionObserver : null;
  const reduced =
    typeof env.matchMedia === "function"
      ? Boolean(env.matchMedia("(prefers-reduced-motion: reduce)")?.matches)
      : false;

  // Every glyph currently painted, of EITHER shape, each with its own parts and its
  // own `on`. One list rather than two, because everything the clock does with a glyph
  // -- observe it, gate it on visibility, drop it on a repaint -- is the same for both
  // shapes, and only the last step, the draw, differs.
  let glyphs = [];
  let observer = null;
  let running = false;

  // The rain's law, one column at a time:
  //   y = startY + frac((now + delay) / period) * travel
  // Every cell of a column shares it -- they differ only by a fixed cell*step already
  // baked into the markup -- so the column moves as one <g> and this writes three
  // attributes per glyph rather than thirty-six.
  function drawRain(glyph, now) {
    for (let c = 0; c < glyph.parts.length; c += 1) {
      const cycles = (now + DELAYS[c % DELAYS.length]) / PERIOD;
      const y = glyph.start + (cycles - Math.floor(cycles)) * glyph.travel;
      glyph.parts[c].setAttribute("transform", `translate(0 ${y.toFixed(2)})`);
    }
  }

  // The iris's law: ONE swing, SEVEN blades. Every blade sits at the same angle at any
  // instant -- a real actuation ring drives them together, which is the whole physical
  // model -- so the angle is computed ONCE per glyph and written to each of them. Six
  // are the mechanism; the seventh is the seam repaint, which rides the same swing and
  // carries its own fade.
  //
  // SEVEN WRITES AND NOT ONE, and it is worth saying why the obvious saving is wrong.
  // Each blade rotates about ITS OWN pin, inside its own 60-degree-rotated frame, so
  // the transforms are the same string in seven different coordinate systems. Hoisting
  // one rotation onto the shared parent would spin the entire mechanism about the
  // optical centre instead -- a turning iris rather than a breathing one.
  function drawIris(glyph, now) {
    const transform = `rotate(${irisSwing(now).toFixed(2)} ${glyph.pivot} 0)`;
    for (let b = 0; b < glyph.parts.length; b += 1) {
      glyph.parts[b].setAttribute("transform", transform);
    }
    // The seam's fade is on its own stops and its own (linear) track, so it is a second
    // write rather than something derivable from the swing.
    glyph.seam?.setAttribute("opacity", irisSeam(now).toFixed(3));
  }

  // ONE FRAME FOR EVERY VISIBLE GLYPH OF BOTH SHAPES, then the loop re-arms ONLY if
  // something is still visible. `running` is cleared first so a glyph coming into view
  // during this very frame can re-arm it rather than being dropped until the next
  // scroll.
  function tick(ms) {
    running = false;
    const now = ms / 1000;
    let anyLive = false;
    for (const glyph of glyphs) {
      if (!glyph.on) continue;
      anyLive = true;
      if (glyph.kind === "iris") drawIris(glyph, now);
      else drawRain(glyph, now);
    }
    if (anyLive) start();
  }

  function start() {
    if (running || !raf) return;
    running = true;
    raf(tick);
  }

  function onIntersect(entries) {
    for (const entry of entries) {
      const glyph = glyphs.find((g) => g.svg === entry.target);
      if (glyph) glyph.on = Boolean(entry.isIntersecting);
    }
    start();
  }

  // Called after every repaint of the table, because a repaint replaces every node in
  // it -- the glyphs this was driving a moment ago are detached and the ones on screen
  // are new. Re-scanning is what keeps the clock pointed at what is actually painted;
  // holding stale nodes would animate a table nobody can see.
  return {
    mount(root) {
      observer?.disconnect();
      observer = null;
      glyphs = [];
      // NOTHING TO START. Reduced motion, or a page with no clock at all: the still
      // frames views.js emitted are already the frames the app draws when inactive, so
      // leaving them alone is the whole of the behaviour. Both marks are drawn at t = 0
      // in the markup, so this holds for the iris exactly as it did for the rain.
      if (reduced || !raf || !root?.querySelectorAll) return;
      // TWO SCANS, ONE LIST. Each shape says what it is with its own attribute, and
      // carries the geometry its draw needs on the <svg> -- data-start / data-travel
      // for the rain, data-pivot for the iris -- so neither file has to re-derive a
      // number the other one already knows.
      const rain = [...(root.querySelectorAll("svg[data-rain]") ?? [])];
      const irises = [...(root.querySelectorAll("svg[data-iris]") ?? [])];
      if (rain.length === 0 && irises.length === 0) return;
      observer = Observer ? new Observer(onIntersect) : null;
      // Live until the observer says otherwise. Its first callback arrives within a
      // frame or two; without an observer at all every painted glyph runs, which is a
      // browser old enough to lack one getting the marks without the saving.
      for (const svg of rain) {
        glyphs.push({
          svg,
          kind: "rain",
          parts: [...(svg.querySelectorAll("g[data-col]") ?? [])],
          start: Number(svg.getAttribute("data-start")),
          travel: Number(svg.getAttribute("data-travel")),
          on: true,
        });
        observer?.observe(svg);
      }
      for (const svg of irises) {
        glyphs.push({
          svg,
          kind: "iris",
          parts: [...(svg.querySelectorAll("g[data-blade]") ?? [])],
          seam: svg.querySelector?.("g[data-seam]") ?? null,
          pivot: Number(svg.getAttribute("data-pivot")),
          on: true,
        });
        observer?.observe(svg);
      }
      start();
    },
    // Test seams. `glyphs` is what the clock believes is painted, and `reduced` is the
    // branch that draws nothing -- both are assertions a fake DOM can make and a real
    // browser cannot.
    get tracked() {
      return glyphs;
    },
    get reduced() {
      return reduced;
    },
  };
}
