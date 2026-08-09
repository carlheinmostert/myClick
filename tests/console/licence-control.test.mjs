// THE LICENCE COLUMN. Three states -- None / Streaming / Photographer -- on the
// member's own row, replacing the seat table entirely.
//
// THE TWO TYPES RUN OUT SEPARATELY. A photographer seat includes streaming; a
// streaming seat only receives; and an Organisation can be out of one while it
// still holds spares of the other. So availability is decided per type, and an
// unavailable option must be IMPOSSIBLE TO CHOOSE rather than refused after the
// press -- the refusal exists server-side as a backstop for a seat that moved
// between the read and the press, not as the way an administrator finds out.

import { test } from "node:test";
import assert from "node:assert/strict";
import { licenceControl, licenceAvailability, renderMemberRows } from "../../web/console/views.js";
import { MEMBER, PHOTOGRAPHER, INVITATION, DASH, HOSTILE } from "./fixtures.mjs";

// A dashboard with exactly the spare counts a case needs.
const dashWith = ({ photoOwned, photoAssigned, streamOwned, streamAssigned }) => ({
  ...DASH,
  photographer_seats_owned: photoOwned,
  photographer_seats_assigned: photoAssigned,
  streaming_seats_owned: streamOwned,
  streaming_seats_assigned: streamAssigned,
});

const BOTH_SPARE = dashWith({ photoOwned: 8, photoAssigned: 3, streamOwned: 40, streamAssigned: 12 });
const NO_PHOTOGRAPHER = dashWith({ photoOwned: 3, photoAssigned: 3, streamOwned: 40, streamAssigned: 12 });
const NO_STREAMING = dashWith({ photoOwned: 8, photoAssigned: 3, streamOwned: 12, streamAssigned: 12 });
const NEITHER = dashWith({ photoOwned: 3, photoAssigned: 3, streamOwned: 12, streamAssigned: 12 });

// Whether a given option carries `disabled`, read out of the rendered markup.
function optionDisabled(html, value) {
  const pattern = new RegExp(`<option value="${value}"[^>]*>`, "i");
  const match = html.match(pattern);
  assert.ok(match, `no option with value="${value}" in:\n${html}`);
  return / disabled/.test(match[0]);
}

function optionSelected(html, value) {
  const match = html.match(new RegExp(`<option value="${value}"[^>]*>`, "i"));
  assert.ok(match, `no option with value="${value}"`);
  return / selected/.test(match[0]);
}

// ---------------------------------------------------------------------------
// The spare counts themselves
// ---------------------------------------------------------------------------

test("spare is owned minus assigned, counted separately for each type", () => {
  assert.deepEqual(licenceAvailability(BOTH_SPARE), { photographer: 5, streaming: 28 });
  assert.deepEqual(licenceAvailability(NO_PHOTOGRAPHER), { photographer: 0, streaming: 28 });
  assert.deepEqual(licenceAvailability(NO_STREAMING), { photographer: 5, streaming: 0 });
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
// Which options can be chosen
// ---------------------------------------------------------------------------

test("with both types spare, every option can be chosen", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal(optionDisabled(html, ""), false, "None is never unavailable");
  assert.equal(optionDisabled(html, "streaming"), false);
  assert.equal(optionDisabled(html, "photographer"), false);
});

test("photographer can be exhausted while streaming remains, and only photographer goes", () => {
  const html = licenceControl(MEMBER, NO_PHOTOGRAPHER);
  assert.equal(optionDisabled(html, "photographer"), true, "no photographer seat is spare");
  assert.equal(optionDisabled(html, "streaming"), false, "streaming seats were still spare");
});

test("streaming can be exhausted while photographer remains, and only streaming goes", () => {
  const html = licenceControl(MEMBER, NO_STREAMING);
  assert.equal(optionDisabled(html, "streaming"), true);
  assert.equal(optionDisabled(html, "photographer"), false);
});

test("with neither spare, both go and None is still there -- a seat can always be handed back", () => {
  const html = licenceControl(MEMBER, NEITHER);
  assert.equal(optionDisabled(html, "photographer"), true);
  assert.equal(optionDisabled(html, "streaming"), true);
  assert.equal(optionDisabled(html, ""), false);
});

test("a row's OWN product is never disabled, however exhausted that type is", () => {
  // Keeping the seat you already hold consumes no spare. Disabling it would make a
  // held seat unselectable in its own menu, which reads as an error on every row of
  // a fully allocated Organisation.
  const html = licenceControl(PHOTOGRAPHER, NEITHER);
  assert.equal(optionDisabled(html, "photographer"), false);
  assert.equal(optionSelected(html, "photographer"), true);
  assert.equal(optionDisabled(html, "streaming"), true, "the type they do NOT hold is still gone");
});

test("a member holding a streaming seat keeps streaming selectable when streaming is exhausted", () => {
  const holder = { ...MEMBER, licence_id: "lic-9", licence_product: "streaming" };
  const html = licenceControl(holder, NO_STREAMING);
  assert.equal(optionDisabled(html, "streaming"), false);
  assert.equal(optionSelected(html, "streaming"), true);
});

test("a member with no seat has None selected, so the control opens on the truth", () => {
  const html = licenceControl(MEMBER, BOTH_SPARE);
  assert.equal(optionSelected(html, ""), true);
  assert.equal(optionSelected(html, "photographer"), false);
});

test("an unavailable option says WHY it cannot be chosen, rather than just going grey", () => {
  assert.match(licenceControl(MEMBER, NO_PHOTOGRAPHER), /Photographer - none spare/);
});

// ---------------------------------------------------------------------------
// When we cannot tell
// ---------------------------------------------------------------------------

test("with the dashboard unread, the control is disabled outright rather than guessing", () => {
  // A control that might silently promise a seat that does not exist is worse than
  // no control. This is the one place the console refuses to offer a choice.
  const html = licenceControl(PHOTOGRAPHER, null);
  assert.match(html, /<select[^>]* disabled/);
  assert.ok(!html.includes(`data-act="licence"`), "a disabled control must not still be wired up");
  assert.match(html, /could not read your seat totals/);
  assert.ok(html.includes("Photographer"), "it still shows what they actually hold");
});

// ---------------------------------------------------------------------------
// Invitation rows
// ---------------------------------------------------------------------------

test("an invitation row renders words, not a control -- there is nobody to give a seat to yet", () => {
  // A licence assigned before somebody is Active would have to be HELD for them,
  // and nothing in the schema holds a seat. Saying so is honest; a control that
  // silently did nothing would not be.
  const html = licenceControl(INVITATION, BOTH_SPARE);
  assert.ok(!html.includes("<select"));
  assert.ok(!html.includes("data-act="));
  assert.match(html, /None - set one once they join/);
});

test("a REMOVED member gets no control either, because the write would always refuse them", () => {
  // set_organisation_member_licence requires an ACTIVE membership and raises for
  // anybody else. Offering the menu here would be offering a refusal -- the same
  // failure as leaving an exhausted seat type selectable, on the one row where the
  // reason is not about seats at all.
  const removed = { ...MEMBER, member_status: "removed", removed_at: "2026-07-20T00:00:00Z" };
  const html = licenceControl(removed, BOTH_SPARE);
  assert.ok(!html.includes("<select"));
  assert.ok(!html.includes("data-act="));
  assert.match(html, /None - reinstate them first/);
});

test("the whole Members table offers a licence control only on rows that can take one", () => {
  const rows = [
    INVITATION,
    MEMBER,
    { ...MEMBER, account_id: "acc-gone", member_status: "removed", removed_at: "2026-07-20T00:00:00Z" },
  ];
  const html = renderMemberRows(rows, null, { canAdmin: true, dash: BOTH_SPARE });
  assert.equal(
    (html.match(/<select class="licence"/g) ?? []).length,
    1,
    "a licence control appeared on a row the database would refuse",
  );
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

test("the control carries a label, because a bare select in a table row names nothing", () => {
  assert.match(licenceControl(MEMBER, BOTH_SPARE), /aria-label="Licence for [^"]+"/);
});

test("a plain member sees the licence as a word, not as a control they cannot use", () => {
  const html = renderMemberRows([PHOTOGRAPHER], null, { canAdmin: false, dash: DASH });
  assert.ok(!html.includes("<select"));
  assert.ok(html.includes("Photographer"));
});
