import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  escapeHtml,
  organisationSurface,
  renderOrganisationList,
  renderMemberRows,
  renderInvitationRows,
  renderMintedToken,
  renderConfirm,
  renderNotice,
  accountLabel,
  recordedAddress,
  contactNote,
  memberStatusLabel,
  extraLicenceNote,
  invitationState,
  invitationLink,
  productLabel,
  roleLabel,
} from "../../web/console/views.js";
import { MEMBER, PHOTOGRAPHER, INVITATION, DASH, HOSTILE, NOW } from "./fixtures.mjs";

test("escapeHtml neutralises the five dangerous characters", () => {
  assert.equal(escapeHtml(`<script>&"'`), "&lt;script&gt;&amp;&quot;&#39;");
});

test("escapeHtml renders null and undefined as empty, not as the words", () => {
  assert.equal(escapeHtml(null), "");
  assert.equal(escapeHtml(undefined), "");
});

test("escapeHtml escapes the ampersand first, so entities are not double-broken", () => {
  assert.equal(escapeHtml("&lt;"), "&amp;lt;");
});

test("an Organisation name containing markup is escaped, not executed", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "<img src=x onerror=alert(1)>", role: "admin", member_count: 3 },
  ]);
  assert.ok(!html.includes("<img"), "raw markup reached the output");
  assert.ok(html.includes("&lt;img"));
});

test("an Organisation id containing a quote cannot break out of the attribute", () => {
  const html = renderOrganisationList([
    { organisation_id: `o1" onclick="alert(1)`, name: "X", role: "admin", member_count: 1 },
  ]);
  assert.ok(!html.includes(`onclick="alert(1)"`), "attribute injection succeeded");
  assert.ok(html.includes("&quot;"));
});

test("the Organisation list shows the member count, the role and the id", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield Preparatory", role: "admin", member_count: 84 },
  ]);
  assert.ok(html.includes("Greenfield Preparatory"));
  assert.ok(html.includes("84"));
  assert.ok(html.includes("Seat Admin"), "the role is labelled, not the raw database value");
  assert.ok(html.includes('data-organisation-id="o1"'));
});

test("a notice escapes its own content", () => {
  const html = renderNotice({ title: "<b>x</b>", body: "plain" });
  assert.ok(!html.includes("<b>x</b>"));
  assert.ok(html.includes("&lt;b&gt;"));
});

test("a notice carries the mark the treatment depends on", () => {
  const html = renderNotice({ title: "t", body: "b" });
  assert.ok(html.includes('class="mark"'));
  assert.ok(html.includes('class="notice"'));
});

// ---------------------------------------------------------------------------
// Which surface an Organisation gets. Three states, decided from
// list_my_organisations alone.
// ---------------------------------------------------------------------------

test("an admin of an ACTIVE Organisation gets the admin surface", () => {
  assert.equal(organisationSurface({ role: "admin", state: "active" }), "admin");
});

test("a plain member gets the member surface even when the Organisation is active", () => {
  assert.equal(organisationSurface({ role: "member", state: "active" }), "member");
});

test("an admin of a SUSPENDED Organisation gets its own surface, not the admin one", () => {
  // is_organisation_admin gates on the Organisation's state as well as the
  // membership's, so this person reads role 'admin' while every admin read
  // returns empty and every admin write raises.
  assert.equal(organisationSurface({ role: "admin", state: "suspended" }), "inactive");
  assert.equal(organisationSurface({ role: "admin", state: "closed" }), "inactive");
});

test("a member of a suspended Organisation is still a member, not an inactive admin", () => {
  assert.equal(organisationSurface({ role: "member", state: "suspended" }), "member");
});

test("a missing row falls to the member surface, which shows no controls and no failure", () => {
  assert.equal(organisationSurface(null), "member");
  assert.equal(organisationSurface(undefined), "member");
  assert.equal(organisationSurface({}), "member");
});

// ---------------------------------------------------------------------------
// The Members table: who a row is
// ---------------------------------------------------------------------------

test("the signed-in admin's own row reads You, and everybody else reads as their address", () => {
  const html = renderMemberRows(
    [
      { ...MEMBER, account_id: "acc-me", address: "me@greenfield.test" },
      { ...MEMBER, account_id: "acc-other", address: "other@greenfield.test" },
    ],
    "acc-me",
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes(">You<"));
  assert.ok(html.includes("other@greenfield.test"));
});

test("a member with an address on record says where it came from, and still carries the id", () => {
  const html = renderMemberRows([MEMBER], null, { canAdmin: true, dash: DASH });
  assert.ok(html.includes("parent@greenfield.test"), "the address is the primary label");
  assert.ok(html.includes("Recorded from the account 2026-08-08"), "the provenance is in words");
  // The id has to stay reachable: the audit trail speaks in ids and an admin has
  // to be able to cross the two.
  assert.ok(html.includes(`title="acc-1"`), "the account id was dropped from the row entirely");
});

test("a member with NO address falls back to the id and says why, rather than a blank cell", () => {
  // escapeHtml(null) is "", so a naive interpolation would leave a silently empty
  // PII cell -- which reads as a rendering fault rather than as the truth.
  const html = renderMemberRows(
    [{ ...MEMBER, account_id: "acc-2", address: null, address_status: "none_recorded" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("acc-2"));
  assert.ok(html.includes("No address on record"));
});

test("a closed account says its account is closed, and does not read as an oversight", () => {
  const html = renderMemberRows(
    [{ ...MEMBER, address: null, address_status: "account_closed" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("This account has been closed"));
  assert.ok(!html.includes("No address on record"));
});

test("an address CONFIRMED by invitation is not described as one we merely read off the account", () => {
  // Since the addressed-invitation slice this branch has a writer:
  // accept_organisation_invitation stamps 'confirmed' when the invitation named
  // the address. The two provenances are different facts.
  const html = renderMemberRows([{ ...MEMBER, address_provenance: "confirmed" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(html.includes("Confirmed by invitation"));
  assert.ok(!html.includes("Recorded from the account"), "the two provenances rendered identically");
});

test("an unrecognised address status renders verbatim rather than blank", () => {
  assert.equal(contactNote({ address_status: "some_future_state" }), "some_future_state");
});

test("your own row still reads You, and carries your recorded address so drift is visible", () => {
  // The session bar shows the LIVE address; this shows the SNAPSHOT. When they
  // disagree, this row is the only place anybody can discover it.
  const html = renderMemberRows([{ ...MEMBER, account_id: "acc-me" }], "acc-me", {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(html.includes(">You<"));
  assert.ok(html.includes("parent@greenfield.test"));
});

test("accountLabel prefers you, then the address, then the id", () => {
  assert.equal(accountLabel("acc-1", "acc-1", []), "You");
  assert.equal(accountLabel("acc-1", null, [MEMBER]), "parent@greenfield.test");
  assert.equal(accountLabel("acc-1", null, []), "acc-1");
  assert.equal(accountLabel(null, null, []), null);
  assert.equal(recordedAddress(null, [MEMBER]), null);
});

test("an invitation row's null account_id never matches a null viewer id", () => {
  // The trap: if both are null, a loose equality check labels somebody else's
  // invitation "You".
  const html = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(!html.includes(">You<"));
  assert.ok(html.includes("newparent@greenfield.test"));
});

test("an address that is markup cannot break out of the cell OR the title", () => {
  // An admin types this value into the invite panel, so it really is data the
  // reader does not control -- and an unescaped quote in title="" is an attribute
  // break, not a text break.
  const html = renderMemberRows([{ ...MEMBER, account_id: HOSTILE, address: HOSTILE }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a hostile address on an INVITATION row cannot break out of the link or the cancel control", () => {
  const html = renderMemberRows(
    [{ ...INVITATION, invitation_id: HOSTILE, address: HOSTILE }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a role arriving as markup is escaped, not rendered", () => {
  const html = renderMemberRows([{ ...MEMBER, role: "<b>admin</b>" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!html.includes("<b>admin</b>"));
  assert.ok(html.includes("&lt;b&gt;"));
});

// ---------------------------------------------------------------------------
// The Members table: standing, controls and the seats behind a row
// ---------------------------------------------------------------------------

test("the joining ladder renders as words, not as database values", () => {
  assert.equal(memberStatusLabel({ member_status: "invited" }), "Invited");
  assert.equal(memberStatusLabel({ member_status: "invitation_expired" }), "Invitation expired");
  assert.equal(memberStatusLabel({ member_status: "invitation_cancelled" }), "Cancelled");
  assert.equal(memberStatusLabel({ member_status: "active" }), "Active");
  assert.equal(
    memberStatusLabel({ member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }),
    "Removed 2026-08-09",
  );
});

test("an unrecognised standing renders verbatim, so a server-side addition looks odd not invisible", () => {
  assert.equal(memberStatusLabel({ member_status: "some_future_state" }), "some_future_state");
});

test("a MISSING standing says so rather than leaving the cell blank", () => {
  assert.equal(memberStatusLabel({ member_status: null }), "No standing recorded");
  assert.equal(memberStatusLabel({}), "No standing recorded");
});

test("a REMOVED member is shown, not hidden, because reinstatement is only reachable from here", () => {
  const html = renderMemberRows(
    [{ ...MEMBER, member_status: "removed", removed_at: "2026-07-20T00:00:00Z" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("Removed 2026-07-20"));
  assert.ok(html.includes(`data-act="reinstate"`));
  assert.ok(!html.includes(`data-act="remove"`), "a removed member cannot be removed again");
});

test("a REMOVED member still reads as their address, so an admin can tell who left", () => {
  const html = renderMemberRows(
    [{ ...MEMBER, member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("parent@greenfield.test"));
  assert.ok(!html.includes("No address on record"));
});

test("nothing destructive is offered on your own row", () => {
  // A sole admin is protected by the database, but one admin of two can demote or
  // remove themselves out of the console entirely with a single press, and there
  // is no self-service way back.
  const html = renderMemberRows([{ ...MEMBER, account_id: "acc-me", role: "admin" }], "acc-me", {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!html.includes(`data-act="remove"`));
  assert.ok(!html.includes(`data-act="role"`));
});

test("the role control offers the OPPOSITE role, so pressing it always changes something", () => {
  const html = renderMemberRows(
    [
      { ...MEMBER, account_id: "a1", role: "member" },
      { ...MEMBER, account_id: "a2", role: "admin" },
    ],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes(`data-account="a1" data-role="admin"`));
  assert.ok(html.includes(`data-account="a2" data-role="member"`));
});

test("a plain member sees the same table with no controls at all", () => {
  const html = renderMemberRows([MEMBER, PHOTOGRAPHER], null, { canAdmin: false, dash: DASH });
  assert.ok(!html.includes("data-act="), "a control reached a non-admin");
  assert.ok(!html.includes("<select"));
  assert.ok(html.includes("parent@greenfield.test"), "a member still sees the table itself");
});

test("a member holding more than one seat says so, because a hidden seat is a billed seat nobody can find", () => {
  assert.equal(extraLicenceNote({ extra_licence_count: 0 }), "");
  assert.match(extraLicenceNote({ extra_licence_count: 1 }), /1 more seat\b/);
  assert.match(extraLicenceNote({ extra_licence_count: 3 }), /3 more seats\b/);
  const html = renderMemberRows([{ ...PHOTOGRAPHER, extra_licence_count: 2 }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(html.includes("Holds 2 more seats"));
});

test("an ACTIVE member with no device says nothing will reach them", () => {
  // account.identity_public_key is null: no device has ever provisioned crypto.
  // It is a flag on Active, not a stage before it -- a marketing officer who only
  // ever uses the console is permanently null, so this is a sub-line and not a
  // status word that would be a permanent lie about her.
  const html = renderMemberRows([{ ...MEMBER, has_identity_key: false }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(html.includes("No device yet"));
  assert.ok(html.includes("Active"), "the standing word is still Active");
});

test("an invitation row is not accused of having no device -- has_identity_key is null there", () => {
  const html = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(!html.includes("No device yet"));
});

// ---------------------------------------------------------------------------
// Invitation rows inside the Members table
// ---------------------------------------------------------------------------

test("an invitation row shows when it was sent, when it runs out, and its link", () => {
  const html = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(html.includes("Invited"));
  assert.ok(html.includes("Invited 2026-08-09, the invitation runs out 2026-08-23"));
  assert.ok(html.includes("https://myclick.camera/console?invite=inv-1"));
});

// ---------------------------------------------------------------------------
// THE STRANDED INVITATION.
//
// The invitee joins on the COHORT LINK instead of the link addressed to them. Their
// addressed invitation is untouched -- used_count 0, unrevoked, unexpired -- so it
// stays live, any seat it holds stays out of the pool until expiry, and they are
// rendered twice on this table. Nothing sweeps it and no read RPC said why, so an
// admin looking at a full seat count had no way to find the reason.
//
// The console can see it without being told: both arms of
// list_organisation_member_rows carry `address`, and both are in the array
// renderMemberRows is handed.
// ---------------------------------------------------------------------------

// The pair as it actually arrives: an active member, and a live addressed invitation
// to the same address holding a photographer seat.
const STRANDED_MEMBER = {
  ...MEMBER,
  account_id: "acc-joined",
  address: "newteacher@greenfield.test",
  member_status: "active",
};
const STRANDED_INVITATION = {
  ...INVITATION,
  invitation_id: "inv-stranded",
  address: "newteacher@greenfield.test",
  licence_product: "photographer",
};

test("an invitation whose address is ALREADY A MEMBER says so, and says the seat is still out", () => {
  const html = renderMemberRows([STRANDED_MEMBER, STRANDED_INVITATION], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.match(html, /Somebody with this address is already a member here/);
  assert.match(html, /can no longer let anybody in/);
  assert.match(html, /only holding the seat/);
});

test("the stranded note names BOTH remedies, and the non-destructive one first", () => {
  // Verified against a live database: setting the invitation's licence to None takes
  // photographer_seats_held from 1 to 0 and leaves _organisation_invitation_is_live
  // true. An earlier draft named only cancelling, which sent an admin to the
  // destructive exit for a problem the row's own licence control solves.
  const html = renderMemberRows([STRANDED_MEMBER, STRANDED_INVITATION], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.match(html, /Set its licence to None to free the seat and leave the invitation alone/);
  assert.match(html, /cancel the invitation, which frees the seat too/);
  const setIndex = html.indexOf("Set its licence to None");
  const cancelIndex = html.indexOf("cancel the invitation, which frees");
  assert.ok(setIndex < cancelIndex, "the destructive remedy is offered first");
});

test("the note does NOT promise that cancelling makes the row go away, because it does not", () => {
  // Verified against a live database: after revoke_organisation_invitation the row is
  // STILL returned by list_organisation_member_rows with member_status
  // 'invitation_cancelled' -- the dedupe is on used_count, not on revoked_at. A draft
  // of this sentence said "cancel the invitation to clear the row as well", which is
  // simply false. Nothing an admin can press removes this row.
  const html = renderMemberRows([STRANDED_MEMBER, STRANDED_INVITATION], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!/clear the row/.test(html), "the note promises the row can be cleared");
  assert.match(html, /marks this row Cancelled/);
});

test("the stranded note names the seat that is held, not a seat it assumed", () => {
  const html = renderMemberRows(
    [STRANDED_MEMBER, { ...STRANDED_INVITATION, licence_product: "streaming" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  // The WHO column's note is deliberately product-neutral -- the licence column
  // already names the product -- so what is checked here is that it still points at
  // the seat, and that the no-seat wording never appears on a row that holds one.
  assert.match(html, /only holding the seat/);
  assert.ok(!/It holds no seat/.test(html), "a row holding a seat said it holds none");
});

test("a stranded invitation holding NO seat does not invent one", () => {
  const html = renderMemberRows(
    [STRANDED_MEMBER, { ...STRANDED_INVITATION, licence_product: null }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.match(html, /Somebody with this address is already a member here/);
  assert.match(html, /It holds no seat/);
  assert.ok(!/only holding the seat/.test(html), "it claimed a seat was held when none is");
});

test("the note NEVER claims to know how they joined -- the console sees two rows, not a route", () => {
  // The tempting sentence is "they joined on a join link". Nothing in these rows
  // records the route, so asserting it would be the exact class of defect this
  // branch keeps shipping.
  const html = renderMemberRows([STRANDED_MEMBER, STRANDED_INVITATION], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!/join link/i.test(html), "the row claims a route it cannot know");
  assert.ok(!/cohort/i.test(html), "the row claims a route it cannot know");
});

test("an ORDINARY invitation to somebody who is not a member says nothing about it", () => {
  // The note must be rare. If it fired on every invitation it would be noise, and
  // the one row that matters would be indistinguishable from the rest.
  const html = renderMemberRows([MEMBER, INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(!/already a member here/.test(html));
});

test("a REMOVED member's address does not strand a fresh invitation", () => {
  // Removal frees the seat and the row stays on the table for reinstatement. An
  // invitation to that address is not holding a seat hostage on their behalf, so
  // the note would be false.
  const html = renderMemberRows(
    [{ ...STRANDED_MEMBER, member_status: "removed" }, STRANDED_INVITATION],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(!/already a member here/.test(html));
});

test("a CANCELLED or EXPIRED invitation strands nothing, so it says nothing", () => {
  // Both are already out of _organisation_invitation_is_live, so the seat is back in
  // the pool and there is nothing to tell anybody.
  for (const status of ["invitation_expired", "invitation_cancelled"]) {
    const html = renderMemberRows(
      [STRANDED_MEMBER, { ...STRANDED_INVITATION, member_status: status }],
      null,
      { canAdmin: true, dash: DASH },
    );
    assert.ok(!/already a member here/.test(html), `a ${status} invitation claimed to strand a seat`);
  }
});

test("the address match is case-insensitive, the way the server compares addresses", () => {
  // The server normalises with lower(btrim()) everywhere it compares an address.
  // Matching any other way here would make the console disagree with the rule that
  // produced these rows, and the note would silently stop firing.
  const html = renderMemberRows(
    [
      { ...STRANDED_MEMBER, address: "  NewTeacher@Greenfield.test " },
      STRANDED_INVITATION,
    ],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.match(html, /Somebody with this address is already a member here/);
});

test("a row with no address at all never matches another row with no address", () => {
  // Two nulls are not a match. Without the empty-address guard every addressless
  // invitation would accuse every addressless member.
  const html = renderMemberRows(
    [
      { ...STRANDED_MEMBER, address: null, address_status: "none_recorded" },
      { ...STRANDED_INVITATION, address: null },
    ],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(!/already a member here/.test(html));
});

test("a LIVE invitation can be cancelled; a dead one offers nothing to press", () => {
  const live = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(live.includes(`data-act="cancel-invitation" data-token="inv-1"`));

  for (const status of ["invitation_expired", "invitation_cancelled"]) {
    const dead = renderMemberRows([{ ...INVITATION, member_status: status }], null, {
      canAdmin: true,
      dash: DASH,
    });
    assert.ok(
      !dead.includes(`data-act="cancel-invitation"`),
      `a ${status} invitation still offered a cancel control`,
    );
    assert.ok(dead.includes("Nothing to do"));
  }
});

test("the invitation link is the console URL carrying the invitation id", () => {
  assert.equal(
    invitationLink("11111111-1111-1111-1111-111111111111"),
    "https://myclick.camera/console?invite=11111111-1111-1111-1111-111111111111",
  );
});

test("an invitation id with URL-special characters is encoded into the link, not injected", () => {
  assert.ok(!invitationLink("a&b=c").includes("&b=c"));
  assert.ok(invitationLink("a&b=c").includes("a%26b%3Dc"));
});

// ---------------------------------------------------------------------------
// Cohort links -- the one surface that still renders a bearer credential
// ---------------------------------------------------------------------------

const LIVE = {
  invitation_id: "11111111-1111-1111-1111-111111111111",
  offered_role: "member",
  expiry: "2026-08-30T00:00:00Z",
  max_uses: 1,
  used_count: 0,
  revoked_at: null,
};

test("a live cohort link can be revoked and shows its code", () => {
  const html = renderInvitationRows([LIVE], NOW);
  assert.ok(html.includes(LIVE.invitation_id));
  assert.ok(html.includes(`data-act="revoke-invitation"`));
  assert.ok(html.includes("Live"));
});

test("an already-revoked link offers no revoke control", () => {
  const html = renderInvitationRows([{ ...LIVE, revoked_at: "2026-07-01T00:00:00Z" }], NOW);
  assert.ok(html.includes("Revoked"));
  assert.ok(!html.includes(`data-act="revoke-invitation"`));
});

test("an unlimited link says unlimited rather than showing a blank", () => {
  const html = renderInvitationRows([{ ...LIVE, max_uses: null, used_count: 12 }], NOW);
  assert.ok(html.includes("12 of unlimited"));
});

test("link standing puts revoked ahead of expired, because somebody chose that", () => {
  assert.equal(invitationState({ ...LIVE, revoked_at: "x", expiry: "2020-01-01" }, NOW), "Revoked");
  assert.equal(invitationState({ ...LIVE, expiry: "2020-01-01T00:00:00Z" }, NOW), "Expired");
  assert.equal(invitationState({ ...LIVE, used_count: 1, max_uses: 1 }, NOW), "Used up");
  assert.equal(invitationState(LIVE, NOW), "Live");
});

test("an unlimited link is never 'used up', however many times it has been used", () => {
  assert.equal(invitationState({ ...LIVE, max_uses: null, used_count: 400 }, NOW), "Live");
});

test("a hostile token cannot break out of the revoke control's attribute", () => {
  const html = renderInvitationRows([{ ...LIVE, invitation_id: HOSTILE }], NOW);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a freshly minted token is rendered escaped", () => {
  const html = renderMintedToken(HOSTILE);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
  assert.ok(html.includes("Your new code"));
});

// ---------------------------------------------------------------------------
// The confirmation dialog
// ---------------------------------------------------------------------------

test("the confirmation form is a dialog form, so Escape and the focus trap are the browser's", () => {
  const html = renderConfirm({ title: "t", body: "b", confirmLabel: "Do it" });
  assert.ok(html.includes(`method="dialog"`));
  assert.ok(html.includes(`value="confirm"`));
  assert.ok(html.includes(`value="cancel"`));
});

test("confirmation copy is escaped -- it interpolates ids and Organisation names", () => {
  const html = renderConfirm({
    title: `Remove ${HOSTILE}?`,
    body: "<img src=x onerror=alert(1)>",
    confirmLabel: "<b>go</b>",
  });
  assert.ok(!html.includes("<img"));
  assert.ok(!html.includes("<b>go</b>"));
  assert.ok(html.includes("&lt;img"));
});

// ---------------------------------------------------------------------------
// Labels
// ---------------------------------------------------------------------------

test("the admin role is called Seat Admin on screen, never just Admin", () => {
  assert.equal(roleLabel("admin"), "Seat Admin");
});

test("a plain member is called Member", () => {
  assert.equal(roleLabel("member"), "Member");
});

test("an unknown role passes through rather than rendering blank", () => {
  assert.equal(roleLabel("future_role"), "future_role");
  assert.equal(roleLabel(null), "");
});

test("a null licence product is the word None, not an empty cell", () => {
  // null is a CHOSEN value here -- it is one end of the three-state control -- so
  // it is a label rather than an absence somebody has to interpret.
  assert.equal(productLabel(null), "None");
  assert.equal(productLabel(undefined), "None");
  assert.equal(productLabel("photographer"), "Photographer");
  assert.equal(productLabel("streaming"), "Streaming");
  assert.equal(productLabel("future_product"), "future_product");
});

// The regex below is />\s*admin\s*</i, so an address whose local part is "admin"
// -- >admin@school.org< -- does NOT trip it, because the '@' sits between "admin"
// and the '<'. That is LUCK, not design. It is safe only because nothing derives a
// display name from an address's local part, and nothing may start.
//
// THE JOIN-LINKS TABLE IS IN THIS LOOP because it was the screen that broke the
// rule: it interpolated list_organisation_invitations' raw offered_role, so a row
// minted by a control offering "Seat Admin" came back saying "admin". It was missed
// for as long as it was because the only fixture this table is rendered with
// elsewhere carries offered_role "member", whose raw value happens to be the same
// word as its label.
test("no screen renders the bare word Admin for the role", () => {
  const picker = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield", role: "admin", member_count: 2 },
  ]);
  const members = renderMemberRows([{ ...MEMBER, role: "admin" }], null, { dash: DASH });
  const links = renderInvitationRows([{ ...LIVE, offered_role: "admin" }], NOW);
  for (const [name, html] of [["picker", picker], ["members", members], ["links", links]]) {
    assert.ok(html.includes("Seat Admin"), `${name} must say Seat Admin`);
    assert.ok(
      !/>\s*admin\s*</i.test(html.replace(/Seat Admin/g, "")),
      `${name} still renders a bare "admin" somewhere`,
    );
  }
});

// ---------------------------------------------------------------------------
// Copy and treatment discipline, read off the shipped files
// ---------------------------------------------------------------------------

const consoleDir = (name) => fileURLToPath(new URL(`../../web/console/${name}`, import.meta.url));

// WHAT SHIPS TO A BROWSER, not what the source says about itself.
//
// Every guard below is about the rendered page: no red, no green, no dashed
// underline, no word that implies a purchase. A COMMENT explaining one of those
// rules -- and each of them has one, at the place the rule bites -- reaches no
// browser and must not trip the rule it documents. A guard that could only be
// satisfied by deleting its own explanation would be quietly training the next
// person to delete the explanation.
//
// Block comments go in both languages; whole-line // comments go in JavaScript.
// A trailing // on a line of code is deliberately left alone, because stripping it
// safely would mean parsing the string literals around it -- and "https://" is a
// string this console genuinely ships.
function shipped(name) {
  return readFileSync(consoleDir(name), "utf8")
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/<!--[\s\S]*?-->/g, "")
    .split("\n")
    .filter((line) => !/^\s*\/\//.test(line))
    .join("\n");
}

const html = shipped("index.html");
const css = shipped("console.css");
const views = shipped("views.js");

test("the comment stripper actually strips, so these guards are measuring the page", () => {
  // A stripper that silently returned the whole file would make every guard below
  // pass for the wrong reason.
  assert.ok(readFileSync(consoleDir("views.js"), "utf8").includes("// Pure rendering."));
  assert.ok(!views.includes("// Pure rendering."));
  assert.ok(views.includes("Request these changes"), "the stripper ate the code as well");
});

test("nothing on this console offers to buy, pay for or purchase anything", () => {
  // There is no payment rail for an Organisation and no invoice behind any button.
  // The commit control records a REQUEST, and a word that implies otherwise would
  // be the console lying about what the press does.
  for (const [name, source] of [["index.html", html], ["views.js", views]]) {
    for (const word of [/\bbuy\b/i, /\bpurchase/i, /\bcheckout\b/i, /\bpay now\b/i]) {
      assert.ok(!word.test(source), `${name} uses ${word} on a surface that charges nobody`);
    }
  }
});

test("the commit control is labelled as a request", () => {
  assert.ok(views.includes("Request these changes"));
});

test("no rule anywhere carries a dashed or dotted underline", () => {
  // In this project that affordance means "tap to edit inline". Nothing on this
  // console edits in place, so it would promise an editor that does not exist.
  assert.ok(!/\b(dashed|dotted)\b/.test(css), "console.css carries a dashed or dotted rule");
  assert.ok(!/text-decoration/i.test(views), "views.js writes an inline text-decoration");
});

test("nothing on the console is red or green -- those are reserved elsewhere in the product", () => {
  for (const [name, source] of [["console.css", css], ["views.js", views], ["index.html", html]]) {
    for (const word of [/\bred\b/i, /\bgreen\b/i, /#[0-9a-f]*(?:ff0000|00ff00)\b/i]) {
      assert.ok(!word.test(source), `${name} names a colour that is reserved for delete or verified`);
    }
  }
});

test("no user-facing copy says capturer or school", () => {
  // "photographer" and "Organisation" are the words. A school is one kind of
  // Organisation, not the name of the thing.
  assert.ok(!/capturer/i.test(html), "index.html says capturer");
  assert.ok(!/capturer/i.test(views), "views.js says capturer");
  assert.ok(!/\bschool\b/i.test(views), "views.js says school");
  assert.ok(!/\bschool\b/i.test(html), "index.html says school");
  assert.ok(!/organization/i.test(html), "index.html uses the American spelling");
  assert.ok(!/organization/i.test(views), "views.js uses the American spelling");
});

test("the Seats and Invitations sections are gone from the page", () => {
  assert.ok(!html.includes(`id="seats-region"`));
  assert.ok(!html.includes(`id="seats-notice"`));
  assert.ok(!html.includes(`id="people-region"`));
  assert.ok(!html.includes(`id="flow-region"`));
  assert.ok(html.includes(`id="dashboard-region"`));
  assert.ok(html.includes(`id="members-region"`));
});

test("the invite button says what it does -- it CREATES invitations, it does not send them", () => {
  // There is no email rail. The panel's own hint says "We do not send the email
  // yet", the write is named "create those invitations" in actions.js, and the
  // outcome list exists precisely so the administrator can copy each link and send
  // it themselves. A button labelled "Send" was contradicted by the paragraph eight
  // lines under it, which is the worst kind of wrong: a control whose word is a
  // promise the system does not keep.
  assert.match(html, /id="invite-button"[^>]*>Create invitations</);
  assert.ok(!/>\s*Send invitations\s*</.test(html), "the button promises to send again");
  // The hint it must stay consistent with. If somebody deletes this sentence, the
  // label above is no longer explained and this test says so.
  assert.match(html, /We do not send the email yet/);
});

test("the paste hint does not promise a mail-client To: paste works, because it does not", () => {
  // The page used to say "paste straight out of a mail client's To: field or a
  // spreadsheet and it will work". The parser disproves it, and the companion
  // assertions in invite-paste.test.mjs run the proof: a To: field carries display
  // names, and every display-name form comes back refused by the server's shape
  // rule. Since the split widened to commas, Outlook's quoted "Last, First" form is
  // worse than refused -- it splits inside the name, so ONE person becomes TWO
  // refused rows.
  //
  // This is pinned on the PAGE rather than left to review because the sentence has
  // already been written once. Both halves matter: the broken promise must be gone,
  // and the warning that replaced it must still be there. Asserting only the absence
  // would go green on a hint that says nothing at all.
  assert.ok(
    !/mail client's To: field[^<]*will\s+work/i.test(html),
    "the page promises a To:-field paste works again",
  );
  assert.match(html, /Addresses only/, "the page no longer warns that names are refused");
  assert.match(
    html,
    /comes back refused/,
    "the page no longer says what happens to a display-name paste",
  );
});

// EVERY id main.js REACHES FOR, INCLUDING THE ONES IT DOES NOT SPELL AT THE CALL
// SITE. A missing element throws during module evaluation and leaves the page styled
// and completely inert -- sign-in, join and sign-out all wire up below the first of
// these lines -- so this is the check that a renamed container cannot silently take
// the whole console down.
//
// IT USED TO SEE ONLY el("..."), WHICH IS ABOUT THREE QUARTERS OF THEM. Deleting
// id="screen-picker", id="screen-join", id="screen-signin", id="members-notice",
// id="dashboard-notice", id="invitations-notice" or id="org-state" from the page
// left the whole suite green, and every one of those is dereferenced without a
// guard: show() walks EVERY id in SCREENS on EVERY call, and the notice helpers take
// the id as a PARAMETER. So three more sources are collected here:
//
//   SCREENS         the screen ids show() loops over
//   clearNotice /   the notice helpers' literal arguments
//   noticeInto
//   NOTICE_BY_ACT   the failure-routing table's values, and its ?? fallback
//
// A SWEEP THAT QUIETLY STOPS MATCHING IS WORSE THAN NO SWEEP, so the indirect ids
// are also named explicitly below: if a refactor moves one out of reach of these
// regexes, this test fails HERE rather than shrinking in silence.
function idsMainReachesFor(main) {
  const from = (re, source) => [...(source ?? main).matchAll(re)].map((m) => m[1]);
  const screensBlock = /const SCREENS = \[([^\]]*)\]/.exec(main)?.[1] ?? "";
  const noticeTable = /const NOTICE_BY_ACT = \{([\s\S]*?)\n\};/.exec(main)?.[1] ?? "";
  return {
    direct: from(/\bel\("([^"]+)"\)/g),
    indirect: [
      ...from(/"([^"]+)"/g, screensBlock),
      ...from(/\b(?:clearNotice|noticeInto)\(\s*"([^"]+)"/g),
      ...from(/:\s*"([^"]+)"/g, noticeTable),
      ...from(/NOTICE_BY_ACT\[[^\]]*\]\s*\?\?\s*"([^"]+)"/g),
    ],
  };
}

// Reached without an el("...") literal anywhere. These are the ones the old sweep
// could not see, and each of them takes the console down if it is missing.
const REACHED_INDIRECTLY = [
  "screen-signin",
  "screen-join",
  "screen-picker",
  "screen-org",
  "org-state",
  "dashboard-notice",
  "members-notice",
  "invitations-notice",
  "invite-outcome",
];

// THE SWEEP ABOVE HAS A BLIND SPOT, AND THIS IS THE PATCH FOR IT.
//
// idsMainReachesFor collects el("...") literals, the SCREENS list, the notice
// helpers' arguments and NOTICE_BY_ACT's values. A bare document.getElementById
// bypasses every one of those, so the id it names simply drops out of the sweep --
// silently, with the whole suite green.
//
// That was verified rather than argued: swapping el("confirm-dialog") for
// document.getElementById("confirm-dialog") AND deleting id="confirm-dialog" from
// index.html left the suite at 290/290, shipping a page with no <dialog> at all. On
// that page every confirmed write -- remove, role, a licence reduction, a reusable
// mint, a seat request -- dies on "Cannot set properties of null", which is the exact
// message el() was written to replace.
//
// Guarding the CALLER rather than widening the id list is deliberate and strictly
// stronger: it protects the named-error message as well as the sweep's reach, and it
// cannot be defeated by a spelling the regexes do not happen to match.
test("main.js reaches the document through el() and through nothing else", () => {
  const main = readFileSync(consoleDir("main.js"), "utf8");

  const helper = /const el = \(id\) => \{[\s\S]*?\n\};/.exec(main);
  assert.ok(
    helper,
    "the el() helper has been renamed or restructured, so this guard is measuring " +
      "nothing -- point it at the new one rather than deleting it",
  );
  const from = helper.index;
  const to = from + helper[0].length;

  const hits = [...main.matchAll(/document\.getElementById\s*\(/g)].map((m) => m.index);
  assert.equal(
    hits.length,
    1,
    `main.js calls document.getElementById ${hits.length} times; exactly one is ` +
      "allowed, inside el(). A bare call drops its id out of the static sweep and " +
      "loses the error message that names the missing element",
  );
  assert.ok(
    hits[0] > from && hits[0] < to,
    "the one document.getElementById call is OUTSIDE the el() helper, so an element " +
      "is being reached without the guard that names it when it is missing",
  );
});

test("every element id main.js reaches for exists in the shipped page", () => {
  const main = readFileSync(consoleDir("main.js"), "utf8");
  const { direct, indirect } = idsMainReachesFor(main);

  assert.ok(
    new Set(direct).size > 25,
    `the el() sweep found only ${new Set(direct).size} ids -- it has stopped matching`,
  );
  for (const id of REACHED_INDIRECTLY) {
    assert.ok(
      indirect.includes(id),
      `the sweep no longer reaches ${id} through show() or the notice helpers -- ` +
        "it is measuring less than it was, and a missing element there is a blank console",
    );
  }

  const ids = new Set([...direct, ...indirect]);
  const missing = [...ids].filter((id) => !html.includes(`id="${id}"`));
  assert.deepEqual(missing, [], `main.js reaches for ids that are not on the page: ${missing}`);
});
