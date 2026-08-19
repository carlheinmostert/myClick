import { test } from "node:test";
import assert from "node:assert/strict";
import { makeApi, unwrap, unwrapVoid } from "../../web/console/api.js";

function fakeClient(response) {
  const calls = [];
  return {
    calls,
    rpc(name, args) {
      calls.push({ name, args });
      return Promise.resolve(response);
    },
  };
}

// A client that answers each call in turn, so a test can make the first call
// succeed and the second fail.
function scriptedClient(responses) {
  const calls = [];
  let i = 0;
  return {
    calls,
    rpc(name, args) {
      calls.push({ name, args });
      return Promise.resolve(responses[Math.min(i++, responses.length - 1)]);
    },
  };
}

// The exact shape PostgREST hands back for a function returning void: the body is
// EMPTY, and the vendored SDK's processResponse only assigns data when the body
// is non-empty. So a write that worked perfectly arrives here looking identical
// to a read that returned nothing.
const VOID_SUCCESS = { data: null, error: null };

// ---------------------------------------------------------------------------
// The void write. This is the highest-value test in the file: most of the writes
// return void, and treating this response as a failure would have told an
// administrator that every successful removal, revocation and licence change had
// failed -- after it had already landed.
// ---------------------------------------------------------------------------

test("a SUCCESSFUL void write resolves, because PostgREST answers void with an empty body and null data", async () => {
  const api = makeApi(fakeClient(VOID_SUCCESS));
  await api.setOrganisationMemberLicence("org-1", "acc-1", "photographer");
  await api.removeOrganisationMember("org-1", "acc-1");
  await api.setOrganisationRole("org-1", "acc-1", "admin");
  await api.revokeOrganisationInvitation("tok-1");
  await api.withdrawOrganisationSeatChangeRequest("req-1");
});

test("unwrapVoid checks the error and nothing else -- null data is the SUCCESS case, not a fault", () => {
  assert.equal(unwrapVoid({ data: null, error: null }, "x"), undefined);
  assert.equal(unwrapVoid({ data: undefined, error: null }, "x"), undefined);
});

test("unwrap still treats null data as a fault, because a READ that returns nothing is one", () => {
  assert.throws(() => unwrap({ data: null, error: null }, "list_x"), /returned no data/);
});

test("a void write that genuinely fails still throws", async () => {
  const api = makeApi(fakeClient({ data: null, error: { message: "caller is not an admin of o1" } }));
  await assert.rejects(
    () => api.setOrganisationMemberLicence("org-1", "acc-1", null),
    /caller is not an admin of o1/,
  );
});

test("the two value-returning writes go through unwrap, not unwrapVoid", async () => {
  // Getting this the wrong way round is the shipped bug e4f5544e fixed, in reverse:
  // a write whose value the screen needs must not be routed through the unwrapper
  // that discards it.
  const api = makeApi(fakeClient({ data: "req-1", error: null }));
  assert.equal(
    await api.requestOrganisationSeatChange({
      organisationId: "o",
      photographerSeats: 1,
      streamingSeats: 1,
      packTopupGb: 0,
      note: null,
    }),
    "req-1",
  );

  const rows = [{ address: "a@x.test", outcome: "invited", invitation_id: "inv-1", detail: "ok" }];
  const inviteApi = makeApi(fakeClient({ data: rows, error: null }));
  assert.deepEqual(
    await inviteApi.inviteOrganisationMembersByEmail({
      organisationId: "o",
      addresses: ["a@x.test"],
      role: "member",
      expiry: "x",
    }),
    rows,
  );
});

// ---------------------------------------------------------------------------
// The error code. 40001 means retry, 42501 means the caller's rights changed.
// ---------------------------------------------------------------------------

test("the Postgres error code rides along on the thrown Error", async () => {
  const api = makeApi(
    fakeClient({ data: null, error: { message: "could not serialize access", code: "40001" } }),
  );
  const error = await api.setOrganisationMemberLicence("org-1", "acc-1", "photographer").then(
    () => null,
    (e) => e,
  );
  assert.equal(error.code, "40001");
  assert.equal(error.rpc, "set_organisation_member_licence");
});

test("an error with no code carries null rather than undefined, so the check is total", async () => {
  const api = makeApi(fakeClient({ data: null, error: { message: "boom" } }));
  const error = await api.listMyOrganisations().then(
    () => null,
    (e) => e,
  );
  assert.equal(error.code, null);
});

test("Postgres details and hint are NOT copied onto the Error -- they are internals nothing renders", async () => {
  const api = makeApi(
    fakeClient({
      data: null,
      error: { message: "boom", code: "42501", details: "TABLE licence", hint: "run as owner" },
    }),
  );
  const error = await api.removeOrganisationMember("org-1", "acc-1").then(
    () => null,
    (e) => e,
  );
  assert.equal(error.code, "42501");
  assert.equal(error.details, undefined);
  assert.equal(error.hint, undefined);
});

// ---------------------------------------------------------------------------
// Reads
// ---------------------------------------------------------------------------

test("listMyOrganisations calls the right RPC with no arguments", async () => {
  const client = fakeClient({ data: [{ organisation_id: "o1", name: "Greenfield" }], error: null });
  const rows = await makeApi(client).listMyOrganisations();
  assert.deepEqual(client.calls, [{ name: "list_my_organisations", args: undefined }]);
  assert.equal(rows[0].name, "Greenfield");
});

test("getOrganisationDashboard passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [{ organisation_id: "org-123", member_count: 4 }], error: null });
  const dash = await makeApi(client).getOrganisationDashboard("org-123");
  assert.deepEqual(client.calls, [
    { name: "get_organisation_dashboard", args: { p_organisation_id: "org-123" } },
  ]);
  assert.equal(dash.member_count, 4, "the single row is returned, not the array around it");
});

test("the dashboard throws when the read comes back empty", async () => {
  // get_organisation_dashboard returns exactly one row for an admin of an active
  // Organisation even before anything has been bought or published. Zero rows is a
  // fault, not an empty state, and rendering a screen of zeros would hide it.
  //
  // This assertion moved here from get_organisation_flow_pool, which 0113 drops.
  const client = fakeClient({ data: [], error: null });
  await assert.rejects(
    () => makeApi(client).getOrganisationDashboard("org-123"),
    /exactly one row/,
  );
});

test("the dashboard also throws when the read comes back with more than one row", async () => {
  const client = fakeClient({ data: [{}, {}], error: null });
  await assert.rejects(() => makeApi(client).getOrganisationDashboard("o"), /got 2/);
});

test("listOrganisationMemberRows passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).listOrganisationMemberRows("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_member_rows", args: { p_organisation_id: "org-123" } },
  ]);
});

// A66: the room reads list_organisation_audit_ROWS. The _log function is untouched and
// still granted -- widening its return type would have needed a DROP, which a canonical
// file may not carry -- but the console must not be the thing still calling it, because
// that is the read that hands back a bare uuid where a person's name belongs.
test("listOrganisationAuditRows passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).listOrganisationAuditRows("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_audit_rows", args: { p_organisation_id: "org-123" } },
  ]);
});

test("an error throws rather than resolving empty", async () => {
  const client = fakeClient({ data: null, error: { message: "permission denied" } });
  await assert.rejects(() => makeApi(client).listMyOrganisations(), /permission denied/);
});

test("a null data payload throws rather than resolving undefined", async () => {
  const client = fakeClient({ data: null, error: null });
  await assert.rejects(() => makeApi(client).listMyOrganisations(), /returned no data/);
});

test("an empty members list is NOT an error -- a non-admin legitimately reads none", async () => {
  const client = fakeClient({ data: [], error: null });
  assert.deepEqual(await makeApi(client).listOrganisationMemberRows("org-123"), []);
});

// ---------------------------------------------------------------------------
// Every write, by its exact declared parameter names. A renamed or misspelled
// parameter is not a type error in JavaScript and PostgREST answers it with a
// function-not-found, so nothing but a test catches it.
// ---------------------------------------------------------------------------

test("setOrganisationMemberLicence names p_organisation_id, p_account_id and p_product", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).setOrganisationMemberLicence("org-1", "acc-2", "photographer");
  assert.deepEqual(client.calls, [
    {
      name: "set_organisation_member_licence",
      args: { p_organisation_id: "org-1", p_account_id: "acc-2", p_product: "photographer" },
    },
  ]);
});

test("None is sent as a real null, which is what the three-state control means server-side", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).setOrganisationMemberLicence("org-1", "acc-2", null);
  assert.equal(client.calls[0].args.p_product, null);
});

test("setOrganisationInvitationLicence names p_organisation_id, p_invitation_id and p_product", async () => {
  // It takes an INVITATION where the members control takes an account, which is the
  // entire reason it is a second function rather than a looser first one:
  // licence.assignee_id is a foreign key to an account and an invited person has no
  // membership row to point a seat at.
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).setOrganisationInvitationLicence("org-1", "inv-9", "photographer");
  assert.deepEqual(client.calls, [
    {
      name: "set_organisation_invitation_licence",
      args: { p_organisation_id: "org-1", p_invitation_id: "inv-9", p_product: "photographer" },
    },
  ]);
});

test("releasing a held seat sends a real null, which is what returns it to the pool", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).setOrganisationInvitationLicence("org-1", "inv-9", null);
  assert.equal(client.calls[0].args.p_product, null);
});

test("setOrganisationInvitationLicence is a VOID write, so success must not read as failure", async () => {
  // PostgREST answers a void function with an empty body, which the vendored SDK
  // resolves as { data: null }. Routing this through unwrap would report every
  // successful reservation to the administrator as a failure while it had landed.
  const client = fakeClient(VOID_SUCCESS);
  await assert.doesNotReject(() =>
    makeApi(client).setOrganisationInvitationLicence("org-1", "inv-9", "streaming"),
  );
});

test("inviteOrganisationMembersByEmail names all six parameters the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).inviteOrganisationMembersByEmail({
    organisationId: "org-1",
    addresses: ["a@x.test", "b@x.test"],
    role: "member",
    expiry: "2026-08-23T00:00:00.000Z",
    product: "photographer",
    message: "Sports day photos are up.",
  });
  assert.deepEqual(client.calls, [
    {
      name: "invite_organisation_members_by_email",
      args: {
        p_organisation_id: "org-1",
        p_addresses: ["a@x.test", "b@x.test"],
        p_role: "member",
        p_expiry: "2026-08-23T00:00:00.000Z",
        // A28. The seat is reserved by the SAME transaction that mints the row, so
        // this parameter is what makes the invitation email able to name a licence
        // instead of hedging about whether one was held. A call that dropped it would
        // silently go back to minting licence-less invitations, which is the exact
        // defect A28 exists to close.
        p_product: "photographer",
        // A30. One message for the whole paste, carried into the email as a block
        // headed with the Organisation's name.
        p_message: "Sports day photos are up.",
      },
    },
  ]);
});

test("an absent message is sent as a real null, not as undefined", async () => {
  // PostgREST drops an undefined key from the JSON body, so the parameter would simply
  // not be named and the SQL default would apply -- which lands in the same place today
  // and would stop doing so the moment that default changed. A null is the console
  // SAYING there is no message rather than declining to mention it.
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).inviteOrganisationMembersByEmail({
    organisationId: "org-1",
    addresses: ["a@x.test"],
    role: "member",
    expiry: "2026-08-23T00:00:00.000Z",
    product: "streaming",
  });
  assert.equal(client.calls[0].args.p_message, null);
  assert.ok("p_message" in client.calls[0].args, "p_message was not named at all");
});

test("requestOrganisationSeatChange names all five parameters the function declares", async () => {
  const client = fakeClient({ data: "req-1", error: null });
  await makeApi(client).requestOrganisationSeatChange({
    organisationId: "org-1",
    photographerSeats: 11,
    streamingSeats: 40,
    packTopupGb: 200,
    note: null,
  });
  assert.deepEqual(client.calls, [
    {
      name: "request_organisation_seat_change",
      args: {
        p_organisation_id: "org-1",
        p_photographer_seats: 11,
        p_streaming_seats: 40,
        p_flow_pack_topup_gb: 200,
        p_note: null,
      },
    },
  ]);
});

test("withdrawOrganisationSeatChangeRequest names p_request_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).withdrawOrganisationSeatChangeRequest("req-1");
  assert.deepEqual(client.calls, [
    { name: "withdraw_organisation_seat_change_request", args: { p_request_id: "req-1" } },
  ]);
});

test("revokeOrganisationInvitation names p_invitation_token", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).revokeOrganisationInvitation("tok-abc");
  assert.deepEqual(client.calls, [
    { name: "revoke_organisation_invitation", args: { p_invitation_token: "tok-abc" } },
  ]);
});

test("acceptOrganisationInvitation names p_invitation_token and returns the organisation id", async () => {
  const client = fakeClient({ data: "org-9", error: null });
  const id = await makeApi(client).acceptOrganisationInvitation("tok-abc");
  assert.equal(id, "org-9");
  assert.deepEqual(client.calls, [
    { name: "accept_organisation_invitation", args: { p_invitation_token: "tok-abc" } },
  ]);
});

test("removeOrganisationMember names p_organisation_id and p_account_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).removeOrganisationMember("org-1", "acc-2");
  assert.deepEqual(client.calls, [
    { name: "remove_organisation_member", args: { p_organisation_id: "org-1", p_account_id: "acc-2" } },
  ]);
});

test("there is NO reinstateOrganisationMember binding any more (A29)", () => {
  // reinstate_organisation_member is a retired always-raise stub server-side. A
  // binding left in place would be a call whose only possible outcome is a raise,
  // and it is the shape a later reader restores a control from.
  assert.equal(makeApi(fakeClient(VOID_SUCCESS)).reinstateOrganisationMember, undefined);
});

test("setOrganisationRole names p_organisation_id, p_account_id and p_role", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).setOrganisationRole("org-1", "acc-2", "admin");
  assert.deepEqual(client.calls, [
    {
      name: "set_organisation_role",
      args: { p_organisation_id: "org-1", p_account_id: "acc-2", p_role: "admin" },
    },
  ]);
});

// ---------------------------------------------------------------------------
// The functions that exist server-side and are deliberately absent here.
// ---------------------------------------------------------------------------

test("the console cannot reach any function that is deliberately not exposed", () => {
  const api = makeApi(fakeClient(VOID_SUCCESS));
  for (const absent of [
    // The four seat writers. The console reaches all of them THROUGH
    // set_organisation_member_licence, which does the whole change in one
    // transaction; calling them directly would put a half-changed licence on
    // screen between two round trips.
    "assignLicence",
    "revokeLicence",
    "sponsorStreamSeat",
    "withdrawStreamSponsorship",
    // iOS surfaces.
    "transferLicence",
    "acceptLicence",
    // Superseded by the two new reads; kept server-side for operators and tests.
    "listOrganisationSeats",
    "listOrganisationMembers",
    // Dropped in 0113 -- there is no organisation-wide Flow pool any more.
    "getOrganisationFlowPool",
    // Deletes unassigned seats with no read to show what is being overwritten.
    "syncOrganisationSubscription",
    // Out-of-band.
    "createOrganisation",
    // Granted to nobody: the operator's close-out, gated by the ACL.
    "settleOrganisationSeatChangeRequest",
  ]) {
    assert.equal(api[absent], undefined, `${absent} must not be reachable from the console`);
  }
});

test("THE CONSOLE STILL CANNOT BUY ANYTHING", () => {
  // request_organisation_seat_change records what an administrator wants. No
  // function reachable from here mints a seat, credits a pack or settles a request.
  const api = makeApi(fakeClient(VOID_SUCCESS));
  const names = Object.keys(api);
  for (const forbidden of [/buy/i, /purchase/i, /^creditOrganisation/, /^settle/, /^syncOrganisation/]) {
    assert.ok(
      !names.some((n) => forbidden.test(n)),
      `the api surface exposes something matching ${forbidden}: ${names}`,
    );
  }
});

test("a scripted client proves the fake itself advances, so the sequencing tests mean something", async () => {
  const client = scriptedClient([VOID_SUCCESS, { data: null, error: { message: "second" } }]);
  const api = makeApi(client);
  await api.revokeOrganisationInvitation("tok-1");
  await assert.rejects(() => api.revokeOrganisationInvitation("tok-1"), /second/);
});

// ---------------------------------------------------------------------------
// THE LICENCES PAGE'S READS AND THE ORDER
//
// Every parameter name below is a contract with a `create or replace function` in
// the same commit. PostgREST resolves by NAME, so a renamed argument is a call that
// fails at runtime with a message about no matching function -- which is exactly the
// class of break these tests exist to catch before it ships.
// ---------------------------------------------------------------------------

test("getOrganisationBilling names p_organisation_id and demands exactly one row", async () => {
  const client = fakeClient({ data: [{ organisation_id: "org-1" }], error: null });
  const row = await makeApi(client).getOrganisationBilling("org-1");
  assert.deepEqual(client.calls, [
    { name: "get_organisation_billing", args: { p_organisation_id: "org-1" } },
  ]);
  assert.equal(row.organisation_id, "org-1");
});

test("ZERO BILLING ROWS IS A FAULT, NOT AN ORGANISATION THAT OWNS NOTHING", async () => {
  // get_organisation_billing returns exactly one row for an admin of an active
  // Organisation INCLUDING one that has bought nothing. An empty result therefore
  // means the gate refused or the read broke, and rendering it as zeros would be a
  // screen of honest-looking figures over a failure.
  const client = fakeClient({ data: [], error: null });
  await assert.rejects(
    () => makeApi(client).getOrganisationBilling("org-1"),
    /must return exactly one row, got 0/,
  );
});

test("quoteOrganisationSeatOrder names all four parameters and demands one row", async () => {
  const client = fakeClient({ data: [{ monthly_total_incl_vat: 3155.72 }], error: null });
  const row = await makeApi(client).quoteOrganisationSeatOrder({
    organisationId: "org-1",
    photographerSeats: 11,
    streamingSeats: 40,
    packGb: 250,
  });
  assert.deepEqual(client.calls, [
    {
      name: "quote_organisation_seat_order",
      args: {
        p_organisation_id: "org-1",
        p_photographer_seats: 11,
        p_streaming_seats: 40,
        p_flow_pack_gb: 250,
      },
    },
  ]);
  assert.equal(row.monthly_total_incl_vat, 3155.72);
});

test("listOrganisationSeatOrders and listOrganisationFlowTopups name p_organisation_id", async () => {
  const orders = fakeClient({ data: [], error: null });
  await makeApi(orders).listOrganisationSeatOrders("org-1");
  assert.deepEqual(orders.calls, [
    { name: "list_organisation_seat_orders", args: { p_organisation_id: "org-1" } },
  ]);

  const topups = fakeClient({ data: [], error: null });
  await makeApi(topups).listOrganisationFlowTopups("org-1");
  assert.deepEqual(topups.calls, [
    { name: "list_organisation_flow_topups", args: { p_organisation_id: "org-1" } },
  ]);
});

test("placeOrganisationSeatOrder CARRIES THE COUNTS THE PAGE WAS SHOWING", async () => {
  // The concurrency guard. The seat figures are absolute targets, and since an order
  // provisions immediately and cannot be withdrawn, a stale page would silently
  // retire seats a colleague had just bought. The server refuses with 40001 if these
  // two no longer match, and they have NO default server-side, so no caller can
  // provision blind.
  const client = fakeClient({ data: "ord-1", error: null });
  const id = await makeApi(client).placeOrganisationSeatOrder({
    organisationId: "org-1",
    photographerSeats: 11,
    streamingSeats: 40,
    expectedPhotographerSeatsOwned: 8,
    expectedStreamingSeatsOwned: 40,
    packTopupGb: 250,
    note: null,
  });
  assert.deepEqual(client.calls, [
    {
      name: "place_organisation_seat_order",
      args: {
        p_organisation_id: "org-1",
        p_photographer_seats: 11,
        p_streaming_seats: 40,
        p_expected_photographer_seats_owned: 8,
        p_expected_streaming_seats_owned: 40,
        p_flow_pack_topup_gb: 250,
        p_note: null,
      },
    },
  ]);
  assert.equal(id, "ord-1");
});

test("NO PRICE IS EVER SENT TO THE SERVER", async () => {
  // The rate card, the discount and the VAT rate are read server-side, and the order
  // records what the SERVER decided. A client that could supply an amount is a client
  // that could decide what an Organisation is charged, and no amount of tampering with
  // this console may change that.
  const client = fakeClient({ data: "ord-1", error: null });
  await makeApi(client).placeOrganisationSeatOrder({
    organisationId: "org-1",
    photographerSeats: 11,
    streamingSeats: 40,
    expectedPhotographerSeatsOwned: 8,
    expectedStreamingSeatsOwned: 40,
    packTopupGb: 0,
    note: null,
  });
  const sent = Object.keys(client.calls[0].args).join(" ");
  for (const word of ["price", "amount", "total", "vat", "discount", "currency"]) {
    assert.ok(!sent.includes(word), `the console posted a ${word} to the order RPC`);
  }
});
