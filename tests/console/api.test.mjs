import { test } from "node:test";
import assert from "node:assert/strict";
import { makeApi } from "../../web/console/api.js";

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
