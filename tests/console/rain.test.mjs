// THE STREAMING MARK'S CLOCK, AND THE DISCIPLINE IT INHERITED FROM THE APP.
//
// StreamMatrixGlyph takes an `active` flag and the ring handle ties it to whether the
// handle is on screen, so "the animated nav glyph never burns CPU off-screen" (#F11b).
// A school Organisation is forty members in one table; forty independent animation
// loops in a browser tab is the same waste on a laptop as it is on a phone.
//
// Every branch below is one a real browser cannot easily be asked to take on demand --
// reduced motion, a missing IntersectionObserver, a row scrolled away -- which is
// exactly why createRain takes its window as an argument instead of reaching for
// globals. The FRAME ITSELF is arithmetic and is checked against the app's own law.
//
// A40 -- THIS FILE STILL OWNS THE RAIN, AND THE CLOCK NOW DRIVES TWO SHAPES. The iris
// in the Photographer toggle rides the same requestAnimationFrame, the same
// IntersectionObserver and the same reduced-motion gate. What is asserted HERE is that
// none of that changed for the rain, and that the sharing is real rather than two
// clocks in one file -- the mixed-table cases at the bottom. The iris's own arithmetic
// (its swing, its easing, its six blades) is tests/console/iris.test.mjs.

import { test } from "node:test";
import assert from "node:assert/strict";
import { createRain } from "../../web/console/rain.js";

// A glyph as views.js emits one: three columns, the geometry on the <svg>.
function fakeGlyph({ start = -24.32, travel = 33.58 } = {}) {
  const columns = [0, 1, 2].map((col) => ({
    col,
    transform: null,
    setAttribute(name, value) {
      if (name === "transform") this.transform = value;
    },
  }));
  return {
    attrs: { "data-start": String(start), "data-travel": String(travel) },
    columns,
    getAttribute(name) {
      return this.attrs[name] ?? null;
    },
    querySelectorAll: (selector) => (selector === "g[data-col]" ? columns : []),
  };
}

// An iris as views.js emits one: six blades, the pivot on the <svg>. Enough of one for
// the mixed-table cases here; iris.test.mjs drives the shape properly.
function fakeIris() {
  const blades = [0, 1, 2, 3, 4, 5, 6].map((blade) => ({
    blade,
    transform: null,
    setAttribute(name, value) {
      if (name === "transform") this.transform = value;
    },
  }));
  const seam = {
    opacity: null,
    setAttribute(name, value) {
      if (name === "opacity") this.opacity = value;
    },
  };
  return {
    blades,
    seam,
    getAttribute: (name) => (name === "data-pivot" ? "9.6" : null),
    querySelectorAll: (selector) => (selector === "g[data-blade]" ? blades : []),
    querySelector: (selector) => (selector === "g[data-seam]" ? seam : null),
  };
}

// TWO SELECTORS, BECAUSE THE MODULE MAKES TWO SCANS. A root answering the same list to
// both would let a stream-only clock pass the mixed cases by drawing the rain twice.
function fakeRoot(glyphs, irises = []) {
  return {
    querySelectorAll: (selector) => {
      if (selector === "svg[data-rain]") return glyphs;
      if (selector === "svg[data-iris]") return irises;
      return [];
    },
  };
}

// A window with only what createRain asks of it. `frames` collects the pending
// callbacks so a test can advance the clock by hand rather than waiting for one.
function fakeWindow({ reduced = false, observer = true } = {}) {
  const frames = [];
  const observed = [];
  let onIntersect = null;
  const env = {
    frames,
    observed,
    fire: (entries) => onIntersect?.(entries),
    disconnects: 0,
    requestAnimationFrame: (fn) => frames.push(fn),
    matchMedia: (query) => ({ matches: reduced && query.includes("prefers-reduced-motion") }),
  };
  if (observer) {
    env.IntersectionObserver = class {
      constructor(fn) {
        onIntersect = fn;
      }
      observe(node) {
        observed.push(node);
      }
      disconnect() {
        env.disconnects += 1;
      }
    };
  }
  return env;
}

// One frame, at `seconds`. requestAnimationFrame hands milliseconds.
function advance(env, seconds) {
  const pending = env.frames.splice(0, env.frames.length);
  for (const fn of pending) fn(seconds * 1000);
  return pending.length;
}

test("THE FRAME IS THE APP'S OWN LAW, one transform per column", () => {
  // y = startY + frac((now + delay) / period) * travel, delays 0.2 / 0.65 / 1.0 on a
  // 2.6s period. Every cell of a column moves by the same amount -- they differ only
  // by a fixed cell*step already baked into the markup -- so the column translates as
  // one body and this writes THREE attributes per glyph per frame, not thirty-six.
  const env = fakeWindow();
  const glyph = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph]));
  advance(env, 0);

  const at = (delay) => {
    const cycles = (0 + delay) / 2.6;
    return (-24.32 + (cycles - Math.floor(cycles)) * 33.58).toFixed(2);
  };
  assert.deepEqual(
    glyph.columns.map((c) => c.transform),
    [`translate(0 ${at(0.2)})`, `translate(0 ${at(0.65)})`, `translate(0 ${at(1.0)})`],
  );
});

test("IT RECYCLES RATHER THAN RUNNING AWAY, so the rain never leaves the box", () => {
  // frac() is the whole of the wrap: a column an hour in sits in the same band as one
  // a second in. Without it the glyph would translate off screen forever and the mark
  // would simply vanish on a page left open.
  const env = fakeWindow();
  const glyph = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph]));

  advance(env, 2.6); // exactly one period
  const afterOne = glyph.columns.map((c) => c.transform);
  advance(env, 2.6 * 1000 + 2.6); // a thousand periods later
  assert.deepEqual(glyph.columns.map((c) => c.transform), afterOne);
  for (const column of glyph.columns) {
    const y = Number(column.transform.match(/-?[\d.]+/g).pop());
    assert.ok(y >= -24.32 && y <= -24.32 + 33.58, `a column ran out of its travel at ${y}`);
  }
});

test("ONE CLOCK DRIVES EVERY GLYPH, not one loop each", () => {
  // Forty members is forty draws inside ONE frame callback. A loop per glyph is the
  // shape this exists to avoid, and the count of pending callbacks is the only honest
  // way to say so.
  const env = fakeWindow();
  const glyphs = [fakeGlyph(), fakeGlyph(), fakeGlyph()];
  const rain = createRain(env);
  rain.mount(fakeRoot(glyphs));

  assert.equal(env.frames.length, 1, "each glyph started its own loop");
  advance(env, 1);
  assert.equal(env.frames.length, 1, "the re-arm forked the loop");
  for (const glyph of glyphs) {
    assert.ok(glyph.columns[0].transform, "a glyph was registered and never drawn");
  }
});

test("A ROW SCROLLED AWAY STOPS BEING DRAWN -- the handle's `active` flag, on the web", () => {
  const env = fakeWindow();
  const [visible, gone] = [fakeGlyph(), fakeGlyph()];
  const rain = createRain(env);
  rain.mount(fakeRoot([visible, gone]));
  assert.deepEqual(env.observed, [visible, gone], "the glyphs were not observed at all");

  env.fire([{ target: gone, isIntersecting: false }]);
  advance(env, 1);
  const frozen = gone.columns.map((c) => c.transform);
  advance(env, 2);
  assert.deepEqual(gone.columns.map((c) => c.transform), frozen, "an off-screen glyph kept drawing");
  assert.notDeepEqual(
    visible.columns.map((c) => c.transform),
    frozen,
    "the visible glyph stopped with the hidden one",
  );
});

test("AND WITH NOTHING VISIBLE THE LOOP STOPS ENTIRELY, rather than spinning on an empty list", () => {
  // The closest thing a browser has to the TimelineView tearing down. A table
  // scrolled past should cost nothing at all, not one empty callback per frame.
  const env = fakeWindow();
  const glyph = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph]));

  env.fire([{ target: glyph, isIntersecting: false }]);
  advance(env, 1);
  assert.equal(env.frames.length, 0, "the clock kept running with nothing to draw");

  // And it starts again when the row comes back, or the rain would never resume.
  env.fire([{ target: glyph, isIntersecting: true }]);
  assert.equal(env.frames.length, 1, "scrolling back did not restart the clock");
});

test("prefers-reduced-motion: reduce STOPS IT ALTOGETHER, and leaves the frame at t = 0", () => {
  // Nothing is redrawn to honour the preference: views.js emits t = 0 as its markup,
  // which is the same frame the app draws when `active` is false. So honouring it is a
  // matter of never starting -- no clock, no observer, no transform written.
  const env = fakeWindow({ reduced: true });
  const glyph = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph]));

  assert.equal(rain.reduced, true);
  assert.equal(env.frames.length, 0, "a clock started under reduced motion");
  assert.deepEqual(env.observed, [], "an observer was attached under reduced motion");
  assert.deepEqual(
    glyph.columns.map((c) => c.transform),
    [null, null, null],
    "reduced motion moved the rain off the still frame the markup already carried",
  );
});

test("a page with no requestAnimationFrame gets the still mark and no error", () => {
  // Allowed to degrade quietly, which the console's rules otherwise forbid: the mark
  // is DECORATION. What licence a row holds is said by aria-pressed, by the fill, by
  // the button's accessible name and by the cell's hint, and a frozen glyph carries
  // exactly as much of that as a moving one. This is also every test in tests/console,
  // where main.js runs against a page stub.
  const rain = createRain({});
  rain.mount(fakeRoot([fakeGlyph()]));
  assert.deepEqual(rain.tracked, []);
});

test("no IntersectionObserver means the rain runs, it just does not stop off-screen", () => {
  // A browser old enough to lack one still gets the mark. Silently drawing nothing
  // would be the worse trade: the saving is an optimisation, the mark is the feature.
  const env = fakeWindow({ observer: false });
  const glyph = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph]));

  advance(env, 1);
  assert.ok(glyph.columns[0].transform, "the rain did not run without an observer");
});

test("A REPAINT RE-POINTS THE CLOCK, or the rain stops dead on the first write", () => {
  // Every licence write re-reads the Members region and replaces every node in the
  // tbody, so the glyphs the clock was driving are detached and the ones on screen are
  // new. Holding the old nodes would animate a table nobody can see.
  const env = fakeWindow();
  const first = fakeGlyph();
  const rain = createRain(env);
  rain.mount(fakeRoot([first]));

  const second = fakeGlyph();
  rain.mount(fakeRoot([second]));
  assert.equal(env.disconnects, 1, "the old observer was left watching detached nodes");
  assert.deepEqual(rain.tracked.map((g) => g.svg), [second], "the clock is still on the old paint");

  advance(env, 1);
  assert.ok(second.columns[0].transform, "the new paint was never drawn");
});

test("a table with no marks of EITHER shape in it starts nothing at all", () => {
  const env = fakeWindow();
  const rain = createRain(env);
  rain.mount(fakeRoot([], []));
  assert.equal(env.frames.length, 0);
  assert.deepEqual(rain.tracked, []);
});

// ---------------------------------------------------------------------------
// A40 -- ONE CLOCK, TWO SHAPES.
//
// The Licence column draws both marks on every row it can write, so the realistic table
// is a mixed one: forty rains and forty irises. These cases assert the SHARING, which is
// the whole reason the iris landed in this module rather than in one of its own -- a
// second requestAnimationFrame loop beside this one would have doubled exactly the cost
// this file exists to keep down.
// ---------------------------------------------------------------------------

test("BOTH SHAPES RIDE ONE CLOCK, not one loop each", () => {
  const env = fakeWindow();
  const glyphs = [fakeGlyph(), fakeGlyph()];
  const irises = [fakeIris(), fakeIris()];
  const rain = createRain(env);
  rain.mount(fakeRoot(glyphs, irises));

  assert.equal(env.frames.length, 1, "the shapes started separate loops");
  assert.equal(rain.tracked.length, 4, "the clock is not tracking every painted mark");
  advance(env, 1);
  assert.equal(env.frames.length, 1, "the re-arm forked the loop");
  for (const glyph of glyphs) assert.ok(glyph.columns[0].transform, "a rain glyph was never drawn");
  for (const iris of irises) assert.ok(iris.blades[0].transform, "an iris glyph was never drawn");
});

test("AND ONE FRAME DRAWS THEM BOTH, so a mixed table costs one callback", () => {
  // The count is the only honest way to say it: four marks, one pending callback, and
  // every one of them moved by the same advance.
  const env = fakeWindow();
  const glyph = fakeGlyph();
  const iris = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph], [iris]));

  const drawn = advance(env, 1);
  assert.equal(drawn, 1, "a mixed table cost more than one frame callback");
  assert.ok(glyph.columns[0].transform);
  assert.ok(iris.blades[0].transform);
});

test("an iris scrolled away stops being drawn, exactly as a rain does", () => {
  // The observer is shared, so the `active` flag reaches the iris without the iris
  // knowing anything about it.
  const env = fakeWindow();
  const glyph = fakeGlyph();
  const iris = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph], [iris]));
  assert.deepEqual(env.observed, [glyph, iris], "both shapes were not observed");

  env.fire([{ target: iris, isIntersecting: false }]);
  advance(env, 1);
  const frozen = iris.blades.map((b) => b.transform);
  advance(env, 2);
  assert.deepEqual(iris.blades.map((b) => b.transform), frozen, "an off-screen iris kept drawing");
  assert.ok(glyph.columns[0].transform, "the rain stopped with the hidden iris");
});

test("reduced motion stops BOTH shapes, and leaves both markups where they were", () => {
  const env = fakeWindow({ reduced: true });
  const glyph = fakeGlyph();
  const iris = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([glyph], [iris]));

  assert.equal(env.frames.length, 0, "a clock started under reduced motion");
  assert.deepEqual(
    iris.blades.map((b) => b.transform),
    Array(7).fill(null),
    "reduced motion moved the iris off the still frame the markup already carried",
  );
  assert.equal(iris.seam.opacity, null, "reduced motion still faded the seam layer");
  assert.deepEqual(glyph.columns.map((c) => c.transform), [null, null, null]);
});

test("a table of irises and NO rain still runs, which a stream-only scan would not", () => {
  // The narrow case that catches a half-applied change: an early return on an empty
  // rain list would leave every iris in the table frozen and nothing else would say so.
  const env = fakeWindow();
  const iris = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([], [iris]));

  assert.equal(env.frames.length, 1, "a table with only irises started no clock");
  advance(env, 1);
  assert.ok(iris.blades[0].transform, "the iris was registered and never drawn");
});
