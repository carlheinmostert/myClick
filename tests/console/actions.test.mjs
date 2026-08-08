import { test } from "node:test";
import assert from "node:assert/strict";
import { makeActions, REGION } from "../../web/console/actions.js";

const WRITES = [
  "createOrganisationInvitation",
  "revokeOrganisationInvitation",
  "acceptOrganisationInvitation",
  "assignLicence",
  "revokeLicence",
  "sponsorStreamSeat",
  "withdrawStreamSponsorship",
  "removeOrganisationMember",
  "reinstateOrganisationMember",
  "setOrganisationRole",
  "forgetMyEmail",
  "recordMyEmail",
];

// answer may be a boolean or a function, so a test can inspect the world at the
// exact moment the confirmation is asked -- which is how the "must not call the
// RPC until confirmed" test proves ordering rather than merely counting.
function harness({ answer = true, fail = null, returns = {}, fresh = {}, reloadThrows = false } = {}) {
  const calls = [];
  const confirms = [];
  const reloads = [];
  const api = {};
  for (const name of WRITES) {
    api[name] = async (...args) => {
      calls.push({ name, args });
      if (fail && fail.name === name) throw fail.error;
      return returns[name];
    };
  }
  const confirm = async (spec) => {
    confirms.push(spec);
    return typeof answer === "function" ? answer(spec, { calls }) : answer;
  };
  const reload = async (regions) => {
    reloads.push(regions);
    if (reloadThrows) throw new Error("the re-read itself failed");
    return fresh;
  };
  return { actions: makeActions({ api, confirm, reload }), calls, confirms, reloads };
}

const ORG = { organisationId: "org-1", organisationName: "Greenfield Preparatory" };
const pgError = (message, code) => {
  const e = new Error(message);
  if (code) e.code = code;
  return e;
};

// ---------------------------------------------------------------------------
// The confirm gate
// ---------------------------------------------------------------------------

test("a confirmed write does NOT reach the database until the confirmation comes back", async () => {
  let callsAtConfirmTime = null;
  const h = harness({
    answer: (_spec, world) => {
      callsAtConfirmTime = world.calls.length;
      return true;
    },
  });
  await h.actions.removeMember({ ...ORG, accountId: "acc-2", memberLabel: "acc-2", seatsHeld: 0 });
  assert.equal(callsAtConfirmTime, 0, "the RPC was issued before the administrator agreed");
  assert.equal(h.calls.length, 1);
});

test("cancelling a confirmation issues no RPC and re-reads nothing, because nothing happened", async () => {
  const h = harness({ answer: false });
  const result = await h.actions.removeMember({
    ...ORG,
    accountId: "acc-2",
    memberLabel: "acc-2",
    seatsHeld: 2,
  });
  assert.deepEqual(result, { ok: false, cancelled: true });
  assert.deepEqual(h.calls, []);
  assert.deepEqual(h.reloads, []);
});

test("a cancellation is not a failure, so nothing is reported to the administrator", async () => {
  const h = harness({ answer: false });
  const result = await h.actions.sponsorSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 1",
    accountId: "acc-2",
    assigneeLabel: "acc-2",
    organisationName: "Greenfield",
  });
  assert.equal(result.failure, undefined);
  assert.equal(result.cancelled, true);
});

// ---------------------------------------------------------------------------
// Which writes stop, and which do not
// ---------------------------------------------------------------------------

test("a SINGLE-USE invitation mints without a confirmation", async () => {
  const h = harness({ returns: { createOrganisationInvitation: "tok-1" } });
  await h.actions.mintInvitation({ ...ORG, role: "member", expiry: "2026-08-06", maxUses: 1 });
  assert.deepEqual(h.confirms, []);
  assert.equal(h.calls[0].name, "createOrganisationInvitation");
});

test("a REUSABLE invitation stops first and says it is a durable bearer credential", async () => {
  const h = harness({ returns: { createOrganisationInvitation: "tok-1" } });
  await h.actions.mintInvitation({ ...ORG, role: "member", expiry: "2026-08-06", maxUses: null });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /bearer credential/i);
  assert.match(h.confirms[0].body, /Greenfield Preparatory/);
  assert.match(h.confirms[0].body, /does not stop working after the first person/i);
});

test("the reusable confirmation names the role the link hands out", async () => {
  const h = harness({ returns: { createOrganisationInvitation: "tok-1" } });
  await h.actions.mintInvitation({ ...ORG, role: "admin", expiry: "2026-08-06", maxUses: null });
  assert.match(h.confirms[0].body, /as a Seat Admin/);
});

test("revoking an invitation fires without a confirmation", async () => {
  const h = harness();
  await h.actions.revokeInvitation({ invitationToken: "tok-1" });
  assert.deepEqual(h.confirms, []);
  assert.deepEqual(h.calls, [{ name: "revokeOrganisationInvitation", args: ["tok-1"] }]);
});

test("assigning a SPARE seat fires without a confirmation", async () => {
  const h = harness();
  await h.actions.assignSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 1",
    assigneeAccountId: "acc-2",
    assigneeLabel: "acc-2",
    currentHolderLabel: null,
  });
  assert.deepEqual(h.confirms, []);
  assert.equal(h.calls[0].name, "assignLicence");
});

test("assigning onto an already-held seat stops and names the current holder", async () => {
  // This is the one real last-writer-wins hazard: the function does not refuse
  // it, does not warn, and silently re-points the seat.
  const h = harness();
  await h.actions.assignSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 3",
    assigneeAccountId: "acc-2",
    assigneeLabel: "acc-2",
    currentHolderLabel: "acc-7",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /Seat 3 is held by acc-7/);
  assert.match(h.confirms[0].body, /the last change simply wins/);
});

test("taking back a PHOTOGRAPHER seat fires without a confirmation", async () => {
  const h = harness();
  await h.actions.revokeSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 1",
    product: "photographer",
    holderLabel: "acc-7",
  });
  assert.deepEqual(h.confirms, []);
  assert.equal(h.calls[0].name, "revokeLicence");
});

test("taking back a STREAMING seat stops, because it ends somebody's access and emails them", async () => {
  const h = harness();
  await h.actions.revokeSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 2",
    product: "streaming",
    holderLabel: "acc-7",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /emailed/);
  assert.match(h.confirms[0].body, /forward-only/);
});

test("an UNKNOWN product gets the careful path, not the quiet one", async () => {
  // The gate is "not photographer" rather than "is streaming" on purpose: a
  // product added server-side must not inherit the silent control by default.
  const h = harness();
  await h.actions.revokeSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 4",
    product: "some_future_product",
    holderLabel: "acc-7",
  });
  assert.equal(h.confirms.length, 1);
});

test("sponsoring stops and says it spends the Organisation's money onto another account", async () => {
  const h = harness();
  await h.actions.sponsorSeat({
    licenceId: "lic-1",
    seatLabel: "Seat 5",
    accountId: "acc-2",
    assigneeLabel: "acc-2",
    organisationName: "Greenfield Preparatory",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /billed to Greenfield Preparatory/);
  assert.match(h.confirms[0].body, /onto acc-2's own account/);
});

test("withdrawing a sponsorship stops and says they drop back rather than promising a lapse", async () => {
  // The server RESTORES the prior entitlement; it does not unconditionally lapse
  // anybody. A self-paying parent is untouched, and saying otherwise would be a
  // support ticket we manufactured.
  //
  // There is a SECOND way a withdrawal changes nothing, and the copy names it:
  // the free licence every account is issued at signup is a photographer licence
  // and a photographer licence carries streaming (ADR-0042), so a parent whose
  // signup trial is still running keeps receiving after the seat is freed and
  // stops when the trial does. "No streaming at all" is only true once that
  // window has closed, which is why the sentence carries both conditions.
  const h = harness();
  await h.actions.withdrawSponsorship({
    licenceId: "lic-1",
    seatLabel: "Seat 5",
    holderLabel: "acc-7",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /drops back to whatever they had before/);
  assert.match(h.confirms[0].body, /does not pay for themselves/);
});

test("removing a member stops, says it is final, and names how many seats return", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "acc-2", memberLabel: "acc-2", seatsHeld: 3 });
  assert.match(h.confirms[0].title, /Remove acc-2 from Greenfield Preparatory\?/);
  assert.match(h.confirms[0].body, /The 3 seats they hold return to the Organisation\./);
  assert.match(h.confirms[0].body, /cannot rejoin on any invitation/);
  assert.match(h.confirms[0].body, /emailed/);
});

test("the seat sentence is singular for one seat and explicit for none", async () => {
  const one = harness();
  await one.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 1 });
  assert.match(one.confirms[0].body, /The 1 seat they hold returns/);

  const none = harness();
  await none.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 });
  assert.match(none.confirms[0].body, /They hold no seats/);
});

test("an UNKNOWN seat count is never reported as none -- that would be the most reassuring lie available", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: null });
  assert.match(h.confirms[0].body, /could not read the seat list/);
  assert.ok(!/hold no seats/.test(h.confirms[0].body));
});

test("reinstating stops and says they come back as a member and without their seats", async () => {
  const h = harness();
  await h.actions.reinstateMember({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "acc-2",
  });
  assert.match(h.confirms[0].body, /as a member, not an admin/);
  assert.match(h.confirms[0].body, /do NOT get their seats back/);
});

test("granting admin stops and says it hands over full control, including over the granter", async () => {
  const h = harness();
  await h.actions.setRole({ ...ORG, accountId: "acc-2", memberLabel: "acc-2", role: "admin" });
  assert.match(h.confirms[0].title, /Make acc-2 an admin\?/);
  assert.match(h.confirms[0].body, /remove people -- including you/);
});

test("withdrawing admin also stops, and says what is kept as well as what is lost", async () => {
  const h = harness();
  await h.actions.setRole({ ...ORG, accountId: "acc-2", memberLabel: "acc-2", role: "member" });
  assert.match(h.confirms[0].title, /Take admin away from acc-2\?/);
  assert.match(h.confirms[0].body, /keep any seats they hold/);
});

test("joining with a code fires without a confirmation -- typing it in was the decision", async () => {
  const h = harness({ returns: { acceptOrganisationInvitation: "org-9" } });
  const result = await h.actions.joinWithCode({ invitationToken: "tok-1" });
  assert.deepEqual(h.confirms, []);
  assert.equal(result.organisationId, "org-9");
});

// ---------------------------------------------------------------------------
// The re-read policy
// ---------------------------------------------------------------------------

test("EVERY write re-reads list_my_organisations, because the header carries the counts", async () => {
  const cases = [
    (a) => a.mintInvitation({ ...ORG, role: "member", expiry: "x", maxUses: 1 }),
    (a) => a.revokeInvitation({ invitationToken: "t" }),
    (a) => a.assignSeat({ licenceId: "l", seatLabel: "Seat 1", assigneeAccountId: "a", assigneeLabel: "a", currentHolderLabel: null }),
    (a) => a.revokeSeat({ licenceId: "l", seatLabel: "Seat 1", product: "photographer", holderLabel: "a" }),
    (a) => a.sponsorSeat({ licenceId: "l", seatLabel: "Seat 1", accountId: "a", assigneeLabel: "a", organisationName: "G" }),
    (a) => a.withdrawSponsorship({ licenceId: "l", seatLabel: "Seat 1", holderLabel: "a" }),
    (a) => a.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 }),
    (a) => a.reinstateMember({ organisationId: "org-1", accountId: "a", memberLabel: "a" }),
    (a) => a.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" }),
    (a) => a.joinWithCode({ invitationToken: "t" }),
  ];
  for (const run of cases) {
    const h = harness();
    await run(h.actions);
    assert.equal(h.reloads.length, 1, "exactly one re-read per write");
    assert.ok(h.reloads[0].includes(REGION.HEADER), "the header was not re-read");
  }
});

test("a seat write re-reads the seats", async () => {
  const h = harness();
  await h.actions.revokeSeat({ licenceId: "l", seatLabel: "Seat 1", product: "photographer", holderLabel: "a" });
  assert.deepEqual(h.reloads, [[REGION.SEATS, REGION.HEADER]]);
});

test("an invitation write re-reads the invitations and nothing else", async () => {
  const h = harness();
  await h.actions.revokeInvitation({ invitationToken: "t" });
  assert.deepEqual(h.reloads, [[REGION.INVITATIONS, REGION.HEADER]]);
});

test("removing a member re-reads the SEATS as well, because the removal sweeps them", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 2 });
  assert.deepEqual(h.reloads, [[REGION.PEOPLE, REGION.SEATS, REGION.HEADER]]);
});

test("a role change re-reads the people, not the seats -- it moves no seat", async () => {
  const h = harness();
  await h.actions.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" });
  assert.deepEqual(h.reloads, [[REGION.PEOPLE, REGION.HEADER]]);
});

test("a FAILED write re-reads too, because a refused write still leaves the screen stale", async () => {
  const h = harness({ fail: { name: "revokeLicence", error: pgError("nope") } });
  const result = await h.actions.revokeSeat({
    licenceId: "l",
    seatLabel: "Seat 1",
    product: "photographer",
    holderLabel: "a",
  });
  assert.equal(result.ok, false);
  assert.equal(h.reloads.length, 1);
});

test("the fresh rows are handed back, not merely painted", async () => {
  const seats = [{ licence_id: "l", product: "photographer", assignee_id: null }];
  const h = harness({ fresh: { seats } });
  const result = await h.actions.revokeSeat({
    licenceId: "l",
    seatLabel: "Seat 1",
    product: "photographer",
    holderLabel: "a",
  });
  assert.deepEqual(result.fresh.seats, seats);
});

// ---------------------------------------------------------------------------
// Failure reporting
// ---------------------------------------------------------------------------

test("a write whose seat vanished is reported as gone, not as a permission problem", async () => {
  const h = harness({
    fail: {
      name: "assignLicence",
      error: pgError("assign_licence failed: assign_licence: caller does not own licence lic-9"),
    },
    fresh: { seats: [{ licence_id: "lic-other", product: "photographer", assignee_id: null }] },
  });
  const result = await h.actions.assignSeat({
    licenceId: "lic-9",
    seatLabel: "Seat 1",
    assigneeAccountId: "a",
    assigneeLabel: "a",
    currentHolderLabel: null,
  });
  assert.equal(result.ok, false);
  assert.match(result.failure.title, /no longer exists/);
});

test("the same failure with the seat STILL present keeps the server's words", async () => {
  const h = harness({
    fail: {
      name: "assignLicence",
      error: pgError("assign_licence failed: assign_licence: caller does not own licence lic-9"),
    },
    fresh: { seats: [{ licence_id: "lic-9", product: "photographer", assignee_id: null }] },
  });
  const result = await h.actions.assignSeat({
    licenceId: "lic-9",
    seatLabel: "Seat 1",
    assigneeAccountId: "a",
    assigneeLabel: "a",
    currentHolderLabel: null,
  });
  assert.match(result.failure.body, /caller does not own licence lic-9/);
});

test("a re-read that ITSELF fails does not become 'that seat no longer exists'", async () => {
  // Absent data is not evidence of an absent row. This is the trap that turns one
  // failure into a second, confident, wrong statement.
  const h = harness({
    fail: {
      name: "revokeLicence",
      error: pgError("revoke_licence failed: revoke_licence: caller does not own licence lic-9"),
    },
    reloadThrows: true,
  });
  const result = await h.actions.revokeSeat({
    licenceId: "lic-9",
    seatLabel: "Seat 1",
    product: "photographer",
    holderLabel: "a",
  });
  assert.ok(!/no longer exists/.test(result.failure.title));
  assert.match(result.failure.body, /caller does not own licence/);
});

test("a re-read that fails after a SUCCESSFUL write still reports success", async () => {
  const h = harness({ reloadThrows: true });
  const result = await h.actions.revokeInvitation({ invitationToken: "t" });
  assert.equal(result.ok, true);
  assert.equal(result.fresh, null);
});

test("a people write never claims a seat vanished, because it named no seat", async () => {
  const h = harness({
    fail: { name: "setOrganisationRole", error: pgError("caller does not own licence weird") },
    fresh: { seats: [] },
  });
  const result = await h.actions.setRole({
    ...ORG,
    accountId: "a",
    memberLabel: "a",
    role: "admin",
  });
  assert.ok(!/no longer exists/.test(result.failure.title));
});

test("a serialisation failure is passed through as retryable", async () => {
  const h = harness({
    fail: { name: "assignLicence", error: pgError("could not serialize access", "40001") },
  });
  const result = await h.actions.assignSeat({
    licenceId: "l",
    seatLabel: "Seat 1",
    assigneeAccountId: "a",
    assigneeLabel: "a",
    currentHolderLabel: null,
  });
  assert.equal(result.failure.retry, true);
});

// ---------------------------------------------------------------------------
// The minted token
// ---------------------------------------------------------------------------

test("a freshly minted token comes straight off the write's return value", async () => {
  // The list re-read may fail; the token cannot be recovered by refreshing, so it
  // is taken from the write itself as well.
  const h = harness({ returns: { createOrganisationInvitation: "0e5f-token" }, reloadThrows: true });
  const result = await h.actions.mintInvitation({
    ...ORG,
    role: "member",
    expiry: "2026-08-06",
    maxUses: 1,
  });
  assert.equal(result.ok, true);
  assert.equal(result.token, "0e5f-token");
});

test("a failed mint returns no token to render", async () => {
  const h = harness({
    fail: { name: "createOrganisationInvitation", error: pgError("caller is not an admin of org-1") },
  });
  const result = await h.actions.mintInvitation({
    ...ORG,
    role: "member",
    expiry: "2026-08-06",
    maxUses: 1,
  });
  assert.equal(result.ok, false);
  assert.equal(result.token, undefined);
  assert.match(result.failure.body, /not an admin/);
});

// ---------------------------------------------------------------------------
// Copy discipline
// ---------------------------------------------------------------------------

test("no confirmation says 'capturer' or 'school' -- the words are photographer and Organisation", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 2 });
  await h.actions.sponsorSeat({ licenceId: "l", seatLabel: "Seat 1", accountId: "a", assigneeLabel: "a", organisationName: "G" });
  await h.actions.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" });
  await h.actions.reinstateMember({ organisationId: "org-1", accountId: "a", memberLabel: "a" });
  await h.actions.withdrawSponsorship({ licenceId: "l", seatLabel: "Seat 1", holderLabel: "a" });
  for (const spec of h.confirms) {
    const text = `${spec.title} ${spec.body} ${spec.confirmLabel}`;
    assert.ok(!/capturer/i.test(text), `"capturer" appeared in: ${text}`);
    assert.ok(!/\bschool\b/i.test(text), `"school" appeared in: ${text}`);
    assert.ok(!/organization/i.test(text), `American spelling appeared in: ${text}`);
  }
});

test("every confirmation carries a button label that says what will happen", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 });
  await h.actions.reinstateMember({ organisationId: "org-1", accountId: "a", memberLabel: "a" });
  for (const spec of h.confirms) {
    assert.ok(spec.confirmLabel && spec.confirmLabel.length > 0);
    assert.ok(!/^ok$/i.test(spec.confirmLabel), "a bare OK does not name the consequence");
  }
});

// ---------------------------------------------------------------------------
// Your own address (ADR-0057)
// ---------------------------------------------------------------------------

test("forgetting your address stops for a confirmation, and that confirmation promises the undo", async () => {
  const h = harness({ returns: { forgetMyEmail: 1 } });
  const result = await h.actions.myAddress({
    forget: true,
    organisationId: "org-1",
    organisationName: "Greenfield Preparatory",
    repaintPeople: true,
  });
  assert.equal(h.confirms.length, 1);
  assert.ok(/forget your email address/i.test(h.confirms[0].title));
  // The whole privacy argument rests on this undo existing and being reachable
  // ONLY by them. Promising an undo that did not exist would be the worst thing
  // this screen could do.
  assert.ok(/undo this yourself/i.test(h.confirms[0].body));
  assert.equal(h.calls[0].name, "forgetMyEmail");
  assert.equal(result.ok, true);
});

test("a cancelled address change never reaches the database", async () => {
  const h = harness({ answer: false });
  const result = await h.actions.myAddress({
    forget: true,
    organisationId: "org-1",
    organisationName: "G",
    repaintPeople: true,
  });
  assert.equal(result.cancelled, true);
  assert.equal(h.calls.length, 0);
});

test("letting them see it calls the OTHER RPC, and says nobody outside the Organisation sees it", async () => {
  const h = harness({ returns: { recordMyEmail: 1 } });
  await h.actions.myAddress({
    forget: false,
    organisationId: "org-1",
    organisationName: "Greenfield Preparatory",
    repaintPeople: false,
  });
  assert.equal(h.calls[0].name, "recordMyEmail");
  assert.ok(/Nobody outside this Organisation/i.test(h.confirms[0].body));
});

test("a plain member's address write repaints NOTHING, because their People read comes back empty", async () => {
  // reload([REGION.PEOPLE]) as a non-admin would set current.members = null in
  // main.js, and two other call sites read null as "unknown, not none".
  const member = harness({ returns: { forgetMyEmail: 1 } });
  await member.actions.myAddress({
    forget: true,
    organisationId: "org-1",
    organisationName: "G",
    repaintPeople: false,
  });
  assert.deepEqual(member.reloads, [[]]);

  const admin = harness({ returns: { forgetMyEmail: 1 } });
  await admin.actions.myAddress({
    forget: true,
    organisationId: "org-1",
    organisationName: "G",
    repaintPeople: true,
  });
  assert.deepEqual(admin.reloads, [[REGION.PEOPLE]]);
});
