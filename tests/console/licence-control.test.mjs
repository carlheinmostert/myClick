// THE LICENCE COLUMN. TWO TOGGLES -- Streaming and Photographer -- on the member's
// own row, replacing the seat table entirely.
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
  licenceWords,
  licenceAvailability,
  heldSeatNote,
  renderMemberRows,
} from "../../web/console/views.js";
import {
  MEMBER,
  PHOTOGRAPHER,
  INVITATION,
  HELD_INVITATION,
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
// TWO TOGGLES, NO None (A35)
// ---------------------------------------------------------------------------

test("THERE ARE EXACTLY TWO CONTROLS AND NEITHER OF THEM IS None", () => {
  // The whole shape of the change, pinned in one place. A third button would be a
  // None button whatever it was called, and a radio anywhere would be a control that
  // cannot be un-chosen -- which is the affordance this column is built on.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal((html.match(/<button/g) ?? []).length, 2, "the pair is not a pair");
  assert.ok(!html.includes("<input"), "a radio survived");
  assert.ok(!/>None</.test(html), "there is still a None button");
  assert.match(html, /<span class="licence" role="group" aria-label="Licence for [^"]+"/);
});

test("NEITHER PRESSED IS NO LICENCE, which is what a member with no seat shows", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal(nothingHeld(html), true, "a member holding nothing showed something held");
});

test("THE ONE THEY HOLD IS PRESSED, AND ONLY THAT ONE -- both-held is not a state", () => {
  // A paid Photographer licence already includes Streaming (ADR-0042), so two
  // independent checkboxes would let this screen show something the database cannot
  // be. Mutual exclusion is the model, not the widget.
  const html = licenceControl(PHOTOGRAPHER, BOTH_SPARE);
  assert.equal(optionHeld(html, "photographer"), true);
  assert.equal(optionHeld(html, "streaming"), false);
  const streaming = licenceControl(
    { ...MEMBER, licence_id: "lic-9", licence_product: "streaming" },
    BOTH_SPARE,
  );
  assert.equal(optionHeld(streaming, "streaming"), true);
  assert.equal(optionHeld(streaming, "photographer"), false);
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

test("A SEAT CAN ALWAYS BE HANDED BACK, however exhausted that type is", () => {
  // What the None option used to guarantee, and the reason the pair is deselectable
  // rather than a two-way switch: releasing costs no spare seat, so the toggle a row
  // holds is NEVER barred -- pressing it is how a seat goes back to the pool.
  const html = licenceControl(PHOTOGRAPHER, NEITHER);
  assert.equal(optionBarred(html, "photographer"), false, "a held seat could not be handed back");
  assert.equal(optionHeld(html, "photographer"), true);
  assert.equal(optionBarred(html, "streaming"), true, "the type they do NOT hold is still gone");
});

// A21 gap (2026-08-14): photographer → streaming is a downgrade/replace, not
// "add streaming on top". Streaming must stay choosable when spare; the Members
// write drops photographer then assigns streaming in one transaction. Greying it
// as "already included" was the live console bug that blocked the picker.
test("a photographer row can choose Streaming when streaming is spare (downgrade replace)", () => {
  const html = licenceControl(PHOTOGRAPHER, BOTH_SPARE);
  assert.equal(optionBarred(html, "streaming"), false);
  assert.ok(!/already included in Photographer/.test(html));
  assert.equal(optionBarred(html, "photographer"), false);
});

test("a photographer row still greys Streaming only when no streaming seat is spare", () => {
  const html = licenceControl(PHOTOGRAPHER, NO_STREAMING);
  assert.equal(optionBarred(html, "streaming"), true);
  assert.match(said(PHOTOGRAPHER, NO_STREAMING), /Streaming cannot be chosen/);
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

test("the held product stays pressable even when that type is exhausted", () => {
  // Releasing the seat already held for them consumes no further spare, exactly as on
  // a member's row -- and it is the only way to give it back.
  const html = licenceControl(HELD_INVITATION, NEITHER);
  assert.equal(optionBarred(html, "photographer"), false);
  assert.equal(optionBarred(html, "streaming"), true);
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
  // And each kind is wired to the write that can actually act on it -- TWICE each,
  // because the wiring is on the toggles and there are two of them. It was three when
  // there was a None button; that count moving is the change, and a count that did
  // not move would mean a third control survived somewhere.
  assert.equal((html.match(/data-act="invitation-licence"/g) ?? []).length, 4);
  assert.equal((html.match(/data-act="licence"/g) ?? []).length, 2);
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
  assert.equal((html.match(/data-licence="licence-acc-1"/g) ?? []).length, 2);
  assert.equal((html.match(/data-licence="licence-acc-2"/g) ?? []).length, 2);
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

test("PHOTOGRAPHER IS THE CAMERA DESTINATION'S MARK, and not the Clicks hub's viewfinder", () => {
  // `Destination.symbol` returns "camera" for `.camera`. The viewfinder this column
  // used to wear belongs to the Clicks hub, which is a different destination
  // entirely -- so the old drawing is gone rather than kept beside the new one.
  const camera = toggleTag(licenceControl(MEMBER, BOTH_SPARE), "photographer");
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.match(camera, /aria-label="Photographer for/);
  // A camera body with a lens: one closed path and one circle.
  assert.match(html, /<circle cx="12" cy="12\.8" r="3\.6"\/>/);
  const views = readFileSync(
    fileURLToPath(new URL("../../web/console/views.js", import.meta.url)),
    "utf8",
  );
  assert.ok(
    !/export function viewfinderGlyph/.test(views),
    "the viewfinder mark is still exported, so a later row can pick the wrong one again",
  );
});

test("STREAMING IS StreamMatrixGlyph, which is why .stream has no SF Symbol at all", () => {
  // `Destination.symbol` returns nil for `.stream` BY DESIGN (#F11) -- the rain is a
  // Canvas, so there is no symbol to ship and it is drawn as SVG circles here. Three
  // columns of twelve, on the app's own 22x38 canvas.
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal((html.match(/<g data-col="\d"/g) ?? []).length, 3, "the rain is not three columns");
  assert.equal((html.match(/<circle/g) ?? []).length, 3 * 12 + 1, "36 rain dots and one camera lens");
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
