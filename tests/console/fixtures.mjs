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
  // A48. NULL on a member row, exactly as the server returns it: an invitation email is
  // something that happens to an INVITATION, and this person is already here. deliveryFault
  // gates on row_kind before it reads either column, so neither can raise a word on a
  // member row -- and the fixture carrying them is what proves that rather than assuming it.
  delivery_status: null,
  delivery_detail: null,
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
  // A48. The healthy live invitation: Resend accepted the send and nothing has come back
  // to say it failed. 'accepted' rather than 'delivered' because no delivery webhook has
  // arrived -- the two are different facts on the server and both render as a plain
  // "Invited", so this fixture stands for either.
  delivery_status: "accepted",
  delivery_detail: null,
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

// ---------------------------------------------------------------------------
// The Licences page's money
// ---------------------------------------------------------------------------
//
// get_organisation_billing's `returns table (...)` block, spelled out in full and
// with the SAME seat counts as DASH above, because the two functions read the same
// three predicates off public.licence and the SQL test asserts they agree. A fixture
// where they disagreed would let a renderer pass while showing an administrator two
// different answers to "how many seats do we have".
//
// THE ARITHMETIC IS THE SERVER'S AND IT IS WORKED HERE SO A READER CAN CHECK IT.
// Eight photographer seats at R99 is R792.00 and forty streaming at R49 is R1 960.00,
// so the subtotal is R2 752.00. Ten per cent off is R275.20, leaving R2 476.80. VAT at
// 15% of the DISCOUNTED figure -- tax falls on the consideration actually payable --
// is R371.52, and the total a bursar budgets is R2 848.32.
//
// Every figure is a NUMBER and none is recomputed by the console. The renderer's one
// job with money is to format it.
export const BILLING = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  state: "active",
  currency: "ZAR",
  vat_treatment: "exclusive",
  vat_rate_percent: 15,

  photographer_unit_ex_vat: 99,
  photographer_seats_owned: 8,
  photographer_seats_assigned: 3,
  photographer_seats_held: 0,
  photographer_seats_available: 5,
  photographer_monthly_ex_vat: 792,

  streaming_unit_ex_vat: 49,
  streaming_seats_owned: 40,
  streaming_seats_assigned: 12,
  streaming_seats_held: 0,
  streaming_seats_available: 28,
  streaming_monthly_ex_vat: 1960,

  monthly_subtotal_ex_vat: 2752,
  discount_percent: 10,
  discount_applies: true,
  monthly_discount_ex_vat: 275.2,
  monthly_net_ex_vat: 2476.8,
  monthly_vat_amount: 371.52,
  monthly_total_incl_vat: 2848.32,
};

// A school with no negotiated discount and nothing handed out. discount_applies is
// FALSE, which is the whole point of the fixture: the page must render NO discount
// line at all rather than a row reading "Discount R0.00", which invites "how do I get
// one?" -- a sales conversation, not a console.
export const BILLING_NO_DISCOUNT = {
  ...BILLING,
  discount_percent: 0,
  discount_applies: false,
  monthly_discount_ex_vat: 0,
  monthly_net_ex_vat: 2752,
  monthly_vat_amount: 412.8,
  monthly_total_incl_vat: 3164.8,
};

// quote_organisation_seat_order for three more photographer seats and a 250 GB pack.
// Eleven at R99 and forty at R49 is R3 049.00; less 10% is R2 744.10; plus 15% is
// R3 155.72. The pack is R125.00 net and R143.75 gross -- UNDISCOUNTED, because the
// negotiated discount is seats only.
export const QUOTE = {
  organisation_id: "org-1",
  currency: "ZAR",
  vat_treatment: "exclusive",
  vat_rate_percent: 15,
  discount_percent: 10,
  discount_applies: true,

  photographer_unit_ex_vat: 99,
  streaming_unit_ex_vat: 49,
  flow_gb_unit_ex_vat: 0.5,

  photographer_seats: 11,
  streaming_seats: 40,
  photographer_monthly_ex_vat: 1089,
  streaming_monthly_ex_vat: 1960,

  monthly_subtotal_ex_vat: 3049,
  monthly_discount_ex_vat: 304.9,
  monthly_net_ex_vat: 2744.1,
  monthly_vat_amount: 411.62,
  monthly_total_incl_vat: 3155.72,

  pack_gb: 250,
  pack_subtotal_ex_vat: 125,
  pack_vat_amount: 18.75,
  pack_total_incl_vat: 143.75,

  soft_cap_amount_incl_vat: 5000,
  exceeds_soft_cap: false,
};

// list_organisation_seat_orders, newest first. Three more photographer seats, placed,
// not yet invoiced -- the state the design's placed-order block is written for.
export const ORDER = {
  id: "ord-1",
  placed_by: "acc-1",
  placed_at: "2026-08-14T10:04:00Z",

  photographer_seats_before: 8,
  streaming_seats_before: 40,
  photographer_seats_after: 11,
  streaming_seats_after: 40,
  photographer_seats_delta: 3,
  streaming_seats_delta: 0,
  flow_pack_topup_gb: 250,

  currency: "ZAR",
  vat_treatment: "exclusive",
  vat_rate_percent: 15,
  discount_percent: 10,
  photographer_unit_ex_vat: 99,
  streaming_unit_ex_vat: 49,
  flow_gb_unit_ex_vat: 0.5,

  monthly_subtotal_ex_vat: 3049,
  monthly_discount_ex_vat: 304.9,
  monthly_net_ex_vat: 2744.1,
  monthly_vat_amount: 411.62,
  monthly_total_incl_vat: 3155.72,

  pack_subtotal_ex_vat: 125,
  pack_vat_amount: 18.75,
  pack_total_incl_vat: 143.75,

  exceeds_soft_cap: false,

  state: "placed",
  payment_terms_days: 30,
  invoice_number: null,
  invoiced_at: null,
  due_at: null,
  paid_at: null,
  // DERIVED BY THE SERVER FROM THE INVOICE DATE, never stored and never worked out
  // from the browser's clock.
  is_overdue: false,
  days_overdue: 0,
  note: null,
};

// list_organisation_flow_topups. "Paid" is gb x the flat R0.50 with VAT on top,
// computed server-side; nothing stores an amount.
export const TOPUP = {
  credited_at: "2026-08-02T08:00:00Z",
  gb: 100,
  balance_after_gb: 500,
  expires_at: "2027-08-02T08:00:00Z",
  currency: "ZAR",
  vat_treatment: "exclusive",
  vat_rate_percent: 15,
  unit_ex_vat: 0.5,
  amount_ex_vat: 50,
  vat_amount: 7.5,
  amount_incl_vat: 57.5,
};

// Markup that escapes an attribute if anything is interpolated raw.
export const HOSTILE = `x" onclick="alert(1)`;

export const NOW = Date.parse("2026-08-09T12:00:00Z");
