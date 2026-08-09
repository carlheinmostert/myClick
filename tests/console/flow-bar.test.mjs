// THE PER-PHOTOGRAPHER FLOW BAR (ADR-0055 section 2.3, amended 2026-08-09).
//
// Each photographer carries their OWN 200 GB that no colleague can spend, then
// draws on the Organisation's single shared prepaid pack past it. The bar draws
// exactly that: their own stretch, a HARD DIVIDER, then their draw on the pack.
//
// The arithmetic is the whole point of the drawing, so it is tested as arithmetic
// rather than by looking for the word "GB" somewhere in the output. The case that
// matters most is the one past 200 GB, because that is where the pooled reading
// and the per-photographer reading diverge, and a bar that scaled to a shared
// denominator would draw one photographer's usage against everybody's allowance.

import { test } from "node:test";
import assert from "node:assert/strict";
import { renderFlowBar, flowStateNote } from "../../web/console/views.js";
import { MEMBER, PHOTOGRAPHER } from "./fixtures.mjs";

const bar = (over) => renderFlowBar({ ...PHOTOGRAPHER, ...over });

// The three widths, pulled straight back out of the markup, so a test says what a
// browser would actually draw rather than what the source hoped it would.
function widths(html) {
  const own = html.match(/class="own" style="width: ([\d.]+)%"/);
  const pack = html.match(/class="pack" style="left: ([\d.]+)%; width: ([\d.]+)%"/);
  const divider = html.match(/class="divider" style="left: ([\d.]+)%"/);
  assert.ok(own && pack && divider, `the bar did not render its three parts:\n${html}`);
  return {
    own: Number(own[1]),
    packLeft: Number(pack[1]),
    packWidth: Number(pack[2]),
    divider: Number(divider[1]),
  };
}

test("a member with NO photographer seat gets no bar at all, not an empty one", () => {
  // All six Flow columns are null for a non-photographer. A zero-width bar would
  // read as "used nothing" rather than "does not apply".
  assert.equal(renderFlowBar(MEMBER), "");
  assert.equal(renderFlowBar({ ...MEMBER, flow_bundled_gb: undefined }), "");
});

test("a photographer drawing NOTHING from the pack still gets a bar, with the divider at the end", () => {
  // The bar is on every photographer row so the shape of the allowance is the same
  // object everywhere and a reader learns it once.
  const w = widths(bar({ flow_consumed_gb: 40, flow_pack_drawn_gb: 0 }));
  assert.equal(w.own, 20, "40 of their own 200 GB is a fifth of the track");
  assert.equal(w.divider, 100, "with no pack draw, their own 200 GB is the whole track");
  assert.equal(w.packWidth, 0);
});

test("a photographer who has published nothing draws an empty bar, not a missing one", () => {
  const w = widths(bar({ flow_consumed_gb: 0, flow_pack_drawn_gb: 0 }));
  assert.equal(w.own, 0);
  assert.equal(w.divider, 100);
});

// ---------------------------------------------------------------------------
// PAST 200 GB. This is the case the amendment exists for.
// ---------------------------------------------------------------------------

test("past their own 200 GB, the divider moves and the pack draw is drawn beyond it", () => {
  // 250 GB consumed against a 200 GB bundle, 50 GB of it funded by the shared
  // pack. The track is 250 wide: 200 theirs, 50 the pack's.
  const html = bar({ flow_consumed_gb: 250, flow_pack_drawn_gb: 50, flow_state: "grace" });
  const w = widths(html);
  assert.equal(w.own, 80, "their own 200 GB is 80% of a 250 GB track");
  assert.equal(w.divider, 80, "the divider sits exactly where their own allowance ends");
  assert.equal(w.packLeft, 80, "the pack draw starts at the divider, not at zero");
  assert.equal(w.packWidth, 20, "50 GB of a 250 GB track");
  assert.equal(w.own + w.packWidth, 100, "the two stretches must tile the track exactly");
});

test("the words name their own allowance and the shared pack separately", () => {
  const html = bar({ flow_consumed_gb: 250, flow_pack_drawn_gb: 50, flow_state: "grace" });
  assert.ok(html.includes("250 GB of their own 200 GB"));
  assert.ok(html.includes("50 GB of the shared pack"));
});

test("a photographer drawing nothing is not told about a pack they have not touched", () => {
  assert.ok(!bar({ flow_consumed_gb: 40, flow_pack_drawn_gb: 0 }).includes("shared pack"));
});

test("consuming MORE than bundle plus pack share fills the bar and does not overflow it", () => {
  // Their share of the pack ran out under them: 300 consumed, 200 their own, only
  // 50 of pack available to them. The bar cannot draw the unfunded 50, so it fills
  // and the state word carries the rest.
  const w = widths(bar({ flow_consumed_gb: 300, flow_pack_drawn_gb: 50, flow_state: "paused" }));
  assert.equal(w.own, 80);
  assert.equal(w.packWidth, 20);
  assert.ok(w.own <= 100 && w.packWidth <= 100);
});

test("two photographer seats mean a 400 GB bundle, and the bar scales to it", () => {
  // _flow_bundled_gb counts 200 per applicable photographer licence, so the bar
  // must read the bundle off the row rather than assume the literal 200.
  const w = widths(bar({ flow_bundled_gb: 400, flow_consumed_gb: 100, flow_pack_drawn_gb: 0 }));
  assert.equal(w.own, 25, "100 of 400 is a quarter, not a half");
  assert.ok(bar({ flow_bundled_gb: 400, flow_consumed_gb: 100 }).includes("of their own 400 GB"));
});

test("a zero bundle does not divide by zero -- NaN must never reach a style attribute", () => {
  const html = bar({ flow_bundled_gb: 0, flow_consumed_gb: 0, flow_pack_drawn_gb: 0 });
  assert.ok(!html.includes("NaN"));
  const w = widths(html);
  assert.equal(w.own, 0);
  assert.equal(w.divider, 100);
});

// ---------------------------------------------------------------------------
// THE THREE ZERO-FLOORS, ONE CASE EACH.
//
// This used to be ONE test asserting no "NaN" and no "width: -" for a single
// negative input, and it guarded NOTHING: clampPercent already floors every
// percentage independently of these Math.max calls, so no negative width can reach
// a style attribute whatever the floors do -- and num(null) is 0, so the second
// input was not even negative. Deleting all three floors left the suite fully green
// while the screen rendered "-5 GB of their own 200 GB".
//
// So each floor gets the case that only IT can change, verified by rendering the
// bar with and without it:
//
//   consumed  changes the COPY only        "-5 GB of their own 200 GB"
//   bundle    changes the COPY only        "10 GB of their own -200 GB"
//   drawn     changes the WIDTH only       own 66.67% where it should be 50%
// ---------------------------------------------------------------------------

test("a negative consumption is floored, so the sentence never prints a negative", () => {
  const html = bar({ flow_consumed_gb: -5, flow_pack_drawn_gb: null });
  assert.ok(
    html.includes("0 GB of their own 200 GB"),
    `a negative consumption reached the copy:\n${html}`,
  );
  assert.ok(!/-\d/.test(html), "a negative number reached the screen");
  assert.ok(!html.includes("NaN"));
});

test("a negative bundle is floored, so the denominator is never printed as a negative", () => {
  const html = bar({ flow_bundled_gb: -200, flow_consumed_gb: 10, flow_pack_drawn_gb: 0 });
  assert.ok(
    html.includes("of their own 0 GB"),
    `a negative bundle reached the copy:\n${html}`,
  );
  assert.ok(!/-\d/.test(html), "a negative number reached the screen");
});

test("a negative pack draw does not stretch their own usage across the track", () => {
  // The scale is bundle + drawn, so an unfloored negative draw makes the TRACK
  // narrower than the bundle and their own stretch is drawn wider than it is: 100 GB
  // of a 200 GB allowance rendered at two thirds. Both clamped widths and the
  // sentence survive that unchanged, which is why this case is stated as arithmetic.
  const w = widths(bar({ flow_bundled_gb: 200, flow_consumed_gb: 100, flow_pack_drawn_gb: -50 }));
  assert.equal(w.own, 50, "100 GB of a 200 GB track is half of it");
  assert.equal(w.divider, 100, "with no pack draw, their own allowance is the whole track");
  assert.equal(w.packWidth, 0);
});

test("a whole number of GB is shown without a trailing decimal, and a fraction keeps one", () => {
  assert.ok(bar({ flow_consumed_gb: 40 }).includes("40 GB"));
  assert.ok(bar({ flow_consumed_gb: 40.25 }).includes("40.3 GB"));
});

// ---------------------------------------------------------------------------
// The state word
// ---------------------------------------------------------------------------

test("each Flow state says what it means for THAT photographer, and only for them", () => {
  assert.match(flowStateNote({ flow_state: "ok" }), /Inside their own allowance/);
  assert.match(flowStateNote({ flow_state: "warning" }), /80%/);
  assert.match(flowStateNote({ flow_state: "critical" }), /90%/);
});

test("grace names the date publishing stops, and says colleagues are unaffected", () => {
  const note = flowStateNote({
    flow_state: "grace",
    flow_grace_expires_at: "2026-08-16T09:00:00Z",
  });
  assert.match(note, /2026-08-16/);
  assert.match(note, /Nobody else is affected/);
});

test("grace with no date still says something rather than rendering a blank", () => {
  const note = flowStateNote({ flow_state: "grace", flow_grace_expires_at: null });
  assert.ok(note.length > 0);
  assert.ok(!note.includes("null"));
});

test("paused says it is that person who is paused, because a colleague publishing is the point", () => {
  const note = flowStateNote({ flow_state: "paused" });
  assert.match(note, /paused for them/i);
  assert.match(note, /colleagues are unaffected/i);
});

test("an unrecognised Flow state renders verbatim, and a missing one says so", () => {
  assert.equal(flowStateNote({ flow_state: "some_future_state" }), "some_future_state");
  assert.equal(flowStateNote({ flow_state: null }), "No Flow state recorded.");
  assert.equal(flowStateNote({}), "No Flow state recorded.");
});

test("no Flow state anywhere talks about the Organisation running out", () => {
  // Exhaustion is per photographer now. A sentence saying the Organisation has run
  // out would be the pooled reading the amendment reverses, in the one place a
  // photographer would actually read it.
  for (const state of ["ok", "warning", "critical", "grace", "paused"]) {
    const note = flowStateNote({ flow_state: state, flow_grace_expires_at: "2026-08-16" });
    assert.ok(!/organisation/i.test(note), `the ${state} note blames the Organisation`);
    assert.ok(!/\bschool\b/i.test(note), `the ${state} note says school`);
  }
});
