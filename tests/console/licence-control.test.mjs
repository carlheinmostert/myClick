// THE LICENCE COLUMN. A LADDER OF THREE RUNGS on the member's own row, replacing the
// seat table entirely: Their own, Streaming, Photographer.
//
// A45: THE BOTTOM RUNG HAS A BUTTON, AND IT IS NOT THE None BUTTON A35 DELETED. It is
// a positive statement -- this person is a member of the Organisation and funds
// themselves through the App Store -- and it is a DECLARATION of what the Organisation
// is doing, never an INDICATOR that anybody has bought anything.
//
// A46: THE INVITATION ROW GETS IT TOO, IN ITS OWN WORDS. A45 withheld it because the
// member sentence is a claim about somebody who has ARRIVED. That was true of the
// WORDING and it decided the SEMANTICS, which is the thing A46 undoes: the state is
// identical on both kinds -- no licence held -- so the rung is the same and only the
// sentence differs. An invitation is told "No seat held", which describes what the
// ORGANISATION is doing and is true whether or not the person has ever signed in.
//
// A35: NEITHER PRESSED IS NO LICENCE, so the None button is gone and with it the
// radios. Pressing the one a row holds RELEASES it; pressing the other REPLACES it;
// they are mutually exclusive because a paid Photographer licence already includes
// Streaming and both-held is not a state the database has.
//
// THE TWO TYPES RUN OUT SEPARATELY. A photographer seat includes streaming; a
// streaming seat only receives; and an Organisation can be out of one while it
// still holds spares of the other. So availability is decided per type, and an
// unavailable option must be IMPOSSIBLE TO CHOOSE rather than refused after the
// press -- the refusal exists server-side as a backstop for a seat that moved
// between the read and the press, not as the way an administrator finds out.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  licenceControl,
  licenceLadderTarget,
  licenceWords,
  licenceAvailability,
  heldSeatNote,
  noStepDownSentence,
  renderMemberRows,
  LICENCE_FLOOR_LABEL,
  LICENCE_FLOOR_LABEL_INVITATION,
} from "../../web/console/views.js";
import {
  MEMBER,
  PHOTOGRAPHER,
  INVITATION,
  HELD_INVITATION,
  AWAITING_SEAT_INVITATION,
  CANCELLED_INVITATION,
  DASH,
  HOSTILE,
} from "./fixtures.mjs";

// A dashboard with exactly the spare counts a case needs. Held defaults to zero so
// the pre-0117 cases still read straight; the reservation cases set it explicitly.
const dashWith = ({
  photoOwned,
  photoAssigned,
  streamOwned,
  streamAssigned,
  photoHeld = 0,
  streamHeld = 0,
}) => ({
  ...DASH,
  photographer_seats_owned: photoOwned,
  photographer_seats_assigned: photoAssigned,
  photographer_seats_held: photoHeld,
  streaming_seats_owned: streamOwned,
  streaming_seats_assigned: streamAssigned,
  streaming_seats_held: streamHeld,
});

const BOTH_SPARE = dashWith({ photoOwned: 8, photoAssigned: 3, streamOwned: 40, streamAssigned: 12 });
const NO_PHOTOGRAPHER = dashWith({ photoOwned: 3, photoAssigned: 3, streamOwned: 40, streamAssigned: 12 });
const NO_STREAMING = dashWith({ photoOwned: 8, photoAssigned: 3, streamOwned: 12, streamAssigned: 12 });
const NEITHER = dashWith({ photoOwned: 3, photoAssigned: 3, streamOwned: 12, streamAssigned: 12 });

// A35: THE CONTROL IS TWO TOGGLE BUTTONS. `aria-pressed` says which one is held and
// `aria-disabled` says which one has no seat behind it -- so these two readers changed
// shape and, apart from the None option ceasing to exist, nothing else did. Every case
// below is the case it always was: which options can be taken, and which one is held.
//
// aria-disabled RATHER THAN `disabled`, deliberately: a disabled button is not
// focusable, so a keyboard user would Tab past a barred option and never reach the
// reason. See the aria-disabled paragraph in licenceControl.
function toggleTag(html, product) {
  const match = html.match(new RegExp(`<button[^>]*data-product="${product}"[^>]*>`, "i"));
  assert.ok(match, `no toggle for ${product} in:\n${html}`);
  return match[0];
}

function optionBarred(html, product) {
  return /aria-disabled="true"/.test(toggleTag(html, product));
}

function optionHeld(html, product) {
  return /aria-pressed="true"/.test(toggleTag(html, product));
}

// NO LICENCE IS THE ABSENCE OF ONE, not a third button. This is the reader for the
// state that used to be "None is selected".
function nothingHeld(html) {
  return !optionHeld(html, "streaming") && !optionHeld(html, "photographer");
}

// The sentences that used to hang under the control and now live in its hint. They
// are asserted through licenceWords rather than through the rendered hint, because
// the hint escapes what it is handed and an apostrophe is &#39; by the time it
// reaches a browser -- a regex looking for "this month's" would fail for a reason
// that has nothing to do with what the row says.
const said = (row, dash) => licenceWords(row, dash).join(" | ");

// ---------------------------------------------------------------------------
// The spare counts themselves
// ---------------------------------------------------------------------------

test("spare is owned minus assigned, counted separately for each type", () => {
  assert.deepEqual(licenceAvailability(BOTH_SPARE), { photographer: 5, streaming: 28 });
  assert.deepEqual(licenceAvailability(NO_PHOTOGRAPHER), { photographer: 0, streaming: 28 });
  assert.deepEqual(licenceAvailability(NO_STREAMING), { photographer: 5, streaming: 0 });
});

// ---------------------------------------------------------------------------
// A RESERVED SEAT IS OUT OF THE POOL IMMEDIATELY (0117).
//
// It must be, or an admin can over-allocate and the "no seats left" rule this whole
// console is built on becomes a lie. The server's own definition is _seat_is_spare --
// "assigned to nobody AND not held for a live invitation" -- and this is the browser
// half of the same sentence. Counting only `assigned` here would offer a seat that is
// already spoken for, the administrator would choose it, and _take_spare_seat would
// refuse the press: exactly the failure the disabled option exists to prevent.
// ---------------------------------------------------------------------------

test("SPARE IS OWNED MINUS ASSIGNED MINUS HELD, not owned minus assigned", () => {
  const withHeld = dashWith({
    photoOwned: 8,
    photoAssigned: 3,
    photoHeld: 2,
    streamOwned: 40,
    streamAssigned: 12,
    streamHeld: 5,
  });
  assert.deepEqual(licenceAvailability(withHeld), { photographer: 3, streaming: 23 });
});

test("held seats can exhaust a type ON THEIR OWN, with nothing assigned to anybody", () => {
  // The forty-staff case: every seat allocated in one sitting, nobody arrived yet.
  const allHeld = dashWith({
    photoOwned: 4,
    photoAssigned: 0,
    photoHeld: 4,
    streamOwned: 40,
    streamAssigned: 0,
    streamHeld: 40,
  });
  assert.deepEqual(licenceAvailability(allHeld), { photographer: 0, streaming: 0 });

  // And the control must refuse to offer them, on a row holding neither.
  const html = licenceControl(MEMBER, allHeld);
  assert.equal(optionBarred(html, "photographer"), true, "a held seat was offered to somebody else");
  assert.equal(optionBarred(html, "streaming"), true);
  assert.match(said(MEMBER, allHeld), /Photographer cannot be chosen: no seat of that kind is spare/);
});

test("assigned plus held over owned is still floored at zero, never negative", () => {
  const impossible = dashWith({
    photoOwned: 2,
    photoAssigned: 1,
    photoHeld: 4,
    streamOwned: 0,
    streamAssigned: 0,
    streamHeld: 3,
  });
  assert.deepEqual(licenceAvailability(impossible), { photographer: 0, streaming: 0 });
});

test("a dashboard with no held columns at all does not turn every seat into NaN", () => {
  // num() falls back to 0, so an older server that has not grown the columns yet
  // degrades to the pre-0117 arithmetic rather than to a screen full of NaN.
  const { photographer_seats_held, streaming_seats_held, ...withoutHeld } = DASH;
  assert.deepEqual(licenceAvailability(withoutHeld), { photographer: 5, streaming: 28 });
});

test("more seats assigned than owned is floored at zero, never a negative spare count", () => {
  const impossible = dashWith({ photoOwned: 2, photoAssigned: 5, streamOwned: 0, streamAssigned: 0 });
  assert.deepEqual(licenceAvailability(impossible), { photographer: 0, streaming: 0 });
});

test("a dashboard we could not read is UNKNOWN spare, which is not the same as none", () => {
  assert.equal(licenceAvailability(null), null);
  assert.equal(licenceAvailability(undefined), null);
});

// ---------------------------------------------------------------------------
// THE SHAPE OF THE CONTROL (A35, three rungs since A45)
// ---------------------------------------------------------------------------

test("A MEMBER'S ROW IS THREE RUNGS, AND THE BOTTOM ONE IS STILL NOT None", () => {
  // The whole shape of the control, pinned in one place. A45 gave the ladder's floor
  // a button, so the count moved from two to three -- and the guard that matters is
  // the one that did NOT move: the third button is a POSITIVE STATEMENT about what
  // the Organisation is doing, not the None option A35 deleted. The moment it renders
  // the bare word None between tags it has become that option again under a new name.
  //
  // A radio anywhere would be a control that cannot be un-chosen, which is the
  // affordance this whole column is built on, so that guard stands unchanged too.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal((html.match(/<button/g) ?? []).length, 3, "the ladder is not three rungs");
  assert.ok(!html.includes("<input"), "a radio survived");
  assert.ok(!/>None</.test(html), "the floor has turned back into a None button");
  assert.match(html, /<span class="licence" role="group" aria-label="Licence for [^"]+"/);
  // And the floor is the FIRST rung, drawn to the left of Streaming, because a ladder
  // read left to right is the only reason lighting two marks says "contains".
  assert.match(html, /<span class="licence"[^>]*>\s*<button[^>]*data-product="own"/);
});

// ---------------------------------------------------------------------------
// THE FLOOR (A45)
//
// The rung has always existed -- LADDER[0] is null and licenceLadderTarget has always
// answered null for it. What it lacked was somewhere to press, so "the Organisation
// funds nothing for this person" was said by saying nothing, and an administrator was
// left to infer the App Store from an absence.
//
// IT IS A DECLARATION, NEVER AN INDICATOR. It says what the Organisation is doing. It
// does not and must not say what the member has bought -- reading somebody's App Store
// account onto their Organisation's screen would leak their private purchasing, and
// this console cannot see it. That is why it is lit by default on a row that holds
// nothing, and why that is correct rather than a false claim.
// ---------------------------------------------------------------------------

test("THE FLOOR IS LIT ONLY AT RUNG 0, and the shared `>=` would light it everywhere", () => {
  // The subtlety the whole item turns on. The two rungs above are lit by
  // `rungOf(current) >= LADDER.indexOf(product)`, which is right for them and catches
  // fire at the bottom: LADDER.indexOf(null) is 0, and `rungOf(anything) >= 0` is true
  // of every row in this table. Reusing that expression for the floor would have lit
  // it on the photographer's row, on the streaming row, and on every row between.
  assert.equal(optionHeld(licenceControl(MEMBER, BOTH_SPARE), "own"), true);
  const streaming = { ...MEMBER, licence_id: "lic-9", licence_product: "streaming" };
  assert.equal(
    optionHeld(licenceControl(streaming, BOTH_SPARE), "own"),
    false,
    "the floor lit on a row holding a streaming seat",
  );
  assert.equal(
    optionHeld(licenceControl(PHOTOGRAPHER, BOTH_SPARE), "own"),
    false,
    "the floor lit on a row holding a photographer seat",
  );
});

test("A LIT FLOOR IS WIRED TO NOTHING, so the press cannot open a dialog about a seat", () => {
  // THE TRAP THIS PINS SHIPS A LIE RATHER THAN A FAULT. With the shared wiring on it,
  // a press at rung 0 reaches commitLicence, then runLicenceChange, then
  // setMemberLicence with from = null and to = null -- where `losesSomething` is
  // `to === null` and therefore TRUE. The administrator is asked "Take Alice's seat
  // back?" over somebody who holds no seat, and confirming it fires a no-op RPC. The
  // server is safe; the dialog is false, which is worse than a refusal.
  //
  // Withholding the act is this console's own idiom for "this press reaches nothing",
  // and main.js returns on a toggle carrying none.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  const floor = toggleTag(html, "own");
  assert.equal(optionHeld(html, "own"), true, "the premise of this test is missing");
  assert.ok(!/data-act=/.test(floor), "the lit floor is wired to a write");
  assert.ok(!/data-blocked=/.test(floor), "the lit floor would flash a seat-totals message");
  assert.ok(!/aria-disabled=/.test(floor), "the lit floor was greyed, which says it is unavailable");
  // The other two rungs on the same row keep their wiring -- this is the floor's rule,
  // not a row-wide one.
  assert.match(toggleTag(html, "streaming"), /data-act="licence"/);
});

test("AND A DARK FLOOR IS THE RELEASE, from either rung above", () => {
  // Its data-product is not on the LADDER, so licenceLadderTarget's `rung < 1` guard
  // answers null: the release, free, whatever the row holds and whatever is spare.
  assert.equal(licenceLadderTarget("streaming", "own"), null);
  assert.equal(licenceLadderTarget("photographer", "own"), null);
  assert.equal(licenceLadderTarget(null, "own"), null);
  for (const row of [{ ...MEMBER, licence_product: "streaming" }, PHOTOGRAPHER]) {
    const floor = toggleTag(licenceControl(row, NEITHER), "own");
    assert.match(floor, /data-act="licence"/, "a held row could not reach the floor");
    // Releasing consumes nothing, so an exhausted Organisation never bars it.
    assert.ok(!/aria-disabled=/.test(floor), "the release was barred for want of a spare seat");
  }
});

test("the floor says they BUY their own from the App Store, in words and not in a logo", () => {
  // The mechanism has to be said, or a lit button is an unexplained assertion. A45 said
  // it vaguely -- "whatever they use, they pay for themselves through the App Store" --
  // and the founder's instruction for A46 was that the hint say plainly that they will
  // have to buy their own licence there. It does, in those words.
  //
  // AND IT STILL CLAIMS NO PURCHASE, which is the line the sentence walks. "They buy
  // their own licence" is what they must do; the clause after it says outright that
  // this console cannot see whether they have. A table that appeared to know would be
  // both a claim it cannot make and a leak of somebody's private purchasing onto their
  // Organisation's screen.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  const floor = toggleTag(html, "own");
  assert.match(floor, /title="Their own, for parent@greenfield\.test - this Organisation funds nothing for them\. They buy their own licence from the App Store, and this console cannot see whether they have\."/);
  // aria-label carries the WHOLE sentence, not a shortened one: a screen reader landing
  // on this button has no row around it and no popover it is guaranteed to reach.
  assert.match(floor, /aria-label="Their own, for parent@greenfield\.test - this Organisation funds nothing for them\. They buy their own licence from the App Store, and this console cannot see whether they have\."/);
  assert.ok(!/Whatever they use/.test(floor), "the vague A45 wording is still on the button");
});

test("THE FLOOR'S MARK IS A DOWNLOAD ARROW, and it borrows nothing from Apple", () => {
  // A45 drew a head and shoulders -- somebody standing alone. Founder rejection,
  // 2026-08-19: a bust says SOLITUDE, and solitude is not the fact. The fact is that
  // the licence comes from somewhere else and they fetch it themselves, so the mark is
  // a shaft, a chevron head and a tray: what an App Store DOES rather than what it is
  // called.
  //
  // APPLE'S OWN MARK IS RULED OUT AND STAYS RULED OUT: it is a badge with text and a
  // minimum size that cannot survive 34x30, it is a colour mark on a monochrome page,
  // and Apple licenses it for LINKING to your app rather than as a semantic icon. The
  // reasoning is written out where the geometry is, so it is not reopened.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.match(html, /<svg class="glyph" data-download /);
  const mark = html.slice(
    html.indexOf('<svg class="glyph" data-download'),
    html.indexOf("data-rain"),
  );

  // The drawing itself: a vertical shaft, a chevron, and an open tray beneath.
  assert.ok(mark.includes('d="M11 7 V23"'), "the arrow lost its shaft");
  assert.ok(mark.includes('d="M5 17 L11 23 L17 17"'), "the arrow lost its head");
  assert.ok(mark.includes('d="M4 27 V32 H18 V27"'), "the arrow lost the tray it points into");

  // STROKED, NOT FILLED, and currentColor is on the stroke so the mark still inverts
  // with the button when aria-pressed="true" fills it and sets color: var(--bg).
  assert.match(mark, /stroke="currentColor"/, "the floor's mark cannot invert with the button");
  assert.match(mark, /fill="none"/);
  assert.ok(!/#[0-9a-f]{3,6}/i.test(mark), "the floor's mark carries a hard-coded colour");

  // THE TWO STRUCTURAL PROPERTIES THE BUST HAD, WHICH THE REDRAW HAD TO KEEP.
  //
  // No defs and no per-instance id. irisGlyph mints one because its blade is <use>d and
  // a <use> resolves against the WHOLE DOCUMENT -- forty rows would share one name. A
  // second row is rendered here so that a per-instance id could not hide as a constant.
  assert.ok(!/url\(#/.test(mark), "the floor's mark mints a document-wide name to collide on");
  assert.ok(!/<defs/.test(mark), "the floor's mark grew a defs block to collide on");
  assert.ok(!/ id=/.test(mark), "the floor's mark carries an id, which forty rows would share");
  // The SAME mark on a second row, sliced out of its own control -- a per-instance id
  // would differ between the two, a constant one would be identical, and neither is
  // allowed. The rest of the control is excluded deliberately: irisGlyph DOES mint an
  // id, legitimately, and sweeping it in here would make this assertion unfailable.
  const floorMark = (row) => {
    const control = licenceControl(row, BOTH_SPARE);
    const start = control.indexOf('<svg class="glyph" data-download');
    return control.slice(start, control.indexOf("</svg>", start));
  };
  assert.ok(!/ id=/.test(floorMark(PHOTOGRAPHER)), "a second row's floor minted an id");
  assert.equal(floorMark(MEMBER), floorMark(PHOTOGRAPHER), "the floor's mark varies by row");

  // And no <circle>: the rain owns every circle in this cell, which is what makes
  // "36 dots and nothing else" worth asserting one test below. The bust had to draw its
  // head as a path to avoid costing the suite that; an arrow has no round part at all.
  assert.equal((mark.match(/<path /g) ?? []).length, 3);
  assert.ok(!/<circle/.test(mark));
});

// ---------------------------------------------------------------------------
// THE FLOOR ON AN INVITATION ROW (A46)
//
// THE GAP IT CLOSES PREDATES A45. An administrator invites somebody, holds a
// Photographer seat for them, and changes their mind: the two toggles step the ladder,
// and the button that SAYS "hold nothing for them" did not exist on that row. Streaming
// did release outright -- the ladder always answered null from a held rung -- but an
// administrator looking for a way to hold nothing was reading a sentence pointing at a
// control named after something else, which is a workaround written down rather than a
// control.
//
// A45 EXCLUDED THE ROW ON THE STRENGTH OF THE WORDING, and that is the decision A46
// reverses. "This person is a member and funds themselves" is unknowable about an
// address nobody has answered from -- correct, and an argument about the SENTENCE. The
// underlying state is the same one: no licence held. So the rung is given, with words
// that are true of it.
// ---------------------------------------------------------------------------

test("AN INVITATION ROW GETS THE FLOOR, and it is the same rung in the same place", () => {
  for (const row of [INVITATION, HELD_INVITATION]) {
    const html = licenceControl(row, BOTH_SPARE);
    assert.equal((html.match(/<button/g) ?? []).length, 3, "the invitation row is not three rungs");
    assert.ok(/data-product="own"/.test(html), "the invitation row has no floor");
    // Drawn FIRST, as on a member's row. A ladder read left to right is the only
    // reason lighting two marks says "contains", and it cannot mean one thing on one
    // row kind and something else on the next.
    assert.match(html, /<span class="licence"[^>]*>\s*<button[^>]*data-product="own"/);
    // And still not the None button A35 deleted, under a new name.
    assert.ok(!/>None</.test(html), "the invitation floor rendered the bare word None");
  }
});

test("THE INVITATION FLOOR IS LIT ONLY WHEN NOTHING IS HELD, on the same rung-0 rule", () => {
  // `rungOf(current) === 0`, NOT the shared `>=` the two rungs above use: LADDER
  // .indexOf(null) is 0 and `rungOf(anything) >= 0` is true of every row in this table,
  // so the shared expression would light the floor on the held row as well.
  assert.equal(optionHeld(licenceControl(INVITATION, BOTH_SPARE), "own"), true);
  assert.equal(
    optionHeld(licenceControl(HELD_INVITATION, BOTH_SPARE), "own"),
    false,
    "the floor lit on an invitation holding a photographer seat",
  );
  const streaming = { ...HELD_INVITATION, licence_product: "streaming" };
  assert.equal(
    optionHeld(licenceControl(streaming, BOTH_SPARE), "own"),
    false,
    "the floor lit on an invitation holding a streaming seat",
  );
});

test("A LIT INVITATION FLOOR IS WIRED TO NOTHING, so no dialog can be opened over no seat", () => {
  // The member row's trap, one row-kind over, and the lie is its own: with the shared
  // wiring attached, a press at rung 0 reaches commitLicence, then runLicenceChange,
  // then setInvitationLicence with from = null and to = null -- where `losesSomething`
  // is `to === null` and therefore TRUE. The administrator is asked "Give back the seat
  // held for newparent@greenfield.test?" over an invitation holding no seat, and
  // confirming it fires an RPC that does nothing.
  const html = licenceControl(INVITATION, BOTH_SPARE);
  const floor = toggleTag(html, "own");
  assert.equal(optionHeld(html, "own"), true, "the premise of this test is missing");
  assert.ok(!/data-act=/.test(floor), "the lit invitation floor is wired to a write");
  assert.ok(!/data-invitation=/.test(floor), "the lit invitation floor names a row to write to");
  assert.ok(!/data-blocked=/.test(floor), "the lit floor would flash a seat-totals message");
  assert.ok(!/aria-disabled=/.test(floor), "the lit floor was greyed, which says it is unavailable");
  // The other two rungs on the same row keep their wiring -- this is the floor's rule,
  // not a row-wide one.
  assert.match(toggleTag(html, "streaming"), /data-act="invitation-licence"/);
});

test("AND A DARK ONE RELEASES THROUGH THE INVITATION ACT, never the member one", () => {
  // The requirement the whole item turns on: the press has to reach
  // set_organisation_invitation_licence with a null product. main.js picks the RPC off
  // data-act and the row off data-invitation, so those two attributes ARE the routing.
  for (const row of [HELD_INVITATION, { ...HELD_INVITATION, licence_product: "streaming" }]) {
    const floor = toggleTag(licenceControl(row, NEITHER), "own");
    assert.match(floor, /data-act="invitation-licence"/, "the release went to the member write");
    assert.match(floor, /data-invitation="inv-held"/);
    assert.ok(!/data-account=/.test(floor), "an invitation row named an account it does not have");
    // Releasing consumes nothing, so an exhausted Organisation never bars it -- which
    // is why NEITHER is the dashboard used here.
    assert.ok(!/aria-disabled=/.test(floor), "the release was barred for want of a spare seat");
    // And what it asks the server for is nothing at all: "own" is not on the LADDER,
    // so licenceLadderTarget's `rung < 1` guard answers null from either rung above.
    assert.equal(licenceLadderTarget(row.licence_product, "own"), null);
  }
});

test("THE INVITATION'S FLOOR SAYS SOMETHING DIFFERENT, because one sentence would be a guess", () => {
  // The member's words claim the person pays through the App Store -- a fact about
  // somebody the table can see. On an address nobody has answered from that is a guess,
  // and A45 was right to refuse it. The invitation is told only what the ORGANISATION
  // is doing, which is knowable on both rows.
  const invitation = toggleTag(licenceControl(INVITATION, BOTH_SPARE), "own");
  const member = toggleTag(licenceControl(MEMBER, BOTH_SPARE), "own");
  assert.match(
    invitation,
    /title="No seat held, for newparent@greenfield\.test - this Organisation is holding nothing for them\. The invitation still stands; they simply arrive with no seat, and buy their own licence from the App Store if they want one\."/,
  );
  // aria-label carries it too: a title is not reliably announced.
  assert.match(invitation, /aria-label="No seat held, for newparent@greenfield\.test - this Organisation is holding nothing/);
  assert.notEqual(LICENCE_FLOOR_LABEL_INVITATION, LICENCE_FLOOR_LABEL);
  // The two sentences are not each other's, in either direction. A single sentence for
  // both rows is the failure this case exists to catch.
  assert.ok(!/funds nothing for them/.test(invitation), "the member sentence reached an invitation");
  assert.ok(
    !/is holding nothing for them/.test(member),
    "the invitation sentence reached a member",
  );
  // BOTH NAME THE APP STORE, AND THE INVITATION NAMES IT IN THE FUTURE TENSE. A46's
  // founder instruction is that this control explain the purchase, and the invitation
  // row has the control now -- a floor that explained itself on half the table would be
  // the A45 gap restated. What must NOT appear is a claim about something already done:
  // "buy ... if they want one" is a thing they would have to do, which is knowable
  // about an address nobody has answered from. The member's clause is the one that
  // cannot appear here, because "this console cannot see whether they have" presumes
  // somebody who could have.
  assert.match(invitation, /buy their own licence from the App Store if they want one/);
  assert.ok(
    !/cannot see whether they have/.test(invitation),
    "an invitation was credited with a purchase nobody can see",
  );
  assert.ok(
    !/\bhave bought\b|\bhas bought\b|\bbought\b/.test(invitation),
    "an invitation's floor spoke about a purchase in the past tense",
  );
});

test("THE APP STORE SENTENCE IS IN THE CELL'S HOUSE HINT, not only in a native title", () => {
  // WHICH POP-UP THIS IS, AND WHY IT IS THIS ONE. The button carries a native `title`,
  // which appears after about a second, in the OS's own unstyleable box, and never on a
  // phone. The cell already mounts the house popover beside the control --
  // tip(licenceWords(...)): styled, instant, and opened on TAP by main.js through
  // aria-expanded. The founder asked for a clear pop-up hint, so the sentence goes
  // where this console's pop-up hints live.
  //
  // NOT a second .tip on the button itself. That pattern exists (.tip-act, in the
  // Change column) and is wrong twice here: it wraps the button in an inline-block
  // inside a group pinned at 110px, and it deliberately does not open on tap -- because
  // a tap on a glyph button performs the act -- so a phone would never see it.
  for (const [row, label] of [
    [MEMBER, LICENCE_FLOOR_LABEL],
    [INVITATION, LICENCE_FLOOR_LABEL_INVITATION],
  ]) {
    const words = said(row, BOTH_SPARE);
    assert.match(words, /buy their own licence from the App Store/, "the hint lost the App Store");
    assert.ok(words.includes(label), "the hint does not name the control it explains");
    // The row is right there, so the hint does not repeat the address the way the
    // button's aria-label must. heldSeatNote sets that house style one line above it.
    assert.ok(!/for newparent@greenfield\.test -/.test(words));
    assert.ok(!/for parent@greenfield\.test -/.test(words));
  }
});

test("and it is said only where it describes the row, not on every row that has a floor", () => {
  // With a seat held, the floor is an OFFER rather than a description: the marks and
  // heldSeatNote already say what the Organisation is funding, and the button's own
  // title is where an offer belongs. Printing "they buy their own" over a row holding a
  // photographer seat would contradict the cell it sits in.
  for (const row of [PHOTOGRAPHER, HELD_INVITATION, { ...MEMBER, licence_product: "streaming" }]) {
    assert.ok(
      !/App Store/.test(said(row, BOTH_SPARE)),
      "the floor's description reached a row that holds a seat",
    );
  }
  // AND NEVER ON AN AWAITING ROW, whose floor is lit for the ordinary reason -- nothing
  // is held -- while the Organisation is actively trying to hold something. "Buy their
  // own if they want one" would contradict the promise; awaitingSeatNote already
  // reconciles the lit mark with it, in that row's own words.
  const awaiting = said(AWAITING_SEAT_INVITATION, BOTH_SPARE);
  assert.ok(!/App Store/.test(awaiting), "an awaiting row was told to go and buy one");
  assert.match(awaiting, /No seat held is lit because none is held yet/);
});

test("the no-step-down sentence names the button the row actually has", () => {
  // A45 made this sentence take the ROW because the two kinds needed different truths
  // from one control. A46 keeps that shape and changes the answer: both kinds have a
  // floor now, so the sentence names one or the other and never "Streaming", which was
  // the arm A45 kept for the row that had no floor.
  assert.match(noStepDownSentence(MEMBER), /Press Their own to take the seat back altogether/);
  assert.match(
    noStepDownSentence(HELD_INVITATION),
    /Press No seat held to take the seat back altogether/,
  );
  assert.ok(!/Press Streaming/.test(noStepDownSentence(HELD_INVITATION)));
  // And it is the sentence the barred Photographer toggle actually carries, on the row
  // where stepping down needs a streaming seat that is not spare.
  assert.match(
    toggleTag(licenceControl(HELD_INVITATION, NO_STREAMING), "photographer"),
    /data-unavailable="[^"]*Press No seat held/,
  );
});

test("AN AWAITING ROW'S FLOOR IS LIT AND UNPRESSABLE, and the hint says why", () => {
  // The one invitation state where the lit mark could be misread. licence_product is
  // null on a row that was minted PROMISING a seat and could not be given one, so the
  // floor lights -- correctly, nothing is held -- beside a Status column reading
  // "Awaiting photographer seat". Two true statements that look like a contradiction,
  // so the hint reconciles them rather than leaving the administrator to.
  const html = licenceControl(AWAITING_SEAT_INVITATION, BOTH_SPARE);
  const floor = toggleTag(html, "own");
  assert.equal(optionHeld(html, "own"), true);
  assert.ok(!/data-act=/.test(floor), "an awaiting row's lit floor was wired to a write");
  const words = said(AWAITING_SEAT_INVITATION, BOTH_SPARE);
  assert.match(words, /No seat held is lit because none is held yet/);
  assert.match(words, /the promise stands and the seat does not/);
  // Cancel is still the other way out and the sentence still names it. The server has a
  // third path -- a null product releases a HELD invitation email and sends it naming
  // no licence -- and no button on this row reaches it, because the only press that
  // would is the one at the rung the floor lights.
  assert.match(words, /cancel it instead and the promise is withdrawn/);
  assert.match(words, /waiting for a photographer seat/);
});

test("a non-admin reads the invitation floor as words too, not as the bare word None", () => {
  // A45 gave the member's read-only cell the floor's own words and left the invitation
  // reading "None" -- the same blank, on the row kind that had no control either. Both
  // halves move together, because the cell and the control ask one predicate.
  const live = renderMemberRows([INVITATION], null, { canAdmin: false, dash: DASH });
  assert.match(live, />No seat held</);
  assert.ok(!/>None</.test(live));
  // A HELD invitation still reads its product, exactly as before.
  const held = renderMemberRows([HELD_INVITATION], null, { canAdmin: false, dash: DASH });
  assert.match(held, />Photographer</);
  // And a dead one still says None: it can take no seat at all, so it has no positive
  // statement to make.
  const dead = renderMemberRows([CANCELLED_INVITATION], null, { canAdmin: false, dash: DASH });
  assert.match(dead, />None</);
  assert.ok(!/No seat held/.test(dead));
});

test("a plain member reads the floor as words, because None was the whole problem", () => {
  // The read-only cell rendered productLabel(null) -- the bare word None -- over
  // somebody the Organisation funds nothing for. That blank conflating "nobody has
  // decided" with "they are on their own" is why this item exists, and a reader with
  // no control to look at had even less to go on than an admin.
  const html = renderMemberRows([MEMBER], null, { canAdmin: false, dash: DASH });
  assert.match(html, />Their own</);
  assert.ok(!/>None</.test(html));
  // A dead invitation still says None, and must: the positive statement is a claim
  // about an arrived member, and there is no member here.
  const dead = renderMemberRows([CANCELLED_INVITATION], null, { canAdmin: false, dash: DASH });
  assert.match(dead, />None</);
  assert.ok(!/Their own/.test(dead));
});

test("NEITHER PRODUCT PRESSED IS NO LICENCE, which is what a member with no seat shows", () => {
  // A35's assertion, unchanged and still the schema's truth: no licence is the absence
  // of one, not a third product. What A45 added is that the absence is now SAID -- the
  // floor rung is lit on exactly this row -- rather than left to be inferred. Both
  // facts are asserted, because the second one is only interesting while the first
  // stays true.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal(nothingHeld(html), true, "a member holding nothing showed something held");
  assert.equal(optionHeld(html, "own"), true, "the absence was left unsaid again");
});

// A40 REVERSED THIS CASE, AND THE REVERSAL IS THE FEATURE.
//
// It used to read "THE ONE THEY HOLD IS PRESSED, AND ONLY THAT ONE -- both-held is not
// a state", and its reasoning was that a paid Photographer licence already includes
// Streaming (ADR-0042), so lighting both would show something the database cannot be.
//
// The premise was right and the conclusion was backwards. The inclusion is REAL -- the
// R99 seat contains the R49 one -- so a photographer genuinely does have streaming, and
// the screen showing Streaming dark on their row was the thing denying it. What the
// database cannot hold is two licence ROWS, and nothing here writes one: the second
// mark is lit off the same single `licence_product`, and licenceControl is pure render.
//
// The distinction the old test was reaching for survives, one concept over: lit-because-
// included costs nothing, and lit-because-stepped-down is a real streaming seat. That is
// a fact about the PRESS, so it is asserted on licenceLadderTarget and on the barred
// gate below, not here -- here there is nothing to see but two marks.
test("A PHOTOGRAPHER ROW LIGHTS BOTH MARKS, because the seat contains the other one", () => {
  const html = licenceControl(PHOTOGRAPHER, BOTH_SPARE);
  assert.equal(optionHeld(html, "photographer"), true);
  assert.equal(
    optionHeld(html, "streaming"),
    true,
    "a photographer's row showed Streaming dark, which denies the inclusion the price rests on",
  );
});

test("and a streaming row lights ONLY streaming, because the containment runs one way", () => {
  // The ladder is an order, not two independent switches: streaming does not contain
  // photographer, so this row lights one mark and the rung above it stays dark.
  const streaming = licenceControl(
    { ...MEMBER, licence_id: "lic-9", licence_product: "streaming" },
    BOTH_SPARE,
  );
  assert.equal(optionHeld(streaming, "streaming"), true);
  assert.equal(optionHeld(streaming, "photographer"), false);
});

// THE LADDER'S PRESSES, ON THE FUNCTION THAT DECIDES THEM. main.js reads this and
// nothing else to work out what to send, so these lines are the whole contract between
// what is lit and what is written.
test("EVERY PRESS IS ONE RUNG -- up from below, down from at", () => {
  assert.equal(licenceLadderTarget(null, "streaming"), "streaming");
  assert.equal(licenceLadderTarget(null, "photographer"), "photographer");
  assert.equal(licenceLadderTarget("streaming", "photographer"), "photographer");
  // The two that INVERTED what these buttons used to send, deliberately. Photographer
  // while held steps DOWN to a real streaming seat rather than releasing; Streaming
  // while lit -- at either rung, including lit by inclusion under photographer -- goes
  // dark altogether.
  assert.equal(licenceLadderTarget("photographer", "photographer"), "streaming");
  assert.equal(licenceLadderTarget("photographer", "streaming"), null);
  assert.equal(licenceLadderTarget("streaming", "streaming"), null);
});

// ---------------------------------------------------------------------------
// Which options can be taken
// ---------------------------------------------------------------------------

test("with both types spare, every option can be taken", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal(optionBarred(html, "streaming"), false);
  assert.equal(optionBarred(html, "photographer"), false);
});

test("photographer can be exhausted while streaming remains, and only photographer goes", () => {
  const html = licenceControl(MEMBER, NO_PHOTOGRAPHER);
  assert.equal(optionBarred(html, "photographer"), true, "no photographer seat is spare");
  assert.equal(optionBarred(html, "streaming"), false, "streaming seats were still spare");
});

test("streaming can be exhausted while photographer remains, and only streaming goes", () => {
  const html = licenceControl(MEMBER, NO_STREAMING);
  assert.equal(optionBarred(html, "streaming"), true);
  assert.equal(optionBarred(html, "photographer"), false);
});

test("with neither spare, a row holding nothing has both barred", () => {
  const html = licenceControl(MEMBER, NEITHER);
  assert.equal(optionBarred(html, "photographer"), true);
  assert.equal(optionBarred(html, "streaming"), true);
});

// A SEAT CAN STILL ALWAYS BE HANDED BACK, AND A40 MOVED WHICH BUTTON DOES IT.
//
// The guarantee is unchanged and is what the None option used to carry: an Organisation
// that has run out of everything can still take a seat back, because releasing consumes
// nothing. What changed is that on a photographer row the release is the STREAMING
// toggle -- pressing it darkens both marks -- rather than the Photographer one.
//
// The Photographer toggle on that row no longer releases anything. It steps DOWN, which
// assigns a streaming seat, which needs one spare. With none spare it is barred, and
// that is not a seat being trapped: the way out is one button to the left and free.
test("THE RELEASE IS ALWAYS AVAILABLE, however exhausted both types are", () => {
  const html = licenceControl(PHOTOGRAPHER, NEITHER);
  assert.equal(
    optionBarred(html, "streaming"),
    false,
    "a seat could not be handed back at all -- Streaming is the release on a photographer row",
  );
  assert.equal(licenceLadderTarget("photographer", "streaming"), null, "and it releases outright");
  // Both marks are lit, so the row still reads as "holds photographer, streaming
  // included" while one of the two is barred.
  assert.equal(optionHeld(html, "photographer"), true);
  assert.equal(optionHeld(html, "streaming"), true);
});

test("BUT STEPPING DOWN NEEDS A STREAMING SEAT, so Photographer greys when none is spare", () => {
  // The gate the ladder added. Photographer-off means "assign streaming", and this
  // Organisation has no streaming seat to assign -- so the press is refused BEFORE it
  // happens rather than sent and rejected, which is this column's rule everywhere.
  const html = licenceControl(PHOTOGRAPHER, NO_STREAMING);
  assert.equal(
    optionBarred(html, "photographer"),
    true,
    "the step down was offered with no streaming seat behind it",
  );
  // And the reason names the STREAMING seat, not a photographer one -- there are five
  // photographer seats spare on this fixture, so "no seat of that kind" would be false.
  assert.match(said(PHOTOGRAPHER, NO_STREAMING), /no streaming seat is spare/);
  assert.match(toggleTag(html, "photographer"), /data-unavailable="[^"]*no streaming seat is spare/);
  assert.match(
    toggleTag(html, "photographer"),
    /aria-label="Photographer for [^"]*no streaming seat is spare to step down to"/,
  );
  // The way out is named, or an administrator concludes the seat is stuck -- and A45
  // moved which button it is. A member's row now has a floor rung that releases AND
  // says what the release means, so that is the one named. Streaming still releases
  // too; it is simply no longer the only free press, and it is not the one that says
  // what the row becomes.
  assert.match(said(PHOTOGRAPHER, NO_STREAMING), /Press Their own to take the seat back/);
  // Which is true: the release is still open.
  assert.equal(optionBarred(html, "streaming"), false);
});

// A21 gap (2026-08-14), and still the rule under the ladder: photographer -> streaming
// is a downgrade/replace, not "add streaming on top". The Members write drops
// photographer then assigns streaming in one transaction. Greying it as "already
// included" was the live console bug that blocked the picker.
//
// A40 moved which BUTTON performs it -- the step down is now the Photographer toggle
// going off -- so this case asserts the same act through its new control.
test("a photographer row can step down to Streaming when streaming is spare", () => {
  const html = licenceControl(PHOTOGRAPHER, BOTH_SPARE);
  assert.equal(optionBarred(html, "photographer"), false);
  assert.equal(licenceLadderTarget("photographer", "photographer"), "streaming");
  assert.ok(!/already included in Photographer/.test(html));
  assert.equal(optionBarred(html, "streaming"), false);
});

test("a member holding a streaming seat keeps streaming pressable when streaming is exhausted", () => {
  const holder = { ...MEMBER, licence_id: "lic-9", licence_product: "streaming" };
  const html = licenceControl(holder, NO_STREAMING);
  assert.equal(optionBarred(html, "streaming"), false);
  assert.equal(optionHeld(html, "streaming"), true);
});

test("A BARRED OPTION IS FOCUSABLE, AND SAYS WHY IN THREE PLACES", () => {
  // Three, because none of them alone reaches everybody. The button's own aria-label
  // is what assistive technology reads out; the cell's hint answers to tap; and
  // data-unavailable is what main.js flashes into the cell when the button is
  // pressed -- which is the whole reason it is aria-disabled rather than `disabled`.
  // A `<button disabled>` is not focusable at all, so a keyboard user Tabs straight
  // past it and the reason is unreachable.
  const html = licenceControl(MEMBER, NO_PHOTOGRAPHER);
  assert.match(html, /aria-label="Photographer for [^"]*no seat is spare"/);
  assert.match(said(MEMBER, NO_PHOTOGRAPHER), /Photographer cannot be chosen: no seat of that kind is spare/);
  assert.match(toggleTag(html, "photographer"), /data-unavailable="[^"]*no seat of that kind is spare/);
  assert.ok(
    !/ disabled[ >]/.test(toggleTag(html, "photographer")),
    "the barred option carries the `disabled` attribute, which takes it out of the tab order",
  );
});

test("an option that CAN be chosen is not accused of having no seat", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.ok(!/no seat is spare/.test(html), "a live option was labelled unavailable");
  assert.ok(!/cannot be chosen/.test(said(MEMBER, BOTH_SPARE)));
});

// ---------------------------------------------------------------------------
// When we cannot tell
// ---------------------------------------------------------------------------

test("an invited row keeps the HELD framing even when the dashboard could not be read", () => {
  // Without it the row shows a filled Photographer mark with no context, which reads
  // as a live seat -- the one thing this row must never imply about somebody who has
  // not arrived.
  assert.match(said(HELD_INVITATION, null), /Photographer seat held for them/);
  assert.equal(optionHeld(licenceControl(HELD_INVITATION, null), "photographer"), true);
});

test("with the dashboard unread, NOTHING IS WIRED UP -- but the control is not dead either", () => {
  // A control that might silently promise a seat that does not exist must not write.
  // A control that is dead and silent teaches an administrator that the console is
  // broken. So both toggles stay, they carry no write wiring at all, and each carries
  // the sentence main.js flashes under the cell when it is pressed.
  const html = licenceControl(PHOTOGRAPHER, null);
  assert.ok(!html.includes(`data-act="licence"`), "a blocked control was still wired up");
  assert.ok(!html.includes(`data-act="invitation-licence"`));
  assert.match(html, /<button[^>]*data-blocked="[^"]*could not read your seat totals/);
  assert.equal(optionHeld(html, "photographer"), true, "it still shows what they hold");
  assert.equal(
    optionBarred(html, "streaming"),
    false,
    "an option was greyed on a read that could not tell whether it was spare",
  );
});

test("and the reason is a FAULT WORD in Status, not a hint on its own", () => {
  // A hint may hold an explanation. It may never hold the only notice that something
  // is wrong: with the sentence in a hint and nothing else, a table whose licence
  // column cannot be used looks exactly like a table whose licence column works.
  const html = renderMemberRows([MEMBER], null, { canAdmin: true, dash: null });
  assert.match(html, /<td class="status">Active - seats unknown/);
  assert.match(said(MEMBER, null), /could not read your seat totals/);
});

test("a row that could never take a seat is not marked seats unknown", () => {
  // Nothing was going to be written on it either way, so the word would be noise on
  // the one row where the licence column is not a control at all.
  const html = renderMemberRows([CANCELLED_INVITATION], null, { canAdmin: true, dash: null });
  assert.ok(!/seats unknown/.test(html));
});

// ---------------------------------------------------------------------------
// Invitation rows
// ---------------------------------------------------------------------------

// A SEAT IS ASSIGNABLE IN EVERY JOINING STATE. Founder decision, 2026-08-09,
// reversing the deferral this file used to pin: "The license should be assignable to
// a user in any state. Imagine having to wait until each parent accepts before being
// able to individually assign the license."
//
// The old test asserted the opposite and its stated reason -- "nothing in the schema
// holds a seat" -- was true when it was written and is not any more: 0117 adds
// licence.held_for_invitation_id, so the seat has something to point at for somebody
// who has no membership row yet.

test("AN INVITED ROW GETS THE FULL CONTROL, so forty staff are allocated in one sitting", () => {
  const html = licenceControl(INVITATION, BOTH_SPARE);
  assert.match(html, /<span class="licence" role="group"/);
  assert.ok(html.includes(`data-act="invitation-licence"`), "the invited row is not wired up");
  assert.equal(optionBarred(html, "streaming"), false);
  assert.equal(optionBarred(html, "photographer"), false);
});

test("the invited row's write names the INVITATION, because there is no account to name", () => {
  // licence.assignee_id is a foreign key to an ACCOUNT and an invited person has no
  // membership row, which was the whole of the difficulty. The reservation is held
  // against the invitation instead, so that is what the control carries.
  const html = licenceControl(INVITATION, BOTH_SPARE);
  assert.ok(html.includes(`data-invitation="inv-1"`));
  assert.ok(!html.includes("data-account="), "an invited row named an account it does not have");
});

test("with nothing held yet, the invited row says so rather than leaving the cell bare", () => {
  // Neither toggle pressed is exactly the thing an invited row has to be readable
  // about: it looks the same as an unallocated member, and the hint is what tells
  // the two apart.
  const html = licenceControl(INVITATION, BOTH_SPARE);
  assert.equal(nothingHeld(html), true);
  assert.match(said(INVITATION, BOTH_SPARE), /No seat held for them yet/);
});

test("A HELD SEAT READS AS HELD, NAMES ITS TYPE, AND SAYS WHEN IT GOES LIVE", () => {
  const html = licenceControl(HELD_INVITATION, BOTH_SPARE);
  assert.equal(optionHeld(html, "photographer"), true, "the held product is not pressed");
  const words = said(HELD_INVITATION, BOTH_SPARE);
  assert.match(words, /Photographer seat held for them/);
  // The reservation consumes from the pool the moment it is made. An admin
  // allocating forty seats is entitled to know they are spent, not pencilled in.
  assert.match(words, /out of the pool already/);
  // ADR-0055 section 2.3 as CORRECTED 2026-08-12: the 200 GB belongs to the SEAT for
  // a calendar month, not to whoever holds it, so this row promises the seat's rule
  // and the arrival's SHARE of it rather than a fresh 200 GB. It used to read "their
  // own 200 GB of Flow starts when they arrive", which is false of a seat already
  // spent by a departed colleague and then reserved -- measured at 200.00 GB granted
  // and 0.00 GB remaining. This is also what explains the empty Flow cell on the row.
  assert.match(words, /The seat carries 200 GB of Flow a month/);
  assert.match(heldSeatNote("photographer"), /what is left of this month's when they arrive/);
  assert.ok(
    !/their own 200 GB of Flow starts when they arrive/i.test(words),
    "the held-seat row still promises the arrival a fresh 200 GB of their own",
  );
});

test("a held STREAMING seat says it goes live on arrival, and claims no Flow bundle", () => {
  const streaming = { ...HELD_INVITATION, licence_product: "streaming" };
  const words = said(streaming, BOTH_SPARE);
  assert.match(words, /Streaming seat held for them/);
  assert.match(words, /goes live when they arrive/);
  assert.ok(!/200 GB/.test(words), "a streaming seat was credited with a Flow bundle");
});

test("the invited row's held seat can always be given back, on the same button a member's is", () => {
  // The ladder reaches the invited row unchanged, so the release is Streaming here too:
  // giving a reservation back consumes no spare, and stepping it down to a streaming
  // reservation consumes one this Organisation does not have.
  const html = licenceControl(HELD_INVITATION, NEITHER);
  assert.equal(optionBarred(html, "streaming"), false, "the reservation could not be given back");
  assert.equal(
    optionBarred(html, "photographer"),
    true,
    "a step down to a streaming reservation was offered with no streaming seat spare",
  );
  // And it still reads as a held photographer seat, both marks lit.
  assert.equal(optionHeld(html, "photographer"), true);
  assert.equal(optionHeld(html, "streaming"), true);
});

test("A DEAD INVITATION GETS NO CONTROL, because the write would always refuse it", () => {
  // set_organisation_invitation_licence refuses a cancelled, expired or already
  // redeemed invitation: holding a seat for somebody who can no longer arrive is the
  // pool leak the whole design exists to prevent. Same rule as an exhausted seat type
  // and as a removed member -- if it cannot be chosen, it is not offered.
  for (const status of ["invitation_cancelled", "invitation_expired"]) {
    const html = licenceControl({ ...INVITATION, member_status: status }, BOTH_SPARE);
    assert.ok(!html.includes("<button"), `${status} was offered a live control`);
    assert.ok(!html.includes("data-act="), `${status} was wired up`);
    assert.ok(!html.includes("data-blocked="), `${status} was offered a blocked control`);
    // The word in the cell is short, because on a dead row it is a state nobody
    // acts on and the sentence wrapped this column to two lines. The sentence
    // itself is unchanged and is on the row, in the hint beside it.
    assert.match(html, /<span class="muted">None<\/span>/);
    assert.match(said({ ...INVITATION, member_status: status }, BOTH_SPARE), /no longer live/);
  }
});

test("a dead invitation names no product, because its seat went back to the pool", () => {
  // The server's `held` CTE is gated on the same liveness predicate the release is,
  // so licence_product is null on these rows. Printing a product beside "Cancelled"
  // would name a seat nobody holds.
  const html = licenceControl(CANCELLED_INVITATION, BOTH_SPARE);
  assert.ok(!/Photographer/.test(html));
  assert.ok(!/Streaming/.test(html));
});

test("a hostile invitation id cannot break out of the invited row's attributes", () => {
  const html = licenceControl({ ...INVITATION, invitation_id: HOSTILE, address: HOSTILE }, BOTH_SPARE);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a non-ACTIVE member gets no control either, because the write would always refuse them", () => {
  // set_organisation_member_licence requires an ACTIVE membership and raises for
  // anybody else. Offering the menu here would be offering a refusal -- the same
  // failure as leaving an exhausted seat type selectable, on the one row where the
  // reason is not about seats at all.
  //
  // A29 made this arm residue rather than a live state: removal deletes the
  // membership row, so no such row reaches the console from the server any more. The
  // arm stays, and so does this test, because the guard is what stops residue being
  // handed a control the server would refuse -- and the copy no longer points at a
  // Reinstate button that does not exist.
  const removed = { ...MEMBER, member_status: "removed", removed_at: "2026-07-20T00:00:00Z" };
  const html = licenceControl(removed, BOTH_SPARE);
  assert.ok(!html.includes("<button"));
  assert.ok(!html.includes("data-act="));
  const words = said(removed, BOTH_SPARE);
  assert.match(words, /None - this person is no longer a member/);
  assert.ok(!/reinstat/i.test(words), "the copy still points at a Reinstate control");
  assert.ok(!/reinstat/i.test(html));
});

test("the whole Members table offers a licence control only on rows that can take one", () => {
  const rows = [
    INVITATION, // live invitation -> control (founder decision, 2026-08-09)
    HELD_INVITATION, // live invitation already holding a seat -> control
    MEMBER, // active member -> control
    CANCELLED_INVITATION, // dead invitation -> no control
    { ...INVITATION, invitation_id: "inv-exp", member_status: "invitation_expired" },
    { ...MEMBER, account_id: "acc-gone", member_status: "removed", removed_at: "2026-07-20T00:00:00Z" },
  ];
  const html = renderMemberRows(rows, null, { canAdmin: true, dash: BOTH_SPARE });
  assert.equal(
    (html.match(/<span class="licence" role="group"/g) ?? []).length,
    3,
    "a licence control appeared on a row the database would refuse, or is missing " +
      "from one it would accept",
  );
  // And each kind is wired to the write that can actually act on it. Neither count is
  // the number of rungs on screen, and that is the whole point of asserting them:
  //
  //   invitation-licence is 5 -- two live invitations, three rungs each, MINUS the one
  //   floor that is lit. INVITATION holds nothing, so its floor is lit and carries no
  //   act; HELD_INVITATION holds a photographer seat, so its floor is dark and carries
  //   the release. A45 pinned this at 4 deliberately -- two rungs each, no floor at all
  //   -- and A46 gave the invitation row the floor, so 4 became 5. Six would mean the
  //   lit floor had been handed the shared wiring, and a press on it would open "Give
  //   back the seat held for them?" over an invitation holding no seat.
  //
  //   licence stays 2 -- one active member on this fixture, holding nothing, so its
  //   floor is LIT and therefore carries no act at all.
  assert.equal((html.match(/data-act="invitation-licence"/g) ?? []).length, 5);
  assert.equal((html.match(/data-act="licence"/g) ?? []).length, 2);
  // The same table one rung up: a member holding streaming has a DARK floor, which is
  // a real release and does carry the act. Three rungs, three acts.
  const holding = renderMemberRows([{ ...MEMBER, licence_product: "streaming" }], null, {
    canAdmin: true,
    dash: BOTH_SPARE,
  });
  assert.equal((holding.match(/data-act="licence"/g) ?? []).length, 3);
});

// ---------------------------------------------------------------------------
// Wiring and escaping
// ---------------------------------------------------------------------------

test("the control names the account the write will act on", () => {
  assert.ok(licenceControl(MEMBER, BOTH_SPARE).includes(`data-account="acc-1"`));
  assert.ok(licenceControl(MEMBER, BOTH_SPARE).includes(`data-act="licence"`));
});

test("a hostile account id cannot break out of the control's attributes or its label", () => {
  const html = licenceControl({ ...MEMBER, account_id: HOSTILE, address: HOSTILE }, BOTH_SPARE);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("the group carries a label, because a bare pair in a table row names nothing", () => {
  assert.match(licenceControl(MEMBER, BOTH_SPARE), /role="group" aria-label="Licence for [^"]+"/);
});

test("each row's pair carries its OWN name, so main.js can never act on the row below", () => {
  // This is no longer a radio group name -- nothing arrows between these two. It is
  // how main.js finds this row's transient slot and puts the keyboard back on the
  // right button after a write has replaced every node in the table. A name shared
  // across rows would put both somewhere else.
  const html = renderMemberRows([MEMBER, { ...MEMBER, account_id: "acc-2" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  // THREE PER MEMBER ROW SINCE A45, because the floor carries the group name too --
  // it has to, or main.js cannot find this row's transient slot from it and cannot put
  // the keyboard back on it after a repaint.
  assert.equal((html.match(/data-licence="licence-acc-1"/g) ?? []).length, 3);
  assert.equal((html.match(/data-licence="licence-acc-2"/g) ?? []).length, 3);
});

test("the held licence is FILLED, and blue is left to mean the thing you press", () => {
  // The licence somebody holds is data. A blue mark on every row would make eleven
  // settled facts look like eleven pending actions.
  const css = readFileSync(
    fileURLToPath(new URL("../../web/console/console.css", import.meta.url)),
    "utf8",
  );
  assert.match(css, /\.licence button\[aria-pressed="true"\] \{[^}]*background: var\(--fill\)/);
  assert.ok(
    !/\.licence button\[aria-pressed="true"\] \{[^}]*background: var\(--accent\)/.test(css),
    "the held licence is painted in the colour this console reserves for actions",
  );
});

test("a plain member sees the licence as a word, not as a control they cannot use", () => {
  // Not "no <button>": the hint mark beside the cell is a button and belongs to
  // everybody. What a plain member must not get is a licence TOGGLE.
  const html = renderMemberRows([PHOTOGRAPHER], null, { canAdmin: false, dash: DASH });
  assert.ok(!html.includes("data-licence="), "a plain member was handed a licence toggle");
  assert.ok(!html.includes("data-act="));
  assert.ok(html.includes("Photographer"));
});

// ---------------------------------------------------------------------------
// THE MARKS ARE THE BEAN HANDLES' (A35)
//
// Not two icons picked for a web page. A myClick handle's top lobe wears its
// DESTINATION's glyph, and the two seats this console sells are two of those
// destinations -- so somebody who has used the app recognises both without being
// told. Getting either one wrong points a paid seat at the wrong part of the product.
// ---------------------------------------------------------------------------

// A40: PHOTOGRAPHER IS THE IRIS THE CAMERA DESTINATION ACTUALLY WEARS.
//
// The column has now worn three marks, and each replacement was the same mistake
// corrected one step further. `viewfinder` was the Clicks hub's, which pointed a paid
// seat at the wrong destination. The SF Symbol `camera` pointed at the right
// destination with the wrong drawing -- a generic symbol standing in for a mark the app
// draws itself. The iris IS that mark: six blades on fixed pins, breathing on a 3s
// loop, the same geometry CameraFocusGlyph re-clocks in the app.
//
// EACH SUPERSEDED MARK IS DELETED, NOT LEFT BESIDE THE NEW ONE. That is the discipline
// the bean commit set when it removed viewfinderGlyph, and this pins both.
test("PHOTOGRAPHER IS THE CAMERA DESTINATION'S IRIS, not a stand-in symbol", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  const iris = toggleTag(html, "photographer");
  assert.match(iris, /aria-label="Photographer for/);
  // Six blades on six 60-degree pins, plus the seam repaint riding blade 0's, each swung
  // about the pivot at (9.6, 0).
  assert.equal((html.match(/<g data-blade="\d"/g) ?? []).length, 7, "the iris is not seven blades");
  for (const pin of [0, 60, 120, 180, 240, 300]) {
    assert.ok(html.includes(`<g transform="rotate(${pin})">`), `no blade on the ${pin} degree pin`);
  }
  // The mechanism transform: the canonical's 2.6x and 30-degree turn, which puts every
  // pin outside the frame so the blades enter from the edges, on the app's own centre
  // (shifted 1.8pt left of optical centre -- see CameraFocusGlyph.mechanismCenterOffsetX).
  assert.match(html, /<g transform="translate\(9\.2 19\) rotate\(30\) scale\(2\.6\)">/);
  const views = readFileSync(
    fileURLToPath(new URL("../../web/console/views.js", import.meta.url)),
    "utf8",
  );
  assert.ok(
    !/export function viewfinderGlyph/.test(views),
    "the viewfinder mark is still exported, so a later row can pick the wrong one again",
  );
  assert.ok(
    !/function cameraGlyph/.test(views),
    "the stand-in camera symbol is still in the file, so a later row can pick it again",
  );
});

test("THE IRIS INHERITS THE BUTTON'S COLOUR, so the held state inverts it like the rain", () => {
  // The canonical asset is full colour -- a white flood behind dark gradient blades --
  // and could not live in this column: `aria-pressed="true"` fills the button and sets
  // `color: var(--bg)`, so a mark carrying its own colours would sit unchanged on an
  // inverted button while the rain beside it flipped. Flattened to currentColor, both
  // marks invert by the same one rule.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  const iris = html.slice(html.indexOf("data-iris"));
  assert.ok(!/#[0-9a-f]{3,6}/i.test(iris), "the iris still carries a hard-coded colour");
  // A gradient reference, specifically. The seam wedge is a `url(#...)` too and is a
  // clip rather than a paint, so it neither carries colour nor blocks the inversion.
  assert.ok(
    !/(fill|stroke)="url\(#/.test(iris),
    "the iris is still painted from a gradient, which cannot invert",
  );
  assert.match(iris, /fill="currentColor"/);
  assert.match(iris, /stroke="currentColor"/);
});

test("EVERY IRIS IN THE TABLE OWNS ITS DEFS, or one row's blades reference another's", () => {
  // The blade is drawn once and <use>d six times, and a <use> resolves against the
  // WHOLE DOCUMENT -- so forty rows sharing one id would have thirty-nine rows pointing
  // at the first row's path. The id is derived from the row's own key.
  const html = renderMemberRows([MEMBER, PHOTOGRAPHER], null, { canAdmin: true, dash: BOTH_SPARE });
  const ids = [...html.matchAll(/<g id="([^"]+)-blade"/g)].map((m) => m[1]);
  assert.equal(ids.length, 2, "the fixture stopped drawing two irises");
  assert.equal(new Set(ids).size, 2, "two rows share one blade id");
  for (const id of ids) {
    assert.equal((html.match(new RegExp(`href="#${id}-blade"`, "g")) ?? []).length, 7);
  }
  // The seam wedge is a second document-wide name and collides the same way.
  const clips = [...html.matchAll(/<clipPath id="([^"]+)-seam"/g)].map((m) => m[1]);
  assert.equal(new Set(clips).size, 2, "two rows share one seam clip id");
});

test("a hostile account id cannot break out of the iris defs either", () => {
  // The id is built from a database id, so it is REDUCED to the characters an id may
  // hold rather than escaped -- an attribute-escaped id would still be a broken
  // `url(#...)` reference, and a raw one would be an injection.
  const html = licenceControl({ ...MEMBER, account_id: HOSTILE }, BOTH_SPARE);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.match(html, /<g id="iris-[A-Za-z0-9_-]+-blade"/);
  assert.match(html, /<clipPath id="iris-[A-Za-z0-9_-]+-seam"/);
});

test("STREAMING IS StreamMatrixGlyph, which is why .stream has no SF Symbol at all", () => {
  // `Destination.symbol` returns nil for `.stream` BY DESIGN (#F11) -- the rain is a
  // Canvas, so there is no symbol to ship and it is drawn as SVG circles here. Three
  // columns of twelve, on the app's own 22x38 canvas.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal((html.match(/<g data-col="\d"/g) ?? []).length, 3, "the rain is not three columns");
  // A40: 36 and not 37. The camera's lens was the odd circle out; the iris is six
  // blade paths and no circle at all, so this count is now the rain's alone.
  assert.equal((html.match(/<circle/g) ?? []).length, 3 * 12, "36 rain dots and nothing else");
});

test("THE MARKUP IS THE STILL FRAME AT t = 0, which is what the app draws when inactive", () => {
  // The frame reduced motion leaves on screen, and the frame a page with no clock
  // shows. Each column sits at startY + frac(delay / 2.6) * travel, for delays
  // 0.2 / 0.65 / 1.0 on a 22-high glyph: startY -24.32, travel 33.58, so the three
  // columns are staggered at -21.73, -15.92 and -11.40 -- which is the stagger that
  // makes it read as rain rather than as one falling block.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.match(html, /<g data-col="0" transform="translate\(0 -21\.73\)"/);
  assert.match(html, /<g data-col="1" transform="translate\(0 -15\.92\)"/);
  assert.match(html, /<g data-col="2" transform="translate\(0 -11\.40\)"/);
  // And the geometry the clock needs is carried on the glyph rather than re-derived,
  // so the drawing and the animation cannot drift apart.
  assert.match(html, /data-rain data-start="-24\.32" data-travel="33\.58"/);
});
