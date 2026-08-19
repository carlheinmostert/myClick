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
// NOT EXPOSED, DELIBERATELY. Eleven organisation functions exist server-side and
// are absent from this file on purpose, so their absence is a decision rather than
// an oversight:
//
//   assign_licence, revoke_licence, sponsor_stream_seat,
//   withdraw_stream_sponsorship -- the console reaches all four THROUGH
//     set_organisation_member_licence, which releases the old seat and hands over
//     the new one in ONE transaction. Calling them directly from here would put a
//     half-changed licence on screen between two round trips, and would put a
//     second copy of sponsor_stream_seat's precedence logic in the browser.
//   transfer_licence, accept_licence -- iOS surfaces. ApiClient.swift calls both.
//   list_organisation_seats, list_organisation_members -- superseded by
//     get_organisation_dashboard and list_organisation_member_rows. Both are kept
//     server-side, still granted, for operators and for the 0112 tests.
//   sync_organisation_subscription -- GRANTED TO NOBODY, and its absence here is now
//     the more interesting one. It is the function that reconciles a subscription's
//     seat counts, and its own header says in capitals that it VERIFIES NO RECEIPT:
//     it takes an external reference and two seat counts on the caller's word and
//     mints that many paid seats. The Licences page needed a minting path and the
//     tempting shortcut was to expose this one; placeOrganisationSeatOrder exists so
//     that shortcut was not taken. That function mints against a durable, priced,
//     immutable ORDER, so seats and a record of what is owed for them arrive
//     together or neither does.
//   create_organisation -- minting an Organisation stays an out-of-band act.
//   settle_organisation_seat_change_request, settle_organisation_seat_order --
//     granted to nobody. Both are the operator's close-out, and the gate is the ACL
//     rather than a check in the body. An admin-gated version of the second would
//     let a school mark its own invoice paid.
//
// request_organisation_seat_change IS STILL HERE AND IS NO LONGER THE BUTTON. It
// records an intention and mints nothing, which was the whole product before the
// Licences page became an order. It is kept exposed for one reason: an Organisation
// can have a request recorded before this change, get_organisation_dashboard still
// returns it, and a school that never places an order would otherwise be left with an
// open request it can see and cannot clear. So the page renders that block when there
// is one, with a Withdraw control, and nothing on this console creates a new one --
// placing an order supersedes any still open, in the same transaction.
//
// THE CONSOLE CAN NOW PLACE AN ORDER, AND THAT IS A CHANGE OF TRUST MODEL RATHER
// THAN OF COPY. placeOrganisationSeatOrder provisions seats immediately for a
// signed-in administrator with no receipt anywhere, and the invoice follows on
// terms. Schools pay through a finance office on a cycle we cannot speed up, and a
// teacher shooting Monday's gala cannot wait for Thursday's payment batch. What we
// accept is ordinary commercial credit risk; what we do not accept is a browser
// deciding what anything costs -- every figure on that page is worked out server-
// side and the order records what the server quoted, never what the client posted.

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

// THE VOID WRITE. Most of the writes below return `void`, and PostgREST answers a
// void function with an EMPTY BODY. The vendored SDK's processResponse only
// assigns data when the body is non-empty, so a SUCCESSFUL void write resolves to
// { data: null, error: null } -- which unwrap above treats as a failure. Routing
// those writes through unwrap would report every successful removal, revocation
// and licence change to the administrator as a failure, while the write had in
// fact landed.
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

    // The dashboard: what the Organisation owns, how much is handed out, its
    // prepaid pack position, how many photographers are in trouble, and any open
    // seat-change request. ALWAYS exactly one row for an admin of an active
    // Organisation, even before anything has been bought or published -- so zero
    // rows is a fault, not an empty state, and must not render as a blank screen.
    //
    // This assertion moved here from get_organisation_flow_pool, which 0113 drops.
    async getOrganisationDashboard(organisationId) {
      const rows = unwrap(
        await client.rpc("get_organisation_dashboard", { p_organisation_id: organisationId }),
        "get_organisation_dashboard",
      );
      if (rows.length !== 1) {
        throw new Error(
          `get_organisation_dashboard must return exactly one row, got ${rows.length}`,
        );
      }
      return rows[0];
    },

    // The Members table in one read: active members and addressed invitations as one
    // ordered list, each carrying its licence and, for a photographer, their own Flow
    // position. Filtering is the caller's job, deliberately -- the invitation rows are
    // what the cancel and re-send controls act on.
    //
    // A29: there are no removed rows to filter. Removal deletes the membership record,
    // so a removed person leaves this list entirely.
    //
    // Admin-gated inside the function, so a plain member gets an empty list rather
    // than an error.
    async listOrganisationMemberRows(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_member_rows", {
          p_organisation_id: organisationId,
        }),
        "list_organisation_member_rows",
      );
    },

    // A24 / A66: the Seat-Admin audit. Newest first. Empty for a non-admin.
    //
    // list_organisation_audit_ROWS, not _log, and the extra word is the whole change: the
    // rows arrive with the actor and the subject already resolved to the address this
    // Organisation has on record, so the room never prints a person as a raw uuid and
    // never has to borrow the Members read to work out who somebody was.
    // list_organisation_audit_log is still there, still granted, still what the SQL tests
    // read -- a return type cannot be widened without a DROP, and a canonical file may not
    // carry one (see the new function's header).
    async listOrganisationAuditRows(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_audit_rows", { p_organisation_id: organisationId }),
        "list_organisation_audit_rows",
      );
    },

    // ---- Writes: members and licences ------------------------------------

    // The three-state licence control, as ONE transaction. p_product null means
    // None. The function releases whatever the member holds and hands over a spare
    // seat of the new product, delegating to assign_licence / revoke_licence /
    // sponsor_stream_seat / withdraw_stream_sponsorship so their gates, their
    // precedence logic and their audit rows stay in one copy.
    //
    // It raises a legible sentence when there is no spare seat of that product, and
    // that raise is why this console does not try to pre-empt it: the option is
    // DISABLED in the control when nothing is spare, and the raise is the backstop
    // for a seat that went between the read and the press.
    async setOrganisationMemberLicence(organisationId, accountId, product) {
      return unwrapVoid(
        await client.rpc("set_organisation_member_licence", {
          p_organisation_id: organisationId,
          p_account_id: accountId,
          p_product: product,
        }),
        "set_organisation_member_licence",
      );
    },

    // THE SAME CONTROL, FOR SOMEBODY WHO HAS NOT ARRIVED. Founder decision,
    // 2026-08-09: a seat is assignable in any joining state, so an admin inviting
    // forty staff allocates every seat in one sitting.
    //
    // A SEPARATE FUNCTION RATHER THAN A WIDENED set_organisation_member_licence,
    // because it points the seat somewhere else entirely: licence.assignee_id is a
    // foreign key to an ACCOUNT, and an invited person has no membership row to name.
    // 0117 adds licence.held_for_invitation_id so the seat has something to point at.
    // The two share _take_spare_seat server-side, which is the part that matters --
    // one definition of "spare", so the pool cannot be counted one way for a member
    // and another for an invitation.
    //
    // p_product null RELEASES the reservation and returns the seat to the pool. The
    // reservation consumes from the pool the moment it is made, which is why every
    // seat count on this console adds `held` to `assigned`.
    async setOrganisationInvitationLicence(organisationId, invitationId, product) {
      return unwrapVoid(
        await client.rpc("set_organisation_invitation_licence", {
          p_organisation_id: organisationId,
          p_invitation_id: invitationId,
          p_product: product,
        }),
        "set_organisation_invitation_licence",
      );
    },

    // A29: DELETES the membership row. Sweeps every seat the account holds and
    // cascades the sponsorship release on each, which is what makes the confirmation
    // copy name a count, and cancels any live invitation to the address on record so
    // a departed member cannot readmit themselves on a link they still hold.
    //
    // NOT idempotent: a second press raises, because a mistyped account id and an
    // already-removed member are the same state once the row is gone, and reporting
    // success for either would be a removal that never happened.
    //
    // There is no reinstateOrganisationMember. reinstate_organisation_member is a
    // retired always-raise stub server-side; re-admission is an ordinary invitation
    // through inviteOrganisationMembersByEmail.
    async removeOrganisationMember(organisationId, accountId) {
      return unwrapVoid(
        await client.rpc("remove_organisation_member", {
          p_organisation_id: organisationId,
          p_account_id: accountId,
        }),
        "remove_organisation_member",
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

    // ---- Writes: invitations ---------------------------------------------

    // ONE ADDRESSED, SINGLE-USE INVITATION PER ADDRESS, up to 200 at a time. NOT a
    // void write: it returns one row per input address, in input order, carrying a
    // closed outcome word and the server's own explanation. A bad address is a
    // returned row rather than a raise, so one typo cannot roll back a class list.
    //
    // A25: the console always passes role 'member'. Seat Admin is granted later
    // from the Members table, never on the invite path.
    //
    // A28: it also passes a PRODUCT, and never null. The seat is reserved inside the
    // mint, in the same transaction, before the email is queued -- which is what lets
    // the invitation email name the licence instead of hedging about whether one was
    // held. An address the Organisation has no spare seat for is still minted, and its
    // email is held back rather than sent licence-less; that comes back as the
    // invited_awaiting_seat outcome on its row.
    //
    // A30: it also carries the administrator's own MESSAGE, one for the whole paste
    // exactly as the licence is. Sent raw. The server trims it, stores a blank as null,
    // and REFUSES a web address in it with a sentence -- which this console shows
    // verbatim, like every other RPC refusal (see errors.js). Nothing is validated here
    // beyond the textarea's own maxlength, because a rule enforced in a browser is not
    // a rule and this text leaves our DKIM-signed domain to a stranger.
    async inviteOrganisationMembersByEmail({
      organisationId,
      addresses,
      role,
      expiry,
      product,
      message,
    }) {
      return unwrap(
        await client.rpc("invite_organisation_members_by_email", {
          p_organisation_id: organisationId,
          p_addresses: addresses,
          p_role: role,
          p_expiry: expiry,
          p_product: product,
          p_message: message ?? null,
        }),
        "invite_organisation_members_by_email",
      );
    },

    // Cancels an addressed invitation from a Members row. Organisation cohort
    // (unaddressed) join links are retired (A22); create/list raise server-side.
    async revokeOrganisationInvitation(invitationToken) {
      return unwrapVoid(
        await client.rpc("revoke_organisation_invitation", {
          p_invitation_token: invitationToken,
        }),
        "revoke_organisation_invitation",
      );
    },

    // Re-queues the invitation email on an EXISTING live invitation and kicks the
    // Resend drain. Never mints a second invitation.
    async resendOrganisationInvitationEmail({ organisationId, invitationId }) {
      return unwrapVoid(
        await client.rpc("resend_organisation_invitation_email", {
          p_organisation_id: organisationId,
          p_invitation_id: invitationId,
        }),
        "resend_organisation_invitation_email",
      );
    },

    // Poll email_state after mint / Re-send so the console can refuse to claim
    // success when the invitation row exists but mail never left.
    async getOrganisationInvitationEmailStates({ organisationId, invitationIds }) {
      return unwrap(
        await client.rpc("get_organisation_invitation_email_states", {
          p_organisation_id: organisationId,
          p_invitation_ids: invitationIds,
        }),
        "get_organisation_invitation_email_states",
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

    // ---- Writes: the seat-change request that predates the order ----------

    // KEPT, AND NOT CALLED BY ANY CONTROL ON THIS CONSOLE. Nothing creates a request
    // any more; see the note at the top of this file. It stays exposed so the
    // corresponding withdraw below has a symmetric pair in review, and because the
    // RPC is still granted server-side and its absence here would read as an
    // oversight rather than a decision.
    async requestOrganisationSeatChange({
      organisationId,
      photographerSeats,
      streamingSeats,
      packTopupGb,
      note,
    }) {
      return unwrap(
        await client.rpc("request_organisation_seat_change", {
          p_organisation_id: organisationId,
          p_photographer_seats: photographerSeats,
          p_streaming_seats: streamingSeats,
          p_flow_pack_topup_gb: packTopupGb,
          p_note: note,
        }),
        "request_organisation_seat_change",
      );
    },

    // THE ONE HALF THAT IS STILL PRESSED. A school with a request recorded before the
    // Licences page became an order can clear it from the page.
    async withdrawOrganisationSeatChangeRequest(requestId) {
      return unwrapVoid(
        await client.rpc("withdraw_organisation_seat_change_request", {
          p_request_id: requestId,
        }),
        "withdraw_organisation_seat_change_request",
      );
    },

    // ---- Reads: the Licences page's money --------------------------------

    // WHAT THE ORGANISATION OWNS AND WHAT IT COSTS. ALWAYS exactly one row for an
    // admin of an active Organisation, including one that has bought nothing -- so
    // zero rows is a fault rather than an empty state, and must never render as a
    // screen of honest-looking zeros over a read that failed.
    async getOrganisationBilling(organisationId) {
      const rows = unwrap(
        await client.rpc("get_organisation_billing", { p_organisation_id: organisationId }),
        "get_organisation_billing",
      );
      if (rows.length !== 1) {
        throw new Error(`get_organisation_billing must return exactly one row, got ${rows.length}`);
      }
      return rows[0];
    },

    // THE PROOF-OF-CONCEPT DEADLINE, AND WHETHER THEY ARE BEING BILLED AT ALL.
    // ALWAYS exactly one row for an admin of an active Organisation, including the
    // ordinary case of one that is on no proof of concept -- so zero rows is a fault
    // and never "no arrangement", and must never render as a page quietly implying
    // the school is being charged normally when the read failed.
    //
    // A SEPARATE CALL FROM getOrganisationBilling on purpose, and the same reason
    // that one is separate from the dashboard: widening a granted function's RETURNS
    // TABLE is a drop-and-recreate, and 0018 is the scar that says what a recreate
    // does to an ACL.
    async getOrganisationBillingTerms(organisationId) {
      const rows = unwrap(
        await client.rpc("get_organisation_billing_terms", {
          p_organisation_id: organisationId,
        }),
        "get_organisation_billing_terms",
      );
      if (rows.length !== 1) {
        throw new Error(
          `get_organisation_billing_terms must return exactly one row, got ${rows.length}`,
        );
      }
      return rows[0];
    },

    // WHAT AN ORDER WOULD COST, BEFORE IT IS PLACED. A read: it provisions nothing
    // and records nothing.
    //
    // IT EXISTS BECAUSE THE CONSOLE RENDERS AND MUST NOT COMPUTE. The pending total
    // is the only figure on the page that nothing in the schema had ever worked out,
    // and multiplying the unit price by the stepper's number in JavaScript gets it
    // right at most discounts and wrong at some -- the server rounds in a CHAIN, each
    // line from the rounded line above it. The page would then quote one figure and
    // the order record another. A round trip per stepper press is the price of the
    // two agreeing.
    async quoteOrganisationSeatOrder({
      organisationId,
      photographerSeats,
      streamingSeats,
      packGb,
    }) {
      const rows = unwrap(
        await client.rpc("quote_organisation_seat_order", {
          p_organisation_id: organisationId,
          p_photographer_seats: photographerSeats,
          p_streaming_seats: streamingSeats,
          p_flow_pack_gb: packGb,
        }),
        "quote_organisation_seat_order",
      );
      if (rows.length !== 1) {
        throw new Error(`quote_organisation_seat_order must return exactly one row, got ${rows.length}`);
      }
      return rows[0];
    },

    // Newest first. An Organisation that has never ordered returns an EMPTY LIST,
    // which is a legitimate state rather than a fault -- unlike the billing read.
    async listOrganisationSeatOrders(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_seat_orders", { p_organisation_id: organisationId }),
        "list_organisation_seat_orders",
      );
    },

    // The Flow top-up history, read out of the Organisation audit log because it can
    // be read nowhere else: the pack is one row per Organisation with one expiry that
    // every credit overwrites. "Paid" is derived server-side at the flat rate; no
    // amount is stored anywhere and none is computed here.
    async listOrganisationFlowTopups(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_flow_topups", { p_organisation_id: organisationId }),
        "list_organisation_flow_topups",
      );
    },

    // ---- Writes: the order -----------------------------------------------

    // IT PROVISIONS AND IT INVOICES AFTERWARDS. Seats are live the moment this
    // resolves; the invoice follows out of band. Returns the order id, so it is not
    // a void write.
    //
    // THE SEAT COUNTS ARE ABSOLUTE TARGETS and the EXPECTED counts are the guard on
    // them. The server refuses with 40001 if the Organisation's inventory moved after
    // the page was painted -- which matters far more than it did while the button
    // merely recorded a request, because the same target now provisions immediately
    // and the order cannot be withdrawn, so a stale page would silently retire seats
    // a colleague bought ten minutes ago. They are REQUIRED arguments server-side,
    // with no default, so no caller can provision blind.
    //
    // NO PRICE IS SENT. The server reads the rate card and the discount and records
    // what IT decided, so no amount of tampering with this console changes what a
    // school is charged.
    async placeOrganisationSeatOrder({
      organisationId,
      photographerSeats,
      streamingSeats,
      expectedPhotographerSeatsOwned,
      expectedStreamingSeatsOwned,
      packTopupGb,
      note,
    }) {
      return unwrap(
        await client.rpc("place_organisation_seat_order", {
          p_organisation_id: organisationId,
          p_photographer_seats: photographerSeats,
          p_streaming_seats: streamingSeats,
          p_expected_photographer_seats_owned: expectedPhotographerSeatsOwned,
          p_expected_streaming_seats_owned: expectedStreamingSeatsOwned,
          p_flow_pack_topup_gb: packTopupGb,
          p_note: note,
        }),
        "place_organisation_seat_order",
      );
    },
  };
}
