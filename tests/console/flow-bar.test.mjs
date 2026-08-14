// THE PER-PHOTOGRAPHER FLOW BAR (ADR-0055 section 2.3, amended 2026-08-09, corrected
// 2026-08-12).
//
// Each photographer carries their OWN allowance for the month that no colleague can
// spend, then draws on the Organisation's single shared prepaid pack past it. The bar
// draws exactly that: their own stretch, a HARD DIVIDER, then their draw on the pack.
//
// THAT ALLOWANCE IS USUALLY 200 GB AND IS NOT ALWAYS, which is why this file has a
// zero-bundle case at all. This header used to open "their OWN 200 GB", written while
// the 200 GB was a property of the person. A photographer licence funds 200 GB per
// calendar month IN TOTAL however many accounts hold it, so a second holder of a seat
// already spent this month whose signup trial has also lapsed records ZERO -- an
// organisation-attributed row with a bundle of nothing, measured on a from-zero
// database. The fixtures below that use 200 use it because THEY set it, not because
// the number is a law about people.
//
// The arithmetic is the whole point of the drawing, so it is tested as arithmetic
// rather than by looking for the word "GB" somewhere in the output. The case that
// matters most is the one past 200 GB, because that is where the pooled reading
// and the per-photographer reading diverge, and a bar that scaled to a shared
// denominator would draw one photographer's usage against everybody's allowance.

import { test } from "node:test";
import assert from "node:assert/strict";
import { renderFlowBar, flowWords, flowStateNote } from "../../web/console/views.js";
import { MEMBER, PHOTOGRAPHER } from "./fixtures.mjs";

const bar = (over) => renderFlowBar({ ...PHOTOGRAPHER, ...over });

// A30 SPLIT THE DRAWING FROM THE WORDS. renderFlowBar draws the 6px track and the
// one figure beside it; flowWords returns the sentences, which now live in the
// licence cell's hint, because a sentence under the bar was the second line of text
// this table is no longer allowed to have. So the arithmetic cases below still read
// the markup and the copy cases read the sentences -- and a copy case left reading
// the markup would pass by asserting the absence of a string that merely moved.
const words = (over) => flowWords({ ...PHOTOGRAPHER, ...over }).join(" | ");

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
  const said = words({ flow_consumed_gb: 250, flow_pack_drawn_gb: 50, flow_state: "grace" });
  assert.ok(said.includes("250 GB of their own 200 GB"));
  assert.ok(said.includes("50 GB of the shared pack"));
});

test("A FIGURE SURVIVES BESIDE THE BAR, because a bare bar is unreadable at a glance", () => {
  // The sentences moved into a hint, and a shape with no number at all would leave
  // the Licence cell saying "somewhere along a track" and nothing more. It sits
  // BESIDE the 6px track rather than under it, so it costs no line of text.
  assert.match(bar({ flow_consumed_gb: 40 }), /<span class="flowfigure">40\/200 GB<\/span>/);
});

test("the figure refuses a zero denominator, exactly as the sentence does", () => {
  // "250/0 GB" is the same useless fraction in four characters instead of forty.
  const html = bar({ flow_bundled_gb: 0, flow_consumed_gb: 250, flow_pack_drawn_gb: 60 });
  assert.match(html, /<span class="flowfigure">250 GB<\/span>/);
  assert.ok(!/\/0 GB/.test(html), "the figure printed a zero denominator");
});

test("a photographer drawing nothing is not told about a pack they have not touched", () => {
  assert.ok(!words({ flow_consumed_gb: 40, flow_pack_drawn_gb: 0 }).includes("shared pack"));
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

test("the bar reads the bundle off the row rather than assuming the literal 200", () => {
  // THIS CASE USED TO CLAIM "two photographer seats mean a 400 GB bundle", and that
  // claim about the server is now false twice over: docs/data-model.md section 7.8
  // stopped an account being ASSIGNED two paid photographer seats, and the founder
  // decision of 2026-08-12 capped _flow_bundled_gb at ONE licence and at that
  // licence's REMAINING share for the month, so no account can reach 400 by any
  // route. What the case actually pins is unchanged and still worth pinning: the bar
  // scales to the denominator ON THE ROW. A literal 200 written into the renderer
  // would draw every photographer against a bundle the server may not have given
  // them -- and under the seat rule the server hands out 0 as readily as 200.
  const w = widths(bar({ flow_bundled_gb: 50, flow_consumed_gb: 25, flow_pack_drawn_gb: 0 }));
  assert.equal(w.own, 50, "25 of 50 is half the track, whatever the literal 200 would say");
  assert.ok(words({ flow_bundled_gb: 50, flow_consumed_gb: 25 }).includes("of their own 50 GB"));
});

test("a photographer metered against a SPENT seat is told why their denominator is zero", () => {
  // ADR-0055 section 2.3 (corrected 2026-08-12): a photographer licence funds 200 GB
  // per calendar month IN TOTAL, however many accounts hold it. The second holder of
  // a seat inside one month is granted nothing FROM THAT SEAT. Whether they are in
  // overflow on their first byte depends on their own signup trial: an open one still
  // funds them 200 GB, because a seat must never leave somebody worse off than no
  // seat, and the row below is the case where it has lapsed and the bundle really is
  // zero. "250 GB of their own 0 GB" is true and useless -- it reads as a broken row
  // rather than as the thing the administrator can act on, which is a second seat or
  // a pack top-up.
  const said = words({
    licence_product: "photographer",
    flow_bundled_gb: 0,
    flow_consumed_gb: 250,
    flow_pack_drawn_gb: 60,
    flow_state: "critical",
  });
  assert.ok(!said.includes("of their own 0 GB"), `still printing a bare zero denominator:\n${said}`);
  assert.ok(said.includes("this seat's 200 GB for this month was already used"), said);
  // The pack draw is still named: it is the only allowance they actually had.
  assert.ok(said.includes("60 GB of the shared pack"), said);
  // And the numbers are unchanged -- this is copy, not arithmetic.
  assert.ok(said.includes("250 GB"));
  assert.ok(!said.includes("NaN"));
});

test("a zero bundle on a NON-photographer row never reaches the seat copy", () => {
  // Both halves return nothing for a member with no photographer seat, so the branch
  // is unreachable there -- but the guard is on licence_product as well as on the
  // bundle, because a streaming seat with a zero bundle must never be told its
  // photographer allowance was spent.
  assert.equal(
    renderFlowBar({ ...MEMBER, licence_product: "streaming", flow_bundled_gb: null }),
    "",
  );
  assert.deepEqual(
    flowWords({ ...MEMBER, licence_product: "streaming", flow_bundled_gb: null }),
    [],
  );
  const said = words({ licence_product: "streaming", flow_bundled_gb: 0, flow_consumed_gb: 0 });
  assert.ok(!said.includes("already used"), `a streaming row was given photographer copy:\n${said}`);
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
//
// AND THE BUNDLE FLOOR NEEDS A ROW THAT REACHES THE DENOMINATOR, which is not the
// same thing as a row with a negative bundle (2026-08-12). A negative bundle on a
// PHOTOGRAPHER row takes the zero-bundle copy branch -- `bundle <= 0` is true at -200
// exactly as it is at 0 -- so that branch prints the reason instead of the number and
// the floor changes nothing a test can see. Deleting the floor left the whole suite
// green while the case named for it passed. Only a row that reaches the else branch,
// which means a NON-photographer product, renders the denominator itself, so that is
// the row this case has to use. Verified by deleting `Math.max(0, ...)` from bundle:
// green before, red now.
// ---------------------------------------------------------------------------

test("a negative consumption is floored, so the sentence never prints a negative", () => {
  const said = words({ flow_consumed_gb: -5, flow_pack_drawn_gb: null });
  assert.ok(
    said.includes("0 GB of their own 200 GB"),
    `a negative consumption reached the copy:\n${said}`,
  );
  assert.ok(!/-\d/.test(said), "a negative number reached the screen");
  assert.ok(!said.includes("NaN"));
  // And not into the figure beside the bar either, which reads the same floor.
  assert.ok(!/-\d/.test(bar({ flow_consumed_gb: -5, flow_pack_drawn_gb: null })));
});

test("a negative bundle is floored, so the denominator is never printed as a negative", () => {
  // THE ROW THAT CAN SEE THE FLOOR. A photographer row with a negative bundle takes
  // the zero-bundle copy branch and never prints the denominator at all, so it cannot
  // tell a floored bundle from an unfloored one -- that is the half of this case that
  // was guarding nothing until 2026-08-12. A row on any other product renders
  // "of their own N GB" straight from the number, which is where the floor shows.
  const other = flowWords({
    ...PHOTOGRAPHER,
    licence_product: "streaming",
    flow_bundled_gb: -200,
    flow_consumed_gb: 10,
    flow_pack_drawn_gb: 0,
  }).join(" | ");
  assert.ok(
    other.includes("10 GB of their own 0 GB"),
    `a negative bundle reached the denominator unfloored:\n${other}`,
  );
  assert.ok(!/-\d/.test(other), "a negative number reached the screen");

  // AND THE PHOTOGRAPHER ROW STILL MUST NOT PRINT ONE. What it says changed on
  // 2026-08-12 -- it names the reason (this seat's month is already spent) instead of
  // a bare "of their own 0 GB", which reads as a broken row -- but no denominator is
  // printed as a negative either way, which is the whole case.
  const said = words({ flow_bundled_gb: -200, flow_consumed_gb: 10, flow_pack_drawn_gb: 0 });
  assert.ok(
    said.includes("with none of their own"),
    `a negative bundle reached the copy unfloored:\n${said}`,
  );
  assert.ok(!said.includes("-200"), `a negative bundle reached the copy:\n${said}`);
  assert.ok(!/-\d/.test(said), "a negative number reached the screen");
  assert.ok(!said.includes("NaN"));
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
  assert.ok(words({ flow_consumed_gb: 40 }).includes("40 GB"));
  assert.ok(words({ flow_consumed_gb: 40.25 }).includes("40.3 GB"));
  // The figure beside the bar rounds through the same helper.
  assert.ok(bar({ flow_consumed_gb: 40.25 }).includes("40.3/200 GB"));
});

// ---------------------------------------------------------------------------
// The state word
// ---------------------------------------------------------------------------

test("each Flow state says what it means for THAT photographer, and only for them", () => {
  assert.match(flowStateNote({ flow_state: "ok" }), /Inside their allowance/);
  assert.match(flowStateNote({ flow_state: "warning" }), /80%/);
  assert.match(flowStateNote({ flow_state: "critical" }), /90%/);
});

// ---------------------------------------------------------------------------
// THE DENOMINATOR THE STATE WORD IS ACTUALLY COMPUTED AGAINST.
//
// "Inside their own allowance" was a claim about the private 200 GB, and the server
// does not compute the word that way. list_organisation_member_rows:
//
//     fr.bundled_gb + greatest(p.avail - fr.funded_before, 0)  as allowance
//     ... when consumed * 100 / allowance >= 90 then 'critical'
//
// so the percentage counts the photographer's own bundle PLUS what is left of the
// shared pack for them. A photographer at 250 GB against a 200 GB bundle with a live
// pack is 43% of 580 -- state 'ok' -- and the bar rendered "250 GB of their own
// 200 GB" one line above "Inside their own allowance."
//
// The word "own" is what made it false, and it was false in all three of ok, warning
// and critical. grace and paused never carried it.
// ---------------------------------------------------------------------------

// The two sentences a photographer's row carries, in order: the numbers, then the
// state note. Since A30 they are the licence cell's hint rather than two sub-lines
// under the bar, and flowWords is the one place both are produced -- so this reads
// them from there, which is still exactly the pair a reader is shown together.
function subLines(row) {
  return flowWords(row);
}

test("THE STATE NOTE AND THE 'X of their own Y' LINE ON THE SAME BAR CANNOT CONTRADICT", () => {
  // The invariant, not three string assertions: whatever the copy is reworded to, a
  // bar whose own numbers show the photographer PAST their own allowance must not
  // carry a note claiming they are inside it.
  //
  // Every row below is a shape the server can actually return. The first is the
  // shipped DASH fixture's own arithmetic: bundle 200, consumed 250, pack available
  // 380, funded_before 0 -> allowance 580 -> 43% -> 'ok'.
  const rows = [
    { flow_consumed_gb: 250, flow_bundled_gb: 200, flow_pack_drawn_gb: 50, flow_state: "ok" },
    { flow_consumed_gb: 480, flow_bundled_gb: 200, flow_pack_drawn_gb: 280, flow_state: "warning" },
    { flow_consumed_gb: 540, flow_bundled_gb: 200, flow_pack_drawn_gb: 340, flow_state: "critical" },
    { flow_consumed_gb: 250, flow_bundled_gb: 200, flow_pack_drawn_gb: 50, flow_state: "grace" },
    { flow_consumed_gb: 300, flow_bundled_gb: 200, flow_pack_drawn_gb: 100, flow_state: "paused" },
    // The under-allowance rows, so the invariant is not vacuously satisfied by a
    // renderer that simply never says "own" anywhere.
    { flow_consumed_gb: 40, flow_bundled_gb: 200, flow_pack_drawn_gb: 0, flow_state: "ok" },
  ];

  let sawOver = 0;
  for (const row of rows) {
    const [numbers, note] = subLines({ ...PHOTOGRAPHER, ...row });
    assert.ok(
      numbers && note !== undefined,
      `the row did not produce both sentences:\n${JSON.stringify(row)}`,
    );

    const pair = /([\d.]+) GB of their own ([\d.]+) GB/.exec(numbers);
    assert.ok(pair, `the numbers line changed shape, so this pin measures nothing:\n${numbers}`);
    const consumed = Number(pair[1]);
    const bundle = Number(pair[2]);

    if (consumed > bundle) {
      sawOver += 1;
      assert.ok(
        !/own allowance/.test(note),
        `the bar says "${consumed} GB of their own ${bundle} GB" and the note says ` +
          `"${note}" -- one line claims they are past their own allowance and the next ` +
          "claims they are inside it",
      );
    }
  }
  // If the fixtures ever stop producing an over-bundle row, this pin is measuring
  // nothing and must say so rather than passing.
  assert.ok(sawOver >= 5, `only ${sawOver} rows were past their own allowance`);
});

test("ok, warning and critical say the shared pack is counted, once a draw proves there is one", () => {
  // The server's denominator is bundle + what is left of the pack, so a note naming
  // only the private allowance understates what the photographer may still spend as
  // badly as it overstated where they stand.
  for (const state of ["ok", "warning", "critical"]) {
    const note = flowStateNote({ flow_state: state, flow_pack_drawn_gb: 50 });
    assert.match(note, /shared pack/, `the ${state} note does not name the pack in the denominator`);
    assert.ok(
      !/own allowance/.test(note),
      `the ${state} note still calls the denominator their OWN allowance`,
    );
  }
});

test("no state note invents a shared pack for a photographer who has drawn nothing", () => {
  // The row carries no pack availability -- only what this photographer has actually
  // drawn -- and an Organisation with NO pack is an ordinary state, where the
  // allowance really is just their own bundle. Naming a pack there would be the same
  // class of over-claim as "their own allowance" was, pointing the other way.
  for (const state of ["ok", "warning", "critical", "grace", "paused"]) {
    for (const drawn of [0, null, undefined]) {
      const note = flowStateNote({ flow_state: state, flow_pack_drawn_gb: drawn });
      assert.ok(
        !/shared pack/.test(note),
        `the ${state} note names a pack on a row that has drawn ${drawn} from one`,
      );
      assert.ok(!/own allowance/.test(note), `the ${state} note still says "own allowance"`);
    }
  }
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
