import { test } from "node:test";
import assert from "node:assert/strict";
import {
  escapeHtml,
  organisationSurface,
  renderOrganisationList,
  renderSeatRows,
  renderMemberRows,
  renderInvitationRows,
  renderAssigneeOptions,
  renderMintedToken,
  renderConfirm,
  renderFlowGauge,
  renderNotice,
  accountLabel,
  recordedAddress,
  contactNote,
  invitationState,
  seatLabel,
  roleLabel,
} from "../../web/console/views.js";

// Markup that escapes an attribute if anything is interpolated raw.
const HOSTILE = `x" onclick="alert(1)`;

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

test("an unassigned seat reads as spare rather than showing an empty cell", () => {
  const html = renderSeatRows([
    { licence_id: "l1", product: "photographer", assignee_id: null },
    { licence_id: "l2", product: "streaming", assignee_id: "acc-9" },
  ]);
  assert.ok(html.includes("Spare"));
  assert.ok(html.includes("acc-9"));
  assert.ok(html.includes("Photographer"));
  assert.ok(html.includes("Streaming"));
});

test("the signed-in person's own seat reads as You, not as a raw id", () => {
  const html = renderSeatRows(
    [
      { licence_id: "l1", product: "photographer", assignee_id: "acc-me" },
      { licence_id: "l2", product: "photographer", assignee_id: "acc-other" },
      { licence_id: "l3", product: "streaming", assignee_id: null },
    ],
    "acc-me",
  );
  assert.ok(html.includes("You"), "the caller's own row must read You");
  assert.ok(!html.includes("acc-me"), "the caller's own id must not be rendered");
  assert.ok(html.includes("acc-other"), "somebody else's id is still shown, unchanged");
  assert.ok(html.includes("Spare"));
});

test("with no viewer id nothing is mistakenly labelled You", () => {
  const html = renderSeatRows([{ licence_id: "l1", product: "photographer", assignee_id: "acc-me" }]);
  assert.ok(!html.includes(">You<"), "a missing viewer id must not match an assignee");
  assert.ok(html.includes("acc-me"));
});

test("a null assignee never matches a null viewer id", () => {
  // The trap: if both are null, a loose equality check labels an EMPTY seat "You".
  const html = renderSeatRows([{ licence_id: "l1", product: "streaming", assignee_id: null }], null);
  assert.ok(html.includes("Spare"), "an unassigned seat must stay Spare");
  assert.ok(!html.includes(">You<"));
});

test("an unknown product label passes through rather than rendering blank", () => {
  const html = renderSeatRows([{ licence_id: "l1", product: "future_product", assignee_id: null }]);
  assert.ok(html.includes("future_product"));
});

test("the Flow gauge leads with what remains", () => {
  const html = renderFlowGauge({
    allowance_gb: 200,
    consumed_gb: 47.3,
    remaining_gb: 152.7,
    state: "ok",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(html.includes("152.7"));
  assert.ok(html.includes("200"));
  assert.ok(html.indexOf("152.7") < html.indexOf("47.3"), "remaining must lead");
});

test("the gauge bar is clamped between 0 and 100 percent", () => {
  const over = renderFlowGauge({
    allowance_gb: 100,
    consumed_gb: 250,
    remaining_gb: 0,
    state: "paused",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(over.includes("width: 100%"), "bar overflowed its track");
});

test("a zero allowance does not divide by zero -- it is a real state before any seat is handed out", () => {
  const zero = renderFlowGauge({
    allowance_gb: 0,
    consumed_gb: 0,
    remaining_gb: 0,
    state: "ok",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(zero.includes("width: 0%"), "a zero allowance must not put NaN in a style attribute");
  assert.ok(!zero.includes("NaN"));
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
// list_my_organisations alone, and the third one is the bug this replaces.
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
  // returns empty and every admin write raises. Showing them the admin screen
  // produces a page of empty tables that blames the reader.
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
// Seat controls
// ---------------------------------------------------------------------------

test("a plain member sees the same seat table with no controls at all", () => {
  const html = renderSeatRows([{ licence_id: "l1", product: "photographer", assignee_id: null }], null);
  assert.ok(!html.includes("data-act="), "a control reached a non-admin");
  assert.ok(!html.includes("<select"));
});

test("a spare PHOTOGRAPHER seat offers assign, and a spare STREAMING seat offers sponsor", () => {
  const html = renderSeatRows(
    [
      { licence_id: "l1", product: "photographer", assignee_id: null },
      { licence_id: "l2", product: "streaming", assignee_id: null },
    ],
    null,
    { canAdmin: true, assigneeOptions: `<option value="a1">a1</option>` },
  );
  assert.ok(html.includes(`data-act="assign" data-licence="l1"`));
  assert.ok(html.includes(`data-act="sponsor" data-licence="l2"`));
});

test("assign_licence is never offered for a streaming seat, because the function refuses one", () => {
  const html = renderSeatRows(
    [{ licence_id: "l2", product: "streaming", assignee_id: null }],
    null,
    { canAdmin: true, assigneeOptions: `<option value="a1">a1</option>` },
  );
  assert.ok(!html.includes(`data-act="assign"`));
});

test("a held STREAMING seat offers the audited withdrawal, not the unaudited revoke", () => {
  // withdraw_stream_sponsorship writes an audit row; revoke_licence does the same
  // lapse through the same helper and writes nothing. Offering both would be two
  // controls for one outcome, one of which loses the trail.
  const html = renderSeatRows(
    [{ licence_id: "l2", product: "streaming", assignee_id: "acc-7" }],
    null,
    { canAdmin: true, assigneeOptions: `<option value="a1">a1</option>` },
  );
  assert.ok(html.includes(`data-act="withdraw"`));
  assert.ok(!html.includes(`data-act="revoke"`));
});

test("a held PHOTOGRAPHER seat can be taken back or moved straight onto somebody else", () => {
  const html = renderSeatRows(
    [{ licence_id: "l1", product: "photographer", assignee_id: "acc-7" }],
    null,
    { canAdmin: true, assigneeOptions: `<option value="a1">a1</option>` },
  );
  assert.ok(html.includes(`data-act="revoke"`));
  assert.ok(html.includes(`data-act="assign"`));
});

test("a spare seat with nobody to give it to says so rather than showing an empty menu", () => {
  const html = renderSeatRows(
    [{ licence_id: "l1", product: "photographer", assignee_id: null }],
    null,
    { canAdmin: true, assigneeOptions: "" },
  );
  assert.ok(!html.includes("<select"));
  assert.ok(html.includes("No active member"));
});

test("a hostile licence id cannot break out of a control's attribute", () => {
  const html = renderSeatRows(
    [{ licence_id: HOSTILE, product: "photographer", assignee_id: null }],
    null,
    { canAdmin: true, assigneeOptions: `<option value="a1">a1</option>` },
  );
  assert.ok(!html.includes(`onclick="alert(1)"`), "attribute injection succeeded");
  assert.ok(html.includes("&quot;"));
});

test("only ACTIVE members are offered a seat, because the functions refuse anybody else", () => {
  const html = renderAssigneeOptions(
    [
      { account_id: "a1", state: "active" },
      { account_id: "a2", state: "removed" },
    ],
    null,
  );
  assert.ok(html.includes("a1"));
  assert.ok(!html.includes("a2"), "a removed member was offered a seat that would be refused");
});

test("the signed-in admin appears in the assignee menu as You, with their real id as the value", () => {
  const html = renderAssigneeOptions([{ account_id: "acc-me", state: "active" }], "acc-me");
  assert.ok(html.includes(`value="acc-me"`), "the value must stay the id the RPC needs");
  assert.ok(html.includes(">You<"));
});

test("a hostile account id cannot break out of an option value", () => {
  const html = renderAssigneeOptions([{ account_id: HOSTILE, state: "active" }], null);
  assert.ok(!html.includes(`onclick="alert(1)"`));
});

test("seat labels are one-based, because nobody calls the first seat Seat 0", () => {
  assert.equal(seatLabel(0), "Seat 1");
  assert.equal(seatLabel(4), "Seat 5");
});

// ---------------------------------------------------------------------------
// People
// ---------------------------------------------------------------------------

test("the signed-in admin's own row reads You, and everybody else reads as an id", () => {
  const html = renderMemberRows(
    [
      { account_id: "acc-me", role: "admin", state: "active", joined_at: "2026-07-01T00:00:00Z" },
      { account_id: "acc-other", role: "member", state: "active", joined_at: "2026-07-02T00:00:00Z" },
    ],
    "acc-me",
    { canAdmin: true },
  );
  assert.ok(html.includes(">You<"));
  assert.ok(!html.includes("acc-me<"), "the caller's own id was rendered");
  assert.ok(html.includes("acc-other"));
});

test("a REMOVED member is shown, not hidden, because reinstatement is only reachable from here", () => {
  const html = renderMemberRows(
    [
      {
        account_id: "acc-gone",
        role: "member",
        state: "removed",
        joined_at: "2026-07-01T00:00:00Z",
        removed_at: "2026-07-20T00:00:00Z",
      },
    ],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes("Removed 2026-07-20"));
  assert.ok(html.includes(`data-act="reinstate"`));
  assert.ok(!html.includes(`data-act="remove"`), "a removed member cannot be removed again");
});

test("nothing destructive is offered on your own row", () => {
  // A sole admin is protected by the database, but one admin of two can demote or
  // remove themselves out of the console entirely with a single press, and there
  // is no self-service way back.
  const html = renderMemberRows(
    [{ account_id: "acc-me", role: "admin", state: "active", joined_at: "2026-07-01T00:00:00Z" }],
    "acc-me",
    { canAdmin: true },
  );
  assert.ok(!html.includes(`data-act="remove"`));
  assert.ok(!html.includes(`data-act="role"`));
});

test("the role control offers the OPPOSITE role, so pressing it always changes something", () => {
  const html = renderMemberRows(
    [
      { account_id: "a1", role: "member", state: "active", joined_at: "2026-07-01T00:00:00Z" },
      { account_id: "a2", role: "admin", state: "active", joined_at: "2026-07-01T00:00:00Z" },
    ],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes(`data-account="a1" data-role="admin"`));
  assert.ok(html.includes(`data-account="a2" data-role="member"`));
});

test("a plain member sees the people table with no controls", () => {
  const html = renderMemberRows(
    [{ account_id: "a1", role: "member", state: "active", joined_at: "2026-07-01T00:00:00Z" }],
    null,
  );
  assert.ok(!html.includes("data-act="));
});

test("a hostile account id cannot break out of the People table", () => {
  const html = renderMemberRows(
    [{ account_id: HOSTILE, role: "member", state: "active", joined_at: "2026-07-01T00:00:00Z" }],
    null,
    { canAdmin: true },
  );
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

// ---------------------------------------------------------------------------
// People: the address on record (ADR-0057)
// ---------------------------------------------------------------------------

const ON_RECORD = {
  account_id: "acc-1",
  role: "member",
  state: "active",
  joined_at: "2026-07-01T00:00:00Z",
  contact_email: "parent@greenfield.test",
  contact_email_provenance: "snapshot",
  contact_email_recorded_at: "2026-08-08T09:00:00Z",
  contact_email_status: "on_record",
};

test("a member with an address on record reads as the address, says where it came from, and still carries the id", () => {
  const html = renderMemberRows([ON_RECORD], null, { canAdmin: true });
  assert.ok(html.includes("parent@greenfield.test"), "the address is the primary label");
  assert.ok(html.includes("Recorded from the account 2026-08-08"), "the provenance is stated in words");
  // The id has to stay reachable: the seat table and the audit trail speak in ids,
  // and the shipped copy tells an admin to cross the two.
  assert.ok(html.includes(`title="acc-1"`), "the account id was dropped from the row entirely");
});

test("a member with NO address falls back to the id and says why, rather than rendering a blank cell", () => {
  // escapeHtml(null) is "", so a naive interpolation would leave a silently empty
  // PII cell -- which reads as a rendering fault rather than as the truth.
  const html = renderMemberRows(
    [{ account_id: "acc-2", role: "member", state: "active", joined_at: "2026-07-01", contact_email_status: "none_recorded" }],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes("acc-2"));
  assert.ok(html.includes("No address on record"));
});

test("a closed account says its account is closed, and does not read as an oversight", () => {
  const html = renderMemberRows(
    [{ account_id: "acc-4", role: "member", state: "active", joined_at: "2026-07-01", contact_email_status: "account_closed" }],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes("This account has been closed"));
  assert.ok(!html.includes("No address on record"), "a closed account must not read as an address nobody bothered to record");
});

// ADR-0057 section 6. Erasing on removal made this row indistinguishable from a
// member whose address was never held -- a raw UUID beside "No address on record",
// on the one row an admin most needs to read correctly. Removal now leaves the
// record alone, and the Standing column is what says they are gone.
test("a REMOVED member still reads as their address, and the row says they are removed", () => {
  const html = renderMemberRows(
    [{ ...ON_RECORD, state: "removed", removed_at: "2026-08-09T00:00:00Z" }],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes("parent@greenfield.test"), "removal blanked the address an admin needs to identify who left");
  assert.ok(html.includes("Removed 2026-08-09"), "the row does not say the member was removed");
  assert.ok(
    !html.includes("No address on record"),
    "a removed member reads exactly like one whose address was never held -- the console is lying about which case it shows",
  );
});

// Nothing writes 'confirmed' yet -- invite-by-email is owed. The branch ships so
// the words are already right the day it does, and this test is what keeps the two
// provenances from collapsing into one string in the meantime.
test("an address CONFIRMED by invitation is not described as one we merely read off the account", () => {
  const html = renderMemberRows(
    [{ ...ON_RECORD, contact_email_provenance: "confirmed" }],
    null,
    { canAdmin: true },
  );
  assert.ok(html.includes("Confirmed by invitation"));
  assert.ok(!html.includes("Recorded from the account"), "the two provenances rendered identically");
});

test("an unrecognised status renders verbatim rather than blank, so a server-side addition looks odd not invisible", () => {
  assert.equal(contactNote({ contact_email_status: "some_future_state" }), "some_future_state");
});

test("your own row still reads You, and carries your recorded address so drift is visible", () => {
  // The session bar shows the LIVE address; this shows the SNAPSHOT. When they
  // disagree, this row is the only place anybody can discover it.
  const html = renderMemberRows([{ ...ON_RECORD, account_id: "acc-me" }], "acc-me", { canAdmin: true });
  assert.ok(html.includes(">You<"), "your own row must still read You");
  assert.ok(html.includes("parent@greenfield.test"), "your own recorded address is not shown anywhere");
  assert.ok(!html.includes("acc-me<"), "the caller's own id was rendered as the label");
});

test("a seat holder is named from the roster, and falls back to the id when the roster could not be read", () => {
  const seats = [{ licence_id: "l1", product: "photographer", assignee_id: "acc-1" }];
  const named = renderSeatRows(seats, null, { members: [ON_RECORD] });
  assert.ok(named.includes("parent@greenfield.test"), "the seat table still prints a UUID where People prints an address");
  assert.ok(named.includes(`title="acc-1"`), "the id must stay reachable on the seat row too");

  const degraded = renderSeatRows(seats, null, { members: null });
  assert.ok(degraded.includes("acc-1"), "a failed roster read must degrade to the id, not blank the holder");
});

test("the assignee menu names people by their address, not by their account id", () => {
  const html = renderAssigneeOptions([ON_RECORD], null);
  assert.ok(html.includes("parent@greenfield.test"));
});

test("accountLabel prefers you, then the address, then the id -- and never labels an empty seat You", () => {
  assert.equal(accountLabel("acc-1", "acc-1", []), "You");
  assert.equal(accountLabel("acc-1", null, [ON_RECORD]), "parent@greenfield.test");
  assert.equal(accountLabel("acc-1", null, []), "acc-1");
  assert.equal(accountLabel(null, null, []), null);
  assert.equal(recordedAddress(null, [ON_RECORD]), null);
});

test("a hostile contact_email cannot break out of the People table, in the cell OR in the title", () => {
  // With invite-by-email an admin types this value, so it really is data the
  // reader does not control -- and an unescaped quote in title="" is an attribute
  // break, not a text break.
  const html = renderMemberRows(
    [{ ...ON_RECORD, account_id: HOSTILE, contact_email: HOSTILE }],
    null,
    { canAdmin: true },
  );
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

test("a role arriving as markup is escaped, not rendered", () => {
  const html = renderMemberRows(
    [{ account_id: "a1", role: "<b>admin</b>", state: "active", joined_at: "2026-07-01" }],
    null,
    { canAdmin: true },
  );
  assert.ok(!html.includes("<b>admin</b>"));
  assert.ok(html.includes("&lt;b&gt;"));
});

// ---------------------------------------------------------------------------
// Invitations
// ---------------------------------------------------------------------------

const NOW = Date.parse("2026-07-30T12:00:00Z");
const LIVE = {
  invitation_id: "11111111-1111-1111-1111-111111111111",
  offered_role: "member",
  expiry: "2026-08-30T00:00:00Z",
  max_uses: 1,
  used_count: 0,
  revoked_at: null,
};

test("a live invitation can be revoked and shows its code", () => {
  const html = renderInvitationRows([LIVE], NOW);
  assert.ok(html.includes(LIVE.invitation_id));
  assert.ok(html.includes(`data-act="revoke-invitation"`));
  assert.ok(html.includes("Live"));
});

test("an already-revoked invitation offers no revoke control", () => {
  const html = renderInvitationRows([{ ...LIVE, revoked_at: "2026-07-01T00:00:00Z" }], NOW);
  assert.ok(html.includes("Revoked"));
  assert.ok(!html.includes(`data-act="revoke-invitation"`));
});

test("an unlimited invitation says unlimited rather than showing a blank", () => {
  const html = renderInvitationRows([{ ...LIVE, max_uses: null, used_count: 12 }], NOW);
  assert.ok(html.includes("12 of unlimited"));
});

test("invitation standing puts revoked ahead of expired, because somebody chose that", () => {
  assert.equal(invitationState({ ...LIVE, revoked_at: "x", expiry: "2020-01-01" }, NOW), "Revoked");
  assert.equal(invitationState({ ...LIVE, expiry: "2020-01-01T00:00:00Z" }, NOW), "Expired");
  assert.equal(invitationState({ ...LIVE, used_count: 1, max_uses: 1 }, NOW), "Used up");
  assert.equal(invitationState(LIVE, NOW), "Live");
});

test("an unlimited invitation is never 'used up', however many times it has been used", () => {
  assert.equal(invitationState({ ...LIVE, max_uses: null, used_count: 400 }, NOW), "Live");
});

test("a hostile invitation token cannot break out of the revoke control's attribute", () => {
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
// What "admin" is called on screen.
//
// The database value stays `admin`. The label does not, because "Admin" in a
// school reads as broad authority over the institution -- and this role grants
// none. An Organisation admin can spend the Organisation's seats and money and
// nothing else: no organisation function touches a Click, a person, an opt-in or
// a photo. "Seat Admin" says what it is.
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

// The regex below is />\s*admin\s*</i, so an address whose local part is "admin"
// -- >admin@school.org< -- does NOT trip it, because the '@' sits between "admin"
// and the '<'. That is LUCK, not design. It is safe only because nothing derives a
// display name from an address's local part, and nothing may start: the day a
// screen renders "admin" out of admin@school.org, this test goes quiet about a
// role label it was written to police.
test("no screen renders the bare word Admin for the role", () => {
  const picker = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield", role: "admin", member_count: 2 },
  ]);
  const members = renderMemberRows(
    [{ account_id: "acc-1", role: "admin", state: "active", joined_at: "2026-07-01" }],
    null,
    {},
  );
  for (const [name, html] of [["picker", picker], ["members", members]]) {
    assert.ok(html.includes("Seat Admin"), `${name} must say Seat Admin`);
    assert.ok(
      !/>\s*admin\s*</i.test(html.replace(/Seat Admin/g, "")),
      `${name} still renders a bare "admin" somewhere`,
    );
  }
});
