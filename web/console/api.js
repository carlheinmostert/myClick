// The ONLY module in the console that issues a database call.
//
// Every read and every write the console can perform is a named function here,
// so the whole data surface is reviewable in one file. This mirrors the
// api_client.dart / api.ts pattern the project uses elsewhere: no screen reaches
// past this module, and nothing here reaches a table directly -- every call is an
// enumerated SECURITY DEFINER RPC, because every organisation table is deny-all
// RLS with zero policies.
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
//
// NOT EXPOSED, DELIBERATELY. Four organisation writes exist server-side and are
// absent from this file on purpose, so their absence is a decision rather than an
// oversight:
//
//   sync_organisation_subscription -- it DELETES unassigned seats, there is no
//     read that would show an administrator the state they are about to
//     overwrite, and there is no invoice behind it. The console therefore cannot
//     buy a seat, and the Seats screen says so in as many words.
//   create_organisation -- minting an Organisation stays an out-of-band act.
//   transfer_licence -- redundant with assign_licence, which re-points a seat
//     through the same helper.
//   accept_licence -- a v1 no-op stub.

// A failed call throws, and the Postgres error CODE rides along on the thrown
// Error. The code is load-bearing rather than decoration: 40001 is a
// serialisation failure and means "nothing was written, try again", 42501 is
// insufficient_privilege and means the caller's admin rights changed underneath
// them. Discarding it, as an earlier version of this file did, left those two
// indistinguishable from a genuine refusal. `details` and `hint` are deliberately
// NOT carried: they are Postgres internals, nothing in the console reads them,
// and copying them onto an Error is how they end up in front of an administrator.
function fail(result, what) {
  const error = new Error(`${what} failed: ${result.error.message}`);
  error.code = result.error.code ?? null;
  error.rpc = what;
  return error;
}

function unwrap(result, what) {
  if (result.error) {
    throw fail(result, what);
  }
  if (result.data === null || result.data === undefined) {
    throw new Error(`${what} returned no data`);
  }
  return result.data;
}

// THE VOID WRITE. Eight of the ten writes below return `void`, and PostgREST
// answers a void function with an EMPTY BODY. The vendored SDK's processResponse
// only assigns data when the body is non-empty, so a SUCCESSFUL void write
// resolves to { data: null, error: null } -- which unwrap above treats as a
// failure. Routing those writes through unwrap would report every successful
// removal, revocation, assignment and sponsorship to the administrator as a
// failure, while the write had in fact landed.
//
// So this checks the error and nothing else, and returns nothing. There is no
// data to return and no absence of data to interpret.
function unwrapVoid(result, what) {
  if (result.error) {
    throw fail(result, what);
  }
}

export { unwrap, unwrapVoid };

export function makeApi(client) {
  return {
    // ---- Reads ----------------------------------------------------------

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

    // Membership rows, ACTIVE AND REMOVED both -- filtering is the caller's job
    // here, deliberately, because the removed rows are what the reinstate control
    // acts on. Admin-gated inside the function, so a plain member gets an empty
    // list rather than an error.
    //
    // Since ADR-0057 each row also carries contact_email, its provenance, its date
    // and contact_email_status. Nothing had to change here for that: unwrap hands
    // the raw row array back with no field allowlist, so the four new columns
    // arrive for free.
    async listOrganisationMembers(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_members", { p_organisation_id: organisationId }),
        "list_organisation_members",
      );
    },

    // Invitations. invitation_id IS the bearer token -- there is no separate
    // secret -- so anything that renders this list is rendering live credentials.
    async listOrganisationInvitations(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_invitations", { p_organisation_id: organisationId }),
        "list_organisation_invitations",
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

    // ---- Writes: invitations --------------------------------------------

    // Returns the token as text, so this one is NOT a void write. Every call
    // mints a fresh row: there is no "reuse the live invitation" path, by design,
    // so that two admins sharing a cohort link can revoke independently.
    // maxUses null means an unlimited-use link; 1 is the single-use staff case.
    // Every parameter is passed explicitly rather than leaning on the SQL
    // defaults, so what the console asked for is visible in one place.
    async createOrganisationInvitation({ organisationId, role, expiry, maxUses }) {
      return unwrap(
        await client.rpc("create_organisation_invitation", {
          p_organisation_id: organisationId,
          p_role: role,
          p_expiry: expiry,
          p_max_uses: maxUses,
        }),
        "create_organisation_invitation",
      );
    },

    async revokeOrganisationInvitation(invitationToken) {
      return unwrapVoid(
        await client.rpc("revoke_organisation_invitation", {
          p_invitation_token: invitationToken,
        }),
        "revoke_organisation_invitation",
      );
    },

    // Returns the Organisation id joined, so also not a void write. This is the
    // only write on the whole console that a non-admin issues.
    async acceptOrganisationInvitation(invitationToken) {
      return unwrap(
        await client.rpc("accept_organisation_invitation", {
          p_invitation_token: invitationToken,
        }),
        "accept_organisation_invitation",
      );
    },

    // ---- Writes: seats ---------------------------------------------------

    // Photographer seats only for an Organisation seat: the function refuses a
    // streaming one outright, because assigning it would bill a seat that funds
    // no entitlement. sponsor_stream_seat is the streaming path.
    async assignLicence(licenceId, assigneeAccountId) {
      return unwrapVoid(
        await client.rpc("assign_licence", {
          p_licence_id: licenceId,
          p_assignee_account_id: assigneeAccountId,
        }),
        "assign_licence",
      );
    },

    async revokeLicence(licenceId) {
      return unwrapVoid(
        await client.rpc("revoke_licence", { p_licence_id: licenceId }),
        "revoke_licence",
      );
    },

    // Assigns the seat and lights the receive entitlement in one call.
    async sponsorStreamSeat(licenceId, accountId) {
      return unwrapVoid(
        await client.rpc("sponsor_stream_seat", {
          p_licence_id: licenceId,
          p_account_id: accountId,
        }),
        "sponsor_stream_seat",
      );
    },

    async withdrawStreamSponsorship(licenceId) {
      return unwrapVoid(
        await client.rpc("withdraw_stream_sponsorship", { p_licence_id: licenceId }),
        "withdraw_stream_sponsorship",
      );
    },

    // ---- Writes: people --------------------------------------------------

    // Terminal. Sweeps every seat the account holds and cascades the sponsorship
    // release on each, which is what makes the confirmation copy name a count.
    async removeOrganisationMember(organisationId, accountId) {
      return unwrapVoid(
        await client.rpc("remove_organisation_member", {
          p_organisation_id: organisationId,
          p_account_id: accountId,
        }),
        "remove_organisation_member",
      );
    },

    // Brings a removed member back as a plain member and WITHOUT their seats:
    // the removal swept them and nothing here hands them back.
    async reinstateOrganisationMember(organisationId, accountId) {
      return unwrapVoid(
        await client.rpc("reinstate_organisation_member", {
          p_organisation_id: organisationId,
          p_account_id: accountId,
        }),
        "reinstate_organisation_member",
      );
    },

    async setOrganisationRole(organisationId, accountId, role) {
      return unwrapVoid(
        await client.rpc("set_organisation_role", {
          p_organisation_id: organisationId,
          p_account_id: accountId,
          p_role: role,
        }),
        "set_organisation_role",
      );
    },

    // ---- Writes: your own address ---------------------------------------

    // The only two writes on this console that a member issues about themselves,
    // and the only two an ordinary member can reach at all.
    //
    // Both return the number of Organisations changed, so these are NOT void
    // writes -- unwrap is correct here and unwrapVoid would throw away the count.
    // A zero-row result is a legitimate answer ("nothing to do"), and unwrap will
    // not misread it as a failure: 0 is neither null nor undefined.
    async forgetMyEmail(organisationId) {
      return unwrap(
        await client.rpc("forget_my_organisation_email", { p_organisation_id: organisationId }),
        "forget_my_organisation_email",
      );
    },

    async recordMyEmail(organisationId) {
      return unwrap(
        await client.rpc("record_my_organisation_email", { p_organisation_id: organisationId }),
        "record_my_organisation_email",
      );
    },
  };
}
