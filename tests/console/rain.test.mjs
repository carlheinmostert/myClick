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

function fakeRoot(glyphs) {
  return { querySelectorAll: (selector) => (selector === "svg[data-rain]" ? glyphs : []) };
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

test("a table with no streaming marks in it starts nothing at all", () => {
  const env = fakeWindow();
  const rain = createRain(env);
  rain.mount(fakeRoot([]));
  assert.equal(env.frames.length, 0);
  assert.deepEqual(rain.tracked, []);
});
