// Row shapes as list_organisation_member_rows and get_organisation_dashboard
// actually return them, spelled out in full rather than as the two or three fields
// a given test happens to read.
//
// That is deliberate: a fixture carrying only the fields under test will not catch
// a renderer that quietly depends on a column the server does not send, and every
// one of these column names is a contract with a SQL file in the same commit. The
// names below were copied out of the two `returns table (...)` blocks.
//
// This file is NOT named *.test.mjs, so the glob the suite runs with does not try
// to execute it.
//
// A29 — removed_at IS STILL A COLUMN AND IS ALWAYS NULL. Removal now DELETES the
// membership row, so member_status can no longer come back 'removed' and removed_at
// can no longer come back stamped. Both stay in these shapes because
// list_organisation_member_rows still returns them (the schema keeps them as
// vestigial rather than paying to drop an enum value used in a dozen predicates), and
// a fixture that dropped a column the server still sends would stop catching a
// renderer that reads it.

export const MEMBER = {
  row_kind: "member",
  account_id: "acc-1",
  invitation_id: null,
  address: "parent@greenfield.test",
  address_provenance: "snapshot",
  address_recorded_at: "2026-08-08T09:00:00Z",
  address_status: "on_record",
  role: "member",
  member_status: "active",
  joined_at: "2026-07-01T00:00:00Z",
  removed_at: null,
  invited_at: null,
  invitation_expiry: null,
  has_identity_key: true,
  licence_id: null,
  licence_product: null,
  extra_licence_count: 0,
  flow_bundled_gb: null,
  flow_consumed_gb: null,
  flow_pack_drawn_gb: null,
  flow_state: null,
  flow_exhausted_at: null,
  flow_grace_expires_at: null,
};

// A photographer inside their own 200 GB and drawing nothing from the shared pack.
export const PHOTOGRAPHER = {
  ...MEMBER,
  account_id: "acc-photo",
  address: "teacher@greenfield.test",
  licence_id: "lic-1",
  licence_product: "photographer",
  flow_bundled_gb: 200,
  flow_consumed_gb: 40,
  flow_pack_drawn_gb: 0,
  flow_state: "ok",
};

export const INVITATION = {
  row_kind: "invitation",
  account_id: null,
  invitation_id: "inv-1",
  address: "newparent@greenfield.test",
  address_provenance: null,
  address_recorded_at: null,
  address_status: "addressed",
  role: "member",
  member_status: "awaiting_email_verification",
  joined_at: null,
  removed_at: null,
  invited_at: "2026-08-09T10:00:00Z",
  invitation_expiry: "2026-08-23T10:00:00Z",
  has_identity_key: null,
  licence_id: null,
  licence_product: null,
  extra_licence_count: 0,
  flow_bundled_gb: null,
  flow_consumed_gb: null,
  flow_pack_drawn_gb: null,
  flow_state: null,
  flow_exhausted_at: null,
  flow_grace_expires_at: null,
};

// An invited person with a seat ALREADY HELD for them (0117). licence_id and
// licence_product were hard-coded null on every invitation row until
// list_organisation_member_rows grew its `held` CTE; they now carry the reserved
// seat, joined through licence.held_for_invitation_id.
//
// THE FLOW COLUMNS STAY NULL, and that is the shape the server actually returns, not
// an omission here. A reserved photographer seat confers NO bundled GB until it binds
// at redemption (ADR-0055 section 2.3 as amended: the bundle follows the
// photographer, and a reserved seat has no photographer yet), so there is no Flow
// position to report and the bar correctly renders nothing.
export const HELD_INVITATION = {
  ...INVITATION,
  invitation_id: "inv-held",
  address: "newteacher@greenfield.test",
  licence_id: "lic-held-1",
  licence_product: "photographer",
};

// A28 — AN INVITATION THAT WAS MINTED PROMISING A LICENCE AND COULD NOT BE SEATED.
//
// The seat is reserved by the same transaction that mints the row now, so an
// Organisation with fewer spare seats than pasted addresses ends up with rows like
// this one: the invitation exists, its Members row exists, and NOTHING HAS BEEN
// EMAILED — the drain claims only 'pending' and this row sits at 'awaiting_seat'
// until an administrator gives it a seat.
//
// licence_product IS NULL AND THAT IS THE POINT. It looks identical to an invitation
// whose licence was set to None, and the two are completely different situations, so
// the DIFFERENCE has to come from member_status. A renderer that reads only the
// product cannot tell them apart, which is exactly the confusion these fixtures exist
// to catch.
export const AWAITING_SEAT_INVITATION = {
  ...INVITATION,
  invitation_id: "inv-waiting",
  address: "unseated@greenfield.test",
  member_status: "awaiting_photographer_seat",
  licence_id: null,
  licence_product: null,
};

export const AWAITING_STREAMING_INVITATION = {
  ...AWAITING_SEAT_INVITATION,
  invitation_id: "inv-waiting-stream",
  address: "unseated2@greenfield.test",
  member_status: "awaiting_streaming_seat",
};

// The same invitation after it was cancelled. The server's `held` CTE is gated on
// _organisation_invitation_is_live, so a dead invitation shows NO product on any row:
// that seat went back to the pool the instant the invitation died, and printing a
// product beside "Cancelled" would name a seat the person no longer has.
export const CANCELLED_INVITATION = {
  ...INVITATION,
  invitation_id: "inv-dead",
  address: "gone@greenfield.test",
  member_status: "invitation_cancelled",
  licence_id: null,
  licence_product: null,
};

// A30 — A CANCELLED INVITATION WHOSE ADDRESS THE RETENTION SWEEP HAS LET GO.
//
// Thirty days after it died, _sweep_dead_organisation_invitation_addresses nulls
// addressee_email and list_organisation_member_rows returns the row with
// address_status = 'address_forgotten'. The row is still HERE, deliberately: a bare
// null would have made it vanish from the Members table, which is the silent failure
// the whole address_status vocabulary exists to prevent.
//
// It is a distinct fixture from a cohort link rather than a reuse of one, because that
// is the exact confusion this state has to survive: `address: null` is true of both,
// and only address_status separates "never had one" from "had one and we let it go".
export const SWEPT_INVITATION = {
  ...CANCELLED_INVITATION,
  invitation_id: "inv-swept",
  address: null,
  address_status: "address_forgotten",
};

// Five photographer seats spare, twenty-eight streaming seats spare, a live pack.
//
// THE THREE PACK FIGURES ARE A SHAPE THE SERVER CAN ACTUALLY PRODUCE, and the old
// two-figure fixture was not: it paired pack_balance_gb 500 with pack_available_gb
// 380 as though the first were the money bought, when the column carrying that name
// was the period's opening headroom and went to zero the moment the pack lapsed.
// A fixture modelling a contract the server never had is why nobody caught it.
//
// 500 on the pack, nothing drawn by closed periods since the anchor (so the period
// opens with the whole 500), and 120 GB of over-draw this period, leaving 380.
export const DASH = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  invited_count: 3,
  photographer_seats_owned: 8,
  photographer_seats_assigned: 3,
  // SEATS ARE THREE NUMBERS PER PRODUCT SINCE 0117, not two. `assigned` still means
  // assigned to an ACCOUNT; `held` is reserved for somebody invited who has not
  // arrived. A held seat is out of the pool the instant it is reserved, so
  // availability is owned - assigned - held and the stepper floor is assigned + held.
  //
  // They are separate columns rather than a widened "assigned" for 0116's reason
  // exactly: a column whose meaning changes without its name changing leaves every
  // reader compiling and reporting the wrong quantity. Zero here so the existing
  // arithmetic in this file still reads straight; the held cases set them explicitly.
  photographer_seats_held: 0,
  streaming_seats_owned: 40,
  streaming_seats_assigned: 12,
  streaming_seats_held: 0,
  pack_settled_balance_gb: 500,
  pack_period_opening_gb: 500,
  pack_available_gb: 380,
  pack_expires_at: "2027-01-01T00:00:00Z",
  period_start: "2026-08-01",
  period_end: "2026-09-01",
  org_consumed_gb: 620,
  photographers_over_bundle: 1,
  photographers_paused: 0,
  request_id: null,
  request_photographer_seats: null,
  request_streaming_seats: null,
  request_pack_topup_gb: null,
  request_requested_at: null,
};

// Markup that escapes an attribute if anything is interpolated raw.
export const HOSTILE = `x" onclick="alert(1)`;

export const NOW = Date.parse("2026-08-09T12:00:00Z");
