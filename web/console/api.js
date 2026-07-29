// The ONLY module in the console that issues a database call.
//
// Every read the console can perform is a named function here, so the whole data
// surface is reviewable in one file. This mirrors the api_client.dart / api.ts
// pattern the project uses elsewhere: no screen reaches past this module, and
// nothing here reaches a table directly -- every call is an enumerated
// SECURITY DEFINER RPC, because every organisation table is deny-all RLS with
// zero policies.
//
// Fail loud. A read that goes wrong throws; it never resolves to an empty list
// that a screen would render as "you have no seats". The one deliberate
// exception is an empty ARRAY, which several of these functions return
// legitimately -- a non-admin gets an empty result rather than an error, by
// design, and that is not a failure.
//
// The client is injected rather than imported so this module is testable under
// Node with a fake, and so the console has exactly one place that knows how to
// construct a real one.

function unwrap(result, what) {
  if (result.error) {
    throw new Error(`${what} failed: ${result.error.message}`);
  }
  if (result.data === null || result.data === undefined) {
    throw new Error(`${what} returned no data`);
  }
  return result.data;
}

export function makeApi(client) {
  return {
    // Every Organisation the caller is an ACTIVE member of. Active-only is
    // enforced inside the function: a removed member enumerates nothing.
    async listMyOrganisations() {
      return unwrap(await client.rpc("list_my_organisations"), "list_my_organisations");
    },

    // Seats owned by one Organisation. Admin-gated inside the function: a
    // non-admin gets an empty list rather than an error, which is not a failure.
    async listOrganisationSeats(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_seats", { p_organisation_id: organisationId }),
        "list_organisation_seats",
      );
    },

    // The Flow gauge. Always exactly one row for an admin, even before anything
    // has been published -- so zero rows is a fault, not an empty state, and
    // must not render as a blank gauge.
    async getOrganisationFlowPool(organisationId) {
      const rows = unwrap(
        await client.rpc("get_organisation_flow_pool", { p_organisation_id: organisationId }),
        "get_organisation_flow_pool",
      );
      if (rows.length !== 1) {
        throw new Error(
          `get_organisation_flow_pool must return exactly one row, got ${rows.length}`,
        );
      }
      return rows[0];
    },
  };
}
