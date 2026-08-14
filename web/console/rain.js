// THE STREAMING MARK ACTUALLY RAINS (A35), and it carries the app's own discipline
// with it.
//
// StreamMatrixGlyph in ios/MyClick/RingNavShell.swift takes an `active` flag, and the
// ring handle ties it to whether the handle is on screen. When it goes false the
// `TimelineView(.animation)` clock TEARS DOWN and a single still frame is drawn --
// "so the animated nav glyph never burns CPU off-screen" (#F11b, its own words). That
// is not an iOS nicety. A school Organisation is forty members in one table, and forty
// independent animation loops in a browser tab is the same waste on a laptop as it is
// on a phone.
//
// So this module is that flag, on the web, in three parts:
//
//   ONE CLOCK FOR THE WHOLE TABLE. A single requestAnimationFrame drives every
//   visible glyph. Forty glyphs are forty draws inside one frame callback, not forty
//   callbacks -- and the loop STOPS ENTIRELY when nothing is visible rather than
//   spinning on an empty list, which is the closest thing the browser has to the
//   TimelineView tearing down.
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
// requestAnimationFrame, no IntersectionObserver or no matchMedia gets the still mark
// and no error. That is allowed because the mark is DECORATION -- the licence a row
// holds is said by aria-pressed, by the fill, by the button's accessible name and by
// the cell's hint, and none of those depend on a single frame being drawn. A frozen
// glyph carries exactly as much information as a moving one.

// StreamMatrixGlyph's own rhythm. Duplicated from views.js on purpose: these are the
// clock's constants and those are the drawing's, and the two files are joined by the
// data-start / data-travel the markup carries rather than by a shared import that
// would make the renderer depend on the animation.
const PERIOD = 2.6;
const DELAYS = [0.2, 0.65, 1.0];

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

  // Every glyph currently painted, each with its own columns and its own `on`.
  let glyphs = [];
  let observer = null;
  let running = false;

  // The app's law, one column at a time:
  //   y = startY + frac((now + delay) / period) * travel
  // Every cell of a column shares it -- they differ only by a fixed cell*step already
  // baked into the markup -- so the column moves as one <g> and this writes three
  // attributes per glyph rather than thirty-six.
  function draw(glyph, now) {
    for (let c = 0; c < glyph.columns.length; c += 1) {
      const cycles = (now + DELAYS[c % DELAYS.length]) / PERIOD;
      const y = glyph.start + (cycles - Math.floor(cycles)) * glyph.travel;
      glyph.columns[c].setAttribute("transform", `translate(0 ${y.toFixed(2)})`);
    }
  }

  // ONE FRAME FOR EVERY VISIBLE GLYPH, then the loop re-arms ONLY if something is
  // still visible. `running` is cleared first so a glyph coming into view during this
  // very frame can re-arm it rather than being dropped until the next scroll.
  function tick(ms) {
    running = false;
    const now = ms / 1000;
    let anyLive = false;
    for (const glyph of glyphs) {
      if (!glyph.on) continue;
      anyLive = true;
      draw(glyph, now);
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
      // frame views.js emitted is already the frame the app draws when inactive, so
      // leaving it alone is the whole of the behaviour.
      if (reduced || !raf || !root?.querySelectorAll) return;
      const found = [...(root.querySelectorAll("svg[data-rain]") ?? [])];
      if (found.length === 0) return;
      observer = Observer ? new Observer(onIntersect) : null;
      for (const svg of found) {
        glyphs.push({
          svg,
          columns: [...(svg.querySelectorAll("g[data-col]") ?? [])],
          start: Number(svg.getAttribute("data-start")),
          travel: Number(svg.getAttribute("data-travel")),
          // Live until the observer says otherwise. Its first callback arrives within
          // a frame or two; without an observer at all every painted glyph runs, which
          // is a browser old enough to lack one getting the rain without the saving.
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
