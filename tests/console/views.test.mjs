import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  escapeHtml,
  organisationSurface,
  renderOrganisationList,
  renderOverviewCards,
  renderMemberRows,
  renderAuditRows,
  renderConfirm,
  renderNotice,
  accountLabel,
  recordedAddress,
  contactNote,
  memberStatusLabel,
  memberStatusDetail,
  extraLicenceNote,
  invitationLink,
  productLabel,
  roleLabel,
  auditActionLabel,
  licenceControl,
  auditPersonLabel,
  auditActorLabel,
  deliveryFault,
  deliveryFailureReason,
  memberFaults,
} from "../../web/console/views.js";
import { MEMBER, PHOTOGRAPHER, INVITATION, SWEPT_INVITATION, DASH, HOSTILE, NOW } from "./fixtures.mjs";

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

// ---------------------------------------------------------------------------
// A30 — THE ROW WHOSE ADDRESS THE RETENTION SWEEP LET GO
// ---------------------------------------------------------------------------

test("a swept invitation still appears, and says what happened to its address", () => {
  // THE WHOLE POINT OF address_status ON AN INVITATION ROW. The sweep nulls
  // addressee_email thirty days after the invitation died. Rendering `row.address`
  // straight would print an empty cell -- and list_organisation_member_rows selecting
  // on the address alone would have removed the row entirely, silently, from the table
  // an administrator reads to answer "did we ever invite this person".
  const html = renderMemberRows([SWEPT_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(html.includes("Address removed"), "the swept row renders no address and no reason");
  assert.ok(
    html.includes("30 days after this invitation ended"),
    "the row never says WHY the address is gone",
  );
  // And the row is still a cancelled invitation, which is a separate fact from its
  // address being gone.
  assert.ok(html.includes("Cancelled"));
});

test("a swept invitation does NOT claim it never had an address", () => {
  // "No address on the invitation" already exists on this table for a cohort link,
  // which genuinely never named anybody. A swept row is the opposite: it named
  // somebody and we let the name go on purpose. One sentence for both would tell an
  // administrator their addressed invitation was never addressed.
  const swept = renderMemberRows([SWEPT_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(!swept.includes("No address on the invitation"));

  // The other half of the pair, so this test cannot pass by the sentence having been
  // deleted outright: a row that really never had an address still says so.
  const cohort = renderMemberRows(
    [{ ...INVITATION, address: null, address_status: "addressed" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(cohort.includes("No address on the invitation"));
  assert.ok(!cohort.includes("Address removed"));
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
  assert.equal(memberStatusLabel({ member_status: "awaiting_email_verification" }), "Invited");
  assert.equal(memberStatusLabel({ member_status: "invitation_expired" }), "Expired");
  assert.equal(memberStatusLabel({ member_status: "invitation_cancelled" }), "Cancelled");
  assert.equal(memberStatusLabel({ member_status: "active" }), "Active");
  assert.equal(
    memberStatusLabel({ member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }),
    "Removed",
  );
});

// A32 — THE VOCABULARY IS SHORT ON PURPOSE, AND THE DATE DID NOT VANISH.
//
// "Awaiting email verification" is 27 characters under white-space: nowrap and cost
// this column about 185px of a budget that had none to spare -- more than the
// address column beside it. Every word below is one an administrator scans; the
// detail behind it is one press away, and the widths test in this file is what stops
// the words creeping back.
test("no status word is long enough to cost the table a column", () => {
  for (const status of [
    "active",
    "awaiting_email_verification",
    "invitation_expired",
    "invitation_cancelled",
    "removed",
  ]) {
    const word = memberStatusLabel({ member_status: status });
    assert.ok(
      word.length <= 9,
      `"${word}" is ${word.length} characters; the Status column is scanned, not read`,
    );
  }
});

test("the date behind Removed is kept, in the detail rather than in the word", () => {
  assert.equal(
    memberStatusDetail({ member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }),
    "Removed 2026-08-09.",
  );
  assert.equal(memberStatusDetail({ member_status: "active" }), null);
  const html = renderMemberRows(
    [{ ...MEMBER, member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("Removed 2026-08-09"), "the removal date is nowhere on the row");
});

test("an unrecognised status renders verbatim, so a server-side addition looks odd not invisible", () => {
  assert.equal(memberStatusLabel({ member_status: "some_future_state" }), "some_future_state");
});

test("a MISSING status says so rather than leaving the cell blank", () => {
  assert.equal(memberStatusLabel({ member_status: null }), "No status recorded");
  assert.equal(memberStatusLabel({}), "No status recorded");
});

test("there is NO Reinstate control anywhere (A29)", () => {
  // Removal DELETES the membership row, so a removed person is not on this list at
  // all and there is nothing to reinstate. The server-side function is a retired
  // always-raise stub, so a button still wired to it would be a control whose only
  // outcome is a raise. Asserted against a row the list can no longer produce,
  // because that is the row the deleted branch used to render.
  const html = renderMemberRows(
    [{ ...MEMBER, member_status: "removed", removed_at: "2026-07-20T00:00:00Z" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(!html.includes(`data-act="reinstate"`));
  assert.ok(!/Reinstate/.test(html));
});

test("a residual REMOVED row still reads as their address rather than a bare id", () => {
  // list_organisation_member_rows cannot produce this row any more (A29 deletes the
  // membership), but the renderer must not fall apart if one ever arrives: an admin
  // looking at residue needs to know WHO it is, and a UUID beside "No address on
  // record" would be a lie about a row that has one.
  const html = renderMemberRows(
    [{ ...MEMBER, member_status: "removed", removed_at: "2026-08-09T00:00:00Z" }],
    null,
    { canAdmin: true, dash: DASH },
  );
  assert.ok(html.includes("parent@greenfield.test"));
  assert.ok(!html.includes("No address on record"));
});

test("the reinstated AUDIT LABEL survives the retirement, because historic rows still carry it", () => {
  // auditActionLabel falls through to the raw action string for anything it does not
  // know, so deleting this entry would turn every historic row into
  // "organisation.member_reinstated" on screen. An act nobody can perform any more
  // is not an act that never happened.
  assert.equal(auditActionLabel("organisation.member_reinstated"), "Reinstated a member");
});

test("JOINING has a label, because it is now an ongoing row and not only history", () => {
  // accept_organisation_invitation writes at audience 'organisation', so a Seat-Admin
  // sees tomorrow's joins and not only the ones A41's backfill promoted. Without an
  // entry auditActionLabel falls through and the room prints the raw action string.
  assert.equal(auditActionLabel("organisation.member_joined"), "Joined the Organisation");
});

test("every action A41's backfill put in front of a school reads as words, not an identifier", () => {
  // 0133 promoted the historical rows of the five writers that never paired with the
  // retired table. They are on this surface whether or not their audience ever widens,
  // and a school reading "organisation.sponsorship_withdrawn" off its own audit page is
  // the room failing at the one thing it does.
  for (const action of [
    "organisation.created",
    "organisation.member_joined",
    "organisation.subscription_synced",
    "organisation.receive_sponsored",
    "organisation.sponsorship_withdrawn",
    "organisation.sponsorship_displaced_prior",
    "organisation.sponsorship_skipped_self_paying",
    "organisation.streaming_superseded_by_photographer",
  ]) {
    assert.notEqual(auditActionLabel(action), action, `${action} falls through to its raw string`);
  }
});

test("the two SPONSORSHIP rows a school now sees ongoing read as plain sentences", () => {
  // Carl's decision, 2026-08-18: the test is whether an event answers a question a
  // school admin will actually ask about their own people. "Why did this parent stop
  // getting photos?" is that question, so _light_sponsored_receive's receive_sponsored
  // and withdraw_stream_sponsorship's row now write at audience 'organisation' with an
  // organisation_id. They stopped being history and became the running record, and the
  // label is what a Seat-Admin actually reads.
  assert.equal(
    auditActionLabel("organisation.receive_sponsored"),
    "Sponsored streaming for a member",
  );
  assert.equal(
    auditActionLabel("organisation.sponsorship_withdrawn"),
    "Ended a streaming sponsorship",
  );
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

test("the Change column is glyphs, and every data-act value is unchanged", () => {
  // The delegation in main.js reads data-act and never the label, so turning the
  // labels into marks must not have moved any wiring. The words are still SAID: the
  // aria-label carries them for assistive technology and the hint carries them for
  // anybody who does not recognise a mark.
  const rows = renderMemberRows([{ ...MEMBER, account_id: "a1", role: "member" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.match(rows, /<button type="button" class="iconbtn" data-act="role"/);
  assert.match(rows, /<button type="button" class="iconbtn" data-act="remove"/);
  assert.match(rows, /aria-label="Make a Seat Admin"/);
  assert.match(rows, /aria-label="Remove from the Organisation"/);
  assert.match(rows, /<span class="tip-line">Make a Seat Admin<\/span>/);

  const invitation = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(invitation, /class="iconbtn" data-act="resend-invitation" data-invitation="inv-1"/);
  assert.match(invitation, /class="iconbtn" data-act="cancel-invitation" data-token="inv-1"/);
  assert.match(invitation, /aria-label="Re-send invite"/);
  assert.match(invitation, /aria-label="Cancel the invitation"/);
});

test("the role glyph INVERTS with the meaning, because it is one control on one axis", () => {
  // Two unrelated marks would make one row's button look like a different control
  // from the next row's, which is exactly what an admin scanning a column must not
  // have to re-read. So the person stays put and only the arrow flips.
  const promote = renderMemberRows([{ ...MEMBER, role: "member" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  const demote = renderMemberRows([{ ...MEMBER, role: "admin" }], null, {
    canAdmin: true,
    dash: DASH,
  });
  const arrow = (html) => /<path d="M13 (12\.5l3-3 3 3|14\.5l3 3 3-3)"\/>/.exec(html)?.[1];
  assert.equal(arrow(promote), "12.5l3-3 3 3", "promote does not point up");
  assert.equal(arrow(demote), "14.5l3 3 3-3", "demote does not point down");
  // One mark, one difference: the person is drawn identically on both.
  assert.ok(promote.includes(`<circle cx="8" cy="6.5" r="3.2"/>`));
  assert.ok(demote.includes(`<circle cx="8" cy="6.5" r="3.2"/>`));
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
  assert.match(html, /<td class="status">Invited<\/td>|<td class="status">Invited</);
  assert.ok(html.includes("Invited 2026-08-09, the invitation runs out 2026-08-23"));
  assert.ok(html.includes("https://myclick.camera/org-invite?invite=inv-1"));
});

// A30 — THE LINK IS A COPY BUTTON, AND IT IS STILL THERE.
//
// It used to be a <code> block with user-select: all, which wrapped to four or six
// monospace lines and was by a distance the largest single cause of row height. The
// answer is the button that block was a workaround for -- not dropping the link:
// deliverability to some mail hosts is exactly what two recent commits were
// fighting, and this is the out-of-band recovery path when a mail bounces.
test("A LIVE INVITATION CARRIES A COPY BUTTON, with the whole URL in its hint", () => {
  const html = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(html, /data-act="copy-invite" data-invitation="inv-1"/);
  assert.match(html, /data-link="https:\/\/myclick\.camera\/org-invite\?invite=inv-1"/);
  assert.match(html, /aria-label="Copy the invitation link"/);
  // The URL is readable without being copied, for anybody who wants to check it.
  assert.match(html, /<span class="tip-line link">https:\/\/myclick\.camera\/org-invite\?invite=inv-1<\/span>/);
  // And the block that cost the height is gone from this table.
  assert.ok(!html.includes("joinlink"), "the wrapping monospace link block is back on the row");
});

test("a DEAD invitation offers no copy button, because the link opens nothing", () => {
  for (const status of ["invitation_expired", "invitation_cancelled"]) {
    const html = renderMemberRows([{ ...INVITATION, member_status: status }], null, {
      canAdmin: true,
      dash: DASH,
    });
    assert.ok(!html.includes(`data-act="copy-invite"`), `${status} still offered its link`);
  }
});

test("a hostile invitation id cannot break out of the copy button's link", () => {
  const html = renderMemberRows([{ ...INVITATION, invitation_id: HOSTILE }], null, {
    canAdmin: true,
    dash: DASH,
  });
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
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
  // Removal frees the seat, and since A29 it deletes the row as well -- so this pair
  // cannot arise from the server any more. The guard stays because the note is
  // keyed on member_status === "active": an invitation to a departed person's
  // address is not holding a seat hostage on their behalf, so the note would be
  // false, and residue must not make it fire.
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

test("a LIVE invitation can be re-sent or cancelled; a dead one offers nothing to press", () => {
  const live = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(live.includes(`data-act="resend-invitation" data-invitation="inv-1"`));
  assert.ok(live.includes(`data-act="cancel-invitation" data-token="inv-1"`));
  assert.ok(live.includes(">Re-send invite<"));

  for (const status of ["invitation_expired", "invitation_cancelled"]) {
    const dead = renderMemberRows([{ ...INVITATION, member_status: status }], null, {
      canAdmin: true,
      dash: DASH,
    });
    assert.ok(
      !dead.includes(`data-act="cancel-invitation"`),
      `a ${status} invitation still offered a cancel control`,
    );
    assert.ok(
      !dead.includes(`data-act="resend-invitation"`),
      `a ${status} invitation still offered a re-send control`,
    );
    assert.ok(dead.includes("Nothing to do"));
  }

  const active = renderMemberRows([MEMBER], null, { canAdmin: true, dash: DASH });
  assert.ok(!active.includes(`data-act="resend-invitation"`));
});

test("the invitation link is the org-invite URL carrying the invitation id", () => {
  assert.equal(
    invitationLink("11111111-1111-1111-1111-111111111111"),
    "https://myclick.camera/org-invite?invite=11111111-1111-1111-1111-111111111111",
  );
});

test("an invitation id with URL-special characters is encoded into the link, not injected", () => {
  assert.ok(!invitationLink("a&b=c").includes("&b=c"));
  assert.ok(invitationLink("a&b=c").includes("a%26b%3Dc"));
});

// ---------------------------------------------------------------------------
// A23 overview cards + A24 audit rows
// ---------------------------------------------------------------------------

test("overview is three cards: Licenses, Members, Audit log", () => {
  const html = renderOverviewCards(DASH);
  assert.match(html, /data-room="licenses"/);
  assert.match(html, /data-room="members"/);
  assert.match(html, /data-room="audit"/);
  assert.ok(html.includes("Licenses"));
  assert.ok(html.includes("Members"));
  assert.ok(html.includes("Audit log"));
  assert.ok(!/nav-card[^>]*>\s*<strong>[^<]*Fourth/i.test(html));
});

test("Members card shows Members, Admins, Awaiting — not People", () => {
  const html = renderOverviewCards(
    { ...DASH, member_count: 10, invited_count: 3 },
    [
      { role: "admin", member_status: "active" },
      { role: "admin", member_status: "active" },
      { role: "member", member_status: "active" },
    ],
  );
  assert.match(html, /Members<\/span><span class="value">13</);
  assert.match(html, /Admins<\/span><span class="value">2</);
  assert.match(html, /Awaiting<\/span><span class="value">3</);
  assert.ok(!/People<\/span>/.test(html));
});

test("Licenses card shows used / available, never spare or remaining", () => {
  // DASH: photographer 3 used / 8 owned; streaming 12 / 40; Flow used 120 / pack 500.
  const html = renderOverviewCards(DASH);
  assert.match(html, /Photographer<\/span><span class="value">3 \/ 8</);
  assert.match(html, /Streaming<\/span><span class="value">12 \/ 40</);
  assert.match(html, /Flow<\/span><span class="value">120 \/ 500 GB/);
  assert.ok(!/remaining/i.test(html));
  assert.ok(!/spare/i.test(html));
});

// An audit row as list_organisation_audit_rows returns it: the actor and the subject
// already resolved server-side, and the raw detail carried through untouched.
const AUDIT_ROW = {
  id: "aud-1",
  created_at: "2026-08-13T10:00:00Z",
  actor_id: "acc-9",
  actor_address: "head@greenfield.test",
  actor_address_status: "on_record",
  action: "organisation.licence_set",
  detail: { from: null, to: "photographer", account_id: "acc-2" },
  subject_account_id: "acc-2",
  subject_address: "teacher@greenfield.test",
  subject_address_status: "on_record",
  invoice_number: null,
};

const auditRow = (over) => ({ ...AUDIT_ROW, ...over });

test("audit rows name when, who, what, detail, and empty invoice as a dash", () => {
  const html = renderAuditRows([AUDIT_ROW], MEMBER.account_id);
  assert.ok(html.includes("Changed a licence"));
  assert.ok(html.includes("head@greenfield.test"));
  assert.ok(html.includes("—"));
  assert.equal(auditActionLabel("organisation.members_invited"), "Invited members");
});

// ---------------------------------------------------------------------------
// A66 -- the audit log names people, and never with a uuid
// ---------------------------------------------------------------------------

test("A66: the subject of an ordinary event is named by their address, not their account id", () => {
  const html = renderAuditRows([AUDIT_ROW], null);
  assert.ok(html.includes("member: teacher@greenfield.test"));
  assert.ok(!html.includes("acc-2"), "the subject's raw account id reached the screen");
});

test("A66: the actor is named too -- a log that says what happened but not who did it is half a log", () => {
  const html = renderAuditRows([AUDIT_ROW], null);
  assert.ok(html.includes("head@greenfield.test"));
  assert.ok(!html.includes("acc-9"), "the actor's raw account id reached the screen");
});

test("A66: you are still You, on your own actions", () => {
  const html = renderAuditRows([auditRow({ actor_id: "acc-1" })], "acc-1");
  assert.ok(html.includes(">You<"));
});

test("A66: a removal is named by the address captured on the row, once, not twice", () => {
  // remove_organisation_member stores subject_address at write time; the server folds it
  // into subject_address for us, so the raw key must not ALSO print in the detail cell.
  const html = renderAuditRows(
    [
      auditRow({
        action: "organisation.member_removed",
        detail: { account_id: "acc-2", role: "member", subject_address: "gone@greenfield.test" },
        subject_address: "gone@greenfield.test",
      }),
    ],
    null,
  );
  assert.ok(html.includes("member: gone@greenfield.test"));
  assert.equal(html.match(/gone@greenfield\.test/g).length, 1);
  assert.ok(!html.includes("subject_address:"));
});

test("A66: a closed account and a vanished membership do NOT share a sentence", () => {
  const closed = renderAuditRows(
    [auditRow({ subject_address: null, subject_address_status: "account_closed" })],
    null,
  );
  const gone = renderAuditRows(
    [auditRow({ subject_address: null, subject_address_status: "no_longer_on_record" })],
    null,
  );
  assert.ok(closed.includes("someone who has since closed their account"));
  assert.ok(gone.includes("a member no longer on record"));
  // The whole point of the pair: one is a thing the person chose, the other is a thing we
  // cannot answer, and neither may be reported as the other.
  assert.ok(!closed.includes("no longer on record"));
  assert.ok(!gone.includes("closed their account"));
});

test("A66: a live member with nothing recorded is neither closed nor gone", () => {
  const html = renderAuditRows(
    [auditRow({ subject_address: null, subject_address_status: "none_recorded" })],
    null,
  );
  assert.ok(html.includes("a member with no address on record"));
});

test("A66: no state of the vocabulary ever falls back to a uuid", () => {
  for (const status of ["account_closed", "none_recorded", "no_longer_on_record"]) {
    const html = renderAuditRows(
      [
        auditRow({
          actor_address: null,
          actor_address_status: status,
          subject_address: null,
          subject_address_status: status,
        }),
      ],
      null,
    );
    assert.ok(!html.includes("acc-9"), `${status} printed the actor's uuid`);
    assert.ok(!html.includes("acc-2"), `${status} printed the subject's uuid`);
  }
});

test("A66: a status the server invents later renders verbatim rather than blank", () => {
  assert.equal(auditPersonLabel(null, "something_new"), "something_new");
  assert.equal(
    auditActorLabel({ actor_id: "acc-9", actor_address: null, actor_address_status: "something_new" }, null),
    "something_new",
  );
});

test("A66: a null status is nobody, not an unresolved somebody", () => {
  // Most actions name no subject at all. auditPersonLabel returns null so the caller can
  // leave the line out entirely rather than print a sentence about a person who is absent.
  assert.equal(auditPersonLabel(null, null), null);
  assert.equal(auditPersonLabel(null, undefined), null);
});

test("A66: a row that names nobody says nothing about a subject", () => {
  const html = renderAuditRows(
    [
      auditRow({
        action: "organisation.members_invited",
        detail: { count: 3, role: "member" },
        subject_account_id: null,
        subject_address: null,
        subject_address_status: null,
      }),
    ],
    null,
  );
  assert.ok(!html.includes("member:"));
  assert.ok(html.includes("count: 3"));
});

test("A66: a null actor is an operator action and still reads Unknown, not a blank cell", () => {
  const html = renderAuditRows(
    [
      auditRow({
        actor_id: null,
        actor_address: null,
        actor_address_status: null,
        action: "organisation.flow_pack_credited",
      }),
    ],
    null,
  );
  assert.ok(html.includes("Unknown"));
});

test("A66: a resolved address is escaped -- it is server data on an HTML page", () => {
  const html = renderAuditRows(
    [auditRow({ actor_address: `<img src=x onerror=alert(1)>`, subject_address: HOSTILE })],
    null,
  );
  assert.ok(!html.includes("<img"), "raw markup from an actor address reached the output");
  assert.ok(!html.includes(`onclick="alert(1)"`), "a subject address broke out of the cell");
  assert.ok(html.includes("&lt;img"));
  assert.ok(html.includes("&quot;"));
});

test("A66: the audit room needs no member rows -- it paints when the Members read failed", () => {
  // renderAuditRows takes two arguments now. The third used to be the Members table, and
  // this room went blank whenever that read did.
  assert.equal(renderAuditRows.length, 2);
  const html = renderAuditRows([AUDIT_ROW], null);
  assert.ok(html.includes("teacher@greenfield.test"));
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
test("no screen renders the bare word Admin for the role", () => {
  const picker = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield", role: "admin", member_count: 2 },
  ]);
  const members = renderMemberRows([{ ...MEMBER, role: "admin" }], null, { dash: DASH });
  for (const [name, html] of [["picker", picker], ["members", members]]) {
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
  assert.ok(views.includes("Update licences"), "the stripper ate the code as well");
});

// THE ONE SENTENCE ALLOWED TO SAY "buy", AND IT IS EXACT RATHER THAN A PATTERN.
//
// It is the licence floor's hint, in both its member and its invitation wording -- the
// two are written to share this clause verbatim precisely so the exemption can be one
// string instead of a family of them. licenceFloorReason in views.js is the only place
// it is written; the member hint continues "and this console cannot see whether they
// have", the invitation hint "if they want one".
const LICENCE_FLOOR_BUY = "buy their own licence from the App Store";

test("nothing on this console reads as a card checkout, because it is not one", () => {
  // THIS GUARD USED TO SAY SOMETHING ELSE, and the change is the change. It read
  // "nothing offers to buy, pay for or purchase anything", because the commit control
  // recorded a REQUEST over a function that minted nothing, and a word implying
  // otherwise would have been the console lying about what the press does.
  //
  // The control now places an ORDER: the seats go live, and an invoice follows on
  // terms. So the rule is no longer "never imply a purchase" -- it is "never imply the
  // WRONG KIND of purchase". Buy, Purchase and Checkout all describe a card at a till:
  // money first, goods after, and a receipt in between. What actually happens here is
  // the opposite and is what schools recognise -- seats first, invoice after, payable
  // in thirty days through a finance office. A button reading Checkout would send an
  // administrator looking for a card field that does not exist, and would misdescribe
  // the one thing about this page that is commercially unusual.
  //
  // A46 -- ONE EXEMPTION, AND IT IS A DIFFERENT TRANSACTION RATHER THAN A SOFTENING OF
  // THIS RULE. Everything above is about what the ORGANISATION does HERE: this console
  // never charges a school, and the ban on till words is how that stays true. The
  // licence floor's hint describes what a MEMBER does SOMEWHERE ELSE -- on the App
  // Store, with their own Apple account, on Apple's terms, in a transaction this
  // console has no part in, cannot see, and never touches. That case is not the one the
  // rule was written for, and the founder's instruction was that the hint say plainly
  // that they will have to buy their own licence from the App Store.
  //
  // SO THE WORD IS NARROWED TO THAT SENTENCE, NOT ALLOWED GENERALLY. The sanctioned
  // clause is removed and then the ORIGINAL ban runs over everything left, unchanged
  // and unweakened -- a "Buy seats" button, a "buy more storage" link, a checkout of
  // any kind still fails exactly as before. Only the exact clause below is invisible to
  // it, and the count is pinned so a second copy cannot be smuggled in under it.
  //
  // purchase / checkout / pay now ARE NOT NARROWED AT ALL. They describe a till, and
  // nothing on this console -- including the App Store sentence -- is a till.
  assert.equal(
    (views.match(new RegExp(LICENCE_FLOOR_BUY, "g")) ?? []).length,
    2,
    "the sanctioned App Store clause is not the two licence-floor hints it is meant to be",
  );
  assert.ok(!html.includes(LICENCE_FLOOR_BUY), "the exemption leaked out of views.js into the page");

  for (const [name, source] of [
    ["index.html", html],
    ["views.js", views.split(LICENCE_FLOOR_BUY).join("")],
  ]) {
    for (const word of [/\bbuy\b/i, /\bpurchase/i, /\bcheckout\b/i, /\bpay now\b/i]) {
      assert.ok(!word.test(source), `${name} uses ${word} on a surface that is invoiced, not charged`);
    }
  }
});

test("and the sanctioned clause is the licence floor's, not a string parked in the file", () => {
  // The guard above exempts a literal, so the literal has to be provably the thing it
  // was exempted FOR. Both floors are rendered and the clause is read off the control
  // itself -- if somebody moved it into an unrelated sentence, or a "Buy seats" button
  // borrowed the wording to get past the ban, this fails while the ban stays green.
  for (const row of [MEMBER, INVITATION]) {
    const floor = licenceControl(row, DASH);
    const own = floor.slice(floor.indexOf('data-product="own"'));
    assert.ok(
      own.slice(0, own.indexOf("</button>")).includes(LICENCE_FLOOR_BUY),
      "the App Store clause is not on the licence floor it was exempted for",
    );
  }
});

test("the commit control is labelled as an order, and the terms are beside it", () => {
  // "Request these changes" is gone with the framing it described. The words the
  // button may now use are only true because place_organisation_seat_order
  // provisions -- the copy change and the provisioning change shipped together,
  // because either alone would be a lie.
  assert.ok(views.includes("Update licences"));
  assert.ok(!views.includes("Request these changes"), "the rejected framing is still on the page");
  assert.ok(views.includes("Seats go live at once."));
  assert.ok(views.includes("We invoice afterwards, payable in 30 days."));
  assert.ok(
    !views.includes("Nothing is charged until we settle with you"),
    "the page still says nothing is charged, over a control that now provisions",
  );
});

test("THE MONEY IS RENDERED AND NEVER COMPUTED", () => {
  // Every rand on the Licences page arrives from get_organisation_billing,
  // quote_organisation_seat_order or list_organisation_flow_topups, already rounded by
  // a server that rounds in a CHAIN. A renderer that multiplied a seat count by a unit
  // price would get each line individually right and the total out by a cent at some
  // discounts -- and the page would then quote one figure while the order recorded
  // another, on the one screen in the product built for somebody spending money.
  //
  // The guard is deliberately about the SHAPE rather than about any one expression:
  // no price literal may appear in this file at all, in any form.
  for (const literal of [/\b99\.00\b/, /\b49\.00\b/, /\b0\.50\b/, /\bvat_rate\b/i]) {
    assert.ok(!literal.test(views), `views.js carries a price literal (${literal})`);
  }
  // And nothing multiplies a seat count by anything. The one arithmetic operator this
  // file is allowed near money is the percentage width of the Flow bar, which is a
  // drawing rather than a figure.
  assert.ok(
    !/_unit_ex_vat\s*\*/.test(views),
    "views.js multiplies a unit price, which is the server's job",
  );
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

test("the Seats accordion and cohort-link sections are gone from the page", () => {
  assert.ok(!html.includes(`id="seats-region"`));
  assert.ok(!html.includes(`id="seats-notice"`));
  assert.ok(!html.includes(`id="people-region"`));
  assert.ok(!html.includes(`id="flow-region"`));
  assert.ok(!html.includes(`id="cohort-links"`));
  assert.ok(!html.includes(`id="dashboard-region"`), "A23: dashboard-region was renamed into rooms");
  assert.ok(html.includes(`id="overview-region"`));
  assert.ok(html.includes(`id="licenses-region"`));
  assert.ok(html.includes(`id="members-region"`));
  assert.ok(html.includes(`id="audit-region"`));
});

test("A25: Invite opens a modal; Invite sends; no role picker", () => {
  assert.match(html, /id="open-invite-modal"[^>]*>Invite</);
  assert.match(html, /id="invite-button"[^>]*>Invite</);
  assert.ok(!html.includes(`id="invite-role"`), "invite path must not offer a role");
  assert.ok(!/>\s*Send invitations\s*</.test(html), "the button promises to send again");
  assert.match(html, /Invited as Member/);
  assert.match(html, /We email each address a link/);
});

test("the quiet invite modal keeps one short hint on the control", () => {
  assert.ok(
    !/mail client's To: field[^<]*will\s+work/i.test(html),
    "the page promises a To:-field paste works again",
  );
  assert.match(html, /addresses only/i);
  assert.match(html, /field-hint/);
  assert.ok(!/strip the names off first/.test(html), "room essay leaked back into the modal");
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

// ===========================================================================
// A48 — A FAILED INVITATION IS VISIBLE.
//
// The missing half of a test that passed. A-T34 proved the reserved-domain guard refuses
// an undeliverable address before a request is shaped, terminally and with no retries.
// Nothing downstream of the send looked: list_organisation_member_rows had no branch on
// email_state, so a failed invitation fell through to 'awaiting_email_verification' and
// rendered identically to a healthy one. An administrator who mistyped an address saw
// "Invited" forever, and the reason sat unread in email_last_error.
// ===========================================================================

const BOUNCED_INVITATION = {
  ...INVITATION,
  delivery_status: "not_delivered",
  delivery_detail: "The recipient's mailbox is full.",
};

test("A BOUNCED INVITATION SAYS SO IN THE STATUS COLUMN, where a healthy one just says Invited", () => {
  // The founder rule of 2026-08-14: a hint may hold an explanation and may never hold the
  // only notice that something is wrong. Without a word here a broken row is one small
  // mark among eleven and an administrator scanning for a person never sees it.
  const healthy = renderMemberRows([INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(healthy, /<td class="status">Invited</);

  const bounced = renderMemberRows([BOUNCED_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.match(bounced, /<td class="status">Invited - not delivered</);
});

test("the reason travels with the word, so the row says what to fix", () => {
  const html = renderMemberRows([BOUNCED_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(html.includes("The recipient&#39;s mailbox is full."));
});

test("A BOUNCE WARNS AND DOES NOT BLOCK A RE-SEND (Carl, A48)", () => {
  // Most bounces are transient -- a full mailbox, a mail server misconfigured for a week --
  // and blocking a re-send would strand a real parent behind a machine's judgement. The
  // never-deliverable case is already refused at the builder. This holds structurally
  // rather than by a flag: memberActions gates Re-send on isLiveInvitationStatus alone,
  // and a bounce moves neither member_status nor email_state.
  const html = renderMemberRows([BOUNCED_INVITATION], null, { canAdmin: true, dash: DASH });
  assert.ok(html.includes('data-act="resend-invitation"'), "Re-send disappeared from a bounced row");
  assert.ok(html.includes('data-act="cancel-invitation"'));
  // And the hint says so in words, because a control being present is not the same as an
  // administrator knowing they are allowed to use it.
  assert.match(deliveryFailureReason(BOUNCED_INVITATION), /Re-sending is still open/);
});

test("a send that never got out reads the same word as a bounce, with its own reason", () => {
  // Two different facts -- 'failed' means the send never left, a bounce means it left and
  // was rejected -- and one thing for the administrator to do about either. The server
  // collapses them into one word and keeps the distinction in the reason.
  const refused = {
    ...INVITATION,
    delivery_status: "not_delivered",
    delivery_detail:
      "refusing to send to parent@example.test - .test is a reserved name (RFC 2606 / RFC 6761)",
  };
  const html = renderMemberRows([refused], null, { canAdmin: true, dash: DASH });
  assert.match(html, /<td class="status">Invited - not delivered</);
  assert.ok(html.includes("reserved name"));
});

test("a bounce with no recorded reason says so rather than inventing one", () => {
  const bare = { ...INVITATION, delivery_status: "not_delivered", delivery_detail: null };
  assert.match(deliveryFailureReason(bare), /no reason was recorded/);
});

test("the healthy delivery states raise no word at all", () => {
  // 'accepted' and 'delivered' are two facts on the server and one word here: only the
  // second is evidence anything reached a mail server, which A58's fail-closed billing
  // rule needs, and that distinction is worth nothing to somebody scanning a roster.
  for (const status of ["not_sent", "in_flight", "accepted", "delivered"]) {
    assert.equal(deliveryFault({ ...INVITATION, delivery_status: status }), null, status);
  }
});

test("A MEMBER ROW NEVER GETS A DELIVERY WORD, however the columns read", () => {
  // An invitation email is something that happens to an INVITATION. This person is already
  // here, and whatever became of the mail that brought them stopped mattering when they
  // arrived. The gate is row_kind, checked before either column is read.
  assert.equal(deliveryFault(MEMBER), null);
  assert.equal(deliveryFault({ ...MEMBER, delivery_status: "not_delivered" }), null);
  const html = renderMemberRows([MEMBER], null, { canAdmin: true, dash: DASH });
  assert.ok(!html.includes("not delivered"));
});

test("AN UNREADABLE DELIVERY STATE IS A FAULT, not a row that looks healthy", () => {
  // The same rule memberStatusLabel and flowFault already follow. The one row whose
  // standing we cannot determine must not be the one row that looks fine.
  for (const status of [null, "", "something-new-server-side"]) {
    const fault = deliveryFault({ ...INVITATION, delivery_status: status });
    assert.equal(fault.word, "delivery unknown", String(status));
  }
});

test("a server too old to return the column names that as the fault, rather than leaving a guess", () => {
  // `undefined` reaches deliveryFault when the console has shipped ahead of the Members
  // read. Every invitation row lights up at once, which is loud and correct -- but the
  // sentence has to say WHY, or four hundred rows read as four hundred broken invitations.
  const { delivery_status, ...oldServerRow } = INVITATION;
  const fault = deliveryFault(oldServerRow);
  assert.equal(fault.word, "delivery unknown");
  assert.match(fault.why, /older version of the Members read/);
});

test("the delivery fault joins the other fault words rather than replacing them", () => {
  // Status and Comment tell the same story in the same sequence, so the order is the order
  // the notes are created in: "seat stuck" is about a seat nobody can recover and reads
  // first; this one is about a message nobody got.
  const words = memberFaults(BOUNCED_INVITATION, [BOUNCED_INVITATION], {
    canAdmin: true,
    dash: null,
  }).map((f) => f.word);
  assert.deepEqual(words, ["not delivered", "seats unknown"]);
});

test("A BOUNCE HAS A PLAIN-ENGLISH AUDIT LABEL, because it writes an audit row", () => {
  // Carl overruled the recommendation that a bounce is infrastructure reporting rather
  // than somebody doing something: an audit log records facts people later RELY on, and a
  // failed delivery of a document that creates an obligation is exactly that. A new action
  // code with no entry here would print "organisation.invitation_email_bounced" off a
  // school's own audit page, which is the room failing at the one thing it does.
  assert.equal(
    auditActionLabel("organisation.invitation_email_bounced"),
    "An invitation email bounced",
  );
  assert.notEqual(
    auditActionLabel("organisation.invitation_email_bounced"),
    "organisation.invitation_email_bounced",
  );
});
