// THE IRIS SHUTTER'S CLOCK AND ITS DRAWING (A40).
//
// The Photographer toggle wears the mark the camera destination wears in the app: six
// blades on fixed pivot pins, breathing between an open pose and a lit pinpoint on a 3 s
// loop. The canonical asset is docs/design/iris-shutter/iris-shutter-22x38.svg on main,
// and it animates itself with SMIL.
//
// WE DO NOT SHIP THAT SMIL, AND THIS FILE IS WHY THAT IS SAFE RATHER THAN A REDRAW.
// SMIL has no clock anybody else shares, no notion of whether it is on screen, and no
// answer to prefers-reduced-motion -- three properties rain.js was written to have and a
// table of forty rows cannot do without. So the same GEOMETRY is re-clocked through the
// shared requestAnimationFrame, exactly as CameraFocusGlyph re-clocks it through
// TimelineView in the app rather than embedding the asset.
//
// Which means the risk is drift: a mark that looks like the app's and moves differently
// is worse than one that plainly does not match. Two things are pinned against the
// asset here -- the still frame the markup carries, and the eased swing at every stop --
// and the swing was additionally measured against the SMIL's own interpolation in
// Chromium, sampled through setCurrentTime at twenty points across the cycle. Worst
// disagreement 0.0038 degrees, which is the two-decimal rounding of the transform the
// clock writes rather than an easing error.
//
// The seams are rain.test.mjs's, deliberately: same fake window, same hand-advanced
// frames, same assertions about a branch a real browser cannot be asked to take.

import { test } from "node:test";
import assert from "node:assert/strict";
import { createRain } from "../../web/console/rain.js";
import { irisGlyph } from "../../web/console/views.js";

// ---------------------------------------------------------------------------
// The drawing
// ---------------------------------------------------------------------------

test("THE GEOMETRY IS THE CANONICAL ASSET'S, not a redrawing of it", () => {
  const svg = irisGlyph(22, "acc-1");
  // The mechanism: 2.6x larger than the frame and turned 30 degrees, which is what puts
  // all six pivot pins outside the 22x38 window so the blades enter from the edges.
  //
  // CENTRED AT 9.2 AND NOT 11, which is the app's correction rather than the asset's
  // geometry: at the rest pose the aperture sits ~1.8pt right of optical centre, so
  // CameraFocusGlyph shifts the mechanism left by exactly that to balance the margins in
  // the slot. Same slot here, same correction -- see mechanismCenterOffsetX.
  assert.match(svg, /<g transform="translate\(9\.2 19\) rotate\(30\) scale\(2\.6\)">/);
  // The blade, character for character out of the asset: a cutting-edge arc of radius
  // 6.8, the quadratic leading edge, the outer rim arc at 10.6, and the root cap.
  assert.ok(
    svg.includes(
      'd="M8.38 -2.89 A6.8 6.8 0 0 1 -2.4 -2.42 Q-1.87 4.74 2.74 10.24 A10.6 10.6 0 0 0 10.08 -3.28 Q9.4 -3.6 8.38 -2.89 Z"',
    ),
    "the blade path is not the canonical one",
  );
  // Six pins, one every 60 degrees.
  for (const pin of [0, 60, 120, 180, 240, 300]) {
    assert.ok(svg.includes(`<g transform="rotate(${pin})">`), `no blade on the ${pin} degree pin`);
  }
  // Seven blades: the six on the pins, and the seam repaint riding blade 0's.
  assert.equal((svg.match(/<g data-blade="\d"/g) ?? []).length, 7);
});

test("THE MARKUP IS THE STILL FRAME AT t = 0, which is the open pose", () => {
  // The frame reduced motion leaves on screen, and the frame a page with no clock shows
  // -- the same one the app draws with its own clock torn down. -25.5 degrees of swing
  // is the open pose; the loop holds there through the first 12% of every cycle, so t=0
  // is genuinely a resting frame rather than an arbitrary instant.
  const svg = irisGlyph(22, "acc-1");
  assert.equal((svg.match(/transform="rotate\(-25\.5 9\.6 0\)"/g) ?? []).length, 7);
  // The seam repaint is fully visible at the open pose, which is where the overlap it
  // corrects exists, so its still frame is opacity 1.
  assert.match(svg, /data-seam opacity="1"/);
  // And the one number the clock needs is carried on the glyph rather than re-derived,
  // so the drawing and the animation cannot drift apart.
  assert.match(svg, /data-iris data-pivot="9\.6"/);
});

test("IT IS THE SAME OPTICAL SIZE AS THE RAIN BESIDE IT, on the canonical 22:38 frame", () => {
  // px is the HEIGHT for both marks, and the width follows the frame. A pair that
  // disagreed here would need one of them nudged in CSS forever.
  const svg = irisGlyph(22, "acc-1");
  assert.match(svg, /width="12\.7" height="22" viewBox="0 0 22 38"/);
});

test("IT IS MONOCHROME currentColor, so the held state inverts it", () => {
  // The canonical asset is a white radial flood behind dark gradient blades with grey
  // bevels. None of that can live in this column: `aria-pressed="true"` fills the button
  // and sets `color: var(--bg)`, so a mark carrying its own colours would sit unchanged
  // on an inverted button while the rain beside it flipped.
  const svg = irisGlyph(22, "acc-1");
  assert.ok(!/#[0-9a-f]{3,6}/i.test(svg), "a hard-coded colour survived the flattening");
  assert.ok(!/url\(#[^)]*(grad|throat|edge|lead)/i.test(svg), "a gradient survived, and cannot invert");
  assert.match(svg, /fill="currentColor"/);
});

test("AND THE SEAM REPAINT IS CARRIED, because with translucent blades it is visible", () => {
  // The canonical carries a SEVENTH blade: a wedge-clipped repaint of blade 0 that
  // restores correct stacking over blade 5's tip near the open pose, fading out during
  // the close. Two-dimensional stacking cannot close the cyclic loop -- real irises flex
  // in 3-D -- and this is the patch.
  //
  // IT WAS DROPPED ONCE, ON A MEASUREMENT THAT WAS TRUE OF A DIFFERENT DRAWING. Against
  // flat OPAQUE blades the six-blade union is identical whatever order they stack in, no
  // pixel's coverage changed, and the layer was dead weight -- measured, and correct for
  // that drawing. The shipped blades are translucent (the app's own polarity), so
  // overlaps accumulate and the answer inverts: re-measured at 30px, 3x device pixel
  // ratio, twenty points across the cycle, 5.62% of pixels differ, 2743 of them by more
  // than 16/255, worst channel delta 51/255. A visible wedge, not a rounding artefact.
  const svg = irisGlyph(22, "acc-1");
  assert.equal((svg.match(/<g data-blade="\d"/g) ?? []).length, 7, "the seam repaint is missing");
  assert.match(svg, /<clipPath id="[^"]+-seam">/, "the seam wedge clip is missing");
  assert.match(svg, /<g clip-path="url\(#[^)]+-seam\)" data-seam opacity="1">/);
});

test("EVERY GLYPH OWNS ITS DEFS, or one row's blades reference another row's path", () => {
  // A <use> resolves against the WHOLE DOCUMENT. The canonical asset hard-codes its ids,
  // which is right for one file on a page and wrong for forty rows in a table: thirty-
  // nine of them would point at the first row's path.
  const one = irisGlyph(22, "acc-1");
  const two = irisGlyph(22, "acc-2");
  const idOf = (svg) => svg.match(/<g id="([^"]+)-blade"/)[1];
  assert.notEqual(idOf(one), idOf(two), "two rows minted the same blade id");
  assert.equal((one.match(new RegExp(`href="#${idOf(one)}-blade"`, "g")) ?? []).length, 7);
  // The seam clip is a second document-wide name on the same glyph, and it collides the
  // same way if it is not keyed too.
  assert.notEqual(
    one.match(/<clipPath id="([^"]+)-seam"/)[1],
    two.match(/<clipPath id="([^"]+)-seam"/)[1],
    "two rows share one seam clip id",
  );
  // Same key, same id: the renderer is called again on every repaint and an id that
  // moved each time would churn the document for nothing.
  assert.equal(idOf(irisGlyph(22, "acc-1")), idOf(one));
});

test("a key that is not a legal id is REDUCED to one, not escaped into one", () => {
  // The key is a database id. An attribute-escaped id would still be a broken
  // `url(#...)` reference and a raw one would be an injection, so the characters an id
  // may not hold are dropped and a hash of the original keeps two keys apart that
  // differ only in what was dropped.
  const hostile = irisGlyph(22, `x" onclick="alert(1)`);
  assert.ok(!hostile.includes(`onclick="alert(1)"`));
  assert.match(hostile, /<g id="iris-[A-Za-z0-9_-]+-blade"/);
  assert.match(hostile, /<clipPath id="iris-[A-Za-z0-9_-]+-seam"/);
  assert.notEqual(
    hostile.match(/<g id="([^"]+)-blade"/)[1],
    irisGlyph(22, `x' onclick='alert(1)`).match(/<g id="([^"]+)-blade"/)[1],
    "two keys that differ only in stripped characters collided",
  );
});

// ---------------------------------------------------------------------------
// The clock
// ---------------------------------------------------------------------------

function fakeIris({ pivot = "9.6" } = {}) {
  const blades = [0, 1, 2, 3, 4, 5, 6].map((blade) => ({
    blade,
    transform: null,
    setAttribute(name, value) {
      if (name === "transform") this.transform = value;
    },
  }));
  // The seam layer is the seventh blade's WRAPPER: it takes the fade, while the blade
  // inside it takes the swing like any other.
  const seam = {
    opacity: null,
    setAttribute(name, value) {
      if (name === "opacity") this.opacity = value;
    },
  };
  return {
    blades,
    seam,
    getAttribute: (name) => (name === "data-pivot" ? pivot : null),
    querySelectorAll: (selector) => (selector === "g[data-blade]" ? blades : []),
    querySelector: (selector) => (selector === "g[data-seam]" ? seam : null),
  };
}

function fakeRoot(irises) {
  return {
    querySelectorAll: (selector) => (selector === "svg[data-iris]" ? irises : []),
  };
}

// A window with only what createRain asks of it. Lifted from rain.test.mjs on purpose:
// the two shapes share a clock, so they should be driven through the same seams.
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

function advance(env, seconds) {
  const pending = env.frames.splice(0, env.frames.length);
  for (const fn of pending) fn(seconds * 1000);
  return pending.length;
}

const angleAt = (iris) => Number(iris.blades[0].transform.match(/-?[\d.]+/)[0]);

test("EVERY BLADE, ONE SWING -- the mechanism has a single degree of freedom", () => {
  // A real actuation ring drives every blade together, which is the physical model the
  // whole drawing rests on. Different angles in one frame would be independent blades,
  // which is not a mechanism. The seam repaint rides the same swing: it IS blade 0,
  // drawn a second time.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));
  advance(env, 0.7);

  const written = iris.blades.map((b) => b.transform);
  assert.equal(written.length, 7, "the clock is not driving all seven blades");
  assert.equal(new Set(written).size, 1, "the blades were driven to different angles");
  assert.match(written[0], /^rotate\(-?\d+\.\d+ 9\.6 0\)$/, "the pivot is not the one on the glyph");
});

test("THE SEAM FADES ON ITS OWN STOPS, which are not the swing's", () => {
  // The repaint corrects an overlap that exists near the OPEN pose and does not exist at
  // the pinpoint, so it is fully drawn at rest and gone by the time the iris is shut.
  // Its keyTimes (0, .12, .3, .62, .85, 1) are deliberately not the swing's, and its
  // track is LINEAR -- the canonical's <animate> carries no calcMode while the
  // <animateTransform> beside it asks for spline. Reading the fade off the swing would
  // be a different animation that happens to start and end in the same places.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  const at = (fraction) => {
    advance(env, fraction * 3);
    return Number(iris.seam.opacity);
  };
  assert.equal(at(0), 1, "the seam is not drawn at the open pose");
  assert.equal(at(0.12), 1, "the seam faded during the hold open");
  assert.equal(at(0.3), 0, "the seam had not gone by the time the iris shut");
  assert.equal(at(0.62), 0, "the seam came back during the pinpoint hold");
  assert.equal(at(0.85), 1, "the seam had not returned by the time the iris reopened");
  // Linear across the fade, which is what tells it apart from the eased swing: halfway
  // through 0.12 -> 0.3 is halfway down.
  assert.ok(Math.abs(at(0.21) - 0.5) < 0.01, "the seam fade is not linear");
  // And it never leaves the range an opacity may take.
  for (let step = 0; step <= 60; step += 1) {
    const value = at(step / 60);
    assert.ok(value >= 0 && value <= 1, `the seam opacity left its range at ${value}`);
  }
});

test("a glyph with no seam layer is driven without one, rather than throwing", () => {
  // Not a silent fallback: this module is allowed to degrade because the mark is
  // decoration. What it must not do is take the whole table's clock down over one
  // glyph's missing layer -- forty rows would stop moving over one.
  const env = fakeWindow();
  const iris = fakeIris();
  iris.querySelector = () => null;
  createRain(env).mount(fakeRoot([iris]));
  advance(env, 0.7);
  assert.ok(iris.blades[0].transform, "the blades stopped because the seam was absent");
});

test("THE SWING IS THE ASSET'S FOUR PHASES, holding at both ends", () => {
  // values -25.5, -25.5, -5.5, -5.5, -25.5, -25.5 over keyTimes 0, .12, .38, .55, .85, 1
  // on a 3 s loop. The two holds are what stop it reading as a metronome, and they are
  // the easiest thing to lose in a re-clocking, because a linear ramp between the same
  // two numbers looks superficially right.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  const at = (seconds) => {
    advance(env, seconds);
    return angleAt(iris);
  };
  // Open, and held open through the first 12%.
  assert.equal(at(0), -25.5);
  assert.equal(at(0.12 * 3), -25.5);
  // Closed to the pinpoint by 38%, and held there to 55%.
  assert.equal(at(0.38 * 3), -5.5);
  assert.equal(at(0.55 * 3), -5.5);
  // Open again by 85%, and held to the end of the loop.
  assert.equal(at(0.85 * 3), -25.5);
  assert.equal(at(0.999 * 3), -25.5);
});

test("AND IT IS EASED, not a linear ramp between the stops", () => {
  // calcMode="spline" with keySplines 0.55 0 0.45 1 on the close. At the MIDPOINT of a
  // symmetric ease-in-out the eased value equals the linear one, so the midpoint proves
  // nothing -- the quarter points are where a linear ramp gives itself away. Eased, the
  // first quarter of the close has travelled markedly less than a quarter of the way.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  const closeStart = 0.12 * 3;
  const closeSpan = (0.38 - 0.12) * 3;
  advance(env, closeStart + closeSpan * 0.25);
  const quarter = angleAt(iris);
  const linearQuarter = -25.5 + (-5.5 - -25.5) * 0.25;
  assert.ok(
    quarter < linearQuarter - 1,
    `the close is running linear: at a quarter of the way it was ${quarter}, and a ` +
      `linear ramp would be ${linearQuarter}`,
  );
  // The midpoint of this spline IS the halfway angle, which is the property that makes
  // the quarter test above the honest one.
  advance(env, closeStart + closeSpan * 0.5);
  assert.ok(Math.abs(angleAt(iris) - -15.5) < 0.2, "the close is not symmetric about its middle");
});

test("IT RECYCLES RATHER THAN RUNNING AWAY, so the loop never leaves its range", () => {
  // frac() is the whole of the wrap, exactly as it is for the rain: a page left open for
  // an hour is on the same stop as one a second in.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  advance(env, 3);
  const afterOne = iris.blades.map((b) => b.transform);
  advance(env, 3 * 1000 + 3);
  assert.deepEqual(iris.blades.map((b) => b.transform), afterOne, "the loop did not wrap");

  for (const seconds of [0.4, 1.1, 1.9, 2.4, 2.95, 7.3, 41.6]) {
    advance(env, seconds);
    const angle = angleAt(iris);
    assert.ok(angle >= -25.5 && angle <= -5.5, `the swing left its range at ${angle}`);
  }
});

test("IT NEVER FULLY OPENS AND NEVER FULLY SHUTS, which is the design's own rule", () => {
  // The open end stops at -25.5 so the aperture stays inside the frame; the closed end
  // stops two degrees short of geometric closure at -3.5, leaving a lit pinpoint. An
  // overshoot at either end from a bad easing solve would be invisible in a screenshot
  // and obvious here.
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  for (let step = 0; step <= 120; step += 1) {
    advance(env, (step / 120) * 3);
    const angle = angleAt(iris);
    assert.ok(angle <= -5.5, `the iris closed past its pinpoint, to ${angle}`);
    assert.ok(angle >= -25.5, `the iris opened past its frame, to ${angle}`);
  }
});

test("A ROW SCROLLED AWAY STOPS BEING DRAWN -- the handle's `active` flag, on the web", () => {
  const env = fakeWindow();
  const [visible, gone] = [fakeIris(), fakeIris()];
  createRain(env).mount(fakeRoot([visible, gone]));
  assert.deepEqual(env.observed, [visible, gone], "the irises were not observed at all");

  env.fire([{ target: gone, isIntersecting: false }]);
  advance(env, 0.7);
  const frozen = gone.blades.map((b) => b.transform);
  advance(env, 1.4);
  assert.deepEqual(gone.blades.map((b) => b.transform), frozen, "an off-screen iris kept drawing");
  assert.notDeepEqual(
    visible.blades.map((b) => b.transform),
    frozen,
    "the visible iris stopped with the hidden one",
  );
});

test("AND WITH NOTHING VISIBLE THE LOOP STOPS ENTIRELY", () => {
  const env = fakeWindow();
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  env.fire([{ target: iris, isIntersecting: false }]);
  advance(env, 1);
  assert.equal(env.frames.length, 0, "the clock kept running with nothing to draw");

  env.fire([{ target: iris, isIntersecting: true }]);
  assert.equal(env.frames.length, 1, "scrolling back did not restart the iris");
});

test("prefers-reduced-motion: reduce STOPS IT ALTOGETHER, and leaves the frame at t = 0", () => {
  // Nothing is redrawn to honour the preference: views.js emits the open pose as its
  // markup, which is the same frame the app draws when `active` is false. So honouring
  // it is a matter of never starting -- no clock, no observer, no transform written.
  const env = fakeWindow({ reduced: true });
  const iris = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([iris]));

  assert.equal(rain.reduced, true);
  assert.equal(env.frames.length, 0, "a clock started under reduced motion");
  assert.deepEqual(env.observed, [], "an observer was attached under reduced motion");
  assert.deepEqual(
    iris.blades.map((b) => b.transform),
    Array(7).fill(null),
    "reduced motion moved the iris off the still frame the markup already carried",
  );
  assert.equal(iris.seam.opacity, null, "reduced motion still faded the seam layer");
});

test("a page with no requestAnimationFrame gets the still mark and no error", () => {
  // Allowed to degrade quietly, which the console's rules otherwise forbid: the mark is
  // DECORATION. Which licence a row holds is said by aria-pressed, by the fill, by the
  // button's accessible name and by the cell's hint, and a frozen iris carries exactly
  // as much of that as a breathing one.
  const rain = createRain({});
  rain.mount(fakeRoot([fakeIris()]));
  assert.deepEqual(rain.tracked, []);
});

test("no IntersectionObserver means the iris runs, it just does not stop off-screen", () => {
  const env = fakeWindow({ observer: false });
  const iris = fakeIris();
  createRain(env).mount(fakeRoot([iris]));

  advance(env, 0.7);
  assert.ok(iris.blades[0].transform, "the iris did not run without an observer");
});

test("A REPAINT RE-POINTS THE CLOCK, or the iris stops dead on the first write", () => {
  // Every licence write re-reads the Members region and replaces every node in the
  // tbody, so the glyphs the clock was driving are detached and the ones on screen are
  // new. Holding the old nodes would animate a table nobody can see.
  const env = fakeWindow();
  const first = fakeIris();
  const rain = createRain(env);
  rain.mount(fakeRoot([first]));

  const second = fakeIris();
  rain.mount(fakeRoot([second]));
  assert.equal(env.disconnects, 1, "the old observer was left watching detached nodes");
  assert.deepEqual(rain.tracked.map((g) => g.svg), [second], "the clock is still on the old paint");

  advance(env, 0.7);
  assert.ok(second.blades[0].transform, "the new paint was never drawn");
});
