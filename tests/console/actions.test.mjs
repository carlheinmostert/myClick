import { test } from "node:test";
import assert from "node:assert/strict";
import { makeActions, REGION } from "../../web/console/actions.js";

const WRITES = [
  "setOrganisationMemberLicence",
  "setOrganisationInvitationLicence",
  "inviteOrganisationMembersByEmail",
  "resendOrganisationInvitationEmail",
  "getOrganisationInvitationEmailStates",
  "requestOrganisationSeatChange",
  "withdrawOrganisationSeatChangeRequest",
  "placeOrganisationSeatOrder",
  "createOrganisationInvitation",
  "revokeOrganisationInvitation",
  "acceptOrganisationInvitation",
  "removeOrganisationMember",
  "setOrganisationRole",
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
      if (Object.prototype.hasOwnProperty.call(returns, name)) return returns[name];
      // Default: mint with no invited rows needs no email poll; when a test returns
      // invited outcomes it must also stub getOrganisationInvitationEmailStates.
      if (name === "getOrganisationInvitationEmailStates") {
        const ids = args[0]?.invitationIds ?? [];
        return ids.map((invitation_id) => ({ invitation_id, email_state: "sent" }));
      }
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
  return {
    actions: makeActions({
      api,
      confirm,
      reload,
      sleep: async () => {},
      emailWait: { attempts: 2, delayMs: 0 },
    }),
    calls,
    confirms,
    reloads,
  };
}

const ORG = { organisationId: "org-1", organisationName: "Greenfield Preparatory" };
const TARGETS = { photographer: 11, streaming: 40, topupGb: 200 };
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
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "acc-2",
    from: "photographer",
    to: null,
  });
  assert.equal(result.failure, undefined);
  assert.equal(result.cancelled, true);
});

// ---------------------------------------------------------------------------
// The licence column
// ---------------------------------------------------------------------------

test("GIVING a streaming seat fires straight away -- it takes nothing away from anybody", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "parent@x.test",
    from: null,
    to: "streaming",
  });
  assert.deepEqual(h.confirms, []);
  assert.equal(h.calls[0].name, "setOrganisationMemberLicence");
});

// A21: Photographer includes streaming and may drop an Organisation streaming
// seat; Apple streaming is manual-cancel-only with a family-member WARN. That is
// enough that the press stops, rather than firing quiet.
test("GIVING a photographer seat stops with the A21 Apple / overlap copy", async () => {
  for (const from of [null, "streaming"]) {
    const h = harness();
    await h.actions.setMemberLicence({
      organisationId: "org-1",
      accountId: "acc-2",
      memberLabel: "parent@x.test",
      from,
      to: "photographer",
    });
    assert.equal(h.confirms.length, 1, `${from} -> photographer did not stop`);
    assert.match(h.confirms[0].title, /Give parent@x.test a photographer seat\?/);
    assert.match(h.confirms[0].body, /receiving is included/i);
    assert.match(h.confirms[0].body, /Apple/);
    assert.match(h.confirms[0].body, /WARN/i);
    assert.match(h.confirms[0].body, /family members/i);
    assert.match(h.confirms[0].body, /should NOT cancel/i);
    if (from === "streaming") {
      assert.match(h.confirms[0].body, /Organisation streaming seat is released/i);
    }
    assert.equal(h.calls[0].name, "setOrganisationMemberLicence");
  }
});

test("TAKING a licence back stops, and says what ends for the person", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "parent@x.test",
    from: "streaming",
    to: null,
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].title, /Take parent@x.test's seat back\?/);
  assert.match(h.confirms[0].body, /unless they pay for themselves or are still inside their signup trial/);
  assert.match(h.confirms[0].body, /forward-only/);
});

// THE SEAT DOES NOT COME BACK WORTH WHAT IT WAS WORTH, AND THIS IS THE SURFACE WHERE
// THAT COSTS SOMEBODY MONEY.
//
// Until 2026-08-12 this dialog said the seat "returns to the Organisation for somebody
// else" and stopped. Under the seat rule (ADR-0055 section 2.3) a photographer licence
// funds 200 GB per calendar month IN TOTAL, so a seat that has already funded this
// person comes back SPENT and its next holder is metered against nothing until the
// month turns. That is the founder-decided cost -- "two photographers publishing in one
// month cost two seats" -- and an administrator taking a seat back in order to hand it
// to a colleague this afternoon is exactly the person who needs to know it before they
// press the button, not after.
//
// Round 2 corrected this same omission on the sibling STREAMING dialog and did not
// carry it across to this one.
test("taking a seat back says the seat can come back SPENT, because that is what it costs", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "teacher@x.test",
    from: "photographer",
    to: null,
  });
  const body = h.confirms[0].body;
  assert.match(body, /returns spent/);
  assert.match(body, /metered against nothing until the month turns/);
  assert.ok(
    !/returns to the Organisation for somebody else\. If it was funding/.test(body),
    "the dialog went back to promising the seat simply returns, with nothing about what it returns worth",
  );
});

// AND THE STREAMING SENTENCE STATES A CONDITION IT USED TO ASSERT OUTRIGHT.
//
// It read "The 200 GB this month has already recorded for them is not taken back".
// _flow_debit is the ONLY inserter of flow_usage_period, so a photographer who has
// published nothing this month has no row and no recorded allowance at all -- moving
// them to streaming removes an allowance that was never granted, and this Organisation
// is charged nothing further. One premise away from right is still wrong on a money
// dialog, so the sentence is now conditional.
test("the streaming confirmation does not assert an allowance the month may never have recorded", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "teacher@x.test",
    from: "photographer",
    to: "streaming",
  });
  const body = h.confirms[0].body;
  assert.match(body, /Any 200 GB this month has already recorded for them/);
  assert.ok(
    !/The 200 GB this month has already recorded for them/.test(body),
    "the dialog states as fact that this month recorded 200 GB for them, which is false for anybody who has published nothing",
  );
});

test("moving a photographer DOWN to streaming stops, because they lose the ability to publish", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "teacher@x.test",
    from: "photographer",
    to: "streaming",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /can only receive/);
  assert.match(h.confirms[0].body, /already published stays where it is/);
});

// THE ONE SURFACE THAT TELLS AN ADMINISTRATOR WHAT A SEAT CHANGE COSTS, so it is the
// one that must not describe the billing rule backwards.
//
// Until 2026-08-12 this dialog said "their own 200 GB of Flow goes with the
// photographer seat", and it was true: both writers of flow_usage_period.bundled_gb
// recomputed the allowance live, so the next delivery after the change dropped it.
// The monotonic correction (ADR-0055 section 2.3, corrected 2026-08-12) made that
// allowance rise-only for the calendar month, and organisation_id was already frozen
// -- so the month keeps BOTH the 200 GB and this Organisation's name, and
// _organisation_flow_pack_available scopes the drawdown by that stamp. This
// Organisation goes on funding that person's overflow until the month closes.
//
// An administrator reading the old sentence would move the seat to stop the spending
// and stop none of it this month. That is the failure this console keeps finding in
// itself: a sentence promising something the server does not do.
test("the streaming confirmation says WHEN the 200 GB leaves, because it does not leave today", async () => {
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "teacher@x.test",
    from: "photographer",
    to: "streaming",
  });
  const body = h.confirms[0].body;
  assert.ok(
    !/200 GB of Flow goes with the photographer seat/.test(body),
    "the dialog still promises the allowance leaves with the seat, which stopped being true on 2026-08-12",
  );
  assert.match(body, /is not taken back/);
  assert.match(body, /still draw this Organisation's pack until the month ends/);
  assert.match(body, /from next month the 200 GB goes with the seat/);
});

test("the licence write names the PERSON and the PRODUCT, never a seat", async () => {
  // set_organisation_member_licence resolves the seat server-side, in one
  // transaction, so the console never holds a licence id it could act on stale.
  const h = harness();
  await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-2",
    memberLabel: "x",
    from: null,
    to: "photographer",
  });
  assert.deepEqual(h.calls, [
    { name: "setOrganisationMemberLicence", args: ["org-1", "acc-2", "photographer"] },
  ]);
});

// ---------------------------------------------------------------------------
// THE SAME CONTROL FOR SOMEBODY WHO HAS NOT ARRIVED (0117).
//
// Founder decision, 2026-08-09: a seat is assignable in any joining state. The write
// is a different RPC because it points the seat at an INVITATION rather than an
// ACCOUNT, and the CONFIRMATION COPY IS DIFFERENT because every reassurance the
// member version gives would be false for somebody who is not here yet.
// ---------------------------------------------------------------------------

const INVITE = { organisationId: "org-1", invitationId: "inv-1", inviteeLabel: "new@x.test" };

test("HOLDING a seat for an invited person fires straight away, like giving one does", async () => {
  for (const [from, to] of [
    [null, "streaming"],
    [null, "photographer"],
    ["streaming", "photographer"],
  ]) {
    const h = harness();
    await h.actions.setInvitationLicence({ ...INVITE, from, to });
    assert.deepEqual(h.confirms, [], `${from} -> ${to} stopped for a confirmation it does not need`);
    assert.equal(h.calls[0].name, "setOrganisationInvitationLicence");
  }
});

test("the reservation write names the INVITATION and the PRODUCT, never an account", async () => {
  const h = harness();
  await h.actions.setInvitationLicence({ ...INVITE, from: null, to: "photographer" });
  assert.deepEqual(h.calls, [
    { name: "setOrganisationInvitationLicence", args: ["org-1", "inv-1", "photographer"] },
  ]);
});

test("GIVING BACK a held seat stops, and the sentence is TRUE of somebody not here yet", async () => {
  const h = harness();
  await h.actions.setInvitationLicence({ ...INVITE, from: "photographer", to: null });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].title, /Give back the seat held for new@x.test\?/);
  // The risk that is real: a colleague can take the seat in between, so pressing
  // again does not necessarily undo it.
  assert.match(h.confirms[0].body, /if it is handed out before they join they will arrive with no seat/);
});

test("AND IT DOES NOT REPEAT THE MEMBER COPY, because every word of it would be false here", async () => {
  // A reservation lights no entitlement and confers no Flow bundle until it binds at
  // redemption, and there is no email rail and nobody to email regardless. The member
  // version promises all three.
  const h = harness();
  await h.actions.setInvitationLicence({ ...INVITE, from: "streaming", to: null });
  const body = h.confirms[0].body;
  assert.ok(!/emailed/i.test(body), "it claims somebody who has not arrived is emailed");
  assert.ok(!/signup trial/i.test(body), "it claims a trial that no reservation is funding");
  assert.match(body, /Nothing is taken away from them/);
});

test("moving a HELD photographer seat down to streaming stops, and names what they will arrive to", async () => {
  const h = harness();
  await h.actions.setInvitationLicence({ ...INVITE, from: "photographer", to: "streaming" });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].title, /Hold a streaming seat for new@x.test instead\?/);
  assert.match(h.confirms[0].body, /receive photos but not publish them/);
  assert.ok(!/already published stays where it is/.test(h.confirms[0].body),
    "it talks about photos somebody who has never arrived has published");
});

test("a reservation re-reads the DASHBOARD, because it moves the held count", async () => {
  // Every other seat control on the screen decides availability from that count.
  const h = harness();
  await h.actions.setInvitationLicence({ ...INVITE, from: null, to: "photographer" });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]]);
});

test("a refused reservation issues no RPC and re-reads nothing", async () => {
  const h = harness({ answer: false });
  const result = await h.actions.setInvitationLicence({
    ...INVITE,
    from: "photographer",
    to: null,
  });
  assert.deepEqual(result, { ok: false, cancelled: true });
  assert.deepEqual(h.calls, []);
  assert.deepEqual(h.reloads, []);
});

test("a refused reservation says which act failed, in the invited row's own words", async () => {
  const h = harness({
    fail: {
      name: "setOrganisationInvitationLicence",
      error: new Error(
        "set_organisation_invitation_licence: that invitation has been cancelled, has expired, or has already been accepted, so a seat cannot be held for it",
      ),
    },
  });
  const result = await h.actions.setInvitationLicence({ ...INVITE, from: null, to: "streaming" });
  assert.equal(result.ok, false);
  assert.match(result.failure.title, /We could not change the seat held for them\./);
  // The server's own sentence, passed through rather than paraphrased.
  assert.match(result.failure.body, /has been cancelled, has expired, or has already been accepted/);
});

// ---------------------------------------------------------------------------
// Addressed invitations
// ---------------------------------------------------------------------------

test("creating invitations fires without a confirmation -- pasting the list was the decision", async () => {
  const h = harness({ returns: { inviteOrganisationMembersByEmail: [] } });
  await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    expiry: "2026-08-23T00:00:00.000Z",
  });
  assert.deepEqual(h.confirms, []);
  assert.equal(h.calls[0].name, "inviteOrganisationMembersByEmail");
});

test("the per-address outcomes come straight off the write's own return value", async () => {
  // The re-read may fail; the report and the links inside it cannot be recovered by
  // refreshing, so they are taken from the write itself as well.
  const outcomes = [{ address: "a@x.test", outcome: "invited", invitation_id: "inv-1" }];
  const h = harness({ returns: { inviteOrganisationMembersByEmail: outcomes }, reloadThrows: true });
  const result = await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    expiry: "x",
  });
  assert.equal(result.ok, true);
  assert.deepEqual(result.outcomes, outcomes);
});

test("a failed invite returns no outcomes to render", async () => {
  const h = harness({
    fail: {
      name: "inviteOrganisationMembersByEmail",
      error: pgError("250 addresses in one request; the limit is 200"),
    },
  });
  const result = await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: [],
    expiry: "x",
  });
  assert.equal(result.ok, false);
  assert.equal(result.outcomes, undefined);
  assert.match(result.failure.body, /the limit is 200/);
});

test("cancelling an invitation ALWAYS stops -- the person may already hold the link", async () => {
  const h = harness();
  await h.actions.cancelInvitation({
    invitationToken: "inv-1",
    addressLabel: "parent@x.test",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].title, /Cancel the invitation to parent@x.test\?/);
  assert.match(h.confirms[0].body, /nothing tells them it is dead/);
  assert.match(h.confirms[0].body, /invite the same address again/);
});

// ---------------------------------------------------------------------------
// THE CANCEL DIALOG NAMES THE SEAT.
//
// removeMember names its seat count on the stated grounds that an administrator
// moving seats must be told before they press. Cancelling an invitation has had the
// same property since the reservable seat landed -- it drops the invitation out of
// _organisation_invitation_is_live, so the held seat is back in the pool in the same
// transaction -- and the dialog said nothing about it.
//
// All four branches are covered, and the two that are easy to get wrong are the
// point: "no seat" must be reachable only from a row that was actually read, and an
// unknown product must not be swallowed.
// ---------------------------------------------------------------------------

test("cancelling an invitation that holds a PHOTOGRAPHER seat says so, and says it returns", async () => {
  const h = harness();
  await h.actions.cancelInvitation({
    invitationToken: "inv-1",
    addressLabel: "newteacher@x.test",
    heldProduct: "photographer",
  });
  assert.match(h.confirms[0].body, /photographer seat being held for them returns to the Organisation/);
});

test("cancelling an invitation that holds a STREAMING seat names that product, not the other one", async () => {
  const h = harness();
  await h.actions.cancelInvitation({
    invitationToken: "inv-1",
    addressLabel: "parent@x.test",
    heldProduct: "streaming",
  });
  assert.match(h.confirms[0].body, /streaming seat being held for them returns/);
  assert.ok(!/photographer/i.test(h.confirms[0].body), "it named the wrong product");
});

test("cancelling an invitation holding NO seat says none returns, rather than staying silent", async () => {
  const h = harness();
  await h.actions.cancelInvitation({
    invitationToken: "inv-1",
    addressLabel: "parent@x.test",
    heldProduct: null,
  });
  assert.match(h.confirms[0].body, /No seat is being held for them, so none returns/);
});

test("an UNREAD row does not get the reassuring sentence -- undefined is not 'no seat'", async () => {
  // The trap this exists for: main.js cannot find the invitation in the rows it
  // painted, so it passes undefined. Collapsing that into null would make the dialog
  // state as a fact that nothing is held, on exactly the press where the console has
  // no idea. Same rule as seatSentence on the removal dialog.
  const h = harness();
  await h.actions.cancelInvitation({
    invitationToken: "inv-1",
    addressLabel: "that address",
    heldProduct: undefined,
  });
  assert.match(h.confirms[0].body, /could not read their row/);
  assert.ok(
    !/No seat is being held/.test(h.confirms[0].body),
    "an unknown seat was reported as no seat",
  );
});

test("the cancel dialog never claims anything is switched off for the invitee", async () => {
  // A reservation lights no entitlement, so every "they lose" verb that is correct
  // on removeMember is false here. This is the constraint the branch keeps breaking.
  for (const heldProduct of ["photographer", "streaming", null, undefined]) {
    const h = harness();
    await h.actions.cancelInvitation({
      invitationToken: "inv-1",
      addressLabel: "parent@x.test",
      heldProduct,
    });
    const body = h.confirms[0].body;
    assert.ok(!/\bthey lose\b/i.test(body), `"they lose" reached the cancel dialog: ${body}`);
    assert.ok(!/\bends\b/i.test(body), `the dialog claims something ends: ${body}`);
    assert.ok(!/\bemailed\b/i.test(body), `the dialog claims somebody is emailed: ${body}`);
  }
});

// ---------------------------------------------------------------------------
// THE SECOND-SEAT REFUSAL REACHES THE ADMIN WITH THE PERSON'S NAME ON IT.
//
// errors.test.mjs proves the rewrite. These prove the WIRING -- that the two licence
// controls hand their label to it. Without them the label can be deleted from
// actions.js and the whole suite stays green, which is how the raw account id gets
// back in front of an administrator. (Verified: deleting `subjectLabel: memberLabel`
// left 378/378 passing before these were added.)
//
// The message is the literal one, captured off a live database.
// ---------------------------------------------------------------------------

const SECOND_SEAT_ERROR =
  "set_organisation_member_licence failed: assign_licence: account " +
  "2c52dc83-2297-47e2-97e5-018580480213 already holds a photographer licence, so a " +
  "second one cannot be assigned";

test("the members control hands the PERSON'S NAME to the second-seat refusal", async () => {
  const h = harness({
    fail: { name: "setOrganisationMemberLicence", error: pgError(SECOND_SEAT_ERROR, "42501") },
  });
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "acc-1",
    memberLabel: "parent@greenfield.test",
    from: null,
    to: "photographer",
  });
  assert.equal(result.ok, false);
  assert.match(result.failure.body, /parent@greenfield\.test already holds a photographer seat/);
  assert.ok(
    !/2c52dc83-2297-47e2-97e5-018580480213/.test(result.failure.body),
    "the raw account id reached the administrator",
  );
});

test("the INVITED row's control hands the invitee's address to the same refusal", async () => {
  const reserveError =
    "set_organisation_invitation_licence failed: set_organisation_invitation_licence: the " +
    "person at that address already holds a photographer licence, so a second seat cannot " +
    "be held for them";
  const h = harness({
    fail: { name: "setOrganisationInvitationLicence", error: pgError(reserveError, "42501") },
  });
  const result = await h.actions.setInvitationLicence({
    organisationId: "org-1",
    invitationId: "inv-held",
    inviteeLabel: "newteacher@greenfield.test",
    from: null,
    to: "photographer",
  });
  assert.equal(result.ok, false);
  assert.match(
    result.failure.body,
    /newteacher@greenfield\.test already holds a photographer seat/,
  );
});

// ---------------------------------------------------------------------------
// Seat change requests
// ---------------------------------------------------------------------------

test("a seat change request ALWAYS stops, and says in words that nobody is charged", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /Nothing is charged and nothing is bought/);
  assert.match(h.confirms[0].body, /no payment rail/);
  assert.match(h.confirms[0].body, /Your seats do not change today/);
});

test("the confirmation reads back the exact numbers being asked for", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  assert.match(h.confirms[0].body, /11 photographer seats, 40 streaming seats/);
  assert.match(h.confirms[0].body, /200 GB added to the prepaid pack/);
});

test("with no top-up the confirmation does not claim one", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: { ...TARGETS, topupGb: 0 } });
  assert.ok(!h.confirms[0].body.includes("added to the prepaid pack"));
});

test("the request sends absolute TARGETS and a top-up amount, under the declared names", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  assert.deepEqual(h.calls, [
    {
      name: "requestOrganisationSeatChange",
      args: [
        {
          organisationId: "org-1",
          photographerSeats: 11,
          streamingSeats: 40,
          packTopupGb: 200,
          note: null,
        },
      ],
    },
  ]);
});

test("withdrawing a request fires without a confirmation -- it takes nothing away", async () => {
  const h = harness();
  await h.actions.withdrawSeatChangeRequest({ requestId: "req-1" });
  assert.deepEqual(h.confirms, []);
  assert.deepEqual(h.calls, [
    { name: "withdrawOrganisationSeatChangeRequest", args: ["req-1"] },
  ]);
});

// ---------------------------------------------------------------------------
// Members
// ---------------------------------------------------------------------------

test("removing a member stops, says the record is DELETED, and names how many seats return", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "acc-2", memberLabel: "acc-2", seatsHeld: 3 });
  assert.match(h.confirms[0].title, /Remove acc-2 from Greenfield Preparatory\?/);
  assert.match(h.confirms[0].body, /The 3 seats they hold return to the Organisation\./);
  // A29: the record goes. The old copy promised "only a reinstatement by an admin
  // brings them back", which is now false in both halves -- there is no reinstatement
  // and there is no row left to bring back.
  assert.match(h.confirms[0].body, /record here is deleted/);
  assert.match(h.confirms[0].body, /inviting them again/);
  assert.ok(!/reinstat/i.test(h.confirms[0].body), "the dialog still offers a reinstatement");
  assert.match(h.confirms[0].body, /emailed/);
});

// A29 -- REMOVAL CANCELS THEIR LIVE INVITATION, AND THE DIALOG SAYS SO. Without that
// cancellation a departed member readmits themselves on a link they already hold,
// because a deleted membership row cannot refuse an accept the way a 'removed' one
// did. The promise is real but not total, and the three tests below are the halves of
// that: it is stated, its gap is stated, and the gap is never stated on a guess.
test("the removal dialog says the live invitation to that address is cancelled too", async () => {
  const h = harness();
  await h.actions.removeMember({
    ...ORG,
    accountId: "a",
    memberLabel: "a",
    seatsHeld: 0,
    addressOnRecord: true,
  });
  assert.match(h.confirms[0].body, /Any live invitation to that address is cancelled/);
  assert.ok(
    !/cannot find and cancel/i.test(h.confirms[0].body),
    "the gap sentence appeared for somebody who HAS an address on record",
  );
});

test("with NO address on record the dialog names the gap rather than implying the guarantee is total", async () => {
  const h = harness();
  await h.actions.removeMember({
    ...ORG,
    accountId: "a",
    memberLabel: "a",
    seatsHeld: 0,
    addressOnRecord: false,
  });
  assert.match(h.confirms[0].body, /We hold no address for them/);
  assert.match(h.confirms[0].body, /cannot find and cancel an invitation/);
});

test("an UNKNOWN address is never reported as absent -- undefined is not false", async () => {
  // Same discipline as the unknown seat count directly above. main.js passes
  // undefined when the members list could not be read at all, and a dialog that
  // turned that into "we hold no address for them" would be asserting a fact it does
  // not have.
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 });
  assert.ok(!/We hold no address for them/.test(h.confirms[0].body));
});

// A41 -- THE DIALOG MUST NOT SAY THE ADDRESS IS GONE EVERYWHERE, BECAUSE IT IS NOT.
// remove_organisation_member writes the subject's recorded address onto its audit row so
// the entry can still name who it was about once the membership row is deleted (A29). A41
// merged organisation_audit_log into public.audit_log, so that copy now sits in the
// retained log with no erasure path until A42 lands a retention period.
//
// ADR-0057 section 8 is explicit that this console "must never promise that anything is
// forgotten everywhere". The old copy -- "the address we had for them all go" -- did
// exactly that, and it had already been rewritten once for A29 after going false the same
// way. These assertions are what stops it going false a third time.
test("the removal dialog scopes the deletion to the Members table and names the audit copy", async () => {
  const h = harness();
  await h.actions.removeMember({
    ...ORG,
    accountId: "a",
    memberLabel: "a",
    seatsHeld: 0,
    addressOnRecord: true,
  });
  const body = h.confirms[0].body;

  // It says WHERE the record goes, rather than implying everywhere.
  assert.match(body, /from your Members table/);
  // It names the one place the address is kept, and what it is for.
  assert.match(body, /audit log keeps this removal/);
  assert.match(body, /names them by the address you had on record/);
  // It states the limit rather than a deletion that does not happen.
  assert.match(body, /never use it to contact anybody/);

  // And it must not resurrect the unqualified promise in any spelling.
  assert.ok(
    !/the address we had for them all go\./.test(body),
    "the dialog claims the address is gone everywhere, which it is not",
  );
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
  assert.match(h.confirms[0].body, /could not read the members list/);
  assert.ok(!/hold no seats/.test(h.confirms[0].body));
});

test("there is NO reinstateMember action any more (A29)", () => {
  // Deleted rather than left calling a retired RPC. reinstate_organisation_member is
  // an always-raise stub server-side, so an action still wired to it would offer a
  // control whose only outcome is a raise -- and this console's rule is that a write
  // the server would refuse is never offered.
  const h = harness();
  assert.equal(h.actions.reinstateMember, undefined);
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
  assert.match(h.confirms[0].body, /keep any seat they hold/);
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

const EVERY_WRITE = [
  (a) => a.setMemberLicence({ organisationId: "org-1", accountId: "a", memberLabel: "a", from: null, to: "streaming" }),
  (a) => a.createInvitations({ organisationId: "org-1", addresses: ["a@x.test"], expiry: "x" }),
  (a) => a.cancelInvitation({ invitationToken: "inv-1", addressLabel: "a@x.test" }),
  (a) => a.requestSeatChange({ ...ORG, targets: TARGETS }),
  (a) => a.withdrawSeatChangeRequest({ requestId: "req-1" }),
  (a) => a.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 }),
  (a) => a.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" }),
  (a) => a.joinWithCode({ invitationToken: "t" }),
];

test("EVERY write re-reads list_my_organisations, because the header carries the counts", async () => {
  for (const run of EVERY_WRITE) {
    const h = harness({ returns: { inviteOrganisationMembersByEmail: [] } });
    await run(h.actions);
    assert.equal(h.reloads.length, 1, "exactly one re-read per write");
    assert.ok(h.reloads[0].includes(REGION.HEADER), "the header was not re-read");
  }
});

test("a licence change re-reads the members AND the dashboard, because it moves a spare count", async () => {
  // The licence control's availability comes off the dashboard's owned and assigned
  // counts. Handing a seat out without re-reading them would leave the next row's
  // menu offering a seat that has just gone.
  const h = harness();
  await h.actions.setMemberLicence({ organisationId: "org-1", accountId: "a", memberLabel: "a", from: null, to: "photographer" });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]]);
});

test("inviting re-reads the members and the dashboard -- the invited count is on the dashboard", async () => {
  const h = harness({ returns: { inviteOrganisationMembersByEmail: [] } });
  await h.actions.createInvitations({ organisationId: "org-1", addresses: ["a@x.test"], expiry: "x" });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]]);
});

test("a seat change request re-reads the dashboard and nothing else -- it moves no member", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  assert.deepEqual(h.reloads, [[REGION.DASHBOARD, REGION.HEADER]]);
});

test("cancelling an ADDRESSED invitation re-reads the DASHBOARD as well, because it frees the seat held for them", async () => {
  // This expectation used to be [MEMBERS, HEADER], and it was pinning a defect
  // rather than guarding a behaviour: cancelling drops the invitation out of the
  // dashboard's `held` CTE, so the seat figures move on exactly the press this test
  // covers. The members row vanished while the card above it went on claiming a seat
  // was held for them. Same reason as the removal test directly below.
  const h = harness();
  await h.actions.cancelInvitation({ invitationToken: "inv-1", addressLabel: "a@x.test" });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]]);
});

test("removing a member re-reads the DASHBOARD as well, because the removal frees their seats", async () => {
  const h = harness();
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 2 });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.DASHBOARD, REGION.HEADER]]);
});

test("a role change re-reads the members, not the dashboard -- it moves no seat", async () => {
  const h = harness();
  await h.actions.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" });
  assert.deepEqual(h.reloads, [[REGION.MEMBERS, REGION.HEADER]]);
});

test("a FAILED write re-reads too, because a refused write still leaves the screen stale", async () => {
  const h = harness({ fail: { name: "setOrganisationMemberLicence", error: pgError("nope") } });
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "a",
    memberLabel: "a",
    from: null,
    to: "photographer",
  });
  assert.equal(result.ok, false);
  assert.equal(h.reloads.length, 1);
});

test("the fresh rows are handed back, not merely painted", async () => {
  const rows = [{ account_id: "a", licence_product: "photographer" }];
  const h = harness({ fresh: { rows } });
  const result = await h.actions.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" });
  assert.deepEqual(result.fresh.rows, rows);
});

// ---------------------------------------------------------------------------
// Failure reporting
// ---------------------------------------------------------------------------

test("the server's own refusal is passed through, because it was written to be read", async () => {
  const h = harness({
    fail: {
      name: "setOrganisationMemberLicence",
      error: pgError(
        "set_organisation_member_licence failed: set_organisation_member_licence: this Organisation has no spare photographer seat to give out",
      ),
    },
  });
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "a",
    memberLabel: "a",
    from: null,
    to: "photographer",
  });
  assert.match(result.failure.title, /We could not change that licence\./);
  assert.match(result.failure.body, /no spare photographer seat to give out/);
  assert.equal(result.failure.retry, false);
});

test("a serialisation failure is passed through as retryable", async () => {
  const h = harness({
    fail: {
      name: "setOrganisationMemberLicence",
      error: pgError("could not serialize access", "40001"),
    },
  });
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "a",
    memberLabel: "a",
    from: null,
    to: "photographer",
  });
  assert.equal(result.failure.retry, true);
});

test("NO write in this file supplies a licence id, so the stale-seat rewrite can never fire", async () => {
  // errors.js still carries the rewrite, and it is still correct -- but the console
  // no longer names a licence to anything. A write that claimed a seat had vanished
  // would be guessing.
  const h = harness({
    fail: {
      name: "setOrganisationMemberLicence",
      error: pgError("caller does not own licence lic-9"),
    },
    fresh: { rows: [] },
  });
  const result = await h.actions.setMemberLicence({
    organisationId: "org-1",
    accountId: "a",
    memberLabel: "a",
    from: null,
    to: "photographer",
  });
  assert.ok(!/no longer exists/.test(result.failure.title));
  assert.match(result.failure.body, /caller does not own licence/);
});

test("a re-read that fails after a SUCCESSFUL write still reports success", async () => {
  const h = harness({ reloadThrows: true });
  const result = await h.actions.withdrawSeatChangeRequest({ requestId: "req-1" });
  assert.equal(result.ok, true);
  assert.equal(result.fresh, null);
});

test("a re-read that ITSELF fails does not become a confident second statement", async () => {
  // Absent data is not evidence. This is the trap that turns one failure into a
  // second, confident, wrong one.
  const h = harness({
    fail: { name: "removeOrganisationMember", error: pgError("refusing to remove the last active admin") },
    reloadThrows: true,
  });
  const result = await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 1 });
  assert.match(result.failure.body, /last active admin/);
  assert.ok(!/no longer exists/.test(result.failure.title));
});

test("A25: invitations always send role member, even if a caller passes something else", async () => {
  const h = harness({ returns: { inviteOrganisationMembersByEmail: [] } });
  await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    expiry: "x",
  });
  assert.equal(h.calls[0].args[0].role, "member");
});

test("invite outcomes come straight off the write's return value", async () => {
  const outcomes = [{ address: "a@x.test", outcome: "invited", invitation_id: "i1" }];
  const h = harness({
    returns: { inviteOrganisationMembersByEmail: outcomes },
    reloadThrows: true,
  });
  const result = await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    expiry: "x",
  });
  assert.equal(result.ok, true);
  assert.deepEqual(result.outcomes, outcomes);
});

test("mint success with email still pending is NOT reported as success", async () => {
  // The defect this guards: invite_organisation_members_by_email returns invited,
  // the console paints success, and the email drain never runs (or never claims).
  const outcomes = [{ address: "a@x.test", outcome: "invited", invitation_id: "inv-stuck" }];
  const h = harness({
    returns: {
      inviteOrganisationMembersByEmail: outcomes,
      getOrganisationInvitationEmailStates: [
        { invitation_id: "inv-stuck", email_state: "pending" },
      ],
    },
  });
  const result = await h.actions.createInvitations({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    expiry: "x",
  });
  assert.equal(result.ok, false);
  assert.deepEqual(result.outcomes, outcomes);
  assert.match(result.failure.title, /has not left yet|could not be sent/i);
  assert.match(result.failure.body, /Re-send invite/);
  assert.ok(
    h.calls.some((c) => c.name === "getOrganisationInvitationEmailStates"),
    "email state was never polled after mint",
  );
});

test("Re-send invite requeues the same invitation and fails loud if mail still has not left", async () => {
  const h = harness({
    returns: {
      getOrganisationInvitationEmailStates: [
        { invitation_id: "inv-1", email_state: "pending" },
      ],
    },
  });
  const result = await h.actions.resendInvitation({
    organisationId: "org-1",
    invitationId: "inv-1",
    addressLabel: "a@x.test",
  });
  assert.equal(h.calls[0].name, "resendOrganisationInvitationEmail");
  assert.deepEqual(h.calls[0].args[0], {
    organisationId: "org-1",
    invitationId: "inv-1",
  });
  assert.equal(result.ok, false);
  assert.match(result.failure.body, /Re-send invite/);
});

// ---------------------------------------------------------------------------
// Copy discipline
// ---------------------------------------------------------------------------

test("no confirmation says 'capturer' or 'school' -- the words are photographer and Organisation", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 2 });
  await h.actions.setRole({ ...ORG, accountId: "a", memberLabel: "a", role: "admin" });
  await h.actions.setMemberLicence({ organisationId: "org-1", accountId: "a", memberLabel: "a", from: "photographer", to: null });
  await h.actions.setMemberLicence({ organisationId: "org-1", accountId: "a", memberLabel: "a", from: null, to: "photographer" });
  await h.actions.cancelInvitation({ invitationToken: "i", addressLabel: "a@x.test" });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  assert.ok(h.confirms.length >= 6, "the sweep did not collect every confirmation it names");
  for (const spec of h.confirms) {
    const text = `${spec.title} ${spec.body} ${spec.confirmLabel}`;
    assert.ok(!/capturer/i.test(text), `"capturer" appeared in: ${text}`);
    assert.ok(!/\bschool\b/i.test(text), `"school" appeared in: ${text}`);
    assert.ok(!/organization/i.test(text), `American spelling appeared in: ${text}`);
  }
});

test("NO confirmation anywhere says buy, purchase or pay", async () => {
  // The console cannot buy anything. A dialog that said otherwise would be the one
  // place an administrator was told a press costs money when it does not.
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  await h.actions.setMemberLicence({ organisationId: "org-1", accountId: "a", memberLabel: "a", from: "photographer", to: "streaming" });
  for (const spec of h.confirms) {
    const text = `${spec.title} ${spec.body} ${spec.confirmLabel}`;
    assert.ok(!/\bbuy\b/i.test(text), `"buy" appeared in: ${text}`);
    assert.ok(!/\bpurchase/i.test(text), `"purchase" appeared in: ${text}`);
  }
});

test("every confirmation carries a button label that says what will happen", async () => {
  const h = harness({ returns: { requestOrganisationSeatChange: "req-1" } });
  await h.actions.removeMember({ ...ORG, accountId: "a", memberLabel: "a", seatsHeld: 0 });
  await h.actions.requestSeatChange({ ...ORG, targets: TARGETS });
  await h.actions.cancelInvitation({ invitationToken: "i", addressLabel: "a@x.test" });
  for (const spec of h.confirms) {
    assert.ok(spec.confirmLabel && spec.confirmLabel.length > 0);
    assert.ok(!/^ok$/i.test(spec.confirmLabel), "a bare OK does not name the consequence");
  }
});

// ---------------------------------------------------------------------------
// THE ORDER
//
// The opposite of the request above, in every sentence. Placing an order provisions
// the seats and records what is owed for them; the confirmation has to say so, and
// every word of it is only true because place_organisation_seat_order provisions.
// ---------------------------------------------------------------------------

const OWNED = { photographer: 8, streaming: 40 };

test("placing an order ALWAYS stops, and says the seats go live at once", async () => {
  const h = harness({ returns: { placeOrganisationSeatOrder: "ord-1" } });
  await h.actions.placeSeatOrder({
    ...ORG,
    targets: TARGETS,
    owned: OWNED,
    quotedTotal: "R3 155.72",
    quotedOnce: "R143.75",
  });
  assert.equal(h.confirms.length, 1);
  assert.match(h.confirms[0].body, /seats go live at once/);
  assert.match(h.confirms[0].body, /We invoice afterwards, payable in 30 days/);
  assert.equal(h.confirms[0].confirmLabel, "Place the order");
  // And it does NOT say the thing the request framing said, which would now be false.
  assert.ok(!/Nothing is charged/.test(h.confirms[0].body));
  assert.ok(!/do not change today/.test(h.confirms[0].body));
});

test("THE CONFIRMATION NAMES THE GROSS, AND IT IS THE FIGURE ALREADY ON SCREEN", async () => {
  // A person deciding whether to place an order is deciding whether to spend the
  // VAT-inclusive figure -- that is what a finance office pays. And the number in the
  // dialog is the same server quote the pending line was rendered from, so the
  // sentence somebody agrees to and the sentence they were reading cannot differ.
  const h = harness({ returns: { placeOrganisationSeatOrder: "ord-1" } });
  await h.actions.placeSeatOrder({
    ...ORG,
    targets: TARGETS,
    owned: OWNED,
    quotedTotal: "R3 155.72",
    quotedOnce: "R143.75",
  });
  assert.match(h.confirms[0].body, /R3 155\.72 a month including VAT, from today/);
  assert.match(h.confirms[0].body, /The Flow comes to R143\.75, once/);
  assert.match(h.confirms[0].body, /11 photographer seats and 40 streaming seats/);
  assert.match(h.confirms[0].body, /plus 200 GB of Flow/);
});

test("with no Flow on the order the confirmation does not mention any", async () => {
  const h = harness({ returns: { placeOrganisationSeatOrder: "ord-1" } });
  await h.actions.placeSeatOrder({
    ...ORG,
    targets: { ...TARGETS, topupGb: 0 },
    owned: OWNED,
    quotedTotal: "R3 011.97",
    quotedOnce: null,
  });
  assert.ok(!/GB of Flow/.test(h.confirms[0].body));
  assert.ok(!/comes to/.test(h.confirms[0].body));
});

test("THE ORDER CARRIES THE SEAT COUNTS THE PAGE WAS SHOWING", async () => {
  // The concurrency guard, end to end. These are what the screen was showing when the
  // administrator decided -- not a fresh read, which would make the guard agree with
  // itself and defeat it entirely.
  const h = harness({ returns: { placeOrganisationSeatOrder: "ord-1" } });
  await h.actions.placeSeatOrder({
    ...ORG,
    targets: TARGETS,
    owned: OWNED,
    quotedTotal: "R3 155.72",
    quotedOnce: "R143.75",
  });
  assert.deepEqual(h.calls, [
    {
      name: "placeOrganisationSeatOrder",
      args: [
        {
          organisationId: "org-1",
          photographerSeats: 11,
          streamingSeats: 40,
          expectedPhotographerSeatsOwned: 8,
          expectedStreamingSeatsOwned: 40,
          packTopupGb: 200,
          note: null,
        },
      ],
    },
  ]);
});

test("a refused confirmation places nothing", async () => {
  const h = harness({ answer: false, returns: { placeOrganisationSeatOrder: "ord-1" } });
  const result = await h.actions.placeSeatOrder({
    ...ORG,
    targets: TARGETS,
    owned: OWNED,
    quotedTotal: "R3 155.72",
    quotedOnce: null,
  });
  assert.deepEqual(h.calls, []);
  assert.deepEqual(result, { ok: false, cancelled: true });
});

test("A STALE PAGE IS REPORTED AS A REFUSAL AND THE REGIONS ARE RE-READ", async () => {
  // The server raises 40001 when the inventory moved under the page. The failure path
  // re-reads DASHBOARD and HEADER, so the second look an administrator takes is at
  // what is actually there rather than at the numbers that were just refused.
  const error = new Error(
    "place_organisation_seat_order: this Organisation now holds 11 photographer and 40 streaming seats, not the 8 and 40 this page was showing.",
  );
  error.code = "40001";
  const h = harness({ fail: { name: "placeOrganisationSeatOrder", error } });
  const result = await h.actions.placeSeatOrder({
    ...ORG,
    targets: TARGETS,
    owned: OWNED,
    quotedTotal: "R3 155.72",
    quotedOnce: null,
  });
  assert.equal(result.ok, false);
  assert.deepEqual(h.reloads, [[REGION.DASHBOARD, REGION.HEADER]]);
});
