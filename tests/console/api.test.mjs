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
// The void write. This is the highest-value test in the file: eight of the ten
// writes return void, and treating this response as a failure would have told an
// administrator that every successful removal, revocation, assignment and
// sponsorship had failed -- after it had already landed.
// ---------------------------------------------------------------------------

test("a SUCCESSFUL void write resolves, because PostgREST answers void with an empty body and null data", async () => {
  const api = makeApi(fakeClient(VOID_SUCCESS));
  await api.revokeLicence("lic-1");
  await api.assignLicence("lic-1", "acc-1");
  await api.sponsorStreamSeat("lic-1", "acc-1");
  await api.withdrawStreamSponsorship("lic-1");
  await api.removeOrganisationMember("org-1", "acc-1");
  await api.reinstateOrganisationMember("org-1", "acc-1");
  await api.setOrganisationRole("org-1", "acc-1", "admin");
  await api.revokeOrganisationInvitation("tok-1");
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
  await assert.rejects(() => api.revokeLicence("lic-1"), /caller is not an admin of o1/);
});

// ---------------------------------------------------------------------------
// The error code. 40001 means retry, 42501 means the caller's rights changed.
// ---------------------------------------------------------------------------

test("the Postgres error code rides along on the thrown Error", async () => {
  const api = makeApi(
    fakeClient({ data: null, error: { message: "could not serialize access", code: "40001" } }),
  );
  const error = await api.assignLicence("lic-1", "acc-1").then(
    () => null,
    (e) => e,
  );
  assert.equal(error.code, "40001");
  assert.equal(error.rpc, "assign_licence");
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
  const error = await api.revokeLicence("lic-1").then(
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
  const api = makeApi(client);
  const rows = await api.listMyOrganisations();
  assert.deepEqual(client.calls, [{ name: "list_my_organisations", args: undefined }]);
  assert.equal(rows[0].name, "Greenfield");
});

test("listOrganisationSeats passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  const api = makeApi(client);
  await api.listOrganisationSeats("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_seats", args: { p_organisation_id: "org-123" } },
  ]);
});

test("listOrganisationMembers passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).listOrganisationMembers("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_members", args: { p_organisation_id: "org-123" } },
  ]);
});

test("listOrganisationInvitations passes the id under the parameter name the function declares", async () => {
  const client = fakeClient({ data: [], error: null });
  await makeApi(client).listOrganisationInvitations("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_invitations", args: { p_organisation_id: "org-123" } },
  ]);
});

test("getOrganisationFlowPool returns a single row, not an array", async () => {
  const client = fakeClient({ data: [{ allowance_gb: 200, state: "ok" }], error: null });
  const api = makeApi(client);
  const pool = await api.getOrganisationFlowPool("org-123");
  assert.equal(pool.allowance_gb, 200);
  assert.equal(pool.state, "ok");
});

test("an error throws rather than resolving empty", async () => {
  const client = fakeClient({ data: null, error: { message: "permission denied" } });
  const api = makeApi(client);
  await assert.rejects(() => api.listMyOrganisations(), /permission denied/);
});

test("a null data payload throws rather than resolving undefined", async () => {
  const client = fakeClient({ data: null, error: null });
  const api = makeApi(client);
  await assert.rejects(() => api.listMyOrganisations(), /returned no data/);
});

test("the Flow pool throws when the read comes back empty", async () => {
  // get_organisation_flow_pool returns exactly one row for an admin even before
  // anything has been published. Zero rows is a fault, not an empty state, and
  // rendering a blank gauge would hide it.
  const client = fakeClient({ data: [], error: null });
  const api = makeApi(client);
  await assert.rejects(() => api.getOrganisationFlowPool("org-123"), /exactly one row/);
});

test("an empty seat list is NOT an error -- a non-admin legitimately sees none", async () => {
  const client = fakeClient({ data: [], error: null });
  const api = makeApi(client);
  assert.deepEqual(await api.listOrganisationSeats("org-123"), []);
});

// ---------------------------------------------------------------------------
// Every write, by its exact declared parameter names. A renamed or misspelled
// parameter is not a type error in JavaScript and PostgREST answers it with a
// function-not-found, so nothing but a test catches it.
// ---------------------------------------------------------------------------

test("createOrganisationInvitation names all four parameters the function declares", async () => {
  const client = fakeClient({ data: "tok-abc", error: null });
  const token = await makeApi(client).createOrganisationInvitation({
    organisationId: "org-1",
    role: "member",
    expiry: "2026-08-06T00:00:00.000Z",
    maxUses: 1,
  });
  assert.equal(token, "tok-abc");
  assert.deepEqual(client.calls, [
    {
      name: "create_organisation_invitation",
      args: {
        p_organisation_id: "org-1",
        p_role: "member",
        p_expiry: "2026-08-06T00:00:00.000Z",
        p_max_uses: 1,
      },
    },
  ]);
});

test("a reusable invitation sends max_uses as null, which is what unlimited means server-side", async () => {
  const client = fakeClient({ data: "tok-abc", error: null });
  await makeApi(client).createOrganisationInvitation({
    organisationId: "org-1",
    role: "admin",
    expiry: "2026-08-06T00:00:00.000Z",
    maxUses: null,
  });
  assert.equal(client.calls[0].args.p_max_uses, null);
  assert.equal(client.calls[0].args.p_role, "admin");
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

test("assignLicence names p_licence_id and p_assignee_account_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).assignLicence("lic-1", "acc-2");
  assert.deepEqual(client.calls, [
    { name: "assign_licence", args: { p_licence_id: "lic-1", p_assignee_account_id: "acc-2" } },
  ]);
});

test("revokeLicence names p_licence_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).revokeLicence("lic-1");
  assert.deepEqual(client.calls, [{ name: "revoke_licence", args: { p_licence_id: "lic-1" } }]);
});

test("sponsorStreamSeat names p_licence_id and p_account_id -- NOT p_assignee_account_id", async () => {
  // The two seat-assigning functions do not agree on the parameter name, and
  // copying assign_licence's would fail at the database rather than here.
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).sponsorStreamSeat("lic-1", "acc-2");
  assert.deepEqual(client.calls, [
    { name: "sponsor_stream_seat", args: { p_licence_id: "lic-1", p_account_id: "acc-2" } },
  ]);
});

test("withdrawStreamSponsorship names p_licence_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).withdrawStreamSponsorship("lic-1");
  assert.deepEqual(client.calls, [
    { name: "withdraw_stream_sponsorship", args: { p_licence_id: "lic-1" } },
  ]);
});

test("removeOrganisationMember names p_organisation_id and p_account_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).removeOrganisationMember("org-1", "acc-2");
  assert.deepEqual(client.calls, [
    {
      name: "remove_organisation_member",
      args: { p_organisation_id: "org-1", p_account_id: "acc-2" },
    },
  ]);
});

test("reinstateOrganisationMember names p_organisation_id and p_account_id", async () => {
  const client = fakeClient(VOID_SUCCESS);
  await makeApi(client).reinstateOrganisationMember("org-1", "acc-2");
  assert.deepEqual(client.calls, [
    {
      name: "reinstate_organisation_member",
      args: { p_organisation_id: "org-1", p_account_id: "acc-2" },
    },
  ]);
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
// The four writes that exist server-side and are deliberately absent here.
// ---------------------------------------------------------------------------

test("the console cannot reach the four writes that are deliberately not exposed", () => {
  const api = makeApi(fakeClient(VOID_SUCCESS));
  // sync_organisation_subscription deletes unassigned seats with no read to show
  // what is about to be overwritten; create_organisation is out-of-band;
  // transfer_licence is redundant with assign_licence; accept_licence is a stub.
  for (const absent of [
    "syncOrganisationSubscription",
    "createOrganisation",
    "transferLicence",
    "acceptLicence",
  ]) {
    assert.equal(api[absent], undefined, `${absent} must not be reachable from the console`);
  }
});

// ---------------------------------------------------------------------------
// The member's own address (ADR-0057)
// ---------------------------------------------------------------------------

test("forget and record return a COUNT, and a count of zero is a real answer rather than a failure", async () => {
  // These two are the only writes here that do not return void, apart from the
  // invitation mint. Routing them through unwrapVoid would throw the count away;
  // treating a zero as absent would report "nothing to do" to the member as a
  // failure. 0 is neither null nor undefined, so unwrap is correct -- and this is
  // the test that says so.
  const zero = makeApi(fakeClient({ data: 0, error: null }));
  assert.equal(await zero.forgetMyEmail("org-1"), 0);
  assert.equal(await zero.recordMyEmail("org-1"), 0);

  const one = makeApi(fakeClient({ data: 1, error: null }));
  assert.equal(await one.forgetMyEmail("org-1"), 1);
});

test("forget and record name the right RPCs and pass the Organisation through", async () => {
  const client = fakeClient({ data: 1, error: null });
  const api = makeApi(client);
  await api.forgetMyEmail("org-1");
  await api.recordMyEmail("org-2");
  assert.deepEqual(client.calls, [
    { name: "forget_my_organisation_email", args: { p_organisation_id: "org-1" } },
    { name: "record_my_organisation_email", args: { p_organisation_id: "org-2" } },
  ]);
});

test("a failing address write throws and carries the Postgres code, like every other write here", async () => {
  const api = makeApi(fakeClient({ data: null, error: { message: "nope", code: "42501" } }));
  await assert.rejects(
    () => api.forgetMyEmail("org-1"),
    (e) => e.code === "42501" && /forget_my_organisation_email failed/.test(e.message),
  );
});

test("a scripted client proves the fake itself advances, so the sequencing tests mean something", async () => {
  const client = scriptedClient([VOID_SUCCESS, { data: null, error: { message: "second" } }]);
  const api = makeApi(client);
  await api.revokeLicence("lic-1");
  await assert.rejects(() => api.revokeLicence("lic-1"), /second/);
});
